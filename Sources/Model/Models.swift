import AppKit

struct Glyph: Codable, Equatable {
    let itemID: String
    let label: String
    let snapshot: Data?
    let pointWidth: CGFloat
    /// Captured after the item finished moving into place, so the preview can be kept.
    var isSettled = false

    /// Stored names; keep them, or saved choices are lost.
    enum CodingKeys: String, CodingKey {
        case itemID, label, snapshot, pointWidth = "width", isSettled = "settled"
    }

    var needsCapture: Bool { snapshot == nil || !isSettled }

    /// Without its image, so it shows the app's icon until captured again.
    var withoutImage: Glyph { Glyph(itemID: itemID, label: label, snapshot: nil, pointWidth: pointWidth) }

    func withImage(of other: Glyph) -> Glyph {
        Glyph(itemID: itemID, label: label, snapshot: other.snapshot, pointWidth: other.pointWidth, isSettled: other.isSettled)
    }
}

extension Glyph {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        itemID = try values.decode(String.self, forKey: .itemID)
        label = try values.decode(String.self, forKey: .label)
        snapshot = try values.decodeIfPresent(Data.self, forKey: .snapshot)
        pointWidth = try values.decode(CGFloat.self, forKey: .pointWidth)
        isSettled = try values.decodeIfPresent(Bool.self, forKey: .isSettled) ?? false
    }
}

enum HidingMechanism {
    /// The menu bar allow-list (third-party apps).
    case allowList
    /// The item's switch in System Settings → Menu Bar (macOS's own items).
    case systemSwitch
    /// Kilobat's own preferences.
    case kilobat
}

struct Group: Codable, Equatable {
    let id: String
    let name: String
    let settingsNames: [String]
    var glyphs: [Glyph]
    var hidesWithAllowList = false

    /// Stored names; keep them, or saved choices are lost.
    enum CodingKeys: String, CodingKey {
        case id, name, settingsNames, glyphs, hidesWithAllowList = "usesRuntimeVisibility"
    }

    var displayName: String {
        switch id {
        case "com.apple.campo": "Spotlight"
        case "com.apple.TextInputMenuAgent": "Input Menu"
        default: name
        }
    }

    var ownerID: String { Kilobat.key(for: self) == nil ? id : Kilobat.owner }
    var isKilobat: Bool { Kilobat.key(for: self) != nil }
    var isSystemExtra: Bool { id.hasPrefix("com.apple.menuextra.") }
    var hiding: HidingMechanism { isKilobat ? .kilobat : hidesWithAllowList ? .allowList : .systemSwitch }
}

extension Group {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        settingsNames = try values.decode([String].self, forKey: .settingsNames)
        glyphs = try values.decode([Glyph].self, forKey: .glyphs)
        hidesWithAllowList = try values.decodeIfPresent(Bool.self, forKey: .hidesWithAllowList) ?? false
    }
}

struct Item {
    let element: AXUIElement
    let itemID: String
    let label: String
    var observedFrame: CGRect? = nil
}

extension Item {
    /// The live item for a saved glyph. Item IDs of apps without an
    /// identifier are positions ("#0"), and labels can change, so an app hidden
    /// with one item takes its only item, or its only placed one.
    static func matching(_ glyph: Glyph, in items: [Item], glyphCount: Int) -> Item? {
        if items.count == 1 && glyphCount == 1 { return items[0] }
        if let item = items.first(where: { $0.itemID == glyph.itemID }) { return item }
        if !glyph.label.isEmpty, let item = items.filter({ $0.label == glyph.label }).only { return item }
        guard glyphCount == 1 else { return nil }
        return items.filter { !($0.observedFrame ?? .zero).isEmpty }.only
    }
}

struct LiveGroup {
    var record: Group
    var items: [Item]
}

struct SavedState: Codable {
    var groups = [Group]()
    /// Groups whose hiding must be undone on quit: recorded before each change.
    var restoreOnQuit = Set<String>()
    /// Items whose "Show When Active" mode was switched to "Always Show" to
    /// open them: recorded before the change, set back before they hide.
    var showWhenActive = Set<String>()

    /// Stored names; keep them, or saved choices are lost.
    enum CodingKeys: String, CodingKey {
        case groups, restoreOnQuit = "owned", showWhenActive
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        groups = try values.decode([Group].self, forKey: .groups)
        restoreOnQuit = try values.decode(Set<String>.self, forKey: .restoreOnQuit)
        showWhenActive = try values.decodeIfPresent(Set<String>.self, forKey: .showWhenActive) ?? []
    }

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

    private static let healedKey = "ClearedCutOffSnapshots"

    init() {
        state = defaults.data(forKey: Self.stateKey)
            .flatMap { try? PropertyListDecoder().decode(SavedState.self, from: $0) } ?? SavedState()
        if !defaults.bool(forKey: Self.healedKey) {
            let (healed, cleared) = Self.clearingCutOffSnapshots(state)
            if cleared > 0 { state = healed }
            defaults.set(true, forKey: Self.healedKey)
        }
        if !defaults.bool(forKey: Self.flattenedKey) {
            let (healed, repaired) = Self.flatteningTransparentSnapshots(state)
            if repaired > 0 { state = healed; save() }
            defaults.set(true, forKey: Self.flattenedKey)
        }
    }

    private static let flattenedKey = "FlattenedTransparentSnapshots"

    /// 1.3.14 saved some icons with see-through pixels, which the pill then
    /// drew on a black box. Lays them over the bar color in their border.
    static func flatteningTransparentSnapshots(_ state: SavedState) -> (SavedState, repaired: Int) {
        var state = state, repaired = 0
        for g in state.groups.indices {
            for i in state.groups[g].glyphs.indices {
                let glyph = state.groups[g].glyphs[i]
                guard let png = glyph.snapshot, let flat = Bitmap.flattened(png: png) else { continue }
                state.groups[g].glyphs[i] = glyph.withImage(of: Glyph(itemID: glyph.itemID, label: glyph.label, snapshot: flat,
                                                                      pointWidth: glyph.pointWidth, isSettled: glyph.isSettled))
                repaired += 1
            }
        }
        return (state, repaired)
    }

    /// 1.1.7 saved some icons while their item was drawn over an app's menus
    /// behind the « overflow, so they show a piece of a menu title.
    static func clearingCutOffSnapshots(_ state: SavedState) -> (SavedState, cleared: Int) {
        var state = state, cleared = 0
        for g in state.groups.indices {
            for i in state.groups[g].glyphs.indices {
                guard let png = state.groups[g].glyphs[i].snapshot, Bitmap.isCutOff(png: png) else { continue }
                state.groups[g].glyphs[i] = state.groups[g].glyphs[i].withoutImage
                cleared += 1
            }
        }
        return (state, cleared)
    }

    private func save() {
        if let data = try? PropertyListEncoder().encode(state) { defaults.set(data, forKey: Self.stateKey) }
    }
}
