import AppKit

MainActor.assumeIsolated {
  signal(SIGPIPE, SIG_IGN)
  let application = NSApplication.shared
  application.setActivationPolicy(.accessory)
  do {
    guard let identifier = Bundle.main.bundleIdentifier else {
      throw MarginError("Margin is missing its application identifier.")
    }
    let directory = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    )
    .appendingPathComponent(identifier)
    let cache = try CacheStore(directory: directory)
    let model = Reader(cache: cache)
    let delegate = AppDelegate(model: model)
    application.delegate = delegate
    Task { await model.detectEngine() }
    withExtendedLifetime(delegate) { application.run() }
  } catch { NSAlert(error: error).runModal() }

}
