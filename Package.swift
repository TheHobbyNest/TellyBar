// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TellyBar",
  platforms: [.macOS(.v15)],
  targets: [
    .target(name: "RemoteCore", path: "Sources/Core"),
    .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"], path: "Tests"),
  ],
  swiftLanguageModes: [.v5]
)
