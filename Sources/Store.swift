import CryptoKit
import Foundation
import SQLite3

struct Preferences: Codable, Equatable {
  var enabled = true, uiLanguage = "zh-CN", chinese = "simplified", model = "",
    ollamaUrl = "http://127.0.0.1:11434"
  var modelSource: String {
    if remote == true { return "remote:" + (remoteProvider.anthropic ? "anthropic:" : "openai:") + remoteBase }
    return builtIn == true ? "margin:built-in" : ollamaUrl
  }
  var builtIn: Bool?
  // Optional so preferences saved by older versions still decode.
  var remote: Bool?
  var remoteProviderId: String?
  var remoteBases: [String: String]?
  var remoteModels: [String: String]?
  var remoteThinking: Bool?
  var remoteProvider: RemoteProvider { RemoteProvider.named(remoteProviderId) }
  var remoteBase: String {
    get { remoteBases?[remoteProvider.id] ?? remoteProvider.base }
    set { remoteBases = (remoteBases ?? [:]).merging([remoteProvider.id: newValue]) { $1 } }
  }
  var externalModel: String?
  var internalModel: String?
  var voice = "af_heart", speed = 1.0, speechIdleMinutes = 5.0
  var ollamaIdleMinutes: Double?
  var modelIdleMinutes: Double {
    get { ollamaIdleMinutes ?? speechIdleMinutes }
    set { ollamaIdleMinutes = newValue }
  }
  /// Minutes after the word search box is cleared before the word index is released.
  var searchIndexMinutes: Double?
  var wordIndexMinutes: Double {
    get { searchIndexMinutes ?? 1 }
    set { searchIndexMinutes = newValue }
  }
  var textEnabled = true, audioEnabled = true, textDays = 7, audioDays = 30, audioMB = 128
  static let speeds = [0.75, 1.0, 1.25]
  static let voices = ["af_heart", "af_bella", "am_michael", "bf_emma", "bf_isabella", "bm_george"]
  mutating func storeCurrentModel() {
    if remote == true {
      remoteModels = (remoteModels ?? [:]).merging([remoteProvider.id: model]) { $1 }
    } else if builtIn == true { internalModel = model } else { externalModel = model }
  }
  mutating func restoreModel() {
    model = (remote == true ? remoteModels?[remoteProvider.id]
             : builtIn == true ? internalModel : externalModel) ?? ""
  }
  func days(_ kind: String) -> Int { kind == "audio" ? audioDays : textDays }
  func capacity(_ kind: String) -> Int { (kind == "audio" ? audioMB : 8) * 1_048_576 }
  func allows(_ kind: String) -> Bool { kind == "audio" ? audioEnabled : textEnabled }
}
struct MarginError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
struct CacheSummary {
  let count: Int
  let bytes: Int64
}
final class CacheStore {
  private var db: OpaquePointer
  var epoch = ["audio": 0, "text": 0]
  private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
  static func key(_ components: [Any]) -> String {
    let data = try! JSONSerialization.data(
      withJSONObject: components, options: .withoutEscapingSlashes)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  let directory: URL
  init(directory: URL) throws {
    self.directory = directory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var connection: OpaquePointer?
    guard
      sqlite3_open(directory.appendingPathComponent("cache.sqlite").path, &connection) == SQLITE_OK,
      let connection
    else {
      if let connection { sqlite3_close(connection) }
      throw MarginError("Cannot open the learning cache.")
    }
    db = connection
    try execute(
      "CREATE TABLE IF NOT EXISTS entries(id TEXT PRIMARY KEY,kind TEXT,label TEXT,created REAL,used REAL,payload BLOB)"
    )
  }
  deinit { sqlite3_close(db) }

  func switchFolder(to folder: URL, importLegacy: Bool) throws {
    let target = try CacheStore(directory: folder.appendingPathComponent("PopupCache"))
    guard target.summary("text") != nil, target.summary("audio") != nil else {
      throw MarginError("Cannot read the popup cache.")
    }
    if importLegacy, let source = sqlite3_db_filename(db, "main") {
      try target.execute("ATTACH DATABASE ? AS legacy", [String(cString: source)])
      defer { try? target.execute("DETACH DATABASE legacy") }
      try target.execute("""
        INSERT OR IGNORE INTO main.entries(id,kind,label,created,used,payload)
        SELECT id,kind,label,created,used,payload FROM legacy.entries
        """)
    }
    // Reader and Speech share this object. Invalidate writes captured before the switch.
    swap(&db, &target.db)
    for kind in ["text", "audio"] { epoch[kind, default: 0] += 1 }
  }
  private func statement(_ sql: String, _ args: [Any]) throws -> OpaquePointer {
    var s: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else {
      throw MarginError(String(cString: sqlite3_errmsg(db)))
    }
    for (i, a) in args.enumerated() {
      let n = Int32(i + 1)
      let rc: Int32
      switch a {
      case let value as String: rc = sqlite3_bind_text(s, n, value, -1, transient)
      case let value as Data:
        rc = value.withUnsafeBytes {
          sqlite3_bind_blob(s, n, $0.baseAddress, Int32($0.count), transient)
        }
      case let value as Int: rc = sqlite3_bind_int64(s, n, Int64(value))
      case let value as Double: rc = sqlite3_bind_double(s, n, value)
      default: rc = SQLITE_MISMATCH
      }
      if rc != SQLITE_OK {
        sqlite3_finalize(s)
        throw MarginError("Cache parameter failed.")
      }
    }
    return s
  }
  func execute(_ sql: String, _ args: [Any] = []) throws {
    let s = try statement(sql, args)
    defer { sqlite3_finalize(s) }
    guard sqlite3_step(s) == SQLITE_DONE else {
      throw MarginError(String(cString: sqlite3_errmsg(db)))
    }
  }
  func prune(_ kind: String, _ p: Preferences) throws {
    try execute(
      "DELETE FROM entries WHERE kind=? AND created<=?",
      [kind, Date().timeIntervalSince1970 - Double(p.days(kind)) * 86400])
    try execute(
      """
      DELETE FROM entries WHERE id IN (SELECT id FROM
      (SELECT id, row_number() OVER w AS n,sum(length(payload)) OVER w AS bytes FROM entries WHERE kind=?
       WINDOW w AS (ORDER BY used DESC,id ROWS UNBOUNDED PRECEDING)) WHERE n>500 OR bytes>?)
      """, [kind, p.capacity(kind)])
  }
  func get(_ kind: String, _ key: String, _ p: Preferences) -> Data? {
    guard p.allows(kind) else { return nil }
    let id = kind + ":" + key
    guard
      let s = try? statement(
        "SELECT payload FROM entries WHERE id=? AND created>?",
        [id, Date().timeIntervalSince1970 - Double(p.days(kind)) * 86400])
    else { return nil }
    defer { sqlite3_finalize(s) }
    guard sqlite3_step(s) == SQLITE_ROW, let ptr = sqlite3_column_blob(s, 0) else { return nil }
    let data = Data(bytes: ptr, count: Int(sqlite3_column_bytes(s, 0)))
    try? execute("UPDATE entries SET used=? WHERE id=?", [Date().timeIntervalSince1970, id])
    return data
  }
  func put(
    _ kind: String, _ key: String, _ label: String, _ data: Data, _ expected: Int, _ p: Preferences
  ) throws {
    guard p.allows(kind), epoch[kind] == expected, data.count <= p.capacity(kind) else { return }
    let now = Date().timeIntervalSince1970
    try execute(
      "INSERT OR REPLACE INTO entries VALUES (?,?,?,?,?,?)",
      [kind + ":" + key, kind, label, now, now, data])
    try prune(kind, p)
  }
  func summary(_ kind: String) -> CacheSummary? {
    guard let s = try? statement(
      "SELECT COUNT(*), COALESCE(SUM(length(payload)), 0) FROM entries WHERE kind=?", [kind])
    else { return nil }
    defer { sqlite3_finalize(s) }
    guard sqlite3_step(s) == SQLITE_ROW else { return nil }
    return CacheSummary(count: Int(sqlite3_column_int64(s, 0)), bytes: sqlite3_column_int64(s, 1))
  }
  func remove(_ kind: String, id: String? = nil) throws {
    if let id {
      try execute("DELETE FROM entries WHERE id=? AND kind=?", [id, kind])
    } else {
      try execute("DELETE FROM entries WHERE kind=?", [kind])
    }
    epoch[kind, default: 0] += 1
  }
}
