import CryptoKit
import Foundation
import SQLite3

struct Preferences: Codable, Equatable {
  var enabled = true, uiLanguage = "zh-CN", chinese = "simplified", model = "",
    ollamaUrl = "http://127.0.0.1:11434"
  var voice = "af_heart", speed = 1.0, speechIdleMinutes = 5.0
  var textEnabled = true, audioEnabled = true, textDays = 7, audioDays = 30, audioMB = 128
  static let voices = ["af_heart", "af_bella", "am_michael", "bf_emma", "bf_isabella", "bm_george"]
  func days(_ kind: String) -> Int { kind == "audio" ? audioDays : textDays }
  func capacity(_ kind: String) -> Int { (kind == "audio" ? audioMB : 8) * 1_048_576 }
  func allows(_ kind: String) -> Bool { kind == "audio" ? audioEnabled : textEnabled }
}
struct MarginError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
struct CacheRow: Identifiable {
  let id: String, label: String
  let size: Int
}
final class CacheStore {
  let db: OpaquePointer
  var epoch = ["audio": 0, "text": 0]
  private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
  static func key(_ components: [Any]) -> String {
    let data = try! JSONSerialization.data(
      withJSONObject: components, options: .withoutEscapingSlashes)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  init(directory: URL) throws {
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
  func rows(_ kind: String) -> [CacheRow] {
    guard
      let s = try? statement(
        "SELECT id,label,length(payload) FROM entries WHERE kind=? ORDER BY created DESC", [kind])
    else { return [] }
    defer { sqlite3_finalize(s) }
    var rows: [CacheRow] = []
    while sqlite3_step(s) == SQLITE_ROW {
      rows.append(
        CacheRow(
          id: String(cString: sqlite3_column_text(s, 0)),
          label: String(cString: sqlite3_column_text(s, 1)), size: Int(sqlite3_column_int64(s, 2))))
    }
    return rows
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
