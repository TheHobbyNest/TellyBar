import SwiftUI

enum DeskTab: String, CaseIterable {
  case remote = "Remote"
  case connection = "Connection"
  case apps = "App Order"
  case shortcuts = "Shortcuts"
  case about = "About"
}

struct TellyBarMainView: View {
  static let width: CGFloat = 362
  static let contentTop: CGFloat = 49
  static let contentInset: CGFloat = 15
  static let height = contentTop + RemoteView.height

  let model: RemoteModel
  @Bindable var presentation: RemotePresentation
  let bridge: TellyBarController
  @Environment(\.colorScheme) private var scheme
  @State private var draft: SettingsDraft
  @FocusState private var focusedTab: DeskTab?

  init(model: RemoteModel, presentation: RemotePresentation, bridge: TellyBarController) {
    self.model = model
    self.presentation = presentation
    self.bridge = bridge
    _draft = State(initialValue: SettingsDraft(model: model))
  }

  var body: some View {
    let colors = Palette(dark: scheme == .dark)
    ZStack(alignment: .topLeading) {
      let contentWidth = Self.width - 2 * Self.contentInset
      tabBar.at(Self.contentInset, 10, contentWidth, 29)
      if presentation.tab != .remote {
        Rectangle().fill(colors.edge).at(Self.contentInset, 42, contentWidth, 1)
      }

      if presentation.tab == .remote {
        RemoteView(model: model, presentation: presentation, bridge: bridge)
          .at(0, Self.contentTop, Self.width, RemoteView.height, .topLeading)
      } else {
        let top = Self.contentTop + Self.contentInset
        Group {
          switch presentation.tab {
          case .remote: EmptyView()
          case .connection: ConnectionSettingsView(draft: draft)
          case .apps: AppOrderView(model: model)
          case .shortcuts: ShortcutsView()
          case .about: AboutView()
          }
        }
        .font(.system(size: 12))
        .at(Self.contentInset, top, contentWidth, Self.height - top, .topLeading)
      }
    }
    .frame(width: Self.width, height: Self.height, alignment: .topLeading)
    .foregroundStyle(colors.ink)
    .tint(colors.accent)
    .background(colors.surface)
    .onChange(of: focusedTab) { _, focused in presentation.tabsFocused = focused != nil }
    .onChange(of: presentation.tab) { _, tab in
      if focusedTab != nil { focusedTab = tab }
      presentation.volumeFocused = false
      bridge.updateIcons()
    }
  }

  private var tabBar: some View {
    let colors = Palette(dark: scheme == .dark)
    return HStack(spacing: 3) {
      ForEach(DeskTab.allCases, id: \.self) { tab in
        let selected = presentation.tab == tab
        let focused = focusedTab == tab
        Button {
          presentation.tab = tab
        } label: {
          Text(tab.rawValue)
            .font(.system(size: 10, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? colors.accent : colors.secondary)
            .lineLimit(1)
        }
        .buttonStyle(
          RemoteButtonStyle(
            fill: selected ? colors.selected : .clear,
            edge: selected ? colors.accent.opacity(0.45) : .clear, radius: 6)
        )
        .focused($focusedTab, equals: tab)
        .focusEffectDisabled()
        .overlay {
          if focused {
            RoundedRectangle(cornerRadius: 6).strokeBorder(colors.accent, lineWidth: 2)
              .allowsHitTesting(false)
          }
        }
        .accessibilityLabel(tab.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
    .padding(3)
    .background(colors.footer, in: RoundedRectangle(cornerRadius: 9))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("TellyBar tabs")
    .onMoveCommand { direction in
      guard let focusedTab, let index = DeskTab.allCases.firstIndex(of: focusedTab) else { return }
      let offset = direction == .left ? -1 : direction == .right ? 1 : 0
      let next = index + offset
      guard offset != 0 && DeskTab.allCases.indices.contains(next) else { return }
      let tab = DeskTab.allCases[next]
      presentation.tab = tab
      self.focusedTab = tab
    }
  }
}

private struct PanelActionButton: View {
  let title: String
  let colors: Palette
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title)
        .lineLimit(1)
        .padding(.horizontal, 12)
    }
    .foregroundStyle(colors.ink)
    .buttonStyle(RemoteButtonStyle(fill: colors.key, edge: colors.edge))
    .frame(height: 32)
  }
}

@MainActor @Observable
final class SettingsDraft {
  let model: RemoteModel
  var name: String
  var address: String
  var mac: String
  var passphrase: String
  var connectionStatus = ""
  var keyStatus: String
  var pairing = false
  var loadingKey = false

  init(model: RemoteModel) {
    self.model = model
    name = model.name
    address = model.settings.address
    mac = model.settings.mac
    passphrase = model.settings.passphrase ?? ""
    keyStatus = model.hasDeveloperKey ? "Developer key saved." : ""
  }
}

struct ConnectionSettingsView: View {
  private static let actionWidth: CGFloat = 132

  @Bindable var draft: SettingsDraft
  @Environment(\.colorScheme) private var scheme

  private var colors: Palette { Palette(dark: scheme == .dark) }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 9) {
        Text("TV connection").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
        field("TV name") { TextField("LG TV", text: $draft.name) }
        field("IP address") { TextField("192.168.1.100", text: $draft.address).onSubmit(pair) }
        field("MAC address") { TextField("Optional for wake", text: $draft.mac) }
        hint("Approve pairing on the TV. Add its MAC address to wake it.")
          .fixedSize(horizontal: false, vertical: true)
        footer(draft.connectionStatus, "Pair / Connect", disabled: draft.pairing, action: pair)
      }

      Rectangle().fill(colors.edge).frame(height: 1)

      VStack(alignment: .leading, spacing: 9) {
        Text("Developer Mode").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
        field("Passphrase") {
          SecureField("From Key Server", text: $draft.passphrase).onSubmit(fetchKey)
        }
        hint(
          "Turn on Key Server in the TV’s Developer Mode app and enter its passphrase."
        )
        .fixedSize(horizontal: false, vertical: true)
        footer(draft.keyStatus, "Get developer key", disabled: draft.loadingKey, action: fetchKey)
      }
    }
  }

  private func field<Editor: View>(_ title: String, @ViewBuilder editor: () -> Editor)
    -> some View
  {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(title).lineLimit(1).fixedSize(horizontal: true, vertical: false)
        .frame(width: 86, alignment: .leading)
      editor().themedField(colors).frame(width: 161).accessibilityLabel(title)
    }
  }

  private func footer(
    _ status: String, _ button: String, disabled: Bool, action: @escaping () -> Void
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      hint(status).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).help(status)
      PanelActionButton(title: button, colors: colors, action: action)
        .frame(width: Self.actionWidth)
        .disabled(disabled)
    }
  }

  private func hint(_ text: String) -> some View {
    Text(text).foregroundStyle(colors.secondary)
  }

  private func pair() {
    guard !draft.pairing else { return }
    draft.pairing = true
    draft.connectionStatus = "Connecting…"
    Task {
      defer { draft.pairing = false }
      do {
        try await draft.model.connect(address: draft.address, mac: draft.mac, name: draft.name)
        draft.connectionStatus = "Connected to \(draft.model.name)."
      } catch { draft.connectionStatus = error.localizedDescription }
    }
  }

  private func fetchKey() {
    guard !draft.loadingKey else { return }
    draft.loadingKey = true
    draft.keyStatus = "Getting developer key…"
    Task {
      defer { draft.loadingKey = false }
      do {
        try await draft.model.getDeveloperKey(address: draft.address, passphrase: draft.passphrase)
        draft.keyStatus = "Developer key saved."
      } catch { draft.keyStatus = error.localizedDescription }
    }
  }
}

struct AppOrderView: View {
  let model: RemoteModel
  @Environment(\.colorScheme) private var scheme
  @State private var selection: String?
  @State private var issue: String?
  private var selectedIndex: Int? { model.apps.firstIndex { $0.id == selection } }
  private var colors: Palette { Palette(dark: scheme == .dark) }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("The first six apps appear on the remote.")
        .foregroundStyle(colors.ink)
      List(selection: $selection) {
        ForEach(Array(model.apps.enumerated()), id: \.element.id) { index, app in
          let selected = selection == app.id
          Text("\(index + 1). \(app.title)")
            .tag(app.id)
            .foregroundStyle(selected ? colors.accent : colors.ink)
            .frame(height: 20, alignment: .leading)
            .listRowBackground(selected ? colors.selected : colors.surface)
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .clipShape(RoundedRectangle(cornerRadius: 11))
      .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(colors.edge) }
      .frame(height: 290)
      HStack(spacing: 10) {
        PanelActionButton(title: "Move Up", colors: colors) { move(-1) }
          .disabled((selectedIndex ?? 0) == 0)
        PanelActionButton(title: "Move Down", colors: colors) { move(1) }.disabled(
          selectedIndex.map { $0 >= model.apps.count - 1 } ?? true)
        PanelActionButton(title: "Refresh", colors: colors, action: refresh)
          .disabled(!model.connected)
      }
      if let issue {
        Text(issue).foregroundStyle(colors.secondary).font(.system(size: 11)).lineLimit(1).help(
          issue)
      }
    }
    .onAppear { refresh() }
  }

  private func move(_ offset: Int) {
    guard let selection else { return }
    do {
      try model.moveApp(selection, by: offset)
      issue = nil
    } catch { issue = error.localizedDescription }
  }

  private func refresh() {
    guard model.connected else { return }
    Task {
      do {
        try await model.refreshApps()
        issue = nil
      } catch { issue = error.localizedDescription }
    }
  }
}

struct ShortcutsView: View {
  @Environment(\.colorScheme) private var scheme
  private let rows = [
    ("Navigate · Select · Back", "↑ ↓ ← →  ·  Return  ·  Esc / ⌫"),
    ("Home · Play or pause", "H  ·  Space"),
    ("Volume · Mute", "+ / −  ·  M"),
    ("Rewind · Fast-forward", ",  ·  ."),
    ("TV keyboard · Paste to TV", "⌘T  ·  ⌘V"),
    ("Channels · Number keys", "PgUp / PgDn  ·  0–9"),
  ]

  var body: some View {
    let colors = Palette(dark: scheme == .dark)
    VStack(spacing: 8) {
      ForEach(rows.indices, id: \.self) { index in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(rows[index].0).frame(maxWidth: .infinity, alignment: .leading)
          Text(rows[index].1).foregroundStyle(colors.accent)
            .fixedSize(horizontal: true, vertical: false)
        }.frame(minHeight: 20, alignment: .topLeading)
      }
    }
  }
}

struct AboutView: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let colors = Palette(dark: scheme == .dark)
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 11) {
        Image(nsImage: NSApp.applicationIconImage)
          .resizable().scaledToFit().frame(width: 40, height: 40)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text("TellyBar").font(.system(size: 15, weight: .semibold))
          if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String
          {
            Text("Version \(version)").foregroundStyle(colors.secondary).font(.system(size: 11))
          }
        }
      }
      Text(
        "Control an LG webOS TV from your Mac’s menu bar. Adjust volume, switch inputs, and open your streaming apps or a copied media link."
      )
      .lineSpacing(4)
      .fixedSize(horizontal: false, vertical: true)
      Text("© 2026 TellyBar contributors · Apache 2.0").foregroundStyle(colors.secondary)
      if let website = URL(string: "https://www.thehobbynest.com/") {
        Link("The Hobby Nest", destination: website).foregroundStyle(colors.accent)
      }

      Rectangle().fill(colors.edge).frame(height: 1).padding(.vertical, 2)

      VStack(alignment: .leading, spacing: 8) {
        Text(
          "If TellyBar makes your day a little easier, a coffee helps me keep it going and build more open-source tools."
        )
        .foregroundStyle(colors.secondary)
        .lineSpacing(4)
        .fixedSize(horizontal: false, vertical: true)
        if let koFi = URL(string: "https://ko-fi.com/hobbynest") {
          Link(destination: koFi) {
            HStack(spacing: 6) {
              Text("❤️").accessibilityHidden(true)
              Text("Support my work on Ko-fi").fontWeight(.semibold)
            }
          }
          .foregroundStyle(colors.accent)
        }
      }
    }
  }
}
