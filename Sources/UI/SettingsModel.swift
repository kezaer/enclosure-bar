import AppKit
import ServiceManagement

/// One status item as listed in Settings.
struct SettingsItem: Identifiable {
    let id: String
    /// The group this item belongs to. Items of one group always move between rows together.
    let group: String
    let name: String
    let icon: NSImage
    /// Why the item cannot be hidden, if it cannot.
    let note: String?

    /// Control Center and the clock always stay at the trailing end of the menu bar.
    var isPinned: Bool { ["com.apple.menuextra.controlcenter", "com.apple.menuextra.clock"].contains(group) }
}

struct SettingsContents {
    let items: [SettingsItem]
    let groups: [String: Group]
    let hiddenGroups: [String]
    let index: SettingIndex
    /// A problem worth showing, such as System Settings being unreadable.
    var notice: String? = nil
}

/// The full desired state after one edit.
struct SettingsChoice {
    /// Hidden group ids, in pill order (may repeat for multi-item groups).
    let hidden: [String]
    /// Visible item ids, in menu bar order.
    let shown: [String]
    /// Items that must be dragged into place in the menu bar.
    let moved: Set<String>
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
        /// Re-read the rows, e.g. after Enclosure Bar's own icon appears or goes.
        case reloadRows
    }

    struct Drag {
        let item: SettingsItem
        var location: CGPoint
        var target: Row?
        var before: String?
        var refused: Bool
    }

    private(set) var shown = [String]()
    private(set) var hidden = [String]()
    private(set) var items = [String: SettingsItem]()
    private(set) var pending = 0
    private(set) var error: String?
    var notice: String?
    private(set) var isCollectingDiagnostics = false
    var drag: Drag?
    var hovered: String?

    /// The widest the window may grow, set from the screen it opens on.
    var maxWidth: CGFloat = 1200
    var screenCaptureGranted = false
    var loginStatus = SMAppService.Status.notRegistered

    // Layout feedback from the view, in the "settings" coordinate space.
    @ObservationIgnored var tileFrames = [String: CGRect]()
    @ObservationIgnored var rowFrames = [Row: CGRect]()

    @ObservationIgnored let events = AsyncStream<Event>.makeStream()
    @ObservationIgnored private(set) var generation = 0
    @ObservationIgnored private(set) var isClosing = false
    @ObservationIgnored var isReloading = false
    @ObservationIgnored var onDone: () -> Void = {}
    @ObservationIgnored var makeDiagnostics: () async -> String = { "" }

    /// Copies a troubleshooting report to the clipboard.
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

    func ids(in row: Row) -> [String] { row == .shown ? shown : hidden }
    func item(_ id: String) -> SettingsItem? { items[id] }

    var status: String {
        if let name = drag?.item.name { return name }
        if let notice { return notice }
        if pending > 0 { return "Updating the menu bar…" }
        if let hovered, let item = items[hovered] {
            if let note = item.note { return "\(item.name) — \(note)" }
            return hidden.contains(hovered) ? "\(item.name) — click to show in the menu bar" : "\(item.name) — click to move into Enclosure Bar"
        }
        return "Click an item to move it to the other row. Drag to reorder."
    }

    // MARK: Loading

    func load(_ contents: SettingsContents) {
        items = Dictionary(contents.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        hidden = contents.hiddenGroups.flatMap { group in contents.items.filter { $0.group == group }.map(\.id) }
        shown = contents.items.map(\.id).filter { !hidden.contains($0) }
        if let notice = contents.notice { error = notice }
    }

    /// Replaces icons with fresh captures without touching the rows.
    func updateIcons(from contents: SettingsContents) {
        for item in contents.items where items[item.id] != nil { items[item.id] = item }
    }

    func editSucceeded(nativeOrder: [String]) {
        pending -= 1
        guard pending == 0 else { return }
        let rank = Dictionary(nativeOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        let actual = shown.sorted { rank[$0, default: .max] < rank[$1, default: .max] }
        if actual != shown { shown = actual }
    }

    func editFailed(_ error: Error) {
        generation += 1
        pending = 0
        self.error = error.localizedDescription
    }

    func showError(_ message: String) { error = message }

    // MARK: Interaction

    func toggle(_ id: String) {
        guard let item = items[id], !item.isPinned else { return }
        let toHidden = shown.contains(id)
        move(item, toHidden: toHidden, before: toHidden ? nil : shown.first { items[$0]?.isPinned == true }, placeOnBar: false)
    }

    /// Moves an item one place within its row (keyboard and Accessibility
    /// alternative to dragging). Pinned items and the slots after them are fixed.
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
        guard let item = items[id], !item.isPinned else { return }
        var drag = drag ?? Drag(item: item, location: location, target: nil, before: nil, refused: false)
        drag.location = location
        drag.target = Row.allCases.first { rowFrames[$0]?.insetBy(dx: -8, dy: -8).contains(location) == true }
        if let target = drag.target {
            let crossing = hidden.contains(id) != (target == .hidden)
            drag.refused = crossing && item.note != nil
            drag.before = insertionAnchor(for: item, in: target, at: location)
        } else {
            drag.refused = false
            drag.before = nil
        }
        self.drag = drag
    }

    func dragEnded() {
        guard let drag else { return }
        self.drag = nil
        guard let target = drag.target else { return }
        if drag.refused {
            notice = drag.item.note
            return
        }
        move(drag.item, toHidden: target == .hidden, before: drag.before, placeOnBar: true)
    }

    /// The item the dragged item would be inserted before, or nil for the end.
    /// The items an insertion is positioned among: when crossing rows, the
    /// item's whole group moves, so none of its members count.
    private func peers(in row: Row, for item: SettingsItem) -> [String] {
        let crossing = hidden.contains(item.id) != (row == .hidden)
        return ids(in: row).filter { crossing ? items[$0]?.group != item.group : $0 != item.id }
    }

    private func insertionAnchor(for item: SettingsItem, in row: Row, at point: CGPoint) -> String? {
        peers(in: row, for: item).first { id in
            if row == .shown && items[id]?.isPinned == true { return true }
            guard let frame = tileFrames[id] else { return false }
            if frame.minY > point.y { return true }  // On a later line.
            if frame.maxY < point.y { return false } // On an earlier line.
            return frame.midX > point.x
        }
    }

    /// Where the insertion marker goes while dragging, in the "settings" space.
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

    private func move(_ item: SettingsItem, toHidden: Bool, before anchor: String?, placeOnBar: Bool) {
        guard !isClosing, !isReloading else { return }
        let crossing = hidden.contains(item.id) != toHidden
        if crossing, let note = item.note {
            notice = note
            return
        }
        let previous = (shown, hidden)
        let source = hidden.contains(item.id) ? hidden : shown
        let affected = crossing ? source.filter { items[$0]?.group == item.group } : [item.id]
        shown.removeAll(where: affected.contains)
        hidden.removeAll(where: affected.contains)
        var target = toHidden ? hidden : shown
        target.insert(contentsOf: affected, at: anchor.flatMap { target.firstIndex(of: $0) } ?? target.count)
        if toHidden { hidden = target } else { shown = target }
        guard (shown, hidden) != previous else { return }

        let choice = SettingsChoice(hidden: hidden.compactMap { items[$0]?.group }, shown: shown,
                                    moved: toHidden || !placeOnBar ? [] : Set(affected))
        error = nil
        notice = nil
        pending += 1
        events.continuation.yield(.edit(generation: generation, choice))
    }

    func requestReload() {
        guard !isClosing else { return }
        events.continuation.yield(.reloadRows)
    }

    func finish() {
        guard !isClosing else { return }
        isClosing = true
        events.continuation.finish()
        onDone()
    }

    // MARK: System settings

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
