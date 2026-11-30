import AppKit

@MainActor
enum Relocation {
    private static let legacyDomain = "com.user.enclosure-bar"
    private static let migratedKey = "MigratedLegacyDefaults"
    private static let skipMoveKey = "SkipMoveToApplications"

    static func migrateLegacyDefaults() {
        let defaults = UserDefaults.standard
        guard Bundle.main.bundleIdentifier != legacyDomain else { return }
        if !defaults.bool(forKey: migratedKey), let legacy = UserDefaults(suiteName: legacyDomain) {
            for key in ["EnclosureSelection.v2", "HasChosenItems", "ShowStatusIcon", "StatusIconStyle", "SkipHiddenIconNotice"]
            where defaults.object(forKey: key) == nil {
                if let value = legacy.object(forKey: key) { defaults.set(value, forKey: key) }
            }
            defaults.set(true, forKey: migratedKey)
        }
        // Clearing a domain can leave an empty .plist behind.
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(legacyDomain).plist")
        guard defaults.bool(forKey: migratedKey), FileManager.default.fileExists(atPath: file.path) else { return }
        defaults.removePersistentDomain(forName: legacyDomain)
        try? FileManager.default.removeItem(at: file)
    }

    enum Outcome { case staying, relaunching }

    static func offerMoveToApplications() -> Outcome {
        let source = Bundle.main.bundleURL
        guard !RuntimeVisibility.isInApplicationsFolder(source), !UserDefaults.standard.bool(forKey: skipMoveKey) else { return .staying }
        let alert = NSAlert()
        alert.messageText = "Move Enclosure Bar to Applications?"
        alert.informativeText = "Enclosure Bar has to run from the Applications folder to hide menu bar items. It will reopen from there."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        alert.showsSuppressionButton = true
        EBActivateApp()
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: skipMoveKey) }
        guard response == .alertFirstButtonReturn else { return .staying }

        let destination = URL(fileURLWithPath: "/Applications").appendingPathComponent(source.lastPathComponent)
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.trashItem(at: destination, resultingItemURL: nil)
            }
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            let failure = NSAlert()
            failure.messageText = "Couldn’t move Enclosure Bar"
            failure.informativeText = "\(error.localizedDescription)\n\nDrag Enclosure Bar into the Applications folder in Finder, then open it from there."
            failure.runModal()
            return .staying
        }
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$1\"", "relaunch", destination.path]
        try? relaunch.run()
        NSApp.terminate(nil)
        return .relaunching
    }
}
