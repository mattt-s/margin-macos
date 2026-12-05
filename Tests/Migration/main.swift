import AppKit
import Darwin
import WebKit

@MainActor final class Seeder: NSObject, WKNavigationDelegate {
  let view = WKWebView()
  var finished = false
  func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
    web.callAsyncJavaScript(
      """
      localStorage.setItem('preferences',JSON.stringify({model:'migration-test',voice:'bf_emma',enabled:false}));
      const req=indexedDB.open('margin-cache-v1',2);
      req.onupgradeneeded=()=>{req.result.createObjectStore('entries',{keyPath:'id'});req.result.createObjectStore('meta')};
      const db=await new Promise((r,j)=>{req.onsuccess=()=>r(req.result);req.onerror=j});
      const tx=db.transaction(['entries','meta'],'readwrite'), t=Date.now();
      const common={createdAt:t,accessedAt:t,expiresAt:t+86400000,text:'example'};
      tx.objectStore('entries').put({...common,id:'audio:fixture',kind:'audio',payload:new Uint8Array([1,2,3]).buffer});
      tx.objectStore('entries').put({...common,id:'text:fixture',kind:'text',payload:{result:{mode:'word'}}});
      tx.objectStore('meta').put({audioDays:7},'policy');
      await new Promise((r,j)=>{tx.oncomplete=r;tx.onerror=j});db.close();return true;
      """, arguments: [:], in: nil, in: .page
    ) { result in
      if case .failure(let error) = result {
        fputs(error.localizedDescription, stderr)
        exit(1)
      }
      self.finished = true
    }
  }
}
MainActor.assumeIsolated {
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  do {
    let dir = URL(fileURLWithPath: CommandLine.arguments[2])
    if CommandLine.arguments[1] == "seed" {
      let server = try AssetServer(root: dir)
      let seed = Seeder()
      try Data("<html></html>".utf8).write(to: dir.appendingPathComponent("Panel.html"))
      seed.view.navigationDelegate = seed
      server.start { outcome in seed.view.load(URLRequest(url: try! outcome.get())) }
      let end = Date().addingTimeInterval(20)
      while !seed.finished && Date() < end {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
      }
      guard seed.finished else { exit(2) }
      UserDefaults.standard.synchronize()
    } else {
      let plugin = Bundle.main.builtInPlugInsURL!.appendingPathComponent("LegacyImporter.dylib")
      let handle = dlopen(plugin.path, RTLD_NOW)!
      let migrate = unsafeBitCast(
        dlsym(handle, "margin_import_legacy"),
        to: (@convention(c) (UnsafePointer<CChar>) -> Int32).self)
      guard migrate(dir.path) == 0,
        let bytes = UserDefaults.standard.data(forKey: "nativePreferences")
      else { exit(3) }
      let p = try JSONDecoder().decode(Preferences.self, from: bytes)
      let cache = try CacheStore(directory: dir)
      guard !p.enabled, p.model == "migration-test", p.audioDays == 7, p.voice == "bf_emma",
        cache.get("audio", "fixture", p) == Data([1, 2, 3]), cache.rows("text").count == 1
      else { exit(4) }
      print("Preferences, cache policy, word and audio migrated")
    }
  } catch {
    print(error)
    exit(5)
  }
}
