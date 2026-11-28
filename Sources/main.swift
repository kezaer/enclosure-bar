import AppKit
import Carbon

struct SavedState: Codable {
    var groups = [Group]()
    // A write-ahead record of switches this app took responsibility for.
    var owned = Set<String>()
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let pill = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let menu = NSMenu()
    var state = SavedState()
    let runtime = RuntimeVisibility()
    var appsChanged = false
    private var menuWaiters = [CheckedContinuation<Void, Never>]()
    var busy = false
    var quitRequested = false
    var quitting = false
    var hotKey: EventHotKeyRef?
    var handler: EventHandlerRef?
    var picker: ItemPicker?
    private var attemptedPreviews = Set<String>()
    private var fetchingPillPreviews = false
    var barClicks: MenuBarClickMonitor?
    var livePress: Task<Void, Never>?
    var revealed: Group?
    let defaultsKey = "EnclosureSelection.v2"

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let previous = try? PropertyListDecoder().decode(SavedState.self, from: data) { state = previous }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.45)
        status.autosaveName = "Enclosure"
        status.button?.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "Enclosure Bar")
        status.button?.toolTip = "Enclosure Bar · Click to open, right-click for settings"
        status.button?.target = self
        status.button?.action = #selector(statusClick)
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        for (title, action) in [("Settings…", #selector(choose)), ("Quit Enclosure Bar", #selector(quit))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        pill.level = .popUpMenu
        pill.isOpaque = false
        pill.backgroundColor = .clear
        pill.hasShadow = true
        pill.hidesOnDeactivate = false
        pill.isReleasedWhenClosed = false
        pill.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        registerShortcut()
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(runningAppsChanged(_:)), name: name, object: nil)
        }
        barClicks = MenuBarClickMonitor(open: { [weak self] in self?.toggle() },
                                        dismiss: { [weak self] in self?.pill.orderOut(nil) })
        if !state.groups.isEmpty {
            run { try await self.applySaved() }
        } else if !UserDefaults.standard.bool(forKey: "HasChosenItems") {
            choose()
        }
    }

    func persist() {
        if let data = try? PropertyListEncoder().encode(state) { UserDefaults.standard.set(data, forKey: defaultsKey) }
    }

    @objc func runningAppsChanged(_ notification: Notification? = nil) {
        if notification?.name == NSWorkspace.didLaunchApplicationNotification,
           let app = notification?.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            for group in state.groups where group.ownerID == app.bundleIdentifier { attemptedPreviews.remove(group.id) }
            if pill.isVisible { schedulePillPreviews() }
        }
        guard !runtime.excluded.isEmpty, !quitting else { return }
        if busy { appsChanged = true; return }
        run { try await self.runtime.setExcluded(self.runtime.excluded) }
    }

    // Serialize native menu operations. A window waiting for user input does
    // not own this lock, so its mere presence cannot swallow a pill action.
    private func withMenuAccess<T>(_ work: () async throws -> T) async rethrows -> T {
        if busy {
            await withCheckedContinuation { menuWaiters.append($0) }
        } else {
            busy = true
        }
        defer {
            if menuWaiters.isEmpty {
                busy = false
                handleDeferredWork()
            } else {
                menuWaiters.removeFirst().resume()
            }
        }
        return try await work()
    }

    private func handleDeferredWork() {
        guard !busy, !quitting else { return }
        if quitRequested {
            if picker == nil {
                quitRequested = false
                NSApp.terminate(nil)
            }
        } else if appsChanged {
            appsChanged = false
            runningAppsChanged()
        }
    }

    func run(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            guard !quitting, !quitRequested else { return }
            do { try await withMenuAccess(work) } catch { showError(error) }
        }
    }

    func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Enclosure Bar"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        let needsAccess = !AXIsProcessTrusted()
        if needsAccess { alert.addButton(withTitle: "Open Device Control Settings") }
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn && needsAccess {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
    }

    func control(_ group: Group, in index: SettingIndex) throws -> AXUIElement {
        guard let box = index.control(for: group) else {
            throw BarError("Couldn’t identify a unique Menu Bar switch for \(group.displayName). Its switch can be restored in System Settings → Menu Bar.")
        }
        return box
    }

    func hide(_ group: Group, in index: SettingIndex, capture: Bool = false) async throws {
        // Record ownership before changing any persistent switch. Quit, removal
        // and crash recovery all use the same record to restore it.
        if let key = Kilobat.key(for: group) {
            guard Kilobat.isOn(key) else {
                if state.owned.contains(group.id) { return }
                throw BarError("\(group.displayName) is already off in Kilobat.")
            }
            state.owned.insert(group.id)
            persist()
            let (_, image) = try await Kilobat.change(key, on: false, capture: capture)
            if let image, let i = state.groups.firstIndex(where: { $0.id == group.id }) {
                state.groups[i].glyphs = [Glyph(itemID: key, label: image.label, snapshot: image.snapshot, width: image.width, settled: image.settled)]
                persist()
            }
        } else if group.usesRuntimeVisibility == true {
            try await runtime.setExcluded(runtime.excluded.union([group.id]))
            state.owned.insert(group.id)
            persist()
        } else {
            let box = try control(group, in: index)
            if !state.owned.contains(group.id) {
                guard try MenuSettings.isOn(box) else { throw BarError("\(group.displayName) is already disabled in System Settings.") }
                state.owned.insert(group.id)
                persist()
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
        } else if group.usesRuntimeVisibility == true {
            try await runtime.setExcluded(runtime.excluded.subtracting([group.id]))
        } else {
            try await MenuSettings.set(try control(group, in: index), on: true)
        }
    }

    func applySaved() async throws {
        let index = try await MenuSettings.load()
        if let legacy = state.groups.first(where: { $0.id == Kilobat.owner }) {
            // Older versions used Kilobat's single System Settings switch.
            // Retain the buttons Kilobat itself had enabled under that switch.
            if state.owned.contains(legacy.id) { try await restore(legacy, in: index) }
            for var row in Kilobat.rows(legacy) {
                guard let key = Kilobat.key(for: row), Kilobat.isOn(key), !state.groups.contains(where: { $0.id == row.id }) else { continue }
                row.glyphs = [Glyph(itemID: key, label: row.name, snapshot: nil, width: 0)]
                state.groups.append(row)
            }
            state.groups.removeAll { $0.id == legacy.id }
            state.owned.remove(legacy.id)
            persist()
        }
        for group in state.groups { try await hide(group, in: index) }
    }

    private func needsPreview(_ group: Group) -> Bool {
        group.glyphs.contains(where: \.needsCapture)
    }

    private func captureMissing(_ group: Group) async {
        guard let live = try? Inventory.read()[group.ownerID],
              let index = state.groups.firstIndex(where: { $0.id == group.id }) else { return }
        let candidates: [Item]
        if Kilobat.key(for: group) != nil {
            candidates = MenuBarOrder.slots(in: [group.ownerID: live]).filter { $0.id == group.id }.map(\.item)
        } else {
            candidates = live.items
        }
        var changed = false
        for i in state.groups[index].glyphs.indices {
            let saved = state.groups[index].glyphs[i]
            guard saved.needsCapture else { continue }
            let item = candidates.count == 1 && group.glyphs.count == 1 ? candidates.first
                : candidates.first { $0.itemID == saved.itemID }
            guard let item else { continue }
            let image = await Inventory.snapshot(item, afterPlacement: true)
            if image.snapshot != nil {
                state.groups[index].glyphs[i] = saved.usingImage(from: image)
                changed = true
            }
        }
        if changed { persist() }
    }

    private func recoverPreview(_ group: Group, in settings: SettingIndex) async throws {
        guard state.owned.contains(group.id), revealed?.id != group.id, !quitRequested,
              state.groups.first(where: { $0.id == group.id }).map(needsPreview) == true,
              (group.id.hasPrefix("com.apple.menuextra.") || !NSRunningApplication.runningApplications(withBundleIdentifier: group.ownerID).isEmpty),
              attemptedPreviews.insert(group.id).inserted else { return }

        // Keep the ownership record in place until the icon is hidden again,
        // including when the app quits unexpectedly during capture.
        do {
            try await restore(group, in: settings)
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(100))
                await captureMissing(group)
                if quitRequested || state.groups.first(where: { $0.id == group.id }).map(needsPreview) != true { break }
            }
        } catch {
            try await hide(group, in: settings)
            return
        }
        try await hide(group, in: settings)
    }

    private var missingPreviews: [Group] {
        state.groups.filter { needsPreview($0) && !attemptedPreviews.contains($0.id) }
    }

    private func schedulePillPreviews() {
        guard !fetchingPillPreviews, !missingPreviews.isEmpty, CGPreflightScreenCaptureAccess() else { return }
        fetchingPillPreviews = true
        Task {
            defer { fetchingPillPreviews = false }
            do {
                let settings = try await withMenuAccess { try await MenuSettings.load() }
                for group in missingPreviews {
                    guard pill.isVisible, !quitting, !quitRequested else { break }
                    try await withMenuAccess { try await recoverPreview(group, in: settings) }
                    if pill.isVisible { showPill(on: pill.screen) }
                }
            } catch { showError(error) }
        }
    }

    @objc func statusClick() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            if let button = status.button { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: button) }
        } else { toggle() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        choose()
        return false
    }

    func toggle() {
        guard !quitting, !quitRequested else { return }
        if pill.isVisible { pill.orderOut(nil); return }
        if state.groups.isEmpty { choose(); return }
        showPill()
        schedulePillPreviews()
    }

    @objc func choose() {
        pill.orderOut(nil)
        if let picker { picker.bringForward(); return }
        guard !quitting, !quitRequested else { return }
        let picker = ItemPicker()
        self.picker = picker
        Task {
            defer {
                self.picker = nil
                handleDeferredWork()
            }
            do {
                var contents = try await withMenuAccess {
                    try await endReveal()
                    return try await pickerContents()
                }
                guard !quitRequested else { return }
                UserDefaults.standard.set(true, forKey: "HasChosenItems")
                try await picker.choose(contents, apply: { choice in
                    try await self.withMenuAccess {
                        try await self.endReveal()
                        defer { if self.pill.isVisible { self.showPill(on: self.pill.screen) } }
                        return try await self.apply(choice, to: contents)
                    }
                }, reload: {
                    contents = try await self.withMenuAccess { try await self.pickerContents(using: contents.settings) }
                    return contents
                })
            } catch { showError(error) }
        }
    }

    private func pickerContents(using cached: SettingIndex? = nil) async throws -> PickerContents {
        let index: SettingIndex
        if let cached { index = cached } else { index = try await MenuSettings.load() }
        if CGPreflightScreenCaptureAccess() {
            for group in missingPreviews { try await recoverPreview(group, in: index) }
        }
        let (live, slots) = try await Task.detached(priority: .userInitiated) {
            let live = try Inventory.pickerInventory()
            return (live, MenuBarOrder.slots(in: live))
        }.value
        var all = live.mapValues(\.record)
        if let original = all.removeValue(forKey: Kilobat.owner)
            ?? (NSRunningApplication.runningApplications(withBundleIdentifier: Kilobat.owner).isEmpty ? nil :
                Group(id: Kilobat.owner, name: "Kilobat", settingsNames: ["Kilobat"], glyphs: [])) {
            for row in Kilobat.rows(original) { all[row.id] = row }
        }
        for saved in self.state.groups { all[saved.id] = saved }
        let selected = Set(self.state.groups.map(\.id))
        let rows = all.values.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        var entries: [(item: PickerItem, x: CGFloat)] = []
        for row in rows {
            var unavailable: String?
            if row.id == Bundle.main.bundleIdentifier {
                unavailable = "The Enclosure Bar button stays in the menu bar"
            } else if !selected.contains(row.id) {
                if let key = Kilobat.key(for: row) {
                    let app = Group(id: Kilobat.owner, name: "Kilobat", settingsNames: row.settingsNames, glyphs: [])
                    let allowed = index.control(for: app).flatMap { try? MenuSettings.isOn($0) } ?? true
                    if !Kilobat.isOn(key) || !allowed { continue } // Already off outside Enclosure Bar.
                } else if let control = index.control(for: row) {
                    if (try? MenuSettings.isOn(control)) == false { continue }
                } else if row.id.hasPrefix("com.apple.") || !EBVisibility.isSupported() {
                    unavailable = "This item stays in the menu bar"
                }
            }
            let placements = slots.filter { $0.id == row.id || $0.id.hasPrefix(row.id + "|") }
            if !placements.isEmpty && !selected.contains(row.id) {
                for slot in placements {
                    let glyph = row.id == Bundle.main.bundleIdentifier ? nil : await Inventory.snapshot(slot.item)
                    let name = placements.count > 1 ? row.displayName + " · " + slot.item.label : row.displayName
                    let tile = PickerItem(id: slot.id, group: row.id, name: name, icon: menuIcon(for: row, glyph: glyph), unavailable: unavailable)
                    entries.append((tile, slot.rect.midX))
                }
            } else {
                let glyphs: [Glyph?] = row.glyphs.isEmpty ? [nil] : row.glyphs.map { $0 }
                for glyph in glyphs {
                    let id = glyphs.count > 1 ? row.id + "|" + (glyph?.itemID ?? "") : row.id
                    let tile = PickerItem(id: id, group: row.id, name: row.displayName, icon: menuIcon(for: row, glyph: glyph), unavailable: unavailable)
                    entries.append((tile, .greatestFiniteMagnitude))
                }
            }
        }
        let items = entries.sorted { $0.x == $1.x ? $0.item.id < $1.item.id : $0.x < $1.x }.map(\.item)
        return PickerContents(items: items, groups: all, hiddenGroups: state.groups.map(\.id), settings: index)
    }

    private func apply(_ choice: PickerChoice, to contents: PickerContents) async throws -> [String] {
        let wanted = Set(choice.hidden)
        let selected = Set(state.groups.map(\.id))
        if wanted != selected {
            var current = contents.settings
            // Kilobat and runtime visibility can change directly. Only reopen
            // System Settings if a switch needed by this edit has gone stale.
            for id in wanted.symmetricDifference(selected) {
                guard let group = contents.groups[id], Kilobat.key(for: group) == nil,
                      group.usesRuntimeVisibility != true, let box = current.control(for: group),
                      (try? MenuSettings.isOn(box)) == nil else { continue }
                current = try await MenuSettings.load()
                break
            }
            for group in self.state.groups where !wanted.contains(group.id) {
                if self.state.owned.contains(group.id) {
                    try await self.restore(group, in: current, waitForPlacement: true)
                }
                self.state.owned.remove(group.id)
                self.attemptedPreviews.remove(group.id)
                self.state.groups.removeAll { $0.id == group.id }
                self.persist()
            }
            for id in wanted.subtracting(selected).sorted() {
                guard var record = contents.groups[id] else { throw BarError("The selected item is no longer available.") }
                if let key = Kilobat.key(for: record) {
                    guard Kilobat.isOn(key) else { throw BarError("\(record.name) is already off in Kilobat.") }
                    record.glyphs = [Glyph(itemID: key, label: record.name, snapshot: nil, width: 0)]
                } else {
                    let hosted = try Inventory.read()[id]
                    let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first
                    guard let liveGroup = hosted ?? app.flatMap(Inventory.nativeExtras(of:)) else { throw BarError("A selected item left the menu bar. Reopen Choose Items to refresh the list.") }
                    record.glyphs = []
                    for item in liveGroup.items { record.glyphs.append(await Inventory.snapshot(item, afterPlacement: true)) }
                    if let box = current.control(for: record) {
                        record.usesRuntimeVisibility = nil
                        guard try MenuSettings.isOn(box) else { throw BarError("\(record.name) is already hidden.") }
                    } else {
                        guard !id.hasPrefix("com.apple."), EBVisibility.isSupported() else { throw BarError("No visibility control is available for \(record.name).") }
                        record.usesRuntimeVisibility = true
                    }
                }
                self.state.groups.append(record)
                self.persist()
                do {
                    try await self.hide(record, in: current, capture: true)
                } catch {
                    // Undo this row's change, keeping other successfully saved rows.
                    if self.state.owned.contains(id) { try await self.restore(record, in: current) }
                    self.state.owned.remove(id)
                    self.state.groups.removeAll { $0.id == id }
                    self.persist()
                    throw error
                }
            }
        }
        let hiddenOrder = choice.hidden.enumerated().reduce(into: [String: Int]()) { positions, entry in
            if positions[entry.element] == nil { positions[entry.element] = entry.offset }
        }
        let ordered = state.groups.sorted { hiddenOrder[$0.id, default: .max] < hiddenOrder[$1.id, default: .max] }
        if state.groups.map(\.id) != ordered.map(\.id) {
            state.groups = ordered
            persist()
        }
        let restoredGroups = selected.subtracting(wanted)
        let appearing = Set(contents.items.filter { restoredGroups.contains($0.group) }.map(\.id))
        let names = Dictionary(uniqueKeysWithValues: contents.items.map { ($0.id, $0.name) })
        return try await Task.detached(priority: .userInitiated) {
            try MenuBarOrder.apply(shown: choice.shown, moved: choice.moved, appearing: appearing, names: names)
        }.value
    }

    func showPill(on display: NSScreen? = nil) {
        let screen = display ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let screen else { return }
        let available = screen.visibleFrame
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        for group in state.groups {
            for (i, glyph) in group.glyphs.enumerated() {
                let button = NSButton(title: "", target: self, action: #selector(openItem(_:)))
                button.identifier = NSUserInterfaceItemIdentifier(group.id)
                button.tag = i
                button.isBordered = false
                button.toolTip = "\(group.displayName) · \(glyph.label)"
                button.setAccessibilityLabel(button.toolTip)
                let icon = menuIcon(for: group, glyph: glyph)
                button.image = icon
                button.imagePosition = .imageOnly
                button.widthAnchor.constraint(equalToConstant: max(27, icon.size.width + 5)).isActive = true
                stack.addArrangedSubview(button)
            }
        }
        let edit = NSButton(image: NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "Choose items")!, target: self, action: #selector(choose))
        edit.toolTip = "Choose items"
        edit.isBordered = false
        stack.addArrangedSubview(edit)
        let width = ceil(stack.fittingSize.width)
        let maxWidth = max(120, available.width - 28)
        let height: CGFloat = width > maxWidth ? 52 : 40
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = height / 2
        effect.layer?.masksToBounds = true
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = width > maxWidth
        scroll.frame = NSRect(x: 0, y: 0, width: min(width, maxWidth), height: height)
        scroll.autoresizingMask = [.width, .height]
        stack.frame = NSRect(x: 0, y: 0, width: width, height: 40)
        scroll.documentView = stack
        pill.setFrame(NSRect(x: available.midX - min(width, maxWidth)/2, y: available.maxY - height - 5, width: min(width, maxWidth), height: height), display: true)
        pill.contentView = effect
        effect.addSubview(scroll)
        pill.orderFrontRegardless()
    }

    @objc func openItem(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        pill.orderOut(nil)
        run {
            guard let group = self.state.groups.first(where: { $0.id == id }), group.glyphs.indices.contains(sender.tag) else { return }
            let glyph = group.glyphs[sender.tag]
            try await self.endReveal()
            if group.usesRuntimeVisibility == true, let native = Inventory.nativeMenu(for: group, glyph: glyph) {
                AXUIElementSetMessagingTimeout(native, 0.25)
                let result = AXUIElementPerformAction(native, "AXPress" as CFString)
                if result == .success || result == .cannotComplete { return }
            }
            let index = try await MenuSettings.load()
            self.revealed = group
            do {
                var found: Item?
                if let key = Kilobat.key(for: group) {
                    if Kilobat.isOn(key) { _ = try await Kilobat.change(key, on: false) }
                    found = try await Kilobat.change(key, on: true).0
                } else {
                    try await self.restore(group, in: index)
                }
                for _ in 0..<22 where found == nil && Kilobat.key(for: group) == nil {
                    let items = try Inventory.read()[group.ownerID]?.items ?? []
                    found = items.first { $0.itemID == glyph.itemID }
                    if found == nil, items.count == 1, group.glyphs.count == 1 { found = items[0] }
                    if found != nil { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard let item = found else { throw BarError("\(group.displayName) is not currently offering this menu bar item.") }
                let refreshed = await Inventory.snapshot(item, afterPlacement: true)
                if refreshed.snapshot != nil, let index = self.state.groups.firstIndex(where: { $0.id == group.id }) {
                    self.state.groups[index].glyphs[sender.tag] = glyph.usingImage(from: refreshed)
                    self.persist()
                }
                let hosts = group.id.hasPrefix("com.apple.") ? ["com.apple.controlcenter", "com.apple.notificationcenterui", Inventory.agentID] : []
                let owners = Set([elementPID(item.element)] + hosts.flatMap {
                    NSRunningApplication.runningApplications(withBundleIdentifier: $0).map(\.processIdentifier)
                })
                let previous = Self.frontWindows(of: owners)
                let needsPlacedClick = Kilobat.key(for: group) != nil || group.usesRuntimeVisibility == true
                var clicked = false
                if needsPlacedClick {
                    clicked = try await Inventory.clickWhenPlaced(item)
                }
                if !clicked {
                    if Kilobat.key(for: group) != nil {
                        throw BarError("Kilobat’s button could not be reached on this menu bar.")
                    }
                    AXUIElementSetMessagingTimeout(item.element, 0.20)
                    let outcome = AXUIElementPerformAction(item.element, "AXPress" as CFString)
                    // Native tracking menus can hold the AX reply until they close.
                    guard outcome == .success || outcome == .cannotComplete else { throw BarError("\(group.displayName) could not open its menu.") }
                }
                var initialWindows = Set<UInt32>()
                if Kilobat.key(for: group) != nil {
                    // A newly inserted menu extra can accept its first click before
                    // Kilobat has attached its popover. Retry only if no window opened.
                    for attempt in 0..<2 {
                        for _ in 0..<12 {
                            initialWindows = Self.frontWindows(of: owners).subtracting(previous)
                            if !initialWindows.isEmpty { break }
                            try await Task.sleep(for: .milliseconds(75))
                        }
                        if !initialWindows.isEmpty { break }
                        if attempt == 0 { _ = try await Inventory.clickWhenPlaced(item) }
                    }
                    guard !initialWindows.isEmpty else { throw BarError("Kilobat did not open its \(group.displayName) menu. The item was returned to the pill.") }
                }
                self.livePress = Task {
                    var appeared = initialWindows
                    for tick in 0... {
                        try? await Task.sleep(for: .milliseconds(180))
                        guard !Task.isCancelled else { return }
                        let now = Self.frontWindows(of: owners)
                        if tick < 8 { appeared.formUnion(now.subtracting(previous)) }
                        if tick >= 8 && appeared.isDisjoint(with: now) { break }
                    }
                    do {
                        try await self.withMenuAccess {
                            guard !Task.isCancelled, !self.quitting else { return }
                            self.livePress = nil
                            try await self.endReveal()
                        }
                    } catch { self.showError(error) }
                }
            } catch {
                try await self.endReveal()
                throw error
            }
        }
    }

    // A menu or popover may belong to Control Center or a separate host.
    // Track windows that appeared with the click; keep their anchor until dismissal.
    static func frontWindows(of owners: Set<pid_t>) -> Set<UInt32> {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(windows.compactMap { window in
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t, owners.contains(owner) else { return nil }
            return window[kCGWindowNumber as String] as? UInt32
        })
    }

    func endReveal() async throws {
        livePress?.cancel()
        livePress = nil
        guard let group = revealed else { return }
        try await hide(group, in: try await MenuSettings.load())
        revealed = nil
    }

    @objc func quit() { NSApp.terminate(nil) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitting { return .terminateLater }
        if busy || picker != nil {
            quitRequested = true
            picker?.finish()
            return .terminateCancel
        }
        if state.owned.isEmpty { return .terminateNow }
        quitting = true
        busy = true
        livePress?.cancel()
        Task {
            do {
                let index = try await MenuSettings.load()
                for group in state.groups where state.owned.contains(group.id) {
                    try await restore(group, in: index)
                    state.owned.remove(group.id)
                    persist()
                }
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                showError(error)
                quitting = false
                busy = false
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }

    func registerShortcut() {
        let target = GetApplicationEventTarget()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let ref = Unmanaged.passUnretained(self).toOpaque()
        guard InstallEventHandler(target, { _, event, ref in
            guard let ref, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, UInt32(kEventParamDirectObject), UInt32(typeEventHotKeyID), nil, MemoryLayout.size(ofValue: id), nil, &id) == noErr, id.signature == 0x454E434C else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { Unmanaged<AppDelegate>.fromOpaque(ref).takeUnretainedValue().toggle() }
            return noErr
        }, 1, &spec, ref, &handler) == noErr else { return }
        let result = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), EventHotKeyID(signature: 0x454E434C, id: 1), target, 0, &hotKey)
        if result != noErr { status.button?.toolTip = "Enclosure Bar · Option-Space is in use. Click to open." }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
