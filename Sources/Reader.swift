import SwiftUI

@MainActor final class Reader: ObservableObject {
  @Published var prefs: Preferences {
    didSet {
      if let data = try? JSONEncoder().encode(prefs) {
        UserDefaults.standard.set(data, forKey: "nativePreferences")
      }
      for kind in ["text", "audio"]
      where oldValue.days(kind) != prefs.days(kind) || oldValue.allows(kind) != prefs.allows(kind)
        || oldValue.capacity(kind) != prefs.capacity(kind)
      {
        cache.epoch[kind, default: 0] += 1
        try? cache.prune(kind, prefs)
        refreshCache()
      }
      if oldValue.voice != prefs.voice || oldValue.speed != prefs.speed { speech.stop() }
      if oldValue.speechIdleMinutes != prefs.speechIdleMinutes { speech.checkIdle() }
      if !prefs.enabled && oldValue.enabled { close?() }
    }
  }
  @Published var input = ""
  @Published var selected = ""
  @Published var question = ""
  @Published var preview: Explanation?
  @Published var failure = ""
  @Published var sourceModel = ""
  @Published var busy = false
  @Published var cached = false
  @Published var result: Explanation?
  @Published var turns: [Turn] = []
  @Published var models: [ModelChoice] = []
  @Published var connection = ""
  @Published var shortcut = ""
  @Published var rows: [String: [CacheRow]] = [:]
  let cache: CacheStore, client = Ollama()
  lazy var speech = Speech(cache: cache, preferences: { [unowned self] in self.prefs })
  var resize: (() -> Void)?, close: (() -> Void)?, settings: (() -> Void)?, record: (() -> Void)?
  private var work: Task<Void, Never>?, generation = UUID()
  init(cache: CacheStore) {
    self.cache = cache
    prefs =
      UserDefaults.standard.data(forKey: "nativePreferences").flatMap {
        try? JSONDecoder().decode(Preferences.self, from: $0)
      } ?? Preferences()
  }
  func t(_ en: String, _ zh: String) -> String { prefs.uiLanguage == "zh-CN" ? zh : en }
  func reset() {
    generation = UUID()
    work?.cancel()
    speech.stop()
    input = ""
    selected = ""
    result = nil
    turns = []
    question = ""
    preview = nil
    failure = ""
    busy = false
    cached = false
  }
  func explain() {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard prefs.enabled, text.utf16.count <= 3000,
      text.range(of: "[A-Za-z]", options: .regularExpression) != nil
    else {
      failure = t("Enter 1–3,000 characters including English text.", "请输入含英文的文本，最多 3,000 个字符。")
      return
    }
    reset()
    input = text
    selected = text
    let word = isWord(text)
    let source = word ? normalizedWord(text) : text
    let p = prefs
    let mode = word ? "word" : "sentence"
    let key = CacheStore.key(["word-v1", source, p.model, p.chinese, p.ollamaUrl])
    let epoch = cache.epoch["text"]!
    sourceModel = p.model
    resize?()
    if word, let d = cache.get("text", key, p),
      let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
      let value = obj["result"],
      let parsed = try? JSONDecoder().decode(
        Explanation.self, from: JSONSerialization.data(withJSONObject: value)
      ).validated(mode)
    {
      result = parsed
      cached = true
      resize?()
      return
    }
    busy = true
    let token = generation
    work = Task { [self] in
      do {
        let raw = try await client.chat(
          p, selection: source, mode: mode, explanation: nil, history: [], question: nil
        ) { [weak self] fragment in
          guard let self, self.generation == token else { return }
          self.preview = PartialResult.read(fragment, mode: mode)
          self.resize?()
        }
        guard generation == token else { return }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(
          of: #"^\x60{3}(?:json)?\s*|\s*\x60{3}$"#, with: "", options: .regularExpression)
        let data = Data(clean.utf8)
        result = try JSONDecoder().decode(Explanation.self, from: data).validated(mode)
        if word {
          let payload = try JSONSerialization.data(withJSONObject: [
            "model": p.model, "result": try JSONSerialization.jsonObject(with: data),
          ])
          try? cache.put("text", key, source, payload, epoch, p)
        }
      } catch { if generation == token { failure = error.localizedDescription } }
      if generation == token {
        busy = false
        resize?()
      }
    }
  }
  func ask() {
    let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let result, !busy, !q.isEmpty, q.utf16.count <= 1500 else { return }
    let history = turns
    let token = generation
    let p = prefs
    turns.append(Turn(question: q, answer: ""))
    question = ""
    failure = ""
    busy = true
    resize?()
    work = Task { [self] in
      do {
        let answer = try await client.chat(
          p, selection: selected, mode: result.mode, explanation: result, history: history,
          question: q
        ) { [weak self] value in
          guard let self, self.generation == token, let last = self.turns.indices.last else {
            return
          }
          self.turns[last].answer = value
          self.resize?()
        }
        guard generation == token else { return }
        turns[turns.count - 1].answer = answer
      } catch {
        if generation == token {
          turns = history
          question = q
          failure = error.localizedDescription
        }
      }
      if generation == token {
        busy = false
        resize?()
      }
    }
  }
  func refreshModels() async {
    let address = prefs.ollamaUrl
    do {
      let list = try await client.models(address)
      guard address == prefs.ollamaUrl else { return }
      models = list
      connection = t("Connected", "已连接")
    } catch {
      if address == prefs.ollamaUrl {
        models = []
        connection = error.localizedDescription
      }
    }
  }
  func refreshCache() {
    for kind in ["text", "audio"] {
      try? cache.prune(kind, prefs)
      rows[kind] = cache.rows(kind)
    }
  }
}
