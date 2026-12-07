import AppKit
import Carbon
import SwiftUI

func footprint(_ pid: Int32) -> UInt64 {
  var usage = rusage_info_v4()
  let status = withUnsafeMutablePointer(to: &usage) { ptr in
    ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
      proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
    }
  }
  return status == 0 ? usage.ri_phys_footprint : 0
}
@MainActor func waitFor(_ condition: () -> Bool, seconds: Double = 45) async throws {
  let end = Date().addingTimeInterval(seconds)
  while !condition() {
    if Date() > end { throw MarginError("Verification timed out.") }
    try await Task.sleep(nanoseconds: 50_000_000)
  }
}
@MainActor func runTest() async throws {
  let dir = URL(fileURLWithPath: CommandLine.arguments[1])
  let model = try Reader(cache: CacheStore(directory: dir))
  let delegate = AppDelegate(model: model)
  defer {
    delegate.panel.orderOut(nil)
    delegate.preferences.orderOut(nil)
    model.speech.releaseHelper()
  }
  delegate.applicationDidFinishLaunching(
    Notification(name: NSApplication.didFinishLaunchingNotification))
  model.prefs.speechIdleMinutes = 0.5
  model.prefs.ollamaUrl = CommandLine.arguments[2]
  model.prefs.model = "margin-fixture"
  delegate.showSettings()
  guard delegate.preferences.isVisible && !model.speech.loaded else {
    throw MarginError("Opening Settings loaded speech.")
  }
  delegate.showInput()
  let top = delegate.panel.frame.maxY
  try await waitFor({ delegate.panel.firstResponder is LookupInput.Editor }, seconds: 5)
  let panel = delegate.panel
  let contentTop = panel.convertPoint(toScreen: NSPoint(x: 0, y: panel.contentLayoutRect.maxY)).y
  let titleY = (contentTop + panel.frame.maxY) / 2
  guard panel.isMovable, panel.frame.maxY - contentTop >= 20 else {
    throw MarginError("Popup has no native draggable title bar")
  }
  if #available(macOS 26.0, *) {
    guard let glass = panel.contentView?.subviews.compactMap({ $0 as? NSGlassEffectView }).first,
          glass.style == .clear,
          let brand = glass.contentView?.subviews.compactMap({ $0 as? NSTextField }).first,
          brand.stringValue == "Margin", brand.font?.pointSize == 27 else {
      throw MarginError("Missing clear glass header or Margin wordmark")
    }
    let bounds = brand.convert(brand.bounds, to: glass)
    guard glass.bounds.contains(bounds), bounds.width > 65, bounds.height >= 27,
          abs(glass.frame.width - panel.frame.width) < 1 else {
      throw MarginError("Wordmark clipped or header glass does not span the panel: " + NSStringFromRect(bounds))
    }
  }
  for x in [panel.frame.minX + 28, panel.frame.midX] {
    let point = NSPoint(x: x, y: titleY)
    print("Title hit", point, panel.frame, panel.windowNumber, NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0), panel.isVisible)
    try await waitFor({
      NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == panel.windowNumber
    }, seconds: 3)
  }
  guard let editor = delegate.panel.firstResponder as? LookupInput.Editor else {
    throw MarginError("Lookup has no input focus")
  }
  editor.insertText("Margin", replacementRange: NSRange(location: NSNotFound, length: 0))
  let enter = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
    windowNumber: delegate.panel.windowNumber, context: nil, characters: "\r",
    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
  editor.keyDown(with: enter)
  try await waitFor({ !model.busy })
  guard model.result?.examples?.count == 3 else {
    throw MarginError("Word lookup: " + model.failure)
  }
  model.question = "Why?"
  model.ask()
  try await waitFor({ !model.busy })
  guard model.turns.last?.answer == "Follow-up answer." else {
    throw MarginError("Follow-up: " + model.failure)
  }
  model.input = "Margin"
  model.explain()
  guard model.cached else { throw MarginError("Missing word cache") }
  model.input = "A short sentence."
  model.explain()
  try await waitFor({ !model.busy })
  guard model.result?.mode == "sentence", abs(delegate.panel.frame.maxY - top) < 2 else {
    throw MarginError("Sentence lookup or popup anchor failed: mode=\(model.result?.mode ?? "none") top=\(top) current=\(delegate.panel.frame.maxY) " + model.failure)
  }
  let idle = footprint(getpid())
  print("Popup and Settings verified. Idle footprint:", idle)
  // Outside clicks during use of the Mac legitimately dismiss the popup and cancel speech.
  // Close it before exercising the shared speech service independently of foreground apps.
  delegate.panel.orderOut(nil)
  delegate.panel.dismissed = nil
  if let hotKey = delegate.hotKey {
    UnregisterEventHotKey(hotKey)
    delegate.hotKey = nil
  }
  for (index, voice) in Preferences.voices.enumerated() {
    model.prefs.speed = [1, 0.75, 1.25][index % 3]
    model.prefs.voice = voice
    model.speech.speak("I paid $12.50.")
    try await waitFor({ model.speech.active == nil })
    guard model.speech.error.isEmpty, model.speech.loaded else {
      throw MarginError("Uncached speech failed for " + voice + ": " + model.speech.error)
    }
    model.speech.releaseHelper()
    model.speech.speak("I paid $12.50.")
    guard !model.speech.loaded else { throw MarginError("Cached WAV relaunched helper") }
    try await waitFor({ model.speech.active == nil })
    print(voice, "generated and replayed from cache")
  }
  model.prefs.voice = "af_heart"
  model.prefs.speed = 1
  for text in [
    "Margin", "Please turn off the lights when you leave.",
    "These symbols denote the start of the next chapter. When you read a new sentence, pause for a moment and listen to how each word sounds before you continue.",
  ] {
    var peaks: [UInt64] = []
    for _ in 0..<3 {
      model.speech.releaseHelper()
      try model.cache.remove("audio")
      var peak: UInt64 = 0
      model.speech.speak(text)
      try await waitFor({
        var children = [Int32](repeating: 0, count: 16)
        _ = children.withUnsafeMutableBytes {
          proc_listchildpids(getpid(), $0.baseAddress, Int32($0.count))
        }
        let childMemory = children.filter { $0 > 0 }.map(footprint).reduce(0, +)
        peak = max(peak, footprint(getpid()) + childMemory)
        return model.speech.active == nil
      })
      guard model.speech.loaded, model.speech.error.isEmpty, peak > idle + 100_000_000 else {
        throw MarginError(
          "Speech benchmark failed for \(text): loaded=\(model.speech.loaded), peak=\(peak), error=\(model.speech.error)"
        )
      }
      peaks.append(peak)
    }
    print("Three combined peaks:", peaks, "median:", peaks.sorted()[1], text)
  }
  try await waitFor({ !model.speech.loaded }, seconds: 40)
  print("Idle helper released. App footprint:", footprint(getpid()))
  model.speech.speak("Cancel this uncached synthesis.")
  model.speech.stop()
  guard !model.speech.loaded, model.speech.active == nil else {
    throw MarginError("Cancellation failed")
  }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
  do {
    try await runTest()
    exit(0)
  } catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(1)
  }
}
app.run()
