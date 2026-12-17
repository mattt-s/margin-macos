import AVFoundation
import AppKit
import Carbon
import Combine
import SwiftUI

private let signature: OSType = 0x4D52_474E

extension NSWindow {
  func handleWindowShortcut(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, attachedSheet == nil,
          event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
    else { return false }
    switch event.charactersIgnoringModifiers?.lowercased() {
    case "m" where styleMask.contains(.miniaturizable):
      if !event.isARepeat { miniaturize(nil) }
    case "w":
      if !event.isARepeat {
        if self is InputPanel { orderOut(nil) } else { performClose(nil) }
      }
    default: return false
    }
    return true
  }
}

final class SettingsWindow: NSWindow {
  override func sendEvent(_ event: NSEvent) {
    if !handleWindowShortcut(event) { super.sendEvent(event) }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    handleWindowShortcut(event) || super.performKeyEquivalent(with: event)
  }
}

final class InputPanel: NSPanel {
  var dismissed: (() -> Void)?
  private var monitors: [Any] = []

  func watchOutsideClicks() {
    guard monitors.isEmpty else { return }
    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    if let global = NSEvent.addGlobalMonitorForEvents(
      matching: clicks,
      handler: { [weak self] event in
        self?.dismissIfOutside(event)
      })
    {
      monitors.append(global)
    }
    if let local = NSEvent.addLocalMonitorForEvents(
      matching: clicks,
      handler: { [weak self] event in
        self?.dismissIfOutside(event)
        return event
      })
    {
      monitors.append(local)
    }
  }

  private func dismissIfOutside(_ event: NSEvent) {
    guard isVisible, event.window !== self else { return }
    let point =
      event.window?.convertPoint(toScreen: event.locationInWindow)
      ?? event.locationInWindow
    if !frame.contains(point) { orderOut(nil) }
  }

  override func sendEvent(_ event: NSEvent) {
    if handleWindowShortcut(event) { return }
    if event.type == .keyDown, event.keyCode == UInt16(kVK_Escape),
      (firstResponder as? NSTextInputClient)?.hasMarkedText() != true
    {
      orderOut(nil)
      return
    }
    super.sendEvent(event)
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if handleWindowShortcut(event) { return true }
    let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
    if event.type == .keyDown, modifiers == .command {
      let action: Selector
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "a": action = #selector(NSResponder.selectAll(_:))
      case "c": action = #selector(NSText.copy(_:))
      case "v": action = #selector(NSText.paste(_:))
      default: return super.performKeyEquivalent(with: event)
      }
      if firstResponder?.tryToPerform(action, with: self) == true { return true }
    }
    return super.performKeyEquivalent(with: event)
  }

  override func orderOut(_ sender: Any?) {
    monitors.forEach { NSEvent.removeMonitor($0) }
    monitors.removeAll()
    super.orderOut(sender)
    dismissed?()
  }
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate {
  let model: Reader
  init(model: Reader) { self.model = model }
  let panel = InputPanel(
    contentRect: .zero, styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered,
    defer: false)
  let settings = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 440, height: 150), styleMask: [.titled, .closable],
    backing: .buffered, defer: false)
  let preferences = SettingsWindow(
    contentRect: NSRect(x: 0, y: 0, width: 980, height: 690),
    styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
  lazy var study = StudyBook(reader: model)
  private var studyWindow: NSWindow?
  @objc func showStudy() {
    panel.orderOut(nil)
    NSApp.activate(ignoringOtherApps: true)
    if studyWindow == nil {
      let window = StudyWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 820),
        styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
      window.styleMask.insert(.fullSizeContentView)
      window.titleVisibility = .hidden
      window.titlebarAppearsTransparent = true
      window.title = model.t("Daily study", "每日学习")
      window.collectionBehavior = [.fullScreenPrimary]
      window.isReleasedWhenClosed = false
      window.delegate = self
      window.contentView = NSHostingView(rootView: StudyView(book: study, reader: model, speech: model.speech,
        showStorage: { [weak self] in self?.presentSettings(showStorage: true) }))
      window.center()
      studyWindow = window
    }
    if studyWindow?.isMiniaturized == true { studyWindow?.deminiaturize(nil) }
    studyWindow?.makeKeyAndOrderFront(nil)
  }
  let feedback = NSTextField(wrappingLabelWithString: "")
  let record = NSButton(title: "录入快捷键", target: nil, action: nil)
  var statusItem: NSStatusItem!
  var hotKey: EventHotKeyRef?
  var handler: EventHandlerRef?
  var recorder: Any?
  private var languageObserver: AnyCancellable?
  var shortcutName = ""

  func applicationDidFinishLaunching(_ notification: Notification) {
    let menu = NSMenu()
    menu.addItem(withTitle: "打开输入框", action: #selector(showInput), keyEquivalent: "").target = self
    menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: "").target = self
    menu.addItem(withTitle: "每日学习…", action: #selector(showStudy), keyEquivalent: "").target = self
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "退出 Margin", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    if let button = statusItem.button {
      if let url = Bundle.main.url(forResource: "Margin", withExtension: "icns"),
        let icon = NSImage(contentsOf: url)
      {
        icon.size = NSSize(width: 20, height: 20)
        button.image = icon
      } else {
        button.title = "Margin"
      }
      button.toolTip = "Margin"
      button.setAccessibilityLabel("Margin")
    }
    statusItem.menu = menu
    languageObserver = model.$prefs.map(\.uiLanguage).removeDuplicates().sink { [weak self] code in
      guard let self else { return }
      let chinese = code == "zh-CN"
      menu.items[0].title = chinese ? "打开输入框" : "Open input"
      menu.items[1].title = chinese ? "设置…" : "Settings…"
      menu.items[2].title = chinese ? "每日学习…" : "Daily study…"
      self.studyWindow?.title = chinese ? "每日学习" : "Daily study"
      menu.items.last?.title = chinese ? "退出 Margin" : "Quit Margin"
      self.preferences.title = chinese ? "Margin · 设置" : "Margin · Settings"
      self.settings.title = chinese ? "Margin · 快捷键设置" : "Margin · Global shortcut"
      self.record.title = chinese ? "录入快捷键" : "Record shortcut"
    }

    preferences.collectionBehavior = [.fullScreenPrimary]
    preferences.isReleasedWhenClosed = false
    preferences.minSize = NSSize(width: 620, height: 460)
    preferences.center()
    preferences.delegate = self
    panel.dismissed = { [weak self] in self?.model.reset() }
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
    settings.isReleasedWhenClosed = false
    settings.delegate = self
    record.target = self
    record.action = #selector(startRecording)
    layout([feedback, record], in: settings)
    settings.center()

    panel.title = "Margin"
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.titlebarSeparatorStyle = .none
    panel.isMovable = true
    let toolbar = NSToolbar(identifier: "MarginPopup")
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    panel.toolbarStyle = .unified
    panel.toolbar = toolbar
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      panel.standardWindowButton(button)?.isHidden = true
    }
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true

    model.resize = { [weak self] in
      guard let self, self.panel.isVisible, !self.model.selected.isEmpty else { return }
      if self.panel.frame.height < 150 { self.sizePanel(150) }
    }
    model.close = { [weak self] in self?.panel.orderOut(nil) }
    model.settings = { [weak self] in self?.showSettings() }
    model.record = { [weak self] in
      self?.settings.makeKeyAndOrderFront(nil)
      self?.startRecording()
    }
    var event = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let installed = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, context in
        guard let event, let context else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        let err = GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
          MemoryLayout<EventHotKeyID>.size, nil, &id)
        guard err == noErr, id.signature == signature, id.id == 1 else {
          return OSStatus(eventNotHandledErr)
        }
        let app = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
        if app.recorder == nil { app.openInput(pasteboard: .general) }
        return noErr
      }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)

    let saved = UserDefaults.standard.dictionary(forKey: "shortcut")
    let code = saved?["code"] as? UInt32 ?? UInt32(kVK_ANSI_M)
    let mods = saved?["mods"] as? UInt32 ?? UInt32(controlKey | optionKey)
    let name = saved?["name"] as? String ?? "⌃⌥M"
    if installed != noErr || !bind(code, mods, name) {
      feedback.stringValue = model.t(
        "Shortcut unavailable. Choose another combination.", "快捷键注册失败，请选择其他组合。")
    }
    showStudy()
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    showStudy()
    return false
  }

  private let popupSettings = NSToolbarItem.Identifier("MarginPopupSettings")
  private let popupClose = NSToolbarItem.Identifier("MarginPopupClose")

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [.flexibleSpace, popupSettings, popupClose]
  }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarDefaultItemIdentifiers(toolbar)
  }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
               willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
    guard id == popupSettings || id == popupClose else { return nil }
    let settings = id == popupSettings
    let item = NSToolbarItem(itemIdentifier: id)
    item.label = settings ? model.t("Settings", "设置") : model.t("Close", "关闭")
    item.image = NSImage(systemSymbolName: settings ? "gearshape" : "xmark",
                         accessibilityDescription: item.label)
    item.target = self
    item.action = settings ? #selector(showSettings) : #selector(closePopup)
    return item
  }

  @objc private func closePopup() { panel.orderOut(nil) }

  func layout(_ views: [NSView], in window: NSWindow) {
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false
    let content = window.contentView!
    content.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
      stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
    ])
    for view in views where view is NSTextField {
      view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
  }

  func bind(_ code: UInt32, _ mods: UInt32, _ name: String) -> Bool {
    var next: EventHotKeyRef?
    let err = RegisterEventHotKey(
      code, mods, EventHotKeyID(signature: signature, id: 1), GetApplicationEventTarget(), 0, &next)
    guard err == noErr else { return false }
    if let hotKey { UnregisterEventHotKey(hotKey) }
    hotKey = next
    model.shortcut = name
    shortcutName = name
    feedback.stringValue = model.t("Current shortcut  ", "当前快捷键  ") + name
    return true
  }

  @objc func showSettings() { presentSettings(showStorage: false) }

  private func presentSettings(showStorage: Bool) {
    panel.orderOut(nil)
    NSApp.activate(ignoringOtherApps: true)

    preferences.contentView = NSHostingView(rootView: SettingsView(m: model, speech: model.speech, showStorage: showStorage))
    if preferences.isMiniaturized { preferences.deminiaturize(nil) }
    preferences.makeKeyAndOrderFront(nil)
  }
  func stopRecording() {
    if let recorder { NSEvent.removeMonitor(recorder) }
    recorder = nil
  }
  /// Our windows that are full screen. Margin lives in the menu bar as an accessory app, which has no
  /// menu bar of its own, so full screen would never reveal the menu bar and title bar at the top edge.
  /// While a window is full screen Margin becomes a regular app with a main menu, like other apps.
  private var fullScreenWindows = Set<ObjectIdentifier>()

  func windowWillEnterFullScreen(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    fullScreenWindows.insert(ObjectIdentifier(window))
    updateFullScreenPresence()
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    fullScreenWindows.remove(ObjectIdentifier(window))
    updateFullScreenPresence()
  }

  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    fullScreenWindows.remove(ObjectIdentifier(window))
    updateFullScreenPresence()
  }

  private func updateFullScreenPresence() {
    if fullScreenWindows.isEmpty {
      guard NSApp.activationPolicy() != .accessory else { return }
      NSApp.mainMenu = NSMenu()
      NSApp.setActivationPolicy(.accessory)
      if let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain && $0 !== panel }) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
      }
    } else {
      NSApp.mainMenu = makeMainMenu()
      if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }
  }

  private func makeMainMenu() -> NSMenu {
    let t = model.t
    func item(_ title: String, _ action: Selector?, _ key: String = "",
              _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
      item.keyEquivalentModifierMask = modifiers
      item.target = target
      return item
    }
    func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
      let menu = NSMenu(title: title)
      items.forEach(menu.addItem)
      let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      item.submenu = menu
      return item
    }
    let main = NSMenu()
    main.addItem(submenu("Margin", [
      item(t("Settings…", "设置…"), #selector(showSettings), ",", target: self),
      item(t("Daily study…", "每日学习…"), #selector(showStudy), target: self),
      .separator(),
      item(t("Hide Margin", "隐藏 Margin"), #selector(NSApplication.hide(_:)), "h"),
      item(t("Hide Others", "隐藏其他"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
      item(t("Show All", "全部显示"), #selector(NSApplication.unhideAllApplications(_:))),
      .separator(),
      item(t("Quit Margin", "退出 Margin"), #selector(NSApplication.terminate(_:)), "q"),
    ]))
    main.addItem(submenu(t("Edit", "编辑"), [
      item(t("Undo", "撤销"), Selector(("undo:")), "z"),
      item(t("Redo", "重做"), Selector(("redo:")), "z", [.command, .shift]),
      .separator(),
      item(t("Cut", "剪切"), #selector(NSText.cut(_:)), "x"),
      item(t("Copy", "拷贝"), #selector(NSText.copy(_:)), "c"),
      item(t("Paste", "粘贴"), #selector(NSText.paste(_:)), "v"),
      item(t("Select All", "全选"), #selector(NSText.selectAll(_:)), "a"),
    ]))
    let window = submenu(t("Window", "窗口"), [
      item(t("Minimize", "最小化"), #selector(NSWindow.performMiniaturize(_:)), "m"),
      item(t("Exit Full Screen", "退出全屏"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
    ])
    main.addItem(window)
    NSApp.windowsMenu = window.submenu
    return main
  }

  func windowWillClose(_ notification: Notification) {
    if let window = notification.object as? NSWindow, fullScreenWindows.remove(ObjectIdentifier(window)) != nil {
      DispatchQueue.main.async { [weak self] in self?.updateFullScreenPresence() }
    }
    if notification.object as? NSWindow === studyWindow { study.cancel() }
    if notification.object as? NSWindow === preferences {
      model.speech.stop()
    }
    stopRecording()
  }
  func windowDidResignKey(_ notification: Notification) {
    if recorder != nil {
      stopRecording()
      feedback.stringValue = model.t("Current shortcut  ", "当前快捷键  ") + shortcutName
    }
  }
  @objc func startRecording() {
    stopRecording()
    feedback.stringValue = model.t(
      "Press a letter or number with Control or Command. Esc cancels.",
      "按下含 ⌃ 或 ⌘ 的字母或数字组合键。Esc 取消。")
    recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      if event.keyCode == UInt16(kVK_Escape) {
        self.stopRecording()
        self.feedback.stringValue =
          self.model.t("Current shortcut  ", "当前快捷键  ") + self.shortcutName
        return nil
      }
      let flags = event.modifierFlags
      guard flags.contains(.control) || flags.contains(.command),
        let key = event.charactersIgnoringModifiers?.uppercased(), key.count == 1,
        key.range(of: "^[A-Z0-9]$", options: .regularExpression) != nil
      else {
        NSSound.beep()
        return nil
      }
      var mods: UInt32 = 0
      var name = ""
      for (flag, mask, symbol) in [
        (NSEvent.ModifierFlags.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
        (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘"),
      ] where flags.contains(flag) {
        mods |= UInt32(mask)
        name += symbol
      }
      name += key
      if self.bind(UInt32(event.keyCode), mods, name) {
        UserDefaults.standard.set(
          ["code": UInt32(event.keyCode), "mods": mods, "name": name], forKey: "shortcut")
        self.stopRecording()
      } else {
        self.feedback.stringValue = self.model.t(
          "Shortcut unavailable. Try another combination or press Esc.", "这个组合键不可用，请换一个。Esc 取消。")
      }
      return nil
    }
  }

  private func installPopupContent() {
    let root = NSView()
    panel.contentView = root
    guard let layout = panel.contentLayoutGuide as? NSLayoutGuide else { return }

    let brand = NSTextField(labelWithString: "Margin")
    let font = NSFont.systemFont(ofSize: 27, weight: .semibold)
    let descriptor = (font.fontDescriptor.withDesign(.serif) ?? font.fontDescriptor)
      .withSymbolicTraits(.italic)
    brand.font = NSFont(descriptor: descriptor, size: 27) ?? font
    brand.textColor = .labelColor
    brand.isSelectable = false
    let titleContent = NSView()
    titleContent.addSubview(brand)
    brand.translatesAutoresizingMaskIntoConstraints = false

    let header: NSView
    let overlap: CGFloat
    if #available(macOS 26.0, *) {
      let glass = NSGlassEffectView()
      glass.style = .clear
      glass.tintColor = NSColor(srgbRed: 0.65, green: 0.83, blue: 0.95, alpha: 0.28)
      glass.cornerRadius = 14
      glass.contentView = titleContent
      header = glass
      overlap = glass.cornerRadius
    } else {
      let material = NSVisualEffectView()
      material.material = .titlebar
      material.blendingMode = .behindWindow
      material.autoresizesSubviews = true
      titleContent.frame = material.bounds
      titleContent.autoresizingMask = [.width, .height]
      material.addSubview(titleContent)
      header = material
      overlap = 0
    }

    let body = NSHostingView(rootView: Popup(
      m: model, speech: model.speech, height: { [weak self] in self?.sizePanel($0) }))
    // sizePanel owns window growth and preserves the top edge while results stream.
    body.sizingOptions = []
    root.addSubview(header)
    root.addSubview(body)
    header.translatesAutoresizingMaskIntoConstraints = false
    body.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: root.topAnchor),
      // Cover the lower glass rim with the opaque body for a continuous window edge.
      header.bottomAnchor.constraint(equalTo: layout.topAnchor, constant: overlap),
      header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      brand.leadingAnchor.constraint(equalTo: titleContent.leadingAnchor, constant: 14),
      brand.centerYAnchor.constraint(equalTo: titleContent.centerYAnchor, constant: -overlap / 2),
      body.topAnchor.constraint(equalTo: layout.topAnchor),
      body.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      body.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
    ])
  }

  @objc func showInput() { openInput(pasteboard: nil) }

  func openInput(pasteboard: NSPasteboard?) {
    guard model.prefs.enabled else {
      NSSound.beep()
      return
    }
    settings.orderOut(nil)
    preferences.orderOut(nil)
    model.reset()
    model.input = pasteboard?.string(forType: .string) ?? ""
    installPopupContent()
    let point = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
    else { return }
    let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 8)
    let width = min(410, bounds.width)
    let x = max(bounds.minX, min(point.x - width / 2, bounds.maxX - width))
    let top = min(bounds.maxY, max(bounds.minY + min(380, bounds.height), point.y))
    panel.setFrame(NSRect(x: x, y: top - 120, width: width, height: 120), display: true)
    panel.orderFrontRegardless()
    panel.makeKey()

    panel.watchOutsideClicks()
  }
  func sizePanel(_ desired: CGFloat) {
    guard panel.isVisible, let screen = panel.screen else { return }
    let f = panel.frame
    let h = min(max(125, desired), 560, max(125, f.maxY - screen.visibleFrame.minY - 8))
    guard abs(f.height - h) > 1 else { return }
    panel.setFrame(NSRect(x: f.minX, y: f.maxY - h, width: f.width, height: h), display: true)
  }
  @objc func wake() { model.speech.checkIdle(); model.client.engine.checkIdle() }
  func applicationWillTerminate(_ notification: Notification) {
    model.downloadTask?.cancel()
    model.client.engine.stop()
    model.speech.releaseHelper()
    StudySheetWriter.shared.sync {}
  }
}
