import AppKit

MainActor.assumeIsolated {
  signal(SIGPIPE, SIG_IGN)
  let application = NSApplication.shared
  application.setActivationPolicy(.accessory)
  do {
    let directory = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    )
    .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.margin.dev")
    let cache = try CacheStore(directory: directory)
    let model = Reader(cache: cache)
    let delegate = AppDelegate(model: model)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
  } catch { NSAlert(error: error).runModal() }

}
