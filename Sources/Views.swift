import AppKit
import SwiftUI

private struct DragArea: NSViewRepresentable {
  class Handle: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  }
  func makeNSView(context: Context) -> Handle { Handle() }
  func updateNSView(_ view: Handle, context: Context) {}
}
struct LookupInput: NSViewRepresentable {
  @Binding var text: String
  var submit: () -> Void
  final class Editor: NSTextView {
    var submit: (() -> Void)?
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
    editor.isContinuousSpellCheckingEnabled = true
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
    DispatchQueue.main.async { editor.window?.makeFirstResponder(editor) }
    return view
  }
  func updateNSView(_ view: NSScrollView, context: Context) {
    context.coordinator.parent = self
    if let e = view.documentView as? Editor, e.string != text { e.string = text }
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
      ZStack {
        DragArea()
        HStack {
          Text("Margin").font(.system(size: 22, design: .serif).italic()).frame(
            maxWidth: .infinity, alignment: .leading
          ).allowsHitTesting(false)
          Button(action: { m.settings?() }) { Image(systemName: "gearshape") }.accessibilityLabel(
            "Settings")
          Button(action: { m.close?() }) { Image(systemName: "xmark") }.accessibilityLabel("Close")
        }.buttonStyle(.plain).padding(.horizontal, 12)
      }.frame(height: 38).background(Color(red: 0.87, green: 0.92, blue: 0.88))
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
              Text("Asking Ollama…")
            }
            ForEach(m.turns) { turn in
              Divider()
              Text(turn.question).bold()
              Text(turn.answer.isEmpty ? "…" : turn.answer)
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
    ).environment(\.colorScheme, .light).clipShape(RoundedRectangle(cornerRadius: 13))
  }
}

struct SettingsView: View {
  @ObservedObject var m: Reader
  @ObservedObject var speech: Speech
  @State private var address = ""
  @State private var addressError = ""
  var body: some View {
    Form {
      Section(m.t("Ollama connection", "本机 Ollama")) {
        TextField(m.t("Server address", "服务地址"), text: $address)
        HStack {
          Button(m.t("Connect and refresh models", "连接并刷新模型")) {
            do {
              m.prefs.ollamaUrl = try Ollama.address(address)
              address = m.prefs.ollamaUrl
              addressError = ""
              Task { await m.refreshModels() }
            } catch { addressError = error.localizedDescription }
          }
          Text(addressError.isEmpty ? m.connection : addressError)
        }
        Picker(m.t("Model", "模型"), selection: $m.prefs.model) {
          Text(m.t("Choose a model", "选择模型")).tag("")
          if !m.prefs.model.isEmpty && !m.models.contains(where: { $0.name == m.prefs.model }) {
            Text(m.prefs.model).tag(m.prefs.model)
          }
          ForEach(m.models) { model in Text(model.name + "  " + model.parameters).tag(model.name) }
        }
      }
      Section(m.t("Reading", "阅读")) {
        Toggle(m.t("Explain as you read", "阅读时讲解"), isOn: $m.prefs.enabled)
        Button(m.t("Global shortcut", "全局快捷键") + "  " + m.shortcut) { m.record?() }
        Picker(m.t("Interface language", "界面语言"), selection: $m.prefs.uiLanguage) {
          Text("简体中文").tag("zh-CN")
          Text("English").tag("en")
        }
        Picker(m.t("Chinese explanations", "中文讲解"), selection: $m.prefs.chinese) {
          Text("简体中文").tag("simplified")
          Text("繁體中文").tag("traditional")
        }
      }
      Section(m.t("Pronunciation", "发音")) {
        Picker(m.t("Voice", "音色"), selection: $m.prefs.voice) {
          ForEach(Preferences.voices, id: \.self) { voice in
            let name = voice.split(separator: "_").last.map { String($0).capitalized } ?? voice
            Text(
              name + " · " + (voice.hasPrefix("b") ? m.t("British", "英式") : m.t("American", "美式"))
            ).tag(voice)
          }
        }
        Picker(m.t("Speed", "语速"), selection: $m.prefs.speed) {
          ForEach([0.75, 1, 1.25], id: \.self) { s in Text(String(s) + "×").tag(s) }
        }
        HStack {
          Button(m.t("Preview / Stop", "试听 / 停止")) { speech.speak("A little clarity.") }
          Text(
            speech.active != nil
              ? m.t("Active", "工作中") : speech.loaded ? m.t("Loaded", "已加载") : m.t("Released", "已释放")
          )
        }
        if let deadline = speech.releaseAt {
          TimelineView(.periodic(from: .now, by: 1)) { tick in
            Text(
              m.t("Release in", "预计释放倒计时") + " "
                + String(max(0, Int(ceil(deadline.timeIntervalSince(tick.date))))) + " s")
          }
        }
        if !speech.error.isEmpty { Text(speech.error).foregroundColor(.red) }
        HStack {
          let label = m.t("Release models after idle minutes", "模型空闲释放时间（分钟）")
          Text(label).accessibilityHidden(true)
          TextField(
            label,
            value: Binding(
              get: { m.prefs.speechIdleMinutes },
              set: {
                if $0.isFinite {
                  m.prefs.speechIdleMinutes = min(1440, max(0.5, ($0 * 10).rounded() / 10))
                }
              }), format: .number.precision(.fractionLength(1))
          ).labelsHidden().frame(width: 75)
        }
      }
      ForEach(["text", "audio"], id: \.self) { kind in
        Section(kind == "text" ? m.t("Word cache", "单词缓存") : m.t("Audio cache", "语音缓存")) {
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
          let rows = m.rows[kind] ?? []
          HStack {
            Text(
              "\(rows.count) · "
                + ByteCountFormatter.string(
                  fromByteCount: Int64(rows.reduce(0) { $0 + $1.size }), countStyle: .file))
            Spacer()
            Button(m.t("Refresh", "刷新")) { m.refreshCache() }
            Button(m.t("Clear", "清空")) {
              try? m.cache.remove(kind)
              m.refreshCache()
            }
          }
          ForEach(Array(rows.prefix(10))) { row in
            HStack {
              Text(row.label).lineLimit(1)
              Spacer()
              Button(m.t("Delete", "删除")) {
                try? m.cache.remove(kind, id: row.id)
                m.refreshCache()
              }
            }
          }
        }
      }
    }.formStyle(.grouped).frame(minWidth: 520, minHeight: 420).task {
      address = m.prefs.ollamaUrl
      m.refreshCache()
      await m.refreshModels()
    }
  }
}
