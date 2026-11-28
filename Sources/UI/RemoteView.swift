import AppKit
import SwiftUI

struct Palette {
  let dark: Bool
  func color(_ light: UInt32, _ darkValue: UInt32) -> Color {
    let value = dark ? darkValue : light
    return Color(
      red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
      blue: Double(value & 255) / 255)
  }
  var surface: Color { color(0xF7F5FA, 0x292631) }
  var accent: Color { color(0x8B5000, 0xFFD798) }
  var key: Color { color(0xF7F5FA, 0x34313E) }
  var nav: Color { color(0xE8E2EE, 0x454052) }
  var ok: Color { color(0xF4D6AD, 0xF0DFCC) }
  var selected: Color { color(0xF6E6D6, 0x3C3440) }
  var tile: Color { color(0xF6F3F9, 0x322E3B) }
  var deck: Color { color(0xEDE9F1, 0x1C1925) }
  var footer: Color { color(0xEDE9F1, 0x201D2A) }
  var badge: Color { color(0xF2DFCA, 0x413643) }
  var online: Color { color(0x23794A, 0x82DEAA) }
  var ink: Color { color(0x282434, 0xF4F0F6) }
  var secondary: Color { color(0x5C5265, 0xBAB6C5) }
  var onAccent: Color { color(0x292434, 0x292434) }
  var edge: Color { (dark ? Color.white : ink).opacity(dark ? 0.12 : 0.16) }
}

struct RemoteButtonStyle: ButtonStyle {
  let fill: Color
  let edge: Color
  var radius: CGFloat = 9
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
      .background(fill, in: RoundedRectangle(cornerRadius: radius))
      .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(edge, lineWidth: 1) }
      .brightness(configuration.isPressed ? 0.09 : 0)
      .opacity(enabled ? 1 : 0.45)
  }
}

@MainActor @Observable
final class RemotePresentation {
  var tab: DeskTab = .remote
  var draft = ""
  var sending = false
  var notice: String?
  var volumeFocused = false
  var tabsFocused = false
  private(set) var icons: [URL: NSImage] = [:]
  @ObservationIgnored private var loads: [URL: Task<Void, Never>] = [:]

  func updateIcons(_ model: RemoteModel, visible: Bool) {
    let urls = Set(model.quickApps.compactMap(\.icon))
    for url in Array(icons.keys) where !urls.contains(url) { icons.removeValue(forKey: url) }
    for url in Array(loads.keys) where !visible || !urls.contains(url) || !model.connected {
      loads.removeValue(forKey: url)?.cancel()
    }
    guard visible, model.connected else { return }
    for url in urls where icons[url] == nil && loads[url] == nil {
      loads[url] = Task { [weak self, weak model] in
        for index in 0..<3 {
          if index > 0 {
            do { try await Task.sleep(for: .seconds(index * 2)) } catch { return }
          }
          guard let model, !Task.isCancelled else { return }
          if let bytes = await model.appIcon(url), !Task.isCancelled,
            let image = NSImage(data: bytes)
          {
            self?.icons[url] = image
            return
          }
        }
      }
    }
  }
}

struct RemoteView: View {
  let model: RemoteModel
  @Bindable var presentation: RemotePresentation
  let bridge: TellyBarController
  @Environment(\.colorScheme) private var scheme
  @FocusState private var focus: Focus?
  @State private var volumeValue = 0.0
  @State private var draggingVolume = false
  enum Focus { case draft, volume }

  private var c: Palette { Palette(dark: scheme == .dark) }
  private var typing: Bool { model.connected && model.typingForced }
  static let height: CGFloat = 480
  private var status: String {
    if let notice = presentation.notice { return notice }
    if model.connected && (model.message.isEmpty || model.message == "Connected.") {
      return model.textInputActive
        ? "Your keyboard is sending text to the TV."
        : "Copy a media link, then click its app to play."
    }
    return model.message
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      RoundedRectangle(cornerRadius: 11).fill(c.badge).at(15, 15, 38, 38)
      Image(systemName: "tv").font(.system(size: 13)).foregroundStyle(c.accent).at(15, 15, 38, 38)
        .accessibilityHidden(true)
      label(model.name, 15, bold: true).at(65, 15, 193, 20, .leading)
      Circle().fill(model.connected ? c.online : c.accent).at(64, 41, 6, 6)
      label(connectionText, 11, secondary: true).at(79, 35, 171, 16, .leading)
      iconButton("power", powerLabel, fill: c.key, tint: model.connected ? c.ink : c.accent) {
        bridge.power()
      }
      .at(312, 17, 34, 34).disabled(model.connection == .connecting)

      label(currentApp, 12).at(18, 71, 223, 18, .leading)
      Button {
        bridge.showInputs()
      } label: {
        HStack(spacing: 7) {
          Image(systemName: "display").font(.system(size: 12)).frame(width: 14)
          Text("Inputs").font(.system(size: 12))
          Image(systemName: "chevron.down").font(.system(size: 8)).frame(width: 9)
        }.offset(y: -1).foregroundStyle(c.ink).accessibilityHidden(true)
      }
      .buttonStyle(RemoteButtonStyle(fill: c.tile, edge: c.edge))
      .accessibilityLabel("Inputs").help("Inputs")
      .at(249, 65, 97, 32).disabled(!model.connected)

      RoundedRectangle(cornerRadius: 16).fill(c.deck).at(15, 108, 332, 171)
      keys.disabled(!model.connected)
      Image(systemName: "speaker.wave.2").font(.system(size: 11)).foregroundStyle(c.secondary)
        .at(16, 290, 15, 15).accessibilityHidden(true)
      Slider(
        value: Binding(
          get: { volumeValue },
          set: { value in
            volumeValue = value
            if !draggingVolume { sendVolume() }
          }), in: 0...100,
        onEditingChanged: { editing in
          draggingVolume = editing
          if !editing { sendVolume() }
        }
      )
      .tint(c.accent).accessibilityLabel("TV volume").focused($focus, equals: .volume)
      .at(38, 285, 280, 26).disabled(!model.connected || model.volume == nil)
      label(model.muted ? "—" : model.volume.map(String.init) ?? "—", 12, secondary: true)
        .monospacedDigit().at(319, 289, 25, 18, .trailing)

      Rectangle().fill(c.edge).at(15, 320, 332, 1)
      label("Quick apps", 12, bold: true).at(18, 327, 114, 17, .leading)
      ForEach(Array(model.quickApps.enumerated()), id: \.element.id) { index, app in
        tile(app).at(CGFloat(15 + index * 56), 354, 52, 57).disabled(!model.connected)
      }

      RoundedRectangle(cornerRadius: 10).fill(c.footer).at(15, 429, 332, 43)
      statusLabel.at(typing ? 24 : 26, typing ? 455 : 439, 278, typing ? 15 : 19, .leading)
      iconButton("ellipsis", "More options", fill: c.key) { bridge.showMore() }.at(310, 436, 29, 29)

      if typing {
        TextField("Text for the focused TV field", text: $presentation.draft)
          .themedField(c).font(.system(size: 12))
          .focused($focus, equals: .draft)
          .onSubmit { bridge.sendDraft() }.at(24, 432, 210, 22)
        Button("Send") { bridge.sendDraft() }
          .foregroundStyle(c.ink)
          .buttonStyle(RemoteButtonStyle(fill: c.key, edge: c.edge))
          .font(.system(size: 12)).disabled(presentation.sending).at(241, 432, 57, 22)
      }
    }
    .frame(width: TellyBarMainView.width, height: Self.height, alignment: .topLeading)
    .onAppear {
      volumeValue = Double(model.volume ?? 0)
    }
    .onChange(of: model.volume) { _, value in
      if !draggingVolume { volumeValue = Double(value ?? 0) }
    }
    .onChange(of: focus) { _, value in presentation.volumeFocused = value == .volume }
    .onChange(of: model.quickApps) { _, _ in bridge.updateIcons() }
    .onChange(of: model.connected) { _, _ in bridge.updateIcons() }
    .onChange(of: model.message) { _, _ in presentation.notice = nil }
    .onChange(of: typing) { _, value in
      if !value && focus == .draft { focus = nil }
    }
  }

  private var keys: some View {
    Group {
      key("arrow.uturn.backward", "Back", "BACK", 0, 0)
      key("chevron.up", "Up", "UP", 1, 0, nav: true)
      key("house", "Home", "HOME", 2, 0)
      key("chevron.left", "Left", "LEFT", 0, 1, nav: true)
      Button {
        bridge.run { try await model.enter() }
      } label: {
        Text("OK").font(.system(size: 12, weight: .bold)).foregroundStyle(c.onAccent)
      }
      .buttonStyle(RemoteButtonStyle(fill: c.ok, edge: c.edge)).help("OK")
      .at(110, 169, 79, 47)
      key("chevron.right", "Right", "RIGHT", 2, 1, nav: true)
      let playback =
        model.playState == "playing"
        ? ("pause.fill", "Pause")
        : model.playState == "paused" ? ("play.fill", "Play") : ("playpause.fill", "Play / Pause")
      iconButton(playback.0, playback.1, fill: c.key) { bridge.run { try await model.playback() } }
        .at(25, 221, 79, 47)
      key("chevron.down", "Down", "DOWN", 1, 2, nav: true)
      iconButton(
        "keyboard", "TV keyboard", fill: c.key, tint: model.textInputActive ? c.accent : c.ink
      ) {
        model.typingForced.toggle()
        if model.typingForced { DispatchQueue.main.async { focus = .draft } }
      }.at(195, 221, 79, 47)
      key("speaker.plus", "Volume up", "VOLUMEUP", 3, 0)
      key("speaker.minus", "Volume down", "VOLUMEDOWN", 3, 1)
      iconButton(
        "speaker.slash", model.muted ? "Unmute" : "Mute", fill: c.key,
        tint: model.muted ? c.accent : c.ink
      ) {
        bridge.run { try await model.press("MUTE") }
      }.at(282, 221, 55, 47)
    }
  }

  private func key(
    _ icon: String, _ name: String, _ command: String, _ column: Int, _ row: Int, nav: Bool = false
  ) -> some View {
    iconButton(icon, name, fill: nav ? c.nav : c.key) {
      bridge.run { try await model.press(command) }
    }
    .at(
      CGFloat(column == 3 ? 282 : 25 + 85 * column), CGFloat(117 + row * 52), column == 3 ? 55 : 79,
      47)
  }

  private func iconButton(
    _ icon: String, _ title: String, fill: Color, tint: Color? = nil,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: 13)).foregroundStyle(tint ?? c.ink)
    }
    .buttonStyle(RemoteButtonStyle(fill: fill, edge: c.edge))
    .accessibilityLabel(title).help(title)
  }

  private func tile(_ app: TVChoice) -> some View {
    let selected = model.appID == app.id
    return Button {
      bridge.open(app)
    } label: {
      VStack(spacing: 3) {
        Group {
          if let url = app.icon, let artwork = presentation.icons[url] {
            Image(nsImage: artwork).resizable().scaledToFit()
          } else {
            Image(systemName: "app").font(.system(size: 16))
          }
        }
        .frame(width: 33, height: 33)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        label(
          app.title == "Prime Video"
            ? "Prime" : app.title == "Developer Mode" ? "Dev Mode" : app.title, 9
        )
        .frame(height: 12)
      }.offset(y: 1.5).accessibilityHidden(true)
    }
    .buttonStyle(
      RemoteButtonStyle(
        fill: selected ? c.selected : c.tile, edge: selected ? c.accent : c.edge, radius: 10)
    )
    .accessibilityLabel(app.title)
    .help("Open \(app.title) or a matching media link from the clipboard.")
  }

  private var statusLabel: some View {
    let firstLine = status.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    let clipped =
      firstLine != status
      || (firstLine as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
        > 278
    return label(firstLine, 11, secondary: true).accessibilityLabel(status).help(
      clipped ? status : "")
  }

  private var currentApp: String {
    guard model.connected else { return "TV unavailable" }
    let name = model.appName ?? "TV"
    return model.playState.map { "\(name) · \($0)" } ?? name
  }

  private var connectionText: String {
    switch model.connection {
    case .connected: return "Connected"
    case .connecting: return "Connecting…"
    case .disconnected: return "Disconnected"
    }
  }

  private var powerLabel: String {
    model.connected ? "Turn TV off" : model.settings.mac.isEmpty ? "Connect to TV" : "Wake TV"
  }

  private func sendVolume() {
    let volume = Int(volumeValue.rounded())
    if model.volume != volume { bridge.run { try await model.setVolume(volume) } }
  }

  private func label(_ text: String, _ size: CGFloat, bold: Bool = false, secondary: Bool = false)
    -> some View
  {
    Text(text).font(.system(size: size, weight: bold ? .bold : .regular))
      .foregroundStyle(secondary ? c.secondary : c.ink).lineLimit(1).truncationMode(.tail)
  }
}

extension View {
  func themedField(_ colors: Palette) -> some View {
    textFieldStyle(.plain)
      .foregroundStyle(colors.ink)
      .tint(colors.accent)
      .padding(.horizontal, 7).padding(.vertical, 4)
      .background(colors.footer, in: RoundedRectangle(cornerRadius: 6))
      .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(colors.edge) }
  }

  func at(
    _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
    _ alignment: Alignment = .center
  ) -> some View {
    frame(width: width, height: height, alignment: alignment).offset(x: x, y: y)
  }
}
