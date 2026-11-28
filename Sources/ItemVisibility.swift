import AppKit

// Kilobat observes its own individual visibility preferences live. Model its
// buttons by preference key so a changing ping, SSID or AX order cannot swap them.
enum Kilobat {
    static let owner = "co.seifi.kilobat"
    static let buttons = [
        ("mainMenuVisible", "Network / Ping"),
        ("wifiMenuVisible", "Wi-Fi / Personal Hotspot"),
        ("awakeMenuVisible", "Keep Awake")
    ]

    static func key(for group: Group) -> String? {
        buttons.first { group.id == owner + "/" + $0.0 }?.0
    }

    static func rows(_ original: Group) -> [Group] {
        buttons.map { key, title in
            Group(id: owner + "/" + key, name: "Kilobat · " + title, settingsNames: original.settingsNames, glyphs: [])
        }
    }

    static func isOn(_ key: String) -> Bool {
        CFPreferencesAppSynchronize(owner as CFString)
        // Kilobat enables its main and connection items by default.
        return (CFPreferencesCopyAppValue(key as CFString, owner as CFString) as? NSNumber)?.boolValue ?? (key != "awakeMenuVisible")
    }

    static func set(_ key: String, on: Bool) throws {
        guard isOn(key) != on else { return }
        CFPreferencesSetAppValue(key as CFString, (on ? kCFBooleanTrue : kCFBooleanFalse), owner as CFString)
        guard CFPreferencesAppSynchronize(owner as CFString), isOn(key) == on else {
            throw BarError("Kilobat did not save the requested menu bar setting.")
        }
    }

    // Compare AX objects across a single switch change. This also works for
    // unlabeled icons or localized descriptions and never presses a sibling.
    @MainActor static func change(_ key: String, on: Bool, capture: Bool = false) async throws -> (Item?, Glyph?) {
        let before = try Inventory.read()[owner]?.items ?? []
        var images = [Glyph]()
        if capture {
            for item in before { images.append(await Inventory.snapshot(item, afterPlacement: true)) }
        }
        try set(key, on: on)
        if NSRunningApplication.runningApplications(withBundleIdentifier: owner).isEmpty { return (nil, nil) }
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(90))
            let after = try Inventory.read()[owner]?.items ?? []
            let comparison = on ? before : after
            let candidates = on ? after : before
            let changes = candidates.enumerated().filter { entry in
                !comparison.contains { CFEqual($0.element, entry.element.element) }
            }
            if changes.count == 1, after.count - before.count == (on ? 1 : -1) {
                let (index, item) = changes[0]
                if on && (bounds(item.element).isEmpty || string(item.element, "AXRole").isEmpty) { continue }
                return (item, capture ? images[index] : nil)
            }
        }
        throw BarError("Couldn’t verify which Kilobat button changed. Check its menu bar settings and try again.")
    }
}

extension Group {
    var ownerID: String { Kilobat.key(for: self) == nil ? id : Kilobat.owner }
}

@MainActor
final class RuntimeVisibility {
    private let service = EBVisibility()
    private var previous: Set<String>?
    var excluded = Set<String>()

    func clear() {
        service.clear()
        previous = nil
        excluded.removeAll()
    }

    func setExcluded(_ ids: Set<String>) async throws {
        guard !ids.isEmpty else { clear(); return }
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        let allowed = Set(running).subtracting(ids)
        if allowed != previous {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                service.apply(Array(allowed)) { error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                }
            }
            previous = allowed
        }
        excluded = ids
    }
}
