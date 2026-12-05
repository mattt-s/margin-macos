import AVFoundation
import AppKit
import Carbon
import WebKit

private let signature: OSType = 0x4D52_474E

final class InputPanel: NSPanel {
  var dismissed: (() -> Void)?
  private var monitors: [Any] = []

  private var mouseDownEvent: NSEvent?

  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown: mouseDownEvent = event
    case .leftMouseUp: mouseDownEvent = nil
    default: break
    }
    super.sendEvent(event)
  }

  func dragFromHeader() {
    guard isVisible, let event = mouseDownEvent, NSEvent.pressedMouseButtons & 1 != 0 else { return }
    mouseDownEvent = nil
    performDrag(with: event)
  }

  func watchOutsideClicks() {
    guard monitors.isEmpty else { return }
    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    if let global = NSEvent.addGlobalMonitorForEvents(
      matching: clicks,
      handler: { [weak self] _ in
        self?.orderOut(nil)
      })
    {
      monitors.append(global)
    }
    if let local = NSEvent.addLocalMonitorForEvents(
      matching: clicks,
      handler: { [weak self] event in
        if let self, event.window !== self && !self.frame.contains(NSEvent.mouseLocation) {
          self.orderOut(nil)
        }
        return event
      })
    {
      monitors.append(local)
    }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
    if event.type == .keyDown, modifiers == .command {
      let action: Selector
      switch event.charactersIgnoringModifiers?.lowercased() {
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
    mouseDownEvent = nil
    super.orderOut(sender)
    dismissed?()
  }
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate,
  WKScriptMessageHandler, AVAudioPlayerDelegate
{
  let panel = InputPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: false)
  let settings = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 440, height: 150), styleMask: [.titled, .closable],
    backing: .buffered, defer: false)
  let preferences = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 980, height: 690),
    styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
  let web: WKWebView = {
    let config = WKWebViewConfiguration()
    config.mediaTypesRequiringUserActionForPlayback = []
    return WKWebView(frame: .zero, configuration: config)
  }()
  var server: AssetServer?
  var appURL: URL?
  var player: AVAudioPlayer?
  var playingID: String?
  func finishAudio(_ ok: Bool) {
    guard let id = playingID else { return }
    player = nil
    playingID = nil
    web.callAsyncJavaScript(
      "desktop.playbackEnded(id,ok)", arguments: ["id": id, "ok": ok], in: nil, in: .page
    ) { _ in }
  }
  func audioPlayerDidFinishPlaying(_ audio: AVAudioPlayer, successfully flag: Bool) {
    if player === audio { finishAudio(flag) }
  }
  func audioPlayerDecodeErrorDidOccur(_ audio: AVAudioPlayer, error: Error?) {
    if player === audio { finishAudio(false) }
  }
  var idleTimer: Timer?
  var ready = false
  var enabled = true
  let feedback = NSTextField(wrappingLabelWithString: "")
  let record = NSButton(title: "录入快捷键", target: nil, action: nil)
  var statusItem: NSStatusItem!
  var hotKey: EventHotKeyRef?
  var handler: EventHandlerRef?
  var recorder: Any?
  var shortcutName = ""

  func applicationDidFinishLaunching(_ notification: Notification) {
    let menu = NSMenu()
    menu.addItem(withTitle: "打开输入框", action: #selector(showInput), keyEquivalent: "").target = self
    menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: "").target = self
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "退出 Margin", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    if let button = statusItem.button {
      if let url = Bundle.main.url(forResource: "Margin", withExtension: "icns"),
         let icon = NSImage(contentsOf: url) {
        icon.size = NSSize(width: 20, height: 20)
        button.image = icon
      } else {
        button.title = "Margin"
      }
      button.toolTip = "Margin"
      button.setAccessibilityLabel("Margin")
    }
    statusItem.menu = menu

    preferences.title = "Margin · 设置"
    preferences.isReleasedWhenClosed = false
    preferences.minSize = NSSize(width: 620, height: 460)
    preferences.center()
    preferences.delegate = self
    panel.dismissed = { [weak self] in self?.web.evaluateJavaScript("window.closeLookup?.()") }
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
    settings.title = "Margin · 快捷键设置"
    settings.isReleasedWhenClosed = false
    settings.delegate = self
    record.target = self
    record.action = #selector(startRecording)
    layout([feedback, record], in: settings)
    settings.center()

    panel.title = "Margin"
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    web.underPageBackgroundColor = .clear
    web.setValue(false, forKey: "drawsBackground")
    web.navigationDelegate = self
    web.configuration.userContentController.add(self, name: "panel")
    panel.contentView = web
    panel.initialFirstResponder = web
    do {
      let assets = try AssetServer(root: Bundle.main.resourceURL!.appendingPathComponent("web"))
      server = assets
      assets.start { outcome in
        switch outcome {
        case .success(let url):
          self.appURL = url
          self.web.load(URLRequest(url: url))
        case .failure(let error): NSAlert(error: error).runModal()
        }
      }
    } catch { NSAlert(error: error).runModal() }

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
        if app.recorder == nil { app.showInput() }
        return noErr
      }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)

    let saved = UserDefaults.standard.dictionary(forKey: "shortcut")
    let code = saved?["code"] as? UInt32 ?? UInt32(kVK_ANSI_M)
    let mods = saved?["mods"] as? UInt32 ?? UInt32(controlKey | optionKey)
    let name = saved?["name"] as? String ?? "⌃⌥M"
    if installed != noErr || !bind(code, mods, name) {
      feedback.stringValue = "快捷键注册失败，请选择其他组合。"
    }
    if saved == nil || hotKey == nil { showSettings() }
  }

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
    shortcutName = name
    feedback.stringValue = "当前快捷键  " + name
    return true
  }

  @objc func showSettings() {
    panel.orderOut(nil)
    NSApp.activate(ignoringOtherApps: true)
    preferences.contentView = web
    preferences.makeKeyAndOrderFront(nil)
    if ready { web.evaluateJavaScript("openSettings()") }
  }
  func stopRecording() {
    if let recorder { NSEvent.removeMonitor(recorder) }
    recorder = nil
  }
  func windowWillClose(_ notification: Notification) {
    if notification.object as? NSWindow === preferences {
      web.evaluateJavaScript("window.desktop?.stop()")
    }
    stopRecording()
  }
  func windowDidResignKey(_ notification: Notification) {
    if recorder != nil {
      stopRecording()
      feedback.stringValue = "当前快捷键  " + shortcutName
    }
  }
  @objc func startRecording() {
    stopRecording()
    feedback.stringValue = "按下含 ⌃ 或 ⌘ 的字母或数字组合键。Esc 取消。"
    recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      if event.keyCode == UInt16(kVK_Escape) {
        self.stopRecording()
        self.feedback.stringValue = "当前快捷键  " + self.shortcutName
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
        self.feedback.stringValue = "这个组合键不可用，请换一个。Esc 取消。"
      }
      return nil
    }
  }

  @objc func showInput() {
    guard enabled else {
      NSSound.beep()
      return
    }
    settings.orderOut(nil)
    preferences.orderOut(nil)
    panel.contentView = web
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
    focusInput()
    panel.watchOutsideClicks()
  }

  func focusInput() {
    panel.makeFirstResponder(web)
    if ready { web.evaluateJavaScript("openInput()") }
  }

  @objc func wake() { if ready { web.evaluateJavaScript("desktop.checkIdle()") } }

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    guard let url = action.request.url, let appURL else {
      decisionHandler(.cancel)
      return
    }
    let allowed =
      url.scheme == appURL.scheme && url.host == appURL.host && url.port == appURL.port
      && url.path.hasPrefix("/" + (server?.token ?? "") + "/")
    decisionHandler(allowed || url.absoluteString == "about:blank" ? .allow : .cancel)
  }
  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.path == appURL?.path,
      let body = message.body as? [String: Any], let action = body["action"] as? String
    else { return }
    switch action {
    case "ready":
      ready = true
      if preferences.isVisible {
        web.evaluateJavaScript("openSettings()")
      } else if panel.isVisible {
        focusInput()
      }
    case "enabled":
      enabled = body["value"] as? Bool ?? true
      if !enabled && panel.isVisible { panel.orderOut(nil) }
    case "stopAudio":
      player?.stop()
      player = nil
      playingID = nil
    case "playAudio":
      guard let id = body["id"] as? String, let value = body["value"] as? String else { return }
      player?.stop()
      playingID = id
      guard let bytes = Data(base64Encoded: value), let audio = try? AVAudioPlayer(data: bytes)
      else {
        finishAudio(false)
        return
      }
      player = audio
      audio.delegate = self
      if !audio.play() { finishAudio(false) }
    case "deadline":
      idleTimer?.invalidate()
      idleTimer = nil
      if let milliseconds = body["value"] as? Double {
        let timer = Timer(
          fire: Date(timeIntervalSince1970: milliseconds / 1000), interval: 0, repeats: false
        ) { [weak self] _ in self?.wake() }
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
      }
    case "shortcut":
      settings.makeKeyAndOrderFront(nil)
      feedback.stringValue = "当前快捷键  " + shortcutName
    case "dragHeader": panel.dragFromHeader()
    case "close": panel.orderOut(nil)
    case "settings": showSettings()
    case "result":
      guard panel.isVisible, let screen = panel.screen else { return }
      let f = panel.frame
      let height = min(
        560, f.maxY - screen.visibleFrame.minY - 8, max(130, body["value"] as? Double ?? 130))
      panel.setFrame(
        NSRect(x: f.minX, y: f.maxY - height, width: f.width, height: height), display: true)
    default: break
    }
  }
}
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let delegate = AppDelegate()
application.delegate = delegate
application.run()
