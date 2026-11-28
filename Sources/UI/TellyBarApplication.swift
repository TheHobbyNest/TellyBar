import AppKit
import SwiftUI

@main
struct TellyBarApplication {
  @MainActor static func main() {
    if let passphrase = ProcessInfo.processInfo.environment["TELLYBAR_KEY_ASKPASS"] {
      FileHandle.standardOutput.write(Data((passphrase + "\n").utf8))
      return
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let controller = TellyBarController()
    app.delegate = controller
    withExtendedLifetime(controller) { app.run() }
  }
}

@MainActor
final class TellyBarController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
  let model = RemoteModel()
  private let presentation = RemotePresentation()
  private var item: NSStatusItem?
  private var monitor: Any?
  private let panel = NSPopover()

  func applicationDidFinishLaunching(_ notification: Notification) {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    self.item = item
    item.button?.image = NSImage(systemSymbolName: "tv", accessibilityDescription: "TellyBar")
    item.button?.toolTip = "Show TellyBar"
    item.button?.target = self
    item.button?.action = #selector(togglePanel)
    panel.behavior = .transient
    panel.delegate = self
    panel.contentViewController = NSHostingController(
      rootView: TellyBarMainView(model: model, presentation: presentation, bridge: self))
    panel.contentSize = NSSize(width: TellyBarMainView.width, height: TellyBarMainView.height)
    installMenu()
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let consumed = MainActor.assumeIsolated { self.map { $0.handleKey(event) == nil } ?? false }
      return consumed ? nil : event
    }
    if model.settings.address.isEmpty { showSettings() }
    model.start()
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    showPanel()
    return false
  }

  func applicationWillTerminate(_ notification: Notification) {
    if let monitor { NSEvent.removeMonitor(monitor) }
    if let item { NSStatusBar.system.removeStatusItem(item) }
    model.shutdown()
  }

  func popoverDidClose(_ notification: Notification) {
    presentation.volumeFocused = false
    presentation.tabsFocused = false
    presentation.updateIcons(model, visible: false)
  }

  @objc private func togglePanel() {
    if panel.isShown { panel.performClose(nil) } else { showPanel() }
  }

  private func showPanel() {
    guard !panel.isShown, let anchor = item?.button else { return }
    panel.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    NSApp.activate()
    panel.contentViewController?.view.window?.makeKey()
    updateIcons()
  }

  func updateIcons() {
    presentation.updateIcons(model, visible: panel.isShown && presentation.tab == .remote)
  }

  func run(_ work: @escaping @MainActor () async throws -> Void) {
    Task {
      do { try await work() } catch is CancellationError {} catch {
        presentation.notice = error.localizedDescription
      }
    }
  }

  func open(_ app: TVChoice) {
    let text = clipboard()
    run { try await self.model.open(app, clipboard: text) }
  }

  func power() {
    if !model.connected && model.settings.address.isEmpty {
      showSettings()
      return
    }
    run { try await self.model.power() }
  }

  func sendDraft() {
    guard !presentation.sending, !presentation.draft.isEmpty else { return }
    let text = presentation.draft
    presentation.draft = ""
    presentation.sending = true
    run {
      defer { self.presentation.sending = false }
      do {
        try await self.model.type(text)
        self.presentation.notice = "Text sent to the TV."
      } catch {
        self.presentation.draft = text + self.presentation.draft
        throw error
      }
    }
  }

  @objc func showSettings() {
    presentation.tab = .connection
    showPanel()
  }

  @objc func showAppOrder() {
    presentation.tab = .apps
    showPanel()
  }

  func showInputs() {
    run {
      try await self.model.refreshInputs()
      guard self.panel.isShown, self.presentation.tab == .remote else { return }
      let menu = NSMenu()
      for choice in self.model.inputs {
        menu.addItem(
          self.menuItem(choice.title) { self.run { try await self.model.switchInput(choice) } })
      }
      if menu.items.isEmpty {
        menu.addItem(withTitle: "No inputs available", action: nil, keyEquivalent: "")
      }
      self.show(menu, x: 249, below: 99)
    }
  }

  func showMore() {
    let menu = NSMenu()
    if model.connection == .disconnected && !model.settings.address.isEmpty {
      menu.addItem(
        menuItem("Reconnect") {
          self.run { try await self.model.reconnectManually() }
        })
      menu.addItem(.separator())
    }
    menu.addItem(
      withTitle: "Quit TellyBar", action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    show(menu, x: 306, below: 468)
  }

  private func show(_ menu: NSMenu, x: CGFloat, below top: CGFloat) {
    guard let view = panel.contentViewController?.view else { return }
    let bottom = TellyBarMainView.contentTop + top
    menu.popUp(
      positioning: nil,
      at: NSPoint(x: x, y: view.isFlipped ? bottom : view.bounds.height - bottom),
      in: view)
  }

  private func menuItem(_ text: String, handler: @escaping () -> Void) -> NSMenuItem {
    ActionMenuItem(text, handler)
  }

  private func installMenu() {
    let main = NSMenu()
    let app = NSMenu(title: "TellyBar")
    let settings = app.addItem(
      withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
    settings.target = self
    app.addItem(.separator())
    app.addItem(
      withTitle: "Quit TellyBar", action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(
      withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
    let television = NSMenu(title: "TV")
    let order = television.addItem(
      withTitle: "Edit App Order…", action: #selector(showAppOrder), keyEquivalent: "e")
    order.target = self
    let windows = NSMenu(title: "Window")
    windows.addItem(
      withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windows.addItem(
      withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    for menu in [app, edit, television, windows] {
      let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
      item.submenu = menu
      main.addItem(item)
    }
    NSApp.mainMenu = main
  }

  private func clipboard() -> String? {
    NSPasteboard.general.string(forType: .URL) ?? NSPasteboard.general.string(forType: .string)
  }

  private func handleKey(_ event: NSEvent) -> NSEvent? {
    guard panel.isShown, presentation.tab == .remote,
      let window = panel.contentViewController?.view.window,
      event.window === window
    else { return event }
    let modifiers = event.modifierFlags.intersection([.command, .control, .option])
    let key = event.charactersIgnoringModifiers?.lowercased()
    if presentation.tabsFocused && modifiers.isEmpty
      && [36, 49, 76, 123, 124].contains(event.keyCode)
    {
      return event
    }
    if modifiers == .command && key == "t" {
      if model.connected { model.typingForced.toggle() }
      return nil
    }
    if window.firstResponder is NSText {
      if event.keyCode == 53 && modifiers.isEmpty {
        window.makeFirstResponder(nil)
        return nil
      }
      return event
    }
    guard model.connected else { return event }
    if modifiers == .command {
      guard key == "v" else { return event }
      if let text = clipboard(), !text.isEmpty { run { try await self.model.paste(text) } }
      return nil
    }
    let arrowKeys: Set<UInt16> = [123, 124, 125, 126]
    if !modifiers.subtracting(.option).isEmpty || event.keyCode == 48 { return event }
    if (presentation.volumeFocused || window.firstResponder is NSSlider)
      && arrowKeys.contains(event.keyCode)
    {
      return event
    }
    if event.keyCode == 53 && model.typingForced {
      model.typingForced = false
      return nil
    }
    if [36, 49, 76].contains(event.keyCode), window.firstResponder is NSControl { return event }
    guard let action = binding(event, option: !modifiers.isEmpty) else { return event }
    if !event.isARepeat || model.pending < 3 { run(action) }
    return nil
  }

  private func binding(_ event: NSEvent, option: Bool) -> (@MainActor () async throws -> Void)? {
    let directions: [UInt16: String] = [
      123: "LEFT", 124: "RIGHT", 125: "DOWN", 126: "UP", 53: "BACK", 116: "CHANNELUP",
      121: "CHANNELDOWN",
    ]
    if let direction = directions[event.keyCode] {
      return { try await self.model.press(direction) }
    }
    if event.keyCode == 36 || event.keyCode == 76 { return { try await self.model.enter() } }
    if event.keyCode == 51 { return { try await self.model.backspace() } }
    guard let text = event.characters, !text.isEmpty,
      text.unicodeScalars.allSatisfy({
        !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
      })
    else { return nil }
    if model.textInputActive { return { try await self.model.type(text) } }
    if option { return nil }
    switch text.lowercased() {
    case " ": return { try await self.model.playback() }
    case "h": return { try await self.model.press("HOME") }
    case "m": return { try await self.model.press("MUTE") }
    case "+", "=": return { try await self.model.press("VOLUMEUP") }
    case "-", "_": return { try await self.model.press("VOLUMEDOWN") }
    case ",", "<": return { try await self.model.press("REWIND") }
    case ".", ">": return { try await self.model.press("FASTFORWARD") }
    case "0"..."9" where text.utf8.count == 1: return { try await self.model.press(text) }
    default: return nil
    }
  }
}

private final class ActionMenuItem: NSMenuItem {
  private let handler: () -> Void

  init(_ title: String, _ handler: @escaping () -> Void) {
    self.handler = handler
    super.init(title: title, action: #selector(invoke), keyEquivalent: "")
    target = self
  }

  required init(coder: NSCoder) { fatalError("Menu items are created in code.") }

  @objc private func invoke() { handler() }
}
