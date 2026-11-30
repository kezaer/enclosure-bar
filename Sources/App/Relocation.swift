import AppKit

/// One-time moves that happen before the app starts its normal work.
@MainActor
enum Relocation {
    private static let legacyDomain = "com.user.enclosure-bar"
    private static let migratedKey = "MigratedLegacyDefaults"
    private static let skipMoveKey = "SkipMoveToApplications"

    /// Copies preferences saved under the pre-release bundle identifier. The
    /// saved selection includes the switches that build turned off, so they are
    /// still restored on quit.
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
        // Then remove the old domain and its file: clearing the domain alone can
        // leave an empty .plist behind.
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(legacyDomain).plist")
        guard defaults.bool(forKey: migratedKey), FileManager.default.fileExists(atPath: file.path) else { return }
        defaults.removePersistentDomain(forName: legacyDomain)
        try? FileManager.default.removeItem(at: file)
    }

    /// Offers to move the app into /Applications when it runs from elsewhere
    /// (e.g. straight from Downloads). macOS only honors the hiding allow-list
    /// for apps in an Applications folder. Returns true if the app is relaunching.
    static func offerMoveToApplications() -> Bool {
        let source = Bundle.main.bundleURL
        guard !RuntimeVisibility.isInApplicationsFolder(source), !UserDefaults.standard.bool(forKey: skipMoveKey) else { return false }
        let alert = NSAlert()
        alert.messageText = "Move Enclosure Bar to Applications?"
        alert.informativeText = "Enclosure Bar has to run from the Applications folder to hide menu bar items. It will reopen from there."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        alert.showsSuppressionButton = true
        EBActivateApp()
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: skipMoveKey) }
        guard response == .alertFirstButtonReturn else { return false }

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
            return false
        }
        // Reopen from the new location once this process has exited.
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$1\"", "relaunch", destination.path]
        try? relaunch.run()
        NSApp.terminate(nil)
        return true
    }
}
