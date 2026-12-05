import AppKit
import Darwin
import WebKit

func footprint(_ pid: pid_t) -> UInt64 {
  var info = rusage_info_v4()
  let result = withUnsafeMutablePointer(to: &info) {
    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
      proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
    }
  }
  return result == 0 ? info.ri_phys_footprint : 0
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let config = WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 410, height: 200), configuration: config)
let window = NSPanel(
  contentRect: NSRect(x: 35, y: 35, width: 410, height: 130),
  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
window.contentView = web
window.orderFrontRegardless()
let start = ProcessInfo.processInfo.systemUptime
var peak: UInt64 = 0
var lastWeb: UInt64 = 0
var started = start
class Handler: NSObject, WKScriptMessageHandler {
  func userContentController(_ c: WKUserContentController, didReceive msg: WKScriptMessage) {
    guard let b = msg.body as? [String: Any], let a = b["action"] as? String else { return }
    fputs("event: \(a)\n", stderr)
    if a == "ready" {
      started = ProcessInfo.processInfo.systemUptime
      web.callAsyncJavaScript(
        """
        const port = desktop.speechPort();
        port.onMessage.addListener(e => {if(e.type==='error') window.webkit.messageHandlers.panel.postMessage({action:'failed',message:e.error})});
        port.postMessage({type:'speak',text});
        """, arguments: ["text": CommandLine.arguments[2]], in: nil, in: .page
      ) { result in
        if case .failure(let error) = result {
          print(error)
          exit(3)
        }
      }
    } else if a == "failed" {
      print(b)
      exit(2)
    } else if a == "playAudio" {
      guard lastWeb > 0 else {
        print("WebContent memory unavailable")
        exit(4)
      }
      print("lower_bound_bytes", peak, "seconds", ProcessInfo.processInfo.systemUptime - started)
      exit(0)
    }
  }
}
let handler = Handler()
config.userContentController.add(handler, name: "panel")
let server = try AssetServer(root: URL(fileURLWithPath: CommandLine.arguments[1]))
server.start { res in web.load(URLRequest(url: try! res.get())) }
let tick = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
  let pid = (web.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
  if pid > 0 {
    lastWeb = footprint(pid)
    peak = max(peak, lastWeb + footprint(getpid()))
  }
  if ProcessInfo.processInfo.systemUptime - start > 120 {
    print("timed out")
    exit(5)
  }
}
app.run()
