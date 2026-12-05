import AppKit

MainActor.assumeIsolated {
    let launchStart = ProcessInfo.processInfo.systemUptime
    Relocation.migrateLegacyDefaults()
    let app = NSApplication.shared
    let controller = AppController()
    controller.launchStart = launchStart
    app.delegate = controller
    withExtendedLifetime(controller) { app.run() }
}
