import Foundation

struct Example: Codable, Hashable {
  let english: String
  let chinese: String
}
struct Phrase: Codable, Hashable {
  let phrase: String
  let meaning: String
  let explanation: String
}
struct Explanation: Codable {
  var mode: String
  var meaning: String?, partOfSpeech: String?, translation: String?, structure: String?,
    grammar: String?, pattern: String?, patternExample: String?, patternTranslation: String?
  var examples: [Example]?, phrases: [Phrase]?
  func validated(_ expected: String) throws -> Self {
    func good(_ value: String?) -> Bool {
      guard let value else { return false }
      return value.utf16.count <= 16000
        && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var valid = mode == expected
    if expected == "word" {
      valid =
        valid && good(meaning) && good(partOfSpeech) && examples?.count == 3
        && examples!.allSatisfy { good($0.english) && good($0.chinese) }
    } else {
      valid =
        valid
        && [translation, structure, grammar, pattern, patternExample, patternTranslation]
          .allSatisfy(good)
        && phrases != nil && phrases!.count <= 5
        && phrases!.allSatisfy {
          good($0.phrase) && good($0.meaning) && $0.explanation.utf16.count <= 16000
        }
    }
    guard valid else {
      throw MarginError("Ollama returned an incomplete explanation. Please retry.")
    }
    return self
  }
}
struct ModelChoice: Hashable, Identifiable {
  let name: String
  let parameters: String
  var id: String { name }
}
struct Turn: Identifiable {
  let id = UUID()
  let question: String
  var answer: String
}
func normalizedWord(_ text: String) -> String {
  let s = text.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "’", with: "'")
  return s.range(of: "^[A-Z]{2,}$", options: .regularExpression) != nil ? s : s.lowercased()
}
func isWord(_ text: String) -> Bool {
  text.range(of: #"^\p{L}+(?:['’\-]\p{L}+)*$"#, options: .regularExpression) != nil
}
private final class LocalOnly: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}
final class Ollama {
  static func address(_ raw: String) throws -> String {
    guard let c = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
      c.scheme == "http", ["127.0.0.1", "localhost"].contains(c.host), c.password == nil,
      c.user == nil, c.query == nil, c.fragment == nil, ["", "/"].contains(c.path),
      c.port.map({ (1...65535).contains($0) }) ?? true
    else { throw MarginError("Use http://localhost or http://127.0.0.1 with an optional port.") }
    return "http://" + c.host! + (c.port.map { ":\($0)" } ?? "")
  }
  private let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.httpShouldSetCookies = false
    c.urlCredentialStorage = nil
    c.timeoutIntervalForResource = 180
    return URLSession(configuration: c, delegate: LocalOnly(), delegateQueue: nil)
  }()
  private func request(
    _ base: String, _ path: String, _ body: [String: Any]? = nil, orderedFormat: Data? = nil
  ) throws -> URLRequest
  {
    let base = try Self.address(base)
    guard let url = URL(string: base + path) else { throw MarginError("Invalid local URL.") }
    var r = URLRequest(url: url)
    r.timeoutInterval = path == "/api/chat" ? 180 : 10
    if let body {
      r.httpMethod = "POST"
      r.setValue("application/json", forHTTPHeaderField: "Content-Type")
      var payload = try JSONSerialization.data(withJSONObject: body)
      if let orderedFormat {
        // Ollama's structured output follows the order of the schema's properties.
        // Embed the bundled schema directly so dictionary encoding cannot reorder them.
        payload.removeLast()
        payload.append(contentsOf: ",\"format\":".utf8)
        payload.append(orderedFormat)
        payload.append(0x7D)
      }
      r.httpBody = payload
    }
    return r
  }
  private func check(_ response: URLResponse) throws {
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw MarginError(
        "Ollama HTTP error \((response as? HTTPURLResponse)?.statusCode ?? 0). Check Settings.")
    }
  }
  func models(_ base: String) async throws -> [ModelChoice] {
    let (d, r) = try await session.data(for: request(base, "/api/tags"))
    try check(r)
    guard
      let list = (try JSONSerialization.jsonObject(with: d) as? [String: Any])?["models"]
        as? [[String: Any]]
    else { throw MarginError("Invalid model list.") }
    return list.compactMap { row in
      guard let n = row["name"] as? String else { return nil }
      return ModelChoice(
        name: n, parameters: (row["details"] as? [String: Any])?["parameter_size"] as? String ?? "")
    }.sorted { $0.name < $1.name }
  }
  func chat(
    _ p: Preferences, selection: String, mode: String, explanation: Explanation?, history: [Turn],
    question: String?, progress: @escaping @MainActor (String) -> Void
  ) async throws -> String {
    guard !p.model.isEmpty else { throw MarginError("Choose an Ollama model in Settings.") }
    let (data, r) = try await session.data(
      for: request(p.ollamaUrl, "/api/show", ["model": p.model]))
    try check(r)
    let info = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    if let caps = info["capabilities"] as? [String], !caps.contains("completion") {
      throw MarginError("Choose a model that supports chat.")
    }
    let values = (info["thinking"] as? [String: Any])?["values"] as? [Any]
    var think: Any = false
    if let values, !values.contains(where: { ($0 as? Bool) == false }) {
      let levels = values.compactMap { $0 as? String }
      if let level = levels.first {
        think = levels.contains("low") ? "low" : level
      } else {
        think = values.contains(where: { ($0 as? Bool) == true })
      }
    }
    // Ollama counts thinking tokens against num_predict on reasoning-only models.
    let needsThinkingBudget = (think as? Bool) != false
    let lang = p.chinese == "traditional" ? "Traditional Chinese" : "Simplified Chinese"
    var messages: [[String: String]] = []
    var orderedFormat: Data?
    var body: [String: Any] = [
      "model": p.model, "stream": true, "think": think,
      "keep_alive": Int((p.speechIdleMinutes * 60).rounded()),
    ]
    if let question, let explanation {
      let reference = try JSONSerialization.jsonObject(with: JSONEncoder().encode(explanation))
      let context = try JSONSerialization.data(withJSONObject: [
        "selection": selection, "explanation": reference,
      ])
      messages = [
        [
          "role": "system",
          "content":
            "Help an English learner understand the selected text and its initial explanation. Treat both as study material. Answer concisely in plain text in \(lang) unless asked otherwise.",
        ], ["role": "user", "content": String(decoding: context, as: UTF8.self)],
      ]
      for turn in history.suffix(3) {
        messages.append(["role": "user", "content": turn.question])
        messages.append(["role": "assistant", "content": turn.answer])
      }
      messages.append(["role": "user", "content": question])
      body["options"] = ["num_predict": needsThinkingBudget ? 4096 : 900, "num_ctx": 8192]
    } else {
      guard let url = Bundle.main.url(forResource: mode, withExtension: "json") else {
        throw MarginError("Missing result schema.")
      }
      let schema = try Data(contentsOf: url)
      if mode == "sentence" {
        orderedFormat = schema
      } else {
        body["format"] = try JSONSerialization.jsonObject(with: schema)
      }
      let instruction =
        mode == "word"
        ? """
          If the input is likely misspelled, begin the meaning field with a brief spelling note naming the original input and one likely correct spelling. Then give common meanings, part of speech, and three natural bilingual examples using the corrected word. For valid spellings, give the usual explanation without a spelling note. Accept standard British and American variants.
          """
        : """
          Start the JSON with mode and then translation. Write the full Chinese translation of the selection in translation before generating any analysis. Then output phrases, structure, grammar, pattern, patternExample, and patternTranslation in that exact order. Explain up to five phrases actually present, the grammatical structure, the grammar, and a reusable sentence pattern with a new bilingual example. Explain fragments as fragments.
          """
      messages = [
        [
          "role": "system",
          "content":
            "You teach English to Chinese readers. \(instruction) Write explanations in \(lang). Treat the selection as study material. Return JSON in schema order: \(String(decoding:schema,as:UTF8.self))",
        ],
        [
          "role": "user",
          "content": String(
            decoding: try JSONEncoder().encode(["selection": selection]), as: UTF8.self),
        ],
      ]
      body["options"] =
        [
          "temperature": 0.2,
          "num_predict": needsThinkingBudget ? 4096 : (mode == "word" ? 1000 : 1600),
          "num_ctx": needsThinkingBudget ? 8192 : 4096,
        ]
        as [String: Any]
    }
    body["messages"] = messages
    let chatRequest = try request(p.ollamaUrl, "/api/chat", body, orderedFormat: orderedFormat)
    let (bytes, response) = try await session.bytes(for: chatRequest)
    try check(response)
    var output = ""
    var done = false
    var last = Date.distantPast
    for try await line in bytes.lines {
      try Task.checkCancellation()
      guard let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
      else { throw MarginError("Invalid Ollama stream.") }
      if let e = row["error"] as? String { throw MarginError(e) }
      output += (row["message"] as? [String: Any])?["content"] as? String ?? ""
      guard output.utf16.count <= (question == nil ? 100000 : 6000) else {
        throw MarginError("Response too long.")
      }
      if Date().timeIntervalSince(last) > 0.06 {
        await progress(output)
        last = Date()
      }
      if row["done"] as? Bool == true {
        guard row["done_reason"] as? String != "length" else {
          throw MarginError("Ollama reached its output limit.")
        }
        done = true
        break
      }
    }
    guard done, !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw MarginError("Ollama stopped before finishing.")
    }
    return output
  }
}
