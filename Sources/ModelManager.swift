import SwiftUI
import Metal

// Include runner processes: the small HTTP server itself does not own the model weights.
func physicalMemory(_ process: Process?) -> Int64? {
  guard let process, process.isRunning else { return 0 }
  var seen = Set<Int32>()
  func measure(_ pid: Int32) -> Int64? {
    guard seen.insert(pid).inserted else { return 0 }
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) { ptr in
      ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
      }
    }
    guard result == 0 else { return nil }
    var children = [Int32](repeating: 0, count: 32)
    _ = children.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
    var total = Int64(info.ri_phys_footprint)
    for child in children where child > 0 { total += measure(child) ?? 0 }
    return total
  }
  return measure(process.processIdentifier)
}

@MainActor final class BuiltinEngine {
  let home: URL
  var defaultFolder: URL { home.appendingPathComponent("models", isDirectory: true) }
  private(set) var customFolder: URL?
  var folder: URL { customFolder ?? defaultFolder }
  private var relocating = false
  private var child: Process?
  private var address = ""
  private var ready = false
  private(set) var enabled = false
  var isRunning: Bool { child?.isRunning == true }

  init(directory: URL) {
    home = directory.appendingPathComponent("Engine", isDirectory: true)
    customFolder = UserDefaults.standard.url(forKey: "internalModelFolder")
  }

  var memoryBytes: Int64? { physicalMemory(child) }
  private var timer: Timer?
  private var idleSince: Date?
  private var users = 0
  private var inferences = 0
  var active: Bool { inferences > 0 }
  var idleMinutes = 5.0 { didSet { checkIdle() } }
  var releaseAt: Date? {
    guard isRunning, !active else { return nil }
    return idleSince?.addingTimeInterval(idleMinutes * 60)
  }

  func usingEngine<T>(inference: Bool = false, _ action: () async throws -> T) async rethrows -> T {
    users += 1
    if inference {
      inferences += 1
      idleSince = nil
      timer?.invalidate()
    }
    defer {
      users -= 1
      if inference {
        inferences -= 1
        if !active && isRunning { idleSince = Date() }
      }
      checkIdle()
    }
    return try await action()
  }

  func checkIdle() {
    timer?.invalidate()
    timer = nil
    guard let deadline = releaseAt, users == 0, !relocating else { return }
    if deadline <= Date() { stop(); return }
    let clock = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
      Task { @MainActor in self?.checkIdle() }
    }
    RunLoop.main.add(clock, forMode: .common)
    timer = clock
  }

  func configure(_ active: Bool) {
    enabled = active
    if !active { stop() }
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    idleSince = nil
    ready = false
    if let child, child.isRunning { child.terminate() }
    child = nil
  }

  func prepareFolder() throws {
    let fm = FileManager.default
    try fm.createDirectory(at: home, withIntermediateDirectories: true)
    if customFolder == nil { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    guard fm.isWritableFile(atPath: folder.path),
          (try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]))?.isDirectory == true,
          (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true else {
      throw MarginError("请重新连接模型磁盘或检查写入权限。 / Reconnect the model drive or check permissions.")
    }
  }

  private func stopForMaintenance() async throws {
    let old = child
    stop()
    if let old {
      for _ in 0..<100 {
        if !old.isRunning { return }
        try await Task.sleep(nanoseconds: 100_000_000)
      }
      guard !old.isRunning else { throw MarginError("引擎仍在运行，请重试。 / Engine still running. Retry.") }
    }
  }

  func pruneUnusedFiles() async throws {
    guard enabled, !relocating else { throw CancellationError() }
    try prepareFolder()
    relocating = true
    defer { relocating = false; checkIdle() }
    try await stopForMaintenance()
    let root = folder
    try await Task.detached(priority: .utility) {
      let files = try ModelFiles.inventory(root)
      guard !files.keys.contains(where: { $0.hasPrefix("manifests") }) else { throw MarginError("仍有模型清单，已停止清理。 / Cleanup stopped because model tags remain.") }
      for path in files.keys { try FileManager.default.removeItem(at: root.appendingPathComponent(path)) }
    }.value
  }

  func relocate(to destination: URL, verify: @MainActor () async throws -> Void) async throws {
    guard enabled, !relocating else { throw CancellationError() }
    try prepareFolder()
    let source = folder
    let target = destination
    guard target.resolvingSymlinksInPath().path != source.resolvingSymlinksInPath().path else { return }
    relocating = true
    defer { relocating = false; checkIdle() }
    try await stopForMaintenance()
    try await Task.detached(priority: .utility) {
      try ModelFiles.copy(from: source, to: target)
    }.value
    let previous = customFolder
    customFolder = target.path == defaultFolder.path ? nil : target
    relocating = false
    do { try await verify() }
    catch {
      stop()
      customFolder = previous
      throw error
    }
    UserDefaults.standard.set(customFolder, forKey: "internalModelFolder")
    try await Task.detached(priority: .utility) {
      try ModelFiles.removeOriginals(from: source, copiedTo: target)
    }.value
  }

  private func freePort() throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EADDRNOTAVAIL) }
    defer { close(fd) }
    var local = sockaddr_in()
    local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    local.sin_family = sa_family_t(AF_INET)
    local.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(local.sin_len)
    let ok = withUnsafeMutablePointer(to: &local) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
      }
    }
    guard ok else { throw POSIXError(.EADDRNOTAVAIL) }
    return UInt16(bigEndian: local.sin_port)
  }

  func endpoint(session: URLSession) async throws -> String {
    guard enabled, !relocating else { throw CancellationError() }
    try prepareFolder()
    guard #available(macOS 14, *) else { throw MarginError("内置引擎需要 macOS 14 或更新版本。 / Requires macOS 14+.") }
    if !isRunning {
      guard let resources = Bundle.main.resourceURL else { throw MarginError("Missing app resources.") }
      let process = Process()
      process.executableURL = resources.appendingPathComponent("Engine/ollama")
      process.arguments = ["serve"]
      process.currentDirectoryURL = home
      address = "http://127.0.0.1:\(try freePort())"
      var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("OLLAMA_") }
      env["HOME"] = home.path
      env["OLLAMA_HOST"] = address
      env["OLLAMA_MODELS"] = folder.path
      env["OLLAMA_NO_CLOUD"] = "1"
      env["OLLAMA_MAX_LOADED_MODELS"] = "1"
      env["OLLAMA_NUM_PARALLEL"] = "1"
      process.environment = env
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      ready = false
      child = process
      if !active { idleSince = Date(); checkIdle() }
    }
    guard let process = child else { throw CancellationError() }
    if ready { return address }
    var probe = URLRequest(url: URL(string: address + "/api/version")!)
    probe.timeoutInterval = 1
    for _ in 0..<100 {
      try Task.checkCancellation()
      guard child === process, enabled else { throw CancellationError() }
      if !process.isRunning { break }
      if let (_, response) = try? await session.data(for: probe),
         (response as? HTTPURLResponse)?.statusCode == 200,
         child === process, process.isRunning {
        ready = true
        return address
      }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    if child === process { stop() }
    throw MarginError("内置引擎启动失败，请重试。 / Could not start the built-in engine.")
  }
}

struct SuggestedModel: Identifiable {
  let id: String
  let size: String
  let gpu: String
  let memory: Int
  let en: String
  let zh: String
  static let catalog = [
    SuggestedModel(id: "qwen3.5:2b", size: "2.7–3.1 GB", gpu: "M1", memory: 8,
      en: "Quick lookups", zh: "轻量查词"),
    SuggestedModel(id: "qwen3.5:4b", size: "3.3–4 GB", gpu: "M1", memory: 16,
      en: "Daily study · recommended", zh: "日常学习 · 推荐"),
    SuggestedModel(id: "qwen3.5:9b", size: "6.6–7.6 GB", gpu: "M1 Pro", memory: 24,
      en: "Writing and detailed explanations", zh: "短文写作与深入解析"),
    SuggestedModel(id: "qwen3.5:27b", size: "17–20 GB", gpu: "M2 Max", memory: 48,
      en: "Advanced writing", zh: "进阶写作")
  ]
}

struct ModelTransfer {
  let name: String
  var status = ""
  var completed: Int64 = 0
  var total: Int64 = 0
  var speed: Double = 0
  private var layers: [String: (Int64, Int64)] = [:]
  private var lastTime: TimeInterval?
  private var lastBytes: Int64 = 0

  mutating func receive(_ row: [String: Any], at now: TimeInterval) {
    status = row["status"] as? String ?? ""
    if let digest = row["digest"] as? String, let size = row["total"] as? Int64 {
      let bytes = row["completed"] as? Int64 ?? 0
      let previous = layers[digest] ?? (0, 0)
      layers[digest] = (max(bytes, previous.0), max(size, previous.1))
      completed = layers.values.reduce(0) { $0 + $1.0 }
      total = layers.values.reduce(0) { $0 + $1.1 }
    }
    guard row["digest"] != nil else { return }
    if let prior = lastTime {
      guard now - prior >= 0.5 else { return }
      speed = Double(completed - lastBytes) / (now - prior)
    }
    lastBytes = completed
    lastTime = now
  }
}

extension Reader {
  func detectEngine() async {
    guard prefs.builtIn == nil else { return }
    let url = prefs.ollamaUrl
    let list = try? await client.models(url)
    guard prefs.builtIn == nil, url == prefs.ollamaUrl else { return }
    if let list, !list.isEmpty {
      prefs.builtIn = false
      applyModels(list)
    } else if #available(macOS 14, *) {
      let library = client.engine.folder.appendingPathComponent("manifests/registry.ollama.ai/library")
      // Keep an existing external-only configuration when its server is temporarily offline.
      let installed = SuggestedModel.catalog.contains { item in
        let manifest = library.appendingPathComponent(item.id.replacingOccurrences(of: ":", with: "/"))
        return FileManager.default.fileExists(atPath: manifest.path)
      }
      if prefs.model.isEmpty || installed { switchEngine(true) }
    }
  }

  func switchEngine(_ builtIn: Bool) {
    guard !managingModels else { return }
    var next = prefs
    if prefs.builtIn == true { next.internalModel = next.model }
    else { next.externalModel = next.model }
    next.model = (builtIn ? next.internalModel : next.externalModel) ?? ""
    next.builtIn = builtIn
    prefs = next
    models = []
    connection = ""
    modelError = ""
    Task { await refreshModels() }
  }

  func applyModels(_ list: [ModelChoice]) {
    models = list
    if !list.contains(where: { $0.name == prefs.model }) {
      prefs.model = list.first(where: { $0.name == "qwen3.5:4b" })?.name
        ?? list.first(where: { $0.name.hasPrefix("qwen3.5:") })?.name ?? ""
    }
  }

  func download(_ name: String) {
    guard prefs.builtIn == true, !managingModels,
          SuggestedModel.catalog.contains(where: { $0.id == name }),
          !models.contains(where: { $0.name == name }) else { return }
    modelError = ""
    transfer = ModelTransfer(name: name)
    downloadTask = Task {
      defer { transfer = nil; downloadTask = nil }
      do {
        try await client.download(name) { progress in
          if !Task.isCancelled { self.transfer = progress }
        }
      } catch {
        if !Task.isCancelled { modelError = error.localizedDescription }
      }
      if !Task.isCancelled { await refreshModels() }
    }
  }

  func deleteModel(_ name: String) {
    guard prefs.builtIn == true, !managingModels,
          models.contains(where: { $0.name == name }) else { return }
    deletingModel = name
    modelError = ""
    Task {
      defer { deletingModel = nil }
      do {
        try await client.deleteModel(name)
        if prefs.model == name { prefs.model = "" }
        await refreshModels()
      } catch { modelError = error.localizedDescription }
    }
  }
}

struct ModelSettings: View {
  @ObservedObject var m: Reader
  @State private var address = ""
  @State private var pending: String?
  private var internalMode: Bool { m.prefs.builtIn == true }
  private var managing: Bool { m.managingModels }
  private var memory: Int { Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) }
  private func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

  var body: some View {
    Section {
      if #available(macOS 14, *) {
        Picker(m.t("Engine", "引擎"), selection: Binding(get: { internalMode }, set: m.switchEngine)) {
          Text(m.t("Built-in", "内置")).tag(true)
          Text(m.t("External Ollama", "外部 Ollama")).tag(false)
        }.pickerStyle(.segmented).disabled(managing)
      } else {
        Text(m.t("Built-in models require macOS 14 or later.", "使用内置模型需要 macOS 14 或更高版本。"))
      }
      if internalMode {
        let gpu = MTLCreateSystemDefaultDevice()?.name ?? "Apple Silicon"
        Text(m.t("This Mac", "本机") + " · " + gpu + " · \(memory) GB")
      } else {
        Text(m.t("Use your local Ollama models directly. The built-in engine stays off.",
                 "直接使用本机 Ollama 的模型，无需重复下载，内置引擎保持关闭。"))
          .foregroundStyle(.secondary)
        TextField(m.t("Server address", "服务地址"), text: $address).onSubmit(connect)
      }
      HStack {
        Text(m.connection).foregroundStyle(.secondary)
        Spacer()
        Button(internalMode ? m.t("Refresh", "刷新") : m.t("Connect and refresh", "连接并刷新"), action: connect)
          .disabled(managing)
      }
      if !m.modelError.isEmpty { Text(m.modelError).foregroundStyle(.red).textSelection(.enabled) }
    }.task {
      address = m.prefs.ollamaUrl
      await m.refreshModels()
    }
    Section(m.t("Available models", "可用模型")) {
      if m.models.isEmpty {
        Text(m.t("No models available", "暂无可用模型")).foregroundStyle(.secondary)
      }
      ForEach(m.models) { model in
        HStack {
          VStack(alignment: .leading) {
            Text(model.name).fontWeight(.medium)
            Text([model.parameters, model.size > 0 ? bytes(model.size) : ""]
              .filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary).font(.caption)
          }
          Spacer()
          if m.prefs.model == model.name {
            Label(m.t("Selected", "当前使用"), systemImage: "checkmark").foregroundStyle(Color.accentColor)
          } else {
            Button(m.t("Use", "使用")) { m.prefs.model = model.name }.disabled(managing)
          }
          if internalMode {
            Button { pending = model.name } label: {
              Image(systemName: "trash")
            }.buttonStyle(.borderless).disabled(managing).help(m.t("Delete built-in copy", "删除内置副本"))
          }
        }
      }
    }.alert(m.t("Delete built-in model?", "删除内置模型？"),
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending) { name in
      Button(m.t("Delete", "删除"), role: .destructive) { m.deleteModel(name) }
      Button(m.t("Cancel", "取消"), role: .cancel) {}
    } message: { name in
      Text(m.t("Remove \(name) from Margin only. External Ollama files are kept.",
               "仅删除 Margin 中的 \(name)，保留外部 Ollama 原件。"))
    }
    if internalMode { ModelStorageSettings(m: m); catalog }
  }

  private func connect() {
    do {
      if !internalMode {
        m.prefs.ollamaUrl = try Ollama.address(address)
        address = m.prefs.ollamaUrl
        m.prefs.builtIn = false
      }
      m.modelError = ""
      Task { await m.refreshModels() }
    } catch { m.modelError = m.t("Use a local HTTP address, e.g. http://127.0.0.1:11434",
                                 "请使用本机 HTTP 地址，例如 http://127.0.0.1:11434") }
  }

  private var catalog: some View {
    Section(m.t("Recommended models", "推荐模型")) {
      Text(m.t("Estimated download sizes and recommended GPU / unified memory. Downloading requires internet access.",
               "下载需联网。下列大小为估算值，GPU 与统一内存为建议配置。"))
        .font(.caption).foregroundStyle(.secondary)
      ForEach(SuggestedModel.catalog) { item in
        VStack(alignment: .leading, spacing: 5) {
          HStack {
            Text(item.id).fontWeight(.medium)
            Spacer()
            if m.models.contains(where: { $0.name == item.id }) {
              Text(m.t("Installed", "已安装")).foregroundStyle(.secondary)
            } else if m.transfer?.name == item.id {
              Button(m.t("Cancel", "取消")) { m.downloadTask?.cancel() }
            } else {
              Button(m.t("Download", "下载")) { m.download(item.id) }.disabled(managing)
            }
          }
          Text(m.t(item.en, item.zh) + " · " + item.size).font(.callout)
          Text("\(item.gpu) GPU · \(item.memory) GB" + (memory < item.memory
               ? m.t(" · Below recommended memory", " · 本机内存低于建议值") : ""))
            .font(.caption).foregroundStyle(memory < item.memory ? Color.orange : Color.secondary)
          if let state = m.transfer, state.name == item.id {
            if state.total > 0 {
              ProgressView(value: Double(state.completed), total: Double(state.total))
              Text("\(bytes(state.completed)) / \(bytes(state.total)) · " +
                   String(format: "%.1f MB/s", state.speed / 1_000_000))
                .monospacedDigit().font(.caption)
            }
            if state.status == "success" || state.status.hasPrefix("writing") {
              Text(m.t("Finishing…", "正在保存…"))
            } else if state.status.hasPrefix("verifying") {
              Text(m.t("Verifying…", "正在校验…"))
            } else if state.total == 0 {
              Text(m.t("Preparing download…", "正在准备下载…"))
            }
          }
        }.padding(.vertical, 3)
      }
    }
  }
}
