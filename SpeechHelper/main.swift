import Foundation

struct SpeechJob: Decodable {
  let id: UUID
  let text: String
  let voice: String
  let speed: Float
}
struct Reply: Encodable {
  let id: UUID?
  let error: String?
}

enum SynthesisError: String, Error { case invalidRequest, initializationFailed, generationFailed }

final class Kokoro {
  static let speakers: [String: Int32] = [
    "af_bella": 2, "af_heart": 3, "am_michael": 16, "bf_emma": 21, "bf_isabella": 22,
    "bm_george": 26,
  ]
  let british: Bool
  let handle: OpaquePointer
  private var strings: [UnsafeMutablePointer<CChar>] = []
  init(directory: URL, british: Bool) throws {
    self.british = british
    var pinned: [UnsafeMutablePointer<CChar>] = []
    func pin(_ s: String) throws -> UnsafePointer<CChar> {
      guard let ptr = strdup(s) else { throw SynthesisError.initializationFailed }
      pinned.append(ptr)
      return UnsafePointer(ptr)
    }
    do {
      var cfg = SherpaOnnxOfflineTtsConfig()
      cfg.model.num_threads = 2
      cfg.model.provider = try pin("cpu")
      cfg.max_num_sentences = 1
      cfg.model.kokoro.model = try pin(directory.appendingPathComponent("model.int8.onnx").path)
      cfg.model.kokoro.voices = try pin(directory.appendingPathComponent("voices.bin").path)
      cfg.model.kokoro.tokens = try pin(directory.appendingPathComponent("tokens.txt").path)
      cfg.model.kokoro.lexicon = try pin(
        directory.appendingPathComponent(british ? "lexicon-gb-en.txt" : "lexicon-us-en.txt").path)
      cfg.model.kokoro.data_dir = try pin(directory.appendingPathComponent("espeak-ng-data").path)
      cfg.model.kokoro.lang = try pin(british ? "en" : "en-us")
      cfg.model.kokoro.length_scale = 1
      guard let engine = SherpaOnnxCreateOfflineTts(&cfg) else {
        throw SynthesisError.initializationFailed
      }
      handle = engine
      strings = pinned
    } catch {
      pinned.forEach { free($0) }
      throw error
    }
  }
  deinit {
    SherpaOnnxDestroyOfflineTts(handle)
    strings.forEach { free($0) }
  }
  func generate(_ job: SpeechJob) throws {
    guard let speaker = Self.speakers[job.voice], [0.75, 1, 1.25].contains(job.speed),
      !job.text.isEmpty, job.text.utf16.count <= 1000
    else { throw SynthesisError.invalidRequest }
    let text = Currency.expanded(job.text, british: british)
    guard let audio = SherpaOnnxOfflineTtsGenerate(handle, text, speaker, job.speed) else {
      throw SynthesisError.generationFailed
    }
    defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio) }
    let wave = audio.pointee
    guard wave.n > 0, wave.sample_rate == 24000,
      SherpaOnnxWriteWave(wave.samples, wave.n, wave.sample_rate, job.id.uuidString + ".wav") == 1
    else { throw SynthesisError.generationFailed }
  }
}
guard CommandLine.arguments.count == 2 else { exit(2) }
let modelDirectory = URL(fileURLWithPath: CommandLine.arguments[1])
var engine: Kokoro?
while let line = readLine() {
  autoreleasepool {
    var id: UUID?
    do {
      let job = try JSONDecoder().decode(SpeechJob.self, from: Data(line.utf8))
      id = job.id
      let british = job.voice.hasPrefix("b")
      if engine?.british != british {
        engine = nil
        engine = try Kokoro(directory: modelDirectory, british: british)
      }
      try engine!.generate(job)
      emit(Reply(id: id, error: nil))
    } catch { emit(Reply(id: id, error: String(describing: error))) }
  }
}
func emit(_ reply: Reply) {
  if var data = try? JSONEncoder().encode(reply) {
    data.append(10)
    FileHandle.standardOutput.write(data)
  }
}
