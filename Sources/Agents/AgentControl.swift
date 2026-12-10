import AppKit

@MainActor
final class AgentControl {
    private let enclosure: Enclosure
    private let journal: AgentJournal
    private let inventoryReader: ([Group], [Group], String?) async throws -> AgentInventory
    private let locate: (String) -> Bool?
    private(set) var session: AgentSession?
    private var expiry: Task<Void, Never>?
    private var refreshPending = false
    var changed: () -> Void = {}
    private var own: String { Bundle.main.bundleIdentifier ?? "io.github.kezaer.enclosure-bar" }
    private var runtime: RuntimeVisibility { enclosure.runtime }
    private var presetsURL: URL { journal.url.deletingLastPathComponent().appendingPathComponent("presets.json") }

    init(_ enclosure: Enclosure, journal: AgentJournal = AgentJournal(),
         inventoryReader: @escaping ([Group], [Group], String?) async throws -> AgentInventory = AgentInventory.read,
         locate: @escaping (String) -> Bool? = AgentControl.location) {
        self.enclosure = enclosure
        self.locate = locate
        self.journal = journal
        self.inventoryReader = inventoryReader
    }

    private func persist(_ s: AgentSession) throws {
        try journal.save(s)
        session = s
        enclosure.agentSessionActive = true
    }

    func recover() async throws {
        guard let saved = try journal.load(), saved.requiresRestore(now: Date(), relaunched: true) else { return }
        session = saved
        enclosure.agentSessionActive = true
        changed()
        let result = try await end()
        Diagnostics.log("Agent session recovery: \(result)")
    }

    private func scheduleExpiry(after delay: TimeInterval) {
        expiry?.cancel()
        let id = session?.id
        expiry = Task {
            do { try await Task.sleep(for: .seconds(max(0, delay))) } catch { return }
            await enclosure.gate.run {
                guard let s = session, s.id == id else { return }
                if !s.requiresRestore(now: Date(), relaunched: false) {
                    scheduleExpiry(after: s.expires.timeIntervalSinceNow)
                    return
                }
                do {
                    let result = try await end()
                    Diagnostics.log("Agent session expiry: \(result)")
                }
                catch { Diagnostics.log(error.localizedDescription); scheduleExpiry(after: 30) }
            }
        }
    }

    func disconnected(_ owner: UUID) async {
        await enclosure.gate.run {
            if session?.disconnectOwner == owner { do { _ = try await end() } catch { Diagnostics.log(error.localizedDescription) } }
        }
    }

    private func readInventory(owner: String? = nil) async throws -> AgentInventory {
        let saved = enclosure.groups, known = session?.known ?? []
        return try await inventoryReader(saved, known, owner)
    }

    private func hidden(_ row: AgentItem) -> Bool {
        // The owner can hide Enclosure Bar's own icon in its settings. A test
        // session shows it as a test tube, and hides it again afterwards.
        if row.kind == "enclosure" {
            let indicator = row.element.map { AX.string($0, "AXDescription") == RecordingIndicator.label } ?? false
            return !indicator && session == nil && !Preferences.shared.showsStatusIcon
        }
        if let key = Kilobat.key(for: row.group) { return !Kilobat.isOn(key) }
        if row.kind == "app", session?.hidesWithSwitches != true,
           row.group.hiding == .allowList || !enclosure.groups.contains(where: { $0.id == row.group.id }) {
            if runtime.isActive, let app = NSRunningApplication.runningApplications(withBundleIdentifier: row.bundleID).first,
               RuntimeVisibility.isOutsideAllowList(app) { return true }
            return !runtime.isSuspended && runtime.excluded.contains(row.bundleID)
        }
        if let shown = session?.visibility[row.group.id] { return !shown }
        return enclosure.store.state.restoreOnQuit.contains(row.group.id) && enclosure.revealedGroupID != row.group.id
    }

    private func presets() throws -> [String: [String: Bool]] {
        do { return try JSONDecoder().decode([String: [String: Bool]].self, from: Data(contentsOf: presetsURL)) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { return [:] }
    }

    func call(_ name: String, _ args: JSONObject, owner: UUID) async throws -> JSONObject {
        // Waiting must leave the gate available for TTL, changes and manual end.
        if name == "wait_for_item" { return try await wait(args, owner: owner) }
        if name == "click_item" { return try await click(args, owner: owner) }
        return try await enclosure.gate.run {
            try checkEnabled()
            switch name {
            case "get_status":
                return ["app_version": AgentTools.appVersion, "paused": Preferences.shared.isPaused,
                        "permissions": ["accessibility": Permissions.accessibility, "screen_recording": Permissions.screenCapture],
                        "active_session": session?.summary as Any? ?? NSNull()]
            case "list_presets": return ["presets": try presets().keys.sorted()]
            case "delete_preset", "save_preset":
                var data = try presets()
                let key = args["name"] as! String
                if name == "delete_preset" {
                    guard data.removeValue(forKey: key) != nil else { throw BarError("Unknown preset: \(key)") }
                } else {
                    let inventory = try await readInventory()
                    data[key] = Dictionary(inventory.rows.filter { $0.kind != "enclosure" }.map { ($0.group.id, !hidden($0)) }, uniquingKeysWith: { first, _ in first })
                }
                try JSONEncoder().encode(data).write(to: presetsURL, options: .atomic)
                return ["name": key]
            case "end_test_session":
                if let expected = args["session_id"] as? String, let session, UUID(uuidString: expected) != session.id {
                    throw BarError("A different test session is active.")
                }
                return try await end()
            case "list_items":
                let rows = try await readInventory().rows
                return ["items": rows.filter { args["include_macos"] as? Bool != false || $0.kind != "macos" }.map { $0.json(hidden: hidden($0)) }]
            case "begin_test_session": return try await begin(args, owner: owner)
            case "apply_preset":
                let key = args["name"] as! String
                if session == nil { return try await begin(["preset": key, "label": key], owner: owner) }
                guard let values = try presets()[key] else { throw BarError("Unknown preset: \(key)") }
                return try await apply(values, inventory: readInventory(), skipMacOS: true)
            case "set_items":
                let inventory = try await readInventory()
                var changes: [String: Bool] = [:]
                for edit in args["items"] as! [JSONObject] {
                    let selector = edit["item"] as! String, visible = edit["visible"] as! Bool
                    let matches = inventory.matches(selector)
                    guard !matches.isEmpty else { throw BarError("Unknown item: \(selector)") }
                    for row in matches {
                        if let prior = changes[row.group.id], prior != visible { throw BarError("Conflicting changes for \(row.bundleID).") }
                        changes[row.group.id] = visible
                    }
                }
                return try await apply(changes, inventory: inventory)
            default: throw BarError("Unknown tool: \(name)")
            }
        }
    }

    private func checkEnabled() throws {
        guard !enclosure.isStopping else { throw BarError("Enclosure Bar is quitting.") }
        guard Preferences.shared.allowAgents else {
            throw BarError("Agent control is disabled. Right-click Enclosure Bar, open Agents and turn on Allow agents to control Enclosure Bar.")
        }
    }

    private func begin(_ args: JSONObject, owner: UUID) async throws -> JSONObject {
        if session == nil, FileManager.default.fileExists(atPath: journal.url.path) {
            throw BarError("A previous session still needs recovery. Relaunch Enclosure Bar.")
        }
        if let active = session {
            guard args["replace"] as? Bool == true else { throw BarError("Session \(active.id) is already active. End it or use replace.") }
            let result = try await end()
            guard session == nil, (result["unrestored"] as? [String])?.isEmpty == true else { throw BarError("Could not restore the previous session: \(result)") }
        }
        guard enclosure.revealedGroupID == nil else { throw BarError("Close the open Enclosure Bar item before starting a test session.") }
        let inventory = try await readInventory()
        let includeMac = args["include_macos"] as? Bool ?? false
        let rows = inventory.rows.filter { $0.kind != "enclosure" && (includeMac || $0.kind != "macos") }
        var changes: [String: Bool] = [:]
        if let preset = args["preset"] as? String {
            guard let values = try presets()[preset] else { throw BarError("Unknown preset: \(preset)") }
            changes = values
        } else if let ids = args["hide"] as? [String] {
            for id in ids {
                let matches = inventory.matches(id)
                guard !matches.isEmpty else { throw BarError("Unknown item: \(id)") }
                for row in matches { changes[row.group.id] = false }
            }
        } else if args["hide"] as? String != "none" {
            for row in rows where row.element != nil || hidden(row) { changes[row.group.id] = false }
        }
        var future = Set<String>()
        for id in args["keep_visible"] as? [String] ?? [] {
            let matches = inventory.matches(id)
            if matches.isEmpty {
                guard id.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil else { throw BarError("Unknown item: \(id)") }
                future.insert(id)
            } else {
                for row in matches { changes[row.group.id] = true; future.insert(row.bundleID) }
            }
        }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let switchMode = Self.needsSwitches(future, isOutside: locate)
        if switchMode {
            // The allow-list lifts, so apps the user hides need their switch too.
            for id in runtime.excluded where changes[id] == nil && running.contains(id) && !inventory.matches(id).isEmpty {
                changes[id] = false
            }
        }
        let initialOwners = Set(inventory.rows.filter { $0.element != nil || running.contains($0.bundleID) }.map(\.bundleID))
        let descriptors = Dictionary(grouping: inventory.rows, by: { $0.group.id }).values.map { rows -> Group in
            var g = Self.descriptor(rows[0].group)
            if g.glyphs.isEmpty {
                g.glyphs = rows.compactMap { row in
                    guard row.id.hasPrefix(g.id + "|") else { return nil }
                    return Glyph(itemID: String(row.id.dropFirst(g.id.count + 1)), label: row.name, snapshot: nil, pointWidth: 0)
                }
            }
            return g
        }
        let initialVisibility = Dictionary(inventory.rows.map { ($0.id, !hidden($0)) }, uniquingKeysWith: { first, _ in first })
        let now = Date(), ttl = args["ttl_seconds"] as? Int ?? 3600
        let initial = AgentSession(id: UUID(), label: args["label"] as? String ?? "Test session", started: now,
                                   expires: now.addingTimeInterval(Double(ttl)), excluded: runtime.excluded, suspended: runtime.isSuspended,
                                   paused: Preferences.shared.isPaused, order: inventory.order, includeMacOS: includeMac,
                                   hideNew: args["new_items"] as? String == "hide", initialVisibility: initialVisibility, initialOwners: initialOwners,
                                   disconnectOwner: args["end_on_disconnect"] as? Bool == true ? owner : nil, futureVisible: future,
                                   excludedDuringTest: runtime.isSuspended ? [] : runtime.excluded, known: descriptors,
                                   usesSwitches: switchMode ? true : nil)
        // An unlaunched app follows new_items when it finally offers an icon,
        // unless the user already hides it: that choice stays in the allow-list.
        for row in rows where !initialOwners.contains(row.bundleID) && changes[row.group.id] == false && args["hide"] as? [String] == nil && args["preset"] == nil {
            changes.removeValue(forKey: row.group.id)
        }
        try persist(initial)
        changed()
        scheduleExpiry(after: Double(ttl))
        do {
            // Replace a suspended capture rule without briefly reactivating the old exclusions.
            if runtime.isSuspended { try await runtime.setExcluded([]); try await runtime.setSuspended(false) }
            if switchMode {
                Diagnostics.log("Agent session: \(future.sorted()) runs outside /Applications; hiding with System Settings switches")
                try await runtime.setSuspended(true)
            }
            var result = try await apply(changes, inventory: inventory, skipMacOS: args["preset"] != nil)
            result["keep_visible"] = future.sorted()
            result["hides_with"] = switchMode ? "system_settings_switches" : "allow_list"
            return result
        } catch {
            _ = try await end()
            throw error
        }
    }

    private static func descriptor(_ group: Group) -> Group {
        var g = group
        g.glyphs = group.glyphs.map(\.withoutImage)
        return g
    }

    /// Whether an app to keep visible runs, or will run, from outside
    /// /Applications. An ID macOS doesn't know yet is most likely a fresh build.
    nonisolated static func needsSwitches(_ ids: Set<String>, isOutside: (String) -> Bool? = location) -> Bool {
        ids.contains { !$0.hasPrefix("com.apple.") && isOutside($0) != false }
    }

    /// nil when macOS knows no copy of the app.
    nonisolated static func location(_ id: String) -> Bool? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            return RuntimeVisibility.isOutsideAllowList(app)
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let path = url.resolvingSymlinksInPath().path
        return !RuntimeVisibility.isInApplicationsFolder(url) && !path.hasPrefix("/System/")
    }

    private func updateRule(_ s: AgentSession) async throws {
        guard !s.hidesWithSwitches else { return }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let policy = s.runtimePolicy(running: running, own: own)
        try await runtime.setExcluded(policy.excluded, allowing: s.futureVisible, only: policy.only)
        Inventory.invalidate()
    }

    func appsChanged() {
        guard !refreshPending, let id = session?.id else { return }
        refreshPending = true
        Task {
            await enclosure.gate.run {
                refreshPending = false
                guard let s = session, s.id == id, !s.restoring else { return }
                do {
                    if !s.hidesWithSwitches, Self.needsSwitches(s.futureVisible, isOutside: { id in
                        NSRunningApplication.runningApplications(withBundleIdentifier: id).first.map(RuntimeVisibility.isOutsideAllowList) ?? false
                    }) {
                        try await switchToSwitches()
                    } else {
                        try await updateRule(s)
                    }
                } catch { Diagnostics.log("Agent allow-list refresh: \(error.localizedDescription)") }
            }
        }
    }

    /// An app to keep visible launched from outside /Applications mid-session:
    /// hide what the allow-list hid with switches, then lift it.
    private func switchToSwitches() async throws {
        guard var s = session, !s.hidesWithSwitches else { return }
        Diagnostics.log("Agent session: an app to keep visible runs outside /Applications; switching to System Settings switches")
        let inventory = try await readInventory()
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        var changes = [String: Bool]()
        for row in inventory.rows where row.kind == "app" && !row.group.isKilobat && hidden(row) && running.contains(row.bundleID) {
            changes[row.group.id] = false
        }
        s.usesSwitches = true
        try persist(s)
        try await runtime.setSuspended(true)
        let result = try await apply(changes, inventory: inventory)
        if let failed = result["unapplied"] as? [String], !failed.isEmpty { Diagnostics.log("Agent session switch-over: \(failed)") }
    }

    private func apply(_ changes: [String: Bool], inventory: AgentInventory, skipMacOS: Bool = false) async throws -> JSONObject {
        guard var s = session, !s.restoring else { throw BarError("Start a test session first.") }
        var failed = [String](), switches = [(Group, Bool)](), appChanges = [String: Bool]()
        for (id, shown) in changes.sorted(by: { $0.key < $1.key }) {
            guard let row = inventory.rows.first(where: { $0.group.id == id }) else { failed.append("Unknown item: \(id)"); continue }
            if row.kind == "macos" && !s.includeMacOS {
                if !skipMacOS { failed.append("\(id): start with include_macos to change this item.") }
                continue
            }
            if row.kind == "enclosure" || ["com.apple.menuextra.controlcenter", "com.apple.menuextra.clock"].contains(id) {
                if !shown { failed.append("\(id) stays in the menu bar.") }
                continue
            }
            if !s.known.contains(where: { $0.id == id }) { s.known.append(Self.descriptor(row.group)) }
            if row.kind == "app" && !row.group.isKilobat && !s.hidesWithSwitches
                && !(enclosure.groups.contains(where: { $0.id == id && $0.hiding == .systemSwitch })) {
                if shown {
                    s.excludedDuringTest.remove(id)
                    s.futureVisible.insert(id)
                } else {
                    s.excludedDuringTest.insert(id)
                    s.futureVisible.remove(id)
                }
                appChanges[id] = shown
            } else { switches.append((row.group, shown)) }
        }
        try await updateRule(s)
        s.visibility.merge(appChanges) { _, new in new }
        try persist(s)
        var index = SettingIndex.unread
        let system = switches.map(\.0).filter { !$0.isKilobat }
        if !system.isEmpty {
            do { index = try await MenuSettings.load(for: system) }
            catch { failed.append(error.localizedDescription) }
        }
        for (group, shown) in switches {
            do {
                try await setSwitch(group, shown: shown, index: index, session: &s)
                s.visibility[group.id] = shown
                try persist(s)
            } catch { failed.append("\(group.id): \(error.localizedDescription)") }
        }
        let kilobat = switches.compactMap { g, shown in Kilobat.key(for: g).map { ($0, shown) } }
        for key in await Kilobat.settle(Dictionary(kilobat, uniquingKeysWith: { _, new in new })) {
            failed.append("\(Kilobat.id(for: key)): Kilobat did not keep this change.")
        }
        var result = s.summary
        let hiddenIDs = inventory.rows.filter(hidden).map(\.id)
        result["hidden"] = hiddenIDs
        result["visible"] = inventory.rows.filter { !hiddenIDs.contains($0.id) }.map(\.id)
        for id in s.futureVisible where runtime.isActive {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first, RuntimeVisibility.isOutsideAllowList(app) {
                failed.append("\(id): macOS hides apps outside /Applications while the allow-list is active.")
            }
        }
        if s.hidesWithSwitches && s.hideNew {
            failed.append("new_items hide isn't available while an app outside /Applications is kept visible; new apps stay visible.")
        }
        result["unapplied"] = failed
        return result
    }

    private func setSwitch(_ g: Group, shown: Bool, index: SettingIndex, session s: inout AgentSession) async throws {
        let key = Kilobat.key(for: g)
        let box = index.control(for: g)
        let before: Bool
        if let key { before = Kilobat.isOn(key) }
        else if let box { before = try MenuSettings.isOn(box) }
        else { throw BarError("No accessible Menu Bar switch.") }

        let popup = index.mode(for: g)
        if before, let popup, s.originalModes[g.id] == nil {
            let mode = try await MenuSettings.showMode(popup)
            if before != shown || (shown && mode == .whenActive) {
                s.originalModes[g.id] = mode.rawValue
                if s.originalSwitches[g.id] == nil { s.originalSwitches[g.id] = before }
                try persist(s)
            }
        }
        if before != shown {
            if s.originalSwitches[g.id] == nil { s.originalSwitches[g.id] = before; try persist(s) }
            if let key { try Kilobat.set(key, on: shown) }
            else if let box { try await MenuSettings.set(box, on: shown) }
        }
        if shown, let popup {
            if !before, s.originalModes[g.id] == nil {
                s.originalModes[g.id] = try await MenuSettings.showMode(popup).rawValue
                try persist(s)
            }
            if s.originalModes[g.id] != nil { try await MenuSettings.setShowMode(popup, .always) }
        }
        Inventory.invalidate()
    }

    func end() async throws -> JSONObject {
        guard var s = session else { return ["active": false, "unrestored": [String]()] }
        s.restoring = true
        try persist(s)
        scheduleExpiry(after: 30)
        var failed = [String]()
        do {
            if s.suspended { try await runtime.setSuspended(true) }
            try await runtime.setExcluded(s.excluded)
            try await runtime.setSuspended(s.suspended)
        } catch { failed.append("Allow-list: \(error.localizedDescription)") }
        let targets = s.known.filter { s.originalSwitches[$0.id] != nil }
        let system = targets.filter { !$0.isKilobat }
        var index = SettingIndex.unread
        if !system.isEmpty {
            do { index = try await MenuSettings.load(for: system) }
            catch { failed.append(error.localizedDescription) }
        }
        let kilobat = targets.compactMap { g in Kilobat.key(for: g).map { ($0, s.originalSwitches[g.id]!) } }
        for g in targets {
            do {
                let shown = s.originalSwitches[g.id]!
                if let key = Kilobat.key(for: g) { try Kilobat.set(key, on: shown) }
                else if let box = index.control(for: g) {
                    if let rawMode = s.originalModes[g.id], let originalMode = MenuSettings.ShowMode(rawValue: rawMode) {
                        try await MenuSettings.set(box, on: true)
                        guard let mode = index.mode(for: g) else { throw BarError("Show When Active menu unavailable.") }
                        try await MenuSettings.setShowMode(mode, originalMode)
                    }
                    try await MenuSettings.set(box, on: shown)
                } else { throw BarError("Menu Bar switch unavailable.") }
                s.originalSwitches.removeValue(forKey: g.id)
                s.originalModes.removeValue(forKey: g.id)
                try persist(s)
            } catch { failed.append("\(g.id): \(error.localizedDescription)") }
        }
        let expected = Dictionary(kilobat, uniquingKeysWith: { _, new in new })
        for key in await Kilobat.settle(expected) {
            // Keep the original so the scheduled retry restores it again.
            s.originalSwitches[Kilobat.id(for: key)] = expected[key]
            failed.append("\(Kilobat.id(for: key)): Kilobat did not keep the restored setting.")
        }
        if !failed.isEmpty { try persist(s) }
        if s.ownsOverflow { await Task.detached { Overflow.collapse() }.value }
        Inventory.invalidate()
        if failed.isEmpty {
            // Menubar extras publish their old frames briefly after an assertion lifts.
            // Enclosure Bar places and shows its own items itself.
            do { failed = try await Self.restoreOrder(s.order.filter { $0 != own }) }
            catch { failed.append("Order: \(error.localizedDescription)") }
            // An app which quit may never return. Release the session and report
            // any physical order differences once all durable settings are back.
            try journal.clear()
            session = nil
            enclosure.agentSessionActive = false
            expiry?.cancel()
            expiry = nil
            if Preferences.shared.isPaused != s.paused { Preferences.shared.isPaused = s.paused }
            changed()
            do {
                let restored = try await readInventory()
                for row in restored.rows {
                    let visible = !hidden(row)
                    if let expected = s.initialVisibility[row.id], visible != expected {
                        failed.append("\(row.id): expected \(expected ? "visible" : "hidden").")
                    }
                }
            } catch { failed.append("Could not verify restored visibility: \(error.localizedDescription)") }
        }
        return ["session_id": s.id.uuidString, "active": session != nil, "unrestored": failed]
    }

    private nonisolated static func restoreOrder(_ original: [String]) async throws -> [String] {
        guard !original.isEmpty else { return [] }
        func current() throws -> [String] {
            guard let bar = try Inventory.bars(includeOwn: true).first else { throw BarError("Menu bar unavailable.") }
            let own = Bundle.main.bundleIdentifier
            return MenuBarOrder.slots(in: bar.groups).map(\.id).filter { $0 != own }
        }
        guard Set(original).count == original.count else { return ["Cannot identify duplicate original slots for order restoration."] }
        try await Task.sleep(for: .milliseconds(150))
        var order = try current()
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        let baseline = Set(original)
        while order.filter(baseline.contains) != original && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(for: .milliseconds(120))
            order = try current()
        }
        guard Set(order).count == order.count else { return ["Cannot identify duplicate current slots for order restoration."] }
        let present = Set(order), desired = original.filter(present.contains)
        var diff = original.filter { !present.contains($0) }.map { "\($0): original slot unavailable." }
        let observed = order.filter(baseline.contains)
        if observed != desired {
            // Keep the longest increasing subsequence anchored to minimize drags.
            let moved = MenuBarOrder.displaced(in: observed, desired: desired)
            _ = try MenuBarOrder.apply(shown: desired, moved: moved, appearing: [], names: [:])
            let final = try current()
            if final.filter(baseline.contains) != desired { diff.append("Order differs: \(final.filter(baseline.contains))") }
        }
        return diff
    }

    /// Clicks an app's only status item inside a test session, showing it first.
    private func click(_ args: JSONObject, owner: UUID) async throws -> JSONObject {
        let bundle = args["bundle_id"] as! String
        let id: UUID = try await enclosure.gate.run {
            try checkEnabled()
            guard let session else { throw BarError("Start a test session before click_item.") }
            if let expected = args["session_id"] as? String, UUID(uuidString: expected) != session.id {
                throw BarError("A different test session is active.")
            }
            // Count hidden items too: a session can switch some of them off.
            let items = try await readInventory(owner: bundle).rows.filter { $0.bundleID == bundle }
            if items.count > 1 {
                throw BarError("\(bundle) has \(items.count) status items (\(items.map(\.id).joined(separator: ", "))); click_item needs exactly one.")
            }
            return session.id
        }
        var found = try await wait(["bundle_id": bundle, "timeout_seconds": args["timeout_seconds"] ?? 15, "ensure_visible": true], owner: owner)
        return try await enclosure.gate.run {
            guard session?.id == id else { throw BarError("The test session ended before the click.") }
            guard let frame = found["frame"] as? [String: CGFloat], let x = frame["x"], let y = frame["y"],
                  let width = frame["width"], let height = frame["height"] else { throw BarError("\(bundle) has no frame on screen.") }
            let point = CGPoint(x: x + width / 2, y: y + height / 2)
            await Task.detached(priority: .userInitiated) { Mouse.click(at: point, button: .left) }.value
            Diagnostics.log("click_item \(bundle) at \(Int(point.x)),\(Int(point.y))")
            found["clicked"] = true
            found["click_point"] = ["x": point.x, "y": point.y]
            return found
        }
    }

    private func wait(_ args: JSONObject, owner: UUID) async throws -> JSONObject {
        let bundle = args["bundle_id"] as? String, name = args["name"] as? String
        let timeout = Double(args["timeout_seconds"] as? Int ?? 15)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let ensure = args["ensure_visible"] as? Bool ?? true
        var attemptedShow = false, attemptedOverflow = false
        var initialSession = session?.id
        repeat {
            let item: JSONObject? = try await enclosure.gate.run {
                try checkEnabled()
                if let initialSession, initialSession != session?.id { throw BarError("The test session ended while waiting.") }
                let inventory = try await readInventory(owner: bundle)
                let matches = inventory.rows.filter { row in
                    bundle.map { row.bundleID == $0 } ?? (row.name.caseInsensitiveCompare(name!) == .orderedSame || row.group.displayName.caseInsensitiveCompare(name!) == .orderedSame)
                }
                if let row = matches.first(where: { $0.frame != nil && !hidden($0) }) { return row.json(hidden: false) }
                if !ensure {
                    return matches.first(where: { $0.element != nil }).map { $0.json(hidden: hidden($0)) }
                }
                guard let row = matches.first(where: { $0.element != nil }) ?? matches.first else {
                    // A concealed app can have no AX extras bar until it is allowed.
                    if !attemptedShow, let bundle, !bundle.hasPrefix("com.apple."), var s = session, !s.restoring,
                       s.hideNew || s.excludedDuringTest.contains(bundle) {
                        s.futureVisible.insert(bundle)
                        s.excludedDuringTest.remove(bundle)
                        s.visibility[bundle] = true
                        try await updateRule(s)
                        try persist(s)
                        attemptedShow = true
                    }
                    return nil
                }
                if !attemptedShow && (hidden(row) || row.kind == "macos") {
                    if session == nil {
                        _ = try await begin(["hide": "none", "label": "Wait for " + row.name, "include_macos": row.kind == "macos"], owner: owner)
                    }
                    initialSession = session?.id
                    let result = try await apply([row.group.id: true], inventory: inventory)
                    if let errors = result["unapplied"] as? [String], !errors.isEmpty { throw BarError(errors.joined(separator: " ")) }
                    attemptedShow = true
                } else if let element = row.element, !attemptedOverflow, await Task.detached(operation: { !AX.frame(element).isEmpty }).value {
                    if !Overflow.isExpanded {
                        if session == nil { _ = try await begin(["hide": "none", "label": "Wait for " + row.name], owner: owner) }
                        initialSession = session?.id
                        if var s = session {
                            s.ownsOverflow = true
                            try persist(s)
                            if !(await Task.detached { Overflow.expand() }.value) {
                                s.ownsOverflow = false
                                try persist(s)
                            }
                        }
                    }
                    attemptedOverflow = true
                }
                return nil
            }
            if let item { return item }
            if ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(for: .milliseconds(180)) }
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw BarError("Timed out waiting for \(bundle ?? name ?? "item")\(ensure ? " to be reachable on screen" : "").")
    }
}
