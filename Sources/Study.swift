import SwiftUI
import Combine
import NaturalLanguage

enum StudyStyle: String, Codable, CaseIterable {
  case ielts = "IELTS", four = "CET-4", six = "CET-6"

  var instruction: String {
    switch self {
    case .ielts: return "IELTS Academic Task 2: nuanced argument, evidence and concessions."
    case .four: return "CET-4: accessible college life topic, short sentences and simple transitions."
    case .six: return "CET-6: social issues, precise vocabulary and complex cause-effect sentences."
    }
  }
}

struct StudyEntry: Codable, Identifiable, Equatable {
  var id = UUID()
  var term: String
  var examples: [String] = []
}

struct StudyLine {
  struct Piece {
    let text: String
    let word: Bool
    var marked = false
    let lemma: String?
    let normalized: String

    func dictationAnswer(_ input: String) -> String {
      var letters = input.filter { $0.isLetter || $0.isNumber }[...]
      var answer = ""
      for character in text {
        // Keep trailing punctuation in the guide so backspace always removes a letter.
        guard !letters.isEmpty else { break }
        if character.isLetter || character.isNumber {
          answer.append(letters.removeFirst())
        } else {
          answer.append(character)
        }
      }
      return answer
    }

    func matches(_ other: Piece) -> Bool {
      if normalized == other.normalized { return true }
      guard word, other.word else { return false }
      return lemma == other.normalized || other.lemma == normalized
        || (lemma != nil && lemma == other.lemma)
    }
  }
  let pieces: [Piece]
  let matched: Set<String>

  private static let tokens = try! NSRegularExpression(
    pattern: #"[\p{L}\p{N}]+(?:['’\-][\p{L}\p{N}]+)*|[^\p{L}\p{N}]+"#)
  private final class Tokens {
    let pieces: [Piece]
    init(_ pieces: [Piece]) { self.pieces = pieces }
  }
  // Reuse contextual English tags across rendering and per-keystroke dictation updates.
  private static let cache: NSCache<NSString, Tokens> = {
    let value = NSCache<NSString, Tokens>()
    value.countLimit = 512
    return value
  }()

  private static func split(_ text: String) -> [Piece] {
    if let cached = cache.object(forKey: text as NSString) { return cached.pieces }
    let tagger = NLTagger(tagSchemes: [.lemma])
    tagger.string = text
    let full = text.startIndex..<text.endIndex
    tagger.setLanguage(.english, range: full)
    var lemmas: [NSRange: String] = [:]
    tagger.enumerateTags(in: full, unit: .word, scheme: .lemma, options: [.omitWhitespace, .omitPunctuation]) {
      tag, range in
      if let tag { lemmas[NSRange(range, in: text)] = key(tag.rawValue) }
      return true
    }
    let source = text as NSString
    let pieces = tokens.matches(in: text, range: NSRange(location: 0, length: source.length)).map {
      let value = source.substring(with: $0.range)
      return Piece(text: value, word: value.first!.isLetter || value.first!.isNumber,
                   lemma: lemmas[$0.range], normalized: key(value))
    }
    cache.setObject(Tokens(pieces), forKey: text as NSString)
    return pieces
  }
  static func key(_ value: String) -> String {
    value.lowercased().replacingOccurrences(of: "’", with: "'")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  init(_ text: String, terms: [String]) {
    var parts = Self.split(text)
    var matches = Set<String>()
    for term in terms {
      let target = Self.split(term)
      guard !target.isEmpty, target.count <= parts.count else { continue }
      for start in 0...(parts.count - target.count) {
        let range = start..<(start + target.count)
        if parts[range].elementsEqual(target, by: { $0.matches($1) }) {
          matches.insert(term)
          for index in range { parts[index].marked = true }
        }
      }
    }
    pieces = parts
    matched = matches
  }

  func blanks(targetsOnly: Bool) -> [Int] {
    pieces.indices.filter { pieces[$0].word && (!targetsOnly || pieces[$0].marked) }
  }
}

struct Passage: Codable {
  struct Expression: Codable {
    let quote, pattern, usage, example: String
    var translation: String?
  }
  let title: String
  let sentences: [String]
  var expressions: [Expression] = []
  var paragraphStarts: [Int]?

  var displayTitle: String {
    title.replacingOccurrences(of: #"(?i)^title\s*:\s*"#, with: "", options: .regularExpression)
  }

  func separator(before index: Int) -> String {
    if index == 0 { return "" }
    return paragraphStarts?.contains(index) == true ? "\n\n" : " "
  }

  static func plainText(_ text: String) -> String {
    guard text.contains("*") || text.contains("_") else { return text }
    return text.replacingOccurrences(
      of: #"(?<![\p{L}\p{N}*_])(\*{1,3}|_{1,3})(?=\S)(.+?)(?<=\S)\1(?![\p{L}\p{N}*_])"#,
      with: "$2", options: .regularExpression)
  }

  static func generated(from text: String) throws -> Passage {
    var raw = text.split(whereSeparator: \.isNewline).map {
      String($0).trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
    var heading: String?
    let label = #"^[#*\s]*(?:title|标题)\s*[:：]\s*"#
    if let first = raw.first {
      if first.range(of: label, options: [.regularExpression, .caseInsensitive]) != nil {
        // Requested format: "Title: ..." on its own line.
        let value = first.replacingOccurrences(of: label, with: "", options: [.regularExpression, .caseInsensitive])
        heading = plainText(value).trimmingCharacters(in: CharacterSet(charactersIn: "#*_ "))
        raw.removeFirst()
      } else if let bold = first.range(of: #"^#*\s*\*\*([^*]{1,120})\*\*\s*"#, options: .regularExpression),
                bold.upperBound < first.endIndex {
        // A bold heading followed by the passage on the same line.
        heading = String(first[bold]).trimmingCharacters(in: CharacterSet(charactersIn: "#* "))
        raw[0] = String(first[bold.upperBound...])
      }
    }
    var lines = raw.map { plainText($0).trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { $0.range(of: #"^(?:passage|text|正文)\s*[:：]?$"#,
                         options: [.regularExpression, .caseInsensitive]) == nil }
    if heading == nil, lines.count > 1, lines[0].count <= 120,
       lines[0].range(of: #"[.!?]\s"#, options: .regularExpression) == nil, !lines[0].hasSuffix(".") {
      heading = lines.removeFirst().trimmingCharacters(in: CharacterSet(charactersIn: "#* "))
    }
    lines = lines.map {
      $0.replacingOccurrences(of: #"^(?:passage|text|正文)\s*[:：]\s*"#, with: "",
                              options: [.regularExpression, .caseInsensitive])
    }.filter { !$0.isEmpty }
    let title = heading.flatMap { $0.isEmpty ? nil : $0 } ?? "Daily Reading"
    guard !lines.isEmpty else { throw MarginError("正文为空。 / Missing passage.") }
    let tokenizer = NLTokenizer(unit: .sentence)
    tokenizer.setLanguage(.english)
    var sentences: [String] = []
    var starts: [Int] = []
    for line in lines {
      tokenizer.string = line
      let ranges = tokenizer.tokens(for: line.startIndex..<line.endIndex)
      if !sentences.isEmpty && ranges.count > 1 { starts.append(sentences.count) }
      sentences += ranges.map { line[$0].trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    let passage = Passage(title: title, sentences: sentences, paragraphStarts: starts)
    try passage.validate()
    return passage
  }

  mutating func addExpressions(from data: Data) throws {
    struct Response: Decodable {
      struct Reference: Decodable {
        let sentenceNumber: Int
        let pattern, usage, example: String
        var translation: String?
      }
      let expressions: [Reference]
    }
    let result = try JSONDecoder().decode(Response.self, from: data)
    guard !result.expressions.isEmpty else { throw MarginError("未生成句式。 / Missing expressions.") }
    // The prompt asks for at most 10; keep the most useful ones if a model returns more.
    expressions = try result.expressions.prefix(10).map { item in
      guard item.sentenceNumber > 0, item.sentenceNumber <= sentences.count else {
        throw MarginError("句式引用超出原文范围。 / Invalid sentence reference.")
      }
      return Expression(quote: sentences[item.sentenceNumber - 1], pattern: item.pattern,
                        usage: item.usage, example: item.example, translation: item.translation)
    }
    try validate()
  }

  func validate() throws {
    func filled(_ value: String) -> Bool {
      !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    guard filled(title), !sentences.isEmpty,
      sentences.allSatisfy({ $0.utf16.count <= 1000 && $0.rangeOfCharacter(from: .newlines) == nil
        && $0.range(of: "[A-Za-z]", options: .regularExpression) != nil }),
      expressions.allSatisfy({ item in
        [item.quote, item.pattern, item.usage, item.example].allSatisfy(filled)
          && sentences.contains(where: { $0.localizedCaseInsensitiveContains(item.quote) })
      })
    else { throw MarginError("短文或句式不完整，请重试。 / Incomplete passage or expressions. Retry.") }
  }

  func missingTerms(_ terms: [String]) -> [String] {
    let covered = sentences.reduce(into: Set<String>()) {
      $0.formUnion(StudyLine($1, terms: terms).matched)
    }
    return terms.filter { !covered.contains($0) }
  }
}

struct StudyDay: Codable {
  let date: String
  var style = StudyStyle.ielts
  var entries: [StudyEntry] = []
  var passage: Passage?
  var sourceTerms: [String] = []
  var sourceStyle: StudyStyle?
  var answers: [String: String] = [:]
  var explanations: [String: String]?
  var terms: [String] { entries.map(\.term) }
  var stale: Bool { passage != nil && (terms != sourceTerms || style != sourceStyle) }

  mutating func cleanPassage() {
    guard let old = passage else { return }
    let sentences = old.sentences.map(Passage.plainText)
    guard sentences != old.sentences else { return }
    // Removing emphasis at the start of a sentence can shift dictation piece indices.
    let previous = answers
    for i in sentences.indices where sentences[i] != old.sentences[i] {
      let before = StudyLine(old.sentences[i], terms: []).blanks(targetsOnly: false)
      let after = StudyLine(sentences[i], terms: []).blanks(targetsOnly: false)
      guard before != after else { continue }
      for mode in ["all", "terms"] {
        let prefix = "\(mode)-\(i)-"
        for piece in before { answers.removeValue(forKey: prefix + String(piece)) }
        for (from, to) in zip(before, after) {
          answers[prefix + String(to)] = previous[prefix + String(from)]
        }
      }
    }
    let expressions = old.expressions.map {
      Passage.Expression(quote: Passage.plainText($0.quote), pattern: $0.pattern, usage: $0.usage, example: $0.example, translation: $0.translation)
    }
    passage = Passage(title: old.title, sentences: sentences, expressions: expressions, paragraphStarts: old.paragraphStarts)
  }

  var html: String {
    func escape(_ text: String) -> String {
      text.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    var result = """
      <!doctype html><meta charset="utf-8"><title>Margin · \(date)</title>
      <style>body{max-width:760px;margin:4em auto;padding:0 20px;font:17px/1.7 system-ui}
      table{border-collapse:collapse;width:100%}td,th{padding:10px;text-align:left;border:1px solid #ccc}
      mark{background:#ffe68a}article{font:21px/1.8 Georgia}</style>
      <h1>\(date) · \(style.rawValue)</h1><table><tr><th>Word / Phrase</th><th>Examples</th></tr>
      """
    for row in entries {
      result += "<tr><td>\(escape(row.term))</td><td>\(row.examples.map(escape).joined(separator: "<br>"))</td></tr>"
    }
    result += "</table>"
    if let passage {
      result += "<h2>\(escape(passage.displayTitle)) · \((sourceStyle ?? style).rawValue)</h2><article>"
      for (index, sentence) in passage.sentences.enumerated() {
        if passage.separator(before: index) == "\n\n" { result += "<br><br>" }
        for part in StudyLine(sentence, terms: sourceTerms).pieces {
          let text = escape(part.text)
          result += part.marked ? "<mark>\(text)</mark>" : text
        }
        result += " "
      }
      result += "</article>"
      for item in passage.expressions {
        result += "<h3>\(escape(item.pattern))</h3><blockquote>\(escape(item.quote))</blockquote>"
        result += "<p>\(escape(item.usage))</p><em>\(escape(item.example))</em>"
        if let translation = item.translation { result += "<p>\(escape(translation))</p>" }
      }
    }
    return result
  }
}

/// Writes study sheets on one serial queue. Background writes keep large sheets from
/// stalling scrolling; the queue order keeps a later synchronous save from being overwritten.
final class StudySheetWriter: @unchecked Sendable {
  static let shared = StudySheetWriter()
  private let queue = DispatchQueue(label: "local.margin.study-writer", qos: .utility)
  private var latest: [URL: StudyDay] = [:]

  /// Encodes and writes off the main thread. Repeated saves of one sheet collapse to the newest.
  func enqueue(_ value: StudyDay, to url: URL, failed: @escaping @Sendable (Error) -> Void) {
    queue.async { [self] in
      let pending = latest[url] == nil
      latest[url] = value
      guard pending else { return }
      queue.async { [self] in
        guard let newest = latest.removeValue(forKey: url) else { return }
        do { try JSONEncoder().encode(newest).write(to: url, options: .atomic) }
        catch { failed(error) }
      }
    }
  }

  /// Runs after every queued write, so reads, moves and synchronous saves see the newest file.
  func sync<T>(_ work: () throws -> T) rethrows -> T {
    try queue.sync {
      for (url, value) in latest {
        try? JSONEncoder().encode(value).write(to: url, options: .atomic)
      }
      latest = [:]
      return try work()
    }
  }
}

@MainActor final class StudyBook: ObservableObject {
  let writer = StudySheetWriter.shared
  let reader: Reader
  @Published private(set) var folder: URL?
  @Published private(set) var dates: [String] = []
  @Published private(set) var day: StudyDay?
  @Published var error = ""
  @Published var busy = false
  @Published var feedback = ""
  @Published private(set) var selection = ""
  private var selectionIsExample = false
  @Published var question = ""
  @Published private(set) var turns: [Turn] = []
  @Published private(set) var followUpError = ""
  var canFollowUp: Bool {
    !selectionIsExample && !selection.isEmpty && !feedback.isEmpty && error.isEmpty && (!busy || !turns.isEmpty)
  }
  struct Candidate {
    let passage: Passage
    let missing: [String]
  }
  @Published private(set) var candidate: Candidate?
  @Published private(set) var summarizing = false
  @Published private(set) var summaryError = ""
  private var summaryTask: Task<Void, Never>?
  private var work: Task<Void, Never>?
  private var folderObserver: AnyCancellable?
  /// Entries of every sheet, by date, for word search. Loaded on the first search, not at launch.
  @Published private(set) var wordIndex: [String: [StudyEntry]]?
  @Published private(set) var indexing = false
  private var indexTask: Task<Void, Never>?
  private var releaseTask: Task<Void, Never>?

  init(reader: Reader) {
    self.reader = reader
    folderObserver = reader.$dataFolder.compactMap { $0 }.sink { [weak self] url in
      self?.loadFolder(url)
    }
  }

  private func loadFolder(_ url: URL) {
    cancel()
    releaseWordIndex()
    day = nil
    dates = []
    folder = nil
    do {
      let files = try FileManager.default.contentsOfDirectory(atPath: url.path)
      folder = url
      dates = files.filter { $0.range(of: #"^\d{4}-\d{2}-\d{2}\.margin\.json$"#,
        options: .regularExpression) != nil }.map { String($0.prefix(10)) }.sorted(by: >)
      error = ""
      if let first = dates.first { open(first) }
    } catch { self.error = error.localizedDescription }
  }

  func today() { createOrOpen(Date()) }

  private static let dateFormat: DateFormatter = {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = .autoupdatingCurrent
    format.dateFormat = "yyyy-MM-dd"
    return format
  }()

  static func dateKey(_ date: Date) -> String { dateFormat.string(from: date) }

  static func parseDate(_ text: String) -> Date? {
    guard text.count == 10, let date = dateFormat.date(from: text), dateKey(date) == text else { return nil }
    return date
  }

  func matchingDates(_ prefix: String) -> [String] {
    prefix.isEmpty ? dates : dates.filter { $0.hasPrefix(prefix) }
  }

  /// Reads every sheet's entries in the background. Later saves keep the index current.
  func loadWordIndex() {
    guard wordIndex == nil, !indexing, let folder else { return }
    indexing = true
    let pending = dates
    writer.sync {}
    indexTask = Task { [weak self] in
      let loaded = await Task.detached(priority: .userInitiated) { Self.readEntries(pending, in: folder) }.value
      guard let self, !Task.isCancelled, self.folder == folder else { return }
      var index = loaded
      // The open sheet may have changed while the files were read.
      if let day = self.day { index[day.date] = day.entries }
      let known = Set(self.dates)
      self.wordIndex = index.filter { known.contains($0.key) }
      self.indexing = false
      self.indexTask = nil
    }
  }

  /// Keeps the index while the search box has text.
  func holdWordIndex() {
    releaseTask?.cancel()
    releaseTask = nil
  }

  /// Starts the release countdown from Settings › Other once the search box is cleared.
  func scheduleWordIndexRelease() {
    releaseTask?.cancel()
    releaseTask = nil
    guard wordIndex != nil || indexing else { return }
    let seconds = max(0, reader.prefs.wordIndexMinutes * 60)
    releaseTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
      guard !Task.isCancelled else { return }
      self?.releaseWordIndex()
    }
  }

  func releaseWordIndex() {
    releaseTask?.cancel()
    releaseTask = nil
    indexTask?.cancel()
    indexTask = nil
    indexing = false
    wordIndex = nil
  }

  nonisolated static func readEntries(_ dates: [String], in folder: URL) -> [String: [StudyEntry]] {
    struct Sheet: Decodable { let entries: [StudyEntry] }
    var result: [String: [StudyEntry]] = [:]
    for date in dates {
      guard let data = try? Data(contentsOf: folder.appendingPathComponent(date + ".margin.json")),
            let sheet = try? JSONDecoder().decode(Sheet.self, from: data) else { continue }
      result[date] = sheet.entries
    }
    return result
  }

  private nonisolated static let searchOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

  nonisolated static func contains(_ text: String, _ query: String) -> Bool {
    !query.isEmpty && text.range(of: query, options: searchOptions) != nil
  }

  nonisolated static func matches(_ entry: StudyEntry, _ query: String) -> Bool {
    contains(entry.term, query) || entry.examples.contains { contains($0, query) }
  }

  /// Dates whose sheets contain `query` in a word or an example, newest first. Empty until the index loads.
  func datesContaining(_ query: String) -> [String] {
    guard let wordIndex, !query.isEmpty else { return [] }
    return dates.filter { wordIndex[$0]?.contains { Self.matches($0, query) } == true }
  }

  /// `text` with every occurrence of `query` on a yellow background.
  nonisolated static func highlighted(_ text: String, _ query: String) -> AttributedString {
    guard !query.isEmpty else { return AttributedString(text) }
    var result = AttributedString()
    var rest = text.startIndex
    while rest < text.endIndex, let found = text.range(of: query, options: searchOptions, range: rest..<text.endIndex),
          !found.isEmpty {
      result.append(AttributedString(String(text[rest..<found.lowerBound])))
      var mark = AttributedString(String(text[found]))
      mark.backgroundColor = .yellow
      mark.foregroundColor = .black
      result.append(mark)
      rest = found.upperBound
    }
    result.append(AttributedString(String(text[rest...])))
    return result
  }

  func findDate(_ text: String) -> String? {
    guard Self.parseDate(text) != nil else { return reader.t("Use YYYY-MM-DD", "请输入有效日期 YYYY-MM-DD") }
    guard dates.contains(text) else { return reader.t("No sheet for this date", "当天没有学习表") }
    if day?.date != text { open(text) }
    return nil
  }

  func createOrOpen(_ selected: Date) {
    guard let folder else { return }
    let date = Self.dateKey(selected)
    if day?.date == date { return }
    if FileManager.default.fileExists(atPath: folder.appendingPathComponent(date + ".margin.json").path) {
      open(date)
    } else {
      cancel()
      save(StudyDay(date: date), creating: true)
    }
  }

  func deleteDay(_ date: String, trash: (URL) throws -> Void = {
    try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
  }) {
    guard let folder, let index = dates.firstIndex(of: date) else { return }
    let current = day?.date == date
    if current { cancel() }
    writer.sync {}
    let fm = FileManager.default
    let group = folder.appendingPathComponent("Margin " + date + " " + UUID().uuidString)
    var moved: [(URL, URL)] = []
    do {
      try fm.createDirectory(at: group, withIntermediateDirectories: false)
      do {
        for suffix in [".margin.json", ".margin.html", ".margin-audio"] {
          let source = folder.appendingPathComponent(date + suffix)
          guard fm.fileExists(atPath: source.path) else { continue }
          let target = group.appendingPathComponent(source.lastPathComponent)
          try fm.moveItem(at: source, to: target)
          moved.append((source, target))
        }
        try trash(group)
      } catch {
        for (source, target) in moved.reversed() { try fm.moveItem(at: target, to: source) }
        if try fm.contentsOfDirectory(atPath: group.path).isEmpty { try fm.removeItem(at: group) }
        throw error
      }
      dates.remove(at: index)
      wordIndex?[date] = nil
      error = ""
      if current {
        day = nil
        if !dates.isEmpty { open(dates[min(index, dates.count - 1)]) }
      }
    } catch { self.error = error.localizedDescription }
  }

  private func readDay(_ date: String, in folder: URL) throws -> StudyDay {
    let data = try writer.sync { try Data(contentsOf: folder.appendingPathComponent(date + ".margin.json")) }
    var value = try JSONDecoder().decode(StudyDay.self, from: data)
    guard value.date == date, Set(value.entries.map(\.id)).count == value.entries.count else {
      throw MarginError(reader.t("Invalid study sheet.", "学习表格式错误。"))
    }
    value.cleanPassage()
    try value.passage?.validate()
    return value
  }

  func open(_ date: String) {
    guard let folder else { return }
    do {
      let value = try readDay(date, in: folder)
      cancel()
      day = value
      error = ""
      if !dates.contains(date) { dates.append(date); dates.sort(by: >) }
    } catch { self.error = error.localizedDescription }
  }

  /// `background` writes the JSON off the main thread. Use it only for data that may be
  /// lost on a crash without harm and whose HTML export does not change.
  @discardableResult func edit(export: Bool = true, background: Bool = false,
                               _ update: (inout StudyDay) -> Void) -> Bool {
    guard var value = day else { return false }
    update(&value)
    return save(value, export: export && !background, background: background)
  }

  @discardableResult private func save(_ value: StudyDay, creating: Bool = false, export: Bool = true,
                                       select: Bool = true, background: Bool = false) -> Bool {
    guard let folder else { return false }
    do {
      let url = folder.appendingPathComponent(value.date + ".margin.json")
      if background {
        // Cached explanations only. The sheet in memory is already current.
        writer.enqueue(value, to: url) { [weak self] error in
          Task { @MainActor in self?.error = error.localizedDescription }
        }
      } else {
        let data = try JSONEncoder().encode(value)
        try writer.sync { try data.write(to: url, options: creating ? .withoutOverwriting : .atomic) }
      }
      if select { day = value }
      if wordIndex != nil { wordIndex?[value.date] = value.entries }
      error = ""
      if !dates.contains(value.date) { dates.append(value.date); dates.sort(by: >) }
      if export {
        do {
          try value.html.write(to: folder.appendingPathComponent(value.date + ".margin.html"),
                               atomically: true, encoding: .utf8)
        } catch { self.error = "HTML · " + error.localizedDescription }
      }
      return true
    } catch { self.error = error.localizedDescription; return false }
  }

  func cancel() {
    candidate = nil
    summaryTask?.cancel()
    summarizing = false
    summaryError = ""
    cancelAnalysis()
    reader.speech.stopStudy()
  }

  func cancelAnalysis() {
    work?.cancel()
    work = nil
    busy = false
    selection = ""
    feedback = ""
    question = ""
    turns = []
    followUpError = ""
  }

  func generate() {
    guard let day, !day.entries.isEmpty else { return }
    let vocabulary = day.terms.map { "“\($0)”" }.joined(separator: ", ")
    request("Use ALL of these words and phrases in the passage: \(vocabulary)", instruction: """
      Your first priority is to include every listed word and phrase in the English passage.
      Use as much space as needed to cover them all, keeping it as concise as possible.
      Write for \(day.style.rawValue) learners. Natural grammatical inflections are allowed.
      Use exactly this plain-text layout:
      Title: <a short English title>
      (blank line)
      <paragraph 1>
      (blank line)
      <paragraph 2, and so on>
      The first line must contain only "Title:" and the title; never put passage text on it.
      Do not use Markdown, headings, labels such as "Passage:", or mark vocabulary.
      """, passage: true)
  }

  func review(_ passage: Passage) {
    guard let day else { return }
    candidate = Candidate(passage: passage, missing: passage.missingTerms(day.terms))
    if candidate?.missing.isEmpty == true { acceptCandidate() }
  }

  func discardCandidate() {
    candidate = nil
    error = ""
  }

  func acceptCandidate() {
    guard let candidate else { return }
    guard edit({
      $0.sourceTerms = $0.terms
      $0.sourceStyle = $0.style
      $0.passage = candidate.passage
      $0.answers = [:]
    }) else { return }
    self.candidate = nil
    summarize()
  }

  func summarize() {
    guard let day, var passage = day.passage, !summarizing else { return }
    let prefs = reader.prefs
    let numbered = passage.sentences.enumerated().map { "\($0.offset + 1). \($0.element)" }
    let lang = prefs.chinese == "traditional" ? "Traditional Chinese (繁體中文)" : "Simplified Chinese (简体中文)"
    summaryError = ""
    summarizing = true
    summaryTask = Task {
      defer { if !Task.isCancelled { summarizing = false } }
      do {
        let output = try await reader.client.chat(prefs, selection: numbered.joined(separator: "\n"),
          mode: "expressions", explanation: nil, history: [], question: nil,
          studyInstruction: """
            \((day.sourceStyle ?? day.style).instruction) Pick at most 10 high-frequency
            expressions from the numbered sentences that IELTS candidates commonly reuse in writing, such as
            ways to state opinions, concede, contrast, show cause and effect, give examples or conclude.
            Do NOT extract one expression per sentence: skip sentences whose wording is topic-specific,
            ordinary or rarely reusable, and return fewer than 10 when fewer are truly common. Order them
            from most to least useful. For each, give the source sentenceNumber, an English pattern with
            slots, usage guidance and a fresh English example on another topic with its translation.
            Write usage and translation entirely in \(lang)
            (for example "用于引出让步……"); keep English only inside quoted words, the pattern and the example.
            """, progress: { _ in })
        try Task.checkCancellation()
        try passage.addExpressions(from: Data(output.utf8))
        edit { $0.passage = passage }
      } catch { if !Task.isCancelled { summaryError = error.localizedDescription } }
    }
  }

  var reviewDate: Date {
    if let latest = dates.first, latest != day?.date, let date = Self.parseDate(latest) { return date }
    return Date()
  }

  private func explanationKey(_ text: String, example: Bool) -> String {
    let prefs = reader.prefs
    let version = !example && !isWord(text) ? "study-phrase-v1" : "study-v2"
    return CacheStore.key([version, example, text, prefs.chinese, prefs.modelSource, prefs.model])
  }

  func addForReview(_ entry: StudyEntry, spelling: String, to date: Date) throws {
    guard let folder, let source = day,
          source.entries.contains(where: { $0.id == entry.id && $0.term == entry.term }) else {
      throw MarginError(reader.t("Reopen the original sheet.", "请重新打开原学习表。"))
    }
    let typed = StudyLine.key(spelling)
    guard !typed.isEmpty, typed == StudyLine.key(entry.term) else {
      throw MarginError(reader.t("Spelling does not match. Try again.", "拼写不一致，请再试一次。"))
    }
    let target = Self.dateKey(date)
    guard target != source.date else {
      throw MarginError(reader.t("Choose another date.", "请选择其他日期。"))
    }
    let fm = FileManager.default
    let creating = !fm.fileExists(atPath: folder.appendingPathComponent(target + ".margin.json").path)
    var sheet = try creating ? StudyDay(date: target) : readDay(target, in: folder)
    guard !sheet.terms.contains(where: { StudyLine.key($0) == typed }) else {
      throw MarginError(reader.t("Already on that sheet.", "目标学习表已有这个词条。"))
    }
    sheet.entries.append(StudyEntry(term: entry.term))
    let key = explanationKey(entry.term, example: false)
    if let saved = source.explanations?[key] {
      if sheet.explanations == nil { sheet.explanations = [:] }
      sheet.explanations?[key] = saved
    }
    let origin = folder.appendingPathComponent(source.date + ".margin-audio/vocabulary")
    let destination = folder.appendingPathComponent(target + ".margin-audio/vocabulary")
    var copied: [URL] = []
    do {
      if fm.fileExists(atPath: origin.path) {
        for file in Speech.vocabularyFiles(for: entry.term) {
          let from = origin.appendingPathComponent(file)
          let to = destination.appendingPathComponent(file)
          guard fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else { continue }
          try fm.createDirectory(at: destination, withIntermediateDirectories: true)
          try fm.copyItem(at: from, to: to)
          copied.append(to)
        }
      }
      guard save(sheet, creating: creating, select: false) else { throw MarginError(error) }
    } catch {
      for url in copied { try? fm.removeItem(at: url) }
      throw error
    }
  }

  /// Adds a word missed in dictation to the newest sheet. Returns that sheet's date.
  @discardableResult func addToLatest(_ term: String) throws -> String {
    let value = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let folder, let target = dates.first, !value.isEmpty else {
      throw MarginError(reader.t("No study sheet to add to.", "没有可加入的学习表。"))
    }
    let typed = StudyLine.key(value)
    let current = day?.date == target
    var sheet = try current ? (day ?? StudyDay(date: target)) : readDay(target, in: folder)
    guard !sheet.terms.contains(where: { StudyLine.key($0) == typed }) else {
      throw MarginError(reader.t("Already on the \(target) list.", "\(target) 的单词表已有这个词。"))
    }
    sheet.entries.append(StudyEntry(term: value))
    guard current ? edit({ $0 = sheet }) : save(sheet, select: false) else { throw MarginError(error) }
    return target
  }

  func ask() {
    let prompt = question.trimmingCharacters(in: .whitespacesAndNewlines)
    guard canFollowUp, !busy, !prompt.isEmpty else { return }
    guard prompt.utf16.count <= 1500 else {
      followUpError = reader.t("Keep your question within 1,500 characters.", "问题请控制在 1500 个字符以内。")
      return
    }
    let history = turns
    let pending = Turn(question: prompt, answer: "")
    let text = selection, original = feedback, prefs = reader.prefs
    turns.append(pending)
    question = ""
    followUpError = ""
    busy = true
    work = Task { [self] in
      defer { if !Task.isCancelled { busy = false } }
      do {
        let answer = try await reader.client.chat(prefs, selection: text, mode: "feedback",
          explanation: original, history: history, question: prompt) { [weak self] partial in
            guard let self, !Task.isCancelled, self.turns.last?.id == pending.id else { return }
            self.turns[history.count].answer = partial
          }
        try Task.checkCancellation()
        turns[history.count].answer = answer
      } catch {
        guard !Task.isCancelled else { return }
        turns = history
        question = prompt
        followUpError = error.localizedDescription
      }
    }
  }

  func reanalyze() {
    guard !busy, !selection.isEmpty else { return }
    analyze(selection, example: selectionIsExample, refresh: true)
  }

  var phonetic: String? {
    guard !selectionIsExample, feedback.hasPrefix("音标："), let first = feedback.split(separator: "\n").first,
          first.count < 42, first.last == "/" else { return nil }
    return String(first.dropFirst(3))
  }

  static func compactFeedback(_ text: String) -> String {
    text.replacingOccurrences(
      of: #"[ \t]*(音标|常用搭配|相关词形|原词释义|整体含义|常见用法|双语例句|拼写|语法|地道程度)[：:]"#,
      with: "\n$1：", options: .regularExpression)
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: "\n")
  }

  func analyze(_ text: String, example: Bool, refresh: Bool = false) {
    selectionIsExample = example
    let instruction: String
    if example {
      instruction = """
        你是英语老师。
        在 explanation 中先给出最小修改后的英文原句，再依次用“拼写：”“语法：”“地道程度：”用中文简短说明。
        正确或自然的地方直接说明。
        保留原句时态和原意，不假设上下文。
        拼写正确的词即使用错词形也不算拼写错误。
        一般现在时 I/you/we/they 后用动词原形，只有第三人称单数才在动词后加 s。
        不要把可选的润色说成错误。
        """
    } else if isWord(text) {
      instruction = """
        请在 explanation 中按以下顺序简明讲解这个英文单词：
        各项独立一行。首行如能确定读音则写“音标：/IPA/”，不确定就省略。
        原词释义：按词性写出原词中文意思。
        常用搭配：写一个常用搭配和中文意思。
        相关词形：依次检查名词、动词、形容词、副词四类，列出同一词族中各类最常用的英文形式及中文意思。例如 act 可列名词 action（行动）、动词 act（行动）、形容词 active（活跃的）、副词 actively（积极地）。没有常用形式的类别直接省略，不要编造或用近义词代替。
        双语例句：一句英文及中文翻译。
        """
    } else {
      instruction = """
        将整个英文表达作为一个整体理解，禁止拆词分析，不列词性、词形或派生词。
        在 explanation 中只写以下三项：
        整体含义：用自然的中文说明整个表达的意思。
        常见用法：简要说明适用场景和语气。
        双语例句：用这个完整表达写一个自然的英文例句，附中文翻译。
        """
    }
    let key = explanationKey(text, example: example)
    if !refresh, let saved = day?.explanations?[key] {
      cancelAnalysis()
      error = ""
      selection = text
      feedback = Self.compactFeedback(saved)
      return
    }
    request(text, instruction: instruction, passage: false,
            feedbackKey: key)
  }

  private func request(_ text: String, instruction: String, passage: Bool, feedbackKey: String? = nil) {
    if passage { cancel() } else { cancelAnalysis() }
    error = ""
    if !passage { selection = text }
    busy = true
    let prefs = reader.prefs
    work = Task { [self] in
      defer { if !Task.isCancelled { busy = false } }
      do {
        let output = try await reader.client.chat(prefs, selection: text,
          mode: passage ? "passage" : "feedback", explanation: nil, history: [], question: nil,
          studyInstruction: instruction, progress: { [weak self] prefix in
            if !passage, !Task.isCancelled, let preview = PartialResult.feedback(prefix) {
              self?.feedback = Self.compactFeedback(preview)
            }
          })
        try Task.checkCancellation()
        if passage {
          review(try Passage.generated(from: output))
        } else {
          let value = try JSONDecoder().decode([String: String].self, from: Data(output.utf8))
          guard let explanation = value["explanation"], !explanation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          else { throw MarginError(reader.t("Empty explanation.", "讲解为空，请重试。")) }
          let formatted = Self.compactFeedback(explanation)
          feedback = formatted
          if let feedbackKey {
            edit(export: false, background: true) {
              if $0.explanations == nil { $0.explanations = [:] }
              $0.explanations?[feedbackKey] = formatted
            }
          }
        }
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
  }

  func pronounce(_ text: String) {
    guard let folder, let day else { return }
    if reader.speech.studyIndex != nil && reader.speech.active == text {
      reader.speech.stopStudy()
      return
    }
    let directory = folder.appendingPathComponent(day.date + ".margin-audio/vocabulary")
    reader.speech.studyAudio([text], folder: directory, isPassage: false)
  }

  func jump(to index: Int) {
    guard !busy, candidate == nil, let folder, let day, let passage = day.passage else { return }
    reader.speech.jump(passage.sentences, folder: folder.appendingPathComponent(day.date + ".margin-audio"), to: index)
  }

  func audio(sentence: Int? = nil) {
    guard let folder, let day, let passage = day.passage else { return }
    reader.speech.studyAudio(passage.sentences,
      folder: folder.appendingPathComponent(day.date + ".margin-audio"), isPassage: true, sentence: sentence)
  }
}
