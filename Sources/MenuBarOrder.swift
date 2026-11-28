import AppKit

// Capture identifiers and geometry together, on the AX worker. Reading our own
// remote status view synchronously on AppKit's main thread can deadlock.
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
                    let help = string(item.element, "AXHelp").lowercased()
                    let label = item.label.lowercased()
                    let key: String
                    if help.contains("internet route") || label.contains("hotspot") || label.contains("wi-fi") { key = "wifiMenuVisible" }
                    else if help.contains("network") || label.contains("ping") || label.contains("network") { key = "mainMenuVisible" }
                    else if (help + label).contains("awake") { key = "awakeMenuVisible" }
                    else { return nil }
                    id = owner + "/" + key
                } else {
                    id = group.items.count == 1 ? owner : owner + "|" + item.itemID
                }
                let rect = bounds(item.element)
                guard !rect.isEmpty else { return nil }
                return BarSlot(id: id, item: item, rect: rect)
            }
        }.sorted { $0.rect.midX < $1.rect.midX }
    }

    private static func layouts() throws -> [[BarSlot]] {
        try Inventory.bars(includeOwn: true).map { bar in
            slots(in: bar.groups).filter { bar.frame.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
        }
    }

    private static func hit(_ slot: BarSlot) -> Bool {
        var hit: AXUIElement?
        let r = slot.rect
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(r.midX), Float(r.midY), &hit) == .success,
              let hit, elementPID(hit) == elementPID(slot.item.element),
              ["AXMenuBarItem", "AXButton", "AXMenuButton"].contains(string(hit, "AXRole")) else { return false }
        let frame = bounds(hit)
        return abs(frame.midX - r.midX) <= 2 && abs(frame.midY - r.midY) <= 2
    }

    private static func drag(_ source: BarSlot, beside anchor: BarSlot, after: Bool) -> Bool {
        guard hit(source), hit(anchor) else { return false }
        let start = CGPoint(x: source.rect.midX, y: source.rect.midY)
        let inset = min(5, anchor.rect.width / 4)
        let end = CGPoint(x: after ? anchor.rect.maxX - inset : anchor.rect.minX + inset, y: start.y)
        let pointer = CGEvent(source: nil)
        let flags = pointer?.flags ?? []
        // Quartz retains the flags from synthetic mouse events until another
        // input arrives. Restore the cursor and release our synthetic Command.
        defer {
            if let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                   mouseCursorPosition: pointer?.location ?? end, mouseButton: .left) {
                event.flags = flags
                event.post(tap: .cghidEventTap)
            }
        }
        func send(_ type: CGEventType, _ point: CGPoint) {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
            event.flags = .maskCommand
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
        }
        send(.mouseMoved, start)
        Thread.sleep(forTimeInterval: 0.035)
        guard hit(source), hit(anchor) else { return false }
        send(.leftMouseDown, start)
        Thread.sleep(forTimeInterval: 0.06)
        for step in 1...10 {
            let x = start.x + (end.x - start.x) * CGFloat(step) / 10
            send(.leftMouseDragged, CGPoint(x: x, y: start.y))
            Thread.sleep(forTimeInterval: 0.013)
        }
        Thread.sleep(forTimeInterval: 0.06)
        send(.leftMouseUp, end)
        return true
    }

    static func apply(shown: [String], moved: Set<String>, appearing: Set<String>, names: [String: String]) throws -> [String] {
        let pending = moved.intersection(shown)
        var placed = Set(shown).subtracting(pending)
        for (index, id) in shown.enumerated() where pending.contains(id) {
            let left = shown[..<index].last(where: placed.contains)
            let right = shown[(index + 1)...].first(where: placed.contains)
            var confirmed = false
            var dragCount = 0
            // A restored item publishes its AX view before its final position.
            // Resolve both ends on one display again after each layout change.
            for attempt in 0..<18 {
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.09) }
                for layout in try layouts() {
                    guard let source = layout.first(where: { $0.id == id }), hit(source) else { continue }
                    let before = right.flatMap { key in layout.first { $0.id == key } }
                    let after = left.flatMap { key in layout.first { $0.id == key } }
                    guard (left == nil || after != nil), (right == nil || before != nil) else { continue }
                    let tooFarLeft = after.map { source.rect.midX <= $0.rect.midX } ?? false
                    let tooFarRight = before.map { source.rect.midX >= $0.rect.midX } ?? false
                    if !tooFarLeft && !tooFarRight { confirmed = true; break }
                    if dragCount < 2, dragCount == 0 || attempt >= 9 {
                        // Either neighboring item can anchor the insertion.
                        let anchors = tooFarLeft ? [(after, true), (before, false)] : [(before, false), (after, true)]
                        if anchors.contains(where: { anchor, trailing in
                            guard let anchor else { return false }
                            return drag(source, beside: anchor, after: trailing)
                        }) {
                            dragCount += 1
                            break
                        }
                    }
                }
                if confirmed { break }
            }
            guard confirmed else {
                let name = names[id] ?? id
                throw BarError("macOS couldn’t place \(name) there. The rows now show its current position.")
            }
            placed.insert(id)
        }
        var order = try layouts().first?.map(\.id) ?? []
        // A click to show an item keeps the position macOS assigns it. Wait for
        // newly enabled system switches to publish that slot before repainting.
        for _ in 0..<12 {
            if appearing.isSubset(of: order) { break }
            Thread.sleep(forTimeInterval: 0.1)
            order = try layouts().first?.map(\.id) ?? []
        }
        return order
    }
}
