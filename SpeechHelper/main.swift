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

guard CommandLine.arguments.count == 2 else { exit(2) }
let modelDirectory = URL(fileURLWithPath: CommandLine.arguments[1])
var engine: Kokoro?
while let line = readLine() {
  autoreleasepool {
    var id: UUID?
    do {
      let job = try JSONDecoder().decode(SpeechJob.self, from: Data(line.utf8))
      id = job.id
      if engine == nil { engine = try Kokoro(directory: modelDirectory) }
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
