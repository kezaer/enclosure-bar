import AppKit

/// Kilobat has one System Settings switch but three independent buttons, each
/// with a live-observed preference. Model the buttons by preference key so a
/// changing ping, SSID or AX order can never swap them.
enum Kilobat {
    static let owner = "co.seifi.kilobat"
    static let buttons = [
        ("mainMenuVisible", "Network / Ping"),
        ("wifiMenuVisible", "Wi-Fi / Personal Hotspot"),
        ("awakeMenuVisible", "Keep Awake"),
    ]

    static var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: owner).isEmpty }

    static func id(for key: String) -> String { owner + "/" + key }

    static func key(for group: Group) -> String? {
        buttons.first { group.id == id(for: $0.0) }?.0
    }

    /// Splits Kilobat's single app group into one row per button.
    static func rows(_ original: Group) -> [Group] {
        buttons.map { key, title in
            Group(id: id(for: key), name: "Kilobat · " + title, settingsNames: original.settingsNames, glyphs: [])
        }
    }

    /// Identifies which button a live item is, from its help text or label.
    static func key(for item: Item) -> String? {
        let help = AX.string(item.element, "AXHelp").lowercased()
        let label = item.label.lowercased()
        if help.contains("internet route") || label.contains("hotspot") || label.contains("wi-fi") { return "wifiMenuVisible" }
        if help.contains("network") || label.contains("ping") || label.contains("network") { return "mainMenuVisible" }
        if (help + label).contains("awake") { return "awakeMenuVisible" }
        return nil
    }

    static func isOn(_ key: String) -> Bool {
        CFPreferencesAppSynchronize(owner as CFString)
        // Kilobat enables its main and connection items by default.
        return (CFPreferencesCopyAppValue(key as CFString, owner as CFString) as? NSNumber)?.boolValue ?? (key != "awakeMenuVisible")
    }

    static func set(_ key: String, on: Bool) throws {
        guard isOn(key) != on else { return }
        CFPreferencesSetAppValue(key as CFString, on ? kCFBooleanTrue : kCFBooleanFalse, owner as CFString)
        guard CFPreferencesAppSynchronize(owner as CFString), isOn(key) == on else {
            throw BarError("Kilobat did not save the requested menu bar setting.")
        }
    }

    /// Flips one button and identifies the item that appeared or disappeared by
    /// diffing AX elements. Works for unlabeled or localized icons and never
    /// touches a sibling. Optionally captures the button before it disappears.
    @MainActor static func change(_ key: String, on: Bool, capture: Bool = false) async throws -> (item: Item?, glyph: Glyph?) {
        precondition(!(capture && on), "Only a disappearing button can be captured beforehand.")
        let before = try Inventory.read()[owner]?.items ?? []
        var images = [Glyph]()
        if capture {
            for item in before { images.append(await Inventory.snapshot(item, afterPlacement: true)) }
        }
        try set(key, on: on)
        guard isRunning else { return (nil, nil) }
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(90))
            let after = try Inventory.read()[owner]?.items ?? []
            let (reference, candidates) = on ? (before, after) : (after, before)
            let changes = candidates.enumerated().filter { entry in
                !reference.contains { CFEqual($0.element, entry.element.element) }
            }
            guard changes.count == 1, after.count - before.count == (on ? 1 : -1) else { continue }
            let (index, item) = changes[0]
            if on && (AX.frame(item.element).isEmpty || AX.role(item.element).isEmpty) { continue }
            return (item, capture ? images[index] : nil)
        }
        throw BarError("Couldn’t verify which Kilobat button changed. Check its menu bar settings and try again.")
    }
}
