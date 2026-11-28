import Foundation
import Network
import Observation

struct TVChoice: Identifiable, Equatable {
  let id: String
  let title: String
  let icon: URL?
}

enum TVConnection { case disconnected, connecting, connected }

@MainActor @Observable
final class RemoteModel {
  private(set) var settings: TVSettings
  private(set) var connection: TVConnection = .disconnected
  private(set) var appID: String?
  private(set) var playState: String?
  private(set) var volume: Int?
  private(set) var muted = false
  private(set) var textFieldFocused = false
  var typingForced = false
  private(set) var apps: [TVChoice] = []
  private(set) var inputs: [TVChoice] = []
  private(set) var message = "Turn on the TV and connect to get started."
  private(set) var pending = 0
  private(set) var hasDeveloperKey = false

  @ObservationIgnored private let storage: TVStorage
  @ObservationIgnored private var session: SSAP?
  @ObservationIgnored private var commandTail: Task<Void, Never>?
  @ObservationIgnored private var reconnect: Task<Void, Never>?
  @ObservationIgnored private var reconnectPaused = false
  @ObservationIgnored private var mediaStates: [String: String] = [:]
  @ObservationIgnored private var assumePlaying = true

  var connected: Bool { connection == .connected }
  var textInputActive: Bool { textFieldFocused || typingForced }
  var appName: String? { appID.map { id in apps.first(where: { $0.id == id })?.title ?? id } }
  var name: String { settings.tvName ?? "LG TV" }
  var quickApps: [TVChoice] { Array(apps.prefix(6)) }

  init(storage: TVStorage = .user) {
    self.storage = storage
    do { settings = try storage.loadOrImport() } catch {
      settings = TVSettings()
      message = "Couldn’t read the saved TV: \(error.localizedDescription)"
    }
    hasDeveloperKey = FileManager.default.fileExists(
      atPath: storage.keyURL(settings.devKeyVersion).path)
  }

  func start() { scheduleReconnect() }

  func connect(address: String, mac: String, name: String) async throws {
    let host = try normalizedIPv4(address)
    reconnect?.cancel()
    reconnect = nil
    reconnectPaused = false
    defer { scheduleReconnect() }
    try await pair(host: host, mac: mac, name: name, automatic: false)
  }

  func reconnectManually() async throws {
    try await connect(address: settings.address, mac: settings.mac, name: name)
  }

  func shutdown() {
    reconnect?.cancel()
    reconnect = nil
    reconnectPaused = true
    session?.close()
    session = nil
  }

  func power() async throws {
    if connected {
      try await command { client in
        _ = try await client.request("system/turnOff")
        self.drop(client, "Turned the TV off.")
      }
    } else if !settings.mac.isEmpty {
      try wakeTV(settings.mac)
      message = "Wake packet sent. TellyBar will reconnect when the TV is ready."
      reconnect?.cancel()
      reconnect = nil
      reconnectPaused = false
      scheduleReconnect()
    } else {
      try await reconnectManually()
    }
  }

  func press(_ key: String) async throws {
    try await command { client in
      switch key {
      case "VOLUMEUP": _ = try await client.request("audio/volumeUp")
      case "VOLUMEDOWN": _ = try await client.request("audio/volumeDown")
      default: try await client.press(key)
      }
    }
  }

  func setVolume(_ value: Int) async throws {
    try await command {
      _ = try await $0.request("audio/setVolume", ["volume": min(100, max(0, value))])
    }
  }

  func playback() async throws {
    try await command { client in
      let play = self.playState == "paused" || (self.playState != "playing" && !self.assumePlaying)
      try await client.press(play ? "PLAY" : "PAUSE")
      self.assumePlaying = play
    }
  }

  func enter() async throws {
    if textFieldFocused {
      try await command { try await $0.notify("com.webos.service.ime/sendEnterKey") }
    } else {
      try await press("ENTER")
    }
  }

  func backspace() async throws {
    if textInputActive {
      try await command {
        try await $0.notify("com.webos.service.ime/deleteCharacters", ["count": 1])
      }
    } else {
      try await press("BACK")
    }
  }

  func type(_ text: String) async throws {
    guard !text.isEmpty else { return }
    guard text.utf16.count <= 2000 else {
      throw RemoteFailure.message("Text is too long to send to the TV (2000 characters max).")
    }
    try await command { try await $0.insert(text) }
  }

  func paste(_ text: String) async throws {
    if textInputActive {
      try await type(text)
      message =
        "Pasted \(text.utf16.count) character\(text.utf16.count == 1 ? "" : "s") into the TV."
    } else if let video = MediaLinks.youtubeVideo(text) {
      try await command { client in
        var payload = MediaLinks.youtubeParameters(video)
        payload["id"] = MediaLinks.youtube
        _ = try await client.request("system.launcher/launch", payload)
      }
    } else {
      throw RemoteFailure.message(
        "To paste text, open a text field on the TV or turn on typing mode. YouTube links play directly."
      )
    }
  }

  func open(_ app: TVChoice, clipboard: String?) async throws {
    let matched = MediaLinks.match(app: app.id, clipboard: clipboard)
    try await command { client in
      var payload: Payload?
      switch matched {
      case .unrelated:
        _ = try await client.request("system.launcher/launch", ["id": app.id])
        return
      case .unsupported: break
      case .parameters(let parameters): payload = parameters
      case .primeCatalog(let catalog): payload = await MediaLinks.resolvePrime(catalog)
      }

      if var target = payload {
        target["id"] = app.id
        do {
          _ = try await client.request("system.launcher/launch", target)
          if self.session === client { self.message = "Sent the media link to \(app.title)." }
          return
        } catch RemoteFailure.rejected {}
      }
      _ = try await client.request("system.launcher/launch", ["id": app.id])
      if self.session === client {
        self.message =
          payload == nil
          ? "Opened \(app.title). TellyBar can’t hand off this link."
          : "Opened \(app.title). The TV rejected the media link."
      }
    }
  }

  func refreshApps() async throws {
    try await command { client in
      let response = try await client.request("com.webos.applicationManager/listLaunchPoints")
      guard self.session === client else { throw RemoteFailure.closed }
      self.apps = self.sortedApps(
        try Self.choices(response, list: "launchPoints", title: "title", hideHidden: true))
    }
  }

  func refreshInputs() async throws {
    try await command { client in
      let response = try await client.request("tv/getExternalInputList")
      guard self.session === client else { throw RemoteFailure.closed }
      self.inputs = try Self.choices(response, list: "devices", title: "label")
    }
  }

  func switchInput(_ input: TVChoice) async throws {
    try await command { _ = try await $0.request("tv/switchInput", ["inputId": input.id]) }
  }

  func appIcon(_ url: URL) async -> Data? {
    guard connected, let owner = session, let data = try? await owner.icon(url), session === owner
    else { return nil }
    return data
  }

  func moveApp(_ id: String, by offset: Int) throws {
    guard let from = apps.firstIndex(where: { $0.id == id }), apps.indices.contains(from + offset)
    else { return }
    var seen = Set<String>()
    var ordered = ((settings.appOrder ?? MediaLinks.favorites) + apps.map(\.id)).filter {
      seen.insert($0).inserted
    }
    guard let original = ordered.firstIndex(of: id),
      let target = ordered.firstIndex(of: apps[from + offset].id)
    else { return }
    ordered.swapAt(original, target)
    var next = settings
    next.appOrder = ordered
    try storage.save(next)
    settings = next
    apps = sortedApps(apps)
  }

  func getDeveloperKey(address: String, passphrase: String) async throws {
    let host = try normalizedIPv4(address)
    let secret = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !secret.isEmpty else {
      throw RemoteFailure.message("Enter the passphrase shown in the TV’s Developer Mode app.")
    }
    let key = try await storage.downloadKey(host: host, passphrase: secret)
    let old = settings.devKeyVersion
    var next = settings
    next.passphrase = secret
    next.devKeyVersion = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    let path = storage.keyURL(next.devKeyVersion)
    try storage.write(key, to: path)
    do { try storage.save(next) } catch {
      try? FileManager.default.removeItem(at: path)
      throw error
    }
    settings = next
    if old != nil { try? FileManager.default.removeItem(at: storage.keyURL(old)) }
    hasDeveloperKey = true
    message = "Developer Mode key verified and saved."
  }

  private func pair(host: String, mac: String, name: String, automatic: Bool) async throws {
    try Task.checkCancellation()
    let same = host == settings.address
    let client = SSAP(host: host, pin: same ? settings.pin : nil)
    session?.close()
    session = client
    commandTail = nil
    clearLiveState()
    if !same { apps = [] }
    connection = .connecting
    message = "Connecting… approve TellyBar’s pairing request on the TV if it asks."
    client.onDisconnect = { [weak self, weak client] error in
      guard let client else { return }
      self?.drop(client, error.localizedDescription)
    }
    do {
      let key = try await client.pair(key: same ? settings.key : nil, automatic: automatic)
      try Task.checkCancellation()
      guard session === client else { throw RemoteFailure.closed }
      var next = settings
      next.address = host
      next.mac = mac.trimmingCharacters(in: .whitespacesAndNewlines)
      next.tvName =
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? "LG TV" : name.trimmingCharacters(in: .whitespacesAndNewlines)
      next.pin = client.pin
      next.key = key
      if next != settings {
        try storage.save(next)
        settings = next
      }
      try await follow(client)
      guard session === client else { throw RemoteFailure.closed }
      connection = .connected
      message = "Connected."
      try? await refreshApps()
    } catch {
      drop(client, error.localizedDescription)
      throw error
    }
  }

  private func follow(_ client: SSAP) async throws {
    try await client.subscribe("com.webos.applicationManager/getForegroundAppInfo") {
      [weak self] reply in
      let id = reply["appId"] as? String
      self?.appID = id?.isEmpty == false ? id : nil
      self?.playState = id.flatMap { self?.mediaStates[$0] }
    }
    try await client.subscribe("com.webos.media/getForegroundAppInfo") { [weak self] reply in
      guard let self else { return }
      mediaStates.removeAll()
      for app in (reply["foregroundAppInfo"] as? [Payload] ?? []) {
        if let id = app["appId"] as? String, let play = app["playState"] as? String {
          mediaStates[id] = play
        }
      }
      playState = appID.flatMap { self.mediaStates[$0] }
    }
    try await client.subscribe("audio/getVolume") { [weak self] reply in
      guard let self else { return }
      let audio = reply["volumeStatus"] as? Payload ?? reply
      if let value = audio["volume"] as? Int { volume = value }
      if let value = (audio["muteStatus"] as? Bool) ?? (audio["muted"] as? Bool) { muted = value }
    }
    try await client.subscribe("com.webos.service.ime/registerRemoteKeyboard") {
      [weak self] reply in
      self?.textFieldFocused = (reply["currentWidget"] as? Payload)?["focus"] as? Bool ?? false
    }
  }

  private func command(_ execute: @escaping (SSAP) async throws -> Void) async throws {
    guard connected, let owner = session else {
      throw RemoteFailure.message("Connect to the TV first.")
    }
    let previous = commandTail
    let work = Task {
      await previous?.value
      try Task.checkCancellation()
      guard self.session === owner, !owner.isClosed, self.connected else {
        throw RemoteFailure.closed
      }
      try await execute(owner)
    }
    commandTail = Task { _ = await work.result }
    pending += 1
    defer { pending -= 1 }
    try await withTaskCancellationHandler {
      try await work.value
    } onCancel: {
      work.cancel()
    }
  }

  private func drop(_ client: SSAP, _ description: String) {
    guard session === client else { return }
    session = nil
    commandTail = nil
    client.close()
    clearLiveState()
    connection = .disconnected
    message = description
    scheduleReconnect()
  }

  private func clearLiveState() {
    appID = nil
    playState = nil
    mediaStates.removeAll()
    volume = nil
    muted = false
    textFieldFocused = false
    typingForced = false
    inputs = []
    assumePlaying = true
  }

  private func scheduleReconnect() {
    guard connection == .disconnected, !reconnectPaused, reconnect == nil,
      let key = settings.key, !key.isEmpty, let host = try? normalizedIPv4(settings.address)
    else { return }
    reconnect = Task { [weak self] in
      var delay = 2
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        guard let self, !Task.isCancelled, connection == .disconnected else { return }
        if await reachable(host), !Task.isCancelled, connection == .disconnected {
          do {
            try await pair(host: host, mac: settings.mac, name: name, automatic: true)
            if !Task.isCancelled { reconnect = nil }
            return
          } catch let error as RemoteFailure {
            switch error {
            case .certificate, .pairingRequired, .rejected:
              if !Task.isCancelled {
                reconnectPaused = true
                reconnect = nil
              }
              return
            default: break
            }
          } catch {}
        }
        delay = min(delay * 2, 60)
      }
    }
  }

  private func sortedApps(_ apps: [TVChoice]) -> [TVChoice] {
    var ranks: [String: Int] = [:]
    for (offset, id) in (settings.appOrder ?? MediaLinks.favorites).enumerated()
    where ranks[id] == nil {
      ranks[id] = offset
    }
    return apps.enumerated().sorted {
      let lhs = ranks[$0.element.id] ?? Int.max
      let rhs = ranks[$1.element.id] ?? Int.max
      return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
    }.map(\.element)
  }

  private static func choices(
    _ reply: Payload, list: String, title: String, hideHidden: Bool = false
  ) throws -> [TVChoice] {
    guard let entries = reply[list] as? [Payload] else {
      throw RemoteFailure.message("TV returned an unexpected list.")
    }
    var seen = Set<String>()
    return entries.compactMap { entry in
      guard let id = entry["id"] as? String, !id.isEmpty,
        !hideHidden || ((entry["hidden"] as? Bool) != true && (entry["visible"] as? Bool) != false),
        seen.insert(id).inserted
      else { return nil }
      let name = entry[title] as? String
      let icon = [entry["largeIcon"], entry["icon"]].compactMap { value -> URL? in
        guard let text = value as? String, let url = URL(string: text), url.scheme == "https" else {
          return nil
        }
        return url
      }.first
      return TVChoice(id: id, title: name?.isEmpty == false ? name! : id, icon: icon)
    }
  }
}

private func reachable(_ host: String) async -> Bool {
  await withCheckedContinuation { continuation in
    let connection = NWConnection(host: NWEndpoint.Host(host), port: 3001, using: .tcp)
    let queue = DispatchQueue(label: "tellybar.reachability")
    connection.stateUpdateHandler = { state in
      let result: Bool
      switch state {
      case .ready: result = true
      case .failed, .cancelled: result = false
      default: return
      }
      connection.stateUpdateHandler = nil
      connection.cancel()
      continuation.resume(returning: result)
    }
    connection.start(queue: queue)
    queue.asyncAfter(deadline: .now() + 2) { connection.cancel() }
  }
}
