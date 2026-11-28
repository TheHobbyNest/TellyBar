import Foundation
import XCTest

@testable import RemoteCore

final class MediaLinksTests: XCTestCase {
  func testStreamingProviders() throws {
    let id = "6aa1fabc-99a8-481a-adcc-1c49bcfd4200"
    let apple = "umc.cmc.1srk2goyh2q2zdxcx605w8vtx"
    let cases = [
      (
        MediaLinks.youtube, "https://youtu.be/dQw4w9WgXcQ?si=x",
        "https://www.youtube.com/tv?v=dQw4w9WgXcQ"
      ),
      (
        "netflix", "https://www.netflix.com/us/title/80057281",
        "m=https://www.netflix.com/watch/80057281&source_type=4"
      ),
      ("hulu", "https://www.hulu.com/episode/example-" + id, id),
      ("amazon", "https://www.primevideo.com/detail/amzn1.dv.gti." + id, "amzn1.dv.gti." + id),
      ("com.disney.disneyplus-prod", "https://www.disneyplus.com/play/" + id, "page=play&id=" + id),
      (
        "com.disney.disneyplus-prod", "https://www.disneyplus.com/browse/entity-" + id,
        "page=browse&id=entity-" + id
      ),
      ("com.apple.appletv", "https://tv.apple.com/us/episode/example/" + apple, apple),
    ]
    for (app, link, expected) in cases {
      guard case .parameters(let payload) = MediaLinks.match(app: app, clipboard: link) else {
        XCTFail("No launch payload for \(app)")
        continue
      }
      let parameters = payload["params"] as? Payload
      let actual = parameters?["contentTarget"] as? String ?? payload["contentId"] as? String
      XCTAssertEqual(actual, expected, app)
      if app == "com.disney.disneyplus-prod" {
        XCTAssertEqual(parameters?["handledBy"] as? String, "app")
      }
    }
  }

  func testPrimeCatalogAndFallbacks() {
    guard
      case .primeCatalog(let code) = MediaLinks.match(
        app: "amazon", clipboard: "https://www.amazon.com/gp/video/detail/B0GHR9DBVF")
    else {
      return XCTFail("Missing catalog lookup")
    }
    XCTAssertEqual(code, "B0GHR9DBVF")
    let gti = "amzn1.dv.gti.6aa1fabc-99a8-481a-adcc-1c49bcfd4200"
    let html = """
      <script id="dv-web-page-hydration-data" type="application/json">
      {"init":{"preparations":{"body":{"atf":{"state":{"self":{
          "\(gti)":{"compactGTI":"example","asins":["B0GHR9DBVF"]}}}}}}}}
      </script>
      """
    XCTAssertEqual(MediaLinks.primeTitle(in: html, catalog: code), gti)
    XCTAssertNil(MediaLinks.primeTitle(in: html, catalog: "different"))
    guard
      case .unrelated = MediaLinks.match(
        app: "netflix", clipboard: "https://netflix.com.example.org/watch/80057281")
    else {
      return XCTFail("Accepted a lookalike host")
    }
    guard
      case .unsupported = MediaLinks.match(
        app: "hulu", clipboard: "https://www.hulu.com/watch/unknown")
    else {
      return XCTFail("The malformed Hulu link should open the app normally")
    }
  }

  func testPairingStorageCompatibility() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let storage = TVStorage(folder: folder)
    try storage.write(
      Data(#"{"Address":"192.0.2.10","Mac":"","AppOrder":["netflix","youtube.leanback.v4"]}"#.utf8),
      to: storage.preferences)
    var settings = try storage.load()
    XCTAssertEqual(settings.address, "192.0.2.10")
    XCTAssertEqual(settings.appOrder?.first, "netflix")
    XCTAssertNil(settings.tvName)
    settings.tvName = "Test TV"
    try storage.save(settings)
    XCTAssertEqual(try storage.load(), settings)
    let attrs = try FileManager.default.attributesOfItem(atPath: storage.preferences.path)
    XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
  }

  func testRenamedAppImportsPriorSettingsOnce() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let previousSwift = TVStorage(folder: root.appendingPathComponent("previous-swift"))
    let previousDotNet = TVStorage(folder: root.appendingPathComponent("previous-dotnet"))
    let current = TVStorage(folder: root.appendingPathComponent("current"))
    let version = "0123456789abcdef0123456789abcdef"
    let oldSettings = TVSettings(
      address: "192.0.2.10", key: "sample-pairing", appOrder: ["netflix"], devKeyVersion: version)
    let key = Data("sample-developer-key".utf8)
    try previousSwift.save(oldSettings)
    try previousSwift.write(key, to: previousSwift.keyURL(version))
    try previousDotNet.save(TVSettings(address: "192.0.2.11"))

    let sources = [previousSwift, previousDotNet]
    XCTAssertEqual(try current.loadOrImport(from: sources), oldSettings)
    XCTAssertEqual(try Data(contentsOf: current.keyURL(version)), key)
    XCTAssertEqual(try previousSwift.load(), oldSettings)
    let keyPermissions = try FileManager.default.attributesOfItem(
      atPath: current.keyURL(version).path)
    XCTAssertEqual(keyPermissions[.posixPermissions] as? Int, 0o600)

    let newSettings = TVSettings(address: "192.0.2.12")
    try current.save(newSettings)
    XCTAssertEqual(try current.loadOrImport(from: sources), newSettings)
  }
}
