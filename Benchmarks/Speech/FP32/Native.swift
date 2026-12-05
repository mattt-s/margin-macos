import Foundation

struct Inputs: Decodable { var tokens: [Int64] }
@main struct Probe {
  static func main() throws {
    let args = CommandLine.arguments
    guard args.count == 5 else {
      fputs("Usage: native-fp32 MODEL INPUTS VOICE OUTPUT.f32\n", stderr)
      exit(2)
    }
    var ids = try JSONDecoder().decode(
      Inputs.self, from: Data(contentsOf: URL(fileURLWithPath: args[2]))
    ).tokens
    let data = try Data(contentsOf: URL(fileURLWithPath: args[3]))
    guard !ids.isEmpty, ids.count <= 512, data.count == 510 * 256 * 4 else {
      fputs("Invalid token sequence or voice embedding.\n", stderr)
      exit(2)
    }
    let offset = 256 * min(max(ids.count - 2, 0), 509)
    var style = data.withUnsafeBytes { ptr in
      (offset..<offset + 256).map { ptr.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }
    }
    var speed: Float = 1
    let started = ProcessInfo.processInfo.systemUptime
    guard infer(args[1], &ids, Int32(ids.count), &style, &speed, args[4]) == 0 else { exit(1) }
    var usage = rusage_info_v4()
    let rc = withUnsafeMutablePointer(to: &usage) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
      }
    }
    if rc == 0 { print("Peak physical bytes:", usage.ri_lifetime_max_phys_footprint) }
    print("Elapsed seconds:", ProcessInfo.processInfo.systemUptime - started)
  }
}
