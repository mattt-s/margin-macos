import Foundation

final class Kokoro {
  static let voices: Set<String> = [
    "af_heart", "af_bella", "am_michael", "bf_emma", "bf_isabella", "bm_george",
  ]
  private let directory: URL
  private let handle: OpaquePointer
  private let vocabulary: [String: Int64]
  private var embeddings: [String: Data] = [:]

  init(directory: URL) throws {
    self.directory = directory
    let tokenizer = try Data(contentsOf: directory.appendingPathComponent("tokenizer.json"))
    guard let root = try JSONSerialization.jsonObject(with: tokenizer) as? [String: Any],
      let graph = root["model"] as? [String: Any],
      let vocab = graph["vocab"] as? [String: Int64],
      kokoro_phonemizer_init(directory.path) != 0,
      let model = kokoro_open(directory.appendingPathComponent("model.onnx").path)
    else { throw SynthesisError.initializationFailed }
    vocabulary = vocab
    handle = model
  }

  deinit { kokoro_close(handle) }

  func tokens(for raw: String, british: Bool) throws -> [Int64] {
    var text = Currency.expanded(raw, british: british)
    let replacements = [
      "’": "'", "‘": "'", "“": "\"", "”": "\"", "(": "«", ")": "»",
      "。": ". ", "！": "! ", "，": ", ", "？": "? ", "：": ": ", "；": "; ",
    ]
    for (from, to) in replacements { text = text.replacingOccurrences(of: from, with: to) }
    let punctuation = try NSRegularExpression(pattern: #"\s*[;:,.!?¡¿—…"«»{}\[\]]+\s*"#)
    var ipa = ""
    func appendPhonemes(_ segment: Substring) throws {
      guard !segment.isEmpty else { return }
      guard let output = kokoro_phonemize(String(segment), british ? "en" : "en-us")
      else { throw SynthesisError.generationFailed }
      defer { free(output) }
      ipa += String(cString: output)
    }
    var cursor = text.startIndex
    for match in punctuation.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
      guard let range = Range(match.range, in: text) else { continue }
      try appendPhonemes(text[cursor..<range.lowerBound])
      ipa += text[range]
      cursor = range.upperBound
    }
    try appendPhonemes(text[cursor...])
    for (from, to) in [("ʲ", "j"), ("r", "ɹ"), ("x", "k"), ("ɬ", "l")] {
      ipa = ipa.replacingOccurrences(of: from, with: to)
    }
    if !british {
      ipa = ipa.replacingOccurrences(
        of: #"(?<=nˈaɪn)ti(?!ː)"#, with: "di", options: .regularExpression)
    }
    return ipa.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.compactMap {
      vocabulary[String($0)]
    }
  }

  func generate(_ job: SpeechJob) throws {
    guard Self.voices.contains(job.voice), [0.75, 1, 1.25].contains(job.speed),
      !job.text.isEmpty, job.text.utf16.count <= 1000, !job.text.contains("\0")
    else { throw SynthesisError.invalidRequest }
    let phonemes = try tokens(for: job.text, british: job.voice.hasPrefix("b"))
    guard !phonemes.isEmpty else { throw SynthesisError.generationFailed }
    let voice: Data
    if let cached = embeddings[job.voice] {
      voice = cached
    } else {
      voice = try Data(contentsOf: directory.appendingPathComponent("voices/\(job.voice).bin"))
      guard voice.count == 510 * 256 * 4 else { throw SynthesisError.initializationFailed }
      embeddings[job.voice] = voice
    }

    var pcm = Data()
    var remaining = phonemes[...]
    while !remaining.isEmpty {
      let limit = remaining.prefix(510)
      let split = remaining.count > 510 ? limit.lastIndex(of: vocabulary[" "] ?? -1) : nil
      let chunk = split.map { remaining[..<$0] } ?? limit
      let used = chunk.isEmpty ? limit : chunk
      let offset = 256 * used.count
      // The original runtime selects the row indexed by the number of unpadded tokens.
      let row = min(offset, 509 * 256)
      var style = voice.withUnsafeBytes { buffer in
        (row..<row + 256).map { buffer.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }
      }
      var input = [Int64(0)] + used + [0]
      var samples = 0
      guard let audio = kokoro_run(handle, &input, input.count, &style, job.speed, &samples)
      else { throw SynthesisError.generationFailed }
      defer { free(audio) }
      let decoded = UnsafeBufferPointer(start: audio, count: samples).map { sample -> Int16 in
        guard sample.isFinite else { return 0 }
        let bounded = min(1, max(-1, sample))
        return Int16(bounded * (bounded < 0 ? 32768 : 32767)).littleEndian
      }
      decoded.withUnsafeBytes { pcm.append(contentsOf: $0) }
      remaining = remaining.dropFirst(used.count)
      if remaining.first == vocabulary[" "] { remaining = remaining.dropFirst() }
    }
    guard !pcm.isEmpty, pcm.count <= Int(UInt32.max) - 36 else {
      throw SynthesisError.generationFailed
    }
    var wav = Data("RIFF".utf8)
    func append<T: FixedWidthInteger>(_ value: T) {
      var little = value.littleEndian
      withUnsafeBytes(of: &little) { wav.append(contentsOf: $0) }
    }
    append(UInt32(pcm.count + 36))
    wav.append(contentsOf: "WAVEfmt ".utf8)
    append(UInt32(16))
    append(UInt16(1))
    append(UInt16(1))
    append(UInt32(24000))
    append(UInt32(48000))
    append(UInt16(2))
    append(UInt16(16))
    wav.append(contentsOf: "data".utf8)
    append(UInt32(pcm.count))
    wav.append(pcm)
    try wav.write(to: URL(fileURLWithPath: job.id.uuidString + ".wav"), options: .atomic)
  }
}
