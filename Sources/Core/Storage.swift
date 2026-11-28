import Darwin
import Foundation

struct TVSettings: Codable, Equatable {
  var address: String = ""
  var mac: String = ""
  var pin: String?
  var key: String?
  var passphrase: String?
  var appOrder: [String]?
  var tvName: String?
  var devKeyVersion: String?

  // The .NET settings use capitalized JSON keys.
  private enum CodingKeys: String, CodingKey {
    case address = "Address"
    case mac = "Mac"
    case pin = "Pin"
    case key = "Key"
    case passphrase = "Passphrase"
    case appOrder = "AppOrder"
    case tvName = "TvName"
    case devKeyVersion = "DevKeyVersion"
  }
}

struct TVStorage {
  let folder: URL
  var preferences: URL { folder.appendingPathComponent("tv.json") }

  static let user = TVStorage(
    folder: URL.applicationSupportDirectory.appendingPathComponent(
      "TellyBar", isDirectory: true))

  private static let importSources = ["DeskRemote SwiftUI", "TellyBar .NET", "DeskRemote"].map {
    TVStorage(folder: URL.applicationSupportDirectory.appendingPathComponent($0, isDirectory: true))
  }

  func load() throws -> TVSettings {
    if !FileManager.default.fileExists(atPath: preferences.path) { return TVSettings() }
    return try JSONDecoder().decode(TVSettings.self, from: Data(contentsOf: preferences))
  }

  /// Import the first available prior pairing, app order, and Developer Mode key.
  func loadOrImport(from sources: [TVStorage] = Self.importSources) throws -> TVSettings {
    guard !FileManager.default.fileExists(atPath: preferences.path) else { return try load() }
    guard
      let previous = sources.first(where: {
        FileManager.default.fileExists(atPath: $0.preferences.path)
      })
    else {
      return TVSettings()
    }
    let imported = try previous.load()
    let previousKey = previous.keyURL(imported.devKeyVersion)
    if FileManager.default.fileExists(atPath: previousKey.path) {
      try write(Data(contentsOf: previousKey), to: keyURL(imported.devKeyVersion))
    }
    try save(imported)
    return imported
  }

  func save(_ settings: TVSettings) throws {
    try write(JSONEncoder().encode(settings), to: preferences)
  }

  func keyURL(_ version: String?) -> URL {
    guard let version, version.count == 32,
      version.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else {
      return folder.appendingPathComponent("webos_rsa")
    }
    return folder.appendingPathComponent("webos_rsa." + version)
  }

  func write(_ data: Data, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var template = Array(folder.appendingPathComponent(".tellybar-XXXXXX").path.utf8CString)
    let descriptor = mkstemp(&template)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let staged = URL(fileURLWithPath: String(cString: template))
    defer { try? FileManager.default.removeItem(at: staged) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.close()
    guard rename(staged.path, url.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  func downloadKey(host: String, passphrase: String) async throws -> Data {
    let session = URLSession(configuration: .ephemeral, delegate: HTTPPolicy(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let data: Data
    do {
      data = try await boundedHTTP(
        URL(string: "http://\(host):9991/webos_rsa")!, session: session, limit: 128 * 1024,
        timeout: 10)
    } catch {
      try Task.checkCancellation()
      throw RemoteFailure.message(
        "Couldn’t reach the TV’s Key Server. In the Developer Mode app, switch Key Server on.")
    }
    let candidate = folder.appendingPathComponent(".key-" + UUID().uuidString)
    try write(data, to: candidate)
    defer { try? FileManager.default.removeItem(at: candidate) }
    guard let executable = Bundle.main.executableURL else {
      throw RemoteFailure.message("The key validator is unavailable.")
    }
    try await Task.detached(priority: .utility) {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
      process.arguments = ["-y", "-f", candidate.path]
      var environment = ProcessInfo.processInfo.environment
      environment["SSH_ASKPASS"] = executable.path
      environment["SSH_ASKPASS_REQUIRE"] = "force"
      environment["TELLYBAR_KEY_ASKPASS"] = passphrase
      process.environment = environment
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw RemoteFailure.message(
          "Couldn’t open the TV’s private key. Check the passphrase in the Developer Mode app and try again."
        )
      }
    }.value
    try Task.checkCancellation()
    return data
  }
}

func normalizedIPv4(_ address: String) throws -> String {
  let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
  var binary = in_addr()
  guard inet_pton(AF_INET, value, &binary) == 1 else {
    throw RemoteFailure.message("Enter the TV’s IPv4 address.")
  }
  return value
}

func wakeTV(_ mac: String) throws {
  let value = mac.trimmingCharacters(in: .whitespacesAndNewlines).filter { $0 != ":" && $0 != "-" }
  let digits = Array(value.utf8)
  guard digits.count == 12 else { throw RemoteFailure.message("Enter a six-byte TV MAC address.") }
  let macBytes = stride(from: 0, to: 12, by: 2).compactMap {
    UInt8(String(decoding: digits[$0..<$0 + 2], as: UTF8.self), radix: 16)
  }
  guard macBytes.count == 6 else { throw RemoteFailure.message("Enter a six-byte TV MAC address.") }
  let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
  guard descriptor >= 0 else { throw POSIXError(.EIO) }
  defer { close(descriptor) }
  var allow: Int32 = 1
  guard
    setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &allow, socklen_t(MemoryLayout<Int32>.size))
      == 0
  else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

  var endpoint = sockaddr_in()
  endpoint.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
  endpoint.sin_family = sa_family_t(AF_INET)
  endpoint.sin_port = UInt16(9).bigEndian
  endpoint.sin_addr.s_addr = INADDR_BROADCAST
  let packet =
    Array(repeating: UInt8.max, count: 6) + Array(repeating: macBytes, count: 16).flatMap { $0 }
  let sent = withUnsafePointer(to: &endpoint) { peer in
    peer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
      packet.withUnsafeBytes {
        sendto(
          descriptor, $0.baseAddress, $0.count, 0, address,
          socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
  }
  guard sent == packet.count else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
