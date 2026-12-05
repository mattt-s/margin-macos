import AVFoundation
import AppKit

@MainActor final class Speech: NSObject, ObservableObject, AVAudioPlayerDelegate {
  @Published private(set) var loaded = false
  @Published private(set) var active: String?
  @Published var error = ""
  private var process: Process?, input: FileHandle?, player: AVAudioPlayer?,
    timer: Timer?, idleSince: Date?
  private struct Pending {
    let id: UUID
    let key: String
    let text: String
    let epoch: Int
  }
  private var pending: Pending?
  let cache: CacheStore
  var preferences: () -> Preferences
  init(cache: CacheStore, preferences: @escaping () -> Preferences) {
    self.cache = cache
    self.preferences = preferences
  }
  private func launch() throws {
    if process?.isRunning == true { return }
    guard let resources = Bundle.main.resourceURL,
      let bin = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(
        "MarginSpeech")
    else { throw MarginError("Missing speech helper.") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let child = Process()
    let stdin = Pipe()
    let stdout = Pipe()
    child.executableURL = bin
    child.arguments = [resources.appendingPathComponent("Kokoro").path]
    child.currentDirectoryURL = dir
    child.standardInput = stdin
    child.standardOutput = stdout
    child.terminationHandler = { [weak self] proc in
      Task { @MainActor in
        defer { try? FileManager.default.removeItem(at: dir) }
        guard let self, self.process === proc else { return }
        let interrupted = self.pending != nil
        self.process = nil
        self.input = nil
        self.loaded = false
        self.pending = nil
        if interrupted {
          self.active = nil
          self.error = "Speech helper exited before finishing."
        }
      }
    }
    do { try child.run() } catch {
      try? FileManager.default.removeItem(at: dir)
      throw error
    }
    process = child
    input = stdin.fileHandleForWriting
    Task { [weak self] in
      do {
        for try await line in stdout.fileHandleForReading.bytes.lines {
          guard let self, self.process === child, let job = self.pending else { continue }
          let reply = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
          guard reply?["id"] as? String == job.id.uuidString else {
            throw MarginError("Invalid speech response.")
          }
          self.pending = nil
          if let e = reply?["error"] as? String { throw MarginError(e) }
          let url = dir.appendingPathComponent(job.id.uuidString + ".wav")
          let wav = try Data(contentsOf: url)
          try? FileManager.default.removeItem(at: url)
          self.loaded = true
          try? self.cache.put("audio", job.key, job.text, wav, job.epoch, self.preferences())
          try self.play(wav)
        }
      } catch {
        if let self, self.process === child {
          self.error = error.localizedDescription
          self.stop()
          self.releaseHelper()
        }
      }
    }
  }
  func speak(_ raw: String) {
    let text = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    if active == text {
      stop()
      return
    }
    stop()
    error = ""
    guard !text.isEmpty, text.utf16.count <= 1000,
      text.range(of: "[a-zA-Z]", options: .regularExpression) != nil
    else {
      error = "Choose English text up to 1,000 characters."
      return
    }
    timer?.invalidate()
    idleSince = nil
    active = text
    let p = preferences()
    let normalized = isWord(text) ? normalizedWord(text) : text
    let key = CacheStore.key(["native-kokoro-v1-currency1", normalized, p.voice, p.speed])
    do {
      if let wav = cache.get("audio", key, p) {
        try play(wav)
        return
      }
      // Previously generated WAV files can still be played without synthesis.
      let legacy = CacheStore.key([
        "onnx-community/Kokoro-82M-v1.0-ONNX", "4685882", normalized, p.voice, p.speed,
      ])
      if let wav = cache.get("audio", legacy, p) {
        try play(wav)
        return
      }
      try launch()
      let id = UUID()
      pending = Pending(id: id, key: key, text: normalized, epoch: cache.epoch["audio"]!)
      var msg = try JSONSerialization.data(withJSONObject: [
        "id": id.uuidString, "text": normalized, "voice": p.voice, "speed": p.speed,
      ])
      msg.append(10)
      try input!.write(contentsOf: msg)
    } catch {
      self.error = error.localizedDescription
      stop()
    }
  }
  private func play(_ data: Data) throws {
    let p = try AVAudioPlayer(data: data)
    p.delegate = self
    player = p
    guard p.play() else { throw MarginError("Audio playback failed.") }
  }
  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor in
      if self.player === player {
        if !flag { self.error = "Playback failed." }
        self.stop()
      }
    }
  }
  nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    Task { @MainActor in
      if self.player === player {
        self.error = "Cannot decode audio."
        self.stop()
      }
    }
  }
  func stop() {
    player?.stop()
    player = nil
    active = nil
    if pending != nil { releaseHelper() }
    if process != nil && idleSince == nil { idleSince = Date() }
    checkIdle()
  }
  func releaseHelper() {
    timer?.invalidate()
    timer = nil
    idleSince = nil
    pending = nil
    loaded = false
    try? input?.close()
    input = nil
    let child = process
    process = nil
    if child?.isRunning == true { child?.terminate() }
  }
  var releaseAt: Date? {
    guard active == nil, process != nil else { return nil }
    return idleSince?.addingTimeInterval(preferences().speechIdleMinutes * 60)
  }
  func checkIdle() {
    timer?.invalidate()
    timer = nil
    guard process != nil, active == nil, let idleSince else { return }
    let deadline = idleSince.addingTimeInterval(preferences().speechIdleMinutes * 60)
    if deadline <= Date() {
      releaseHelper()
      return
    }
    let t = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
      Task { @MainActor in self?.checkIdle() }
    }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }
}
