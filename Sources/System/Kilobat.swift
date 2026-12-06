import AppKit

/// Kilobat has one System Settings switch but three independent buttons, each
/// with a live-observed preference.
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

    static func rows(_ original: Group) -> [Group] {
        buttons.map { key, title in
            Group(id: id(for: key), name: "Kilobat · " + title, settingsNames: original.settingsNames, glyphs: [])
        }
    }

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

    /// Kilobat can write back a stale value for one button while it applies a
    /// change to another, so a batch of changes is checked until it holds and
    /// reapplied if needed. Returns the keys Kilobat did not keep.
    @MainActor static func settle(_ expected: [String: Bool]) async -> [String] {
        guard isRunning, !expected.isEmpty else { return [] }
        var stable = 0
        for _ in 0..<25 {
            try? await Task.sleep(for: .milliseconds(80))
            let wrong = expected.filter { isOn($0.key) != $0.value }
            if wrong.isEmpty {
                stable += 1
                if stable == 3 { return [] }
                continue
            }
            stable = 0
            Diagnostics.log("Kilobat reverted \(wrong.keys.sorted()); applying again")
            for (key, on) in wrong { try? set(key, on: on) }
        }
        return expected.filter { isOn($0.key) != $0.value }.keys.sorted()
    }

    /// Turns a button on or off and returns the menu bar item that appeared or
    /// disappeared, found by comparing Kilobat's items before and after; with
    /// `capturingFirst`, also the vanishing item's image.
    @MainActor static func setButton(_ key: String, shown on: Bool, capturingFirst capture: Bool = false) async throws -> (item: Item?, glyph: Glyph?) {
        precondition(!(capture && on), "Only a disappearing button can be captured beforehand.")
        let before = try await Task.detached(priority: .userInitiated) { try Inventory.read(owners: [owner])[owner]?.items ?? [] }.value
        var images = [Glyph]()
        if capture {
            for item in before { images.append(await Inventory.snapshot(item, afterPlacement: true)) }
        }
        try set(key, on: on)
        guard isRunning else { return (nil, nil) }
        let poll = MenuBarPoll(timeout: 2.25, backoff: 90)
        while !poll.expired {
            let after = try await Task.detached(priority: .userInitiated) { try Inventory.read(owners: [owner])[owner]?.items ?? [] }.value
            let (reference, candidates) = on ? (before, after) : (after, before)
            let changes = candidates.enumerated().filter { entry in
                !reference.contains { CFEqual($0.element, entry.element.element) }
            }
            guard changes.count == 1, after.count - before.count == (on ? 1 : -1) else { try await poll.wait(); continue }
            let (index, item) = changes[0]
            if on && (AX.frame(item.element).isEmpty || AX.role(item.element).isEmpty) { try await poll.wait(); continue }
            return (item, capture ? images[index] : nil)
        }
        throw BarError("Couldn’t verify which Kilobat button changed. Check its menu bar settings and try again.")
    }
}
