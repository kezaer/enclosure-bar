import AppKit

struct Glyph: Codable {
    let itemID: String
    let label: String
    let snapshot: Data?
    let width: CGFloat
    var settled: Bool? = nil

    var needsCapture: Bool { snapshot == nil || settled != true }

    func withImage(of other: Glyph) -> Glyph {
        Glyph(itemID: itemID, label: label, snapshot: other.snapshot, width: other.width, settled: other.settled)
    }
}

struct Group: Codable {
    let id: String
    let name: String
    let settingsNames: [String]
    var glyphs: [Glyph]
    var usesRuntimeVisibility: Bool? = nil

    var displayName: String {
        switch id {
        case "com.apple.campo": "Spotlight"
        case "com.apple.TextInputMenuAgent": "Input Menu"
        default: name
        }
    }

    var ownerID: String { Kilobat.key(for: self) == nil ? id : Kilobat.owner }
    var isKilobat: Bool { Kilobat.key(for: self) != nil }
    var isRuntime: Bool { usesRuntimeVisibility == true }
    var isSystemExtra: Bool { id.hasPrefix("com.apple.menuextra.") }
    var usesSwitch: Bool { !isRuntime && !isKilobat }
}

struct Item {
    let element: AXUIElement
    let itemID: String
    let label: String
}

extension Item {
    static func matching(_ glyph: Glyph, in items: [Item], glyphCount: Int) -> Item? {
        items.count == 1 && glyphCount == 1 ? items[0] : items.first { $0.itemID == glyph.itemID }
    }
}

struct LiveGroup {
    var record: Group
    var items: [Item]
}

struct SavedState: Codable {
    var groups = [Group]()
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
