import Foundation

// Ollama streams an unfinished JSON object. Only display schema fields whose text
// is available; the normal decoder validates the complete result before caching.
enum PartialResult {
  static func feedback(_ text: String) -> String? {
    var parser = PrefixParser(bytes: Array(text.utf8))
    return (parser.value(depth: 0) as? [String: Any])?["explanation"] as? String
  }

  static func read(_ text: String, mode: String) -> Explanation? {
    guard let start = text.firstIndex(of: "{") else { return nil }
    var parser = PrefixParser(bytes: Array(text[start...].utf8))
    guard let row = parser.value(depth: 0) as? [String: Any] else { return nil }
    var result = Explanation(mode: mode)
    result.meaning = row["meaning"] as? String
    result.partOfSpeech = row["partOfSpeech"] as? String
    result.translation = row["translation"] as? String
    result.structure = row["structure"] as? String
    result.grammar = row["grammar"] as? String
    result.pattern = row["pattern"] as? String
    result.patternExample = row["patternExample"] as? String
    result.patternTranslation = row["patternTranslation"] as? String
    result.examples = (row["examples"] as? [[String: String]])?.compactMap {
      guard let english = $0["english"] else { return nil }
      return Example(english: english, chinese: $0["chinese"] ?? "")
    }
    result.phrases = (row["phrases"] as? [[String: String]])?.compactMap {
      guard let phrase = $0["phrase"] else { return nil }
      return Phrase(
        phrase: phrase, meaning: $0["meaning"] ?? "", explanation: $0["explanation"] ?? "")
    }
    return result
  }
}
private struct PrefixParser {
  let bytes: [UInt8]
  var i = 0
  var current: UInt8? { i < bytes.count ? bytes[i] : nil }
  mutating func whitespace() { while let c = current, [9, 10, 13, 32].contains(c) { i += 1 } }
  mutating func take(_ byte: UInt8) -> Bool {
    whitespace()
    guard current == byte else { return false }
    i += 1
    return true
  }
  mutating func string() -> String? {
    guard take(34) else { return nil }
    let start = i - 1
    while let c = current {
      if c == 34 {
        i += 1
        return try? JSONDecoder().decode(String.self, from: Data(bytes[start..<i]))
      }
      if c == 92 {
        if i + 1 >= bytes.count || (bytes[i + 1] == 117 && i + 5 >= bytes.count) { break }
        i += 2
      } else {
        i += 1
      }
    }
    var data = Data(bytes[start..<i])
    data.append(34)
    return try? JSONDecoder().decode(String.self, from: data)
  }
  mutating func value(depth: Int) -> Any? {
    guard depth < 8 else { return nil }
    whitespace()
    if current == 34 { return string() }
    if take(123) {
      var object: [String: Any] = [:]
      repeat {
        guard let key = string(), take(58), let child = value(depth: depth + 1) else { break }
        object[key] = child
      } while take(44)
      _ = take(125)
      return object
    }
    if take(91) {
      var array: [Any] = []
      repeat {
        guard let child = value(depth: depth + 1) else { break }
        array.append(child)
      } while take(44)
      _ = take(93)
      return array
    }
    return nil
  }
}
