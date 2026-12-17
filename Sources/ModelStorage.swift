import SwiftUI
import UniformTypeIdentifiers
import CryptoKit

enum ModelFiles {
  static let conflict = MarginError("请选择另一个位置，目标目录已存在或与模型库重叠。 / Choose a new location outside the model library.")

  // Keep unrelated user files out of migration and cleanup.
  static func inventory(_ root: URL) throws -> [String: Int64] {
    let fm = FileManager.default
    var files = [String: Int64]()
    func scan(_ dir: URL, _ prefix: String) throws {
      let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
      for url in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys)) {
        let name = url.lastPathComponent
        if name.hasPrefix(".") { continue }
        if prefix.isEmpty && !["blobs", "manifests", "manifests-v2", "metadata"].contains(name) { continue }
        let path = prefix + name
        let info = try url.resourceValues(forKeys: keys)
        if info.isSymbolicLink == true {
          // Ollama v2 tags are relative links to a JSON blob already counted below.
          let link = try fm.destinationOfSymbolicLink(atPath: url.path)
          guard path.hasPrefix("manifests-v2/"),
                link.range(of: #"^(\.\./)+blobs/sha256-[a-f0-9]{64}$"#, options: .regularExpression) != nil,
                url.resolvingSymlinksInPath().deletingLastPathComponent().path ==
                  root.resolvingSymlinksInPath().appendingPathComponent("blobs").path
          else { throw MarginError("模型目录包含不支持的链接。 / Unsupported model library link.") }
          files[path] = 0
          continue
        }
        if info.isDirectory == true {
          try scan(url, path + "/")
        } else if info.isRegularFile == true,
                  path.hasPrefix("manifests/") || path.hasPrefix("manifests-v2/") ||
                  path.range(of: #"^(blobs|metadata)/sha256-[0-9a-f]{64}(\.json|-partial(-[0-9]+)?)?$"#,
                             options: .regularExpression) != nil {
          files[path] = Int64(info.fileSize ?? 0)
        }
      }
    }
    try scan(root, "")
    return files
  }

  static func hash(_ url: URL, gguf: Bool = false) throws -> String {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var sha = SHA256()
    var first = true
    while let data = try file.read(upToCount: 4 * 1024 * 1024), !data.isEmpty {
      if first && gguf && !data.starts(with: "GGUF".utf8) { throw invalidModel }
      first = false
      sha.update(data: data)
    }
    if first && gguf { throw invalidModel }
    return sha.finalize().map { String(format: "%02x", $0) }.joined()
  }

  static let invalidModel = MarginError("请选择完整的单文件 GGUF 模型。 / Select a complete single-file GGUF model.")

  static func copy(from source: URL, to target: URL) throws {
    let fm = FileManager.default
    let parent = target.deletingLastPathComponent().resolvingSymlinksInPath()
    let src = source.resolvingSymlinksInPath()
    var relation = FileManager.URLRelationship.other
    try fm.getRelationship(&relation, ofDirectoryAt: src, toItemAt: parent)
    guard parent.path != src.path, !parent.path.hasPrefix(src.path + "/"),
          relation == .other else { throw conflict }
    let reuse = fm.fileExists(atPath: target.path)
    if reuse {
      guard try target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
            try fm.contentsOfDirectory(atPath: target.path).allSatisfy({
              [".DS_Store", "blobs", "manifests", "manifests-v2", "metadata"].contains($0)
            }), try inventory(target).isEmpty else { throw conflict }
      removeEmptyDirectories(in: target)
    }
    let staging = parent.appendingPathComponent(".margin-" + UUID().uuidString)
    try fm.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: staging) }
    for (path, _) in try inventory(source) {
      let input = source.appendingPathComponent(path)
      let output = staging.appendingPathComponent(path)
      try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
      try fm.copyItem(at: input, to: output)
      if try input.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
        guard try fm.destinationOfSymbolicLink(atPath: input.path) ==
          fm.destinationOfSymbolicLink(atPath: output.path) else { throw conflict }
        continue
      }
      guard try hash(input) == hash(output) else {
        throw MarginError("文件校验失败，原目录已保留。 / Verification failed. Original files kept.")
      }
    }
    if reuse {
      let paths = try fm.contentsOfDirectory(atPath: staging.path)
      guard paths.allSatisfy({ !fm.fileExists(atPath: target.appendingPathComponent($0).path) }) else { throw conflict }
      for path in paths {
        try fm.moveItem(at: staging.appendingPathComponent(path), to: target.appendingPathComponent(path))
      }
    } else {
      try fm.moveItem(at: staging, to: target)
    }
  }

  static func removeOriginals(from source: URL, copiedTo target: URL) throws {
    let files = try inventory(source)
    let copies = try inventory(target)
    guard files.allSatisfy({ copies[$0.key] == $0.value }) else {
      throw MarginError("校验后文件发生变化，保留了原副本。 / Files changed after verification. Originals kept.")
    }
    for path in files.keys.sorted(by: >) {
      try FileManager.default.removeItem(at: source.appendingPathComponent(path))
    }
    removeEmptyDirectories(in: source)
    _ = rmdir(source.path)
  }

  private static func removeEmptyDirectories(in root: URL) {
    func prune(_ folder: URL) {
      guard let info = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            info.isDirectory == true, info.isSymbolicLink != true else { return }
      let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      for child in children ?? [] { prune(child) }
      _ = rmdir(folder.path)
    }
    for name in ["blobs", "manifests", "manifests-v2", "metadata"] {
      prune(root.appendingPathComponent(name))
    }
  }
}

extension Reader {
  func updateModelSize() async {
    let folder = client.engine.folder
    let size = await Task.detached(priority: .utility) {
      try? ModelFiles.inventory(folder).values.reduce(Int64(0), +)
    }.value
    if folder == client.engine.folder { modelBytes = size }
  }

  private func storageJob(_ title: String, operation: @escaping @MainActor () async throws -> Void) {
    guard prefs.builtIn == true, !managingModels else { return }
    storageOperation = title
    modelError = ""
    Task {
      defer { storageOperation = "" }
      do { try await operation() }
      catch { modelError = error.localizedDescription }
      await refreshModels()
    }
  }

  func moveModels(to target: URL) {
    storageJob(t("Moving and verifying models…", "正在迁移并校验模型…")) { [self] in
      let before = try await client.models(client.endpoint(prefs))
      try await client.engine.relocate(to: target) {
        let after = try await self.client.models(self.client.endpoint(self.prefs))
        guard before == after else {
          throw MarginError("模型列表校验失败，保留原目录。 / Model verification failed. Original files kept.")
        }
      }
    }
  }

  func importModel(_ url: URL) {
    storageJob(t("Checking and importing GGUF…", "正在校验并导入 GGUF…")) { [self] in
      let name = try await client.importGGUF(url)
      if prefs.model.isEmpty { prefs.model = name }
    }
  }

  func clearModels() {
    let names = models.map(\.name)
    storageJob(t("Removing built-in models…", "正在清空内置模型…")) { [self] in
      for name in names { try await client.deleteModel(name) }
      try await client.engine.pruneUnusedFiles()
      prefs.model = ""
      prefs.internalModel = nil
    }
  }
}

struct ModelStorageSettings: View {
  @ObservedObject var m: Reader
  @State private var confirmClear = false
  @State private var destination: URL?
  private var engine: BuiltinEngine { m.client.engine }

  var body: some View {
    Section(m.t("Built-in model storage", "内置模型存储")) {
      LabeledContent(m.t("Total file size", "文件总大小"),
                     value: m.modelBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
      Text(engine.folder.path).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button(m.t("Show in Finder", "在访达中打开")) { NSWorkspace.shared.open(engine.folder) }
        Button(m.t("Change…", "更改位置…")) {
          let panel = NSOpenPanel()
          panel.canChooseDirectories = true
          panel.canChooseFiles = false
          panel.canCreateDirectories = true
          panel.prompt = m.t("Choose", "选择")
          if panel.runModal() == .OK { destination = panel.url?.appendingPathComponent("Margin Models", isDirectory: true) }
        }
        if engine.customFolder != nil {
          Button(m.t("Restore default", "恢复默认")) { destination = engine.defaultFolder }
        }
      }.disabled(m.managingModels)
        .alert(m.t("Move built-in models?", "迁移内置模型？"),
               isPresented: Binding(get: { destination != nil }, set: { if !$0 { destination = nil } }),
               presenting: destination) { url in
          Button(m.t("Move", "迁移")) { m.moveModels(to: url) }
          Button(m.t("Cancel", "取消"), role: .cancel) {}
        } message: { url in
          Text(m.t("This stops built-in inference and moves verified model files to", "将停止内置推理，复制并校验后移除旧副本。目标位置") + "\n" + url.path)
        }
      HStack {
        Button(m.t("Import GGUF…", "导入模型文件…")) {
          let panel = NSOpenPanel()
          panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
          panel.prompt = m.t("Import", "导入")
          if panel.runModal() == .OK, let url = panel.url { m.importModel(url) }
        }
        Spacer()
        Button(m.t("Clear all…", "清空内置模型…"), role: .destructive) { confirmClear = true }
          .disabled(m.models.isEmpty && (m.modelBytes ?? 0) == 0)
      }.disabled(m.managingModels)
        .alert(m.t("Delete all \(m.models.count) built-in models?", "删除全部 \(m.models.count) 个内置模型？"),
               isPresented: $confirmClear) {
          Button(m.t("Delete all", "全部删除"), role: .destructive) { m.clearModels() }
          Button(m.t("Cancel", "取消"), role: .cancel) {}
        } message: {
          Text(m.t("This cannot be undone. Original GGUF files, external Ollama and study data are kept.",
                   "此操作无法撤销。保留导入源文件、外部 Ollama 模型和学习数据。"))
        }
      if !m.storageOperation.isEmpty {
        HStack { ProgressView().controlSize(.small); Text(m.storageOperation) }
      }
      Text(m.t("Import a single GGUF file locally. Clear models before uninstalling to free space.",
               "支持本地导入单文件 GGUF。卸载应用不会删除模型，如需释放空间，请先清空。"))
        .font(.caption).foregroundStyle(.secondary)
    }
  }
}
