import AppKit

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "--help" || arguments.first == "-h" {
    print("Usage: enclosure-bar [mcp | ctl COMMAND | agents COMMAND | update]\n" + AgentSetupCLI.help + "\n" + UpdateCLI.help)
    exit(0)
}
if arguments.first == "agents" || arguments.first == "update" {
    do {
        let options = Array(arguments.dropFirst())
        if arguments.first == "update" {
            try MainActor.assumeIsolated { try UpdateCLI.run(options) }
            exit(0)
        }
        exit(try AgentSetupCLI.run(options) ? 0 : 1)
    }
    catch {
        if arguments.contains("--json") {
            try? JSONLines.send(["error": error.localizedDescription], to: STDOUT_FILENO)
        } else {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        }
        exit(1)
    }
}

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
