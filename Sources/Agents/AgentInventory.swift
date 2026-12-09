import AppKit

struct AgentItem {
    let id: String
    let group: Group
    let name: String
    let element: AXUIElement?
    let frame: CGRect?
    var bundleID: String { group.isSystemExtra ? Inventory.agentID : group.ownerID }
    var kind: String {
        if group.id == Bundle.main.bundleIdentifier { return "enclosure" }
        return group.id.hasPrefix("com.apple.") ? "macos" : "app"
    }

    func json(hidden: Bool) -> JSONObject {
        var row: JSONObject = ["id": id, "name": name, "bundle_id": bundleID, "kind": kind,
                               "state": hidden ? "hidden" : "visible", "on_screen": frame != nil]
        if let frame { row["frame"] = ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height] }
        return row
    }
}

struct AgentInventory {
    let rows: [AgentItem]
    let order: [String]

    func matches(_ selector: String) -> [AgentItem] {
        rows.filter { $0.id == selector || $0.group.id == selector || $0.bundleID == selector }
    }

    static func read(saved: [Group], known: [Group] = [], owner: String? = nil) async throws -> AgentInventory {
        guard Permissions.accessibility else { throw BarError("Accessibility access is required. " + AX.permissionHint) }
        let bars = try Inventory.bars(includeOwn: true, owners: owner.map { [$0] }, useCache: owner == nil)
        let order = bars.first.map { MenuBarOrder.slots(in: $0.groups).map(\.id) } ?? []
        var live = bars.reduce(into: [String: LiveGroup]()) { $0.merge($1.groups) { first, _ in first } }
        if let owner {
            if live.isEmpty, let app = NSRunningApplication.runningApplications(withBundleIdentifier: owner).first,
               let extras = Inventory.nativeExtras(of: app) { live[owner] = extras }
        } else { live = try await Inventory.inventoryIncludingConcealed(hosted: live) }
        var groups = live.mapValues(\.record)
        let hostedKilobat = groups.removeValue(forKey: Kilobat.owner)
        if owner == nil || owner == Kilobat.owner, hostedKilobat != nil || Kilobat.isRunning || saved.contains(where: \.isKilobat) {
            let whole = hostedKilobat ?? Group(id: Kilobat.owner, name: "Kilobat", settingsNames: ["Kilobat"], glyphs: [])
            for group in Kilobat.rows(whole) { groups[group.id] = group }
        }
        func relevant(_ g: Group) -> Bool { owner == nil || owner == (g.isSystemExtra ? Inventory.agentID : g.ownerID) }
        for g in saved where relevant(g) { groups[g.id] = g }
        for g in known where relevant(g) && groups[g.id] == nil { groups[g.id] = g }
        var rows = [AgentItem]()
        for g in groups.values {
            let items = (live[g.ownerID]?.items ?? []).filter { item in
                // The recording indicator waits in the bar at zero width.
                if g.id == Bundle.main.bundleIdentifier, item.label == RecordingIndicator.label,
                   AX.frame(item.element).width < 4 { return false }
                guard let key = Kilobat.key(for: g) else { return true }
                return Kilobat.key(for: item) == key
            }
            func add(_ key: String?, _ label: String?, _ item: Item?) {
                let id = !g.isKilobat && !g.isSystemExtra ? key.map { g.id + "|" + $0 } ?? g.id : g.id
                let rect = item.map { $0.observedFrame ?? AX.frame($0.element) } ?? .zero
                let reachable = !rect.isEmpty && item.map { AX.isButton(of: AX.pid($0.element), centeredIn: rect) } == true
                let name = items.count > 1 ? g.displayName + " · " + (label ?? "") : g.displayName
                rows.append(AgentItem(id: id, group: g, name: name, element: item?.element, frame: reachable ? rect : nil))
            }
            if items.isEmpty {
                if g.glyphs.isEmpty || g.isKilobat { add(nil, nil, nil) }
                else { for glyph in g.glyphs { add(glyph.itemID, glyph.label, nil) } }
            } else { for item in items { add(item.itemID, item.label, item) } }
        }
        return AgentInventory(rows: rows.sorted { $0.id < $1.id }, order: order)
    }
}

struct AgentSession: Codable {
    let id: UUID
    let label: String
    let started: Date
    let expires: Date
    let excluded: Set<String>
    let suspended: Bool
    let paused: Bool
    let order: [String]
    let includeMacOS: Bool
    let hideNew: Bool
    let initialVisibility: [String: Bool]
    let initialOwners: Set<String>
    let disconnectOwner: UUID?
    var futureVisible: Set<String>
    var excludedDuringTest: Set<String>
    var visibility: [String: Bool] = [:]
    var known: [Group]
    // Written before any durable side effect, including enabling a previously
    // disabled switch to reach its mode menu. Saved app selections stay intact.
    var originalSwitches: [String: Bool] = [:]
    var originalModes: [String: Int] = [:]
    var ownsOverflow = false
    var restoring = false
    /// macOS hides apps outside /Applications while the allow-list is active,
    /// whatever it allows. A session keeping such an app visible (a fresh test
    /// build, say) lifts the allow-list and hides apps with their System
    /// Settings switches instead. Optional so older journals still load.
    var usesSwitches: Bool?
    var hidesWithSwitches: Bool { usesSwitches == true }

    func requiresRestore(now: Date, relaunched: Bool) -> Bool { relaunched || restoring || expires <= now }

    func runtimePolicy(running: Set<String>, own: String) -> (excluded: Set<String>, only: Set<String>?) {
        guard hideNew else { return (excludedDuringTest, nil) }
        let allowed = initialOwners.union(futureVisible).union(running.filter { $0.hasPrefix("com.apple.") }).union([own])
        return (excludedDuringTest.union(running.subtracting(allowed)), allowed)
    }

    var summary: JSONObject {
        ["session_id": id.uuidString, "label": label, "started": ISO8601DateFormatter().string(from: started),
         "expires": ISO8601DateFormatter().string(from: expires), "items_affected": visibility.keys.sorted(), "restoring": restoring]
    }
}

struct AgentJournal {
    var url = ControlFiles.directory.appendingPathComponent("test-session.json")
    func load() throws -> AgentSession? {
        do { return try JSONDecoder().decode(AgentSession.self, from: Data(contentsOf: url)) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { return nil }
    }
    func save(_ snapshot: AgentSession) throws { try JSONEncoder().encode(snapshot).write(to: url, options: .atomic) }
    func clear() throws { try FileManager.default.removeItem(at: url) }
}
