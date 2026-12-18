import AppKit
import SwiftUI

// Keep the raw answer for subsequent prompts. Preserve line breaks during streaming.
func followUpMarkdown(_ answer: String) -> AttributedString {
  var result = AttributedString()
  var code = false
  var first = true
  for raw in answer.components(separatedBy: "\n") {
    if raw.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
      code.toggle()
      continue
    }
    if !first { result.append(AttributedString("\n")) }
    first = false
    if code {
      var literal = AttributedString(raw)
      literal.inlinePresentationIntent = .code
      result.append(literal)
      continue
    }
    let line = raw.replacingOccurrences(of: #"^([ \t]*)[*+-]\s+"#, with: "$1• ", options: .regularExpression)
    let body = line.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
    var text = (try? AttributedString(markdown: body, options: .init(
      interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(body)
    if body != line { text.inlinePresentationIntent = .stronglyEmphasized }
    result.append(text)
  }
  return result
}

struct LookupInput: NSViewRepresentable {
  @Binding var text: String
  var manualSpelling = false
  var submit: () -> Void
  final class Editor: NSTextView {
    var submit: (() -> Void)?
    var manualSpelling = false
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
      guard !manualSpelling else { return false }
      return super.readSelection(from: pboard, type: type)
    }
    override func paste(_ sender: Any?) {
      if !manualSpelling { super.paste(sender) }
    }
    override func keyDown(with event: NSEvent) {
      if [36, 76].contains(Int(event.keyCode)), !event.modifierFlags.contains(.shift),
        !hasMarkedText()
      {
        submit?()
        return
      }
      super.keyDown(with: event)
    }
  }
  class Coordinator: NSObject, NSTextViewDelegate {
    var parent: LookupInput
    private var pendingSpellingCheck: DispatchWorkItem?
    init(_ parent: LookupInput) { self.parent = parent }
    func textDidChange(_ notification: Notification) {
      guard let editor = notification.object as? NSTextView else { return }
      let text = editor.string
      parent.text = text
      guard !parent.manualSpelling else { return }
      pendingSpellingCheck?.cancel()
      let inputRange = NSRange(text.startIndex..., in: text)
      editor.layoutManager?.removeTemporaryAttribute(.underlineStyle, forCharacterRange: inputRange)
      editor.layoutManager?.removeTemporaryAttribute(.underlineColor, forCharacterRange: inputRange)

      // AppKit's continuous checker can skip the word currently being edited.
      guard isWord(text), text.range(of: "[A-Za-z]", options: .regularExpression) != nil else {
        return
      }
      let check = DispatchWorkItem { [weak editor] in
        guard let editor, editor.window != nil, editor.string == text, !editor.hasMarkedText()
        else { return }
        let checker = NSSpellChecker.shared
        let ranges = ["en", "en_GB"].map { language in
          checker.checkSpelling(
            of: text, startingAt: 0, language: language, wrap: false,
            inSpellDocumentWithTag: editor.spellCheckerDocumentTag, wordCount: nil)
        }
        if ranges.allSatisfy({ $0.location != NSNotFound }), let misspelling = ranges.first {
          // The system may suppress its spelling mark under the caret. A temporary
          // underline keeps the warning visible without changing the submitted text.
          editor.layoutManager?.addTemporaryAttributes(
            [
              .underlineStyle: NSUnderlineStyle.single.union(.patternDot).rawValue,
              .underlineColor: NSColor.systemRed,
            ],
            forCharacterRange: misspelling)
        }
      }
      pendingSpellingCheck = check
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: check)
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> NSScrollView {
    let view = NSScrollView()
    let editor = Editor()
    editor.isRichText = false
    editor.manualSpelling = manualSpelling
    editor.isContinuousSpellCheckingEnabled = !manualSpelling
    if manualSpelling {
      editor.isAutomaticTextReplacementEnabled = false
      editor.isAutomaticTextCompletionEnabled = false
      editor.unregisterDraggedTypes()
    }
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.allowsUndo = true
    editor.isVerticallyResizable = true
    editor.autoresizingMask = [.width]
    editor.textContainer?.widthTracksTextView = true
    editor.font = .systemFont(ofSize: 15)
    editor.delegate = context.coordinator
    editor.submit = submit
    editor.textContainerInset = NSSize(width: 5, height: 5)
    editor.setAccessibilityLabel("Word or sentence")
    view.documentView = editor
    view.hasVerticalScroller = true
    editor.string = text
    DispatchQueue.main.async {
      guard let window = editor.window, window.makeFirstResponder(editor) else { return }
      editor.selectAll(nil)
    }
    return view
  }
  func updateNSView(_ view: NSScrollView, context: Context) {
    context.coordinator.parent = self
    if let e = view.documentView as? Editor {
      e.submit = submit
      if !e.hasMarkedText(), e.string != text { e.string = text }
    }
  }
}
struct Listen: View {
  @ObservedObject var speech: Speech
  let text: String
  var body: some View {
    Button(speech.active == text ? "■ Stop" : "♫ Listen") { speech.speak(text) }.controlSize(.small)
  }
}
private struct BodyHeight: PreferenceKey {
  static var defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    value = max(value, nextValue())
  }
}
struct Popup: View {
  @ObservedObject var m: Reader
  @ObservedObject var speech: Speech
  var height: (CGFloat) -> Void
  var body: some View {
    VStack(spacing: 0) {
      if m.selected.isEmpty {
        HStack {
          LookupInput(text: $m.input, submit: m.explain).frame(height: 48)
          Button("Explain", action: m.explain)
        }.padding(10)
        if !m.failure.isEmpty { Text(m.failure).font(.caption).foregroundColor(.red) }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
              Text(m.selected).font(.system(size: 21, design: .serif))
              Spacer()
              Listen(speech: speech, text: m.selected)
            }
            if let r = m.result ?? m.preview {
              if let s = r.partOfSpeech { Text(s).font(.caption) }
              if let s = r.meaning ?? r.translation { Text(s).font(.headline) }
              ForEach(Array((r.examples ?? []).enumerated()), id: \.offset) { _, e in
                Divider()
                HStack {
                  Text(e.english)
                  Spacer()
                  Listen(speech: speech, text: e.english)
                }
                Text(e.chinese).foregroundColor(.secondary)
              }
              ForEach(Array((r.phrases ?? []).enumerated()), id: \.offset) { _, p in
                Text(p.phrase + " · " + p.meaning).bold()
                Text(p.explanation)
              }
              ForEach(
                [("Structure", r.structure), ("Grammar", r.grammar), ("Pattern", r.pattern)],
                id: \.0
              ) { name, s in
                if let s {
                  Text(name).font(.caption.bold())
                  Text(s)
                }
              }
              if let s = r.patternExample {
                HStack {
                  Text(s)
                  Spacer()
                  Listen(speech: speech, text: s)
                }
              }
              if let s = r.patternTranslation { Text(s) }
              if m.result != nil {
                Text(
                  m.sourceModel + (m.cached ? " · From local cache" : "")
                    + " · AI explanations can make mistakes."
                ).font(.caption).foregroundColor(.secondary)
              }
            } else if m.busy {
              Text(m.prefs.remote == true ? "Asking the model…" : "Asking Ollama…")
            }
            ForEach(m.turns) { turn in
              Divider()
              Text(turn.question).bold()
              Text(followUpMarkdown(turn.answer.isEmpty ? "…" : turn.answer))
            }
            if !m.failure.isEmpty {
              Text(m.failure).foregroundColor(.red)
              if m.result == nil { Button("Try again", action: m.explain) }
            }
            if !speech.error.isEmpty { Text(speech.error).foregroundColor(.red) }
          }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(
              GeometryReader { proxy in
                Color.clear.preference(key: BodyHeight.self, value: proxy.size.height)
              })
        }.onPreferenceChange(BodyHeight.self) { height($0 + (m.result == nil ? 42 : 90)) }
        if m.result != nil {
          Divider()
          HStack {
            TextField("Ask a follow-up…", text: $m.question).onSubmit(m.ask)
            Button("Send", action: m.ask).disabled(m.busy || m.question.isEmpty)
          }.padding(8)
        }
      }
      Spacer(minLength: 0)
    }.background(Color(red: 1, green: 0.995, blue: 0.974)).foregroundColor(
      Color(red: 0.14, green: 0.22, blue: 0.2)
    ).environment(\.colorScheme, .light)
  }
}

extension View {
  @ViewBuilder fileprivate func settingsActionStyle() -> some View {
    if #available(macOS 26.0, *) {
      buttonStyle(.glass)
    } else {
      self
    }
  }
}

struct SettingsView: View {
  @ObservedObject var m: Reader
  @ObservedObject var speech: Speech
  private enum Page: CaseIterable {
    case reading, connection, speech, loading, cache, other

    var label: (en: String, zh: String, icon: String, color: Color) {
      switch self {
      case .reading: return ("Reading", "阅读", "book.fill", .blue)
      case .connection: return ("AI Models", "AI 模型", "server.rack", .indigo)
      case .speech: return ("Pronunciation", "发音", "waveform", .orange)
      case .loading: return ("Model Loading", "模型加载管理", "memorychip.fill", .teal)
      case .cache: return ("Storage & Cache", "存储与缓存", "internaldrive.fill", .gray)
      case .other: return ("Other", "其他", "ellipsis.circle.fill", .purple)
      }
    }
  }

  @State private var selection: Page?

  init(m: Reader, speech: Speech, showStorage: Bool = false) {
    self.m = m
    self.speech = speech
    _selection = State(initialValue: showStorage ? .cache : .reading)
  }

  var body: some View {
    HSplitView {
      List(Page.allCases, id: \.self, selection: $selection) { page in
        let item = page.label
        Label {
          Text(m.t(item.en, item.zh))
        } icon: {
          Image(systemName: item.icon)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 23, height: 23)
            .background(item.color, in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(.vertical, 3)
        .tag(page)
      }
      .listStyle(.sidebar)
      .frame(minWidth: 155, idealWidth: 180, maxWidth: 230)

      VStack(alignment: .leading, spacing: 0) {
        let page = selection ?? .reading
        Text(m.t(page.label.en, page.label.zh))
          .font(.title.bold())
          .padding(.horizontal, 20)
          .padding(.top, 20)
          .accessibilityAddTraits(.isHeader)
        Form {
          switch page {
          case .reading: readingSettings
          case .connection: ModelSettings(m: m)
          case .speech: speechSettings
          case .loading: loadingSettings
          case .cache: cacheSettings
          case .other: otherSettings
          }
        }
        .formStyle(.grouped)
        .onAppear { if page == .cache { m.refreshCache() } }
        .id(page)
      }
      .frame(minWidth: 425, maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  @ViewBuilder private var readingSettings: some View {
    Section(m.t("Lookup", "查词")) {
      Toggle(m.t("Explain as you read", "阅读时讲解"), isOn: $m.prefs.enabled)
      LabeledContent(m.t("Global shortcut", "全局快捷键")) {
        Button(m.shortcut.isEmpty ? m.t("Set shortcut", "设置快捷键") : m.shortcut) { m.record?() }
          .settingsActionStyle()
      }
    }
    Section(m.t("Language", "语言")) {
      Picker(m.t("Interface language", "界面语言"), selection: $m.prefs.uiLanguage) {
        Text("简体中文").tag("zh-CN")
        Text("English").tag("en")
      }
      Picker(m.t("Chinese explanations", "中文讲解"), selection: $m.prefs.chinese) {
        Text("简体中文").tag("simplified")
        Text("繁體中文").tag("traditional")
      }
    }
  }

  @ViewBuilder private var speechSettings: some View {
    Section(m.t("Playback", "播放")) {
      Picker(m.t("Voice", "音色"), selection: $m.prefs.voice) {
        ForEach(Preferences.voices, id: \.self) { voice in
          let name = voice.split(separator: "_").last.map { String($0).capitalized } ?? voice
          Text(
            name + " · " + (voice.hasPrefix("b") ? m.t("British", "英式") : m.t("American", "美式"))
          ).tag(voice)
        }
      }
      Picker(m.t("Speed", "语速"), selection: $m.prefs.speed) {
        ForEach(Preferences.speeds, id: \.self) { s in Text(String(s) + "×").tag(s) }
      }
      HStack {
        Button(m.t("Preview / Stop", "试听 / 停止")) { speech.speak("A little clarity.") }
          .settingsActionStyle()
        Text(
          speech.active != nil
            ? m.t("Active", "工作中") : speech.loaded ? m.t("Loaded", "已加载") : m.t("Released", "已释放")
        )
      }
    }
    if !speech.error.isEmpty { Text(speech.error).foregroundColor(.red) }
  }

  @ViewBuilder private var loadingSettings: some View {
    Section(m.t("Speech · Kokoro", "语音 · Kokoro")) {
      idleField(\.speechIdleMinutes)
      TimelineView(.periodic(from: .now, by: 1)) { tick in
        resourceRow("Kokoro", speech.memoryBytes, speech.active != nil, speech.releaseAt, tick.date)
      }
    }
    Section(m.t("Language model · Ollama", "语言模型 · Ollama")) {
      idleField(\.modelIdleMinutes)
      if m.client.engine.enabled {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
          let engine = m.client.engine
          resourceRow(m.t("Built-in Ollama", "内置 Ollama"), engine.memoryBytes,
                      engine.active, engine.releaseAt, tick.date)
        }
      } else if m.prefs.remote == true {
        Text(m.t("Remote API models run on the provider's servers and use no memory on this Mac.",
                 "远程 API 模型运行在服务商的服务器上，不占用本机内存。"))
          .font(.caption).foregroundStyle(.secondary)
      } else {
        Text(m.t("External Ollama receives this duration with the next request and manages release itself.",
                 "下次请求会将此时长发送给外部 Ollama，由外部服务自行释放模型。"))
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    Text(m.t("Each timer starts when its own task finishes. Memory includes worker processes.",
             "两个模型各自在任务结束后开始倒计时。物理内存占用包含子进程。"))
      .font(.caption).foregroundStyle(.secondary)
  }

  @ViewBuilder private var otherSettings: some View {
    Section(m.t("Word search", "单词搜索")) {
      idleField(\.wordIndexMinutes, label: m.t("Release index after minutes", "搜索后释放索引（分钟）"))
      Text(m.t("The word index loads on the first search. The countdown starts when the search box is cleared; the next search reads the sheets again.",
               "单词索引在第一次搜索时才读取。清空搜索框后开始倒计时，到时释放，下次搜索会重新读取学习表。"))
        .font(.caption).foregroundStyle(.secondary)
    }
  }

  private func idleField(_ key: WritableKeyPath<Preferences, Double>, label custom: String? = nil) -> some View {
    let label = custom ?? m.t("Release after idle minutes", "空闲释放时间（分钟）")
    return HStack {
      Text(label).accessibilityHidden(true)
      Spacer()
      TextField(label, value: Binding(
        get: { m.prefs[keyPath: key] },
        set: { value in
          if value.isFinite {
            m.prefs[keyPath: key] = min(1440, max(0.5, (value * 10).rounded() / 10))
          }
        }), format: .number.precision(.fractionLength(1))
      ).labelsHidden().frame(width: 75)
    }
  }

  private func resourceRow(_ name: String, _ bytes: Int64?, _ active: Bool, _ date: Date?, _ now: Date) -> some View {
    let seconds = max(0, Int(ceil(date?.timeIntervalSince(now) ?? 0)))
    let state = active ? m.t("In use", "工作中") : date == nil ? m.t("Released", "已释放")
      : seconds == 0 ? m.t("Pending release", "等待释放")
      : m.t("Release in ", "释放倒计时 ") + String(format: "%02d:%02d", seconds / 60, seconds % 60)
    return HStack {
      Text(name).fontWeight(.medium)
      Spacer()
      Text(bytes.map { $0 == 0 ? "0 MB" : ByteCountFormatter.string(fromByteCount: $0, countStyle: .memory) } ?? "—")
      Text(state).foregroundStyle(.secondary).frame(minWidth: 122, alignment: .trailing)
    }.monospacedDigit()
  }

  private func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.directoryURL = m.dataFolder
    panel.prompt = m.t("Choose data folder", "选择数据文件夹")
    if panel.runModal() == .OK, let url = panel.url { m.useFolder(url) }
  }

  @ViewBuilder private var cacheSettings: some View {
    Section(m.t("Data folder", "数据文件夹")) {
      HStack {
        Text(m.dataFolder?.path ?? m.t("Not selected", "尚未选择"))
          .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
        Spacer()
        Button(m.t("Choose folder…", "选择文件夹…")) { chooseFolder() }.settingsActionStyle()
      }
      Text(m.t("Daily study files and the PopupCache folder are stored separately. Switching folders keeps existing files in place.",
               "每日学习文件与 PopupCache 弹窗缓存分开保存。切换目录后，原文件保留在原处。"))
        .font(.caption).foregroundStyle(.secondary)
      if !m.folderError.isEmpty { Text(m.folderError).foregroundStyle(.red) }
    }
    ForEach(["text", "audio"], id: \.self) { kind in
      Section(kind == "text" ? m.t("Popup word cache", "弹窗单词缓存") : m.t("Popup audio cache", "弹窗语音缓存")) {
        Toggle(
          m.t("Enable cache", "启用缓存"),
          isOn: kind == "text" ? $m.prefs.textEnabled : $m.prefs.audioEnabled)
        Picker(
          m.t("Retention (days)", "保留天数"),
          selection: kind == "text" ? $m.prefs.textDays : $m.prefs.audioDays
        ) { ForEach([1, 7, 30], id: \.self) { Text(String($0)).tag($0) } }
        if kind == "audio" {
          Picker(m.t("Capacity", "容量"), selection: $m.prefs.audioMB) {
            ForEach([64, 128, 256], id: \.self) { Text("\($0) MB").tag($0) }
          }
        }
        LabeledContent(m.t("Cached items", "已缓存条数")) {
          Text(m.cacheSummaries[kind].map { String($0.count) } ?? "—")
        }
        LabeledContent(m.t("Total size", "总大小")) {
          Text(m.cacheSummaries[kind].map {
            $0.bytes == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: $0.bytes, countStyle: .file)
          } ?? "—")
        }
        HStack {
          Spacer()
          Button(m.t("Refresh", "刷新")) { m.refreshCache() }
          Button(m.t("Clear cache", "清空缓存")) {
            try? m.cache.remove(kind)
            m.refreshCache()
          }
        }
      }
    }
  }
}
