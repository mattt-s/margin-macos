import Foundation

// One cold synthesis per process, so the OS can report the lifetime peak.
struct ProbeError: Error, CustomStringConvertible {
  let description: String
  init(_ text: String) { description = text }
}

func synthesize() throws {
  let args = CommandLine.arguments
  let speakers: [String: Int32] = [
    "af_bella": 2, "af_heart": 3, "am_michael": 16,
    "bf_emma": 21, "bf_isabella": 22, "bm_george": 26,
  ]
  guard args.count == 6, let speaker = speakers[args[2]],
    let speed = Float(args[3]), [0.75, 1, 1.25].contains(speed)
  else {
    throw ProbeError("Expected model directory, Margin voice, speed, text, and output WAV path")
  }
  let directory = URL(fileURLWithPath: args[1])
  let british = args[2].hasPrefix("b")
  var strings: [UnsafeMutablePointer<CChar>] = []
  defer { for pointer in strings { free(pointer) } }
  func pin(_ value: String) throws -> UnsafePointer<CChar> {
    guard let pointer = strdup(value) else { throw ProbeError("Out of memory") }
    strings.append(pointer)
    return UnsafePointer(pointer)
  }
  var config = SherpaOnnxOfflineTtsConfig()
  config.model.num_threads = 2
  config.model.provider = try pin("cpu")
  config.model.kokoro.model = try pin(directory.appendingPathComponent("model.int8.onnx").path)
  config.model.kokoro.voices = try pin(directory.appendingPathComponent("voices.bin").path)
  config.model.kokoro.tokens = try pin(directory.appendingPathComponent("tokens.txt").path)
  config.model.kokoro.data_dir = try pin(directory.appendingPathComponent("espeak-ng-data").path)
  config.model.kokoro.lexicon = try pin(
    directory.appendingPathComponent(british ? "lexicon-gb-en.txt" : "lexicon-us-en.txt").path)
  config.model.kokoro.lang = try pin(british ? "en" : "en-us")
  config.model.kokoro.length_scale = 1
  config.max_num_sentences = 1
  let start = ProcessInfo.processInfo.systemUptime
  guard let engine = SherpaOnnxCreateOfflineTts(&config) else {
    throw ProbeError("Could not load Kokoro")
  }
  defer { SherpaOnnxDestroyOfflineTts(engine) }
  guard
    let audio = SherpaOnnxOfflineTtsGenerate(
      engine, Currency.expanded(args[4], british: british), speaker, speed)
  else {
    throw ProbeError("Synthesis failed")
  }
  defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio) }
  let wave = audio.pointee
  guard wave.n > 0, wave.sample_rate == 24000,
    SherpaOnnxWriteWave(wave.samples, wave.n, wave.sample_rate, args[5]) == 1
  else { throw ProbeError("Invalid audio or write failed") }
  var usage = rusage_info_v4()
  let result = withUnsafeMutablePointer(to: &usage) {
    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
      proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
    }
  }
  guard result == 0 else { throw ProbeError("Could not measure physical footprint") }
  print(
    "native_peak_bytes", usage.ri_lifetime_max_phys_footprint, "seconds",
    ProcessInfo.processInfo.systemUptime - start)
}
do { try synthesize() } catch {
  fputs("\(error)\n", stderr)
  exit(1)
}
