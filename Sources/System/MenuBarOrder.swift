import AppKit

/// Reading our own remote status view synchronously on the main thread can
/// deadlock, so callers that include the app's own item (`includeOwn`) build
/// slots off the main actor.
struct BarSlot {
    let id: String
    let item: Item
    let rect: CGRect
}

enum MenuBarOrder {
    static func slots(in live: [String: LiveGroup]) -> [BarSlot] {
        live.flatMap { owner, group -> [BarSlot] in
            group.items.compactMap { item in
                let id: String
                if owner == Kilobat.owner {
                    guard let key = Kilobat.key(for: item) else { return nil }
                    id = Kilobat.id(for: key)
                } else {
                    id = group.items.count == 1 ? owner : owner + "|" + item.itemID
                }
                let rect = AX.frame(item.element)
                return rect.isEmpty ? nil : BarSlot(id: id, item: item, rect: rect)
            }
        }.sorted { $0.rect.midX < $1.rect.midX }
    }

    private static func slotsPerDisplay() throws -> [[BarSlot]] {
        try Inventory.bars(includeOwn: true).map { bar in
            slots(in: bar.groups).filter { bar.frame.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
        }
    }

    private static func isReachable(_ slot: BarSlot) -> Bool {
        AX.isButton(of: AX.pid(slot.item.element), centeredIn: slot.rect)
    }

    /// The app whose overlay (a notch app's window, say) sits over an unreachable
    /// slot. Not the macOS menu bar itself (the « button) and not another menu
    /// bar item, which only means the slot is stale or in the overflow.
    private static func coveringApp(of slot: BarSlot) -> NSRunningApplication? {
        guard let hit = AX.hitTest(CGPoint(x: slot.rect.midX, y: slot.rect.midY)),
              AX.role(hit) != "AXMenuBarItem" else { return nil }
        let pid = AX.pid(hit)
        guard pid != AX.pid(slot.item.element), let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier != Inventory.agentID else { return nil }
        return app
    }

    private static func drag(_ source: BarSlot, beside anchor: BarSlot, after: Bool) -> Bool {
        guard isReachable(source), isReachable(anchor) else {
            Diagnostics.log("  can’t drag \(source.id) beside \(anchor.id): reachable \(isReachable(source))/\(isReachable(anchor))")
            return false
        }
        Diagnostics.log("  drag \(source.id) x=\(Int(source.rect.midX)) \(after ? "after" : "before") \(anchor.id) x=\(Int(anchor.rect.midX))")
        let start = CGPoint(x: source.rect.midX, y: source.rect.midY)
        let inset = min(5, anchor.rect.width / 4)
        let end = CGPoint(x: after ? anchor.rect.maxX - inset : anchor.rect.minX + inset, y: start.y)
        let pointer = CGEvent(source: nil)
        // Quartz keeps the flags of synthetic events until real input arrives.
        defer { Mouse.post(.mouseMoved, at: pointer?.location ?? end, flags: pointer?.flags ?? []) }
        Mouse.post(.mouseMoved, at: start, flags: .maskCommand)
        Thread.sleep(forTimeInterval: 0.035)
        guard isReachable(source), isReachable(anchor) else { return false }
        Mouse.post(.leftMouseDown, at: start, flags: .maskCommand)
        Thread.sleep(forTimeInterval: 0.06)
        for step in 1...10 {
            let x = start.x + (end.x - start.x) * CGFloat(step) / 10
            Mouse.post(.leftMouseDragged, at: CGPoint(x: x, y: start.y), flags: .maskCommand)
            Thread.sleep(forTimeInterval: 0.013)
        }
        Thread.sleep(forTimeInterval: 0.06)
        Mouse.post(.leftMouseUp, at: end, flags: .maskCommand)
        return true
    }

    /// Drags the items of `groups` (app IDs) left of every other item, keeping
    /// their order. Items already there are not dragged. Apps in `hidden` are
    /// skipped: one hidden a moment ago can keep a stale, clickable-looking slot.
    static func moveToStart(_ groups: Set<String>, hidden: Set<String>) throws {
        // Only the active display's bar lays items out; the others hold placeholders.
        let layout = try slotsPerDisplay().max { $0.count < $1.count } ?? []
        let order = layout.filter(isReachable).map(\.id).filter { id in
            let owner = String(id.prefix { $0 != "|" })
            return groups.contains(owner) || !hidden.contains(owner)
        }
        let ids = order.filter { groups.contains(String($0.prefix { $0 != "|" })) }
        guard !ids.isEmpty, ids != Array(order.prefix(ids.count)) else { return }
        _ = try apply(shown: ids + order.filter { !ids.contains($0) }, moved: Set(ids), appearing: [], names: [:])
    }

    static func apply(shown: [String], moved: Set<String>, appearing: Set<String>, names: [String: String]) throws -> [String] {
        let pending = moved.intersection(shown)
        Diagnostics.log("Reorder \(pending.sorted()) within \(shown)")
        var placed = Set(shown).subtracting(pending)
        // Items in macOS's « overflow are off screen until it is expanded.
        var expandedOverflow = false
        var triedOverflow = false
        defer { if expandedOverflow { Overflow.collapse() } }
        for (index, id) in shown.enumerated() where pending.contains(id) {
            let left = shown[..<index].last(where: placed.contains)
            let right = shown[(index + 1)...].first(where: placed.contains)
            var confirmed = false
            var dragCount = 0
            // A restored item publishes its AX view before its final position.
            for attempt in 0..<18 where !confirmed {
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.09) }
                for layout in try slotsPerDisplay() {
                    guard let source = layout.first(where: { $0.id == id }) else { continue }
                    let leftSlot = left.flatMap { key in layout.first { $0.id == key } }
                    let rightSlot = right.flatMap { key in layout.first { $0.id == key } }
                    guard left == nil || leftSlot != nil, right == nil || rightSlot != nil else { continue }
                    // Wait a moment first: a restored item can be briefly unreachable while it settles.
                    if !triedOverflow, attempt >= 3, !([source] + [leftSlot, rightSlot].compactMap { $0 }).allSatisfy(isReachable) {
                        triedOverflow = true
                        expandedOverflow = Overflow.expand()
                        if expandedOverflow { break }
                    }
                    guard isReachable(source) else { continue }
                    let tooFarLeft = leftSlot.map { source.rect.midX <= $0.rect.midX } ?? false
                    let tooFarRight = rightSlot.map { source.rect.midX >= $0.rect.midX } ?? false
                    if !tooFarLeft && !tooFarRight { confirmed = true; break }
                    guard dragCount < 2, dragCount == 0 || attempt >= 9 else { continue }
                    let anchors = tooFarLeft ? [(leftSlot, true), (rightSlot, false)] : [(rightSlot, false), (leftSlot, true)]
                    if anchors.contains(where: { anchor, after in anchor.map { drag(source, beside: $0, after: after) } ?? false }) {
                        dragCount += 1
                        break
                    }
                }
            }
            guard confirmed else {
                let bars = (try? slotsPerDisplay()) ?? []
                let seen = bars.map { $0.map { "\($0.id)@\(Int($0.rect.midX))" } }
                Diagnostics.log("  \(id) not placed between \(left ?? "start") and \(right ?? "end") after \(dragCount) drag(s); bars: \(seen)")
                let name = names[id] ?? id
                let involved = [id, left, right].compactMap { $0 }
                for slot in bars.joined() where involved.contains(slot.id) && !isReachable(slot) {
                    guard let app = coveringApp(of: slot) else { continue }
                    let appName = app.localizedName ?? app.bundleIdentifier ?? "Another app"
                    Diagnostics.log("  \(slot.id) is covered by \(appName) (pid \(app.processIdentifier), \(app.bundleIdentifier ?? "no bundle ID"))")
                    let covered = names[slot.id] ?? slot.id
                    throw BarError("\(appName) covers \(covered) in the menu bar, so macOS couldn’t place \(name) there. Collapse or move \(appName) and try again.")
                }
                throw BarError("macOS couldn’t place \(name) there. The rows now show its current position.")
            }
            placed.insert(id)
        }
        var order = try slotsPerDisplay().first?.map(\.id) ?? []
        for _ in 0..<12 where !appearing.isSubset(of: order) {
            Thread.sleep(forTimeInterval: 0.1)
            order = try slotsPerDisplay().first?.map(\.id) ?? []
        }
        Diagnostics.log("  menu bar order now \(order)")
        return order
    }
}

/// macOS's « button, which shows the menu bar items that don't fit beside the notch.
enum Overflow {
    static let collapsedID = "menu-bar-overflow-indicator"
    static let expandedID = "menu-bar-overflow-indicator-expanded"

    private static func indicator() -> AXUIElement? {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: Inventory.agentID).first,
              let bar = AX.element(AXUIElementCreateApplication(agent.processIdentifier), "AXExtrasMenuBar") else { return nil }
        return AX.children(bar).first { AX.string($0, "AXIdentifier").hasPrefix(collapsedID) }
    }

    /// Expands the overflow if it is collapsed. True once it shows expanded.
    static func expand() -> Bool {
        guard let button = indicator(), AX.string(button, "AXIdentifier") == collapsedID else { return false }
        Diagnostics.log("  expanding the menu bar overflow: \(AX.press(button).rawValue)")
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.1)
            if let button = indicator(), AX.string(button, "AXIdentifier") == expandedID {
                // Let the bar finish laying out the items it brought back.
                Thread.sleep(forTimeInterval: 0.35)
                return true
            }
        }
        Diagnostics.log("  the menu bar overflow didn’t expand")
        return false
    }

    static func collapse() {
        guard let button = indicator(), AX.string(button, "AXIdentifier") == expandedID else { return }
        Diagnostics.log("  collapsing the menu bar overflow: \(AX.press(button).rawValue)")
    }
}
