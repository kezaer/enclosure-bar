import AppKit

/// A captured menu bar icon. The coding keys are persisted; keep them stable.
struct Glyph: Codable {
    let itemID: String
    let label: String
    let snapshot: Data?
    /// Width of the captured item in points.
    let width: CGFloat
    /// True once the capture was taken after the item finished its insertion animation.
    var settled: Bool? = nil

    var needsCapture: Bool { snapshot == nil || settled != true }

    func withImage(of other: Glyph) -> Glyph {
        Glyph(itemID: itemID, label: label, snapshot: other.snapshot, width: other.width, settled: other.settled)
    }
}

/// Everything one app (or one system menu extra) puts in the menu bar.
struct Group: Codable {
    let id: String
    let name: String
    /// Names under which System Settings → Menu Bar may list this app.
    let settingsNames: [String]
    var glyphs: [Glyph]
    /// Hidden through the runtime visibility service instead of a System Settings switch.
    var usesRuntimeVisibility: Bool? = nil

    var displayName: String {
        switch id {
        case "com.apple.campo": "Spotlight"
        case "com.apple.TextInputMenuAgent": "Input Menu"
        default: name
        }
    }

    /// The bundle identifier of the process that draws the item.
    var ownerID: String { Kilobat.key(for: self) == nil ? id : Kilobat.owner }
    var isKilobat: Bool { Kilobat.key(for: self) != nil }
    var isRuntime: Bool { usesRuntimeVisibility == true }
    var isSystemExtra: Bool { id.hasPrefix("com.apple.menuextra.") }
    /// Hidden through its System Settings → Menu Bar switch.
    var usesSwitch: Bool { !isRuntime && !isKilobat }
}

/// A live status item in the menu bar.
struct Item {
    let element: AXUIElement
    let itemID: String
    let label: String
}

extension Item {
    /// The live item a saved glyph refers to: the only item when both sides
    /// have one, otherwise the item with the glyph's identifier.
    static func matching(_ glyph: Glyph, in items: [Item], glyphCount: Int) -> Item? {
        items.count == 1 && glyphCount == 1 ? items[0] : items.first { $0.itemID == glyph.itemID }
    }
}

struct LiveGroup {
    var record: Group
    var items: [Item]
}

/// Persisted selection. Groups are in the order shown in the pill.
struct SavedState: Codable {
    var groups = [Group]()
    /// Write-ahead record of switches this app turned off and must turn back on.
    var owned = Set<String>()

    func group(_ id: String) -> Group? { groups.first { $0.id == id } }
    func index(of id: String) -> Int? { groups.firstIndex { $0.id == id } }
}

@MainActor
final class Store {
    private static let stateKey = "EnclosureSelection.v2"
    private static let onboardedKey = "HasChosenItems"
    private let defaults = UserDefaults.standard

    var state: SavedState {
        didSet { save() }
    }

    var hasOnboarded: Bool {
        get { defaults.bool(forKey: Self.onboardedKey) }
        set { defaults.set(newValue, forKey: Self.onboardedKey) }
    }

    init() {
        state = defaults.data(forKey: Self.stateKey)
            .flatMap { try? PropertyListDecoder().decode(SavedState.self, from: $0) } ?? SavedState()
    }

    private func save() {
        if let data = try? PropertyListEncoder().encode(state) { defaults.set(data, forKey: Self.stateKey) }
    }
}
