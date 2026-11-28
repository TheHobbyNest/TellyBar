import Darwin
import Foundation

private struct BuildError: LocalizedError {
  let errorDescription: String?

  init(_ message: String) { errorDescription = message }
}

@discardableResult
private func run(_ executable: String, _ arguments: String..., printOutput: Bool = true) throws
  -> String
{
  let output = Pipe()
  let process = Process()
  process.executableURL = URL(fileURLWithPath: executable)
  process.arguments = arguments
  process.standardOutput = output
  try process.run()
  let data = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  guard process.terminationStatus == 0 else {
    throw BuildError("\(executable) exited with status \(process.terminationStatus).\n\(text)")
  }
  if printOutput && !text.isEmpty { print(text) }
  return text
}

private func buildDMG() throws {
  let env = ProcessInfo.processInfo.environment
  let identity = env["DEVELOPER_ID_IDENTITY"].flatMap { $0.isEmpty ? nil : $0 }
  let profile = env["NOTARY_PROFILE"].flatMap { $0.isEmpty ? nil : $0 }
  if profile != nil && identity == nil {
    throw BuildError(
      "Set DEVELOPER_ID_IDENTITY to a Developer ID Application identity before notarizing.")
  }

  let files = FileManager.default
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  let release = root.appendingPathComponent("release")
  try files.createDirectory(at: release, withIntermediateDirectories: true)
  let working = files.temporaryDirectory.appendingPathComponent("tellybar-dmg-\(UUID())")
  try files.createDirectory(at: working, withIntermediateDirectories: false)
  defer { try? files.removeItem(at: working) }

  let build = working.appendingPathComponent("build")
  print("Building TellyBar for Apple silicon and Intel.")
  try run(
    "/usr/bin/xcodebuild", "-project", root.appendingPathComponent("TellyBar.xcodeproj").path,
    "-scheme", "TellyBar", "-configuration", "Release", "-destination", "generic/platform=macOS",
    "-derivedDataPath", build.path, "ARCHS=arm64 x86_64", "ONLY_ACTIVE_ARCH=NO", "-quiet", "build")
  let builtApp = build.appendingPathComponent("Build/Products/Release/TellyBar.app")
  let plist = builtApp.appendingPathComponent("Contents/Info.plist").path
  let version = try run(
    "/usr/bin/plutil", "-extract", "CFBundleShortVersionString", "raw", "-o", "-", plist,
    printOutput: false)
  guard version.range(of: #"\A[0-9]+(?:\.[0-9]+){1,2}\z"#, options: .regularExpression) != nil
  else {
    throw BuildError("Invalid app version: \(version)")
  }
  let architectures = try run(
    "/usr/bin/lipo", "-archs", builtApp.appendingPathComponent("Contents/MacOS/TellyBar").path
  )
  .split(whereSeparator: \.isWhitespace)
  guard architectures.contains("arm64") && architectures.contains("x86_64") else {
    throw BuildError("The executable must contain both arm64 and x86_64 code.")
  }

  let staging = working.appendingPathComponent("staging")
  try files.createDirectory(at: staging, withIntermediateDirectories: false)
  let app = staging.appendingPathComponent("TellyBar.app")
  try run("/usr/bin/ditto", builtApp.path, app.path)
  for document in ["LICENSE", "NOTICE"] {
    try files.copyItem(
      at: root.appendingPathComponent(document),
      to: app.appendingPathComponent("Contents/Resources").appendingPathComponent(document))
  }
  try files.createSymbolicLink(
    at: staging.appendingPathComponent("Applications"),
    withDestinationURL: URL(fileURLWithPath: "/Applications"))

  if let identity {
    try run(
      "/usr/bin/codesign", "--force", "--options", "runtime", "--timestamp", "--sign", identity,
      app.path)
  } else {
    try run("/usr/bin/codesign", "--force", "--options", "runtime", "--sign", "-", app.path)
  }
  try run("/usr/bin/codesign", "--verify", "--deep", "--strict", app.path)

  let suffix = profile != nil ? "" : identity != nil ? "-signed" : "-local"
  let destination = release.appendingPathComponent(
    "TellyBar-\(version)-macos-universal\(suffix).dmg")
  // Keep the working image on the destination volume for an atomic replacement.
  let image = release.appendingPathComponent(".\(UUID()).dmg")
  defer { try? files.removeItem(at: image) }
  try run(
    "/usr/bin/hdiutil", "create", "-volname", "TellyBar", "-srcfolder", staging.path,
    "-fs", "HFS+", "-format", "UDZO", "-quiet", image.path)
  if let identity {
    let bundleIdentifier = try run(
      "/usr/bin/plutil", "-extract", "CFBundleIdentifier", "raw", "-o", "-", plist,
      printOutput: false)
    try run(
      "/usr/bin/codesign", "--timestamp", "--sign", identity,
      "--identifier", "\(bundleIdentifier).dmg", image.path)
  }
  if let profile {
    print("Submitting the disk image to Apple for notarization.")
    let response = try run(
      "/usr/bin/xcrun", "notarytool", "submit", image.path, "--keychain-profile", profile, "--wait",
      "--output-format", "json")
    let result = try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any]
    guard result?["status"] as? String == "Accepted" else {
      throw BuildError("Apple did not accept the disk image for notarization.")
    }
    try run("/usr/bin/xcrun", "stapler", "staple", image.path)
    try run("/usr/bin/xcrun", "stapler", "validate", image.path)
  }
  if identity != nil {
    try run("/usr/bin/codesign", "--verify", "--strict", image.path)
  }
  try run("/usr/bin/hdiutil", "verify", image.path)
  guard rename(image.path, destination.path) == 0 else {
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
  print(destination.path)
}

do {
  try buildDMG()
} catch {
  FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
  exit(EXIT_FAILURE)
}
