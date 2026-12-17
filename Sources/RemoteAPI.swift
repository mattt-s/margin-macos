import Foundation
import Security

/// A hosted chat API reached with an API key. Presets only fill the base URL and
/// protocol; every provider speaks either the OpenAI Chat Completions or the
/// Anthropic Messages wire format.
struct RemoteProvider: Identifiable, Hashable {
  let id: String
  let en: String
  let zh: String
  let anthropic: Bool
  let base: String

  static let all = [
    RemoteProvider(id: "openai", en: "OpenAI", zh: "OpenAI", anthropic: false,
                   base: "https://api.openai.com/v1"),
    RemoteProvider(id: "anthropic", en: "Claude (Anthropic)", zh: "Claude（Anthropic）", anthropic: true,
                   base: "https://api.anthropic.com/v1"),
    RemoteProvider(id: "gemini", en: "Google Gemini", zh: "Google Gemini", anthropic: false,
                   base: "https://generativelanguage.googleapis.com/v1beta/openai"),
    RemoteProvider(id: "qwen", en: "Qwen (Alibaba Cloud Model Studio)", zh: "千问（阿里云百炼）", anthropic: false,
                   base: "https://dashscope.aliyuncs.com/compatible-mode/v1"),
    RemoteProvider(id: "custom-openai", en: "Other OpenAI-compatible", zh: "其他 OpenAI 兼容", anthropic: false,
                   base: ""),
    RemoteProvider(id: "custom-anthropic", en: "Other Anthropic-compatible", zh: "其他 Anthropic 兼容",
                   anthropic: true, base: ""),
  ]
  static func named(_ id: String?) -> RemoteProvider { all.first { $0.id == id } ?? all[0] }
}

/// API keys live in the login keychain, one item per base URL, so a key is only
/// ever sent to the address it was saved for.
enum APIKeychain {
  static var service: String { (Bundle.main.bundleIdentifier ?? "local.margin.App") + ".remote-api" }

  private static func query(_ account: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
     kSecAttrAccount as String: account]
  }

  static func read(_ account: String) -> String? {
    guard !account.isEmpty else { return nil }
    var q = query(account)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  static func save(_ key: String, for account: String) throws {
    let data = Data(key.utf8)
    var status = SecItemUpdate(query(account) as CFDictionary,
                               [kSecValueData as String: data] as CFDictionary)
    if status == errSecItemNotFound {
      var q = query(account)
      q[kSecValueData as String] = data
      q[kSecAttrLabel as String] = "Margin API key"
      q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
      status = SecItemAdd(q as CFDictionary, nil)
    }
    guard status == errSecSuccess else {
      throw MarginError("无法保存到钥匙串（\(status)）。 / Could not save to the keychain (\(status)).")
    }
  }

  static func delete(_ account: String) {
    SecItemDelete(query(account) as CFDictionary)
  }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}

struct RemoteMessage {
  let role: String
  let content: String
}

final class RemoteAPI {
  private let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.httpShouldSetCookies = false
    c.urlCredentialStorage = nil
    c.urlCache = nil
    c.timeoutIntervalForResource = 300
    return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
  }()

  /// HTTPS for any host; plain HTTP only on this Mac (LM Studio, vLLM and similar).
  static func address(_ raw: String) throws -> String {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    while text.hasSuffix("/") { text.removeLast() }
    guard let c = URLComponents(string: text), let scheme = c.scheme?.lowercased(),
      let host = c.host?.lowercased(), !host.isEmpty, c.user == nil, c.password == nil,
      c.query == nil, c.fragment == nil, c.port.map({ (1...65535).contains($0) }) ?? true,
      scheme == "https" || (scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(host))
    else {
      throw MarginError(
        "请使用 HTTPS 地址，例如 https://api.openai.com/v1；仅本机服务可用 HTTP。 / Use an HTTPS base URL such as https://api.openai.com/v1. Plain HTTP is allowed only for this Mac.")
    }
    let shownHost = host.contains(":") ? "[\(host)]" : host
    return scheme + "://" + shownHost + (c.port.map { ":\($0)" } ?? "") + c.percentEncodedPath
  }

  private func request(_ base: String, _ path: String, key: String, anthropic: Bool,
                       body: [String: Any]? = nil) throws -> URLRequest {
    guard let url = URL(string: try Self.address(base) + path) else {
      throw MarginError("Invalid API address.")
    }
    var r = URLRequest(url: url)
    r.timeoutInterval = body == nil ? 20 : 180
    if anthropic {
      r.setValue(key, forHTTPHeaderField: "x-api-key")
      r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    } else {
      r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
    }
    if let body {
      r.httpMethod = "POST"
      r.setValue("application/json", forHTTPHeaderField: "Content-Type")
      r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
      r.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    return r
  }

  /// Turns an error response into a short message without echoing request headers.
  static func failure(_ status: Int, _ data: Data) -> MarginError {
    let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    let nested = row?["error"] as? [String: Any]
    var detail = (nested?["message"] as? String) ?? (row?["error"] as? String)
      ?? (row?["message"] as? String) ?? ""
    if detail.count > 300 { detail = String(detail.prefix(300)) + "…" }
    let hint: String
    switch status {
    case 401, 403: hint = "API Key 无效或无权访问。 / The API key was rejected."
    case 404: hint = "地址或模型不存在。 / Address or model not found."
    case 429: hint = "请求过多或额度不足。 / Rate limited or out of quota."
    default: hint = "远程 API 错误。 / Remote API error."
    }
    return MarginError("HTTP \(status) · \(hint)" + (detail.isEmpty ? "" : "\n" + detail))
  }

  private func collect(_ bytes: URLSession.AsyncBytes) async -> Data {
    var data = Data()
    do {
      for try await byte in bytes {
        data.append(byte)
        if data.count > 65536 { break }
      }
    } catch {}
    return data
  }

  func models(base: String, key: String, anthropic: Bool) async throws -> [ModelChoice] {
    guard !key.isEmpty else { throw MarginError("请先填写 API Key。 / Enter an API key first.") }
    var names: [String: String] = [:]
    var after: String?
    for _ in 0..<5 {
      var path = "/models"
      if anthropic {
        path += "?limit=1000" + (after.map { "&after_id=" + ($0.addingPercentEncoding(
          withAllowedCharacters: .urlQueryAllowed) ?? "") } ?? "")
      }
      let (data, response) = try await session.data(
        for: request(base, path, key: key, anthropic: anthropic))
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard (200..<300).contains(status) else { throw Self.failure(status, data) }
      guard let row = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let list = (row["data"] ?? row["models"]) as? [[String: Any]]
      else { throw MarginError("Invalid model list.") }
      for item in list {
        guard let id = (item["id"] ?? item["name"]) as? String, Self.chatModel(id) else { continue }
        names[id] = item["display_name"] as? String ?? ""
      }
      guard anthropic, row["has_more"] as? Bool == true, let last = row["last_id"] as? String
      else { break }
      after = last
    }
    return names.map { ModelChoice(name: $0.key, parameters: $0.value) }.sorted { $0.name < $1.name }
  }

  /// Provider-specific switches for reasoning. Learning lookups are short, so thinking is
  /// off by default; models that cannot turn it off reject the switch and are retried without it.
  static func thinkingOptions(base: String, anthropic: Bool, thinking: Bool) -> [String: Any] {
    let host = URL(string: (try? address(base)) ?? "")?.host ?? ""
    if anthropic {
      return thinking ? ["thinking": ["type": "enabled", "budget_tokens": 2048]] : [:]
    }
    if host.hasSuffix("dashscope.aliyuncs.com") || host.hasSuffix("dashscope-intl.aliyuncs.com")
      || host.hasSuffix("dashscope-us.aliyuncs.com") {
      return ["enable_thinking": thinking]
    }
    if !thinking, host == "api.openai.com" || host == "generativelanguage.googleapis.com" {
      return ["reasoning_effort": "none"]
    }
    return [:]
  }

  /// Case-insensitive fuzzy filter: substring matches first, then names that contain the
  /// query's letters in order, ignoring separators such as - . : / and spaces.
  static func filter(_ models: [ModelChoice], _ query: String) -> [ModelChoice] {
    func squash(_ s: String) -> [Character] {
      Array(s.lowercased().filter { $0.isLetter || $0.isNumber })
    }
    let q = squash(query)
    guard !q.isEmpty else { return models }
    func subsequence(_ name: [Character]) -> Bool {
      var i = 0
      for c in name where i < q.count && c == q[i] { i += 1 }
      return i == q.count
    }
    let contains = models.filter {
      let name = squash($0.name + " " + $0.parameters)
      return String(name).contains(String(q))
    }
    let loose = models.filter {
      !contains.contains($0) && subsequence(squash($0.name + " " + $0.parameters))
    }
    return contains + loose
  }

  /// Hides models that cannot answer chat requests, such as embeddings or speech.
  static func chatModel(_ id: String) -> Bool {
    let lower = id.lowercased()
    return !["embed", "tts", "whisper", "dall-e", "moderation", "transcribe", "realtime", "-image",
             "imagen", "veo", "-audio", "rerank", "aqa"].contains { lower.contains($0) }
  }

  /// Merges consecutive turns with the same role; Anthropic requires alternation.
  static func alternating(_ messages: [RemoteMessage]) -> [RemoteMessage] {
    var result: [RemoteMessage] = []
    for m in messages {
      if let last = result.last, last.role == m.role {
        result[result.count - 1] = RemoteMessage(role: m.role, content: last.content + "\n\n" + m.content)
      } else { result.append(m) }
    }
    return result
  }

  /// Streams one chat reply. `json` asks for a JSON object where the protocol allows it,
  /// and trims any prose or code fence around the object before returning.
  func chat(base: String, key: String, anthropic: Bool, model: String, system: String,
            messages: [RemoteMessage], json: Bool, maxTokens: Int, temperature: Double?,
            thinking: Bool = false, limit: Int, progress: @escaping @MainActor (String) -> Void) async throws -> String {
    guard !key.isEmpty else {
      throw MarginError("请在设置中填写 API Key。 / Enter an API key in Settings.")
    }
    let turns = Self.alternating(messages)
    var body: [String: Any] = ["model": model, "stream": true]
    let openAIHost = (try? Self.address(base))?.hasPrefix("https://api.openai.com") == true
    if anthropic {
      body["system"] = system
      body["messages"] = turns.map { ["role": $0.role, "content": $0.content] }
      body["max_tokens"] = maxTokens
    } else {
      body["messages"] = [["role": "system", "content": system]]
        + turns.map { ["role": $0.role, "content": $0.content] }
      // OpenAI reasoning models reject max_tokens; other compatible services expect it.
      body[openAIHost ? "max_completion_tokens" : "max_tokens"] = maxTokens
      if json { body["response_format"] = ["type": "json_object"] }
    }
    let reasoning = Self.thinkingOptions(base: base, anthropic: anthropic, thinking: thinking)
    body.merge(reasoning) { $1 }
    // Anthropic extended thinking does not accept a custom temperature.
    if let temperature, reasoning["thinking"] == nil { body["temperature"] = temperature }
    let path = anthropic ? "/messages" : "/chat/completions"
    var (bytes, response) = try await session.bytes(
      for: request(base, path, key: key, anthropic: anthropic, body: body))
    var status = (response as? HTTPURLResponse)?.statusCode ?? 0
    let optional = ["temperature", "response_format", "reasoning_effort", "enable_thinking", "thinking"]
    if status == 400, optional.contains(where: { body[$0] != nil }) {
      // Some models reject sampling, JSON-mode or reasoning switches; retry once with the core request.
      for name in optional { body[name] = nil }
      (bytes, response) = try await session.bytes(
        for: request(base, path, key: key, anthropic: anthropic, body: body))
      status = (response as? HTTPURLResponse)?.statusCode ?? 0
    }
    guard (200..<300).contains(status) else { throw Self.failure(status, await collect(bytes)) }

    var output = ""
    var finished = false
    var last = Date.distantPast
    for try await line in bytes.lines {
      try Task.checkCancellation()
      guard line.hasPrefix("data:") else { continue }
      let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
      if payload == "[DONE]" { finished = true; break }
      guard let row = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any]
      else { continue }
      if let error = row["error"] {
        let message = (error as? [String: Any])?["message"] as? String ?? "\(error)"
        throw MarginError(message)
      }
      var stop: String?
      if anthropic {
        switch row["type"] as? String {
        case "content_block_delta":
          let delta = row["delta"] as? [String: Any]
          if delta?["type"] as? String == "text_delta" { output += delta?["text"] as? String ?? "" }
        case "message_delta":
          stop = (row["delta"] as? [String: Any])?["stop_reason"] as? String
        case "message_stop": finished = true
        default: break
        }
      } else if let choice = (row["choices"] as? [[String: Any]])?.first {
        output += (choice["delta"] as? [String: Any])?["content"] as? String ?? ""
        stop = choice["finish_reason"] as? String
        if stop != nil { finished = true }
      }
      if stop == "length" || stop == "max_tokens" {
        throw MarginError("模型达到输出上限。 / The model reached its output limit.")
      }
      guard output.utf16.count <= limit else { throw MarginError("Response too long.") }
      if Date().timeIntervalSince(last) > 0.06 {
        await progress(json ? Self.jsonPrefix(output) : output)
        last = Date()
      }
      if finished && anthropic { break }
    }
    guard finished, !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw MarginError("模型未完成回答，请重试。 / The model stopped before finishing.")
    }
    await progress(json ? Self.jsonPrefix(output) : output)
    return json ? Self.jsonObject(output) : output
  }

  /// The streamed text from the first brace, so previews ignore a leading code fence.
  static func jsonPrefix(_ text: String) -> String {
    text.firstIndex(of: "{").map { String(text[$0...]) } ?? ""
  }

  static func jsonObject(_ text: String) -> String {
    guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end
    else { return text }
    return String(text[start...end])
  }
}
