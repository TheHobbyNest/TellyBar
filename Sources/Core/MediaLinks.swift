import Foundation

enum MediaLinks {
  static let youtube = "youtube.leanback.v4"
  static let favorites = [
    youtube, "netflix", "amazon", "com.disney.disneyplus-prod", "hulu", "com.apple.appletv",
  ]
  private static let primePrefix = "amzn1.dv.gti."
  private static let youtubePattern = try! NSRegularExpression(
    pattern:
      #"^(?:https?://)?(?:(?:www|m|music)\.)?(?:youtube\.com/(?:watch\?(?:\S*?&)?v=|shorts/|live/|embed/)|youtu\.be/)([A-Za-z0-9_-]{11})(?![A-Za-z0-9_-])"#,
    options: .caseInsensitive
  )

  enum Match {
    case unrelated
    case unsupported
    case parameters(Payload)
    case primeCatalog(String)
  }

  static func youtubeVideo(_ text: String) -> String? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard
      let match = youtubePattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      let video = Range(match.range(at: 1), in: text)
    else { return nil }
    return String(text[video])
  }

  static func youtubeParameters(_ video: String) -> Payload {
    ["params": ["contentTarget": "https://www.youtube.com/tv?v=\(video)"]]
  }

  static func match(app: String, clipboard: String?) -> Match {
    guard let clipboard, clipboard.utf8.count <= 4096,
      let url = URL(string: clipboard.trimmingCharacters(in: .whitespacesAndNewlines)),
      let scheme = url.scheme, ["http", "https"].contains(scheme), url.user == nil,
      let host = url.host?.lowercased()
    else { return .unrelated }
    let parts = url.pathComponents.filter { $0 != "/" }
    func domain(_ name: String) -> Bool { host == name || host.hasSuffix("." + name) }
    func path(_ name: String) -> Bool { parts.dropLast().last == name }
    func contentID(_ value: String) -> Match {
      .parameters(["contentId": value, "params": ["contentId": value]])
    }
    let id = parts.last ?? ""
    switch app {
    case youtube where domain("youtube.com") || domain("youtu.be"):
      guard let video = youtubeVideo(clipboard) else { return .unsupported }
      return .parameters(youtubeParameters(video))
    case "netflix" where domain("netflix.com"):
      guard path("watch") || path("title"), (1...12).contains(id.utf8.count),
        id.utf8.allSatisfy({ (48...57).contains($0) })
      else { return .unsupported }
      return contentID("m=https://www.netflix.com/watch/\(id)&source_type=4")
    case "hulu" where domain("hulu.com"):
      guard parts.count == 2, let route = parts.first,
        ["watch", "movie", "episode", "series"].contains(route)
      else { return .unsupported }
      let candidate =
        route != "watch" && id.count > 36 && id.dropLast(36).last == "-"
        ? String(id.suffix(36)) : id
      guard let guid = uuid(candidate) else { return .unsupported }
      return contentID(guid)
    case "amazon" where domain("primevideo.com") || (domain("amazon.com") && amazonPath(parts)):
      if let title = parts.first(where: isPrimeTitle) {
        return .parameters(["params": ["contentTarget": title]])
      }
      guard
        (domain("primevideo.com") && parts.contains("detail"))
          || (domain("amazon.com") && amazonPath(parts)),
        [10, 26].contains(id.utf8.count), asciiAlphanumeric(id)
      else { return .unsupported }
      return .primeCatalog(id.uppercased())
    case "com.disney.disneyplus-prod" where domain("disneyplus.com"):
      let target: String
      if path("play"), let media = uuid(id) {
        target = "page=play&id=\(media)"
      } else if path("browse"), id.hasPrefix("entity-"), let media = uuid(String(id.dropFirst(7))) {
        target = "page=browse&id=entity-\(media)"
      } else {
        return .unsupported
      }
      return .parameters(["params": ["contentTarget": target, "handledBy": "app"]])
    case "com.apple.appletv" where host == "tv.apple.com":
      guard parts.count >= 3, ["show", "movie", "episode"].contains(parts[parts.count - 3]),
        id.hasPrefix("umc.cmc."), (9...64).contains(id.utf8.count),
        asciiAlphanumeric(String(id.dropFirst(8)))
      else { return .unsupported }
      return .parameters(["contentId": id, "params": ["contentTarget": id]])
    default:
      return .unrelated
    }
  }

  static func resolvePrime(_ catalog: String) async -> Payload? {
    guard let url = URL(string: "https://www.primevideo.com/detail/\(catalog)") else { return nil }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.timeoutIntervalForResource = 2.5
    let session = URLSession(
      configuration: configuration, delegate: HTTPPolicy(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    guard
      let body = try? await boundedHTTP(
        url, session: session, limit: 8 * 1024 * 1024, timeout: 2.5),
      let html = String(data: body, encoding: .utf8),
      let title = primeTitle(in: html, catalog: catalog)
    else { return nil }
    return ["params": ["contentTarget": title]]
  }

  static func primeTitle(in html: String, catalog: String) -> String? {
    guard
      let script = html.range(
        of: #"\bid="dv-web-page-hydration-data""#, options: .regularExpression),
      let contentStart = html[script.upperBound...].firstIndex(of: ">"),
      let end = html.range(of: "</script>", range: contentStart..<html.endIndex)
    else { return nil }
    let json = Data(html[html.index(after: contentStart)..<end.lowerBound].utf8)
    guard var state = (try? JSONSerialization.jsonObject(with: json)) as? Payload else {
      return nil
    }
    for key in ["init", "preparations", "body", "atf", "state", "self"] {
      guard let nested = state[key] as? Payload else { return nil }
      state = nested
    }
    let matches = state.compactMap { key, entry -> String? in
      guard isPrimeTitle(key), let title = entry as? Payload,
        title["compactGTI"] as? String == catalog
          || (title["asins"] as? [String])?.contains(catalog) == true
      else { return nil }
      return key
    }
    return matches.count == 1 ? matches.first : nil
  }

  private static func asciiAlphanumeric(_ value: String) -> Bool {
    value.utf8.allSatisfy {
      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
    }
  }

  private static func uuid(_ value: String) -> String? {
    guard value.utf8.count == 36 else { return nil }
    return UUID(uuidString: value)?.uuidString.lowercased()
  }

  private static func amazonPath(_ parts: [String]) -> Bool {
    parts.starts(with: ["gp", "video"]) || (parts.count == 3 && parts[1] == "dp")
  }

  private static func isPrimeTitle(_ value: String) -> Bool {
    value.hasPrefix(primePrefix) && uuid(String(value.dropFirst(primePrefix.count))) != nil
  }
}
