import Foundation
import WebKit

// Loaded only while upgrading an installation which has a legacy asset port.
@MainActor private final class Importer: NSObject, WKNavigationDelegate {
  let web = WKWebView(), cache: CacheStore, folder: URL
  var finished = false, success = false
  var server: AssetServer?
  init(directory: URL) throws {
    cache = try CacheStore(directory: directory)
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data("<!doctype html><meta charset=utf-8>".utf8).write(
      to: folder.appendingPathComponent("Panel.html"))
  }
  deinit { try? FileManager.default.removeItem(at: folder) }
  func run() throws {
    server = try AssetServer(root: folder)
    defer {
      server?.stop()
      web.stopLoading()
      web.navigationDelegate = nil
    }
    web.navigationDelegate = self
    server!.start { outcome in
      switch outcome {
      case .success(let url): self.web.load(URLRequest(url: url))
      case .failure: self.finished = true
      }
    }
    let end = Date().addingTimeInterval(180)
    while !finished && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    if !success {
      throw MarginError(
        "Previous settings could not be imported. Quit the previous Margin app and retry.")
    }
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    Task {
      do {
        let metadata = try await call(
          """
          const prefs=JSON.parse(localStorage.getItem('preferences') || '{}');
          const req=r=>new Promise((yes,no)=>{r.onsuccess=()=>yes(r.result);r.onerror=()=>no(r.error)});
          window.readReq=req;
          let names=await indexedDB.databases();
          if(!names.some(d=>d.name==='margin-cache-v1'))return {prefs,policy:{},keys:[]};
          window.oldDB=await req(indexedDB.open('margin-cache-v1'));
          if(!oldDB.objectStoreNames.contains('entries'))throw Error('Unknown legacy database');
          const tx=oldDB.transaction(['entries','meta']);
          const [keys,policy]=await Promise.all([req(tx.objectStore('entries').getAllKeys()),req(tx.objectStore('meta').get('policy'))]);
          return {prefs,policy:policy||{},keys};
          """)
        var dict =
          try JSONSerialization.jsonObject(with: JSONEncoder().encode(Preferences()))
          as! [String: Any]
        for key in ["prefs", "policy"] {
          for (k, v) in metadata[key] as? [String: Any] ?? [:] where dict[k] != nil { dict[k] = v }
        }
        var prefs = try JSONDecoder().decode(
          Preferences.self, from: JSONSerialization.data(withJSONObject: dict))
        prefs.speechIdleMinutes = min(1440, max(0.5, prefs.speechIdleMinutes))
        try cache.execute("BEGIN IMMEDIATE")
        do {
          for id in metadata["keys"] as? [String] ?? [] {
            let r = try await call(
              """
              const row=await readReq(oldDB.transaction('entries').objectStore('entries').get(id));
              if(!row || row.expiresAt<=Date.now())return {};
              let payload;
              if(row.kind==='text'){
                if(row.payload?.result?.mode!=='word')return {};
                payload=JSON.stringify(row.payload);
              }else{
                const bytes=new Uint8Array(row.payload);
                let chars='';for(let i=0;i<bytes.length;i+=8192)chars+=String.fromCharCode(...bytes.subarray(i,i+8192));
                payload=btoa(chars);
              }
              return {kind:row.kind,text:row.text,created:row.createdAt/1000,used:row.accessedAt/1000,payload};
              """, ["id": id])
            guard let kind = r["kind"] as? String, ["text", "audio"].contains(kind),
              let value = r["payload"] as? String, let created = r["created"] as? Double,
              let used = r["used"] as? Double
            else { continue }
            guard let data = kind == "text" ? Data(value.utf8) : Data(base64Encoded: value) else {
              throw MarginError("Invalid cached audio.")
            }
            try cache.execute(
              "INSERT OR IGNORE INTO entries VALUES(?,?,?,?,?,?)",
              [id, kind, r["text"] as? String ?? "", created, used, data])
          }
          for kind in ["text", "audio"] { try cache.prune(kind, prefs) }
          let data = try JSONEncoder().encode(prefs)
          try cache.execute("COMMIT")
          UserDefaults.standard.set(data, forKey: "nativePreferences")
          success = true
        } catch {
          try? cache.execute("ROLLBACK")
          throw error
        }
      } catch { NSLog("Margin legacy import failed: %@", error.localizedDescription) }
      finished = true
    }
  }
  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) { finished = true }
  func call(_ script: String, _ args: [String: Any] = [:]) async throws -> [String: Any] {
    let result: Any = try await withCheckedThrowingContinuation { continuation in
      web.callAsyncJavaScript(script, arguments: args, in: nil, in: .page) {
        continuation.resume(with: $0)
      }
    }
    guard let value = result as? [String: Any] else { throw MarginError("Invalid legacy export.") }
    return value
  }
}
@MainActor @_cdecl("margin_import_legacy")
public func importLegacy(_ directory: UnsafePointer<CChar>) -> Int32 {
  do {
    try Importer(directory: URL(fileURLWithPath: String(cString: directory))).run()
    return 0
  } catch { return 1 }
}
