import Foundation
import Network

// A stable loopback origin lets WebKit persist IndexedDB and load the bundled WASM worker.
// Only GET/HEAD for packaged resources are supported. The per-launch path is unguessable.
final class AssetServer {
  let root: URL
  let token = UUID().uuidString
  private let listener: NWListener
  private let queue = DispatchQueue(label: "margin.assets")
  init(root: URL) throws {
    self.root = root
    let port = UInt16(exactly: UserDefaults.standard.integer(forKey: "assetPort")) ?? 0
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(
      host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
    listener = try NWListener(using: parameters)
  }
  func start(ready: @escaping (Result<URL, Error>) -> Void) {
    listener.stateUpdateHandler = { [weak self] state in
      guard let self else { return }
      switch state {
      case .ready:
        guard let port = self.listener.port else { return }
        UserDefaults.standard.set(Int(port.rawValue), forKey: "assetPort")
        let url = URL(string: "http://127.0.0.1:\(port.rawValue)/\(self.token)/Panel.html")!
        DispatchQueue.main.async { ready(.success(url)) }
      case .failed(let error): DispatchQueue.main.async { ready(.failure(error)) }
      default: break
      }
    }
    listener.newConnectionHandler = { [weak self] connection in
      guard let self else { return }
      connection.start(queue: self.queue)
      self.receive(connection, Data())
    }
    listener.start(queue: queue)
  }
  func stop() {
    listener.stateUpdateHandler = nil
    listener.newConnectionHandler = nil
    listener.cancel()
  }
  private func receive(_ c: NWConnection, _ previous: Data) {
    c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, done, error in
      var bytes = previous
      bytes.append(data ?? Data())
      guard bytes.count <= 16384, error == nil else {
        c.cancel()
        return
      }
      guard bytes.range(of: Data("\r\n\r\n".utf8)) != nil else {
        if done { c.cancel() } else { self.receive(c, bytes) }
        return
      }
      let rows = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\r\n")
      let parts = rows[0].split(separator: " ")
      guard parts.count == 3, ["GET", "HEAD"].contains(parts[0]),
        let port = self.listener.port,
        rows.contains(where: { $0.lowercased() == "host: 127.0.0.1:\(port.rawValue)" }),
        let path = String(parts[1]).removingPercentEncoding, path.hasPrefix("/\(self.token)/"),
        !path.split(separator: "/").contains("..")
      else {
        self.reply(c, "403 Forbidden")
        return
      }
      let file = self.root.appendingPathComponent(String(path.dropFirst(self.token.count + 2)))
      guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
        self.reply(c, "404 Not Found")
        return
      }
      let types = [
        "js": "text/javascript", "mjs": "text/javascript", "html": "text/html; charset=utf-8",
        "css": "text/css", "json": "application/json", "wasm": "application/wasm",
        "png": "image/png",
      ]
      self.reply(
        c, "200 OK", types[file.pathExtension] ?? "application/octet-stream", data,
        parts[0] == "HEAD")
    }
  }
  private func reply(
    _ c: NWConnection, _ status: String, _ type: String = "text/plain", _ data: Data = Data(),
    _ head: Bool = false
  ) {
    let header =
      "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nConnection: close\r\nX-Content-Type-Options: nosniff\r\n\r\n"
    c.send(
      content: Data(header.utf8),
      completion: .contentProcessed { err in
        if err != nil || head || data.isEmpty {
          c.cancel()
          return
        }
        c.send(content: data, completion: .contentProcessed { _ in c.cancel() })
      })
  }
}
