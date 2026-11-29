import AppKit

MainActor.assumeIsolated {
    Relocation.migrateLegacyDefaults()
    let app = NSApplication.shared
    let controller = AppController()
    app.delegate = controller
    withExtendedLifetime(controller) { app.run() }
}
