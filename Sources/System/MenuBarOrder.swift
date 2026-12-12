import AppKit

/// Reading our own remote status view synchronously on the main thread can
/// deadlock, so callers that include the app's own item (`includeOwn`) build
/// slots off the main actor.
struct BarSlot {
    let id: String
    let item: Item
    let rect: CGRect

    func matches(_ current: CGRect) -> Bool {
        !current.isEmpty && abs(current.width - rect.width) <= 2 &&
            abs(current.midX - rect.midX) <= 2 && abs(current.midY - rect.midY) <= 2
    }

    enum Hit { case button, background, changed }

    func classify(at point: CGPoint, role: String, sameProcess: Bool, frame: CGRect) -> Hit {
        guard frame.contains(point) else { return .changed }
        if role == "AXMenuBar" { return .background }
        guard sameProcess, AX.buttonRoles.contains(role), abs(frame.midX - rect.midX) <= 2,
              abs(frame.midY - rect.midY) <= 2 else { return .changed }
        return .button
    }

    func hit(at point: CGPoint) -> Hit {
        guard let hit = AX.hitTest(point) else { return .changed }
        return classify(at: point, role: AX.role(hit), sameProcess: AX.pid(hit) == AX.pid(item.element),
                        frame: AX.frame(hit))
    }
}

enum MenuBarOrder {
    static func slots(in live: [String: LiveGroup], preserving pressed: BarSlot? = nil) -> [BarSlot] {
        live.flatMap { owner, group -> [BarSlot] in
            group.items.compactMap { item in
                let id: String
                if owner == Kilobat.owner {
                    guard let key = Kilobat.key(for: item) else { return nil }
                    id = Kilobat.id(for: key)
                } else {
                    id = group.items.count == 1 ? owner : owner + "|" + item.itemID
                }
                // A lifted button alternates between the pointer, its slot
                // and an empty AXFrame. Plan from the press in all three
                // cases. Keep the live element for the post-release checks.
                if let pressed, id == pressed.id {
                    let pid = AX.pid(pressed.item.element)
                    guard group.items.count == 1, !pressed.rect.isEmpty,
                          pid > 0, pid == AX.pid(item.element) else { return nil }
                    return BarSlot(id: id, item: item, rect: pressed.rect)
                }
                let rect = item.observedFrame ?? AX.frame(item.element)
                return rect.isEmpty ? nil : BarSlot(id: id, item: item, rect: rect)
            }
        }.sorted { $0.rect.midX < $1.rect.midX }
    }

    /// Each display's menu bar items, left to right. Call off the main actor.
    static func layouts() throws -> [[BarSlot]] { try slotsPerDisplay() }

    private static func slotsPerDisplay(owners: Set<String>? = nil) throws -> [[BarSlot]] {
        try Inventory.bars(includeOwn: true, owners: owners).map { bar in
            slots(in: bar.groups).filter { bar.frame.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
        }
    }

    /// System extras belong to MenuBarAgent. A multi-button app's tile ID
    /// includes its button identifier after the bundle ID.
    private static func ownerID(_ id: String) -> String {
        if id.hasPrefix("com.apple.menuextra.") { return Inventory.agentID }
        return String(id.prefix { $0 != "|" && $0 != "/" })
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

    /// Timing for Command-drags. Events go out at about input rate for the whole
    /// gesture. The careful profile, used after a drag that didn't place the
    /// item, waits longer for the drag to begin and holds longer before dropping.
    private struct DragProfile {
        let interval: TimeInterval
        let startTimeout: TimeInterval
        let glideSteps: Int
        let dwell: TimeInterval
        let attempts: Int
        static let fast = DragProfile(interval: 0.008, startTimeout: 0.35, glideSteps: 12, dwell: 0.03, attempts: 8)
        static let careful = DragProfile(interval: 0.012, startTimeout: 0.8, glideSteps: 16, dwell: 0.1, attempts: 4)
        static let recovery = DragProfile(interval: 0.006, startTimeout: 0.23, glideSteps: 6, dwell: 0.022, attempts: 5)
        static let adjacent = DragProfile(interval: 0.008, startTimeout: 0.20, glideSteps: 5, dwell: 0.025, attempts: 8)
    }

    /// MenuBarAgent's overlay-level windows on screen. A Command-drag shows the
    /// dragged item in one of its own, which closes when the drag ends. Other
    /// MenuBarAgent windows come and go as the bar changes.
    static func agentWindows(_ pid: pid_t) -> Set<Int> {
        guard let frames = overlays(pid) else { return [] }
        return Set(frames.keys)
    }

    static func overlays(_ pid: pid_t) -> [Int: CGRect]? {
        let level = Int(CGWindowLevelForKey(.overlayWindow))
        guard let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return nil }
        var frames = [Int: CGRect]()
        for info in list where info[kCGWindowOwnerPID as String] as? pid_t == pid && info[kCGWindowLayer as String] as? Int == level {
            guard let id = info[kCGWindowNumber as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { continue }
            frames[id] = rect
        }
        return frames
    }

    /// Once identified, follow the exact floating window. Enumerating every
    /// window between drag events makes the glide stutter under load.
    private static func onScreen(_ id: Int, agent: pid_t) -> Bool? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(id)) as? [[String: Any]] else { return nil }
        guard let info = list.first, info[kCGWindowOwnerPID as String] as? pid_t == agent else { return false }
        return info[kCGWindowIsOnscreen as String] as? Bool ?? false
    }

    private enum DragOutcome: String { case dropped, ended = "ended early", unseen = "no drag window", stayed = "dropped in place", interrupted }

    /// One press, glide and release. On macOS 27.2.1 MenuBarAgent completes a
    /// Command-drag only when the mouse events carry an event number, as
    /// hardware events do. Without one, its drag session always ends right
    /// after it starts and the item snaps back. With one, the session still
    /// ends early in about half the attempts, as it does for events injected
    /// through the HID system. The drag window closing before the release
    /// shows that, so the caller can press again at once.
    private static func dragAttempt(from start: CGPoint, to end: CGPoint, profile: DragProfile, agent: pid_t?,
                                    number: Int64, input: ReorderInput? = nil, adjacent: Bool = false) -> DragOutcome {
        func post(_ type: CGEventType, _ x: CGFloat) {
            Mouse.post(type, at: CGPoint(x: x, y: start.y), flags: .maskCommand, number: number)
        }
        func interrupted() -> Bool {
            guard let input, !input.unchanged else { return false }
            // Balance our synthetic press without releasing a newer physical one.
            if !input.newLeftClick {
                Mouse.post(.leftMouseUp, at: CGEvent(source: nil)?.location ?? start, flags: .maskCommand, number: number)
            }
            return true
        }
        if adjacent {
            guard input?.unchanged == true else { return .interrupted }
            Mouse.post(.mouseMoved, at: start, flags: [])
            Thread.sleep(forTimeInterval: 0.012)
        }
        let before = agent.map(agentWindows) ?? []
        var floating: Int?
        func dragWindowOpen() -> Bool {
            guard let agent else { return false }
            if let floating, let visible = onScreen(floating, agent: agent) { return visible }
            let opened = agentWindows(agent).subtracting(before)
            if input != nil, opened.count == 1 { floating = opened.first }
            return !opened.isEmpty
        }
        let began = ProcessInfo.processInfo.systemUptime
        if let input, !input.unchanged { return .interrupted }
        post(.leftMouseDown, start.x)
        // Give the press its own frame. Advance in the requested direction
        // until the floating window appears, without shaking the item.
        if input != nil { Thread.sleep(forTimeInterval: 0.008) }
        let direction: CGFloat = end.x < start.x ? -1 : 1
        var nudge: CGFloat = input == nil ? 2 : 3, started = false
        var from = start.x, step = 0
        while ProcessInfo.processInfo.systemUptime - began < profile.startTimeout {
            if adjacent {
                from = ReorderDrop.landingX(from: start.x, to: end.x, step: step)
                step += 1
            } else {
                nudge = input != nil ? min(9, nudge + 1) : (nudge == 2 ? 4 : 2)
                from = start.x + direction * nudge
            }
            if interrupted() { return .interrupted }
            post(.leftMouseDragged, from)
            Thread.sleep(forTimeInterval: profile.interval)
            if dragWindowOpen() { started = true; break }
        }
        var x = from
        for step in 1...profile.glideSteps {
            if interrupted() { return .interrupted }
            x = from + (end.x - from) * CGFloat(step) / CGFloat(profile.glideSteps)
            post(.leftMouseDragged, x)
            Thread.sleep(forTimeInterval: profile.interval)
            if started && !dragWindowOpen() {
                if interrupted() { return .interrupted }
                post(.leftMouseUp, x)
                return .ended
            }
        }
        let hold = ProcessInfo.processInfo.systemUptime + profile.dwell
        repeat {
            if interrupted() { return .interrupted }
            post(.leftMouseDragged, end.x)
            Thread.sleep(forTimeInterval: profile.interval)
        } while ProcessInfo.processInfo.systemUptime < hold
        if interrupted() { return .interrupted }
        if started && !dragWindowOpen() { post(.leftMouseUp, end.x); return .ended }
        post(.leftMouseUp, end.x)
        // Recovery checks both button positions as soon as we release.
        // Don't keep the pointer hidden for the overlay's closing animation.
        if input != nil, started { return .dropped }
        // The drag window closes once the item has dropped into its new slot.
        let dropDeadline = ProcessInfo.processInfo.systemUptime + 0.3
        while started && dragWindowOpen() && ProcessInfo.processInfo.systemUptime < dropDeadline {
            Thread.sleep(forTimeInterval: 0.004)
        }
        return started ? .dropped : .unseen
    }

    /// Complete only the missed move, on the original display and between
    /// the same two buttons. Never queue a delayed replay against a new layout.
    @MainActor static func recover(_ drop: ReorderDrop, releasedAt point: CGPoint) async -> Bool {
        let input = ReorderInput()
        guard input.start() else { return false }
        defer { input.stop() }
        return await Task.detached(priority: .userInitiated) {
            recover(drop, releasedAt: point, input: input)
        }.value
    }

    private static func recover(_ drop: ReorderDrop, releasedAt point: CGPoint, input: ReorderInput) -> Bool {
        let source = drop.source, neighbor = drop.neighbor
        let direct = drop.path(releasedAt: point)
        let swap = drop.canSwapNeighbor ? drop.swapPath() : nil
        let profile = swap == nil ? DragProfile.recovery : .adjacent
        let deadline = ProcessInfo.processInfo.systemUptime + 1.1
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: Inventory.agentID).first,
              let pointer = CGEvent(source: nil), hypot(pointer.location.x - point.x, pointer.location.y - point.y) < 5,
              CGPreflightPostEventAccess() else { return false }
        var began = false
        var display = CGMainDisplayID(), count: UInt32 = 0
        guard CGGetDisplaysWithPoint(direct.start, 1, &display, &count) == .success, count == 1 else { return false }
        let bounds = CGDisplayBounds(display)
        guard bounds.contains(direct.end), swap.map({ bounds.contains($0.start) && bounds.contains($0.end) }) ?? true else { return false }
        defer {
            if began {
                // Only restore a pointer we still control. Never pull it back
                // over a new click or a person's subsequent mouse movement.
                if !input.pointerMoved && !input.newClick {
                    var flags = pointer.flags
                    if !CGEventSource.keyState(.hidSystemState, key: 55) && !CGEventSource.keyState(.hidSystemState, key: 54) {
                        flags.remove(.maskCommand)
                    }
                    Mouse.post(.mouseMoved, at: pointer.location, flags: flags)
                }
                CGDisplayShowCursor(display)
                Inventory.invalidate()
            }
        }
        func placed() -> Bool {
            drop.isPlaced(sourceFrame: AX.frame(source.item.element), neighborFrame: AX.frame(neighbor.item.element))
        }
        func pressTarget(_ start: CGPoint) -> BarSlot.Hit {
            guard source.matches(AX.frame(source.item.element)),
                  neighbor.matches(AX.frame(neighbor.item.element)) else { return .changed }
            for slot in [source, neighbor] {
                let hit = slot.hit(at: CGPoint(x: slot.rect.midX, y: slot.rect.midY))
                if hit != .button { return hit }
            }
            if start == swap?.start || start.x == source.rect.midX { return .button }
            return source.hit(at: start)
        }
        if drop.session != .interrupted {
            // A short drag can finish on its own. If we missed the window,
            // require every MenuBarAgent overlay to close before proceeding.
            let limit = ProcessInfo.processInfo.systemUptime + 0.25
            repeat {
                guard input.unchanged, ProcessInfo.processInfo.systemUptime < limit else { return false }
                let visible: Bool
                if case .moving(let id) = drop.session {
                    guard let open = onScreen(id, agent: agent.processIdentifier) else { return false }
                    visible = open
                } else {
                    guard let windows = overlays(agent.processIdentifier) else { return false }
                    visible = !windows.isEmpty
                }
                if !visible { break }
                Thread.sleep(forTimeInterval: 0.008)
            } while true
            Thread.sleep(forTimeInterval: 0.035)
            if placed() { return true }
        }
        var numbers = DragNumbers(seed: CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown))
        for attempt in 0..<profile.attempts {
            // Don't keep picking up the wide widget at the same edge if
            // WindowServer refuses the drag. Alternate equivalent moves.
            let alternate = attempt.isMultiple(of: 2) ? nil : swap
            let (start, end) = alternate ?? direct
            // macOS can publish the final frames before hit tests stop
            // returning the bare menu bar. Wait only for that specific case.
            let hitLimit = min(deadline, ProcessInfo.processInfo.systemUptime + 0.12)
            while true {
                guard input.unchanged, !agent.isTerminated,
                      !CGEventSource.buttonState(.combinedSessionState, button: .left),
                      !CGEventSource.buttonState(.combinedSessionState, button: .right) else { return false }
                let hit = pressTarget(start)
                if hit == .button { break }
                guard hit == .background, !began, swap != nil, drop.session != .interrupted,
                      ProcessInfo.processInfo.systemUptime < hitLimit else {
                    Diagnostics.log("Stopped reorder of \(source.id) before press: \(hit)")
                    return false
                }
                Thread.sleep(forTimeInterval: 0.012)
                if placed() { return true }
            }
            guard input.unchanged, ProcessInfo.processInfo.systemUptime < deadline else { return false }
            if !began {
                guard CGDisplayHideCursor(display) == .success else { return false }
                began = true
            }
            let result = dragAttempt(from: start, to: end, profile: profile, agent: agent.processIdentifier,
                                     number: numbers.next(), input: input, adjacent: swap != nil)
            Diagnostics.log("Reorder recovery \(source.id) via \(alternate == nil ? source.id : neighbor.id): \(result.rawValue)")
            if result == .interrupted { return false }
            if result == .ended {
                if placed() { return true }
                Thread.sleep(forTimeInterval: 0.008)
                continue
            }
            let settle = ProcessInfo.processInfo.systemUptime + 0.22
            repeat {
                if placed() { return true }
                if !input.unchanged { return false }
                Thread.sleep(forTimeInterval: 0.012)
            } while ProcessInfo.processInfo.systemUptime < settle
            // Never start a new drag through an unresolved previous one.
            if result == .dropped, overlays(agent.processIdentifier)?.isEmpty != true { return false }
        }
        return false
    }

    private static func drag(_ source: BarSlot, beside anchor: BarSlot, after: Bool, retry: Bool) -> Bool {
        let sourceReachable = isReachable(source), anchorReachable = isReachable(anchor)
        guard sourceReachable, anchorReachable else {
            Diagnostics.log("  can’t drag \(source.id) beside \(anchor.id): reachable \(sourceReachable)/\(anchorReachable)")
            return false
        }
        Diagnostics.log("  drag \(source.id) x=\(Int(source.rect.midX)) \(after ? "after" : "before") \(anchor.id) x=\(Int(anchor.rect.midX))")
        let profile = retry ? DragProfile.careful : .fast
        let start = CGPoint(x: source.rect.midX, y: source.rect.midY)
        let inset = min(5, anchor.rect.width / 4)
        let end = CGPoint(x: after ? anchor.rect.maxX - inset : anchor.rect.minX + inset, y: start.y)
        let agent = NSRunningApplication.runningApplications(withBundleIdentifier: Inventory.agentID).first?.processIdentifier
        // Don't drag against the person's own mouse movement.
        Mouse.waitForStill()
        let pointer = CGEvent(source: nil)
        // Quartz keeps the flags of synthetic events until real input arrives.
        defer { Mouse.post(.mouseMoved, at: pointer?.location ?? end, flags: pointer?.flags ?? []) }
        // Hover without Command: Command over the bar can open MenuBarAgent
        // overlays that look like the drag window.
        Mouse.post(.mouseMoved, at: start, flags: [])
        Thread.sleep(forTimeInterval: 0.015)
        // The item has landed once its frame sits on the far side of the anchor's.
        func placed() -> Bool {
            let rect = AX.frame(source.item.element), anchorRect = AX.frame(anchor.item.element)
            guard !rect.isEmpty, !anchorRect.isEmpty else { return false }
            return after ? rect.midX > anchorRect.midX : rect.midX < anchorRect.midX
        }
        let began = ProcessInfo.processInfo.systemUptime
        var outcomes = [String]()
        var numbers = DragNumbers(seed: CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown))
        for attempt in 0..<profile.attempts {
            if attempt > 0 {
                Thread.sleep(forTimeInterval: 0.04)
                Mouse.waitForStill()
                // Press again only where the item still is, never on a neighbor.
                guard abs(AX.frame(source.item.element).midX - start.x) < 3 else { break }
            }
            guard isReachable(source), isReachable(anchor) else { break }
            var outcome = dragAttempt(from: start, to: end, profile: profile, agent: agent, number: numbers.next())
            if outcome == .dropped {
                let deadline = ProcessInfo.processInfo.systemUptime + 0.2
                while !placed() && ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.01) }
                if !placed() { outcome = .stayed }
            }
            outcomes.append(outcome.rawValue)
            if outcome == .dropped || outcome == .unseen { break }
        }
        Diagnostics.log(String(format: "    %@ in %.0f ms", outcomes.joined(separator: ", "), (ProcessInfo.processInfo.systemUptime - began) * 1000))
        Inventory.invalidate()
        return !outcomes.isEmpty
    }

    /// Places one of this app's own items (by accessibility label) directly
    /// left of Control Center, or the clock, the closest an app item can get to
    /// the clock. Returns whether it is there.
    static func placeBesideClock(ownItemLabeled label: String) throws -> Bool {
        guard let (source, anchor, placed) = try clockNeighbor(ownItemLabeled: label) else { return false }
        if placed { return true }
        _ = drag(source, beside: anchor, after: false, retry: false)
        if try isBesideClock(ownItemLabeled: label) { return true }
        _ = drag(source, beside: anchor, after: false, retry: true)
        return try isBesideClock(ownItemLabeled: label)
    }

    /// Whether the item already sits directly left of Control Center or the clock.
    static func isBesideClock(ownItemLabeled label: String) throws -> Bool {
        try clockNeighbor(ownItemLabeled: label)?.placed == true
    }

    private static func clockNeighbor(ownItemLabeled label: String) throws -> (source: BarSlot, anchor: BarSlot, placed: Bool)? {
        let layout = try slotsPerDisplay().max { $0.count < $1.count } ?? []
        guard let index = layout.firstIndex(where: { AX.pid($0.item.element) == getpid() && $0.item.label == label }),
              let anchor = layout.first(where: { ["com.apple.menuextra.controlcenter", "com.apple.menuextra.clock"].contains($0.id) })
        else { return nil }
        return (layout[index], anchor, layout.indices.contains(index + 1) && layout[index + 1].id == anchor.id)
    }

    /// Drags the items of `groups` (app IDs) left of every other item, keeping
    /// their order. Items already there are not dragged. Apps in `hidden` are
    /// skipped: one hidden a moment ago can keep a stale, clickable-looking slot.
    static func moveToStart(_ groups: Set<String>, hidden: Set<String>) throws {
        // Only the active display's bar lays items out; the others hold placeholders.
        let layout = try slotsPerDisplay().max { $0.count < $1.count } ?? []
        func owner(of slot: BarSlot) -> String { String(slot.id.prefix { $0 != "|" }) }
        let targets = layout.filter { groups.contains(owner(of: $0)) }
        guard let lastTarget = targets.last else { return }
        // Only the first reachable outsider to the left can require a move.
        // Leave the rest of the bar alone, including unresponsive apps.
        guard let anchor = layout.first(where: { slot in
            slot.rect.midX < lastTarget.rect.midX && !groups.contains(owner(of: slot))
                && !hidden.contains(owner(of: slot)) && isReachable(slot)
        }) else { return }
        let reachable = targets.filter(isReachable)
        guard reachable.contains(where: { $0.rect.midX > anchor.rect.midX }) else { return }
        let ids = reachable.map(\.id)
        try move(shown: ids + [anchor.id], moved: Set(ids), appearing: [], names: [:])
    }

    private static func move(shown: [String], moved: Set<String>, appearing: Set<String>, names: [String: String]) throws {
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
            let owners = Set([id, left, right].compactMap { $0 }.map(ownerID))
            var confirmed = false
            var dragCount = 0
            let start = ProcessInfo.processInfo.systemUptime
            var nextDrag = start
            // A restored item publishes its AX view before its final position.
            repeat {
                let layouts = try slotsPerDisplay(owners: owners == [Inventory.agentID] ? nil : owners)
                for layout in layouts {
                    guard let source = layout.first(where: { $0.id == id }) else { continue }
                    let leftSlot = left.flatMap { key in layout.first { $0.id == key } }
                    let rightSlot = right.flatMap { key in layout.first { $0.id == key } }
                    guard left == nil || leftSlot != nil, right == nil || rightSlot != nil else { continue }
                    // Wait a moment first: a restored item can be briefly unreachable while it settles.
                    let sourceReachable = isReachable(source)
                    let now = ProcessInfo.processInfo.systemUptime
                    let settling = (appearing.contains(id) && now - start < 0.25) || now < nextDrag
                    if !triedOverflow, !settling,
                       !sourceReachable || ![leftSlot, rightSlot].compactMap({ $0 }).allSatisfy(isReachable) {
                        triedOverflow = true
                        expandedOverflow = Overflow.expand()
                        if expandedOverflow { break }
                    }
                    guard sourceReachable else { continue }
                    let tooFarLeft = leftSlot.map { source.rect.midX <= $0.rect.midX } ?? false
                    let tooFarRight = rightSlot.map { source.rect.midX >= $0.rect.midX } ?? false
                    if !tooFarLeft && !tooFarRight { confirmed = true; break }
                    guard dragCount < 3, ProcessInfo.processInfo.systemUptime >= nextDrag else { continue }
                    let anchors = tooFarLeft ? [(leftSlot, true), (rightSlot, false)] : [(rightSlot, false), (leftSlot, true)]
                    if anchors.contains(where: { anchor, after in anchor.map { drag(source, beside: $0, after: after, retry: dragCount > 0) } ?? false }) {
                        dragCount += 1
                        nextDrag = ProcessInfo.processInfo.systemUptime + 0.5
                        // Handles from this display are enough to detect the end
                        // of the drag. Confirm with a fresh layout on the next pass.
                        repeat {
                            let rect = AX.frame(source.item.element)
                            let leftRect = leftSlot.map { AX.frame($0.item.element) }
                            let rightRect = rightSlot.map { AX.frame($0.item.element) }
                            if !rect.isEmpty,
                               leftRect.map({ !$0.isEmpty && $0.midX < rect.midX }) ?? true,
                               rightRect.map({ !$0.isEmpty && $0.midX > rect.midX }) ?? true { break }
                            Thread.sleep(forTimeInterval: 0.012)
                        } while ProcessInfo.processInfo.systemUptime < nextDrag
                        break
                    }
                }
                if !confirmed { Thread.sleep(forTimeInterval: 0.025) }
            } while !confirmed && ProcessInfo.processInfo.systemUptime - start < 6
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
    }

    static func displaced(in observed: [String], desired: [String]) -> Set<String> {
        let ranks = Dictionary(uniqueKeysWithValues: desired.enumerated().map { ($1, $0) })
        var longest = [[String]]()
        for (i, id) in observed.enumerated() {
            let prior = observed[..<i].indices.filter { ranks[observed[$0], default: -1] < ranks[id, default: -1] }
            let prefix = prior.map { longest[$0] }.max { $0.count < $1.count } ?? []
            longest.append(prefix + [id])
        }
        return Set(observed).subtracting(longest.max { $0.count < $1.count } ?? [])
    }

    static func apply(shown: [String], moved: Set<String>, appearing: Set<String>, names: [String: String]) throws -> [String] {
        try move(shown: shown, moved: moved, appearing: appearing, names: names)
        var order = try slotsPerDisplay().first?.map(\.id) ?? []
        if !appearing.isSubset(of: order) {
            let owners = Set(appearing.map(ownerID))
            let deadline = ProcessInfo.processInfo.systemUptime + 1.5
            repeat {
                Thread.sleep(forTimeInterval: 0.035)
                let visible = try slotsPerDisplay(owners: owners).first?.map(\.id) ?? []
                if appearing.isSubset(of: visible) { break }
            } while ProcessInfo.processInfo.systemUptime < deadline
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

    static var isExpanded: Bool {
        indicator().map { AX.string($0, "AXIdentifier") == expandedID } ?? false
    }

    /// Expands the overflow if it is collapsed. True once it shows expanded.
    static func expand() -> Bool {
        guard let button = indicator(), AX.string(button, "AXIdentifier") == collapsedID else { return false }
        Diagnostics.log("  expanding the menu bar overflow: \(AX.press(button).rawValue)")
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        repeat {
            if let button = indicator(), AX.string(button, "AXIdentifier") == expandedID {
                return true
            }
            Thread.sleep(forTimeInterval: 0.025)
        } while ProcessInfo.processInfo.systemUptime < deadline
        Diagnostics.log("  the menu bar overflow didn’t expand")
        return false
    }

    static func collapse() {
        guard let button = indicator(), AX.string(button, "AXIdentifier") == expandedID else { return }
        Diagnostics.log("  collapsing the menu bar overflow: \(AX.press(button).rawValue)")
    }
}
