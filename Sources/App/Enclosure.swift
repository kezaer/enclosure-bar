import AppKit

@MainActor
final class Enclosure {
    let store = Store()
    let gate = SerialGate()
    let runtime: RuntimeVisibility

    init(runtime: RuntimeVisibility? = nil) { self.runtime = runtime ?? RuntimeVisibility() }

    /// Apps whose items were in the menu bar at some point this session.
    private var seenInBar = Set<String>()

    private var revealed: Group?
    private var previewAfterClose: (groupID: String, index: Int, item: Item, rect: CGRect)?
    private var revealWatch: Task<Void, Never>?
    /// The « overflow was expanded to show the revealed item.
    private var expandedOverflow = false
    private var neededOverflow = Set<String>()
    private var attemptedPreviews = Set<String>()
    private var fetchingPreviews = false
    private var refreshingIcons = false
    /// When each hidden group's icons were last photographed, as system uptime.
    private var capturedAt = [String: TimeInterval]()
    private var visiblePreviews: [String: (element: AXUIElement, icon: NSImage, capturedAt: Double)] = [:]

    var agentSessionActive = false
    var isStopping = false
    var onGlyphsChanged: () -> Void = {}
    var onError: (Error) -> Void = { _ in }

    var groups: [Group] { store.state.groups }

    /// What the pill lists: macOS's own items, which are always available, and
    /// hidden apps that are running. A closed app stays hidden but has no menu
    /// bar item to open, so it reappears in the pill once it launches.
    var pillGroups: [Group] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return store.state.groups.filter { Self.isAvailable($0, running: running) }
    }

    nonisolated static func isAvailable(_ group: Group, running: Set<String>) -> Bool {
        group.isSystemExtra || group.ownerID.hasPrefix("com.apple.") || running.contains(group.ownerID)
    }
    var revealedGroupID: String? { revealed?.id }
    var hasChangesToRestore: Bool { !store.state.restoreOnQuit.isEmpty }
    var hasRuntimeRule: Bool { !runtime.excluded.isEmpty }

    func perform(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            guard !isStopping else { return }
            do { try await gate.run { if !agentSessionActive { try await work() } } } catch { onError(error) }
        }
    }

    private func control(for group: Group, in index: SettingIndex) throws -> AXUIElement {
        guard let box = index.control(for: group) else {
            throw BarError("Couldn’t identify a unique Menu Bar switch for \(group.displayName). Its switch can be restored in System Settings → Menu Bar.")
        }
        return box
    }

    func hide(_ group: Group, in index: SettingIndex, capture: Bool = false) async throws {
        defer { Inventory.invalidate() }
        if let key = Kilobat.key(for: group) {
            guard Kilobat.isOn(key) else {
                if store.state.restoreOnQuit.contains(group.id) { return }
                throw BarError("\(group.displayName) is already off in Kilobat.")
            }
            store.state.restoreOnQuit.insert(group.id)
            let (_, image) = try await Kilobat.setButton(key, shown: false, capturingFirst: capture)
            if let image, let i = store.state.index(of: group.id) {
                store.state.groups[i].glyphs = [Glyph(itemID: key, label: image.label, snapshot: image.snapshot,
                                                      pointWidth: image.pointWidth, isSettled: image.isSettled)]
            }
        } else if group.hiding == .allowList {
            store.state.restoreOnQuit.insert(group.id)
            try await runtime.setExcluded(runtime.excluded.union([group.id]))
        } else {
            let box = try control(for: group, in: index)
            if !store.state.restoreOnQuit.contains(group.id) {
                guard try await Task.detached(operation: { try MenuSettings.isOn(box) }).value else {
                    throw BarError("\(group.displayName) is already turned off in System Settings.")
                }
                store.state.restoreOnQuit.insert(group.id)
            }
            try await restoreShowMode(group, in: index)
            try await MenuSettings.set(box, on: false)
        }
    }

    /// Sets an item's menu back to "Show When Active" if opening it chose
    /// "Always Show". Its menu only works while the switch is on, so a record
    /// left by a crash while it was off waits for the next reveal or quit.
    private func restoreShowMode(_ group: Group, in index: SettingIndex) async throws {
        guard store.state.showWhenActive.contains(group.id), let popup = index.mode(for: group),
              await Task.detached(operation: { AX.attribute(popup, "AXEnabled") as? Bool == true }).value else { return }
        try await MenuSettings.setShowMode(popup, .whenActive)
        store.state.showWhenActive.remove(group.id)
        Diagnostics.log("Open \(group.id): set back to Show When Active")
    }

    func restore(_ group: Group, in index: SettingIndex, waitForPlacement: Bool = false) async throws {
        defer { Inventory.invalidate() }
        if let key = Kilobat.key(for: group) {
            if waitForPlacement && !Kilobat.isOn(key) {
                _ = try await Kilobat.setButton(key, shown: true)
            } else {
                try Kilobat.set(key, on: true)
            }
        } else if group.hiding == .allowList {
            try await runtime.setExcluded(runtime.excluded.subtracting([group.id]))
        } else {
            try await MenuSettings.set(try control(for: group, in: index), on: true)
            try await restoreShowMode(group, in: index)
        }
    }

    func applySaved() async throws {
        let start = ProcessInfo.processInfo.systemUptime
        defer { Diagnostics.duration("Apply saved choices finished", since: start) }
        func hideRuntimeGroups() async throws {
            guard RuntimeVisibility.isAvailable else { return }
            let ids = Set(groups.filter { $0.hiding == .allowList }.map(\.id))
            guard !ids.isEmpty else { return }
            if !ids.isSubset(of: store.state.restoreOnQuit) { store.state.restoreOnQuit.formUnion(ids) }
            try await runtime.setExcluded(ids)
        }
        try await hideRuntimeGroups()
        // Apps are hidden even when System Settings can't be read: only the
        // Apple items depend on its switches.
        var index = SettingIndex.unread
        var settingsError: Error?
        do { index = try await switchesIfNeeded(for: store.state.groups) } catch { settingsError = error }
        if settingsError == nil {
            try await splitWholeKilobatGroup(in: index)
            try await migrateToRuntime(in: index)
            if RuntimeVisibility.isAvailable, groups.contains(where: { $0.hiding == .allowList && !runtime.excluded.contains($0.id) }) {
                try await hideRuntimeGroups()
            }
        }
        for group in store.state.groups where group.hiding != .allowList {
            if settingsError != nil && group.hiding == .systemSwitch { continue }
            try await hide(group, in: index)
        }
        if let settingsError { throw settingsError }
    }

    /// Early versions hid Kilobat as one group; it is now one row per button.
    private func splitWholeKilobatGroup(in index: SettingIndex) async throws {
        guard let whole = store.state.group(Kilobat.owner) else { return }
        if store.state.restoreOnQuit.contains(whole.id) { try await restore(whole, in: index) }
        for var row in Kilobat.rows(whole) {
            guard let key = Kilobat.key(for: row), Kilobat.isOn(key), store.state.group(row.id) == nil else { continue }
            row.glyphs = [Glyph(itemID: key, label: row.name, snapshot: nil, pointWidth: 0)]
            store.state.groups.append(row)
        }
        store.state.groups.removeAll { $0.id == whole.id }
        store.state.restoreOnQuit.remove(whole.id)
    }

    private static func prefersRuntime(_ group: Group) -> Bool {
        !group.isKilobat && !group.id.hasPrefix("com.apple.") && RuntimeVisibility.isAvailable
    }

    private func migrateToRuntime(in index: SettingIndex) async throws {
        for group in store.state.groups where group.hiding != .allowList && Self.prefersRuntime(group) {
            guard let i = store.state.index(of: group.id) else { continue }
            if store.state.restoreOnQuit.contains(group.id) {
                guard let box = index.control(for: group), (try? await MenuSettings.set(box, on: true)) != nil else { continue }
                store.state.restoreOnQuit.remove(group.id)
            }
            store.state.groups[i].hidesWithAllowList = true
        }
    }

    func restoreAll() async throws {
        previewAfterClose = nil
        revealWatch?.cancel()
        revealWatch = nil
        revealed = nil
        if expandedOverflow { Overflow.collapse() }
        expandedOverflow = false
        let owned = store.state.groups.filter { store.state.restoreOnQuit.contains($0.id) }
        let index = try await switchesIfNeeded(for: owned)
        for group in owned {
            try await restore(group, in: index)
            store.state.restoreOnQuit.remove(group.id)
        }
    }

    /// Apps hidden by the allow-list come back in place when the rule lifts
    /// (Pause, quitting). Kept left of every shown item,
    /// they leave the right side of the menu bar as arranged. Best effort: an
    /// item behind the notch can't be dragged.
    private func moveToStart(_ groupIDs: Set<String>) async {
        let hidden = runtime.excluded
        do {
            try await Task.detached(priority: .userInitiated) { try MenuBarOrder.moveToStart(groupIDs, hidden: hidden) }.value
        } catch {
            Diagnostics.log("Couldn’t move \(groupIDs.sorted()) left of the shown items: \(error.localizedDescription)")
        }
    }

    private func switchesIfNeeded(for groups: [Group]) async throws -> SettingIndex {
        let systemGroups = groups.filter { $0.hiding == .systemSwitch }
        return systemGroups.isEmpty ? .unread : try await MenuSettings.load(for: systemGroups)
    }

    func refreshRuntimeRule() async throws { try await runtime.refresh() }

    func diagnosticsReport() async -> String {
        let hidden = store.state.groups.map(\.id)
        let runtimeHidden = runtime.excluded.sorted()
        return await gate.run {
            await Task.detached(priority: .userInitiated) {
                await Diagnostics.report(hidden: hidden, runtimeHidden: runtimeHidden)
            }.value
        }
    }

    func appLaunched(_ bundleID: String?) {
        for group in store.state.groups where group.ownerID == bundleID { attemptedPreviews.remove(group.id) }
    }

    private func needsPreview(_ id: String) -> Bool {
        store.state.group(id)?.glyphs.contains(where: \.needsCapture) == true
    }

    private var missingPreviews: [Group] {
        store.state.groups.filter { needsPreview($0.id) && !attemptedPreviews.contains($0.id) }
    }

    private func captureMissing(_ group: Group) async {
        guard let live = await Task.detached(operation: {
            try? Inventory.read(owners: [group.isSystemExtra ? Inventory.agentID : group.ownerID])[group.ownerID]
        }).value, let index = store.state.index(of: group.id) else { return }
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

    private func captureByRevealing(_ group: Group, in index: SettingIndex, while isWanted: () -> Bool) async throws {
        let isAvailable = group.isSystemExtra || !NSRunningApplication.runningApplications(withBundleIdentifier: group.ownerID).isEmpty
        guard isWanted(), store.state.restoreOnQuit.contains(group.id), revealed?.id != group.id, !isStopping,
              needsPreview(group.id), isAvailable, attemptedPreviews.insert(group.id).inserted else { return }
        defer { onGlyphsChanged() }
        do {
            try await restore(group, in: index)
            if group.hiding == .systemSwitch { try await alwaysShow(group, in: index) }
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(100))
                if isStopping || !isWanted() {
                    attemptedPreviews.remove(group.id)
                    break
                }
                await captureMissing(group)
                if !needsPreview(group.id) { break }
            }
        } catch {
            Diagnostics.log("Couldn’t capture \(group.id): \(error.localizedDescription)")
        }
        try await hide(group, in: index)
    }

    /// Hidden icons aren't drawn anywhere, so a changed one (a count, a
    /// status) can only be photographed while shown. Shows the apps whose
    /// pictures are older than `age` a few at a time, photographs them and
    /// hides them again. Apps hidden with a System Settings switch or in
    /// Kilobat are left out: showing those takes much longer.
    func refreshIcons(olderThan age: TimeInterval, while isWanted: @escaping () -> Bool) {
        guard !agentSessionActive, !refreshingIcons, !isStopping, Permissions.screenCapture else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let stale = store.state.groups.filter { group in
            group.hiding == .allowList && !group.isKilobat && running.contains(group.ownerID)
                && now - (capturedAt[group.id] ?? -.infinity) >= age
        }.map(\.id)
        guard !stale.isEmpty else { return }
        refreshingIcons = true
        Task {
            defer { refreshingIcons = false }
            // A few at a time, so they fit beside the notch rather than in the overflow.
            for start in stride(from: 0, to: stale.count, by: 3) {
                guard isWanted(), !agentSessionActive, !isStopping else { break }
                let chunk = Set(stale[start..<min(start + 3, stale.count)])
                do {
                    try await gate.run {
                        guard isWanted(), !agentSessionActive, !isStopping else { return }
                        let ids = chunk.filter { revealed?.id != $0 && runtime.excluded.contains($0) }
                        guard !ids.isEmpty else { return }
                        let began = ProcessInfo.processInfo.systemUptime
                        // Under a still picture of the bar, so its icons don't visibly shift.
                        let cover = await BarCover.show()
                        var pending = ids
                        do {
                            try await runtime.setExcluded(runtime.excluded.subtracting(ids))
                            Inventory.invalidate()
                            var shots = [String: Data]()
                            for _ in 0..<14 where !pending.isEmpty {
                                try? await Task.sleep(for: .milliseconds(80))
                                for id in pending where await recapture(id, previous: &shots) { pending.remove(id) }
                            }
                            try await runtime.setExcluded(runtime.excluded.union(ids))
                            Inventory.invalidate()
                        } catch {
                            await cover?.remove()
                            throw error
                        }
                        await cover?.remove()
                        let done = ProcessInfo.processInfo.systemUptime
                        // Also when it failed (in the overflow, say), so it isn't retried at once.
                        for id in ids { capturedAt[id] = done }
                        Diagnostics.log(String(format: "Refreshed icons of %@ in %.2f s%@%@", ids.sorted().joined(separator: ", "), done - began,
                                               pending.isEmpty ? "" : "; not seen: " + pending.sorted().joined(separator: ", "),
                                               cover == nil ? " (uncovered)" : ""))
                    }
                } catch {
                    Diagnostics.log("Icon refresh: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Photographs a shown group's icons again. A shown icon fades in, so a
    /// picture counts once it matches the one before it in `previous`. True
    /// once all of the group's icons were seen.
    private func recapture(_ id: String, previous: inout [String: Data]) async -> Bool {
        guard let group = store.state.group(id) else { return true }
        guard let live = await Task.detached(operation: { try? Inventory.read(owners: [group.ownerID])[group.ownerID] }).value
        else { return false }
        var all = true
        for (i, saved) in group.glyphs.enumerated() {
            guard let item = Item.matching(saved, in: live.items, glyphCount: group.glyphs.count) else { all = false; continue }
            let image = await Inventory.snapshot(item)
            let key = "\(id)#\(i)"
            guard let png = image.snapshot else { all = false; continue }
            defer { previous[key] = png }
            guard previous[key] == png else { all = false; continue }
            if let index = store.state.index(of: id), store.state.groups[index].glyphs.indices.contains(i),
               store.state.groups[index].glyphs[i].snapshot != image.snapshot {
                store.state.groups[index].glyphs[i] = saved.withImage(of: Glyph(itemID: saved.itemID, label: saved.label, snapshot: image.snapshot,
                                                                              pointWidth: image.pointWidth, isSettled: true))
                onGlyphsChanged()
            }
        }
        return all
    }

    func fetchMissingPreviews(while isWanted: @escaping () -> Bool) {
        guard !agentSessionActive, !fetchingPreviews, !missingPreviews.isEmpty, Permissions.screenCapture else { return }
        fetchingPreviews = true
        Task {
            defer { fetchingPreviews = false }
            do {
                for group in missingPreviews {
                    guard !agentSessionActive, isWanted(), !isStopping else { break }
                    try await gate.run {
                        guard !agentSessionActive, isWanted(), !isStopping else { return }
                        try await captureByRevealing(group, in: try await switchesIfNeeded(for: [group]), while: isWanted)
                    }
                }
            } catch { onError(error) }
        }
    }

    func settingsContents(using cached: SettingIndex? = nil) async throws -> SettingsContents {
        let start = ProcessInfo.processInfo.systemUptime
        async let inventory = Task.detached(priority: .userInitiated) {
            let live = try await Inventory.inventoryIncludingConcealed()
            return (live, MenuBarOrder.slots(in: live), ProcessInfo.processInfo.systemUptime)
        }.value

        var index = cached ?? .unread
        var notice: String?
        if cached == nil {
            do { index = try await MenuSettings.load() } catch { notice = error.localizedDescription }
        }
        let loaded = ProcessInfo.processInfo.systemUptime
        try Task.checkCancellation()
        let (live, slots, inventoried) = try await inventory
        if cached == nil {
            Diagnostics.log(String(format: "Settings read: System Settings %.2f s, menu bar %.2f s", loaded - start, inventoried - start))
        }

        let placed = Set(slots.compactMap { NSRunningApplication(processIdentifier: AX.pid($0.item.element))?.bundleIdentifier })
        seenInBar.formUnion(placed)
        if runtime.isActive, let concealed = concealedOutsideApplications(placed: placed) {
            notice = [notice, concealed].compactMap { $0 }.joined(separator: " ")
        }

        var all = live.mapValues(\.record)
        let kilobat = all.removeValue(forKey: Kilobat.owner)
            ?? (Kilobat.isRunning ? Group(id: Kilobat.owner, name: "Kilobat", settingsNames: ["Kilobat"], glyphs: []) : nil)
        if let kilobat {
            for row in Kilobat.rows(kilobat) { all[row.id] = row }
        }
        // Closed apps stay hidden but aren't listed, as in the pill.
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        for saved in store.state.groups {
            if Self.isAvailable(saved, running: running) { all[saved.id] = saved } else { all[saved.id] = nil }
        }
        // A hidden status item keeps its Accessibility element; don't list it.
        if !Preferences.shared.showsStatusIcon, let own = Bundle.main.bundleIdentifier { all[own] = nil }
        let selected = Set(store.state.groups.map(\.id))

        let canCapture = Permissions.screenCapture
        let now = ProcessInfo.processInfo.systemUptime
        visiblePreviews = visiblePreviews.filter { canCapture && now - $0.value.capturedAt < 30 }
        var entries: [(item: SettingsItem, x: CGFloat)] = []
        let rows = all.values.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        let runtimeAvailable = RuntimeVisibility.isAvailable
        let availability = await Task.detached(priority: .userInitiated) { [index] in
            rows.map { Self.availability(of: $0, selected: selected.contains($0.id), in: index, runtimeAvailable: runtimeAvailable) }
        }.value
        let placementsByGroup = Dictionary(grouping: slots) { String($0.id.prefix { $0 != "|" }) }
        for (row, availability) in zip(rows, availability) {
            let lockReason: String?
            switch availability {
            case .unlisted: continue
            case .available: lockReason = nil
            case .locked(let reason): lockReason = reason
            }
            let placements = placementsByGroup[row.id] ?? []
            if !placements.isEmpty && !selected.contains(row.id) {
                for slot in placements {
                    let cached = visiblePreviews[slot.id]
                    let icon = cached.flatMap { CFEqual($0.element, slot.item.element) ? $0.icon : nil }
                    let name = placements.count > 1 ? row.displayName + " · " + slot.item.label : row.displayName
                    entries.append((SettingsItem(id: slot.id, groupID: row.id, name: name,
                                                 icon: icon ?? IconRenderer.icon(for: row), lockReason: lockReason), slot.rect.midX))
                }
            } else {
                let glyphs: [Glyph?] = row.glyphs.isEmpty ? [nil] : row.glyphs
                for glyph in glyphs {
                    let id = glyphs.count > 1 ? row.id + "|" + (glyph?.itemID ?? "") : row.id
                    entries.append((SettingsItem(id: id, groupID: row.id, name: row.displayName,
                                                 icon: IconRenderer.icon(for: row, glyph: glyph), lockReason: lockReason), .greatestFiniteMagnitude))
                }
            }
        }
        let items = entries.sorted { $0.x == $1.x ? $0.item.id < $1.item.id : $0.x < $1.x }.map(\.item)
        return SettingsContents(items: items, groups: all, hiddenGroups: store.state.groups.map(\.id), index: index, notice: notice, slots: slots, observedAt: now)
    }

    /// Visible icons can arrive independently of the rows. Keep successful captures
    /// briefly so reopening Settings needn't screenshot an unchanged item again.
    func loadPreviews(for contents: SettingsContents, update: (String, NSImage) -> Void) async {
        guard Permissions.screenCapture else { return }
        let rows = Dictionary(contents.items.map { ($0.id, $0.groupID) }, uniquingKeysWith: { first, _ in first })
        for slot in contents.slots {
            guard !Task.isCancelled else { return }
            guard let id = rows[slot.id], id != Bundle.main.bundleIdentifier,
                  !contents.hiddenGroups.contains(id), let group = contents.groups[id] else { continue }
            if let cached = visiblePreviews[slot.id], CFEqual(cached.element, slot.item.element) { continue }
            let glyph = await Inventory.snapshot(slot.item)
            guard !Task.isCancelled, glyph.snapshot != nil else { continue }
            let icon = IconRenderer.icon(for: group, glyph: glyph)
            visiblePreviews[slot.id] = (slot.item.element, icon, ProcessInfo.processInfo.systemUptime)
            update(slot.id, icon)
        }
    }

    /// Apps whose items macOS keeps out of the menu bar while the rule is
    /// active, because they run from outside /Applications. A hidden item leaves
    /// no trace, so this counts menu-bar-only apps and apps seen in the bar before.
    private func concealedOutsideApplications(placed: Set<String>) -> String? {
        let hidden = Set(store.state.groups.map(\.id))
        let names = NSWorkspace.shared.runningApplications.filter { app in
            guard let id = app.bundleIdentifier, !hidden.contains(id), !placed.contains(id),
                  RuntimeVisibility.isOutsideAllowList(app) else { return false }
            return seenInBar.contains(id) || Self.isStandaloneMenuBarApp(app)
        }.map { $0.localizedName ?? $0.bundleIdentifier ?? "?" }
        guard !names.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: Set(names).sorted())
        return "macOS hides \(list): apps outside Applications can’t show while Enclosure Bar hides apps."
    }

    /// A menu-bar-only app installed on its own: not a helper inside another
    /// app or a Library folder, and not part of macOS.
    private static func isStandaloneMenuBarApp(_ app: NSRunningApplication) -> Bool {
        guard app.activationPolicy == .accessory, let id = app.bundleIdentifier, !id.hasPrefix("com.apple."),
              let path = app.bundleURL?.resolvingSymlinksInPath().path else { return false }
        return !path.contains("/Library/") && !URL(fileURLWithPath: path).deletingLastPathComponent().path.contains(".app/")
    }

    private enum Availability {
        case available
        case locked(String)
        /// Turned off at its source (a System Settings switch or Kilobat), so not in the menu bar at all.
        case unlisted
    }

    private nonisolated static func availability(of row: Group, selected: Bool, in index: SettingIndex, runtimeAvailable: Bool) -> Availability {
        if row.id == Bundle.main.bundleIdentifier { return .locked("The Enclosure Bar button stays in the menu bar") }
        guard !selected else { return .available }
        if let key = Kilobat.key(for: row) {
            let app = Group(id: Kilobat.owner, name: "Kilobat", settingsNames: row.settingsNames, glyphs: [])
            let allowed = index.control(for: app).flatMap { try? MenuSettings.isOn($0) } ?? true
            return Kilobat.isOn(key) && allowed ? .available : .unlisted
        }
        if let control = index.control(for: row) {
            return (try? MenuSettings.isOn(control)) == false ? .unlisted : .available
        }
        if row.id.hasPrefix("com.apple.") || !runtimeAvailable {
            return .locked("This item stays in the menu bar")
        }
        return .available
    }

    func apply(_ choice: SettingsChoice, to contents: SettingsContents) async throws -> [String] {
        let start = ProcessInfo.processInfo.systemUptime
        defer { Diagnostics.duration("Settings edit finished", since: start) }
        let selected = Set(store.state.groups.map(\.id))
        // Hidden apps that were closed had no tile to move, so they stay hidden.
        let listed = Set(contents.items.map(\.groupID))
        let wanted = Set(choice.hiddenGroups).union(selected.subtracting(listed))
        if wanted != selected {
            let index = try await freshIndex(for: wanted.symmetricDifference(selected), in: contents)
            for group in store.state.groups where !wanted.contains(group.id) {
                if store.state.restoreOnQuit.contains(group.id) { try await restore(group, in: index, waitForPlacement: true) }
                store.state.restoreOnQuit.remove(group.id)
                attemptedPreviews.remove(group.id)
                store.state.groups.removeAll { $0.id == group.id }
            }
            for id in wanted.subtracting(selected).sorted() {
                try await add(id, from: contents, in: index)
            }
        }

        let rank = choice.hiddenGroups.enumerated().reduce(into: [String: Int]()) { ranks, entry in
            if ranks[entry.element] == nil { ranks[entry.element] = entry.offset }
        }
        let ordered = store.state.groups.sorted { rank[$0.id, default: .max] < rank[$1.id, default: .max] }
        if store.state.groups.map(\.id) != ordered.map(\.id) { store.state.groups = ordered }

        let restored = selected.subtracting(wanted)
        let appearing = Set(contents.items.filter { restored.contains($0.groupID) }.map(\.id))
        if choice.moved.isEmpty && wanted == selected { return choice.shown }
        let names = Dictionary(contents.items.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return try await Task.detached(priority: .userInitiated) {
            try MenuBarOrder.apply(shown: choice.shown, moved: choice.moved, appearing: appearing, names: names)
        }.value
    }

    private func freshIndex(for ids: Set<String>, in contents: SettingsContents) async throws -> SettingIndex {
        let stale = await Task.detached(priority: .userInitiated) {
            ids.contains { id in
                guard let group = contents.groups[id], group.hiding == .systemSwitch else { return false }
                guard let box = contents.index.control(for: group) else { return !contents.index.isRead }
                return (try? MenuSettings.isOn(box)) == nil
            }
        }.value
        return stale ? try await MenuSettings.load() : contents.index
    }

    private func add(_ id: String, from contents: SettingsContents, in index: SettingIndex) async throws {
        guard var record = contents.groups[id] else { throw BarError("The selected item is no longer available.") }
        if let key = Kilobat.key(for: record) {
            guard Kilobat.isOn(key) else { throw BarError("\(record.name) is already off in Kilobat.") }
            record.glyphs = [Glyph(itemID: key, label: record.name, snapshot: nil, pointWidth: 0)]
        } else {
            let owner = record.isSystemExtra ? Inventory.agentID : id
            let live = try await Task.detached(priority: .userInitiated) { () throws -> LiveGroup? in
                if let hosted = try Inventory.read(owners: [owner])[id] { return hosted }
                return NSRunningApplication.runningApplications(withBundleIdentifier: id).first.flatMap(Inventory.nativeExtras(of:))
            }.value
            guard let live else {
                throw BarError("\(record.displayName) left the menu bar. Reopen Settings to refresh the list.")
            }
            record.glyphs = []
            for item in live.items {
                // A button already laid out when Settings loaded has had time to settle.
                let settled = ProcessInfo.processInfo.systemUptime - contents.observedAt >= 0.55
                    ? contents.slots.first { CFEqual($0.item.element, item.element) }?.rect : nil
                record.glyphs.append(await Inventory.snapshot(item, afterPlacement: true, settledFrame: settled))
            }
            if Self.prefersRuntime(record) {
                record.hidesWithAllowList = true
            } else if let box = index.control(for: record) {
                record.hidesWithAllowList = false
                guard try await Task.detached(operation: { try MenuSettings.isOn(box) }).value else { throw BarError("\(record.name) is already hidden.") }
            } else {
                throw BarError("No visibility control is available for \(record.name).")
            }
        }
        if record.hiding == .allowList { await moveToStart([id]) }
        store.state.groups.append(record)
        do {
            try await hide(record, in: index, capture: true)
        } catch {
            if store.state.restoreOnQuit.contains(id) { try await restore(record, in: index) }
            store.state.restoreOnQuit.remove(id)
            store.state.groups.removeAll { $0.id == id }
            throw error
        }
    }

    /// `beforePress` runs once the item is on screen, just before its menu opens.
    /// `secondary` right-clicks the item, for apps whose context menu differs
    /// from what a click opens.
    func open(groupID: String, glyphIndex: Int, secondary: Bool = false,
              clickedAt: TimeInterval = ProcessInfo.processInfo.systemUptime, beforePress: () -> Void = {}) async throws {
        guard let group = store.state.group(groupID), group.glyphs.indices.contains(glyphIndex) else { return }
        let glyph = group.glyphs[glyphIndex]
        let native = group.hiding == .allowList ? await Task.detached(priority: .userInitiated) {
            Inventory.nativeMenu(for: group, glyph: glyph)
        }.value : nil
        if let prior = revealed, native == nil, !expandedOverflow,
           prior.id != group.id, prior.hiding == .allowList, group.hiding == .allowList,
           !NSRunningApplication.runningApplications(withBundleIdentifier: group.ownerID).isEmpty {
            // Both operations replace the same assertion. One update hides the
            // previous app and reveals the next without two competing writers.
            try await runtime.setExcluded(runtime.excluded.union([prior.id]).subtracting([group.id]))
            revealWatch?.cancel()
            revealWatch = nil
            Inventory.invalidate()
            previewAfterClose = nil
            revealed = group
        } else {
            try await endReveal()
        }
        if let native {
            let observer = await startAppearanceTrace(group: group, owners: [AX.pid(native)], clickedAt: clickedAt)
            let result = await Task.detached(priority: .userInitiated) {
                AXUIElementSetMessagingTimeout(native, 0.25)
                return AX.press(native)
            }.value
            Diagnostics.log("Open \(group.id): pressed its status menu (\(result.rawValue))")
            if result == .success || result == .cannotComplete { return }
            observer?.cancel()
        }
        if group.hiding != .systemSwitch { try requireRunning(group) }
        let loading = ProcessInfo.processInfo.systemUptime
        let index = try await switchesIfNeeded(for: [group])
        if group.hiding == .systemSwitch { Diagnostics.log("Open \(group.id): System Settings read in \(Self.elapsed(since: loading))") }
        revealed = group
        if group.hiding == .systemSwitch { MenuSettings.holdsPane = true }
        do {
            let item = try await reveal(group, glyph: glyph, in: index)
            let overflowKey = group.id + "|" + glyph.itemID
            let placementStart = ProcessInfo.processInfo.systemUptime
            let placement = await Self.placeVisibly(item, previouslyOverflowed: neededOverflow.contains(overflowKey))
            Diagnostics.duration("Open " + group.id + " placement", since: placementStart)
            if placement.expanded { neededOverflow.insert(overflowKey) }
            else if placement.rect != nil { neededOverflow.remove(overflowKey) }
            expandedOverflow = placement.expanded
            // Refresh the icon once the menu closes: hidden icons aren't drawn
            // anywhere, so this is when a changed one (a count, a status) can
            // be seen. Photographing it here would delay the user's press.
            if let rect = placement.rect, !expandedOverflow {
                previewAfterClose = (group.id, glyphIndex, item, rect)
            }
            beforePress()
            if secondary, let rect = placement.rect {
                try await rightClick(item, at: rect, of: group)
            } else if secondary {
                // Out of reach: it stays shown for the user to right-click.
                let owners = owners(of: item, in: group)
                waitForClick(on: item, owners: owners, previous: await Self.windows(of: owners))
            } else {
                try await press(item, at: placement.rect, of: group, clickedAt: clickedAt)
            }
        } catch {
            try await endReveal()
            throw error
        }
    }

    /// The pill lists only running apps, but one can quit before its click lands.
    private func requireRunning(_ group: Group) throws {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: group.ownerID).isEmpty else { return }
        throw BarError("\(group.displayName) isn’t running anymore, so it has no menu bar item to open.")
    }

    private func reveal(_ group: Group, glyph: Glyph, in index: SettingIndex) async throws -> Item {
        if let key = Kilobat.key(for: group) {
            if Kilobat.isOn(key) { _ = try await Kilobat.setButton(key, shown: false) }
            if let item = try await Kilobat.setButton(key, shown: true).item { return item }
        } else {
            var start = ProcessInfo.processInfo.systemUptime
            try await restore(group, in: index)
            if group.hiding == .systemSwitch {
                Diagnostics.log("Open \(group.id): switch on in \(Self.elapsed(since: start))")
                try await alwaysShow(group, in: index)
                start = ProcessInfo.processInfo.systemUptime
            }
            // A busy app can take seconds to publish its item; macOS's own
            // items appear within a fraction of a second.
            let timeout: Double = group.hiding == .systemSwitch ? 3 : 10
            let poll = MenuBarPoll(timeout: timeout, backoff: 100)
            var refreshedRule = false
            repeat {
                // System items are read under MenuBarAgent, not their own ID.
                let items = try await Task.detached(priority: .userInitiated) {
                    try Inventory.read(owners: [group.isSystemExtra ? Inventory.agentID : group.ownerID])[group.ownerID]?.items ?? []
                }.value
                if let item = Item.matching(glyph, in: items, glyphCount: group.glyphs.count) {
                    Diagnostics.log("Open \(group.id): item \(item.itemID) published after \(Self.elapsed(since: start)) (\(items.count) item(s))")
                    return item
                }
                // A just-launched app is missing from the allow-list until the rule is refreshed.
                if !refreshedRule, group.hiding == .allowList,
                   !NSRunningApplication.runningApplications(withBundleIdentifier: group.ownerID).isEmpty {
                    try await runtime.refresh()
                    refreshedRule = true
                }
                try await poll.wait()
            } while !poll.expired
            Diagnostics.log("Open \(group.id): no matching item after \(Self.elapsed(since: start))")
            if group.hiding == .allowList, NSRunningApplication.runningApplications(withBundleIdentifier: group.ownerID).isEmpty {
                throw BarError("\(group.displayName) quit before its menu bar item appeared.")
            }
        }
        throw BarError("\(group.displayName) didn’t appear in the menu bar, so Enclosure Bar couldn’t open it.")
    }

    /// An item set to "Show When Active" stays out of the menu bar when its
    /// switch turns on (Sound, unless audio is playing), so it is shown always
    /// until it hides again.
    private func alwaysShow(_ group: Group, in index: SettingIndex) async throws {
        guard let popup = index.mode(for: group) else { return }
        let start = ProcessInfo.processInfo.systemUptime
        let changed = try await MenuSettings.setShowMode(popup, .always) { @MainActor in
            self.store.state.showWhenActive.insert(group.id)
        }
        guard changed else { return }
        Diagnostics.log("Open \(group.id): Show When Active changed to Always Show in \(Self.elapsed(since: start))")
    }

    private static func elapsed(since start: Double) -> String {
        String(format: "%.2f s", ProcessInfo.processInfo.systemUptime - start)
    }

    /// Waits for the revealed item to settle and makes sure it is on screen,
    /// expanding macOS's « overflow if the item landed behind it (collapsed
    /// again in `endReveal`). Returns the settled frame, or nil.
    private nonisolated static func placeVisibly(_ item: Item, previouslyOverflowed: Bool) async -> (rect: CGRect?, expanded: Bool) {
        var expandedOverflow = false
        let pid = AX.pid(item.element)
        let start = ProcessInfo.processInfo.systemUptime
        var previous = CGRect.zero
        let poll = MenuBarPoll(timeout: 2.5, backoff: 80)
        var triedOverflow = false
        while !poll.expired && !Task.isCancelled {
            let rect = AX.frame(item.element)
            defer { previous = rect }
            if !rect.isEmpty, rect == previous {
                if AX.isButton(of: pid, centeredIn: rect) { return (rect, expandedOverflow) }
                // The host publishes an AX button before layout ends.
                if !triedOverflow, previouslyOverflowed || ProcessInfo.processInfo.systemUptime - start >= 0.3 {
                    triedOverflow = true
                    expandedOverflow = Overflow.expand()
                    Diagnostics.log("Open: item at x=\(Int(rect.midX)) is out of reach; overflow expanded \(expandedOverflow)")
                }
            }
            try? await poll.wait()
        }
        Diagnostics.log("Open: item never became reachable (frame \(AX.frame(item.element)))")
        return (nil, expandedOverflow)
    }

    /// During a timing run, sample WindowServer independently of the AX reply.
    /// A native tracking menu can already be visible when AXPress times out.
    private func startAppearanceTrace(group: Group, owners: Set<pid_t>, clickedAt: TimeInterval,
                                      baseline: Set<UInt32>? = nil) async -> Task<Void, Never>? {
        guard UserDefaults.standard.bool(forKey: "TraceMenuAppearance") else { return nil }
        let previous: Set<UInt32>
        if let baseline { previous = baseline } else { previous = await Self.windows(of: owners) }
        return Task.detached(priority: .userInitiated) {
            let poll = MenuBarPoll(timeout: 0.75, backoff: 25)
            while !Task.isCancelled && !poll.expired {
                if !(await Self.windows(of: owners)).isSubset(of: previous) {
                    Diagnostics.duration("Open " + group.id + " first new owner window", since: clickedAt)
                    return
                }
                try? await poll.wait()
            }
        }
    }

    /// The processes whose windows show that the item's menu or panel opened.
    private func owners(of item: Item, in group: Group) -> Set<pid_t> {
        let hosts = group.id.hasPrefix("com.apple.") ? ["com.apple.controlcenter", "com.apple.notificationcenterui", Inventory.agentID] : []
        return Set([AX.pid(item.element)] + hosts.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).map(\.processIdentifier)
        })
    }

    /// There is no accessibility action for a status item's right-click, so
    /// the pointer clicks it and stays there, as a person's would.
    private func rightClick(_ item: Item, at rect: CGRect, of group: Group) async throws {
        let owners = owners(of: item, in: group)
        let previous = await Self.windows(of: owners)
        var outcome = await click(at: rect, button: .right, owners: owners, previous: previous)
        // A just-shown item can still be laying out, which closes the menu it
        // opened: the next right-click holds.
        for _ in 0..<2 where outcome.flashed {
            try await Task.sleep(for: .milliseconds(250))
            let now = AX.frame(item.element)
            outcome = await click(at: now.isEmpty ? rect : now, button: .right, owners: owners, previous: previous)
        }
        if let opened = outcome.opened {
            Diagnostics.log("Open \(group.id): right-click opened it")
            watchUntilClosed(owners: owners, previous: previous, opened: opened)
        } else if outcome.flashed, let opened = await click(at: AX.frame(item.element).isEmpty ? rect : AX.frame(item.element),
                                                            button: .left, owners: owners, previous: previous).opened {
            Diagnostics.log("Open \(group.id): its context menu kept closing; a click opened its menu")
            watchUntilClosed(owners: owners, previous: previous, opened: opened)
        } else {
            Diagnostics.log("Open \(group.id): right-click opened nothing; left shown for a click")
            waitForClick(on: item, owners: owners, previous: previous)
        }
    }

    /// Clicks the item. `opened` holds the owners' new windows if one opened
    /// and is still open a moment later; `flashed` means one opened and closed.
    private func click(at rect: CGRect, button: CGMouseButton, owners: Set<pid_t>,
                       previous: Set<UInt32>) async -> (opened: Set<UInt32>?, flashed: Bool) {
        let point = CGPoint(x: rect.midX, y: rect.midY)
        await Task.detached(priority: .userInitiated) { Mouse.click(at: point, button: button) }.value
        var opened = Set<UInt32>()
        for _ in 0..<8 where opened.isEmpty {
            try? await Task.sleep(for: .milliseconds(40))
            opened = await Self.windows(of: owners).subtracting(previous)
        }
        guard !opened.isEmpty else { return (nil, false) }
        try? await Task.sleep(for: .milliseconds(150))
        let still = await Self.windows(of: owners).subtracting(previous)
        return still.isEmpty ? (nil, true) : (still, false)
    }

    /// AXPress first: it leaves the pointer alone. Some apps (Kilobat) ignore
    /// it, so a real click follows when nothing opened.
    private func press(_ item: Item, at rect: CGRect?, of group: Group, clickedAt: TimeInterval) async throws {
        let owners = owners(of: item, in: group)
        let previous = await Self.windows(of: owners)
        _ = await startAppearanceTrace(group: group, owners: owners, clickedAt: clickedAt, baseline: previous)
        AXUIElementSetMessagingTimeout(item.element, 0.25)
        let outcome = await Task.detached(priority: .userInitiated) { AX.press(item.element) }.value
        // Native tracking menus can hold the AX reply until they close.
        var opened = await Self.windows(of: owners).subtracting(previous)
        // A menu can still appear after a timed-out reply; a click then would close it.
        for _ in 0..<(outcome == .success ? 5 : 6) where opened.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            opened = await Self.windows(of: owners).subtracting(previous)
        }
        if !opened.isEmpty {
            Diagnostics.log("Open \(group.id): AXPress opened it (\(outcome.rawValue))")
            watchUntilClosed(owners: owners, previous: previous, opened: opened)
        } else if let rect, let clicked = await click(at: rect, button: .left, owners: owners, previous: previous).opened {
            Diagnostics.log("Open \(group.id): AXPress opened nothing (\(outcome.rawValue)); a click opened it")
            watchUntilClosed(owners: owners, previous: previous, opened: clicked)
        } else {
            Diagnostics.log("Open \(group.id): AXPress opened nothing (\(outcome.rawValue)); left shown for a click")
            waitForClick(on: item, owners: owners, previous: previous)
        }
    }

    private func watchUntilClosed(owners: Set<pid_t>, previous: Set<UInt32>, opened: Set<UInt32>) {
        revealWatch = Task {
            await Self.waitUntilClosed(owners: owners, previous: previous, opened: opened)
            await hideAfterWatch()
        }
    }

    /// For an item that didn't open on AXPress: it stays shown for the user
    /// to click, for 10 s or while the pointer is over it. A click that opens
    /// a menu or window keeps it until that closes.
    private func waitForClick(on item: Item, owners: Set<pid_t>, previous: Set<UInt32>) {
        revealWatch = Task {
            var deadline = ProcessInfo.processInfo.systemUptime + 10
            while true {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                let opened = await Self.windows(of: owners).subtracting(previous)
                if !opened.isEmpty {
                    Diagnostics.log("Open: the item was clicked")
                    await Self.waitUntilClosed(owners: owners, previous: previous, opened: opened)
                    break
                }
                let now = ProcessInfo.processInfo.systemUptime
                let rect = await Task.detached { AX.frame(item.element) }.value
                if let pointer = CGEvent(source: nil)?.location, !rect.isEmpty, rect.insetBy(dx: -2, dy: -4).contains(pointer) {
                    deadline = max(deadline, now + 1.5)
                }
                if now >= deadline { break }
            }
            await hideAfterWatch()
        }
    }

    private static func waitUntilClosed(owners: Set<pid_t>, previous: Set<UInt32>, opened: Set<UInt32>) async {
        var appeared = opened
        for tick in 0... {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let now = await windows(of: owners)
            if tick < 8 { appeared.formUnion(now.subtracting(previous)) }
            if tick >= 8 && appeared.isDisjoint(with: now) { break }
        }
    }

    private func hideAfterWatch() async {
        guard !Task.isCancelled else { return }
        do {
            try await gate.run {
                guard !agentSessionActive, !Task.isCancelled, !isStopping else { return }
                revealWatch = nil
                if let preview = previewAfterClose, revealed?.id == preview.groupID,
                   let i = store.state.index(of: preview.groupID),
                   store.state.groups[i].glyphs.indices.contains(preview.index) {
                    let image = await Inventory.snapshot(preview.item, afterPlacement: true, settledFrame: preview.rect)
                    if image.snapshot != nil {
                        let glyph = store.state.groups[i].glyphs[preview.index]
                        store.state.groups[i].glyphs[preview.index] = glyph.withImage(of: image)
                        onGlyphsChanged()
                    }
                }
                try await endReveal()
            }
        } catch { onError(error) }
    }

    private nonisolated static func windows(of owners: Set<pid_t>) async -> Set<UInt32> {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(windows.compactMap { window in
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t, owners.contains(owner) else { return nil }
            return window[kCGWindowNumber as String] as? UInt32
        })
    }

    /// Moves a hidden group before `anchor` in the pill, or to the end.
    func moveHidden(_ id: String, before anchor: String?) {
        var groups = store.state.groups
        guard let from = groups.firstIndex(where: { $0.id == id }) else { return }
        let group = groups.remove(at: from)
        groups.insert(group, at: anchor.flatMap { anchor in groups.firstIndex { $0.id == anchor } } ?? groups.count)
        if groups.map(\.id) != store.state.groups.map(\.id) { store.state.groups = groups }
    }

    func endReveal() async throws {
        previewAfterClose = nil
        revealWatch?.cancel()
        revealWatch = nil
        let collapse = expandedOverflow
        expandedOverflow = false
        defer { if collapse { Overflow.collapse() } }
        guard let group = revealed else { return }
        revealed = nil
        defer { if group.hiding == .systemSwitch { MenuSettings.holdsPane = false; MenuSettings.scheduleReturn() } }
        try await hide(group, in: try await switchesIfNeeded(for: [group]))
    }
}
