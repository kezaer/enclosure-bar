import AppKit
import ServiceManagement
import SwiftUI

extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
    /// The Settings window's content: `rowFrames` and `tileFrames` are in it.
    static var settings: NamedCoordinateSpace { .named("settings") }
}

struct SettingsItem: Identifiable {
    let id: String
    let groupID: String
    let name: String
    var icon: NSImage
    let lockReason: String?

    /// Control Center and the clock stay at the right end of the menu bar.
    static let pinnedGroups: Set<String> = ["com.apple.menuextra.controlcenter", "com.apple.menuextra.clock"]
    var isPinned: Bool { Self.pinnedGroups.contains(groupID) }
}

struct SettingsContents {
    let items: [SettingsItem]
    let groups: [String: Group]
    let hiddenGroups: [String]
    let index: SettingIndex
    var notice: String? = nil
    var slots: [BarSlot] = []
    var observedAt = ProcessInfo.processInfo.systemUptime
}

/// Only replay an edit made against cached tiles if its source, neighbors,
/// groups and locks still have the same meaning in the live menu bar.
private struct EditableRows: Equatable {
    struct Tile: Equatable {
        let id: String
        let group: String
        let lockReason: String?
    }
    let hidden: [Tile]
    let shown: [Tile]

    init(_ contents: SettingsContents) {
        let tiles = contents.items.map { Tile(id: $0.id, group: $0.groupID, lockReason: $0.lockReason) }
        let byGroup = Dictionary(grouping: tiles, by: \.group)
        hidden = contents.hiddenGroups.flatMap { byGroup[$0] ?? [] }
        let selected = Set(contents.hiddenGroups)
        shown = tiles.filter { !selected.contains($0.group) }
    }
}

struct SettingsChoice {
    /// Each hidden group once, in row order.
    let hiddenGroups: [String]
    let shown: [String]
    let moved: Set<String>
    /// A quick release from a cached row can beat the first live layout.
    var unresolvedBarPoint: CGPoint? = nil

    /// Settings omits closed apps. Reorder only the slots represented in
    /// the hidden row so an unrelated edit cannot push closed apps to the end.
    func orderedGroups(_ saved: [Group]) -> [Group] {
        let rank = Dictionary(hiddenGroups.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        var listed = saved.filter { rank[$0.id] != nil }
            .sorted { rank[$0.id, default: .max] < rank[$1.id, default: .max] }.makeIterator()
        return saved.map { rank[$0.id] == nil ? $0 : listed.next() ?? $0 }
    }

    @MainActor func resolved(in slots: [BarSlot]) throws -> SettingsChoice {
        guard let point = unresolvedBarPoint else { return self }
        var peers = shown.filter { !moved.contains($0) }
        let visible = slots.filter { peers.contains($0.id) }
        guard let gap = PillDrag.destination(in: visible, at: point) else {
            throw BarError("The menu bar changed. Drag the item again.")
        }
        let index = gap.before.flatMap { peers.firstIndex(of: $0) } ?? peers.count
        peers.insert(contentsOf: shown.filter(moved.contains), at: index)
        return SettingsChoice(hiddenGroups: hiddenGroups, shown: peers, moved: moved)
    }
}

enum Row: CaseIterable {
    case shown, hidden
}

@MainActor
@Observable
final class SettingsModel {
    enum Event {
        case edit(generation: Int, SettingsChoice)
        case refreshPreviews
        /// Reload until the menu bar shows the change `isSettled` checks for,
        /// at most `attempts` times. A quiet reload keeps the footer as it is.
        case reloadRows(quiet: Bool = false, attempts: Int = 20, isSettled: (SettingsContents) -> Bool)
    }

    struct Drag {
        let item: SettingsItem
        var location: CGPoint
        var target: Row?
        var before: String?
        var refused: Bool
        var outsidePoint: NSPoint?
    }

    private(set) var shown = [String]()
    private(set) var hidden = [String]()
    private(set) var items = [String: SettingsItem]()
    private(set) var pending = 0
    private(set) var error: String?
    var notice: String?
    @ObservationIgnored var onMenuBarSelected: (() -> Void)?
    var showsAgents = false {
        didSet {
            if !showsAgents, let handler = onMenuBarSelected {
                onMenuBarSelected = nil
                handler()
            }
        }
    }
    private(set) var isCollectingDiagnostics = false
    private(set) var drag: Drag?
    @ObservationIgnored private var barDrag: PillDrag?
    @ObservationIgnored private var barSlots = [BarSlot]()
    var hovered: String?

    var maxWidth: CGFloat = 1200
    var screenCaptureGranted = false
    var loginStatus = SMAppService.Status.notRegistered

    @ObservationIgnored var tileFrames = [String: CGRect]()
    @ObservationIgnored var rowFrames = [Row: CGRect]()
    @ObservationIgnored var outsidePointer: () -> NSPoint? = { nil }

    @ObservationIgnored let events = AsyncStream<Event>.makeStream()
    @ObservationIgnored private(set) var generation = 0
    @ObservationIgnored private(set) var isClosing = false
    var isReloading = false
    @ObservationIgnored var onDone: () -> Void = {}
    @ObservationIgnored var makeDiagnostics: () async -> String = { "" }

    func copyDiagnostics() async {
        guard !isCollectingDiagnostics else { return }
        isCollectingDiagnostics = true
        defer { isCollectingDiagnostics = false }
        notice = "Collecting diagnostics…"
        let report = await makeDiagnostics()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        notice = "Diagnostics copied. Paste them into a message or a GitHub issue."
    }

    var isPaused: Bool { Preferences.shared.isPaused }

    func ids(in row: Row) -> [String] { row == .shown ? shown : hidden }
    func item(_ id: String) -> SettingsItem? { items[id] }

    var status: String {
        if isReloading { return "Reading the menu bar…" }
        if let drag {
            return drag.outsidePoint != nil ? "Drop \(drag.item.name) in the menu bar" : drag.item.name
        }
        if let notice { return notice }
        if pending > 0 { return "Updating the menu bar…" }
        if isPaused { return "Enclosure Bar is paused. Resume it to move items." }
        if let hovered, let item = items[hovered] {
            if let lockReason = item.lockReason { return "\(item.name) — \(lockReason)" }
            return hidden.contains(hovered) ? "\(item.name) — click to show or drag directly to the menu bar" : "\(item.name) — click to move into Enclosure Bar"
        }
        return "Click an item to move it to the other row. Drag to reorder."
    }

    func load(_ contents: SettingsContents) {
        barSlots = contents.slots
        items = Dictionary(contents.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byGroup = Dictionary(grouping: contents.items, by: \.groupID)
        hidden = contents.hiddenGroups.flatMap { byGroup[$0]?.map(\.id) ?? [] }
        let hiddenIDs = Set(hidden)
        shown = contents.items.map(\.id).filter { !hiddenIDs.contains($0) }
        if let notice = contents.notice { error = notice }
    }

    @ObservationIgnored private var cachedRows: EditableRows?

    func loadPreview(_ contents: SettingsContents) {
        load(contents)
        cachedRows = EditableRows(contents)
        isReloading = contents.items.isEmpty
    }

    func reconcile(_ contents: SettingsContents) {
        defer { cachedRows = nil }
        isReloading = false
        if let cachedRows, pending > 0 || drag != nil {
            if cachedRows == EditableRows(contents) {
                barSlots = contents.slots
                updateIcons(from: contents)
                if let notice = contents.notice { error = notice }
                return
            }
            generation += 1
            pending = 0
            cancelDrag()
            notice = "The menu bar changed. Choose the item again."
        }
        load(contents)
    }

    func updateIcon(_ icon: NSImage, for id: String) {
        items[id]?.icon = icon
    }

    func updateIcons(from contents: SettingsContents) {
        for item in contents.items where items[item.id] != nil { items[item.id] = item }
    }

    func editSucceeded(nativeOrder: [String]) {
        pending -= 1
        guard pending == 0 else { return }
        if barSlots.map(\.id) != nativeOrder { barSlots.removeAll() }
        let rank = Dictionary(nativeOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        let actual = shown.sorted { rank[$0, default: .max] < rank[$1, default: .max] }
        if actual != shown { shown = actual }
    }

    func editFailed(_ error: Error) {
        cancelDrag()
        generation += 1
        pending = 0
        self.error = error.localizedDescription
    }

    func showError(_ message: String) { error = message }

    func toggle(_ id: String) {
        guard let item = items[id], !item.isPinned else { return }
        let toHidden = shown.contains(id)
        move(item, toHidden: toHidden, before: toHidden ? nil : shown.first { items[$0]?.isPinned == true }, placeOnBar: false)
    }

    func nudge(_ id: String, by offset: Int) {
        guard let item = items[id], !item.isPinned else { return }
        let row: Row = hidden.contains(id) ? .hidden : .shown
        let ids = ids(in: row)
        guard let index = ids.firstIndex(of: id) else { return }
        let target = index + offset
        guard ids.indices.contains(target), items[ids[target]]?.isPinned != true else { return }
        let anchor = offset < 0 ? ids[target] : (target + 1 < ids.count ? ids[target + 1] : nil)
        move(item, toHidden: row == .hidden, before: anchor, placeOnBar: true)
    }

    func dragChanged(_ id: String, to location: CGPoint) {
        guard let item = items[id], !item.isPinned, !isPaused, !isReloading, !isClosing else { return }
        var drag = drag ?? Drag(item: item, location: location, target: nil, before: nil, refused: false)
        guard drag.item.id == id else { return }
        drag.location = location
        if hidden.contains(id), item.lockReason == nil, let point = outsidePointer() {
            drag.outsidePoint = point
            drag.target = nil
            drag.before = nil
            drag.refused = false
            if barDrag == nil {
                barDrag = PillDrag(icon: item.icon, initialSlots: barSlots, allowedIDs: Set(shown))
            }
            barDrag?.move(to: point)
            self.drag = drag
            return
        }
        barDrag?.cancel()
        barDrag = nil
        drag.outsidePoint = nil
        drag.target = Row.allCases.first { rowFrames[$0]?.insetBy(dx: -8, dy: -8).contains(location) == true }
        if let target = drag.target {
            let crossing = hidden.contains(id) != (target == .hidden)
            drag.refused = crossing && item.lockReason != nil
            drag.before = insertionAnchor(for: item, in: target, at: location)
        } else {
            drag.refused = false
            drag.before = nil
        }
        self.drag = drag
    }

    func dragEnded() {
        guard let drag else { return }
        defer { cancelDrag() }
        if let outside = drag.outsidePoint {
            guard let point = PillDrag.barPoint(for: outside) else { return }
            dropOnBar(drag.item.id, at: point, gap: barDrag?.destination(at: point))
            return
        }
        guard let target = drag.target else { return }
        if drag.refused {
            notice = drag.item.lockReason
            return
        }
        move(drag.item, toHidden: target == .hidden, before: drag.before, placeOnBar: true)
    }

    func dropOnBar(_ id: String, at point: CGPoint, gap: PillDrag.Destination?) {
        guard let item = items[id], hidden.contains(id), !item.isPinned else { return }
        let before = gap?.before ?? shown.first { items[$0]?.isPinned == true }
        move(item, toHidden: false, before: before, placeOnBar: true,
             unresolvedBarPoint: gap == nil ? point : nil)
    }

    func cancelDrag() {
        barDrag?.cancel()
        barDrag = nil
        drag = nil
    }

    private func peers(in row: Row, for item: SettingsItem) -> [String] {
        let crossing = hidden.contains(item.id) != (row == .hidden)
        return ids(in: row).filter { crossing ? items[$0]?.groupID != item.groupID : $0 != item.id }
    }

    private func insertionAnchor(for item: SettingsItem, in row: Row, at point: CGPoint) -> String? {
        peers(in: row, for: item).first { id in
            if row == .shown && items[id]?.isPinned == true { return true }
            guard let frame = tileFrames[id] else { return false }
            if frame.minY > point.y { return true }
            if frame.maxY < point.y { return false }
            return frame.midX > point.x
        }
    }

    var insertionMarker: CGRect? {
        guard let drag, let row = drag.target, !drag.refused else { return nil }
        let peers = peers(in: row, for: drag.item)
        if let before = drag.before, let frame = tileFrames[before] {
            return CGRect(x: frame.minX - 5, y: frame.minY, width: 3, height: frame.height)
        }
        if let last = peers.last, let frame = tileFrames[last] {
            return CGRect(x: frame.maxX + 2, y: frame.minY, width: 3, height: frame.height)
        }
        guard let rowFrame = rowFrames[row] else { return nil }
        return CGRect(x: rowFrame.minX + 12, y: rowFrame.midY - 15, width: 3, height: 30)
    }

    private func move(_ item: SettingsItem, toHidden: Bool, before anchor: String?, placeOnBar: Bool,
                      unresolvedBarPoint: CGPoint? = nil) {
        guard !isClosing, !isReloading, !isPaused else { return }
        let crossing = hidden.contains(item.id) != toHidden
        if crossing, let lockReason = item.lockReason {
            notice = lockReason
            return
        }
        let previous = (shown, hidden)
        let source = hidden.contains(item.id) ? hidden : shown
        let affected = crossing ? source.filter { items[$0]?.groupID == item.groupID } : [item.id]
        shown.removeAll(where: affected.contains)
        hidden.removeAll(where: affected.contains)
        var target = toHidden ? hidden : shown
        target.insert(contentsOf: affected, at: anchor.flatMap { target.firstIndex(of: $0) } ?? target.count)
        if toHidden { hidden = target } else { shown = target }
        guard (shown, hidden) != previous else { return }

        var seen = Set<String>()
        let hiddenGroups = hidden.compactMap { items[$0]?.groupID }.filter { seen.insert($0).inserted }
        let choice = SettingsChoice(hiddenGroups: hiddenGroups, shown: shown,
                                    moved: toHidden || !placeOnBar ? [] : Set(affected),
                                    unresolvedBarPoint: unresolvedBarPoint)
        error = nil
        notice = nil
        pending += 1
        events.continuation.yield(.edit(generation: generation, choice))
    }

    /// The own tile comes and goes with the menu bar icon.
    func statusIconChanged(shown: Bool) {
        guard !isClosing else { return }
        let own = Bundle.main.bundleIdentifier
        events.continuation.yield(.reloadRows { contents in contents.items.contains { $0.groupID == own } == shown })
    }

    func finish() {
        guard !isClosing else { return }
        cancelDrag()
        isClosing = true
        events.continuation.finish()
        onDone()
    }

    func refreshPermissions() {
        let granted = Permissions.screenCapture
        if granted != screenCaptureGranted, !items.isEmpty { events.continuation.yield(.refreshPreviews) }
        screenCaptureGranted = granted
        loginStatus = SMAppService.mainApp.status
    }

    func requestScreenCapture() {
        Permissions.requestScreenCapture()
        refreshPermissions()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                else if service.status != .enabled { try service.register() }
            } else if service.status != .notRegistered {
                try service.unregister()
            }
        } catch {
            if service.status != .requiresApproval { self.error = error.localizedDescription }
        }
        refreshPermissions()
    }
}
