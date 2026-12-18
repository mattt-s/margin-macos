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
@MainActor func checkDictationAndDeletion(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("study")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  let other = "2001-01-01"
  try JSONEncoder().encode(StudyDay(date: other)).write(to: folder.appendingPathComponent(other + ".margin.json"))
  book.open(other)
  book.today()
  let date = book.day!.date
  book.edit {
    $0.entries = [StudyEntry(term: "we"), StudyEntry(term: "go")]
    $0.sourceTerms = $0.terms
    $0.passage = Passage(title: "Check", sentences: ["We can’t go."])
  }
  let window = StudyWindow(contentRect: NSRect(x: 100, y: 100, width: 930, height: 610),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
  window.contentView = NSHostingView(rootView: StudyView(book: book, reader: model, speech: model.speech,
                                                        showStorage: {}, page: .dictation))
  window.makeKeyAndOrderFront(nil)
  defer { window.orderOut(nil); model.speech.releaseHelper() }
  try await waitFor({ window.firstResponder is NSTextView }, seconds: 5)
  book.cancel()
  func typeLetters(_ text: String) async throws {
    for letter in text {
      guard let editor = window.firstResponder as? NSTextView else { throw MarginError("Focus lost") }
      editor.insertText(String(letter), replacementRange: editor.selectedRange())
      try await Task.sleep(nanoseconds: 100_000_000)
    }
  }
  try await typeLetters("wecan")
  (window.firstResponder as? NSTextView)?.deleteBackward(nil)
  try await Task.sleep(nanoseconds: 100_000_000)
  guard book.day?.answers["all-0-2"] == "ca" else { throw MarginError("Backspace near apostrophe failed") }
  try await typeLetters("ntgo")
  print("Entered:", book.day!.answers)
  guard book.day?.answers == ["all-0-0": "we", "all-0-2": "can’t", "all-0-4": "go"],
        (window.firstResponder as? NSTextView)?.string == "go" else { throw MarginError("Auto advance failed") }
  guard let last = window.firstResponder as? NSTextView else { throw MarginError("Missing last editor") }
  print("Study window is key:", window.isKeyWindow)
  try await typeLetters("xyz")
  print("After overflow:", last.string, "stored:", book.day?.answers["all-0-4"] ?? "")
  guard last.string == "go", book.day?.answers["all-0-4"] == "go" else {
    throw MarginError("Final word exceeded two letters")
  }
  last.deleteBackward(nil)
  try await typeLetters("a")
  guard last.string == "ga", book.day?.answers["all-0-4"] == "ga" else {
    throw MarginError("Backspace after overflow failed")
  }
  last.selectAll(nil)
  last.insertText("good", replacementRange: last.selectedRange())
  try await Task.sleep(nanoseconds: 100_000_000)
  guard last.string == "go", book.day?.answers["all-0-4"] == "go" else {
    throw MarginError("Long replacement overflow")
  }
  print("Final word length, deletion and replacement verified")
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "dictation-length" { return }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "study-boundaries" {
    last.setSelectedRange(NSRange(location: 0, length: 0))
    let steps: [(UInt16, String, Int)] = [(123,"can’t",5), (124,"go",0), (51,"can",3), (51,"ca",2),
      (51,"c",1), (51,"",0), (51,"w",1), (124,"",0), (124,"go",0), (51,"",0)]
    for (code, expected, caret) in steps {
      let key = code == 51 ? "\u{7f}" : (code == 123 ? "\u{f702}" : "\u{f703}")
      window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!)
      try await Task.sleep(nanoseconds: 120_000_000)
      let current = window.firstResponder as? NSTextView
      guard current?.string == expected, current?.selectedRange() == NSRange(location: caret, length: 0) else {
        throw MarginError("Key \(code) expected \(expected) @ \(caret)")
      }
    }
    guard book.day?.answers == ["all-0-4": "go"] else { throw MarginError("Stored answers do not match deletion") }
    print("Dictation arrows and repeated cross-word deletion verified")
    try await typeLetters("wecant")
    guard let current = window.firstResponder as? NSTextView else { throw MarginError("Focus lost") }
    current.selectAll(nil)
    current.insertText("gi", replacementRange: current.selectedRange())
    try await Task.sleep(nanoseconds: 150_000_000)
    (window.firstResponder as? NSTextView)?.insertNewline(nil)
    try await Task.sleep(nanoseconds: 300_000_000)
    guard book.day?.answers["all-0-4"] == "gi" else { throw MarginError("Check overwrote wrong answer") }
    let view = window.contentView!
    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw MarginError("No dictation image") }
    view.cacheDisplay(in: view.bounds, to: image)
    if let path = ProcessInfo.processInfo.environment["MARGIN_DICTATION_PREVIEW"] {
      try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    print("Checked spelling", book.day!.answers)
    return
  }
  let fm = FileManager.default
  let files = [".margin.json", ".margin.html", ".margin-audio"].map { folder.appendingPathComponent(date + $0) }
  try fm.createDirectory(at: files[2], withIntermediateDirectories: true)
  book.deleteDay(date) { _ in throw MarginError("Test trash failure") }
  guard files.allSatisfy({ fm.fileExists(atPath: $0.path) }), book.day?.date == date else {
    throw MarginError("Delete rollback failed")
  }
  let trash = dir.appendingPathComponent("test-trash")
  book.deleteDay(date) { try fm.moveItem(at: $0, to: trash) }
  guard book.dates == [other], book.day?.date == other,
        files.allSatisfy({ !fm.fileExists(atPath: $0.path) && fm.fileExists(atPath: trash.appendingPathComponent($0.lastPathComponent).path) }),
        fm.fileExists(atPath: folder.appendingPathComponent("PopupCache/cache.sqlite").path)
  else { throw MarginError("Date deletion failed") }
  book.deleteDay(other) { try fm.moveItem(at: $0, to: dir.appendingPathComponent("last-trash")) }
  guard book.day == nil, book.dates.isEmpty else { throw MarginError("Last date deletion failed") }
  print("Dictation auto-advance, punctuation, last word, deletion and rollback verified")
}

@MainActor func checkVocabulary(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("vocab")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  let now = Date()
  let past = Calendar.current.date(byAdding: .day, value: -10, to: now)!
  let future = Calendar.current.date(byAdding: .day, value: 10, to: now)!
  book.today()
  let today = book.day!.date
  book.createOrOpen(future)
  let tomorrow = book.day!.date
  book.createOrOpen(past)
  let earlier = book.day!.date
  book.edit { $0.entries = [StudyEntry(term: "decide")] }
  book.today()
  book.createOrOpen(past)
  guard book.dates == [tomorrow, today, earlier], book.day?.terms == ["decide"] else {
    throw MarginError("Calendar selection overwrote or misordered sheets")
  }
  let window = StudyWindow(contentRect: NSRect(x: 100, y: 100, width: 760, height: 190),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
  defer { window.orderOut(nil) }
  for sentence in ["I decides to go.", "I decided to go."] {
    let row = book.day!.entries[0]
    window.contentView = NSHostingView(rootView: VocabularyRow(book: book, reader: model,
      speech: model.speech, row: row, remove: {}, editing: .example(0)))
    window.makeKeyAndOrderFront(nil)
    try await waitFor({ window.firstResponder is LookupInput.Editor }, seconds: 4)
    let editor = window.firstResponder as! LookupInput.Editor
    let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
      isARepeat: false, keyCode: 36)!
    editor.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
    guard editor.hasMarkedText() else { throw MarginError("No marked text") }
    editor.keyDown(with: enter)
    try await Task.sleep(nanoseconds: 100_000_000)
    guard book.day?.entries[0].examples == row.examples else { throw MarginError("IME submitted early") }
    editor.unmarkText()
    editor.selectAll(nil)
    editor.insertText(sentence, replacementRange: editor.selectedRange())
    editor.keyDown(with: enter)
    guard book.day?.entries[0].examples == [sentence] else { throw MarginError("Inline edit failed") }
    window.contentView = nil
  }
  window.orderOut(nil)
  print("Date ordering, reopening, marked Return, example addition and editing passed")
  model.prefs.speechIdleMinutes = 0.5
  model.prefs.modelIdleMinutes = 0.5
  model.prefs.model = ProcessInfo.processInfo.environment["MARGIN_STUDY_MODEL"] ?? "margin-fixture"
  if model.prefs.model == "margin-fixture" { model.prefs.ollamaUrl = CommandLine.arguments[2] }
  for (text, example) in [("decide", false), ("I decides to go.", true)] {
    book.analyze(text, example: example)
    try await waitFor({ !book.busy }, seconds: 190)
    guard !book.feedback.isEmpty, book.error.isEmpty else { throw MarginError("Feedback: " + book.error) }
    print(text, book.feedback)
    let saved = book.feedback
    book.today()
    book.createOrOpen(past)
    book.analyze(text, example: example)
    guard !book.busy, book.feedback == saved else { throw MarginError("Lost stored feedback") }
  }
}

@MainActor func checkPlaybackControls(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("study")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  let speech = model.speech
  book.today()
  let passage = Passage(title: "Planning", sentences: [
    "We need to make a decision.", "This sentence is long enough to wrap across two lines in our window.", "Take your time."])
  book.edit {
    $0.entries = [StudyEntry(term: "decision")]
    $0.sourceTerms = $0.terms
    $0.passage = passage
  }
  let window = StudyWindow(contentRect: NSRect(x: 100, y: 100, width: 940, height: 600),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
  func show(_ page: StudyView.Page) {
    window.contentView = NSHostingView(rootView: StudyView(book: book, reader: model, speech: speech,
                                                       showStorage: {}, page: page))
  }
  func space() {
    window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
      isARepeat: false, keyCode: 49)!)
  }
  show(.dictation)
  window.makeKeyAndOrderFront(nil)
  defer { book.cancel(); speech.releaseHelper(); window.orderOut(nil) }
  try await waitFor({ window.playbackControl?.action != nil && window.firstResponder is NSTextView }, seconds: 5)
  let field = window.firstResponder
  guard speech.studyIndex == nil, !speech.loaded else { throw MarginError("Unexpected autoplay") }
  space()
  try await waitFor({ speech.playingIndex == 0 || !speech.error.isEmpty }, seconds: 90)
  space()
  guard speech.paused, window.firstResponder === field, book.day?.answers.isEmpty == true else {
    throw MarginError("Dictation playback/focus failed " + speech.error)
  }
  space()
  guard !speech.paused else { throw MarginError("Did not resume") }
  // Opening and closing the input panel both reset the reader; dictation playback must keep going.
  let heard = speech.elapsed
  model.reset()
  model.reset()
  try await Task.sleep(nanoseconds: 300_000_000)
  guard speech.studyIndex != nil, !speech.paused, speech.elapsed > heard else {
    throw MarginError("Input panel interrupted dictation playback")
  }
  speech.speak("decision")
  try await waitFor({ speech.studyIndex == nil }, seconds: 5)
  model.reset()
  guard speech.active == nil else { throw MarginError("Panel reset kept its pronunciation playing") }
  speech.stopStudy()
  show(.reading)
  func text(_ v: NSView) -> PassageSelectionView? {
    if let view = v as? PassageSelectionView { return view }
    for child in v.subviews { if let view = text(child) { return view } }
    return nil
  }
  try await waitFor({ text(window.contentView!) != nil && window.playbackControl?.action != nil }, seconds: 5)
  let view = text(window.contentView!)!
  func mouse(_ type: NSEvent.EventType, _ token: String, count: Int = 1) -> NSEvent {
    let range = (view.string as NSString).range(of: token)
    let rect = view.firstRect(forCharacterRange: range, actualRange: nil)
    let point = window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
    return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1)!
  }
  func click(_ token: String, count: Int = 1) {
    NSApp.postEvent(mouse(.leftMouseUp, token, count: count), atStart: true)
    view.mouseDown(with: mouse(.leftMouseDown, token, count: count))
  }
  click("window")
  try await waitFor({ speech.playingIndex == 1 || !speech.error.isEmpty }, seconds: 90)
  guard speech.error.isEmpty, speech.elapsed > 0.5 else { throw MarginError("Idle click failed " + speech.error) }
  print("First click prepared the full passage and started at", speech.elapsed)
  speech.stopStudy()
  space()
  try await waitFor({ speech.playingIndex == 0 }, seconds: 5)
  space()
  try await Task.sleep(nanoseconds: 150_000_000)
  view.mouseMoved(with: mouse(.mouseMoved, "Planning"))
  guard view.hoveredSentence == nil else { throw MarginError("Title was clickable") }
  view.mouseMoved(with: mouse(.mouseMoved, "window"))
  guard view.hoveredSentence == 1 else { throw MarginError("Hover on wrapped sentence failed") }
  view.displayIfNeeded()
  click("window")
  try await waitFor({ speech.playingIndex == 1 && !speech.paused }, seconds: 3)
  try await waitFor({ speech.playingIndex == 2 }, seconds: 12)
  try await waitFor({ speech.studyIndex == nil }, seconds: 10)
  speech.releaseHelper()
  click("window")
  try await waitFor({ speech.playingIndex == 1 }, seconds: 4)
  guard speech.elapsed > 0.5, !speech.loaded else { throw MarginError("Finished passage did not restart at target") }
  print("Click after natural end resumed from cached sentence at", speech.elapsed)
  click("decision")
  try await waitFor({ speech.playingIndex == 0 }, seconds: 4)
  space()
  click("window")
  click("window", count: 2)
  try await Task.sleep(nanoseconds: UInt64((NSEvent.doubleClickInterval + 0.1) * 1_000_000_000))
  guard speech.paused, speech.playingIndex == 0, view.popup?.isShown == true else {
    throw MarginError("Double click triggered seek")
  }
  view.dismissLookup()
  show(.dictation)
  try await waitFor({ window.firstResponder is NSTextView && speech.studyIndex == nil }, seconds: 5)
  print("Quiet dictation, space controls, hover, forward/backward seek, continuation and double click passed")
}

@MainActor func checkPassageSelection(_ model: Reader) async throws {
  model.prefs.speechIdleMinutes = 0.5
  model.prefs.modelIdleMinutes = 0.5
  model.prefs.model = ProcessInfo.processInfo.environment["MARGIN_STUDY_MODEL"] ?? "margin-fixture"
  if model.prefs.model == "margin-fixture" { model.prefs.ollamaUrl = CommandLine.arguments[2] }
  let passage = Passage(title: "Planning", sentences: ["We need to make a decision.", "Think it over."])
  let window = StudyWindow(contentRect: NSRect(x: 100, y: 100, width: 700, height: 360),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
  let host = NSHostingView(rootView: PassageText(reader: model, passage: passage, terms: ["decision"], playing: nil))
  window.contentView = host
  window.makeKeyAndOrderFront(nil)
  defer { window.orderOut(nil) }
  func findText(_ v: NSView) -> PassageSelectionView? {
    if let result = v as? PassageSelectionView { return result }
    for child in v.subviews { if let result = findText(child) { return result } }
    return nil
  }
  try await waitFor({ findText(host)?.string.contains("decision") == true }, seconds: 4)
  guard let view = findText(host) else { throw MarginError("Missing passage") }
  let point = NSPoint(x: 205, y: 65)
  let word = (view.string as NSString).range(of: "decision")
  let rect = view.firstRect(forCharacterRange: word, actualRange: nil)
  let click = window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
  func mouse(_ type: NSEvent.EventType) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: click, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 2, pressure: 1)!
  }
  NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
  view.mouseDown(with: mouse(.leftMouseDown))
  guard view.selectedRange() == word, view.popup?.isShown == true else {
    throw MarginError("Double click lookup failed: \(view.selectedRange())")
  }
  view.dismissLookup()
  for sample in ["", ".", "decision.", "make a decision", "We need to make a decision."] {
    let range = (view.string as NSString).range(of: sample)
    view.setSelectedRange(sample.isEmpty ? NSRange(location: 0, length: 0) : range)
    view.showLookup(at: point)
    if sample.isEmpty || sample == "." {
      guard view.popup == nil else { throw MarginError("Empty selection triggered popup") }
      continue
    }
    guard let popup = view.popup, popup.isShown, let container = popup.contentViewController?.view,
          let button = container.subviews.first as? NSButton, button.title == "解析" else {
      throw MarginError("Missing Analyze button")
    }
    if sample == "decision." {
      host.rootView = PassageText(reader: model, passage: passage, terms: ["decision"], playing: 0)
      try await Task.sleep(nanoseconds: 120_000_000)
      guard view.selectedRange() == range, popup.isShown else { throw MarginError("Highlight displaced selection") }
    }
    button.performClick(nil)
    func answer() -> String {
      ((container.subviews.first as? NSScrollView)?.documentView as? NSTextField)?.stringValue ?? ""
    }
    try await waitFor({ !popup.isShown || !answer().isEmpty && answer() != "解析中…" }, seconds: 90)
    print(sample, answer(), popup.contentSize, popup.isShown)
    guard popup.isShown, answer().contains(where: { $0.isLetter }), popup.contentSize.height > 25,
          popup.contentSize.width <= 350 else { throw MarginError("Bad lookup content or sizing") }
    popup.performClose(nil)
    try await waitFor({ view.popup == nil }, seconds: 3)
  }
  print("Selection lookup verified")
}

@MainActor func checkWindowShortcuts(_ model: Reader) async throws {
  let app = AppDelegate(model: model)
  app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
  guard let study = NSApp.windows.first(where: { $0 is StudyWindow }),
        study.isVisible, !app.preferences.isVisible, !app.panel.isVisible else {
    throw MarginError("Launch should open daily study without settings or lookup")
  }
  print("Daily study opened on launch")
  func key(_ letter: String, _ window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: letter, charactersIgnoringModifiers: letter,
      isARepeat: false, keyCode: UInt16(letter == "m" ? kVK_ANSI_M : kVK_ANSI_W))!
  }
  app.showSettings()
  let preferences = app.preferences
  try await waitFor({ preferences.isVisible }, seconds: 3)
  guard preferences.performKeyEquivalent(with: key("m", preferences)) else {
    throw MarginError("Settings ignored Command M")
  }
  try await waitFor({ preferences.isMiniaturized }, seconds: 4)
  try await Task.sleep(nanoseconds: 500_000_000)
  app.showSettings()
  try await waitFor({ preferences.isVisible && !preferences.isMiniaturized }, seconds: 4)
  try await Task.sleep(nanoseconds: 500_000_000)
  preferences.sendEvent(key("w", preferences))
  try await waitFor({ !preferences.isVisible }, seconds: 4)
  guard study.isVisible else { throw MarginError("Closing settings affected study") }
  print("Settings minimized, restored and closed independently")
  try await waitFor({ study.isVisible }, seconds: 3)
  guard study.performKeyEquivalent(with: key("m", study)) else { throw MarginError("Command M ignored") }
  try await waitFor({ study.isMiniaturized }, seconds: 4)
  try await Task.sleep(nanoseconds: 500_000_000)
  app.showStudy()
  try await waitFor({ study.isVisible && !study.isMiniaturized }, seconds: 4)
  try await Task.sleep(nanoseconds: 500_000_000)
  study.sendEvent(key("w", study))
  try await waitFor({ !study.isVisible }, seconds: 4)
  print("Study minimized, restored and closed")
  _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
  try await waitFor({ study.isVisible }, seconds: 3)
  guard NSApp.windows.filter({ $0 is StudyWindow }).count == 1 else {
    throw MarginError("Duplicate study window on reopen")
  }
  print("Reopened the same daily study window")
  study.close()
  app.showInput()
  let panel = app.panel
  try await waitFor({ panel.isVisible }, seconds: 3)
  model.input = "keep this text"
  guard !panel.styleMask.contains(.miniaturizable),
        !panel.performKeyEquivalent(with: key("m", panel)) else { throw MarginError("Panel accepted Command M") }
  try await Task.sleep(nanoseconds: 500_000_000)
  for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
    guard panel.standardWindowButton(button)?.isHidden != false else { throw MarginError("Visible panel button") }
  }
  guard panel.isVisible, !panel.isMiniaturized, model.input == "keep this text" else {
    throw MarginError("Command M affected the input panel")
  }
  panel.sendEvent(key("w", panel))
  try await waitFor({ !panel.isVisible }, seconds: 4)
  print("Panel hides traffic lights, ignores Command M and closes with Command W")
  guard model.input.isEmpty else { throw MarginError("Close did not reset input") }
}

@MainActor func checkWordSearch(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("word-search")
  let fm = FileManager.default
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  var long = StudyDay(date: "2001-01-01")
  long.entries = (1...120).map { StudyEntry(term: "entry \($0)") }
  long.entries[30].term = "Serendipity"
  var other = StudyDay(date: "2001-01-02")
  other.entries = [StudyEntry(term: "mitigate", examples: ["A happy serendipity."])]
  let newest = StudyDay(date: "2001-01-03")
  for sheet in [long, other, newest] {
    try JSONEncoder().encode(sheet).write(to: folder.appendingPathComponent(sheet.date + ".margin.json"))
  }
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  try await waitFor({ book.folder == folder && book.day?.date == "2001-01-03" }, seconds: 5)
  guard book.wordIndex == nil, !book.indexing else { throw MarginError("Word index loaded at launch") }
  book.loadWordIndex()
  try await waitFor({ book.wordIndex != nil }, seconds: 5)
  guard book.datesContaining("serendipity") == ["2001-01-02", "2001-01-01"],
        book.datesContaining("MITIG") == ["2001-01-02"], book.datesContaining("absent").isEmpty
  else { throw MarginError("Word search matched wrong sheets") }
  book.edit { $0.entries.append(StudyEntry(term: "newfound")) }
  guard book.datesContaining("newfound") == ["2001-01-03"] else { throw MarginError("Saved word missing from index") }
  let marked = StudyBook.highlighted("Serendipity and serendipity", "SERENDIPITY")
  guard marked.runs.filter({ $0.backgroundColor != nil }).count == 2,
        String(marked.characters) == "Serendipity and serendipity" else { throw MarginError("Highlight failed") }
  book.deleteDay("2001-01-02") { _ in }
  guard book.datesContaining("serendipity") == ["2001-01-01"] else { throw MarginError("Deleted sheet still indexed") }
  model.prefs.wordIndexMinutes = 0.01
  book.holdWordIndex()
  book.scheduleWordIndexRelease()
  try await waitFor({ book.wordIndex == nil }, seconds: 3)
  book.loadWordIndex()
  try await waitFor({ book.wordIndex != nil }, seconds: 5)
  model.prefs.wordIndexMinutes = 1
  book.scheduleWordIndexRelease()
  book.holdWordIndex()
  try await Task.sleep(nanoseconds: 100_000_000)
  guard book.wordIndex != nil else { throw MarginError("Held word index was released") }
  print("Lazy word index, matching, saves, deletion and timed release verified")

  UserDefaults.standard.set(StudyView.VocabularyOrder.oldest.rawValue, forKey: "vocabularyOrder")
  let window = StudyWindow(contentRect: NSRect(x: 130, y: 140, width: 960, height: 600),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
  defer { window.orderOut(nil) }
  func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
  let host = NSHostingView(rootView: StudyView(book: book, reader: model, speech: model.speech, showStorage: {}))
  window.contentView = host
  window.makeKeyAndOrderFront(nil)
  try await Task.sleep(nanoseconds: 500_000_000)
  guard let field = descendants(host).compactMap({ $0 as? NSTextField }).first(where: { $0.placeholderString == "搜索单词" })
  else { throw MarginError("Missing word search field") }
  window.makeFirstResponder(field)
  guard let editor = window.firstResponder as? NSTextView else { throw MarginError("Missing field editor") }
  editor.insertText("serendipity", replacementRange: editor.selectedRange())
  try await Task.sleep(nanoseconds: 300_000_000)
  editor.insertNewline(nil)
  try await waitFor({ book.day?.date == "2001-01-01" }, seconds: 2)
  try await Task.sleep(nanoseconds: 800_000_000)
  guard let table = descendants(host).compactMap({ $0 as? VocabularyTable.Table }).first
  else { throw MarginError("Missing vocabulary table") }
  let row = table.rect(ofRow: 30)
  print("Match row", row, "visible", table.visibleRect)
  guard table.visibleRect.minY > 0, table.visibleRect.contains(NSPoint(x: row.midX, y: row.midY))
  else { throw MarginError("Matching row not scrolled into view") }
  print("Word search opened the sheet and revealed the matching row")
}

@MainActor func checkDateSearch(_ model: Reader, _ dir: URL) throws {
  let folder = dir.appendingPathComponent("date-search")
  let fm = FileManager.default
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  let dates = ["2024-02-29", "2024-03-01", "2030-09-12"]
  for key in dates {
    guard let date = StudyBook.parseDate(key) else { throw MarginError("Invalid date conversion") }
    book.createOrOpen(date)
    book.edit { $0.entries = [StudyEntry(term: key)] }
  }
  let before = try fm.contentsOfDirectory(atPath: folder.path).sorted()
  guard book.matchingDates("") == dates.reversed(),
        book.matchingDates("2024-02") == ["2024-02-29"],
        book.matchingDates("2024").count == 2,
        book.findDate("2024-02-29") == nil, book.day?.terms == ["2024-02-29"],
        let future = StudyBook.parseDate("2030-09-12"),
        book.findDate(StudyBook.dateKey(future)) == nil, book.day?.terms == ["2030-09-12"]
  else { throw MarginError("Date search or filtering failed") }
  for query in ["2023-02-29", "2024-02-30", "2024-2-29", "2024-02", "2024-02-28"] {
    guard book.findDate(query) != nil, book.day?.date == "2030-09-12" else {
      throw MarginError("Invalid or missing date changed current sheet")
    }
  }
  guard try fm.contentsOfDirectory(atPath: folder.path).sorted() == before,
        book.dates.count == dates.count else { throw MarginError("Search created files") }
  print("Date filtering, leap day, calendar lookup and missing dates verified")
}

@MainActor func checkDictationAdd(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("dictation-add")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  for date in ["2001-01-01", "2001-01-02"] {
    try JSONEncoder().encode(StudyDay(date: date)).write(to: folder.appendingPathComponent(date + ".margin.json"))
  }
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  try await waitFor({ book.folder == folder && book.day?.date == "2001-01-02" }, seconds: 5)
  // Practising an older sheet writes to the newest sheet on disk.
  book.open("2001-01-01")
  guard try book.addToLatest("implemented") == "2001-01-02", book.day?.date == "2001-01-01",
        book.day?.entries.isEmpty == true else { throw MarginError("Dictation add changed the open sheet") }
  let saved = try JSONDecoder().decode(StudyDay.self, from: Data(contentsOf: folder.appendingPathComponent("2001-01-02.margin.json")))
  guard saved.terms == ["implemented"],
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("2001-01-02.margin.html").path) else {
    throw MarginError("Dictation add was not saved to the newest sheet")
  }
  var rejected = false
  do { try book.addToLatest("Implemented") } catch { rejected = true }
  guard rejected else { throw MarginError("Duplicate dictation add was accepted") }
  // On the newest sheet the open list updates in place.
  book.open("2001-01-02")
  guard try book.addToLatest("healthier") == "2001-01-02",
        book.day?.terms == ["implemented", "healthier"] else { throw MarginError("Dictation add to open sheet failed") }
  print("Dictation words added to the newest sheet, duplicates rejected")
}
@MainActor func checkReview(_ model: Reader, _ dir: URL) async throws {
  let fm = FileManager.default
  let folder = dir.appendingPathComponent("review")
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  model.prefs.speechIdleMinutes = 0.5
  model.prefs.modelIdleMinutes = 0.5
  model.prefs.model = "margin-fixture"
  model.prefs.ollamaUrl = CommandLine.arguments[2]
  let book = StudyBook(reader: model)
  let latest = StudyBook.parseDate("2025-10-04")!
  let chosen = StudyBook.parseDate("2025-10-03")!
  let past = StudyBook.parseDate("2025-10-01")!
  book.createOrOpen(latest)
  book.edit {
    $0.entries = [StudyEntry(term: "tree")]
    $0.style = .six
    $0.passage = Passage(title: "Old", sentences: ["A tree grows."])
    $0.sourceTerms = ["tree"]
    $0.sourceStyle = .six
    $0.answers["all-0-0"] = "A"
  }
  book.createOrOpen(past)
  let word = StudyEntry(term: "decide")
  let phrase = StudyEntry(term: "take part in")
  book.edit { $0.entries = [word, phrase] }
  guard book.reviewDate == latest else { throw MarginError("Wrong default sheet") }
  book.analyze(word.term, example: false)
  try await waitFor({ !book.busy })
  let saved = book.feedback
  guard !saved.isEmpty else { throw MarginError("Missing explanation") }
  book.pronounce(word.term)
  try await waitFor({ model.speech.playingIndex != nil || !model.speech.error.isEmpty }, seconds: 90)
  guard model.speech.error.isEmpty else { throw MarginError(model.speech.error) }
  model.speech.stop()
  model.speech.releaseHelper()
  let sourceURL = folder.appendingPathComponent("2025-10-01.margin.json")
  let original = try Data(contentsOf: sourceURL)
  func rejected(_ input: String, _ date: Date) -> Bool {
    do { try book.addForReview(word, spelling: input, to: date); return false } catch { return true }
  }
  guard rejected("", chosen), rejected("decided", chosen), rejected("decide", past),
        !fm.fileExists(atPath: folder.appendingPathComponent("2025-10-03.margin.json").path) else {
    throw MarginError("Wrong spelling or same date accepted")
  }
  let window = StudyWindow(contentRect: NSRect(x: 100, y: 100, width: 340, height: 240),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
  defer { window.orderOut(nil); model.speech.stop(); model.speech.releaseHelper() }
  var added = ""
  window.contentView = NSHostingView(rootView: ReviewEntryView(book: book, entry: word, date: book.reviewDate) { added = $0 })
  window.makeKeyAndOrderFront(nil)
  try await waitFor({ window.firstResponder is LookupInput.Editor }, seconds: 5)
  let editor = window.firstResponder as! LookupInput.Editor
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.setString(word.term, forType: .string)
  guard !editor.readSelection(from: board, type: .string), editor.string.isEmpty else {
    throw MarginError("Paste was accepted")
  }
  editor.insertText("Decide", replacementRange: editor.selectedRange())
  editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
    windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
    isARepeat: false, keyCode: 36)!)
  guard added == "2025-10-04", rejected("DECIDE", latest) else { throw MarginError("Review submit or duplicate failed: " + book.error) }
  try book.addForReview(phrase, spelling: "Take  part in", to: chosen)
  guard book.day?.date == "2025-10-01", try Data(contentsOf: sourceURL) == original else {
    throw MarginError("Source changed")
  }
  book.createOrOpen(chosen)
  guard book.day?.terms == [phrase.term] else { throw MarginError("Specified date failed") }
  book.createOrOpen(latest)
  guard book.day?.terms == ["tree", word.term], book.day?.style == .six,
        book.day?.passage?.title == "Old", book.day?.answers["all-0-0"] == "A", book.day?.stale == true,
        try String(contentsOf: folder.appendingPathComponent("2025-10-04.margin.html"), encoding: .utf8).contains(word.term)
  else { throw MarginError("Lost target data or HTML") }
  book.analyze(word.term, example: false)
  guard !book.busy, book.feedback == saved else { throw MarginError("Missing copied analysis") }
  book.pronounce(word.term)
  guard model.speech.playingIndex == 0, !model.speech.loaded else { throw MarginError("Missing copied audio") }
  print("Review spelling, no paste, latest, custom date, deduplication, original data, HTML, analysis and audio reuse verified")
}

@MainActor func checkReviewPosition(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("position")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  book.createOrOpen(StudyBook.parseDate("2025-01-01")!)
  let word = StudyEntry(term: "anatomy")
  book.edit { $0.entries = [word] }
  let screen = NSScreen.main!.visibleFrame
  let rect = NSRect(x: screen.midX - 350, y: screen.midY - 35, width: 580, height: 70)
  let window = StudyWindow(contentRect: rect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
  defer { window.orderOut(nil) }
  var deletionRequested = false
  window.contentView = NSHostingView(rootView: VocabularyRow(book: book, reader: model, speech: model.speech,
    row: word, remove: { deletionRequested = true }).padding(12))
  window.makeKeyAndOrderFront(nil)
  try await Task.sleep(nanoseconds: 350_000_000)
  let bounds = window.contentView!.bounds
  let deleting = ProcessInfo.processInfo.environment["MARGIN_TEST"] == "study-panel"
  let point = NSPoint(x: bounds.maxX - (deleting ? 36 : 67), y: bounds.midY)
  let anchor = window.convertToScreen(NSRect(origin: point, size: .zero))
  func mouse(_ type: NSEvent.EventType) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
  }
  if deleting {
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    try await Task.sleep(nanoseconds: 200_000_000)
    NSApp.postEvent(mouse(.leftMouseDown), atStart: false)
    NSApp.postEvent(mouse(.leftMouseUp), atStart: false)
    try await Task.sleep(nanoseconds: 350_000_000)
    if !deletionRequested {
      func pressTrash(_ element: AnyObject, depth: Int) -> Bool {
        if depth > 8 { return false }
        if element.accessibilityLabel?() == "删除词条" { return element.accessibilityPerformPress?() == true }
        for child in element.accessibilityChildren?() ?? [] {
          if pressTrash(child as AnyObject, depth: depth + 1) { return true }
        }
        return false
      }
      guard pressTrash(window.contentView!, depth: 0) else { throw MarginError("No delete button") }
    }
    try await waitFor({ deletionRequested }, seconds: 2)
    print("Trash button opens delete action directly")
    return
  }
  NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
  window.sendEvent(mouse(.leftMouseDown))
  try await waitFor({ NSApp.windows.contains { $0.firstResponder is LookupInput.Editor } }, seconds: 5)
  let editor = NSApp.windows.compactMap { $0.firstResponder as? LookupInput.Editor }.first!
  let popup = editor.window!
  try await Task.sleep(nanoseconds: 450_000_000)
  let frame = popup.frame
  func fieldFrame() -> NSRect { popup.convertToScreen(editor.convert(editor.bounds, to: nil)) }
  let field = fieldFrame()
  print("Anchor", anchor, "popover", frame, "field", field)
  guard frame.maxY <= anchor.midY else { throw MarginError("Review popover not below button") }
  func checkStable() async throws {
    try await Task.sleep(nanoseconds: 400_000_000)
    print("Popover", popup.frame, "field", fieldFrame())
    guard popup.isVisible, frame == popup.frame, field == fieldFrame() else {
      throw MarginError("Review moved")
    }
  }
  editor.insertText("antomy", replacementRange: editor.selectedRange())
  try await checkStable()
  editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
    windowNumber: popup.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
    isARepeat: false, keyCode: 36)!)
  try await checkStable()
  editor.deleteBackward(nil)
  try await checkStable()
  print("Review popover and spelling field stayed in place")
}

@MainActor func checkPassageCleanup(_ model: Reader, _ dir: URL) throws {
  let raw = "The **anatomy** of a bird’s wing. We **conflate** the two."
  let passage = try Passage.generated(from: "A bird\n" + raw)
  guard passage.sentences == ["The anatomy of a bird’s wing.", "We conflate the two."],
        passage.missingTerms(["anatomy", "conflate"]).isEmpty,
        Passage.plainText("*A* __test phrase__ with 2 * 3 and a_b_c.") == "A test phrase with 2 * 3 and a_b_c."
  else { throw MarginError("New passage cleanup failed") }
  let body = "People learn faster when they rest. Sleep helps memory."
  for (text, title) in [
    ("Title: Rest and Memory\n\n" + body, "Rest and Memory"),
    ("**Title:** Why Rest Matters?\n" + body, "Why Rest Matters?"),
    ("标题：Rest Helps\nPassage:\n" + body, "Rest Helps"),
    ("**Rest and Memory** " + body, "Rest and Memory"),
    ("# Rest and Memory\n" + body, "Rest and Memory"),
    (body + "\nThey wake up ready.", "Daily Reading"),
  ] {
    let parsed = try Passage.generated(from: text)
    guard parsed.title == title, parsed.sentences.first == "People learn faster when they rest." else {
      throw MarginError("Title split failed for \(text): \(parsed.title) | \(parsed.sentences)")
    }
  }
  let folder = dir.appendingPathComponent("cleanup")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let sentence = "**Birds** can fly."
  var old = StudyDay(date: "2026-12-14")
  old.sourceTerms = ["Birds"]
  old.passage = Passage(title: "Flight", sentences: [sentence], expressions: [
    .init(quote: sentence, pattern: "can", usage: "能力", example: "I can swim.")
  ])
  old.answers = ["all-0-1": "Birds", "all-0-3": "can", "terms-0-1": "birds"]
  try JSONEncoder().encode(old).write(to: folder.appendingPathComponent(old.date + ".margin.json"))
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  guard let day = book.day, day.passage?.sentences == ["Birds can fly."],
        day.passage?.expressions.first?.quote == "Birds can fly.",
        day.answers == ["all-0-0": "Birds", "all-0-2": "can", "terms-0-0": "birds"],
        day.html.contains("<mark>Birds</mark>"), !day.html.contains("**")
  else { throw MarginError("Stored passage cleanup failed") }
  print("New and stored passages, highlighting, HTML, quotes and dictation answers verified")
}

@MainActor func checkVocabularyOrder(_ model: Reader, _ dir: URL) throws {
  let folder = dir.appendingPathComponent("order")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  let original = ["tree", "apple", "margin"]
  book.today()
  book.edit {
    $0.entries = original.map { StudyEntry(term: $0) }
    $0.sourceTerms = original
    $0.sourceStyle = $0.style
    $0.passage = Passage(title: "Reading", sentences: ["A tree grows."])
    $0.answers["all-0-0"] = "A"
  }
  let view = StudyView(book: book, reader: model, speech: model.speech, showStorage: {})
  guard let day = book.day, view.vocabularyOrder.rows(day).map(\.term) == Array(original.reversed())
  else { throw MarginError("Expected newest first") }
  view.vocabularyOrder = .oldest
  let reopened = StudyView(book: book, reader: model, speech: model.speech, showStorage: {})
  guard reopened.vocabularyOrder.rows(day).map(\.term) == original else {
    throw MarginError("Oldest first was not remembered")
  }
  view.vocabularyOrder = .newest
  book.open(day.date)
  guard let stored = book.day, stored.terms == original, !stored.stale,
        stored.answers == day.answers, stored.passage?.title == "Reading" else {
    throw MarginError("Sorting changed stored study data")
  }
  book.edit { $0.entries[0].term = "oak"; $0.entries.append(StudyEntry(term: "bird")) }
  guard let edited = book.day, view.vocabularyOrder.rows(edited).map(\.term) == ["bird", "margin", "apple", "oak"]
  else { throw MarginError("Edits or additions changed insertion order") }
  for order in [StudyView.VocabularyOrder.newest, .oldest] {
    guard let before = book.day, let anchor = before.entries.first(where: { $0.term == "apple" }),
          let index = order.index(below: anchor.id, in: before) else { throw MarginError("Missing anchor") }
    let word = order == .newest ? "pear" : "plum"
    book.edit { $0.entries.insert(StudyEntry(term: word), at: index) }
    guard let after = book.day, let shown = order.rows(after).map(\.term).firstIndex(of: "apple"),
          order.rows(after).map(\.term)[shown + 1] == word else {
      throw MarginError("Inserted word was not shown right below its anchor in \(order)")
    }
  }
  guard book.day?.terms == ["oak", "pear", "apple", "plum", "margin", "bird"] else {
    throw MarginError("Unexpected stored order after insertion: \(book.day?.terms ?? [])")
  }
  print("Newest, oldest, preference persistence, additions, insertion below a word, edits and original sheet order verified")
}

@MainActor func checkFullScreen(_ model: Reader) async throws {
  let delegate = AppDelegate(model: model)
  delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
  delegate.showStudy()
  guard let study = NSApp.windows.first(where: { $0 is StudyWindow }) else {
    throw MarginError("Missing study window")
  }
  for window in [study, delegate.preferences] {
    if window === delegate.preferences { delegate.showSettings() }
    try await waitFor({ window.isVisible }, seconds: 5)
    let original = window.frame
    for entering in [true, false] {
      guard let green = window.standardWindowButton(.zoomButton), green.isEnabled else {
        throw MarginError("Missing green window button")
      }
      let name = entering ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification
      let completed = FullScreenTransition()
      let observer = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
        completed.done = true
      }
      defer { NotificationCenter.default.removeObserver(observer) }
      green.performClick(nil)
      try await waitFor({ completed.done && window.styleMask.contains(.fullScreen) == entering }, seconds: 8)
      print(window.title, name.rawValue, window.frame)
      // The menu bar, and in full screen its reveal with the title bar, needs a regular app with a menu.
      guard NSApp.activationPolicy() == .regular, let menu = NSApp.mainMenu,
            menu.items.first?.submenu?.items.contains(where: { $0.keyEquivalent == "," }) == true
      else { throw MarginError("Open window has no menu bar") }
    }
    guard window.frame.size == original.size else { throw MarginError("Original size not restored") }
    window.close()
  }
  try await waitFor({ NSApp.activationPolicy() == .accessory && NSApp.mainMenu?.items.isEmpty != false }, seconds: 2)
  print("Menu bar shown while windows are open and removed after they close")
}

private final class FullScreenTransition: @unchecked Sendable {
  var done = false
}

/// An editor opened in a row must keep its buttons inside the row after the window widens, as on
/// entering full screen. Fresh measurements cannot see the open editor, so the row's own height must win.
@MainActor func checkVocabularyEditResize(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("edit-resize")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  book.today()
  book.edit { $0.entries = ["mechanism", "foster real discussion", "alcohol", "how time flies"].map { StudyEntry(term: $0) } }
  let window = StudyWindow(contentRect: NSRect(x: 80, y: 80, width: 900, height: 640),
                           styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
  defer { window.orderOut(nil) }
  func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
  let host = NSHostingView(rootView: StudyView(book: book, reader: model, speech: model.speech, showStorage: {}))
  window.contentView = host
  window.makeKeyAndOrderFront(nil)
  NSApp.activate(ignoringOtherApps: true)
  try await waitFor({ window.isKeyWindow }, seconds: 5)
  try await Task.sleep(nanoseconds: 600_000_000)
  guard let table = descendants(host).compactMap({ $0 as? NSTableView }).first(where: { $0.numberOfRows == 4 })
  else { throw MarginError("Missing vocabulary table") }
  // Newest first: "alcohol" is the second row.
  let index = 1
  let closed = table.rect(ofRow: index).height
  let rect = table.rect(ofRow: index)
  let location = table.convert(NSPoint(x: rect.minX + 62, y: rect.midY), to: nil)
  for n in 1...2 {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      NSApp.postEvent(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: n, clickCount: n, pressure: 1)!, atStart: false)
    }
  }
  try await waitFor({ window.firstResponder is LookupInput.Editor }, seconds: 4)
  try await waitFor({ table.rect(ofRow: index).height > closed + 20 }, seconds: 2)
  let editing = table.rect(ofRow: index).height
  print("Row height closed", closed, "editing", editing)
  for width in [1500.0, 1100.0, 1700.0] {
    window.setFrame(NSRect(x: 0, y: 0, width: width, height: 800), display: true)
    try await Task.sleep(nanoseconds: 600_000_000)
    let now = table.rect(ofRow: index).height
    print("Width", width, "row height", now)
    guard abs(now - editing) < 1 else { throw MarginError("Editing row resized to \(now), expected \(editing)") }
  }
  window.makeFirstResponder(nil)
  print("Editing row kept its height across window resizes")
}

@MainActor func checkVocabularyScroll(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("long-list")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  book.today()
  book.edit { day in
    day.entries = (1...120).map { StudyEntry(term: "entry \($0)", examples: $0 % 3 == 0 ? ["A sample sentence."] : []) }
  }
  let window = StudyWindow(contentRect: NSRect(x: 130, y: 140, width: 960, height: 600),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
  defer { window.orderOut(nil) }
  func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
  for order in [StudyView.VocabularyOrder.newest, .oldest] {
    UserDefaults.standard.set(order.rawValue, forKey: "vocabularyOrder")
    let host = NSHostingView(rootView: StudyView(book: book, reader: model, speech: model.speech, showStorage: {}))
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    try await Task.sleep(nanoseconds: 500_000_000)
    let views = descendants(host)
    let scrolls = views.compactMap { $0 as? NSScrollView }
    let fields = views.compactMap { $0 as? NSTextField }
    guard let scroll = scrolls.first(where: { $0.bounds.width > 450 && ($0.documentView?.bounds.height ?? 0) > 1500 }),
          let doc = scroll.documentView, let field = fields.first(where: { $0.placeholderString == "输入单词或词组" })
    else { throw MarginError("Missing controls") }
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 1500))
    scroll.reflectScrolledClipView(scroll.contentView)
    try await Task.sleep(nanoseconds: 300_000_000)
    print("Before", order, doc.visibleRect, doc.bounds)
    guard doc.visibleRect.minY > 0, doc.visibleRect.maxY < doc.bounds.maxY else {
      throw MarginError("List did not scroll away from its edges")
    }
    for attempt in 1...3 {
      window.makeFirstResponder(field)
      guard let editor = window.firstResponder as? NSTextView else { throw MarginError("Missing field editor") }
      let term = "added \(order.rawValue) \(attempt)"
      editor.insertText(term, replacementRange: editor.selectedRange())
      editor.insertNewline(nil)
      try await waitFor({ book.day?.entries.last?.term == term }, seconds: 2)
      try await Task.sleep(nanoseconds: 500_000_000)
      let distance = order == .newest ? doc.visibleRect.minY : doc.bounds.maxY - doc.visibleRect.maxY
      print("New entry", order, attempt, "edge offset", distance)
      guard abs(distance) < 2 else { throw MarginError("New entry offscreen") }
    }
  }
}

/// Prints main-thread time per scrolled frame of a 54-entry list, or MARGIN_PERF_COUNT entries. A measurement, not a pass/fail check.
@MainActor func checkVocabularyPerformance(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("perf")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  book.today()
  book.edit { day in
    let count = Int(ProcessInfo.processInfo.environment["MARGIN_PERF_COUNT"] ?? "") ?? 54
    day.entries = (1...count).map { i in
      StudyEntry(term: i % 7 == 0 ? "take something into account \(i)" : "entry \(i)",
                 examples: i % 4 == 0 ? ["Researchers argue that sustained investment in public transport reduces congestion \(i)."] : [])
    }
  }
  let window = StudyWindow(contentRect: NSRect(x: 0, y: 0, width: 1512, height: 900),
                           styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
  defer { window.orderOut(nil) }
  func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
  let opened = Date()
  let host = NSHostingView(rootView: StudyView(book: book, reader: model, speech: model.speech, showStorage: {}))
  window.contentView = host
  window.makeKeyAndOrderFront(nil)
  window.displayIfNeeded()
  print(String(format: "First display %.1f ms", Date().timeIntervalSince(opened) * 1000))
  try await Task.sleep(nanoseconds: 800_000_000)
  guard let scroll = descendants(host).compactMap({ $0 as? NSScrollView })
          .first(where: { $0.bounds.width > 450 && ($0.documentView?.bounds.height ?? 0) > 1500 }),
        let doc = scroll.documentView else { throw MarginError("Missing vocabulary list") }
  var times: [Double] = []
  var y: CGFloat = 0
  var step: CGFloat = 9
  for _ in 0..<600 {
    y += step
    if y > doc.bounds.height - scroll.contentView.bounds.height || y < 0 { step = -step; y += 2 * step }
    let start = DispatchTime.now().uptimeNanoseconds
    scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
    scroll.reflectScrolledClipView(scroll.contentView)
    window.layoutIfNeeded()
    window.displayIfNeeded()
    CATransaction.flush()
    times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    try await Task.sleep(nanoseconds: 1_000_000)
  }
  for (name, part) in [("first pass", Array(times.prefix(times.count / 2))), ("warm", Array(times.suffix(times.count / 2)))] {
    let sorted = part.sorted()
    print(String(format: "Scroll %@ frames %d mean %.2f ms p50 %.2f p95 %.2f max %.2f over 8.3 ms: %d", name, part.count,
                 part.reduce(0, +) / Double(part.count), sorted[part.count / 2], sorted[part.count * 95 / 100],
                 sorted.last!, part.filter { $0 > 8.3 }.count))
  }
}

@MainActor func checkVocabularyClicks(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("clicks")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  model.prefs.modelIdleMinutes = 0.5
  model.prefs.model = "margin-fixture"
  model.prefs.ollamaUrl = CommandLine.arguments[2]
  let book = StudyBook(reader: model)
  book.today()
  book.edit { $0.entries = [StudyEntry(term: "decide", examples: ["I decide today."])] }
  let window = StudyWindow(contentRect: NSRect(x: 100, y: 100, width: 760, height: 190),
    styleMask: [.titled, .closable], backing: .buffered, defer: false)
  defer { window.orderOut(nil) }
  for (point, old, new) in [(NSPoint(x: 62, y: 0), "decide", "choose"),
                            (NSPoint(x: 260, y: -12), "I decide today.", "I choose today."),
                            (NSPoint(x: 238, y: 14), "", "We choose tomorrow.")] {
    let row = book.day!.entries[0]
    window.contentView = NSHostingView(rootView: VocabularyRow(book: book, reader: model,
      speech: model.speech, row: row, remove: {}))
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    try await waitFor({ window.isKeyWindow }, seconds: 5)
    try await Task.sleep(nanoseconds: 350_000_000)
    let view = window.contentView!
    let location = view.convert(NSPoint(x: point.x, y: view.bounds.midY + point.y), to: nil)
    func click(_ count: Int) {
      for n in 1...count {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: n, clickCount: n, pressure: 1)!
          NSApp.postEvent(event, atStart: false)
        }
      }
    }
    if !old.isEmpty {
      click(1)
      do { try await waitFor({ book.selection == old && !book.busy }, seconds: 5) }
      catch { throw MarginError("Click failed for \(old) at \(location) in \(view.bounds), selection \(book.selection), \(book.error)") }
      guard book.feedback == "Study feedback" else { throw MarginError("Missing single-click feedback") }
      book.cancelAnalysis()
      print("Single-click analyzed", old)
    }
    var triggered = false
    let watch = book.$selection.sink { if !$0.isEmpty { triggered = true } }
    click(old.isEmpty ? 1 : 2)
    try await waitFor({ window.firstResponder is LookupInput.Editor }, seconds: 4)
    let editor = window.firstResponder as! LookupInput.Editor
    try await Task.sleep(nanoseconds: UInt64((NSEvent.doubleClickInterval + 0.1) * 1e9))
    watch.cancel()
    guard !triggered, editor.string == old else { throw MarginError("Edit triggered analysis or lost text") }
    let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
      isARepeat: false, keyCode: 36)!
    editor.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
    editor.keyDown(with: enter)
    guard book.day!.entries[0].term == row.term, book.day!.entries[0].examples == row.examples else {
      throw MarginError("IME committed too early")
    }
    editor.unmarkText()
    editor.selectAll(nil)
    editor.insertText(new, replacementRange: editor.selectedRange())
    editor.keyDown(with: enter)
    book.open(book.day!.date)
    guard book.day!.terms == ["choose"], book.day!.entries[0].examples ==
      (old.isEmpty ? ["I choose today.", new] : old == row.term ? row.examples : [new])
    else { throw MarginError("Return did not persist edit") }
    print("Saved", new)
    window.contentView = nil
  }
  window.contentView = NSHostingView(rootView: VocabularyRow(book: book, reader: model,
    speech: model.speech, row: book.day!.entries[0], remove: {}))
  let host = window.contentView!
  window.setContentSize(NSSize(width: 760, height: host.fittingSize.height))
  window.makeKeyAndOrderFront(nil)
  NSApp.activate(ignoringOtherApps: true)
  book.analyze("I choose today.", example: true)
  try await waitFor({ book.selection == "I choose today." && !book.busy && window.isKeyWindow }, seconds: 5)
  try await Task.sleep(nanoseconds: 350_000_000)
  // The first example's delete button sits left of the review button, on the first example line.
  let removePoint = host.convert(NSPoint(x: 680, y: host.isFlipped ? 18 : host.bounds.maxY - 18), to: nil)
  for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
    NSApp.postEvent(NSEvent.mouseEvent(with: type, location: removePoint, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
  }
  try await waitFor({ book.day!.entries[0].examples == ["We choose tomorrow."] }, seconds: 2)
  book.open(book.day!.date)
  guard book.day!.entries[0].examples == ["We choose tomorrow."], book.day!.terms == ["choose"]
  else { throw MarginError("Remove example did not persist") }
  print("Removed first example with its delete button")
  window.contentView = nil
}

@MainActor func checkStudyFeedback(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("feedback")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  model.prefs.speechIdleMinutes = 0.5
  model.prefs.modelIdleMinutes = 0.5
  model.prefs.model = "margin-fixture"
  model.prefs.ollamaUrl = CommandLine.arguments[2]
  let book = StudyBook(reader: model)
  book.today()
  let phrase = "hear me out"
  let word = "decide"
  let example = "Please hear me out."
  let prefs = model.prefs
  let raw = "音标：/test/\n\n原词释义：一丝不苟的\n常用搭配：meticulous care\r\n \n相关词形：meticulously 双语例句：She is meticulous.\n她很细致。"
  let compact = "音标：/test/\n原词释义：一丝不苟的\n常用搭配：meticulous care\n相关词形：meticulously\n双语例句：She is meticulous.\n她很细致。"
  let payload = try JSONEncoder().encode(["explanation": raw])
  let prefix = String(decoding: payload.dropLast(), as: UTF8.self)
  guard let preview = PartialResult.feedback(prefix), StudyBook.compactFeedback(preview) == compact,
        StudyBook.compactFeedback(compact) == compact else { throw MarginError("Inconsistent feedback spacing") }
  let oldKey = CacheStore.key(["study-v2", false, "meticulous", prefs.chinese, prefs.modelSource, prefs.model])
  book.edit { $0.explanations = [oldKey: raw] }
  book.analyze("meticulous", example: false)
  guard !book.busy, book.feedback == compact else { throw MarginError("Old feedback still has blank lines") }
  print("Compact preview and existing cached explanation verified")
  let legacyKey = CacheStore.key(["study-v2", false, phrase, prefs.chinese, prefs.ollamaUrl, prefs.model])
  book.edit {
    $0.entries = [StudyEntry(term: phrase, examples: [example]), StudyEntry(term: word)]
    $0.explanations = [legacyKey: "old word forms"]
  }
  for (text, isExample, kind) in [(phrase, false, "phrase"), (word, false, "word"), (example, true, "example")] {
    book.analyze(text, example: isExample)
    try await waitFor({ !book.busy })
    guard book.feedback == kind + " 1" else { throw MarginError("Wrong initial analysis: " + book.feedback + book.error) }
    book.analyze(text, example: isExample)
    guard !book.busy else { throw MarginError("Cache miss") }
    book.reanalyze()
    guard book.busy else { throw MarginError("Refresh read cache") }
    try await waitFor({ !book.busy })
    guard book.feedback == kind + " 2" else { throw MarginError("Wrong refresh: " + book.feedback) }
    book.open(book.day!.date)
    book.analyze(text, example: isExample)
    guard !book.busy, book.feedback == kind + " 2" else { throw MarginError("Refresh not saved") }
    book.reanalyze()
    try await waitFor({ !book.busy })
    guard !book.error.isEmpty else { throw MarginError("Expected empty response error") }
    book.analyze(text, example: isExample)
    guard !book.busy, book.feedback == kind + " 2" else { throw MarginError("Failed refresh lost cache") }
  }
  print("Phrase cache migration, word and example routing, refresh persistence and failure recovery verified")
  if let real = ProcessInfo.processInfo.environment["MARGIN_STUDY_MODEL"] {
    model.prefs.model = real
    model.prefs.ollamaUrl = "http://127.0.0.1:11434"
    for term in [phrase, word] {
      book.analyze(term, example: false)
      try await waitFor({ !book.busy }, seconds: 160)
      print(term, book.feedback)
      guard book.error.isEmpty, !book.feedback.isEmpty else { throw MarginError(book.error) }
    }
  }
}

@MainActor func checkAnalysisReveal(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("reveal")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  model.prefs.modelIdleMinutes = 0.5
  model.prefs.model = "margin-fixture"
  model.prefs.ollamaUrl = CommandLine.arguments[2]
  let book = StudyBook(reader: model)
  book.today()
  book.edit { day in
    day.entries = (1...20).map { StudyEntry(term: "term \($0)", examples: ["A short example \($0)."]) }
  }
  UserDefaults.standard.set(0.2, forKey: "studyDiscussionDividerFraction")
  let window = StudyWindow(contentRect: NSRect(x: 100, y: 100, width: 960, height: 700),
                           styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
  defer { window.orderOut(nil) }
  func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
  for (index, example) in [(5, false), (5, true), (0, false)] {
    let host = NSHostingView(rootView: StudyView(book: book, reader: model, speech: model.speech, showStorage: {}))
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    try await waitFor({ window.isKeyWindow }, seconds: 5)
    try await Task.sleep(nanoseconds: 500_000_000)
    guard let list = descendants(host).compactMap({ $0 as? NSScrollView }).first(where: { $0.bounds.width > 450 && ($0.documentView?.bounds.height ?? 0) > 900 }),
          let doc = list.documentView else { throw MarginError("No vocabulary viewport") }
    let y = CGFloat(index * 61 + (example ? 18 : 30))
    let point = doc.convert(NSPoint(x: example ? 265 : 55, y: y), to: nil)
    print("Click", point, doc.visibleRect, doc.bounds)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
      NSApp.postEvent(event, atStart: false)
    }
    try await waitFor({ !book.selection.isEmpty && !book.busy }, seconds: 5)
    try await Task.sleep(nanoseconds: 600_000_000)
    guard let split = descendants(host).compactMap({ $0 as? NSSplitView }).first(where: { !$0.isVertical }) else {
      throw MarginError("Missing discussion")
    }
    print("Selected", book.selection, doc.visibleRect, split.bounds, split.arrangedSubviews.map { $0.frame })
    guard book.selection == (example ? "A short example 15." : "term " + String(20 - index)),
          index != 0 || doc.visibleRect.minY == 0,
          doc.visibleRect.minY <= y - 8, doc.visibleRect.maxY >= y + 8,
          split.arrangedSubviews[1].frame.height <= split.bounds.height / 2 + 0.5 else {
      throw MarginError("Covered selection or oversized discussion")
    }
    book.cancelAnalysis()
    window.contentView = nil
  }
}

@MainActor func checkStudyFollowUp(_ model: Reader, _ dir: URL) async throws {
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "followup-scroll" {
    UserDefaults.standard.set(0.62, forKey: "studyDiscussionDividerFraction")
  }
  let folder = dir.appendingPathComponent("study-followup")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  model.prefs.speechIdleMinutes = 0.5
  model.prefs.modelIdleMinutes = 0.5
  model.prefs.model = "margin-fixture"
  model.prefs.ollamaUrl = CommandLine.arguments[2]
  let book = StudyBook(reader: model)
  book.today()
  let term = "hear me out"
  book.edit { $0.entries = [StudyEntry(term: term), StudyEntry(term: "decide")] }
  book.analyze(term, example: false)
  try await waitFor({ !book.busy })
  guard book.canFollowUp, let date = book.day?.date else { throw MarginError(book.error) }
  let files = [".margin.json", ".margin.html"].map { folder.appendingPathComponent(date + $0) }
  let before = try files.map { try Data(contentsOf: $0) }
  book.cancelAnalysis()
  let window = StudyWindow(contentRect: NSRect(x: 100, y: 100, width: 930, height: 640),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
  window.contentView = NSHostingView(rootView: StudyView(book: book, reader: model, speech: model.speech, showStorage: {}))
  window.makeKeyAndOrderFront(nil)
  defer { window.orderOut(nil) }
  func findField(_ view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.placeholderString == "继续追问…" { return field }
    for child in view.subviews { if let field = findField(child) { return field } }
    return nil
  }
  try await Task.sleep(nanoseconds: 250_000_000)
  book.analyze(term, example: false)
  try await waitFor({ findField(window.contentView!) != nil }, seconds: 5)
  guard let field = findField(window.contentView!), window.makeFirstResponder(field),
        let editor = window.firstResponder as? NSTextView else { throw MarginError("Missing follow-up field") }
  if ["study-boundaries", "study-panel", "analysis-reveal", "divider-restore"].contains(ProcessInfo.processInfo.environment["MARGIN_TEST"] ?? "") {
    func splitView(_ v: NSView) -> NSSplitView? {
      if let split = v as? NSSplitView, !split.isVertical, split.arrangedSubviews.count == 2 { return split }
      for child in v.subviews { if let found = splitView(child) { return found } }
      return nil
    }
    try await Task.sleep(nanoseconds: 300_000_000)
    guard let split = splitView(window.contentView!) else { throw MarginError("No split view") }
    let defaults = UserDefaults.standard
    if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "divider-restore" {
      let saved = defaults.double(forKey: "expectedPosition")
      let restored = split.arrangedSubviews[0].frame.height
      guard abs(restored - saved) < 2 else { throw MarginError("Expected divider at \(saved), got \(restored)") }
      print("Divider restored across launches", restored)
    } else {
      let initial = split.arrangedSubviews[0].frame.height
      func drag(x: CGFloat, delta: CGFloat) throws {
        let lower = split.arrangedSubviews[1]
        let y = lower.isFlipped ? lower.bounds.minY + 17 : lower.bounds.maxY - 17
        let point = lower.convert(NSPoint(x: x, y: y), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
          let location = NSPoint(x: point.x, y: point.y + (type == .leftMouseDown ? 0 : delta))
          let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
          window.sendEvent(event)
        }
      }
      try drag(x: split.bounds.midX, delta: 300)
      try await Task.sleep(nanoseconds: 200_000_000)
      let raised = split.arrangedSubviews[0].frame.height
      guard abs(raised - split.bounds.height / 2) <= 1, raised <= initial else { throw MarginError("Handle failed: \(initial) -> \(raised)") }
      try drag(x: 45, delta: -15)
      try await Task.sleep(nanoseconds: 200_000_000)
      let moved = split.arrangedSubviews[0].frame.height
      guard moved > raised + 10 else { throw MarginError("Failed to move divider") }
      defaults.set(moved, forKey: "expectedPosition")
      book.cancelAnalysis()
      try await Task.sleep(nanoseconds: 250_000_000)
      guard defaults.double(forKey: "studyDiscussionDividerFraction") > 0 else { throw MarginError("Missing saved divider") }
      defaults.synchronize()
      print("Stored divider", moved)
    }
    return
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "followup-scroll" {
    func findDiscussion(_ view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView, scroll.bounds.width > 400,
         (scroll.documentView?.bounds.height ?? 0) > 340 { return scroll }
      for child in view.subviews { if let found = findDiscussion(child) { return found } }
      return nil
    }
    editor.insertText("scroll", replacementRange: editor.selectedRange())
    editor.insertNewline(nil)
    try await waitFor({ findDiscussion(window.contentView!) != nil }, seconds: 6)
    guard let scroll = findDiscussion(window.contentView!), let doc = scroll.documentView else {
      throw MarginError("Missing discussion")
    }
    func atBottom() -> Bool { abs(doc.bounds.maxY - doc.visibleRect.maxY) <= 2 }
    try await waitFor({ atBottom() && book.busy }, seconds: 2)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 45))
    scroll.reflectScrolledClipView(scroll.contentView)
    func verticalSplit(_ view: NSView) -> NSSplitView? {
      if let split = view as? NSSplitView, !split.isVertical { return split }
      for child in view.subviews { if let found = verticalSplit(child) { return found } }
      return nil
    }
    guard let split = verticalSplit(window.contentView!), split.arrangedSubviews.count == 2 else {
      throw MarginError("Missing discussion divider")
    }
    let lower = split.arrangedSubviews[1]
    if let image = lower.bitmapImageRepForCachingDisplay(in: lower.bounds) {
      lower.cacheDisplay(in: lower.bounds, to: image)
      let pixel = image.colorAt(x: Int(7 * window.backingScaleFactor), y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB)
      guard let pixel, pixel.blueComponent > pixel.redComponent + 0.05 else {
        throw MarginError("Missing discussion tint: \(String(describing: pixel))")
      }
      print("Discussion background", pixel)
    }
    let position = doc.visibleRect.minY
    let before = scroll.bounds.height
    let upper = split.arrangedSubviews[0].frame.height
    print("Initial", position, before, upper)
    split.setPosition(upper - 40, ofDividerAt: 0)
    let height = doc.bounds.height
    for _ in 0..<20 {
      try await Task.sleep(nanoseconds: 50_000_000)
      guard abs(doc.visibleRect.minY - position) < 1 else { throw MarginError("Scrolled while reading: \(doc.visibleRect)") }
    }
    guard doc.bounds.height > height + 50 else { throw MarginError("No streamed growth") }
    print("Stable while reading", position, height, doc.bounds.height, "pane", before, scroll.bounds.height)
    guard scroll.bounds.height > before + 25, split.arrangedSubviews[0].frame.height < upper - 25 else {
      throw MarginError("Divider did not enlarge discussion")
    }
    scroll.contentView.scroll(to: NSPoint(x: 0, y: doc.bounds.maxY - doc.visibleRect.height))
    scroll.reflectScrolledClipView(scroll.contentView)
    try await waitFor({ !book.busy }, seconds: 9)
    try await Task.sleep(nanoseconds: 250_000_000)
    guard atBottom() else { throw MarginError("Following did not resume") }
    print("Following resumed at bottom")
    split.setPosition(upper, ofDividerAt: 0)
    try await Task.sleep(nanoseconds: 300_000_000)
    guard abs(scroll.bounds.height - before) < 2 else { throw MarginError("Could not shrink discussion") }
    book.cancelAnalysis()
    try await Task.sleep(nanoseconds: 300_000_000)
    guard findField(window.contentView!) == nil else { throw MarginError("Discussion still visible") }
    print("Discussion resized in both directions and dismissed")
    return
  }
  editor.insertText("Q0", replacementRange: editor.selectedRange())
  editor.insertNewline(nil)
  try await waitFor({ !book.busy && book.turns.first?.answer == "A0" }, seconds: 6)
  for i in 1...4 {
    book.question = "Q" + String(i)
    book.ask()
    try await waitFor({ !book.busy })
    guard book.turns.last?.answer == "A" + String(i) else { throw MarginError("Follow-up context failed") }
  }
  book.question = "fail"
  book.ask()
  try await waitFor({ !book.busy })
  guard book.question == "fail", !book.followUpError.isEmpty, book.turns.count == 5,
        book.feedback == "Study feedback", model.turns.isEmpty,
        try files.map({ try Data(contentsOf: $0) }) == before else { throw MarginError("Follow-up isolation failed") }
  book.question = "Q5"
  book.ask()
  book.analyze("decide", example: false)
  try await waitFor({ !book.busy })
  guard book.canFollowUp, book.turns.isEmpty, book.question.isEmpty else { throw MarginError("Selection leaked") }
  book.analyze(term, example: false)
  guard !book.busy, book.canFollowUp else { throw MarginError("Cached lookup unavailable") }
  book.question = "Q0"
  book.ask()
  book.cancelAnalysis()
  guard book.turns.isEmpty, book.question.isEmpty, !book.canFollowUp else { throw MarginError("Close failed") }
  book.analyze("I choose today.", example: true)
  try await waitFor({ !book.busy && findField(window.contentView!) != nil }, seconds: 5)
  guard book.canFollowUp, book.turns.isEmpty else { throw MarginError("Example follow-up unavailable") }
  book.question = "Q0"
  book.ask()
  try await waitFor({ !book.busy })
  guard book.turns.first?.answer == "A0", book.followUpError.isEmpty else { throw MarginError("Example follow-up failed") }
  book.cancelAnalysis()
  print("Example sentence follow-up verified")
  print("Return, five rounds, history, retry, cancellation and unchanged JSON/HTML verified")
  if let real = ProcessInfo.processInfo.environment["MARGIN_STUDY_MODEL"] {
    model.prefs.model = real
    model.prefs.ollamaUrl = "http://127.0.0.1:11434"
    book.analyze(term, example: false)
    try await waitFor({ !book.busy }, seconds: 180)
    book.question = "这个表达适合对同事说吗？"
    book.ask()
    try await waitFor({ !book.busy }, seconds: 180)
    guard let answer = book.turns.first?.answer, !answer.isEmpty else { throw MarginError(book.error + book.followUpError) }
    print("Local follow-up:", answer.prefix(180))
  }
}

@MainActor func checkEngine(_ model: Reader, _ dir: URL) async throws {
  let fixture = CommandLine.arguments[2]
  let engine = model.client.engine
  defer { engine.stop() }
  model.prefs.ollamaUrl = fixture
  model.prefs.model = "margin-fixture"
  await model.detectEngine()
  model.download("qwen3.5:2b")
  model.deleteModel("margin-fixture")
  guard model.prefs.builtIn == false, !engine.isRunning, model.models.count == 1,
        model.transfer == nil, model.deletingModel == nil else { throw MarginError("External isolation failed") }
  var last = ModelTransfer(name: "fixture")
  try await model.client.pull("fixture", from: fixture) { last = $0 }
  var timed = ModelTransfer(name: "timed")
  timed.receive(["digest": "a", "total": Int64(800)], at: 1)
  timed.receive(["digest": "a", "total": Int64(800), "completed": Int64(800)], at: 3)
  guard last.total == 1000, last.completed == 1000, timed.speed == 400,
        last.status == "success" else { throw MarginError("Stream progress failed: \(last)") }
  do {
    try await model.client.pull("fail", from: fixture) { _ in }
    throw MarginError("Ignored pull error")
  } catch where error.localizedDescription == "fixture failure" {}
  print("External selection, simulated pull progress, speed and errors verified")
  let library = dir.appendingPathComponent("Engine/models/manifests/registry.ollama.ai/library")
  let alias = library.appendingPathComponent("margin-test/4b")
  let fm = FileManager.default
  try fm.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
  try fm.copyItem(at: library.appendingPathComponent("qwen3.5/4b"), to: alias)
  // Simulate an upgrade with a configured but unavailable external service.
  model.prefs.builtIn = nil
  model.prefs.ollamaUrl = "http://127.0.0.1:0"
  await model.detectEngine()
  try await waitFor({ !model.connection.isEmpty })
  guard engine.isRunning, model.models.count == 2, model.prefs.model == "qwen3.5:4b",
        model.models.contains(where: { $0.name == "margin-test:4b" && $0.size > 0 }) else {
    throw MarginError("Isolated tags failed: \(model.connection) \(model.models)")
  }
  let view = NSHostingView(rootView: Form { ModelSettings(m: model) }.formStyle(.grouped))
  view.frame = NSRect(x: 0, y: 0, width: 480, height: 540)
  view.layoutSubtreeIfNeeded()
  model.deleteModel("margin-test:4b")
  try await waitFor({ model.deletingModel == nil })
  guard !fm.fileExists(atPath: alias.path), model.models.count == 1,
        model.modelError.isEmpty else { throw MarginError("Delete failed: " + model.modelError) }
  let result = try await model.client.chat(model.prefs, selection: "apple", mode: "selection",
    explanation: nil, history: [], question: nil) { _ in }
  guard !result.isEmpty else { throw MarginError("No response") }
  print("Built-in deletion and real qwen3.5:4b inference:", result.prefix(60))
  guard let previous = engine.releaseAt, previous.timeIntervalSinceNow > 250 else { throw MarginError("No idle deadline") }
  model.prefs.speechIdleMinutes = 0.6
  guard engine.releaseAt == previous else { throw MarginError("Voice settings changed Ollama deadline") }
  model.prefs.modelIdleMinutes = 0.5
  guard model.prefs.speechIdleMinutes == 0.6 else { throw MarginError("Ollama changed speech timeout") }
  let endpoint = try await model.client.endpoint(model.prefs)
  let deadline = engine.releaseAt
  guard let deadline, deadline.timeIntervalSinceNow <= 30, (engine.memoryBytes ?? 0) > 100_000_000
  else { throw MarginError("Idle time update or memory failed: \(engine.memoryBytes as Any)") }
  model.speech.speak("The two engines now have separate timers.")
  try await waitFor({ model.speech.loaded && model.speech.active == nil })
  guard let speechDeadline = model.speech.releaseAt, speechDeadline > deadline, engine.releaseAt == deadline,
        (model.speech.memoryBytes ?? 0) > 0 else { throw MarginError("Timers not independent") }
  print("Physical footprint Ollama/Kokoro:", engine.memoryBytes!, model.speech.memoryBytes!, deadline, speechDeadline)
  try await waitFor({ !engine.isRunning }, seconds: 35)
  guard engine.memoryBytes == 0, model.speech.loaded, (try? await model.client.models(endpoint)) == nil
  else { throw MarginError("Internal server not released independently") }
  try await waitFor({ !model.speech.loaded }, seconds: 15)
  guard model.speech.memoryBytes == 0 else { throw MarginError("Speech helper still alive") }
  print("Both idle deadlines verified")
  let restarted = try await model.client.chat(model.prefs, selection: "pear", mode: "selection",
    explanation: nil, history: [], question: nil) { _ in }
  guard !restarted.isEmpty, engine.isRunning else { throw MarginError("Could not restart engine") }

  model.prefs.ollamaUrl = fixture
  model.switchEngine(false)
  try await waitFor({ !model.connection.isEmpty })
  guard !engine.isRunning, !engine.enabled, model.prefs.model == "margin-fixture",
        model.prefs.internalModel == "qwen3.5:4b" else { throw MarginError("Engine switch failed") }
  print("Returned to external model")
}

@MainActor func checkRemoteAPI(_ model: Reader) async throws {
  let base = CommandLine.arguments[2] + "/v1"
  defer { APIKeychain.delete(base) }
  for bad in ["http://example.com/v1", "ftp://api.openai.com", "https://user:pw@api.openai.com/v1",
              "https://api.openai.com/v1?x=1"] {
    guard (try? RemoteAPI.address(bad)) == nil else { throw MarginError("Accepted \(bad)") }
  }
  guard try RemoteAPI.address("https://API.openai.com/v1/") == "https://api.openai.com/v1",
        try RemoteAPI.address(base + "/") == base else { throw MarginError("Address normalization failed") }
  model.prefs.model = "margin-fixture"
  model.prefs.ollamaUrl = CommandLine.arguments[2]
  model.prefs.builtIn = false
  model.switchEngine(.remote)
  model.switchProvider("custom-openai")
  model.prefs.remoteBase = base
  guard !model.client.engine.enabled, model.prefs.externalModel == "margin-fixture",
        model.prefs.modelSource == "remote:openai:" + base else { throw MarginError("Remote switch failed") }
  await model.refreshModels()
  guard model.models.isEmpty, model.connection.contains("API Key") else {
    throw MarginError("Missing key was not reported: \(model.connection)")
  }
  APIKeychain.delete(base)
  try APIKeychain.save("wrong-key", for: base)
  await model.refreshModels()
  guard model.connection.contains("HTTP 401"), model.connection.contains("invalid api key") else {
    throw MarginError("401 not reported: \(model.connection)")
  }
  try APIKeychain.save("fixture-key", for: base)
  guard APIKeychain.read(base) == "fixture-key" else { throw MarginError("Keychain update failed") }
  await model.refreshModels()
  guard model.models.map(\.name) == ["fixture-chat"] else { throw MarginError("Model list: \(model.models)") }
  model.prefs.model = "fixture-chat"
  for provider in ["custom-openai", "custom-anthropic"] {
    model.switchProvider(provider)
    model.prefs.remoteBase = base
    model.prefs.model = "fixture-chat"
    await model.refreshModels()
    guard model.models.map(\.name) == ["fixture-chat"] else { throw MarginError("\(provider) list failed") }
    var previews = 0
    let raw = try await model.client.chat(model.prefs, selection: "margin", mode: "word", explanation: nil,
      history: [], question: nil) { prefix in
        if PartialResult.read(prefix, mode: "word") != nil { previews += 1 }
      }
    let parsed = try JSONDecoder().decode(Explanation.self, from: Data(raw.utf8)).validated("word")
    guard parsed.meaning == "页边", previews > 0 else { throw MarginError("\(provider) word failed: \(raw)") }
    let gloss = try await model.client.chat(model.prefs, selection: "margin", mode: "selection",
      explanation: nil, history: [], question: nil) { _ in }
    let answer = try await model.client.chat(model.prefs, selection: "margin", mode: "word",
      explanation: parsed, history: [Turn(question: "Q0", answer: "A0")], question: "Q1") { _ in }
    guard gloss == "页边、余地", answer == "Remote follow-up Q1" else {
      throw MarginError("\(provider) chat failed: \(gloss) \(answer)")
    }
  }
  print("Remote OpenAI-compatible and Anthropic protocols, keychain and errors verified")
  let names = ["qwen-flash", "qwen3-max", "qwen-plus", "gpt-5-mini", "text-flash-001"]
    .map { ModelChoice(name: $0, parameters: "") }
  guard RemoteAPI.filter(names, "FLASH").map(\.name) == ["qwen-flash", "text-flash-001"],
        RemoteAPI.filter(names, "q3 max").map(\.name) == ["qwen3-max"],
        RemoteAPI.filter(names, "gpt5m").map(\.name) == ["gpt-5-mini"],
        RemoteAPI.filter(names, " ").count == names.count else { throw MarginError("Model search failed") }
  func thinking(_ base: String, _ anthropic: Bool = false, _ on: Bool = false) -> String {
    let options = RemoteAPI.thinkingOptions(base: base, anthropic: anthropic, thinking: on)
    return String(decoding: try! JSONSerialization.data(withJSONObject: options, options: .sortedKeys),
                  as: UTF8.self)
  }
  guard thinking("https://dashscope.aliyuncs.com/compatible-mode/v1") == #"{"enable_thinking":false}"#,
        thinking("https://dashscope-intl.aliyuncs.com/compatible-mode/v1", false, true)
          == #"{"enable_thinking":true}"#,
        thinking("https://api.openai.com/v1") == #"{"reasoning_effort":"none"}"#,
        thinking("https://generativelanguage.googleapis.com/v1beta/openai") == #"{"reasoning_effort":"none"}"#,
        thinking("https://api.openai.com/v1", false, true) == "{}",
        thinking("https://api.anthropic.com/v1", true) == "{}",
        thinking("https://api.anthropic.com/v1", true, true).contains(#""type":"enabled""#),
        thinking(base) == "{}" else { throw MarginError("Thinking switches failed") }
  print("Model search and thinking switches verified")
  model.switchProvider("custom-openai")
  guard model.prefs.model == "fixture-chat", model.prefs.remoteModels?["custom-anthropic"] == "fixture-chat"
  else { throw MarginError("Provider model memory failed") }
  let view = NSHostingView(rootView: Form { ModelSettings(m: model) }.formStyle(.grouped))
  view.frame = NSRect(x: 0, y: 0, width: 480, height: 540)
  view.layoutSubtreeIfNeeded()
  model.switchEngine(.ollama)
  try await waitFor({ !model.connection.isEmpty })
  guard model.prefs.remote == false, model.prefs.model == "margin-fixture",
        model.prefs.modelSource == CommandLine.arguments[2] else { throw MarginError("Return to Ollama failed") }
  print("Returned to external Ollama")
}

@MainActor func checkModelStorage(_ m: Reader, _ dir: URL) async throws {
  let fm = FileManager.default
  let engine = m.client.engine
  defer { engine.stop() }
  let original = engine.defaultFolder
  guard engine.folder == original, original.path.hasPrefix(dir.path + "/") else { throw MarginError("Not isolated") }
  let source = dir.appendingPathComponent("Test 中文 model.gguf")
  let files = try ModelFiles.inventory(original)
  let main = files.max { $0.value < $1.value }!
  try fm.copyItem(at: original.appendingPathComponent(main.key), to: source)
  let target = dir.appendingPathComponent("Margin Models", isDirectory: true)
  m.prefs.builtIn = true
  await m.refreshModels()
  guard m.modelBytes ?? 0 >= main.value, m.models.count == 1 else { throw MarginError("Size failed " + m.connection) }
  let view = NSHostingView(rootView: Form { ModelSettings(m: m) }.formStyle(.grouped))
  view.frame = NSRect(x: 0, y: 0, width: 475, height: 600)
  view.layoutSubtreeIfNeeded()
  func finish() async throws {
    try await waitFor({ !m.managingModels }, seconds: 180)
    guard m.modelError.isEmpty else { throw MarginError(m.modelError) }
  }
  let bad = dir.appendingPathComponent("invalid.gguf")
  try Data("bad".utf8).write(to: bad)
  m.importModel(bad)
  try await waitFor({ !m.managingModels })
  guard !m.modelError.isEmpty, m.models.count == 1 else { throw MarginError("Invalid file accepted") }
  m.clearModels()
  try await finish()
  guard m.models.isEmpty, fm.fileExists(atPath: source.path) else { throw MarginError("Clear failed") }
  m.importModel(source)
  try await finish()
  guard m.models.count == 1, m.prefs.model.hasPrefix("local-test-model-"),
        m.modelBytes ?? 0 >= main.value else { throw MarginError("Import failed " + m.connection) }
  let installed = m.models
  print("Real GGUF imported", installed)
  m.importModel(source)
  try await waitFor({ !m.managingModels })
  guard !m.modelError.isEmpty, m.models == installed else { throw MarginError("Duplicate not rejected") }
  m.moveModels(to: dir)
  try await waitFor({ !m.managingModels })
  guard !m.modelError.isEmpty, engine.folder == original, m.models == installed else { throw MarginError("Conflict handling failed") }
  m.moveModels(to: target)
  try await finish()
  guard engine.folder.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path, m.models == installed,
        BuiltinEngine(directory: dir).folder.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path,
        !fm.fileExists(atPath: original.appendingPathComponent(main.key).path) else { throw MarginError("Relocation failed " + m.connection) }
  let text = try await m.client.chat(m.prefs, selection: "apple", mode: "selection",
    explanation: nil, history: [], question: nil) { _ in }
  guard !text.isEmpty else { throw MarginError("Empty inference") }
  print("Real inference after relocation:", text.prefix(80))
  m.moveModels(to: original)
  try await finish()
  guard engine.customFolder == nil, m.models == installed else { throw MarginError("Default restore failed") }
  m.clearModels()
  try await finish()
  guard m.models.isEmpty, m.modelBytes == 0, fm.fileExists(atPath: source.path) else {
    throw MarginError("Cleanup incomplete: \(try ModelFiles.inventory(original))")
  }
  print("Storage size, invalid and duplicate input, conflict, relocation, restore and cleanup passed")
}

@MainActor func checkStudyDesign(_ model: Reader, _ dir: URL) async throws {
  let folder = dir.appendingPathComponent("design")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  model.useFolder(folder)
  let book = StudyBook(reader: model)
  for i in (0...6).reversed() { book.createOrOpen(Calendar.current.date(byAdding: .day, value: -i, to: Date())!) }
  let example = "People often conflate confidence with competence."
  let audio = ProcessInfo.processInfo.environment["MARGIN_TEST"] == "expression-audio"
  let wrapping = audio || ProcessInfo.processInfo.environment["MARGIN_TEST"] == "expression-wrap"
  var passage = Passage(title: "The Loudest Voice in the Room", sentences: [
    "Hear me out before you dismiss the idea.", example, "In a debate, a loud voice can carry more weight than a careful argument.",
    "A semantic dispute in our class nearly turned into a scuffle.", "Strict rules can stifle debate, but interruptions can suffocate it."],
    expressions: [.init(quote: example, pattern: "People often conflate A with B.", usage: "人们常把 A 与 B 混为一谈。适合在论述开头指出一种常见误解。",
      example: "People often conflate economic growth with social progress.", translation: "人们常把经济增长与社会进步混为一谈。")], paragraphStarts: [3])
  if wrapping {
    let sentence = "The proposed project seemed financially risky, yet we could not let budget constraints stop our community from building a much-needed public library near the local school."
    passage.expressions = [nil, "拟议的项目看起来有财务风险，但我们不能让预算限制阻止社区在当地学校附近建造一座急需的公共图书馆。"].map {
      Passage.Expression(quote: example, pattern: "A seemed risky, yet B.", usage: "表示让步。", example: sentence, translation: $0)
    }
  }
  book.edit {
    $0.entries = [StudyEntry(term: "suffocate"), StudyEntry(term: "scuffle"),
      StudyEntry(term: "stifle",examples: ["Strict rules can stifle creativity."]),
      StudyEntry(term: "semantic",examples: ["The two terms have a subtle semantic difference."]),
      StudyEntry(term: "conflate",examples: [example]), StudyEntry(term: "hear me out",examples: ["Just hear me out before you make a decision."])]
    $0.passage = passage
    $0.sourceStyle = .ielts
    $0.sourceTerms = $0.terms
    $0.explanations = [CacheStore.key(["study-v2",false,"conflate",model.prefs.chinese,model.prefs.modelSource,model.prefs.model]):
      "音标：/kənˈfleɪt/\n原词释义：动词，混淆，把两个不同的概念合并为一。\n常用搭配：conflate A with B  把 A 与 B 混为一谈\n相关词形：conflation（名词，混淆）"]
  }
  let window = StudyWindow(contentRect: NSRect(x: 10, y: 20, width: 1200, height: 820),
                           styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
  window.titlebarAppearsTransparent = true
  window.titleVisibility = .hidden
  defer { window.orderOut(nil) }
  let pages: [StudyView.Page] = wrapping ? [.writing, .writing] : [.words, .reading, .dictation, .writing]
  for (index, page) in pages.enumerated() {
    if wrapping { window.setContentSize(NSSize(width: index == 0 ? 1200 : 820, height: 820)) }
    window.contentView = NSHostingView(rootView: StudyView(book: book, reader: model, speech: model.speech,
                                                         showStorage: {}, page: page))
    window.makeKeyAndOrderFront(nil)
    try await Task.sleep(nanoseconds: 220_000_000)
    if page == .words { book.analyze("conflate", example: false) }
    try await Task.sleep(nanoseconds: 350_000_000)
    let v = window.contentView!
    print("Rendered", page, v.bounds, v.fittingSize)
    guard v.fittingSize.width <= 1200, v.fittingSize.height <= 820 else { throw MarginError("Overflow") }
    if let path = ProcessInfo.processInfo.environment["MARGIN_STUDY_PREVIEW"],
       let image = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
      v.cacheDisplay(in: v.bounds, to: image)
      try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + (wrapping ? "-\(index)" : "") + "-\(page).png"))
    }
    if audio {
      let text = passage.expressions[0].example
      let speech = model.speech
      // Center of the first speaker in this fixed fixture, measured from the top left.
      func clickSpeaker() {
        let point = v.convert(NSPoint(x: 399, y: 310), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
          NSApp.postEvent(event, atStart: false)
        }
      }
      NSApp.activate(ignoringOtherApps: true)
      window.makeKeyAndOrderFront(nil)
      try await Task.sleep(nanoseconds: 200_000_000)
      guard !speech.loaded else { throw MarginError("Unexpected preload") }
      clickSpeaker()
      try await waitFor({ speech.active == text || !speech.error.isEmpty }, seconds: 4)
      try await waitFor({ speech.playingIndex == 0 || !speech.error.isEmpty }, seconds: 60)
      guard speech.active == text, speech.error.isEmpty, speech.loaded == (index == 0) else {
        throw MarginError("Example audio or reuse failed: " + speech.error)
      }
      try await Task.sleep(nanoseconds: 400_000_000)
      clickSpeaker()
      try await waitFor({ speech.active == nil }, seconds: 3)
      speech.releaseHelper()
      print(index == 0 ? "Generated and stopped English example" : "Replayed from cache and stopped")
    }
    book.cancelAnalysis()
  }
}

@MainActor func runTest() async throws {
  let dir = URL(fileURLWithPath: CommandLine.arguments[1])
  let isPanelTest = ProcessInfo.processInfo.environment["MARGIN_TEST"] == "study-panel"
  if isPanelTest {
    var old = Preferences()
    old.speechIdleMinutes = 7.5
    UserDefaults.standard.set(try JSONEncoder().encode(old), forKey: "nativePreferences")
  }
  let model = try Reader(cache: CacheStore(directory: dir))
  if isPanelTest {
    model.prefs.speechIdleMinutes = 1
    guard model.prefs.modelIdleMinutes == 7.5 else { throw MarginError("Legacy timer migration failed") }
    let answer = followUpMarkdown("好的，**rhythm**\n\n**1. 词形变换**\n\n*  **名词 (noun)**: rhythm")
    guard String(answer.characters) == "好的，rhythm\n\n1. 词形变换\n\n• 名词 (noun): rhythm",
          answer.runs.filter({ $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }).count == 3
    else { throw MarginError("Markdown formatting failed: \(answer)") }
    print("Legacy timeouts and Markdown verified")
    try await checkStudyFollowUp(model, dir)
    return try await checkReviewPosition(model, dir)
  }
  if ["expression-wrap", "expression-audio"].contains(ProcessInfo.processInfo.environment["MARGIN_TEST"] ?? "") {
    return try await checkStudyDesign(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "study-design" {
    try await checkStudyDesign(model, dir)
    try await checkPlaybackControls(model, dir)
    try await checkPassageSelection(model)
    return try await checkVocabularyScroll(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "study-boundaries" {
    try await checkStudyFollowUp(model, dir)
    return try await checkDictationAndDeletion(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "divider-restore" {
    return try await checkStudyFollowUp(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "passage-controls" {
    try await checkPlaybackControls(model, dir)
    return try await checkPassageSelection(model)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "model-storage" {
    return try await checkModelStorage(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "remote-api" {
    return try await checkRemoteAPI(model)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "engine" {
    return try await checkEngine(model, dir)
  }
  if ["study-followup", "followup-scroll"].contains(ProcessInfo.processInfo.environment["MARGIN_TEST"] ?? "") {
    return try await checkStudyFollowUp(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "vocabulary-scroll" {
    return try await checkVocabularyScroll(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "vocabulary-edit-resize" {
    return try await checkVocabularyEditResize(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "vocabulary-perf" {
    return try await checkVocabularyPerformance(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "fullscreen" {
    return try await checkFullScreen(model)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "analysis-reveal" {
    try await checkAnalysisReveal(model, dir)
    return try await checkStudyFollowUp(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "vocabulary-clicks" {
    return try await checkVocabularyClicks(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "study-feedback" {
    return try await checkStudyFeedback(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "vocabulary-order" {
    return try checkVocabularyOrder(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "passage-cleanup" {
    return try checkPassageCleanup(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "review-position" {
    return try await checkReviewPosition(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "review" {
    return try await checkReview(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "dictation-add" {
    return try await checkDictationAdd(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "word-search" {
    return try await checkWordSearch(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "date-search" {
    return try checkDateSearch(model, dir)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "window-keys" {
    return try await checkWindowShortcuts(model)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "selection" {
    return try await checkPassageSelection(model)
  }
  if ProcessInfo.processInfo.environment["MARGIN_TEST"] == "vocabulary" {
    return try await checkVocabulary(model, dir)
  }
  if ["dictation-dates", "dictation-length"].contains(ProcessInfo.processInfo.environment["MARGIN_TEST"] ?? "") {
    return try await checkDictationAndDeletion(model, dir)
  }
  for index in 0..<12 {
    try model.cache.put("text", String(index), "word", Data(repeating: 1, count: 5),
                        model.cache.epoch["text"]!, model.prefs)
  }
  try model.cache.put("audio", "sample", "voice", Data([1, 2, 3]),
                      model.cache.epoch["audio"]!, model.prefs)
  model.refreshCache()
  guard model.cacheSummaries["text"]?.count == 12, model.cacheSummaries["text"]?.bytes == 60,
        model.cacheSummaries["audio"]?.count == 1, model.cacheSummaries["audio"]?.bytes == 3
  else { throw MarginError("Incorrect per-category cache totals") }
  try model.cache.remove("text")
  model.refreshCache()
  guard model.cacheSummaries["text"]?.count == 0, model.cacheSummaries["text"]?.bytes == 0,
        model.cacheSummaries["audio"]?.bytes == 3
  else { throw MarginError("Clearing word cache changed the wrong totals") }
  try model.cache.remove("audio")
  let delegate = AppDelegate(model: model)
  defer {
    delegate.panel.orderOut(nil)
    delegate.preferences.orderOut(nil)
    model.speech.releaseHelper()
  }
  delegate.applicationDidFinishLaunching(
    Notification(name: NSApplication.didFinishLaunchingNotification))
  model.prefs.speechIdleMinutes = 0.5
  model.prefs.modelIdleMinutes = 0.5
  model.prefs.ollamaUrl = CommandLine.arguments[2]
  model.prefs.model = "margin-fixture"
  let book = delegate.study
  let folder = dir.appendingPathComponent("study")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try model.cache.put("text", "legacy", "word", Data([7]), model.cache.epoch["text"]!, model.prefs)
  try model.cache.put("audio", "legacy", "sound", Data([8]), model.cache.epoch["audio"]!, model.prefs)
  let oldEpoch = model.cache.epoch["text"]!
  model.useFolder(folder)
  guard model.folderError.isEmpty, book.folder?.path == folder.path,
        model.cache.get("text", "legacy", model.prefs) == Data([7]),
        model.cache.get("audio", "legacy", model.prefs) == Data([8]),
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("PopupCache/cache.sqlite").path)
  else { throw MarginError("Cache relocation failed: " + model.folderError) }
  try model.cache.put("text", "late", "late", Data([9]), oldEpoch, model.prefs)
  guard model.cache.summary("text")?.count == 1 else { throw MarginError("Stale write after folder switch") }
  try model.cache.remove("text")
  try model.cache.remove("audio")
  delegate.showStudy()
  book.today()
  book.edit {
    $0.style = .six
    $0.entries = [StudyEntry(term: "take part in", examples: ["I takes part in sports."]),
                  StudyEntry(term: "change")]
  }
  book.today()
  guard book.dates.count == 1, book.day?.entries.count == 2, !model.speech.loaded else {
    throw MarginError("Daily sheet was overwritten or loaded speech")
  }
  let second = dir.appendingPathComponent("other")
  try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
  model.useFolder(second)
  guard book.day == nil, book.dates.isEmpty, model.cache.summary("text")?.count == 0 else {
    throw MarginError("Folder switch leaked data")
  }
  try model.cache.put("text", "other", "word", Data([3]), model.cache.epoch["text"]!, model.prefs)
  model.useFolder(second.appendingPathComponent("PopupCache/cache.sqlite"))
  guard !model.folderError.isEmpty, model.cache.summary("text")?.count == 1 else {
    throw MarginError("Invalid directory changed active storage")
  }
  model.useFolder(folder)
  guard let original = book.day, original.entries.count == 2, model.cache.summary("text")?.count == 0
  else { throw MarginError("Could not restore study folder") }
  let restarted = try Reader(cache: CacheStore(directory: dir))
  guard restarted.dataFolder?.path == folder.path, restarted.cache.summary("audio")?.count == 0,
        StudyBook(reader: restarted).day?.date == original.date else {
    throw MarginError("Folder did not survive restart")
  }
  let vocabulary = folder.appendingPathComponent(original.date + ".margin-audio/vocabulary")
  guard !FileManager.default.fileExists(atPath: vocabulary.path) else {
    throw MarginError("Study vocabulary audio generated too early")
  }
  for text in ["change", "take part in", "I takes part in sports."] {
    book.pronounce(text)
    try await waitFor({ model.speech.active == nil })
    guard model.speech.loaded, model.speech.error.isEmpty, model.cache.summary("audio")?.count == 0 else {
      throw MarginError("Study pronunciation failed or entered popup cache: " + model.speech.error)
    }
    model.speech.releaseHelper()
    try model.cache.remove("audio")
    book.pronounce(text)
    guard !model.speech.loaded, model.speech.playingIndex == 0 else {
      throw MarginError("Vocabulary audio was not reused")
    }
    book.pronounce(text)
    guard model.speech.active == nil else { throw MarginError("Vocabulary playback did not stop") }
  }
  guard try FileManager.default.contentsOfDirectory(atPath: vocabulary.path).count == 3 else {
    throw MarginError("Expected three independent study recordings")
  }
  print("Storage switching, migration and lazy vocabulary audio verified")
  let line = StudyLine("Take part in it, don't change changes!", terms: book.day!.terms)
  guard line.blanks(targetsOnly: true).count == 5, line.blanks(targetsOnly: false).count == 7,
        line.pieces.map(\.text).joined() == "Take part in it, don't change changes!" else {
    throw MarginError("Dictation token boundaries failed")
  }
  let inflected = StudyLine("Children took part in a debate and improved.",
                            terms: ["child", "take part in", "improve", "bat", "improvement"])
  let marked = inflected.blanks(targetsOnly: true).map { inflected.pieces[$0].text }
  guard marked == ["Children", "took", "part", "in", "improved"] else {
    throw MarginError("Unexpected inflection matches: " + marked.joined(separator: ", "))
  }
  if let real = ProcessInfo.processInfo.environment["MARGIN_STUDY_MODEL"] {
    model.prefs.ollamaUrl = "http://127.0.0.1:11434"
    model.prefs.model = real
  }
  for (text, example) in [("take part in", false), ("I takes part in sports.", true)] {
    book.analyze(text, example: example)
    try await waitFor({ !book.busy }, seconds: 190)
    guard !book.feedback.isEmpty, book.error.isEmpty else { throw MarginError("Analysis failed: " + book.error) }
    print("Study analysis:", book.feedback.prefix(180))
    let saved = book.feedback
    book.cancel()
    book.analyze(text, example: example)
    guard !book.busy, book.feedback == saved else { throw MarginError("Saved feedback missing") }
    book.cancel()
  }
  book.generate()
  try await waitFor({ !book.busy }, seconds: 190)
  if let candidate = book.candidate {
    throw MarginError("Unexpected missing terms: " + candidate.missing.joined(separator: ", "))
  }
  try await waitFor({ !book.summarizing }, seconds: 190)
  guard let day = book.day, let passage = day.passage, !passage.expressions.isEmpty,
        book.error.isEmpty, book.summaryError.isEmpty else {
    throw MarginError("Generation failed: " + book.error + book.summaryError)
  }
  print("Generated:", passage.title, passage.sentences, passage.expressions.first!.pattern)
  let brief = try Passage.generated(from: "They took part in a change.")
  let long = Passage(title: "Reading", sentences: Array(repeating: "Plans change.", count: 101))
  try long.validate()
  guard brief.sentences.count == 1, brief.missingTerms(day.terms).isEmpty,
        let window = NSApp.windows.first(where: { $0 is StudyWindow }) as? StudyWindow else {
    throw MarginError("Single-sentence passage or study window check failed")
  }
  let soundFolder = folder.appendingPathComponent(day.date + ".margin-audio")
  func recordings() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: soundFolder.path).filter { $0.hasSuffix(".wav") }
  }
  guard try recordings().isEmpty, model.speech.studyIndex == nil else {
    throw MarginError("Passage audio was generated before Read all")
  }
  func space(repeating: Bool = false) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
      isARepeat: repeating, keyCode: 49)!
    window.sendEvent(event)
  }
  window.contentView = NSHostingView(rootView: StudyView(book: book, reader: model, speech: model.speech,
                                                       showStorage: {}, page: .reading))
  try await waitFor({ window.playbackControl?.action != nil }, seconds: 5)
  space()
  guard model.speech.preparing == (passage.sentences.count > 1), model.speech.playingIndex == nil else {
    throw MarginError("Read all skipped audio preparation")
  }
  try await waitFor({ model.speech.playingIndex != nil || model.speech.studyIndex == nil }, seconds: 180)
  guard model.speech.playingIndex == 0, !model.speech.preparing else {
    throw MarginError("Playback did not start at sentence one: " + model.speech.error)
  }
  model.speech.passageRate = .fast
  space()
  space(repeating: true)
  guard model.speech.paused, model.speech.playingIndex == 0 else { throw MarginError("Space pause failed") }
  model.speech.passageRate = .slow
  let files = try recordings()
  let html = try String(contentsOf: folder.appendingPathComponent(day.date + ".margin.html"), encoding: .utf8)
  guard files.filter({ $0.hasSuffix(".wav") }).count == passage.sentences.count,
        model.cache.summary("audio")?.count == 0, html.contains("<mark>"), html.contains("<table>"),
        model.speech.error.isEmpty else { throw MarginError("Missing study audio or formatted export") }
  space()
  guard !model.speech.paused else { throw MarginError("Resume failed") }
  if passage.sentences.count > 1 { try await waitFor({ model.speech.playingIndex == 1 }) }
  book.cancel()
  model.speech.releaseHelper()
  book.audio()
  guard model.speech.playingIndex == 0, !model.speech.loaded else { throw MarginError("Replay failed") }
  book.cancel()
  window.contentView = NSHostingView(rootView: StudyView(book: book, reader: model, speech: model.speech,
                                                       showStorage: {}, page: .dictation))
  try await waitFor({ window.playbackControl?.action != nil && window.firstResponder is NSTextView }, seconds: 5)
  guard model.speech.studyIndex == nil else { throw MarginError("Dictation played automatically") }
  space()
  guard model.speech.playingIndex == 0 else { throw MarginError("Space did not start dictation") }
  let field = window.firstResponder
  let answersBeforeSpace = book.day?.answers
  space()
  guard model.speech.paused, window.firstResponder === field, (field as? NSTextView)?.string == "",
        book.day?.answers == answersBeforeSpace else { throw MarginError("Dictation space changed the field") }
  space()
  guard !model.speech.paused, window.firstResponder === field else { throw MarginError("Dictation resume failed") }
  book.cancel()
  window.contentView = NSHostingView(rootView: StudyView(book: book, reader: model, speech: model.speech,
                                                       showStorage: {}))
  var durations: [TimeInterval] = []
  for rate in [Speech.PassageRate.slow, .normal, .fast] {
    model.speech.passageRate = rate
    let start = ProcessInfo.processInfo.systemUptime
    book.audio(sentence: 0)
    guard model.speech.playingIndex == 0, !model.speech.loaded else {
      throw MarginError("Rate switch did not reuse sentence audio")
    }
    try await waitFor({ model.speech.playingIndex == nil })
    durations.append(ProcessInfo.processInfo.systemUptime - start)
  }
  guard durations[0] > durations[1], durations[1] > durations[2],
        UserDefaults.standard.float(forKey: "passageRate") == 1.2 else {
    throw MarginError("Playback rate test failed: \(durations)")
  }
  model.speech.passageRate = .normal
  print("Read-all preparation, highlights and space controls verified. Dictation durations:", durations)
  book.edit(export: false) { $0.answers["all-0-0"] = "Take" }
  let restored = StudyBook(reader: model)
  guard restored.day?.answers["all-0-0"] == "Take", restored.day?.passage?.title == passage.title,
        restored.day?.entries.first?.examples.count == 1 else { throw MarginError("Study restore failed") }
  let untitled = try Passage.generated(from: "They took part in the race. Their plans changed.")
  guard untitled.sentences.count == 2, untitled.missingTerms(day.terms).isEmpty else {
    throw MarginError("A titleless passage lost its opening sentence")
  }
  let partial = try Passage.generated(from: "A new day\nThey took part in the race. They won!")
  book.review(partial)
  guard book.candidate?.missing == ["change"], book.day?.passage?.title == passage.title,
        book.day?.answers["all-0-0"] == "Take", model.speech.studyIndex == nil else {
    throw MarginError("Draft changed existing study material")
  }
  book.discardCandidate()
  guard book.candidate == nil, StudyBook(reader: model).day?.answers["all-0-0"] == "Take" else {
    throw MarginError("Discard failed")
  }
  if ProcessInfo.processInfo.environment["MARGIN_STUDY_MODEL"] == nil {
    book.review(partial)
    book.acceptCandidate()
    try await waitFor({ !book.summarizing && model.speech.studyIndex == nil })
    let reopened = StudyBook(reader: model)
    guard reopened.day?.passage?.title == partial.title, reopened.day?.answers.isEmpty == true,
          reopened.day?.passage?.expressions.count == 1 else {
      throw MarginError("Accepted partial passage could not be reopened")
    }
  }
  print("Daily study, coverage review, speech sequence, persistence and dictation verified")
  NSApp.windows.first(where: { $0 is StudyWindow })?.close()
  model.speech.releaseHelper()
  model.prefs.ollamaUrl = CommandLine.arguments[2]
  model.prefs.model = "margin-fixture"
  delegate.showSettings()
  guard delegate.preferences.isVisible && !model.speech.loaded else {
    throw MarginError("Opening Settings loaded speech.")
  }
  let clipboard = NSPasteboard.withUniqueName()
  defer { clipboard.releaseGlobally() }
  clipboard.setString("First 🌱\nsecond", forType: .string)
  delegate.openInput(pasteboard: clipboard)
  try await waitFor({
    guard let editor = delegate.panel.firstResponder as? LookupInput.Editor else { return false }
    return editor.selectedRange() == NSRange(location: 0, length: "First 🌱\nsecond".utf16.count)
  }, seconds: 5)
  let initialEditor = delegate.panel.firstResponder as! LookupInput.Editor
  initialEditor.insertText("replacement", replacementRange: NSRange(location: NSNotFound, length: 0))
  guard model.input == "replacement", model.selected.isEmpty else {
    throw MarginError("Typing did not replace the selected clipboard text")
  }
  clipboard.clearContents()
  clipboard.setString("Margin", forType: .string)
  delegate.openInput(pasteboard: clipboard)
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
  guard editor.string == "Margin", editor.selectedRange() == NSRange(location: 0, length: 6),
        model.selected.isEmpty else { throw MarginError("Reopening did not select fresh clipboard text") }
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
  guard let deadline = model.speech.releaseAt else {
    throw MarginError("No release deadline after playback")
  }
  print("Idle release scheduled in seconds:", deadline.timeIntervalSinceNow)
  do {
    try await waitFor({ !model.speech.loaded }, seconds: 40)
  } catch {
    print("Idle timeout: active", model.speech.active != nil, "minutes", model.prefs.speechIdleMinutes,
          "remaining seconds", model.speech.releaseAt?.timeIntervalSinceNow as Any)
    throw error
  }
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
