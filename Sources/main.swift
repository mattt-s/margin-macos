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
    let defaults = UserDefaults.standard
    if defaults.integer(forKey: "assetPort") != 0
      && !defaults.bool(forKey: "nativeMigrationCompleted")
    {
      let url = Bundle.main.builtInPlugInsURL!.appendingPathComponent("LegacyImporter.dylib")
      guard let library = dlopen(url.path, RTLD_LOCAL | RTLD_NOW),
        let symbol = dlsym(library, "margin_import_legacy")
      else { throw MarginError("Missing upgrade importer.") }
      let migrate = unsafeBitCast(symbol, to: (@convention(c) (UnsafePointer<CChar>) -> Int32).self)
      guard migrate(directory.path) == 0 else {
        throw MarginError(
          "Could not migrate existing Margin data. Close the old app and reopen Margin to retry.")
      }
      defaults.set(true, forKey: "nativeMigrationCompleted")
    }
    let cache = try CacheStore(directory: directory)
    let model = Reader(cache: cache)
    let delegate = AppDelegate(model: model)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
  } catch { NSAlert(error: error).runModal() }

}
