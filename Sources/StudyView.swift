import SwiftUI

final class StudyWindow: NSWindow {
  weak var playbackControl: PlaybackKeyView?
  weak var dictationKeys: DictationKeys.Bridge?

  override func sendEvent(_ event: NSEvent) {
    if handleWindowShortcut(event) { return }
    if event.type == .keyDown, event.keyCode == 49,
       event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
       attachedSheet == nil, let action = playbackControl?.action {
      if !event.isARepeat { action() }
      return
    }
    if event.type == .keyDown, [51, 123, 124].contains(event.keyCode), attachedSheet == nil,
       event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
       let editor = firstResponder as? NSTextView, editor.isFieldEditor,
       !editor.hasMarkedText(), editor.selectedRange().length == 0,
       dictationKeys?.cross?(event.keyCode, editor) == true { return }
    super.sendEvent(event)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if handleWindowShortcut(event) { return true }
    if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
      let actions = ["a": #selector(NSResponder.selectAll(_:)), "x": #selector(NSText.cut(_:)),
                     "c": #selector(NSText.copy(_:)), "v": #selector(NSText.paste(_:))]
      if let action = actions[event.charactersIgnoringModifiers ?? ""],
        firstResponder?.tryToPerform(action, with: self) == true { return true }
    }
    return super.performKeyEquivalent(with: event)
  }
}

final class PlaybackKeyView: NSView {
  var action: (() -> Void)?
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    (window as? StudyWindow)?.playbackControl = self
  }
}

private struct PlaybackShortcut: NSViewRepresentable {
  let action: () -> Void
  func makeNSView(context: Context) -> PlaybackKeyView { PlaybackKeyView() }
  func updateNSView(_ view: PlaybackKeyView, context: Context) { view.action = action }
  static func dismantleNSView(_ view: PlaybackKeyView, coordinator: ()) { view.action = nil }
}

private struct PlaybackButton: View {
  @ObservedObject var book: StudyBook
  @ObservedObject var speech: Speech
  let index: Int?
  let idleLabel: String

  private func toggle() {
    guard !book.busy, book.candidate == nil else { return }
    if speech.studyIndex == nil { book.audio(sentence: index) } else { speech.togglePause() }
  }

  private func stamp(_ time: TimeInterval) -> String {
    let seconds = max(0, Int(time))
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
  }

  @State private var repeating = false
  var body: some View {
    let running = speech.studyIndex != nil
    let label = speech.paused ? book.reader.t("Resume", "继续") : book.reader.t("Pause", "暂停")
    let count = book.day?.passage?.sentences.count ?? 0
    let current = speech.playingIndex ?? 0
    HStack(spacing: 15) {
      Button(action: toggle) {
        Image(systemName: running && !speech.paused ? "pause.fill" : "play.fill")
          .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
          .frame(width: 44, height: 44).background(Color.studyFill, in: Circle())
      }.buttonStyle(.plain).accessibilityLabel(running ? label : idleLabel)
        .help(book.reader.t("Play or pause (Space)", "播放或暂停（空格键）"))
        .background(PlaybackShortcut(action: toggle))
      TimelineView(.animation(minimumInterval: 0.25, paused: !running || speech.paused || speech.preparing)) { _ in
        let progress = speech.duration > 0 ? speech.elapsed / speech.duration : 0
        if index == nil {
          VStack(spacing: 9) {
            HStack {
              Text(running && !speech.paused ? book.reader.t("Reading", "正在朗读") : running ? label : idleLabel)
                .foregroundStyle(Color.studyBlue).fontWeight(.semibold)
              Text("\(current + 1) / \(count)")
              Spacer()
              Text(stamp(speech.elapsed) + " / " + stamp(speech.duration)).monospacedDigit().font(.caption)
            }.lineLimit(1).minimumScaleFactor(0.75)
            GeometryReader { geo in
              ZStack(alignment: .leading) {
                Capsule().fill(Color.studyBlue.opacity(0.16))
                Capsule().fill(Color.studyBlue).frame(width: geo.size.width * progress)
              }
            }.frame(height: 5)
          }
        } else {
          HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
              Text(running ? label : idleLabel).fontWeight(.medium)
              Text(book.reader.t("Space", "空格键")).font(.caption).foregroundStyle(Color.studyMuted)
            }.fixedSize()
            Canvas { ctx, size in
              let bars = speech.waveform
              let n = max(1, bars.count)
              let step = size.width / CGFloat(n)
              if bars.isEmpty {
                ctx.fill(Path(roundedRect: CGRect(x: 0, y: 18, width: size.width, height: 3), cornerRadius: 1.5),
                         with: .color(.studyBlue.opacity(0.22)))
              }
              for (i, value) in bars.enumerated() {
                let h = 3 + 35 * value
                let bar = CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2,
                                 width: max(1, step * 0.6), height: h)
                ctx.fill(Path(roundedRect: bar, cornerRadius: 2),
                         with: .color(.studyBlue.opacity(Double(i) < progress * Double(n) ? 1 : 0.38)))
              }
            }.frame(height: 40)
          }
        }
      }
      Picker(book.reader.t("Playback speed", "播放速度"), selection: $speech.passageRate) {
        Text("0.8×").tag(Speech.PassageRate.slow)
        Text("1×").tag(Speech.PassageRate.normal)
        Text("1.2×").tag(Speech.PassageRate.fast)
      }.pickerStyle(.menu).labelsHidden().frame(width: 76).controlSize(.large)
      if index == nil {
        Button { book.jump(to: current - 1) } label: { Image(systemName: "backward.end.fill") }
          .disabled(current == 0).help(book.reader.t("Previous sentence", "上一句"))
        Button { book.jump(to: current + 1) } label: { Image(systemName: "forward.end.fill") }
          .disabled(current + 1 >= count).help(book.reader.t("Next sentence", "下一句"))
      } else {
        Button { repeating.toggle(); speech.repeatSentence = repeating } label: {
          Image(systemName: "repeat.1").foregroundStyle(repeating ? Color.studyBlue : .studyMuted)
        }.help(book.reader.t("Repeat sentence", "单句循环"))
      }
      Button { speech.stopStudy() } label: { Image(systemName: "stop.fill") }
        .disabled(!running).help(book.reader.t("Stop", "停止"))
    }.buttonStyle(.plain).padding(.horizontal, 18).frame(height: 74)
      .background(Color.studyPanel, in: RoundedRectangle(cornerRadius: 17))
      .onDisappear { if index != nil { speech.repeatSentence = false } }
  }
}

final class PassageSelectionView: NSTextView, NSPopoverDelegate {
  weak var reader: Reader?
  private(set) var popup: NSPopover?
  private var lookup: Task<Void, Never>?
  private var excerpt = ""
  private var sentenceRanges: [NSRange] = []
  private var tracking: NSTrackingArea?
  private var jump: ((Int) -> Void)?
  private var scheduledClick: Task<Void, Never>?
  private(set) var hoveredSentence: Int? {
    didSet { if oldValue != hoveredSentence { needsDisplay = true } }
  }

  func configureSentences(_ ranges: [NSRange], jump: ((Int) -> Void)?) {
    if ranges != sentenceRanges || jump == nil {
      scheduledClick?.cancel()
      hoveredSentence = nil
    }
    sentenceRanges = ranges
    self.jump = jump
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
      .mouseMoved, .mouseEnteredAndExited, .cursorUpdate], owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }

  private func sentence(at point: NSPoint) -> Int? {
    guard jump != nil, visibleRect.contains(point), let layoutManager, let textContainer else { return nil }
    let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
    let glyph = layoutManager.glyphIndex(for: local, in: textContainer)
    guard glyph < layoutManager.numberOfGlyphs,
          layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1),
                                     in: textContainer).contains(local) else { return nil }
    let character = layoutManager.characterIndexForGlyph(at: glyph)
    return sentenceRanges.firstIndex { NSLocationInRange(character, $0) }
  }

  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    hoveredSentence = sentence(at: convert(event.locationInWindow, from: nil))
    if hoveredSentence != nil { NSCursor.pointingHand.set() }
  }

  override func cursorUpdate(with event: NSEvent) {
    if sentence(at: convert(event.locationInWindow, from: nil)) != nil { NSCursor.pointingHand.set() }
    else { super.cursorUpdate(with: event) }
  }

  override func mouseExited(with event: NSEvent) {
    hoveredSentence = nil
    super.mouseExited(with: event)
  }

  // Lift just the wrapped fragments, without changing text metrics or selection offsets.
  override func draw(_ dirtyRect: NSRect) {
    guard let index = hoveredSentence, let layoutManager, let textContainer else {
      super.draw(dirtyRect)
      return
    }
    let glyphs = layoutManager.glyphRange(forCharacterRange: sentenceRanges[index], actualCharacterRange: nil)
    let path = NSBezierPath()
    let origin = textContainerOrigin
    layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs,
        withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer) { rect, _ in
      path.appendRect(rect.offsetBy(dx: origin.x, dy: origin.y))
    }
    NSGraphicsContext.saveGraphicsState()
    let outside = NSBezierPath(rect: bounds)
    outside.append(path)
    outside.windingRule = .evenOdd
    outside.addClip()
    super.draw(dirtyRect)
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    let transform = NSAffineTransform()
    transform.translateX(by: 0, yBy: -1.5)
    transform.concat()
    path.addClip()
    NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
    path.fill()
    super.draw(dirtyRect.insetBy(dx: 0, dy: -2))
    NSGraphicsContext.restoreGraphicsState()
  }

  override func mouseDown(with event: NSEvent) {
    scheduledClick?.cancel()
    dismissLookup()
    hoveredSentence = nil
    let hit = sentence(at: convert(event.locationInWindow, from: nil))
    super.mouseDown(with: event)
    guard let window else { return }
    if selectedRange().length > 0 {
      showLookup(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    } else if event.clickCount == 1, let hit,
              event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty {
      // Leave a double click available for word lookup.
      scheduledClick = Task { [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(NSEvent.doubleClickInterval * 1_000_000_000))
        guard !Task.isCancelled, let self, self.window != nil, self.selectedRange().length == 0 else { return }
        self.jump?(hit)
      }
    }
  }

  override func keyUp(with event: NSEvent) {
    super.keyUp(with: event)
    if event.modifierFlags.contains(.shift), [123, 124, 125, 126].contains(Int(event.keyCode)) {
      dismissLookup()
      if let window { showLookup(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }
  }

  func showLookup(at point: NSPoint) {
    let range = selectedRange()
    guard let reader, window != nil, range.length > 0 else { return }
    excerpt = (string as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
    guard excerpt.contains(where: { $0.isLetter }) else { return }
    let popover = NSPopover()
    popover.behavior = .transient
    popover.animates = false
    popover.delegate = self
    let controller = NSViewController()
    let button = NSButton(title: reader.t("Analyze", "解析"), target: nil, action: nil)
    button.bezelStyle = .rounded
    button.sizeToFit()
    button.frame.origin = NSPoint(x: 8, y: 6)
    controller.view = NSView(frame: NSRect(x: 0, y: 0, width: button.frame.width + 16, height: button.frame.height + 12))
    controller.view.addSubview(button)
    button.target = self
    button.action = #selector(analyzeSelection)
    popover.contentViewController = controller
    popup = popover
    let anchor = NSRect(x: min(max(point.x, visibleRect.minX), visibleRect.maxX - 1),
                        y: min(max(point.y, visibleRect.minY), visibleRect.maxY - 1), width: 1, height: 1)
    popover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
  }

  @objc private func analyzeSelection() {
    guard let reader, let popup else { return }
    let text = excerpt
    display(reader.t("Analyzing…", "解析中…"), in: popup)
    lookup = Task { [weak self, weak popup] in
      do {
        let answer = try await reader.client.chat(reader.prefs, selection: text, mode: "selection",
          explanation: nil, history: [], question: nil, progress: { _ in })
          .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Task.isCancelled, let popup else { return }
        self?.display(answer, in: popup)
      } catch {
        guard !Task.isCancelled, let popup else { return }
        self?.display(error.localizedDescription, in: popup)
      }
    }
  }

  private func display(_ text: String, in popover: NSPopover) {
    guard let container = popover.contentViewController?.view else { return }
    let label = NSTextField(wrappingLabelWithString: text)
    label.isSelectable = true
    label.font = .systemFont(ofSize: 15)
    label.preferredMaxLayoutWidth = 320
    let size = label.fittingSize
    label.frame = NSRect(origin: .zero, size: size)
    let scroll = NSScrollView(frame: NSRect(x: 12, y: 10, width: size.width, height: min(size.height, 240)))
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = size.height > 240
    scroll.documentView = label
    container.subviews = [scroll]
    popover.contentSize = NSSize(width: scroll.frame.width + 24, height: scroll.frame.height + 20)
  }

  func dismissLookup() {
    lookup?.cancel()
    lookup = nil
    popup?.close()
    popup = nil
  }

  func popoverDidClose(_ notification: Notification) {
    guard notification.object as? NSPopover === popup else { return }
    lookup?.cancel()
    lookup = nil
    popup = nil
  }
}

struct PassageText: NSViewRepresentable {
  let reader: Reader
  let passage: Passage
  let terms: [String]
  let playing: Int?
  var jump: ((Int) -> Void)? = nil
  var reference: Int? = nil

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    let view = PassageSelectionView(frame: scroll.bounds)
    view.reader = reader
    view.isVerticallyResizable = true
    view.autoresizingMask = [.width]
    view.textContainer?.widthTracksTextView = true
    scroll.documentView = view
    view.isEditable = false
    view.isSelectable = true
    view.drawsBackground = false
    view.textContainerInset = NSSize(width: 20, height: 18)
    scroll.drawsBackground = false
    return scroll
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
    (scroll.documentView as? PassageSelectionView)?.dismissLookup()
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = scroll.documentView as? PassageSelectionView else { return }
    let font = NSFont.systemFont(ofSize: 20)
    let serif = font.fontDescriptor.withDesign(.serif) ?? font.fontDescriptor
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 9
    let content = NSMutableAttributedString(string: passage.displayTitle + "\n\n", attributes: [
      .font: NSFont(descriptor: NSFont.boldSystemFont(ofSize: 34).fontDescriptor.withDesign(.serif) ?? serif, size: 34) ?? font, .foregroundColor: NSColor.labelColor
    ])
    var ranges: [NSRange] = []
    var current: NSRange?
    for (i, sentence) in passage.sentences.enumerated() {
      content.append(NSAttributedString(string: passage.separator(before: i)))
      let start = content.length
      for piece in StudyLine(sentence, terms: terms).pieces {
        var attributes: [NSAttributedString.Key: Any] = [
          .font: NSFont(descriptor: serif, size: 20) ?? font,
          .paragraphStyle: paragraph, .foregroundColor: NSColor.labelColor
        ]
        if piece.marked {
          attributes[.backgroundColor] = NSColor(srgbRed: 1, green: 0.895, blue: 0.61, alpha: 1)
          attributes[.foregroundColor] = NSColor.black
        } else if playing == i {
          attributes[.backgroundColor] = NSColor.controlAccentColor.withAlphaComponent(0.22)
        }
        content.append(NSAttributedString(string: piece.text, attributes: attributes))
      }
      ranges.append(NSRange(location: start, length: content.length - start))
      if playing == i { current = ranges.last }
    }
    view.configureSentences(ranges, jump: jump)
    if view.attributedString().isEqual(to: content) { return }
    let sameText = view.string == content.string
    if !sameText { view.dismissLookup() }
    let selection = view.selectedRange()
    view.textStorage?.setAttributedString(content)
    if sameText { view.setSelectedRange(selection) }
    if let current { view.scrollRangeToVisible(current) }
    else if !sameText, let reference, ranges.indices.contains(reference) {
      let target = ranges[reference]
      DispatchQueue.main.async { [weak view] in
        guard let view, NSMaxRange(target) <= view.string.utf16.count else { return }
        view.scrollRangeToVisible(target)
        view.showFindIndicator(for: target)
      }
    }
    else if !sameText { view.scrollToBeginningOfDocument(nil) }
  }
}

struct StudyView: View {
  @ObservedObject var book: StudyBook
  @ObservedObject var reader: Reader
  @ObservedObject var speech: Speech
  let showStorage: () -> Void
  enum Page { case words, reading, dictation, writing }
  @State var page = Page.words
  @Environment(\.colorScheme) private var colorScheme
  private var discussionBackground: Color {
    colorScheme == .dark
      ? Color(red: 0.12, green: 0.18, blue: 0.25)
      : Color(red: 0.91, green: 0.95, blue: 1.0)
  }

  enum VocabularyOrder: String {
    case newest, oldest

    func rows(_ day: StudyDay) -> [StudyEntry] {
      // Manual additions and review copies append to the stored list. A word inserted under
      // another one takes the stored slot that shows it right below that word.
      self == .newest ? Array(day.entries.reversed()) : day.entries
    }

    /// The stored index for a new entry that should show right below `anchor` in this order.
    func index(below anchor: UUID, in day: StudyDay) -> Int? {
      guard let index = day.entries.firstIndex(where: { $0.id == anchor }) else { return nil }
      return self == .newest ? index : index + 1
    }
  }
  @AppStorage("vocabularyOrder") var vocabularyOrder = VocabularyOrder.newest
  @State private var term = ""
  @State private var addedEntryID: UUID?
  @State private var analysisTarget: CGRect?
  /// Width of the term column in the vocabulary list, remembered across launches.
  @AppStorage("vocabularyTermWidth") private var termWidth = 182.0
  @State private var dragTermWidth: Double?
  @State private var calendarVisible = false
  @State private var searchCalendar = false
  @State private var dateQuery = ""
  @State private var wordQuery = ""
  @State private var wordReveal: WordReveal?
  @State private var dateHint: String?
  @State private var chosenDate = Date()
  @State private var confirmGeneration = false
  @State private var deletingDate: String?
  @State private var removing: StudyEntry?
  private func t(_ en: String, _ zh: String) -> String { reader.t(en, zh) }

  private func clearSearch() {
    dateQuery = ""
    dateHint = nil
  }

  private var wordSearchText: String { wordQuery.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func clearWordSearch() {
    wordQuery = ""
    wordReveal = nil
  }

  private var wordSearch: some View {
    HStack(spacing: 4) {
      Image(systemName: "text.magnifyingglass").foregroundStyle(.secondary)
      TextField(t("Search words", "搜索单词"), text: $wordQuery)
        .textFieldStyle(.plain).font(.system(size: 12))
        .accessibilityLabel(t("Search words in all sheets", "在所有学习表中搜索单词"))
        .onSubmit { if let first = filteredDates.first { openMatch(first) } }
      if book.indexing { ProgressView().controlSize(.mini) }
      if !wordQuery.isEmpty {
        Button(action: clearWordSearch) { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.borderless).help(t("Clear search", "清除搜索"))
      }
    }.padding(.horizontal, 11).frame(height: 34)
      .background(Color.studyPaper.opacity(0.86), in: RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.studyLine))
      .foregroundStyle(Color.studyMuted).disabled(book.folder == nil)
      .onChange(of: wordSearchText) { value in
        if value.isEmpty { book.scheduleWordIndexRelease() }
        else { book.holdWordIndex(); book.loadWordIndex() }
      }
  }

  /// Dates that match the date filter and, while a word search is active, contain the word.
  private var filteredDates: [String] {
    let byDate = book.matchingDates(dateQuery)
    let word = wordSearchText
    guard !word.isEmpty else { return byDate }
    let found = Set(book.datesContaining(word))
    return byDate.filter(found.contains)
  }

  /// Opens a sheet found by word search and scrolls its first matching row into view.
  private func openMatch(_ key: String) {
    let word = wordSearchText
    if key != book.day?.date { book.open(key) }
    guard let day = book.day, day.date == key else { return }
    page = .words
    let rows = vocabularyOrder.rows(day)
    guard let row = rows.first(where: { StudyBook.contains($0.term, word) })
            ?? rows.first(where: { StudyBook.matches($0, word) }) else { return }
    wordReveal = WordReveal(date: key, id: row.id, token: (wordReveal?.token ?? 0) + 1)
  }

  private var dateSearch: some View {
    HStack(spacing: 6) {
      HStack(spacing: 4) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField(t("Search date", "搜索日期"), text: Binding(get: { dateQuery }, set: {
          dateQuery = $0.trimmingCharacters(in: .whitespacesAndNewlines)
          dateHint = nil
        }))
        .textFieldStyle(.plain).font(.system(size: 12).monospacedDigit())
        .accessibilityLabel(t("Search by date", "按日期搜索"))
        .onSubmit { if !dateQuery.isEmpty { dateHint = book.findDate(dateQuery) } }
        if !dateQuery.isEmpty {
          Button(action: clearSearch) { Image(systemName: "xmark.circle.fill") }
            .buttonStyle(.borderless).help(t("Clear search", "清除搜索"))
        }
      }

      Button {
        chosenDate = StudyBook.parseDate(dateQuery) ?? book.day.flatMap { StudyBook.parseDate($0.date) } ?? Date()
        searchCalendar = true
      } label: { Image(systemName: "calendar") }
        .buttonStyle(.borderless).help(t("Find a sheet by date", "用日历查找学习表"))
        .popover(isPresented: $searchCalendar, arrowEdge: .trailing) { dateCalendar(search: true) }
    }.padding(.horizontal, 11).frame(height: 34)
      .background(Color.studyPaper.opacity(0.86), in: RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.studyLine))
      .foregroundStyle(Color.studyMuted).disabled(book.folder == nil)
  }

  private func dateCalendar(search: Bool) -> some View {
    VStack(spacing: 12) {
      DatePicker(t("Study date", "学习日期"), selection: $chosenDate, displayedComponents: .date)
        .datePickerStyle(.graphical).labelsHidden().fixedSize()
      HStack {
        Button(t("Cancel", "取消")) { calendarVisible = false; searchCalendar = false }
          .keyboardShortcut(.cancelAction)
        Spacer()
        Button(search ? t("Find sheet", "查找学习表") : t("Create or open", "新建或打开")) {
          if search {
            searchCalendar = false
            dateQuery = StudyBook.dateKey(chosenDate)
            dateHint = book.findDate(dateQuery)
          } else {
            calendarVisible = false
            clearSearch()
            book.createOrOpen(chosenDate)
          }
        }.keyboardShortcut(.defaultAction)
      }
    }.padding(16).fixedSize()
  }

  @AppStorage("studySidebarVisible") private var sidebarVisible = true
  @State private var fullScreen = false
  /// Room above the date header. Only a windowed sheet with the sidebar hidden has the window
  /// buttons over the header's corner; elsewhere the header can sit near the top edge.
  private var headerTop: CGFloat { fullScreen || sidebarVisible ? 12 : 30 }
  @AppStorage("markPassageTerms") private var markTerms = true
  @State private var reference: Int?

  private var collapse: some View {
    Button { sidebarVisible.toggle() } label: { Image(systemName: "sidebar.left").font(.system(size: 16)) }
      .buttonStyle(.plain).foregroundStyle(Color.studyMuted).help(t("Toggle dates", "显示或隐藏日期"))
  }

  private func formatted(_ date: Date, _ format: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: t("en_US", "zh_CN"))
    formatter.dateFormat = format
    return formatter.string(from: date)
  }

  private func group(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.firstWeekday = 2
    let today = Date()
    if calendar.isDate(date, equalTo: today, toGranularity: .weekOfYear) { return t("This week", "本周") }
    if let prior = calendar.date(byAdding: .day, value: -7, to: today),
       calendar.isDate(date, equalTo: prior, toGranularity: .weekOfYear) { return t("Last week", "上周") }
    if date > today { return t("Upcoming", "未来") }
    return formatted(date, t("MMMM yyyy", "yyyy年M月"))
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack { Spacer(); collapse }.padding(.trailing, 6).frame(height: 28)
      HStack(spacing: 11) {
        Image(systemName: "book.pages.fill").font(.system(size: 21)).foregroundStyle(.white)
          .frame(width: 36, height: 36).background(Color.studyFill.gradient, in: RoundedRectangle(cornerRadius: 10))
        Text("Margin").font(.system(size: 26, weight: .bold, design: .serif))
      }.padding(.vertical, 9)
      wordSearch
      dateSearch
      HStack(spacing: 8) {
        Button { clearSearch(); book.today() } label: {
          Label(t("New today", "新建今日学习表"), systemImage: "plus")
            .foregroundStyle(Color.studyBlue).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
        }
        Button {
          chosenDate = Date()
          calendarVisible = true
        } label: { Image(systemName: "calendar.badge.plus").foregroundStyle(Color.studyBlue) }
          .help(t("Choose date…", "选择日期新建…"))
          .popover(isPresented: $calendarVisible, arrowEdge: .trailing) { dateCalendar(search: false) }
      }.buttonStyle(StudyButton(height: 34)).disabled(book.folder == nil)
      let matches = filteredDates
      let searching = !wordSearchText.isEmpty
      if searching && book.wordIndex == nil {
        Text(t("Searching sheets…", "正在搜索学习表…")).font(.caption).foregroundStyle(.secondary)
      } else if let hint = dateHint ?? ((!dateQuery.isEmpty || searching) && matches.isEmpty
          ? (searching ? t("No sheets contain this word", "没有包含该单词的学习表") : t("No matching sheets", "没有匹配的学习表"))
          : nil) {
        Text(hint).font(.caption).foregroundStyle(.secondary)
      }
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 3) {
            ForEach(Array(matches.enumerated()), id: \.element) { i, key in
              if let date = StudyBook.parseDate(key) {
                let section = group(date)
                if i == 0 || StudyBook.parseDate(matches[i - 1]).map(group) != section {
                  Text(section).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.studyMuted)
                    .padding(.leading, 10).padding(.top, 15).padding(.bottom, 6)
                }
                StudyDayRow(date: formatted(date, t("MMM d", "M月d日")),
                  weekday: Calendar.current.isDateInToday(date) ? t("Today", "今天")
                    : Calendar.current.isDateInYesterday(date) ? t("Yesterday", "昨天") : formatted(date, "EEE"),
                  selected: key == book.day?.date, removeTitle: t("Delete study sheet", "删除学习表"),
                  open: {
                    if searching { openMatch(key) } else if key != book.day?.date { book.open(key) }
                  }, remove: { deletingDate = key })
                  .id(key).help(key)
              }
            }
          }
        }.onAppear { if let date = book.day?.date { proxy.scrollTo(date) } }
          .onChange(of: book.day?.date) { if let date = $0 { proxy.scrollTo(date) } }
      }
    }.padding(14).frame(minWidth: 201, idealWidth: 244, maxWidth: 260)
      .background { StudyLandscape().clipShape(RoundedRectangle(cornerRadius: 20)) }
  }

  private func tab(_ target: Page, _ label: String, _ symbol: String, count: Int? = nil) -> some View {
    let selected = page == target
    return Button {
      reference = nil
      page = target
    } label: {
      HStack(spacing: 7) {
        Image(systemName: symbol)
        Text(label)
        if let count {
          Text("\(count)").font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(selected ? Color.studyPanel : .studySoft, in: RoundedRectangle(cornerRadius: 6))
        }
      }.font(.system(size: 15, weight: selected ? .semibold : .medium)).lineLimit(1)
        .foregroundStyle(selected ? Color.studyBlue : .studyMuted).frame(height: 45)
        .overlay(alignment: .bottom) { if selected { Capsule().fill(Color.studyBlue).frame(height: 3) } }
        .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func header(_ day: StudyDay) -> some View {
    VStack(spacing: 8) {
      HStack(alignment: .center, spacing: 14) {
        if !sidebarVisible { collapse }
        if let date = StudyBook.parseDate(day.date) {
          let sameYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
          Text(formatted(date, sameYear ? t("MMMM d","M月d日") : t("MMM d, yyyy","yyyy年M月d日")))
            .font(.system(size: 28, weight: .bold)).help(day.date)
          Text(formatted(date, "EEEE")).font(.system(size: 14)).foregroundStyle(Color.studyMuted)
        }
        Spacer()
        Menu {
          Picker(t("Style", "风格"), selection: Binding(get: { day.style }, set: { style in
            book.edit { $0.style = style }
          })) {
            Text(t("IELTS", "雅思")).tag(StudyStyle.ielts)
            Text(t("CET-4", "四级")).tag(StudyStyle.four)
            Text(t("CET-6", "六级")).tag(StudyStyle.six)
          }
        } label: {
          HStack {
            Image(systemName: "graduationcap")
            Text(day.style == .ielts ? t("IELTS","雅思") : day.style == .four ? t("CET-4","四级") : t("CET-6","六级"))
            Image(systemName: "chevron.up.chevron.down").font(.caption)
          }.font(.system(size: 14, weight: .medium)).frame(width: 112, height: 36)
            .background(Color.studySoft, in: RoundedRectangle(cornerRadius: 11))
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().disabled(book.busy)
      }
      HStack(spacing: 28) {
        tab(.words, t("Vocabulary", "单词表"), "text.book.closed", count: day.entries.count)
        tab(.reading, t("Passage", "短文"), "doc.text")
        tab(.dictation, t("Dictation", "听写"), "headphones")
        tab(.writing, t("Expressions", "常用表达"), "quote.bubble")
        Spacer(minLength: 0)
      }.background(alignment: .bottom) { Color.studyLine.frame(height: 1) }
        .disabled(book.busy && book.selection.isEmpty)
    }
  }

  var body: some View {
    HSplitView {
      if sidebarVisible { sidebar.padding(10) }
      VStack(alignment: .leading, spacing: 16) {
        if let day = book.day {
          header(day)
          if day.stale {
            Label(t("Vocabulary or style changed. Regenerate to update the passage and exercises.",
                    "词表或风格已变化，重新生成短文即可更新练习和句式。"), systemImage: "info.circle")
              .foregroundStyle(.secondary)
          }
          if book.busy && book.selection.isEmpty {
            HStack {
              ProgressView().controlSize(.small)
              Text(t("Writing passage…", "正在生成短文…"))
              Spacer()
              Button(t("Cancel", "取消")) { book.cancel() }
            }
          }
          if speech.studyIndex != nil && speech.preparing {
            HStack {
              ProgressView(value: Double(speech.studyIndex ?? 0), total: Double(day.passage?.sentences.count ?? 1))
              Text(t("Preparing audio", "正在生成语音") + " \((speech.studyIndex ?? 0) + 1)/\(day.passage?.sentences.count ?? 0)")
              Button(t("Stop", "停止")) { speech.stopStudy() }
            }
          }
          if !speech.error.isEmpty { Text(speech.error).foregroundStyle(.red) }
          if page == .words {
            GeometryReader { area in
              VSplitView {
                vocabulary(day).disabled(book.busy && book.selection.isEmpty)
                  .frame(minHeight: max(130, area.size.height / 2 - 8))
                  .padding(.bottom, book.selection.isEmpty ? 0 : 8)
                if !book.selection.isEmpty {
                  VStack(alignment: .leading, spacing: 8) {
                    HStack {
                      Text(book.selection)
                        .font(.system(size: book.selection.count > 22 ? 17 : 28, weight: .bold, design: .serif))
                        .lineLimit(2).textSelection(.enabled)
                      if let ipa = book.phonetic { Text(ipa).font(.system(size: 16)).foregroundStyle(Color.studyMuted) }
                      Button { book.pronounce(book.selection) } label: { Image(systemName: "speaker.wave.2.fill") }
                        .buttonStyle(.plain).foregroundStyle(Color.studyBlue).help(t("Listen", "听发音"))
                      if book.busy { ProgressView().controlSize(.small) }
                      Spacer()
                      Button { book.reanalyze() } label: {
                        Label(t("Reanalyze", "重新解析"), systemImage: "arrow.clockwise")
                      }.buttonStyle(.plain).foregroundStyle(Color.studyBlue).disabled(book.busy)
                      Divider().frame(height: 20).padding(.horizontal, 8)
                      Button { book.cancelAnalysis() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).help(t("Close", "关闭"))
                    }
                    StudyDiscussion(book: book, reader: reader)
                      .id(book.selection)
                  }
                  .padding(.horizontal, 22).padding(.top, 21).padding(.bottom, 14)
                  .frame(minHeight: min(155, area.size.height / 2 - 9), idealHeight: 254)
                  .background(LinearGradient(colors: [discussionBackground, Color.studyPanel.opacity(0.68)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing),
                              in: RoundedRectangle(cornerRadius: 18))
                  .overlay(alignment: .top) {
                    Capsule().fill(Color.studyMuted.opacity(0.35)).frame(width: 44, height: 4).padding(.top, 7)
                      .allowsHitTesting(false)
                  }
                  .padding(.top, 8)
                  .overlay(alignment: .top) { DiscussionDivider().frame(maxWidth: .infinity).frame(height: 28) }
                }
              }
            }
          } else if let passage = day.passage {
            switch page {
            case .reading: reading(day, passage).disabled(book.busy)
            case .writing: writing(passage)
            case .dictation:
              DictationView(book: book, speech: speech, reader: reader, day: day, passage: passage)
                .id(day.date)
            case .words: EmptyView()
            }
          } else {
            Spacer()
            Text(t("Add vocabulary and generate a passage to start.", "在单词表中添加词条并生成短文，即可开始练习。"))
              .frame(maxWidth: .infinity).foregroundStyle(.secondary)
            Spacer()
          }
        } else {
          if !sidebarVisible { collapse }
          Spacer()
          VStack(spacing: 16) {
            Image(systemName: "book.fill").font(.system(size: 46)).foregroundStyle(Color.accentColor)
            Text(t("Daily study", "每日学习")).font(.title.bold())
            if book.folder == nil {
              Button(t("Set data folder in Settings…", "前往设置选择数据文件夹…"), action: showStorage)
                .buttonStyle(.borderedProminent).controlSize(.large)
            } else {
              Button(t("New today", "新建今日学习表")) { clearSearch(); book.today() }
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
          }.frame(maxWidth: .infinity)
          Spacer()
        }
        if !book.error.isEmpty && book.selection.isEmpty {
          Text(book.error).foregroundStyle(.red).textSelection(.enabled)
        }
      }.padding(.horizontal, 24).padding(.top, headerTop).padding(.bottom, 18).frame(minWidth: 540, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .foregroundStyle(Color.studyInk).tint(Color.studyBlue).background(Color.studyPaper)
    .frame(minWidth: 770, minHeight: 530)
    .ignoresSafeArea(.container, edges: .top)
    .onChange(of: book.day?.date) { _ in term = ""; page = .words; reference = nil }
    .onAppear { fullScreen = NSApp.windows.contains { $0 is StudyWindow && $0.styleMask.contains(.fullScreen) } }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) {
      if $0.object is StudyWindow { fullScreen = true }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) {
      if $0.object is StudyWindow { fullScreen = false }
    }
    .onChange(of: book.folder) { _ in
      term = ""
      calendarVisible = false
      searchCalendar = false
      clearSearch()
      clearWordSearch()
      deletingDate = nil
      removing = nil
      confirmGeneration = false
      page = .words
    }
    .onChange(of: page) { _ in
      if !book.selection.isEmpty { book.cancelAnalysis() }
      speech.stopStudy()
    }
    .sheet(isPresented: Binding(get: { book.candidate != nil }, set: {
      if !$0 { book.discardCandidate() }
    })) {
      if let candidate = book.candidate { review(candidate) }
    }
    .alert(t("Replace passage and reset dictation?", "替换短文并重置听写进度？"), isPresented: $confirmGeneration) {
      Button(t("Regenerate", "重新生成"), role: .destructive) { generate() }
      Button(t("Cancel", "取消"), role: .cancel) {}
    }
    .alert(t("Delete study sheet?", "删除学习表？"), isPresented: Binding(
      get: { deletingDate != nil }, set: { if !$0 { deletingDate = nil } }), presenting: deletingDate) { date in
      Button(t("Move to Trash", "移到废纸篓"), role: .destructive) { book.deleteDay(date); clearSearch() }
      Button(t("Cancel", "取消"), role: .cancel) {}
    } message: { date in
      Text(t("Move the study sheet, reading copy and audio for \(date) to the Trash?",
             "将 \(date) 的学习表（含听写记录）、阅读副本和音频一起移到废纸篓？"))
    }
    .alert(t("Delete word and examples?", "删除词条和例句？"), isPresented: Binding(
      get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { row in
      Button(t("Delete", "删除"), role: .destructive) {
        if book.selection == row.term || row.examples.contains(book.selection) { book.cancelAnalysis() }
        book.edit { $0.entries.removeAll { $0.id == row.id } }
      }
      Button(t("Cancel", "取消"), role: .cancel) {}
    }
  }

  private func review(_ candidate: StudyBook.Candidate) -> some View {
    VStack(alignment: .leading, spacing: 16) {
      Label(t("Vocabulary to review", "有词条未匹配"), systemImage: "exclamationmark.triangle")
        .font(.title2.bold())
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text(t("Not found by macOS", "macOS 未匹配到以下词条")).foregroundStyle(.secondary)
          Text(candidate.missing.joined(separator: " · ")).font(.headline)
          Divider()
          Text(candidate.passage.displayTitle).font(.title2.bold())
          Text(highlight(candidate.passage, book.day?.terms ?? []))
            .font(.system(size: 17, design: .serif)).lineSpacing(4)
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
      }
      if book.day?.passage != nil {
        Text(t("Accepting replaces the current passage and resets dictation.",
               "采纳后将替换现有短文，并重置听写进度。")).foregroundStyle(.secondary)
      }
      if !book.error.isEmpty { Text(book.error).foregroundStyle(.red) }
      HStack {
        Spacer()
        Button(t("Discard", "不采纳")) { book.discardCandidate() }.keyboardShortcut(.cancelAction)
        Button(t("Accept passage", "采纳短文")) { book.acceptCandidate() }.buttonStyle(.borderedProminent)
      }
    }.padding(24).frame(width: 580, height: 460)
  }

  private func generate() {
    page = .reading
    book.generate()
  }

  private func generateButton(_ day: StudyDay) -> some View {
    Button {
      if day.passage == nil { generate() } else { confirmGeneration = true }
    } label: {
      Label(day.passage == nil ? t("Generate passage", "生成短文") : t("Regenerate", "重新生成短文"),
            systemImage: day.passage == nil ? "sparkles" : "arrow.clockwise")
    }.buttonStyle(StudyButton()).disabled(day.entries.isEmpty || book.busy)
  }

  private func add(_ day: StudyDay) {
    let value = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return }
    if day.terms.contains(where: { StudyLine.key($0) == StudyLine.key(value) }) {
      book.error = t("Already in this list.", "该词条已存在。")
      return
    }
    let entry = StudyEntry(term: value)
    if book.edit({ $0.entries.append(entry) }) {
      term = ""
      addedEntryID = entry.id
    }
  }

  /// Inserts a word right below `anchor` as the list is currently sorted.
  private func insert(_ raw: String, below anchor: StudyEntry) -> Bool {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, let day = book.day, let index = vocabularyOrder.index(below: anchor.id, in: day)
    else { return false }
    if day.terms.contains(where: { StudyLine.key($0) == StudyLine.key(value) }) {
      book.error = t("Already in this list.", "该词条已存在。")
      return false
    }
    let entry = StudyEntry(term: value)
    guard book.edit({ $0.entries.insert(entry, at: min(index, $0.entries.count)) }) else { return false }
    addedEntryID = entry.id
    return true
  }

  private func vocabulary(_ day: StudyDay) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        HStack {
          Image(systemName: "plus.circle").foregroundStyle(Color.studyMuted)
          TextField(t("Word or phrase", "输入单词或词组"), text: $term)
            .textFieldStyle(.plain).font(.system(size: 14)).onSubmit { add(day) }
          Image(systemName: "return").foregroundStyle(Color.studyMuted)
        }.padding(.horizontal, 12).frame(height: 36)
          .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.studyLine))
        Button { add(day) } label: { Label(t("Add", "添加"), systemImage: "plus") }
          .buttonStyle(StudyButton(primary: true))
        generateButton(day)
      }.controlSize(.large).disabled(book.busy)
      let shownWidth = CGFloat(dragTermWidth ?? termWidth)
      HStack {
        Text(t("Vocabulary", "单词 / 词组")).frame(width: shownWidth, alignment: .leading)
        Text(t("Examples", "例句")).help(t("Click to analyze", "点击分析"))
        Spacer()
        Picker(t("Order added", "添加顺序"), selection: $vocabularyOrder) {
          Text(t("Newest first", "最新添加在前")).tag(VocabularyOrder.newest)
          Text(t("Oldest first", "最早添加在前")).tag(VocabularyOrder.oldest)
        }.pickerStyle(.menu).labelsHidden().fixedSize()
      }.font(.system(size: 12, weight: .medium)).foregroundStyle(Color.studyMuted).padding(.horizontal, 12)
        .overlay(alignment: .leading) { columnHandle(shownWidth) }
      VocabularyTable(book: book, reader: reader, speech: speech, rows: vocabularyOrder.rows(day),
                      order: vocabularyOrder, added: addedEntryID, target: analysisTarget,
                      highlight: wordSearchText, reveal: wordReveal?.date == day.date ? wordReveal : nil,
                      disabled: book.busy && book.selection.isEmpty, termWidth: CGFloat(termWidth),
                      remove: { removing = $0 }, insertBelow: { insert($0, below: $1) },
                      onAnalyze: { analysisTarget = $0 })
        .onChange(of: book.selection) { value in
          if value.isEmpty { analysisTarget = nil }
        }
        .id(day.date)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .topLeading) {
          // Preview the new boundary while dragging. Rows re-wrap once, when the drag ends.
          if dragTermWidth != nil {
            Color.studyBlue.opacity(0.55).frame(width: 1.5).padding(.vertical, 4)
              .offset(x: Self.termColumnInset + shownWidth + 4).allowsHitTesting(false)
          }
        }
    }
  }

  /// Leading padding of a row before the term column.
  static let termColumnInset: CGFloat = 12
  static let termWidthRange: ClosedRange<Double> = 120...460

  /// A drag handle between the term and example headers. Double-click restores the default width.
  private func columnHandle(_ shown: CGFloat) -> some View {
    Capsule().fill(dragTermWidth == nil ? Color.studyLine : Color.studyBlue).frame(width: 2, height: 14)
      .frame(width: 12, height: 24).contentShape(Rectangle())
      .offset(x: Self.termColumnInset + shown - 2)
      .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
      .gesture(DragGesture(minimumDistance: 1).onChanged { value in
        let width = termWidth + value.translation.width
        dragTermWidth = min(max(width, Self.termWidthRange.lowerBound), Self.termWidthRange.upperBound)
      }.onEnded { _ in
        if let dragTermWidth { termWidth = dragTermWidth.rounded() }
        dragTermWidth = nil
      })
      .simultaneousGesture(TapGesture(count: 2).onEnded { termWidth = 182 })
      .help(t("Drag to resize the word column. Double-click to reset.", "拖动调整单词列宽度，双击恢复默认"))
  }

  private func reading(_ day: StudyDay, _ passage: Passage) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 14) {
        Toggle(isOn: $markTerms) { Label(t("Highlight terms", "标记词条"), systemImage: "highlighter") }
          .toggleStyle(.switch)
        Spacer()
        generateButton(day)
        Button { page = .dictation } label: { Label(t("Dictation", "开始听写"), systemImage: "headphones") }
          .buttonStyle(StudyButton())
      }
      PassageText(reader: reader, passage: passage, terms: markTerms ? day.sourceTerms : [],
                  playing: speech.playingIndex, jump: { book.jump(to: $0) }, reference: reference)
        .frame(maxWidth: 800, maxHeight: .infinity).frame(maxWidth: .infinity)
      PlaybackButton(book: book, speech: speech, index: nil, idleLabel: t("Read all", "朗读全文"))
    }
  }

  private func highlight(_ passage: Passage, _ terms: [String]) -> AttributedString {
    var result = AttributedString()
    for (index, sentence) in passage.sentences.enumerated() {
      result.append(AttributedString(passage.separator(before: index)))
      for part in StudyLine(sentence, terms: terms).pieces {
        var value = AttributedString(part.text)
        if part.marked { value.backgroundColor = .yellow; value.foregroundColor = .black }
        result.append(value)
      }
    }
    return result
  }

  @ViewBuilder private func writing(_ passage: Passage) -> some View {
    if passage.expressions.isEmpty {
      VStack(spacing: 12) {
        if book.summarizing {
          ProgressView(t("Extracting expressions…", "正在提取常用表达…"))
        } else {
          if !book.summaryError.isEmpty { Text(book.summaryError).foregroundStyle(.red) }
          Button(t("Generate expressions", "生成常用表达")) { book.summarize() }
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      expressionList(passage)
    }
  }

  private func expressionList(_ passage: Passage) -> some View {
    VStack(spacing: 16) {
      HStack(spacing: 12) {
        Text(t("Writing patterns", "写作句式")).font(.system(size: 24, weight: .bold))
        Text(t("\(passage.expressions.count) patterns", "\(passage.expressions.count) 组")).foregroundStyle(Color.studyMuted)
        Spacer()
        if book.summarizing { ProgressView().controlSize(.small) }
        Button { book.summarize() } label: { Label(t("Refresh", "重新总结"), systemImage: "arrow.clockwise") }
          .buttonStyle(.plain).foregroundStyle(Color.studyBlue).disabled(book.summarizing)
      }
      if !book.summaryError.isEmpty { Text(book.summaryError).foregroundStyle(.red) }
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          ForEach(passage.expressions.indices, id: \.self) { index in
            let item = passage.expressions[index]
            if index > 0 { Divider() }
            HStack(alignment: .top, spacing: 16) {
              Text(String(format: "%02d", index + 1)).font(.system(size: 16, weight: .semibold))
                .frame(width: 39, height: 38).foregroundStyle(Color.studyBlue)
                .background(Color.studyPanel, in: RoundedRectangle(cornerRadius: 11))
              VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .firstTextBaseline) {
                  Text(item.pattern).font(.system(size: 22, weight: .semibold, design: .serif))
                  Spacer()
                  if let source = passage.sentences.firstIndex(where: { $0.localizedCaseInsensitiveContains(item.quote) }) {
                    Button {
                      reference = source
                      page = .reading
                    } label: {
                      Label(t("Sentence \(source + 1)", "原文第 \(source + 1) 句"), systemImage: "arrow.up.right")
                    }.buttonStyle(.plain).foregroundStyle(Color.studyBlue).fixedSize().help(item.quote)
                  }
                }
                Text(item.usage).font(.system(size: 14)).lineSpacing(4)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                  StudyPronunciationButton(book: book, active: speech.studyIndex != nil && speech.active == item.example,
                                           text: item.example)
                    .foregroundStyle(Color.studyBlue)
                  VStack(alignment: .leading, spacing: 6) {
                    Text(item.example).font(.system(size: 16, weight: .medium))
                      .fixedSize(horizontal: false, vertical: true)
                    if let translation = item.translation {
                      Text(translation).foregroundStyle(Color.studyMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                  }
                }
                  .lineLimit(nil)
                  .padding(15).frame(maxWidth: .infinity, alignment: .leading)
                  .background(Color.studySoft, in: RoundedRectangle(cornerRadius: 11))
                  .overlay(alignment: .leading) { Capsule().fill(Color.studyBlue.opacity(0.4)).frame(width: 3).padding(.vertical, 12) }
              }.padding(.top, 4)
            }
          }
        }.textSelection(.enabled)
      }
    }.padding(.horizontal, 14)
  }
}

/// The vocabulary list as an AppKit table. The table scrolls its cached row views directly,
/// so the window's SwiftUI layout, hover and tracking work do not run on every scrolled frame.
/// Each row stays a SwiftUI `VocabularyRowContent` in its own small hosting view.
/// A request from word search to scroll a sheet's row into view. A new token repeats the scroll.
struct WordReveal: Equatable {
  let date: String
  let id: UUID
  let token: Int
}

struct VocabularyTable: NSViewRepresentable {
  let book: StudyBook
  let reader: Reader
  let speech: Speech
  let rows: [StudyEntry]
  let order: StudyView.VocabularyOrder
  /// The entry the user just added; the table scrolls to it once.
  let added: UUID?
  /// The clicked text in table coordinates. Kept visible when the discussion pane shrinks the list.
  let target: CGRect?
  /// Word search text to mark in yellow. Empty when no search is active.
  var highlight = ""
  /// A row found by word search to scroll into view once per token.
  var reveal: WordReveal?
  let disabled: Bool
  var termWidth: CGFloat = 182
  let remove: (StudyEntry) -> Void
  var insertBelow: (String, StudyEntry) -> Bool = { _, _ in false }
  let onAnalyze: (CGRect?) -> Void

  final class Table: NSTableView {
    // Rows handle their own clicks and editing. The table itself never takes focus or selects.
    override var acceptsFirstResponder: Bool { false }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
  }

  struct Props: Equatable {
    var row: StudyEntry
    var selected: Bool
    var playing: String?
    var chinese: Bool
    var disabled: Bool
    var termWidth: CGFloat
    var highlight: String
  }

  @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var parent: VocabularyTable
    weak var table: NSTableView?
    private var rows: [StudyEntry] = []
    private var props: [UUID: Props] = [:]
    private var hosts: [UUID: NSHostingView<AnyView>] = [:]
    /// Heights for the props and width they were measured at. Live rows report changes such as editing.
    private var heights: [UUID: (props: Props, width: CGFloat, height: CGFloat)] = [:]
    /// Heights reported by hosted rows. They include row-local state, such as an open editor, which a
    /// fresh measurement cannot see, so they win over `heights` once a row has been shown.
    private var live: [UUID: CGFloat] = [:]
    private var sizer: NSHostingController<AnyView>?
    private var order: StudyView.VocabularyOrder
    private var handledAdded: UUID?
    private var handledReveal: Int?
    private var pendingReveal: UUID?
    private var target: CGRect?
    private var width: CGFloat = 0

    init(_ parent: VocabularyTable) {
      self.parent = parent
      order = parent.order
      handledAdded = parent.added
    }

    private func props(for row: StudyEntry) -> Props {
      Props(row: row, selected: VocabularyRowContent.isSelected(row, parent.book.selection),
            playing: VocabularyRowContent.playing(row, parent.speech),
            chinese: parent.reader.prefs.uiLanguage == "zh-CN", disabled: parent.disabled,
            termWidth: parent.termWidth,
            // Rows without a match keep their props, so a search re-renders only the matching rows.
            highlight: StudyBook.matches(row, parent.highlight) ? parent.highlight : "")
    }

    private func content(_ p: Props, live: Bool) -> AnyView {
      let id = p.row.id
      let row = VocabularyRowContent(book: parent.book, reader: parent.reader, row: p.row,
        selected: p.selected, playing: p.playing, chinese: p.chinese, termWidth: p.termWidth,
        highlight: p.highlight,
        remove: { [weak self] in self?.parent.remove(p.row) },
        insertBelow: { [weak self] in self?.parent.insertBelow($0, p.row) ?? false },
        onAnalyze: { [weak self] frame in self?.analyze(id, frame) })
        .equatable()
        .overlay(alignment: .bottom) { Color.studyLine.opacity(0.62).frame(height: 0.6).padding(.horizontal, 12) }
        .coordinateSpace(name: "vocabularyContent")
        .disabled(p.disabled)
        .fixedSize(horizontal: false, vertical: true)
      guard live else { return AnyView(row) }
      return AnyView(row
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] in self?.reported(id, $0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
    }

    private func analyze(_ id: UUID, _ frame: CGRect?) {
      guard let frame, let table, let index = rows.firstIndex(where: { $0.id == id }) else {
        parent.onAnalyze(nil)
        return
      }
      let rect = table.rect(ofRow: index)
      parent.onAnalyze(frame.offsetBy(dx: rect.minX, dy: rect.minY))
    }

    private func reported(_ id: UUID, _ height: CGFloat) {
      guard props[id] != nil, height > 0 else { return }
      if let known = live[id], abs(known - height) < 0.5 { return }
      live[id] = height
      // The row is mid-layout; let the table resize it on the next turn.
      DispatchQueue.main.async { [weak self] in
        guard let self, let table = self.table, let index = self.rows.firstIndex(where: { $0.id == id }) else { return }
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0
          table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
        }
      }
    }

    private func measure(_ p: Props) -> CGFloat {
      let view = content(p, live: false)
      let sizer = self.sizer ?? NSHostingController(rootView: view)
      self.sizer = sizer
      sizer.rootView = view
      return ceil(sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    /// Measures rows outside table callbacks, which must not lay out other views.
    private func measureMissing() {
      guard width > 0 else { return }
      for row in rows {
        guard let p = props[row.id] else { continue }
        if let known = heights[row.id], known.props == p, known.width == width { continue }
        heights[row.id] = (p, width, max(1, measure(p)))
      }
    }

    func update(_ parent: VocabularyTable) {
      self.parent = parent
      guard let table else { return }
      let structural = parent.rows.map(\.id) != rows.map(\.id)
      rows = parent.rows
      let ids = Set(rows.map(\.id))
      for id in hosts.keys where !ids.contains(id) {
        hosts[id] = nil
        props[id] = nil
        heights[id] = nil
        live[id] = nil
      }
      var changed = IndexSet()
      for (index, row) in rows.enumerated() {
        let p = props(for: row)
        guard props[row.id] != p else { continue }
        props[row.id] = p
        hosts[row.id]?.rootView = content(p, live: true)
        changed.insert(index)
      }
      measureMissing()
      if structural { table.reloadData() }
      else if !changed.isEmpty {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0
          table.noteHeightOfRows(withIndexesChanged: changed)
        }
      }
      if parent.order != order {
        order = parent.order
        table.scrollRowToVisible(0)
      }
      if let added = parent.added, added != handledAdded {
        handledAdded = added
        if let index = rows.firstIndex(where: { $0.id == added }) { table.scrollRowToVisible(index) }
      }
      if parent.target != target {
        target = parent.target
        reveal()
      }
      if let request = parent.reveal, request.token != handledReveal {
        handledReveal = request.token
        pendingReveal = request.id
        DispatchQueue.main.async { [weak self] in self?.revealSearchMatch() }
      }
    }

    /// Centers the row found by word search. Waits until the table has a width and measured rows.
    private func revealSearchMatch() {
      guard width > 0, let id = pendingReveal, let table, let scroll = table.enclosingScrollView,
            let index = rows.firstIndex(where: { $0.id == id }) else { return }
      // A new table starts with a placeholder frame. Wait for the real one and its row heights.
      let visible = scroll.contentView.bounds.height
      guard visible > 0, abs(table.bounds.width - scroll.contentView.bounds.width) < 1 else { return }
      pendingReveal = nil
      let rect = table.rect(ofRow: index)
      let y = max(0, min(rect.midY - visible / 2, table.bounds.height - visible))
      scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
      scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Shows the clicked text after the discussion pane opens or the divider moves.
    @objc func reveal() {
      if pendingReveal != nil { DispatchQueue.main.async { [weak self] in self?.revealSearchMatch() } }
      guard let target else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.target == target, let table = self.table else { return }
        table.scrollToVisible(target.insetBy(dx: 0, dy: -5))
      }
    }

    /// A focused SwiftUI text field elsewhere in the window, such as a sidebar search box, makes
    /// SwiftUI refresh the window's focus state on every frame of a full-screen scroll, which
    /// re-lays out the whole window. Scrolling the list ends that typing, as clicking it would.
    @objc func willScroll() {
      guard let table, let window = table.window, let editor = window.firstResponder as? NSTextView,
            editor.isFieldEditor, let field = editor.delegate as? NSView, !field.isDescendant(of: table) else { return }
      window.makeFirstResponder(nil)
    }

    @objc func resized() {
      guard let table, table.bounds.width != width else { return }
      width = table.bounds.width
      // Widths change wrapping. Remeasure on the next turn, outside the frame change.
      DispatchQueue.main.async { [weak self] in
        guard let self, let table = self.table, table.bounds.width == self.width else { return }
        self.measureMissing()
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0
          table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<self.rows.count))
        }
        self.revealSearchMatch()
      }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow index: Int) -> CGFloat {
      guard rows.indices.contains(index) else { return 48 }
      let id = rows[index].id
      if hosts[id] != nil, let height = live[id] { return height }
      return heights[id]?.height ?? 48
    }

    private func host(for row: StudyEntry) -> NSHostingView<AnyView> {
      if let host = hosts[row.id] { return host }
      let p = props[row.id] ?? props(for: row)
      props[row.id] = p
      let host = NSHostingView(rootView: content(p, live: true))
      host.sizingOptions = []
      // Rows sit inside the table and never use the window's safe area. In full screen its top inset
      // is not zero, so every scroll step would make each visible row recompute it.
      if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
      hosts[row.id] = host
      return host
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
      guard rows.indices.contains(index) else { return nil }
      return host(for: rows[index])
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    let table = Table()
    table.headerView = nil
    table.style = .plain
    table.backgroundColor = .clear
    table.intercellSpacing = .zero
    table.gridStyleMask = []
    table.selectionHighlightStyle = .none
    table.focusRingType = .none
    table.allowsColumnReordering = false
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    let coordinator = context.coordinator
    coordinator.table = table
    table.dataSource = coordinator
    table.delegate = coordinator
    scroll.documentView = table
    table.postsFrameChangedNotifications = true
    scroll.postsFrameChangedNotifications = true
    NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.resized),
      name: NSView.frameDidChangeNotification, object: table)
    NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.reveal),
      name: NSView.frameDidChangeNotification, object: scroll)
    NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.willScroll),
      name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    coordinator.update(self)
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) { context.coordinator.update(self) }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
    NotificationCenter.default.removeObserver(coordinator)
  }
}

// Attach only while the lower pane exists. A collapsed list must not replace the saved split.
private struct DiscussionDivider: NSViewRepresentable {
  final class Marker: NSView {
    private weak var split: NSSplitView?
    private let key = "studyDiscussionDividerFraction"
    private var lastHeight: CGFloat = 0
    private var dragStart: (y: CGFloat, upper: CGFloat)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
      guard let split, split.arrangedSubviews.count == 2 else { return }
      dragStart = (event.locationInWindow.y, split.arrangedSubviews[0].frame.height)
    }

    override func mouseDragged(with event: NSEvent) {
      guard let split, let dragStart, split.arrangedSubviews.count == 2 else { return }
      // The card moves during the drag. Use fixed window coordinates.
      let upper = dragStart.upper + dragStart.y - event.locationInWindow.y
      let height = split.bounds.height - split.dividerThickness
      let minimum = ceil(height / 2)
      split.setPosition(min(max(minimum, height - 163), max(minimum, upper)), ofDividerAt: 0)
    }

    override func mouseUp(with event: NSEvent) { dragStart = nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self, name: NSSplitView.didResizeSubviewsNotification, object: split)
      split = nil
      guard window != nil else { return }
      DispatchQueue.main.async { [weak self] in self?.attach() }
    }

    private func attach() {
      guard window != nil, split == nil else { return }
      var ancestor = superview
      while let view = ancestor {
        if let panes = view as? NSSplitView, !panes.isVertical, panes.arrangedSubviews.count == 2 {
          split = panes
          lastHeight = panes.bounds.height - panes.dividerThickness
          let fraction = UserDefaults.standard.double(forKey: key)
          if lastHeight > 0 {
            let upper = fraction > 0 && fraction < 1 ? lastHeight * fraction : max(lastHeight * 0.53, lastHeight - 264)
            panes.setPosition(max(ceil(lastHeight / 2), upper), ofDividerAt: 0)
          }
          NotificationCenter.default.addObserver(self, selector: #selector(resized),
            name: NSSplitView.didResizeSubviewsNotification, object: panes)
          return
        }
        ancestor = view.superview
      }
    }

    @objc private func resized() {
      guard let split, window != nil, split.arrangedSubviews.count == 2 else { return }
      let height = split.bounds.height - split.dividerThickness
      defer { lastHeight = height }
      let upper = split.arrangedSubviews[0].frame.height
      guard height == lastHeight, upper >= height / 2, height - upper >= 155 else { return }
      UserDefaults.standard.set(upper / height, forKey: key)
    }
  }
  func makeNSView(context: Context) -> Marker { Marker() }
  func updateNSView(_ view: Marker, context: Context) {}
}

private struct DiscussionScrollAnchor: NSViewRepresentable {
  final class Anchor: NSView {
    private var previousHeight: CGFloat = 0

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
      guard window != nil, let document = enclosingScrollView?.documentView else { return }
      previousHeight = document.bounds.height
      document.postsFrameChangedNotifications = true
      NotificationCenter.default.addObserver(self, selector: #selector(contentResized),
        name: NSView.frameDidChangeNotification, object: document)
    }

    @objc private func contentResized() {
      guard let scroll = enclosingScrollView, let document = scroll.documentView else { return }
      let visible = scroll.documentVisibleRect
      let height = document.bounds.height
      defer { previousHeight = height }
      // Follow growth only if the reader was already at the old bottom.
      guard height > previousHeight, visible.maxY >= previousHeight - 2 else { return }
      document.scrollToVisible(NSRect(x: 0, y: height - 1, width: 1, height: 1))
    }
  }

  func makeNSView(context: Context) -> Anchor { Anchor() }
  func updateNSView(_ view: Anchor, context: Context) {}
}

private struct StudyDiscussion: View {
  @ObservedObject var book: StudyBook
  @ObservedObject var reader: Reader

  private var explanation: AttributedString {
    if !book.error.isEmpty { return AttributedString(book.error) }
    var result = AttributedString()
    for line in book.feedback.components(separatedBy: .newlines) {
      if book.phonetic != nil && line.hasPrefix("音标：") { continue }
      if !result.characters.isEmpty { result.append(AttributedString("\n")) }
      if let colon = line.firstIndex(of: "："), line.distance(from: line.startIndex, to: colon) <= 6 {
        var heading = AttributedString(String(line[..<colon]) + "   ")
        heading.foregroundColor = Color.studyBlue
        heading.font = .system(size: 14, weight: .semibold)
        result.append(heading)
        result.append(AttributedString(String(line[line.index(after: colon)...])))
      } else { result.append(AttributedString(line)) }
    }
    return result
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          Text(explanation).font(.system(size: 15)).lineSpacing(5).id("explanation")
          ForEach(book.turns) { turn in
            Divider()
            Text(turn.question).bold().foregroundStyle(Color.accentColor)
            Text(followUpMarkdown(turn.answer))
          }
          Color.clear.frame(height: 1).id("latest")
        }
        .frame(maxWidth: .infinity, alignment: .leading).lineSpacing(4).textSelection(.enabled)
        .background { if !book.turns.isEmpty { DiscussionScrollAnchor() } }
      }
      .onChange(of: book.turns.last?.id) { id in
        if id != nil { proxy.scrollTo("latest", anchor: .bottom) }
        else { proxy.scrollTo("explanation", anchor: .top) }
      }
    }
    if book.canFollowUp {
      if !book.followUpError.isEmpty {
        Text(book.followUpError).font(.caption).foregroundStyle(.red)
      }
      HStack {
        Image(systemName: "bubble.left").foregroundStyle(Color.studyMuted)
        TextField(reader.t("Ask a follow-up…", "继续追问…"), text: $book.question)
          .textFieldStyle(.plain).font(.system(size: 14)).onSubmit(book.ask).disabled(book.busy)
        Button(action: book.ask) {
          Image(systemName: "arrow.up").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
            .frame(width: 30, height: 30).background(Color.studyFill, in: Circle())
        }.buttonStyle(.plain).help(reader.t("Send", "发送"))
          .opacity(book.question.isEmpty || book.busy ? 0.45 : 1)
          .disabled(book.busy || book.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }.padding(.leading, 12).padding(.trailing, 6).frame(height: 42)
        .background(Color.studyPaper, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.studyLine))
    }
  }
}

struct ReviewEntryView: View {
  @ObservedObject var book: StudyBook
  let entry: StudyEntry
  @State var date: Date
  let completed: (String) -> Void
  @State private var spelling = ""
  @State private var message = ""
  @State private var choosing = false
  @Environment(\.dismiss) private var dismiss
  private func t(_ en: String, _ zh: String) -> String { book.reader.t(en, zh) }

  private func submit() {
    do {
      try book.addForReview(entry, spelling: spelling, to: date)
      completed(StudyBook.dateKey(date))
      dismiss()
    } catch { message = error.localizedDescription }
  }

  var body: some View {
    let target = StudyBook.dateKey(date)
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(t("Add for review", "加入复习")).font(.headline)
        Spacer()
        Button { book.pronounce(entry.term) } label: {
          Label(t("Listen", "听发音"), systemImage: "speaker.wave.2")
        }.buttonStyle(.borderless)
      }
      HStack {
        Button { choosing.toggle() } label: {
          Label(target, systemImage: "calendar").monospacedDigit()
        }.help(t("Choose a date", "选择日期"))
        if target == book.dates.first {
          Text(t("Latest sheet", "最新学习表")).foregroundStyle(.secondary)
        } else if !book.dates.contains(target) {
          Text(t("New sheet", "将新建学习表")).foregroundStyle(.secondary)
        }
      }
      if choosing {
        DatePicker(t("Review date", "复习日期"), selection: $date, displayedComponents: .date)
          .datePickerStyle(.graphical).labelsHidden()
      }
      let hint = t("Retype the word or phrase, then press Return.", "请重新拼写单词或词组，回车添加。")
      Text(message.isEmpty ? hint : message)
        .font(.callout).foregroundStyle(message.isEmpty ? Color.primary : .red)
        .lineLimit(2, reservesSpace: true).help(message.isEmpty ? hint : message)
      LookupInput(text: $spelling, manualSpelling: true, submit: submit)
        .frame(height: 40)
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor))
      HStack {
        Button(t("Cancel", "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        Button(t("Add", "添加"), action: submit)
          .buttonStyle(.borderedProminent).disabled(spelling.isEmpty)
      }
    }.padding(16).frame(width: 320)
      .onChange(of: spelling) { _ in message = "" }
      .onChange(of: date) { _ in message = "" }
  }
}

// Takes the playback state as a value so a list of rows does not observe Speech once per button.
private struct StudyPronunciationButton: View {
  let book: StudyBook
  let active: Bool
  let text: String

  var body: some View {
    let label = active ? book.reader.t("Stop", "停止") : book.reader.t("Play pronunciation", "播放发音")
    return Button { book.pronounce(text) } label: {
      Image(systemName: active ? "stop.fill" : "speaker.wave.2")
        .frame(width: 20, height: 20)
    }.buttonStyle(.borderless).help(label).accessibilityLabel(label + " " + text)
  }
}

/// Observes the shared models for a row shown on its own. The vocabulary list builds
/// `VocabularyRowContent` directly, so streamed feedback does not re-render every row.
struct VocabularyRow: View {
  @ObservedObject var book: StudyBook
  @ObservedObject var reader: Reader
  @ObservedObject var speech: Speech
  let row: StudyEntry
  let remove: () -> Void
  typealias Field = VocabularyRowContent.Field
  var editing: Field? = nil
  var onAnalyze: (CGRect?) -> Void = { _ in }

  var body: some View {
    VocabularyRowContent(book: book, reader: reader, row: row,
                         selected: VocabularyRowContent.isSelected(row, book.selection),
                         playing: VocabularyRowContent.playing(row, speech),
                         chinese: reader.prefs.uiLanguage == "zh-CN",
                         remove: remove, onAnalyze: onAnalyze, editing: editing)
      .equatable()
  }
}

/// Renders from plain values. Equality skips closures and the model references, which are
/// stable for the lifetime of the list, so a row re-renders only when its own state changes.
struct VocabularyRowContent: View, Equatable {
  let book: StudyBook
  let reader: Reader
  let row: StudyEntry
  let selected: Bool
  /// The term or example of this row whose audio is playing, if any.
  let playing: String?
  let chinese: Bool
  var termWidth: CGFloat = 182
  /// Word search text, shown on a yellow background wherever it occurs.
  var highlight = ""
  let remove: () -> Void
  /// Adds a word right below this one. Returns false when the word was not added.
  var insertBelow: (String) -> Bool = { _ in false }
  enum Field: Hashable { case term, example(Int) }
  var onAnalyze: (CGRect?) -> Void = { _ in }
  @State private var textFrames: [Field: CGRect] = [:]
  @State var editing: Field?
  @State private var hover = false

  static func == (a: Self, b: Self) -> Bool {
    a.row == b.row && a.selected == b.selected && a.playing == b.playing && a.chinese == b.chinese
      && a.termWidth == b.termWidth && a.highlight == b.highlight
      && a.book === b.book && a.reader === b.reader
  }

  static func isSelected(_ row: StudyEntry, _ selection: String) -> Bool {
    !selection.isEmpty && (row.term == selection || row.examples.contains(selection))
  }

  static func playing(_ row: StudyEntry, _ speech: Speech) -> String? {
    guard speech.studyIndex != nil, let active = speech.active,
          row.term == active || row.examples.contains(active) else { return nil }
    return active
  }
  private var expanded: Bool { hover || selected || reviewing || editing != nil || addedTo != nil || inserting }
  @State private var inserting = false
  @State private var newTerm = ""
  @State private var reviewing = false
  @State private var addedTo: String?
  @State private var text = ""
  private func t(_ en: String, _ zh: String) -> String { reader.t(en, zh) }

  private func entryText(_ value: String, field: Field) -> some View {
    let analyze = {
      onAnalyze(textFrames[field])
      book.analyze(value, example: field != .term)
    }
    let edit = { begin(field, value) }
    let text = StudyBook.contains(value, highlight) ? Text(StudyBook.highlighted(value, highlight)) : Text(value)
    return text
      .multilineTextAlignment(.leading)
      .fixedSize(horizontal: false, vertical: true)
      .contentShape(Rectangle())
      .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { tap in
        switch tap {
        case .first: edit()
        case .second: analyze()
        }
      })
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { analyze() }
      .accessibilityAction(named: Text(t("Edit", "编辑"))) { edit() }
      .help(t("Click to analyze, double-click to edit", "单击解析，双击编辑"))
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("vocabularyContent")) } action: {
        textFrames[field] = $0
      }
  }

  private func begin(_ field: Field, _ value: String) {
    book.cancelAnalysis()
    text = value
    editing = field
  }

  private func save() {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let editing, !value.isEmpty,
          let index = book.day?.entries.firstIndex(where: { $0.id == row.id }) else { return }
    if editing == .term, book.day?.entries.contains(where: {
      $0.id != row.id && StudyLine.key($0.term) == StudyLine.key(value)
    }) == true {
      book.error = t("Duplicate entry.", "该词条已存在。")
      return
    }
    if book.edit({ day in
      switch editing {
      case .term: day.entries[index].term = value
      case .example(let i):
        if i == day.entries[index].examples.count { day.entries[index].examples.append(value) }
        else { day.entries[index].examples[i] = value }
      }
    }) { self.editing = nil }
  }

  private func removeExample(_ index: Int) {
    book.cancelAnalysis()
    book.edit { day in
      guard let entry = day.entries.firstIndex(where: { $0.id == row.id }),
            day.entries[entry].examples.indices.contains(index) else { return }
      day.entries[entry].examples.remove(at: index)
    }
  }

  private var input: some View {
    VStack(alignment: .leading, spacing: 5) {
      LookupInput(text: $text, submit: save)
        .frame(height: editing == .term ? 38 : 62)
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor))
      HStack {
        Button(t("Save", "保存"), action: save).buttonStyle(.borderedProminent)
          .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button(t("Cancel", "取消")) { editing = nil }
        if editing != .term { Text(t("Return to save", "回车保存")).foregroundStyle(.secondary) }
      }.controlSize(.small)
    }
  }

  private func beginInsert() {
    book.cancelAnalysis()
    newTerm = ""
    inserting = true
  }

  private func submitInsert() {
    if insertBelow(newTerm) {
      inserting = false
      newTerm = ""
    }
  }

  private var insertInput: some View {
    HStack(spacing: 8) {
      Image(systemName: "arrow.turn.down.right").foregroundStyle(Color.studyMuted)
      LookupInput(text: $newTerm, submit: submitInsert)
        .frame(width: max(160, termWidth - 24), height: 38)
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor))
      Button(t("Add", "添加"), action: submitInsert).buttonStyle(.borderedProminent)
        .disabled(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      Button(t("Cancel", "取消")) { inserting = false }
      Text(t("Return to add", "回车添加")).foregroundStyle(.secondary)
      Spacer(minLength: 0)
    }.controlSize(.small).padding(.top, 8)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 8) {
        Group {
          if editing == .term { input }
          else {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
              StudyPronunciationButton(book: book, active: playing == row.term, text: row.term)
              entryText(row.term, field: .term)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(selected ? Color.studyBlue : .studyInk)
                .redacted(reason: reviewing ? .placeholder : [])
                .contextMenu {
                  Button(t("Insert word below", "在下方插入单词")) { beginInsert() }
                }

            }
          }
        }.frame(width: termWidth, alignment: .leading)
        VStack(alignment: .leading, spacing: 8) {
          ForEach(row.examples.indices, id: \.self) { index in
            if editing == .example(index) { input }
            else {
              HStack(alignment: .firstTextBaseline, spacing: 6) {
                StudyPronunciationButton(book: book, active: playing == row.examples[index], text: row.examples[index])
                entryText(row.examples[index], field: .example(index))
                  .font(.system(size: 15))
                  .contextMenu {
                    Button(t("Edit example", "编辑例句")) { begin(.example(index), row.examples[index]) }
                    Button(t("Remove example", "删除例句"), role: .destructive) { removeExample(index) }
                  }
                Spacer(minLength: 0)
                Button(role: .destructive) { removeExample(index) } label: {
                  Image(systemName: "xmark.circle").frame(width: 18, height: 18)
                }
                .foregroundStyle(Color.studyMuted)
                .opacity(expanded ? 1 : 0).disabled(editing != nil)
                .help(t("Remove example", "删除例句"))
                .accessibilityLabel(t("Remove example", "删除例句"))
              }
            }
          }
          if let addedTo {
            Text(t("Added to ", "已加入 ") + addedTo).font(.caption).foregroundStyle(.green)
          }
          if editing == .example(row.examples.count) { input }
          else if editing == nil {
            Button { begin(.example(row.examples.count), "") } label: { Label(t("Add example", "追加例句"), systemImage: "plus") }
              .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(Color.studyMuted)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
        Button {
          addedTo = nil
          reviewing = true
        } label: {
          Image(systemName: addedTo == nil ? "plus.rectangle.on.rectangle" : "checkmark.circle.fill")
            .foregroundStyle(addedTo == nil ? Color.accentColor : .green)
        }
        .opacity(expanded ? 1 : 0)
        .help(t("Add for review", "加入复习")).disabled(editing != nil)
        .accessibilityLabel(t("Add for review", "加入复习"))
        .popover(isPresented: $reviewing, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
          ReviewEntryView(book: book, entry: row, date: book.reviewDate) { addedTo = $0 }
        }
        .task(id: addedTo) {
          guard addedTo != nil else { return }
          try? await Task.sleep(nanoseconds: 3_000_000_000)
          if !Task.isCancelled { addedTo = nil }
        }
        Button { beginInsert() } label: {
          Image(systemName: "text.insert").frame(width: 24, height: 26)
        }
        .foregroundStyle(Color.studyMuted)
        .opacity(expanded ? 1 : 0).disabled(editing != nil || inserting)
        .help(t("Insert word below", "在下方插入单词")).accessibilityLabel(t("Insert word below", "在下方插入单词"))
        Button(role: .destructive) { remove() } label: {
          Image(systemName: "trash").frame(width: 24, height: 26)
        }
        .foregroundStyle(Color.studyMuted).disabled(editing != nil)
        .help(t("Delete word", "删除词条")).accessibilityLabel(t("Delete word", "删除词条"))
      }
      if inserting { insertInput }
    }.buttonStyle(.borderless).padding(.horizontal, 12).padding(.vertical, 8)
      .frame(minHeight: 48)
      .background(selected ? Color.studyPanel : hover ? .studySoft : .clear, in: RoundedRectangle(cornerRadius: 10))
      .overlay(alignment: .leading) { if selected { Capsule().fill(Color.studyBlue).frame(width: 3, height: 26) } }
      .contentShape(Rectangle()).onHover { hover = $0 }
  }
}

private struct WordWrap: Layout {
  private func positions(width: CGFloat, subviews: Subviews) -> ([CGPoint], CGFloat) {
    var points: [CGPoint] = []
    var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
    var row = 0
    func center() {
      let inset = max(0, (width - x + 14) / 2)
      for i in row..<points.count { points[i].x += inset }
      row = points.count
    }
    for view in subviews {
      let size = view.sizeThatFits(.unspecified)
      if x > 0 && x + size.width > width {
        center()
        x = 0
        y += height + 22
        height = 0
      }
      points.append(CGPoint(x: x, y: y))
      x += size.width + 14
      height = max(height, size.height)
    }
    center()
    return (points, y + height)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? 500
    return CGSize(width: width, height: positions(width: width, subviews: subviews).1)
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (view, point) in zip(subviews, positions(width: bounds.width, subviews: subviews).0) {
      view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                 anchor: .topLeading, proposal: .unspecified)
    }
  }
}

struct DictationKeys: NSViewRepresentable {
  let cross: (UInt16, NSTextView) -> Bool
  final class Bridge: NSView {
    var cross: ((UInt16, NSTextView) -> Bool)?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      (window as? StudyWindow)?.dictationKeys = self
    }
  }
  func makeNSView(context: Context) -> Bridge { Bridge() }
  func updateNSView(_ view: Bridge, context: Context) { view.cross = cross }
  static func dismantleNSView(_ view: Bridge, coordinator: ()) { view.cross = nil }
}

private struct DictationView: View {
  @ObservedObject var book: StudyBook
  @ObservedObject var speech: Speech
  @ObservedObject var reader: Reader
  let day: StudyDay
  let passage: Passage
  @State private var targetsOnly = false
  @State private var index = 0
  @State private var checked = false
  @State private var reveal = false
  @State private var added: Set<String> = []
  @State private var addMessage = ""
  @State private var addFailed = false
  @FocusState private var focus: Int?
  private let letterWidth = ("M" as NSString).size(withAttributes: [
    .font: NSFont.monospacedSystemFont(ofSize: 23, weight: .regular)
  ]).width

  private func t(_ en: String, _ zh: String) -> String { reader.t(en, zh) }
  private func key(_ piece: Int) -> String { "\(targetsOnly ? "terms" : "all")-\(index)-\(piece)" }
  private func correct(_ piece: Int, _ expected: String) -> Bool {
    StudyLine.key(day.answers[key(piece)] ?? "") == StudyLine.key(expected)
  }
  private func crossBoundary(_ code: UInt16, _ editor: NSTextView, blanks: [Int]) -> Bool {
    guard let focus, let slot = blanks.firstIndex(of: focus), let window = editor.window as? StudyWindow else { return false }
    let right = code == 124
    guard editor.selectedRange().location == (right ? editor.string.utf16.count : 0) else { return false }
    var target = slot + (right ? 1 : -1)
    if code == 51 {
      // Empty slots contain no letter to erase.
      while target > 0 && (book.day?.answers[key(blanks[target])] ?? "").isEmpty { target -= 1 }
    }
    guard blanks.indices.contains(target) else { return false }
    let destination = blanks[target]
    let previous = editor.delegate
    self.focus = destination
    // SwiftUI installs and selects the destination field on a later layout pass.
    // Wait for the editor owner to change, even when adjacent words are identical.
    Task { @MainActor in
      for _ in 0..<30 {
        guard window.dictationKeys?.cross != nil else { return }
        if self.focus == destination, let next = window.firstResponder as? NSTextView, next.isFieldEditor,
           next.delegate != nil, next.delegate !== previous, !next.hasMarkedText(),
           next.string == (book.day?.answers[key(destination)] ?? "") {
          await Task.yield()
          guard self.focus == destination, window.firstResponder === next else { return }
          next.setSelectedRange(NSRange(location: right ? 0 : next.string.utf16.count, length: 0))
          if code == 51 && !next.string.isEmpty { next.deleteBackward(nil) }
          return
        }
        try? await Task.sleep(nanoseconds: 5_000_000)
      }
    }
    return true
  }

  /// Capitals that only mark a sentence start or a title-case heading are not part of the
  /// word, so "The Unseen Mechanism" yields "mechanism". Names mid-sentence and acronyms stay.
  private func vocabularyTerm(_ text: String, first: Bool, title: Bool) -> String {
    guard first || title, let head = text.first, head.isUppercase,
          text.dropFirst().allSatisfy({ !$0.isUppercase }) else { return text }
    return text.lowercased()
  }

  private func isTitleCase(_ line: StudyLine) -> Bool {
    let words = line.pieces.filter(\.word).map(\.text)
    let small: Set<String> = ["a", "an", "and", "as", "at", "but", "by", "for", "in", "nor", "of", "on",
                              "or", "the", "to", "vs", "with"]
    return words.count > 1 && words.allSatisfy { $0.first?.isUppercase == true || small.contains($0) }
  }

  private func addToLatest(_ term: String) {
    do {
      let date = try book.addToLatest(term)
      added.insert(StudyLine.key(term))
      addFailed = false
      addMessage = t("Added “\(term)” to the \(date) list.", "已把“\(term)”加入 \(date) 的单词表")
    } catch {
      addFailed = true
      addMessage = error.localizedDescription
    }
  }

  private func move(_ next: Int) {
    index = next
    checked = false
    reveal = false
    addMessage = ""
    let line = StudyLine(passage.sentences[next], terms: day.sourceTerms)
    focus = line.blanks(targetsOnly: targetsOnly).first
    speech.stopStudy()
  }

  var body: some View {
    let available = passage.sentences.indices.filter {
      !targetsOnly || !StudyLine(passage.sentences[$0], terms: day.sourceTerms).matched.isEmpty
    }
    VStack(alignment: .leading, spacing: 15) {
      HStack {
        Picker(t("Mode", "听写模式"), selection: $targetsOnly) {
          Text(t("All words", "全文听写")).tag(false)
          Text(t("Vocabulary only", "仅听写词表")).tag(true)
        }.pickerStyle(.segmented).labelsHidden().controlSize(.large).fixedSize()
        Spacer()
        if let position = available.firstIndex(of: index) {
          Text(t("Sentence \(position + 1) of \(available.count)", "第 \(position + 1) 句，共 \(available.count) 句"))
            .font(.system(size: 14)).monospacedDigit().foregroundStyle(Color.studyMuted)
        }
      }
      if available.isEmpty {
        Text(t("No matching words. Switch to all words to practise this passage.",
               "这篇短文没有匹配到词条，可切换为全文听写。")).foregroundStyle(.secondary)
      } else if let position = available.firstIndex(of: index) {
        let line = StudyLine(passage.sentences[index], terms: day.sourceTerms)
        let blanks = line.blanks(targetsOnly: targetsOnly)
        let titleCase = isTitleCase(line)
        HStack(spacing: available.count < 60 ? 7 : 1) {
          ForEach(available.indices, id: \.self) { i in
            Capsule().fill(i == position ? Color.studyBlue : i < position ? Color.green.opacity(0.55) : Color.studyLine)
          }
        }.frame(height: 4)
        ScrollView {
          Text(passage.displayTitle).font(.system(size: 26, weight: .bold, design: .serif))
            .multilineTextAlignment(.center).padding(.top, 23).padding(.bottom, 18)
          WordWrap {
            ForEach(line.pieces.indices, id: \.self) { i in
              let part = line.pieces[i]
              if let slot = blanks.firstIndex(of: i) {
                let answer = day.answers[key(i)] ?? ""
                let tint: Color = checked ? (correct(i, part.text) ? .green : .red)
                  : (focus == i ? .accentColor : .secondary)
                TextField("", text: Binding(get: { answer }, set: { value in
                  let word = part.dictationAnswer(value)
                  // The field editor keeps rejected input when the bound answer hasn't changed.
                  if value != word, focus == i, let window = NSApp.windows.first(where: { $0 is StudyWindow && $0.isVisible }),
                     let editor = window.firstResponder as? NSTextView, !editor.hasMarkedText(),
                     editor.string == value {
                    let cursor = editor.selectedRange().location
                    let prefix = (value as NSString).substring(to: min(cursor, value.utf16.count))
                    let caret = part.dictationAnswer(prefix).utf16.count
                    editor.string = word
                    editor.setSelectedRange(NSRange(location: caret, length: 0))
                  }
                  guard word != answer else { return }
                  guard book.edit(export: false, { $0.answers[key(i)] = word.isEmpty ? nil : word }) else { return }
                  checked = false
                  if word.count == part.text.count, answer.count < word.count, slot + 1 < blanks.count {
                    focus = blanks[slot + 1]
                  }
                }))
                .accessibilityLabel(t("Word", "单词") + " \(slot + 1)")
                .textFieldStyle(.plain).focused($focus, equals: i)
                .font(.system(size: 23, design: .monospaced))
                .frame(width: CGFloat(part.text.count) * letterWidth + 4, height: 34)
                .background {
                  HStack(spacing: 0) {
                    ForEach(Array(part.text.enumerated()), id: \.offset) { offset, char in
                      if char.isLetter || char.isNumber {
                        Rectangle().fill(tint).frame(width: letterWidth - 3, height: 2)
                          .frame(width: letterWidth, height: 34, alignment: .bottom)
                      } else {
                        Text(String(char)).font(.system(size: 23, design: .monospaced))
                          .frame(width: letterWidth).opacity(offset < answer.count ? 0 : 1)
                      }
                    }
                  }.allowsHitTesting(false).accessibilityHidden(true)
                }
                .onSubmit {
                  let filled = blanks.allSatisfy { !(book.day?.answers[key($0)] ?? "").isEmpty }
                  if filled || slot + 1 == blanks.count { checked = true }
                  else { focus = blanks[slot + 1] }
                }
                .overlay(alignment: .bottom) {
                  if checked && !correct(i, part.text) {
                    let term = vocabularyTerm(part.text, first: i == blanks.first, title: titleCase)
                    let done = added.contains(StudyLine.key(term))
                    Text(term)
                      .font(.system(size: 15, weight: .semibold, design: .monospaced))
                      .foregroundStyle(.green)
                      .accessibilityLabel(t("Correct spelling", "正确拼写") + " " + term)
                      .overlay(alignment: .trailing) {
                        // Beside the centred correction so the word stays under its blank.
                        Button { addToLatest(term) } label: {
                          Image(systemName: done ? "checkmark.circle.fill" : "plus.circle")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(done ? Color.green : Color.studyBlue)
                        }.buttonStyle(.plain).disabled(done).fixedSize().offset(x: 20)
                          .help(done ? t("Added to the latest list", "已加入最新单词表")
                                     : t("Add to the latest vocabulary list", "加入最新一日的单词表"))
                          .accessibilityLabel(t("Add \(term) to the latest vocabulary list", "把 \(term) 加入最新一日的单词表"))
                      }.fixedSize().offset(y: 22)
                  }
                }
                .padding(.bottom, checked ? 24 : 0)
              } else if !part.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(part.text.trimmingCharacters(in: .whitespacesAndNewlines)).frame(minHeight: 34)
              }
            }
          }.font(.system(size: 21)).padding(18)
          if checked {
            let right = blanks.filter { correct($0, line.pieces[$0].text) }.count
            HStack(spacing: 12) {
              Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
              Text(t("Correct", "正确") + " \(right) / \(blanks.count)").font(.headline)
              if !addMessage.isEmpty {
                Divider().frame(height: 16)
                Text(addMessage).foregroundStyle(addFailed ? Color.red : Color.studyMuted)
              } else if right < blanks.count {
                Divider().frame(height: 16)
                Text(t("Corrections are below the red lines. Click + to add one to the latest list.",
                       "错词下方已显示正确拼写，点 + 加入最新单词表")).foregroundStyle(Color.studyMuted)
              }
            }.padding(13).background(Color.studySoft, in: RoundedRectangle(cornerRadius: 12))
          }
          if reveal { Text(passage.sentences[index]).font(.title3).textSelection(.enabled).padding() }
        }.background(.background, in: RoundedRectangle(cornerRadius: 12))
          .background(DictationKeys { code, editor in crossBoundary(code, editor, blanks: blanks) })
        HStack(spacing: 12) {
          Button {
            book.edit(export: false) { day in for i in blanks { day.answers[key(i)] = nil } }
            move(index)
          } label: { Label(t("Retry", "重练本句"), systemImage: "arrow.counterclockwise") }
          Button { reveal.toggle() } label: {
            Label(reveal ? t("Hide", "隐藏答案") : t("Answer", "查看答案"), systemImage: reveal ? "eye.slash" : "eye")
          }
          Spacer(minLength: 0)
          Button { move(available[position - 1]) } label: {
            Label(t("Previous", "上一句"), systemImage: "chevron.left")
          }.buttonStyle(StudyButton()).disabled(position == 0)
          if !checked {
            Button(t("Check", "检查拼写")) { checked = true }.buttonStyle(StudyButton(primary: true))
          }
          Button { move(available[position + 1]) } label: {
            Label(t("Next", "下一句"), systemImage: "arrow.right")
          }.buttonStyle(StudyButton(primary: checked)).disabled(position + 1 == available.count)
        }.buttonStyle(.plain).lineLimit(1).minimumScaleFactor(0.8)
        PlaybackButton(book: book, speech: speech, index: index, idleLabel: t("Play sentence", "播放本句"))
      }
    }
    .onAppear { if let first = available.first { move(first) } }
    .onChange(of: targetsOnly) { _ in
      if let first = available.first { move(first) } else { speech.stopStudy() }
    }
  }
}
