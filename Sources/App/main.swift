import AppKit

if let command = CommandLine.arguments.dropFirst().first, ["mcp", "ctl"].contains(command) {
    do { try AgentCLI.run(Array(CommandLine.arguments.dropFirst())); exit(0) }
    catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(1)
    }
}

// LaunchServices gives this process the installed bundle's privacy identity.
if CommandLine.arguments.dropFirst().contains("--check-permissions") {
    print("Accessibility=\(Permissions.accessibility) ScreenRecording=\(Permissions.screenCapture)")
    exit(0)
}

MainActor.assumeIsolated {
    let launchStart = ProcessInfo.processInfo.systemUptime
    Relocation.migrateLegacyDefaults()
    let app = NSApplication.shared
    let controller = AppController()
    controller.launchStart = launchStart
    app.delegate = controller
    withExtendedLifetime(controller) { app.run() }
}
