import AppKit

/// Owns the selection and every change Enclosure Bar makes to the menu bar.
///
/// An item can be hidden three ways: Kilobat's own preferences, a System
/// Settings → Menu Bar switch, or the runtime visibility service for apps
/// without a switch. Each change is recorded in `state.owned` before it is
/// made, so quitting, removal and crash recovery can always undo it.
@MainActor
final class Enclosure {
    let store = Store()
    let gate = SerialGate()
    private let runtime = RuntimeVisibility()

    /// The hidden item that is temporarily in the menu bar so its menu can open.
    private var revealed: Group?
    private var revealWatch: Task<Void, Never>?
    private var attemptedPreviews = Set<String>()
    private var fetchingPreviews = false

    /// Set by the app while it is shutting down; long-running work stops early.
    var isStopping = false
    /// Called when saved icons change, so visible UI can redraw.
    var onGlyphsChanged: () -> Void = {}
    var onError: (Error) -> Void = { _ in }

    var groups: [Group] { store.state.groups }
    var hasOwnedChanges: Bool { !store.state.owned.isEmpty }
    var hasRuntimeRule: Bool { !runtime.excluded.isEmpty }

    /// Runs `work` under the gate and reports failures.
    func perform(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            guard !isStopping else { return }
            do { try await gate.run(work) } catch { onError(error) }
        }
    }

    // MARK: Hiding and restoring

    private func control(for group: Group, in index: SettingIndex) throws -> AXUIElement {
        guard let box = index.control(for: group) else {
            throw BarError("Couldn’t identify a unique Menu Bar switch for \(group.displayName). Its switch can be restored in System Settings → Menu Bar.")
        }
        return box
    }

    func hide(_ group: Group, in index: SettingIndex, capture: Bool = false) async throws {
        if let key = Kilobat.key(for: group) {
            guard Kilobat.isOn(key) else {
                if store.state.owned.contains(group.id) { return }
                throw BarError("\(group.displayName) is already off in Kilobat.")
            }
            store.state.owned.insert(group.id)
            let (_, image) = try await Kilobat.change(key, on: false, capture: capture)
            if let image, let i = store.state.index(of: group.id) {
                store.state.groups[i].glyphs = [Glyph(itemID: key, label: image.label, snapshot: image.snapshot,
                                                      width: image.width, settled: image.settled)]
            }
        } else if group.isRuntime {
            store.state.owned.insert(group.id)
            try await runtime.setExcluded(runtime.excluded.union([group.id]))
        } else {
            let box = try control(for: group, in: index)
            if !store.state.owned.contains(group.id) {
                guard try MenuSettings.isOn(box) else {
                    throw BarError("\(group.displayName) is already turned off in System Settings.")
                }
                store.state.owned.insert(group.id)
            }
            try await MenuSettings.set(box, on: false)
        }
    }

    func restore(_ group: Group, in index: SettingIndex, waitForPlacement: Bool = false) async throws {
        if let key = Kilobat.key(for: group) {
            if waitForPlacement && !Kilobat.isOn(key) {
                _ = try await Kilobat.change(key, on: true)
            } else {
                try Kilobat.set(key, on: true)
            }
        } else if group.isRuntime {
            try await runtime.setExcluded(runtime.excluded.subtracting([group.id]))
        } else {
            try await MenuSettings.set(try control(for: group, in: index), on: true)
        }
    }

    /// Re-applies the saved selection at launch.
    func applySaved() async throws {
        let index = try await switches(for: store.state.groups)
        if let legacy = store.state.group(Kilobat.owner) {
            // Older versions used Kilobat's single System Settings switch. Keep
            // the buttons Kilobat itself had enabled under that switch.
            if store.state.owned.contains(legacy.id) { try await restore(legacy, in: index) }
            for var row in Kilobat.rows(legacy) {
                guard let key = Kilobat.key(for: row), Kilobat.isOn(key), store.state.group(row.id) == nil else { continue }
                row.glyphs = [Glyph(itemID: key, label: row.name, snapshot: nil, width: 0)]
                store.state.groups.append(row)
            }
            store.state.groups.removeAll { $0.id == legacy.id }
            store.state.owned.remove(legacy.id)
        }
        try await migrateToRuntime(in: index)
        // Outside an Applications folder macOS can't apply the allow-list without
        // hiding this app too, so those apps stay visible until the app is moved.
        for group in store.state.groups where !group.isRuntime || RuntimeVisibility.isAvailable {
            try await hide(group, in: index)
        }
    }

    /// Third-party apps go through the allow-list, which macOS lifts by itself
    /// if this app crashes. System items keep their System Settings switch, and
    /// Kilobat its own per-button preferences.
    private static func prefersRuntime(_ group: Group) -> Bool {
        !group.isKilobat && !group.id.hasPrefix("com.apple.") && RuntimeVisibility.isAvailable
    }

    /// Moves apps that earlier versions hid with their System Settings switch
    /// onto the allow-list, turning the switch back on.
    private func migrateToRuntime(in index: SettingIndex) async throws {
        for group in store.state.groups where !group.isRuntime && Self.prefersRuntime(group) {
            guard let i = store.state.index(of: group.id) else { continue }
            if store.state.owned.contains(group.id) {
                guard let box = index.control(for: group), (try? await MenuSettings.set(box, on: true)) != nil else { continue }
                store.state.owned.remove(group.id)
            }
            store.state.groups[i].usesRuntimeVisibility = true
        }
    }

    /// Restores every switch this app turned off. Used when quitting.
    func restoreAll() async throws {
        revealWatch?.cancel()
        let owned = store.state.groups.filter { store.state.owned.contains($0.id) }
        let index = try await switches(for: owned)
        for group in owned {
            try await restore(group, in: index)
            store.state.owned.remove(group.id)
        }
    }

    /// Lifts the allow-list while a microphone or camera is in use, so macOS
    /// can show which app records. Re-applied when capture stops.
    func setCaptureActive(_ active: Bool) async throws { try await runtime.setSuspended(active) }

    /// The System Settings switches, read only when one of `groups` needs them.
    /// Apps on the allow-list and Kilobat never do, so most actions leave
    /// System Settings alone.
    private func switches(for groups: [Group]) async throws -> SettingIndex {
        groups.contains(where: \.usesSwitch) ? try await MenuSettings.load() : SettingIndex(switches: [:])
    }

    /// Re-sends the runtime rule after apps launch or quit.
    func refreshRuntimeRule() async throws { try await runtime.refresh() }

    /// A troubleshooting report; see Diagnostics.
    func diagnosticsReport() async -> String {
        let hidden = store.state.groups.map(\.id)
        let runtimeHidden = runtime.excluded.sorted()
        // Through the gate, so the report never catches a reorder mid-drag.
        return await gate.run {
            await Task.detached(priority: .userInitiated) {
                await Diagnostics.report(hidden: hidden, runtimeHidden: runtimeHidden)
            }.value
        }
    }

    func appLaunched(_ bundleID: String?) {
        for group in store.state.groups where group.ownerID == bundleID { attemptedPreviews.remove(group.id) }
    }

    // MARK: Previews

    private func needsPreview(_ id: String) -> Bool {
        store.state.group(id)?.glyphs.contains(where: \.needsCapture) == true
    }

    private var missingPreviews: [Group] {
        store.state.groups.filter { needsPreview($0.id) && !attemptedPreviews.contains($0.id) }
    }

    private func captureMissing(_ group: Group) async {
        guard let live = try? Inventory.read()[group.ownerID], let index = store.state.index(of: group.id) else { return }
        let candidates = group.isKilobat
            ? live.items.filter { Kilobat.key(for: $0).map(Kilobat.id(for:)) == group.id }
            : live.items
        for i in store.state.groups[index].glyphs.indices {
            let saved = store.state.groups[index].glyphs[i]
            guard saved.needsCapture,
                  let item = Item.matching(saved, in: candidates, glyphCount: group.glyphs.count) else { continue }
            let image = await Inventory.snapshot(item, afterPlacement: true)
            if image.snapshot != nil, let index = store.state.index(of: group.id) {
                store.state.groups[index].glyphs[i] = saved.withImage(of: image)
            }
        }
    }

    /// Briefly shows a hidden item to capture its icon. The ownership record
    /// stays in place throughout, so a crash mid-capture still restores it.
    private func recoverPreview(_ group: Group, in index: SettingIndex) async throws {
        let isAvailable = group.isSystemExtra || !NSRunningApplication.runningApplications(withBundleIdentifier: group.ownerID).isEmpty
        guard store.state.owned.contains(group.id), revealed?.id != group.id, !isStopping,
              needsPreview(group.id), isAvailable, attemptedPreviews.insert(group.id).inserted else { return }
        defer { onGlyphsChanged() }
        do {
            try await restore(group, in: index)
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(100))
                await captureMissing(group)
                if isStopping || !needsPreview(group.id) { break }
            }
        } catch {
            // Capture is best effort; hiding the item again is what matters.
        }
        try await hide(group, in: index)
    }

    /// Captures icons that are still missing while `isWanted` stays true.
    func fetchMissingPreviews(while isWanted: @escaping () -> Bool) {
        guard !fetchingPreviews, !missingPreviews.isEmpty, Permissions.screenCapture else { return }
        fetchingPreviews = true
        Task {
            defer { fetchingPreviews = false }
            do {
                for group in missingPreviews {
                    guard isWanted(), !isStopping else { break }
                    // Other edits can run between turns, so read the switches each time.
                    try await gate.run { try await recoverPreview(group, in: try await switches(for: [group])) }
                }
            } catch { onError(error) }
        }
    }

    // MARK: Settings window

    func settingsContents(using cached: SettingIndex? = nil) async throws -> SettingsContents {
        var index = cached ?? SettingIndex(switches: [:])
        var notice: String?
        if cached == nil {
            // Without System Settings only its switch-based items are unavailable;
            // everything else can still be arranged.
            do { index = try await MenuSettings.load() } catch { notice = error.localizedDescription }
        }
        if Permissions.screenCapture {
            for group in missingPreviews { try await recoverPreview(group, in: index) }
        }
        let (live, slots) = try await Task.detached(priority: .userInitiated) {
            let live = try Inventory.settingsInventory()
            return (live, MenuBarOrder.slots(in: live))
        }.value

        var all = live.mapValues(\.record)
        let kilobat = all.removeValue(forKey: Kilobat.owner)
            ?? (Kilobat.isRunning ? Group(id: Kilobat.owner, name: "Kilobat", settingsNames: ["Kilobat"], glyphs: []) : nil)
        if let kilobat {
            for row in Kilobat.rows(kilobat) { all[row.id] = row }
        }
        for saved in store.state.groups { all[saved.id] = saved }
        // A hidden status item keeps its Accessibility element; don't list it.
        if !Preferences.shared.showsStatusIcon, let own = Bundle.main.bundleIdentifier { all[own] = nil }
        let selected = Set(store.state.groups.map(\.id))

        var entries: [(item: SettingsItem, x: CGFloat)] = []
        let rows = all.values.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        for row in rows {
            guard let availability = availability(of: row, selected: selected.contains(row.id), in: index) else { continue }
            let note: String? = switch availability {
            case .available: nil
            case .locked(let reason): reason
            }
            let placements = slots.filter { $0.id == row.id || $0.id.hasPrefix(row.id + "|") }
            if !placements.isEmpty && !selected.contains(row.id) {
                for slot in placements {
                    let glyph = row.id == Bundle.main.bundleIdentifier ? nil : await Inventory.snapshot(slot.item)
                    let name = placements.count > 1 ? row.displayName + " · " + slot.item.label : row.displayName
                    entries.append((SettingsItem(id: slot.id, group: row.id, name: name,
                                                 icon: IconRenderer.icon(for: row, glyph: glyph), note: note), slot.rect.midX))
                }
            } else {
                let glyphs: [Glyph?] = row.glyphs.isEmpty ? [nil] : row.glyphs
                for glyph in glyphs {
                    let id = glyphs.count > 1 ? row.id + "|" + (glyph?.itemID ?? "") : row.id
                    entries.append((SettingsItem(id: id, group: row.id, name: row.displayName,
                                                 icon: IconRenderer.icon(for: row, glyph: glyph), note: note), .greatestFiniteMagnitude))
                }
            }
        }
        let items = entries.sorted { $0.x == $1.x ? $0.item.id < $1.item.id : $0.x < $1.x }.map(\.item)
        return SettingsContents(items: items, groups: all, hiddenGroups: store.state.groups.map(\.id), index: index, notice: notice)
    }

    private enum Availability {
        case available
        case locked(String)
    }

    /// nil means the item is already turned off outside Enclosure Bar and is not listed.
    private func availability(of row: Group, selected: Bool, in index: SettingIndex) -> Availability? {
        if row.id == Bundle.main.bundleIdentifier { return .locked("The Enclosure Bar button stays in the menu bar") }
        guard !selected else { return .available }
        if let key = Kilobat.key(for: row) {
            let app = Group(id: Kilobat.owner, name: "Kilobat", settingsNames: row.settingsNames, glyphs: [])
            let allowed = index.control(for: app).flatMap { try? MenuSettings.isOn($0) } ?? true
            return Kilobat.isOn(key) && allowed ? .available : nil
        }
        if let control = index.control(for: row) {
            return (try? MenuSettings.isOn(control)) == false ? nil : .available
        }
        if row.id.hasPrefix("com.apple.") || !RuntimeVisibility.isAvailable {
            return .locked("This item stays in the menu bar")
        }
        return .available
    }

    /// Applies one edit from the settings window and returns the resulting
    /// left-to-right order of the menu bar.
    func apply(_ choice: SettingsChoice, to contents: SettingsContents) async throws -> [String] {
        let wanted = Set(choice.hidden)
        let selected = Set(store.state.groups.map(\.id))
        if wanted != selected {
            let index = try await freshIndex(for: wanted.symmetricDifference(selected), in: contents)
            for group in store.state.groups where !wanted.contains(group.id) {
                if store.state.owned.contains(group.id) { try await restore(group, in: index, waitForPlacement: true) }
                store.state.owned.remove(group.id)
                attemptedPreviews.remove(group.id)
                store.state.groups.removeAll { $0.id == group.id }
            }
            for id in wanted.subtracting(selected).sorted() {
                try await add(id, from: contents, in: index)
            }
        }

        let rank = choice.hidden.enumerated().reduce(into: [String: Int]()) { ranks, entry in
            if ranks[entry.element] == nil { ranks[entry.element] = entry.offset }
        }
        let ordered = store.state.groups.sorted { rank[$0.id, default: .max] < rank[$1.id, default: .max] }
        if store.state.groups.map(\.id) != ordered.map(\.id) { store.state.groups = ordered }

        let restored = selected.subtracting(wanted)
        let appearing = Set(contents.items.filter { restored.contains($0.group) }.map(\.id))
        let names = Dictionary(contents.items.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return try await Task.detached(priority: .userInitiated) {
            try MenuBarOrder.apply(shown: choice.shown, moved: choice.moved, appearing: appearing, names: names)
        }.value
    }

    /// Kilobat and runtime visibility change directly. Reopen System Settings
    /// only if a switch this edit needs has gone stale.
    private func freshIndex(for ids: Set<String>, in contents: SettingsContents) async throws -> SettingIndex {
        let stale = ids.contains { id in
            guard let group = contents.groups[id], group.usesSwitch else { return false }
            // Unread (System Settings was unavailable when Settings opened) or gone stale.
            guard let box = contents.index.control(for: group) else { return contents.index.switches.isEmpty }
            return (try? MenuSettings.isOn(box)) == nil
        }
        return stale ? try await MenuSettings.load() : contents.index
    }

    private func add(_ id: String, from contents: SettingsContents, in index: SettingIndex) async throws {
        guard var record = contents.groups[id] else { throw BarError("The selected item is no longer available.") }
        if let key = Kilobat.key(for: record) {
            guard Kilobat.isOn(key) else { throw BarError("\(record.name) is already off in Kilobat.") }
            record.glyphs = [Glyph(itemID: key, label: record.name, snapshot: nil, width: 0)]
        } else {
            let hosted = try Inventory.read()[id]
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first
            guard let live = hosted ?? app.flatMap(Inventory.nativeExtras(of:)) else {
                throw BarError("\(record.displayName) left the menu bar. Reopen Settings to refresh the list.")
            }
            record.glyphs = []
            for item in live.items { record.glyphs.append(await Inventory.snapshot(item, afterPlacement: true)) }
            if Self.prefersRuntime(record) {
                record.usesRuntimeVisibility = true
            } else if let box = index.control(for: record) {
                record.usesRuntimeVisibility = nil
                guard try MenuSettings.isOn(box) else { throw BarError("\(record.name) is already hidden.") }
            } else {
                throw BarError("No visibility control is available for \(record.name).")
            }
        }
        store.state.groups.append(record)
        do {
            try await hide(record, in: index, capture: true)
        } catch {
            // Undo this item only; earlier items in the same edit stay hidden.
            if store.state.owned.contains(id) { try await restore(record, in: index) }
            store.state.owned.remove(id)
            store.state.groups.removeAll { $0.id == id }
            throw error
        }
    }

    // MARK: Opening a hidden item

    /// Opens a hidden item's menu: directly when its app still exposes the
    /// menu, otherwise by revealing it in the menu bar and clicking it. The item
    /// is hidden again once its menu closes.
    func open(groupID: String, glyphIndex: Int) async throws {
        guard let group = store.state.group(groupID), group.glyphs.indices.contains(glyphIndex) else { return }
        let glyph = group.glyphs[glyphIndex]
        try await endReveal()
        if group.isRuntime, let native = Inventory.nativeMenu(for: group, glyph: glyph) {
            AXUIElementSetMessagingTimeout(native, 0.25)
            let result = AX.press(native)
            if result == .success || result == .cannotComplete { return }
        }
        let index = try await switches(for: [group])
        revealed = group
        do {
            let item = try await reveal(group, glyph: glyph, in: index)
            let refreshed = await Inventory.snapshot(item, afterPlacement: true)
            if refreshed.snapshot != nil, let i = store.state.index(of: group.id),
               store.state.groups[i].glyphs.indices.contains(glyphIndex) {
                store.state.groups[i].glyphs[glyphIndex] = glyph.withImage(of: refreshed)
                onGlyphsChanged()
            }
            try await click(item, of: group)
        } catch {
            try await endReveal()
            throw error
        }
    }

    private func reveal(_ group: Group, glyph: Glyph, in index: SettingIndex) async throws -> Item {
        if let key = Kilobat.key(for: group) {
            if Kilobat.isOn(key) { _ = try await Kilobat.change(key, on: false) }
            if let item = try await Kilobat.change(key, on: true).item { return item }
        } else {
            try await restore(group, in: index)
            for _ in 0..<22 {
                let items = try Inventory.read()[group.ownerID]?.items ?? []
                if let item = Item.matching(glyph, in: items, glyphCount: group.glyphs.count) { return item }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        throw BarError("\(group.displayName) is not currently offering this menu bar item.")
    }

    private func click(_ item: Item, of group: Group) async throws {
        // A menu or popover may belong to Control Center or a separate host.
        let hosts = group.id.hasPrefix("com.apple.") ? ["com.apple.controlcenter", "com.apple.notificationcenterui", Inventory.agentID] : []
        let owners = Set([AX.pid(item.element)] + hosts.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).map(\.processIdentifier)
        })
        let previous = Self.windows(of: owners)
        var clicked = false
        if group.isKilobat || group.isRuntime {
            clicked = try await Inventory.clickWhenPlaced(item)
        }
        if !clicked {
            if group.isKilobat { throw BarError("Kilobat’s button could not be reached on this menu bar.") }
            AXUIElementSetMessagingTimeout(item.element, 0.20)
            let outcome = AX.press(item.element)
            // Native tracking menus can hold the AX reply until they close.
            guard outcome == .success || outcome == .cannotComplete else {
                throw BarError("\(group.displayName) could not open its menu.")
            }
        }
        var opened = Set<UInt32>()
        if group.isKilobat {
            // A newly inserted item can take its first click before Kilobat
            // attaches its popover. Retry once if no window opened.
            for attempt in 0..<2 where opened.isEmpty {
                for _ in 0..<12 {
                    opened = Self.windows(of: owners).subtracting(previous)
                    if !opened.isEmpty { break }
                    try await Task.sleep(for: .milliseconds(75))
                }
                if opened.isEmpty && attempt == 0 { _ = try await Inventory.clickWhenPlaced(item) }
            }
            guard !opened.isEmpty else {
                throw BarError("Kilobat did not open its \(group.displayName) menu. The item was returned to Enclosure Bar.")
            }
        }
        watchUntilClosed(owners: owners, previous: previous, opened: opened)
    }

    /// Keeps the revealed item in place until the windows it opened close.
    private func watchUntilClosed(owners: Set<pid_t>, previous: Set<UInt32>, opened: Set<UInt32>) {
        revealWatch = Task {
            var appeared = opened
            for tick in 0... {
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                let now = Self.windows(of: owners)
                if tick < 8 { appeared.formUnion(now.subtracting(previous)) }
                if tick >= 8 && appeared.isDisjoint(with: now) { break }
            }
            do {
                try await gate.run {
                    guard !Task.isCancelled, !isStopping else { return }
                    revealWatch = nil
                    try await endReveal()
                }
            } catch { onError(error) }
        }
    }

    private static func windows(of owners: Set<pid_t>) -> Set<UInt32> {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(windows.compactMap { window in
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t, owners.contains(owner) else { return nil }
            return window[kCGWindowNumber as String] as? UInt32
        })
    }

    /// Hides the revealed item again, if there is one.
    func endReveal() async throws {
        revealWatch?.cancel()
        revealWatch = nil
        guard let group = revealed else { return }
        // Clear first: if hiding fails, the item simply stays visible (and is
        // still restored on quit) instead of blocking every later action.
        revealed = nil
        try await hide(group, in: try await switches(for: [group]))
    }
}
