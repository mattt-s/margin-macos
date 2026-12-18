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
  private struct StudyQueue {
    let sentences: [String]
    let folder: URL
    let isPassage: Bool
    var index: Int
    var playbackStart: Int?
  }
  private var queue: StudyQueue?
  enum PassageRate: Float {
    case slow = 0.8, normal = 1, fast = 1.2
  }
  @Published var passageRate = PassageRate(rawValue: UserDefaults.standard.float(forKey: "passageRate")) ?? .normal {
    didSet {
      UserDefaults.standard.set(passageRate.rawValue, forKey: "passageRate")
      if queue?.isPassage == true { player?.rate = passageRate.rawValue }
    }
  }
  @Published private(set) var studyIndex: Int?
  @Published private(set) var preparing = false
  @Published private(set) var paused = false
  @Published private(set) var playingIndex: Int?
  private var destination: URL?
  private var recording = Data()
  private var sentenceStarts: [TimeInterval] = []
  private var playbackTimer: Timer?
  var elapsed: TimeInterval { player?.currentTime ?? 0 }
  var duration: TimeInterval { player?.duration ?? 0 }
  private(set) var waveform = [CGFloat]()
  var repeatSentence = false {
    didSet { if queue?.isPassage == true && queue?.playbackStart == nil { player?.numberOfLoops = repeatSentence ? -1 : 0 } }
  }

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
          self.stop()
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
          if self.queue == nil {
            try? self.cache.put("audio", job.key, job.text, wav, job.epoch, self.preferences())
          }
          try self.receive(wav)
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
    start(text)
  }

  func studyAudio(_ sentences: [String], folder: URL, isPassage: Bool, sentence: Int? = nil, startingAt start: Int = 0) {
    stop()
    error = ""
    let first = sentence ?? 0
    guard sentences.indices.contains(first), sentences.indices.contains(start) else { return }
    queue = StudyQueue(sentences: sentences, folder: folder, isPassage: isPassage, index: first,
                       playbackStart: isPassage && sentence == nil ? start : nil)
    preparing = sentence == nil && sentences.count > 1
    startStudySentence()
  }

  func togglePause() {
    guard queue != nil else { return }
    paused.toggle()
    guard let player else { return }
    if paused {
      player.pause()
    } else if player.play() {
      playingIndex = studyIndex
    } else {
      error = "Audio playback failed."
      stop()
    }
  }

  func jump(_ sentences: [String], folder: URL, to index: Int) {
    guard sentences.indices.contains(index) else { return }
    guard let queue, queue.playbackStart != nil, queue.sentences == sentences, queue.folder == folder else {
      studyAudio(sentences, folder: folder, isPassage: true, startingAt: index)
      return
    }
    if preparing { self.queue?.playbackStart = index; paused = false; return }
    guard let player else { return }
    player.currentTime = sentenceStarts.isEmpty ? 0 : sentenceStarts[index]
    studyIndex = index
    playingIndex = index
    active = queue.sentences[index]
    if paused { togglePause() }
    else if !player.isPlaying { _ = player.play() }
  }

  func stopStudy() {
    if queue != nil { stop() }
  }

  /// Stops a pronunciation started from the input panel but leaves passage and dictation playback running.
  func stopPronunciation() {
    if queue == nil { stop() }
  }

  private func startStudySentence() {
    guard let queue else { return }
    studyIndex = queue.index
    start(queue.sentences[queue.index])
  }

  private func receive(_ wav: Data) throws {
    if preparing && !validRecording(wav) { throw MarginError("Invalid speech audio.") }
    if let destination { try wav.write(to: destination, options: .atomic) }
    destination = nil
    guard preparing, let queue else {
      try play(wav)
      return
    }

    // Kokoro writes 24 kHz mono Int16 PCM with a fixed 44-byte WAV header.
    if recording.isEmpty { recording.append(wav.prefix(44)) }
    sentenceStarts.append(Double(recording.count - 44) / 48_000)
    recording.append(wav.dropFirst(44))
    if queue.index + 1 < queue.sentences.count {
      self.queue?.index += 1
      startStudySentence()
      return
    }
    let size = recording.count
    guard size - 8 <= UInt32.max else { throw MarginError("Audio too long.") }
    for (offset, length) in [(4, size - 8), (40, size - 44)] {
      withUnsafeBytes(of: UInt32(length).littleEndian) {
        recording.replaceSubrange(offset..<(offset + 4), with: $0)
      }
    }
    preparing = false
    let first = queue.playbackStart ?? 0
    studyIndex = first
    active = queue.sentences[first]
    try play(recording)

    recording = Data()
    let clock = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.syncHighlight() }
    }
    playbackTimer = clock
    RunLoop.main.add(clock, forMode: .common)
  }

  private func syncHighlight() {
    guard let player, let queue, let current = playingIndex else { return }
    let time = player.currentTime
    var index = current
    while index + 1 < sentenceStarts.count && time >= sentenceStarts[index + 1] {
      index += 1
    }
    if index != current {
      playingIndex = index
      studyIndex = index
      active = queue.sentences[index]
    }
  }

  private func validRecording(_ data: Data) -> Bool {
    // Reject truncated or incompatible cached clips before concatenating.
    guard data.count > 44, data.count.isMultiple(of: 2),
          data.prefix(4).elementsEqual("RIFF".utf8),
          data[8..<16].elementsEqual("WAVEfmt ".utf8),
          data[36..<40].elementsEqual("data".utf8) else { return false }
    return data.withUnsafeBytes { bytes in
      bytes.loadUnaligned(fromByteOffset: 20, as: UInt32.self) == 0x00010001 &&
        bytes.loadUnaligned(fromByteOffset: 24, as: UInt32.self) == 24_000 &&
        bytes.loadUnaligned(fromByteOffset: 34, as: UInt16.self) == 16 &&
        bytes.loadUnaligned(fromByteOffset: 40, as: UInt32.self) == data.count - 44
    }
  }

  private static func audioKey(_ normalized: String, voice: String, speed: Double) -> String {
    CacheStore.key(["native-kokoro-web-fp32-v1", normalized, voice, speed])
  }

  static func vocabularyFiles(for text: String) -> [String] {
    let normalized = isWord(text) ? normalizedWord(text) : text
    return Preferences.voices.flatMap { voice in
      Preferences.speeds.map { "1-" + audioKey(normalized, voice: voice, speed: $0) + ".wav" }
    }
  }

  private func start(_ text: String) {
    guard !text.isEmpty, text.utf16.count <= 1000,
      text.range(of: "[a-zA-Z]", options: .regularExpression) != nil
    else {
      error = "Choose English text up to 1,000 characters."
      stop()
      return
    }
    timer?.invalidate()
    idleSince = nil
    active = text
    let p = preferences()
    let normalized = isWord(text) ? normalizedWord(text) : text
    let key = Self.audioKey(normalized, voice: p.voice, speed: p.speed)
    do {
      if let queue {
        try FileManager.default.createDirectory(at: queue.folder, withIntermediateDirectories: true)
        let file = queue.folder.appendingPathComponent("\(queue.index + 1)-\(key).wav")
        if FileManager.default.fileExists(atPath: file.path),
           let data = try? Data(contentsOf: file), validRecording(data) {
          try receive(data)
          return
        }
        destination = file
      } else if let wav = cache.get("audio", key, p) {
        try receive(wav)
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
    if queue?.isPassage == true {
      p.enableRate = true
      p.rate = passageRate.rawValue
    }
    if let queue, queue.isPassage {
      if let start = queue.playbackStart, sentenceStarts.indices.contains(start) {
        p.currentTime = sentenceStarts[start]
      } else if queue.playbackStart == nil {
        p.numberOfLoops = repeatSentence ? -1 : 0
        waveform = data.dropFirst(44).withUnsafeBytes { bytes in
          let samples = bytes.bindMemory(to: Int16.self)
          return (0..<90).map { i in
            let chunk = samples[(i * samples.count / 90)..<((i + 1) * samples.count / 90)]
            let peak = chunk.reduce(0) { max($0, abs(Int($1))) }
            return min(1, CGFloat(peak) / 16000)
          }
        }
      }
    }
    p.delegate = self
    player = p
    if paused { return }
    guard p.play() else { throw MarginError("Audio playback failed.") }
    playingIndex = studyIndex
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
    paused = false
    playbackTimer?.invalidate()
    playbackTimer = nil
    recording = Data()
    waveform = []
    sentenceStarts = []
    queue = nil
    destination = nil
    playingIndex = nil
    studyIndex = nil
    preparing = false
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
  var memoryBytes: Int64? { physicalMemory(process) }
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
