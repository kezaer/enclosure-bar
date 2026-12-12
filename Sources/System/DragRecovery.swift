import AppKit

/// On 27.2.1 MenuBarAgent sometimes closes its floating item before
/// WindowServer starts moving it. Require positive evidence of that sequence.
/// A missing window alone could mean a slow start or a non-draggable item.
struct DragWindowWatch {
    enum Result: Equatable { case waiting, moving(Int), interrupted, ignore }
    private var first: (id: Int, center: CGPoint, time: TimeInterval)?
    private var missing = false

    mutating func sample(_ windows: [Int: CGRect], press: CGPoint, bar: CGRect,
                         time: TimeInterval, held: Bool, wideFrame: CGRect? = nil,
                         pointer: CGPoint? = nil) -> Result {
        guard held else { return .ignore }
        guard let first else {
            // The first frame is centered on the drag recognizer's initial
            // movement, which can be several samples beyond the actual press.
            let candidates = windows.filter { _, r in
                guard abs(r.maxY - bar.maxY) <= 6, r.height >= bar.height, r.width < bar.width / 2 else { return false }
                if abs(r.midX - press.x) <= min(r.width / 2, 48) { return true }
                // A fast swipe can already be past the initial grab. Require
                // the widget's width and the pointer on the original bar.
                guard let wideFrame, let pointer, bar.contains(pointer) else { return false }
                return abs(r.width - wideFrame.width) <= 4 && abs(r.midX - pointer.x) <= 24
            }
            if let w = candidates.first, candidates.count == 1 {
                first = (w.key, CGPoint(x: w.value.midX, y: w.value.midY), time)
            }
            return .waiting
        }
        // A stationary window that lingers is inconclusive.
        if let r = windows[first.id] {
            missing = false
            if hypot(r.midX - first.center.x, r.midY - first.center.y) > 3 { return .moving(first.id) }
            return time - first.time < 0.16 ? .waiting : .ignore
        }
        if missing { return .interrupted }
        guard time - first.time < 0.16 else { return .ignore }
        missing = true
        return .waiting
    }

    static func observe(press: CGPoint, bar: CGRect, wideFrame: CGRect?) async -> Result {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: Inventory.agentID).first else { return .ignore }
        var watch = DragWindowWatch()
        let start = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled && ProcessInfo.processInfo.systemUptime - start < 0.42 {
            let held = CGEventSource.buttonState(.combinedSessionState, button: .left)
            guard held, let windows = MenuBarOrder.overlays(agent.processIdentifier) else { return .ignore }
            let result = watch.sample(windows, press: press, bar: bar, time: ProcessInfo.processInfo.systemUptime,
                                      held: held, wideFrame: wideFrame,
                                      pointer: wideFrame == nil ? nil : CGEvent(source: nil)?.location)
            if result != .waiting { return result }
            try? await Task.sleep(for: .milliseconds(8))
        }
        return .ignore
    }
}

struct ReorderDrop {
    enum Session: Equatable {
        case unconfirmed, moving(Int), interrupted
    }

    let source: BarSlot
    let neighbor: BarSlot
    let after: Bool
    let session: Session

    func acceptsRelease(marked: ReorderDrop?, commandHeld: Bool) -> Bool {
        if session == .interrupted { return true }
        guard let marked, marked.neighbor.id == neighbor.id, marked.after == after else { return false }
        return session != .unconfirmed || commandHeld
    }

    static func isWide(_ frame: CGRect) -> Bool {
        frame.width >= max(96, 2.5 * frame.height)
    }

    /// Sliding the adjacent small button the other way gives the same order.
    /// Only use this for two contiguous, single-button third-party apps. AX
    /// button frames can overlap by two points at a shared boundary.
    var canSwapNeighbor: Bool {
        let a = source.rect, b = neighbor.rect
        let gap = after ? b.minX - a.maxX : a.minX - b.maxX
        guard Self.isWide(a), b.width >= 20, b.width <= a.width / 2,
              abs(gap) <= 3, abs(a.midY - b.midY) <= 3, source.id != neighbor.id else { return false }
        return [source.id, neighbor.id].allSatisfy {
            !$0.hasPrefix("com.apple.") && !$0.contains("|") && !$0.contains("/") &&
                $0 != (Bundle.main.bundleIdentifier ?? "io.github.kezaer.enclosure-bar")
        }
    }

    func isPlaced(sourceFrame a: CGRect, neighborFrame b: CGRect) -> Bool {
        guard !a.isEmpty, !b.isEmpty, abs(a.midY - b.midY) < 5,
              after ? a.midX > b.midX : a.midX < b.midX else { return false }
        // A floating widget can cross the neighbor before either button
        // changes slots. The small button must also move into the old slot.
        return !canSwapNeighbor || (after ? b.midX < source.rect.midX : b.midX > source.rect.midX)
    }

    func swapPath() -> (start: CGPoint, end: CGPoint) {
        let a = source.rect, b = neighbor.rect
        return (CGPoint(x: b.midX, y: b.midY),
                CGPoint(x: after ? a.minX + b.width / 2 : a.maxX - b.width / 2, y: b.midY))
    }

    /// If WindowServer declines the drag, MenuBarAgent can still drop at
    /// the first drag event. Put it past the neighbor's midpoint immediately.
    /// A reversible neighbor is at least 20 pt wide, so the endpoint clears
    /// that midpoint by at least 5 pt, including for the narrowest swap.
    static func landingX(from start: CGFloat, to end: CGFloat, step: Int) -> CGFloat {
        let remaining = max(0, min(3, abs(end - start) / 2) - CGFloat(step))
        return end + (start < end ? -remaining : remaining)
    }

    /// MenuBarAgent centers the floating item under the pointer. Picking a
    /// wide item up at its old center would visibly rewind the whole drag.
    func path(releasedAt point: CGPoint) -> (start: CGPoint, end: CGPoint) {
        let a = source.rect, b = neighbor.rect
        let sign: CGFloat = after ? 1 : -1
        var start = CGPoint(x: a.midX, y: a.midY)
        var end = CGPoint(x: b.midX + sign * (b.width / 2 - min(5, b.width / 4)), y: a.midY)
        if Self.isWide(a) {
            // Keep both the press and the initial four-point nudge well
            // inside the pressed button. Cross only the requested neighbor.
            start.x += sign * min(max(0, sign * (point.x - a.midX)), a.width / 2 - 14)
            end.x = b.midX + sign * min(10, b.width / 4)
        }
        return (start, end)
    }

    static func resolve(_ slots: [BarSlot], group: String, press: CGPoint, drop: CGPoint, bar: CGRect,
                        session: Session, visited: ClosedRange<CGFloat>? = nil) -> ReorderDrop? {
        guard bar.contains(press), bar.contains(drop), abs(press.x - drop.x) >= 8 else { return nil }
        let row = slots.filter { bar.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) && $0.rect.width > 3 }
        guard let source = row.filter({ String($0.id.prefix { $0 != "|" }) == group }).only,
              source.rect.minX <= press.x, press.x < source.rect.maxX,
              !SettingsItem.pinnedGroups.contains(group) else { return nil }
        let movable = row.prefix { !SettingsItem.pinnedGroups.contains($0.id) }
        guard movable.contains(where: { $0.id == source.id }),
              let first = movable.first, let last = movable.last,
              drop.x >= first.rect.minX - 32, drop.x <= last.rect.maxX + 32 else { return nil }
        let after = drop.x > source.rect.midX
        let crossed = after ? movable.last { source.rect.midX < $0.rect.midX && $0.rect.midX < drop.x }
                            : movable.first { drop.x < $0.rect.midX && $0.rect.midX < source.rect.midX }
        let neighbor: BarSlot
        if let crossed {
            neighbor = crossed
        } else {
            // A 167 pt widget shifts only 46 pt when swapped with a 46 pt
            // button. The pointer may still be inside the original widget.
            guard isWide(source.rect),
                  let index = movable.firstIndex(where: { $0.id == source.id }) else { return nil }
            let next = index + (after ? 1 : -1)
            guard movable.indices.contains(next) else { return nil }
            let r = movable[next].rect
            let distance = after ? r.maxX - source.rect.maxX : source.rect.minX - r.minX
            let direction: CGFloat = after ? 1 : -1
            guard distance > 0, distance <= source.rect.width / 2,
                  (drop.x - press.x) * direction >= max(28, distance * 0.8),
                  (drop.x - source.rect.midX) * direction >= distance / 2 ||
                    ((drop.x - press.x) * direction >= distance - 2 && abs(drop.x - source.rect.midX) >= distance / 4)
            else { return nil }
            // Coming back from a longer drag is a cancellation, not a shortcut.
            if let visited {
                if index > movable.startIndex, visited.lowerBound <= movable[index - 1].rect.midX { return nil }
                if index + 1 < movable.endIndex, visited.upperBound >= movable[index + 1].rect.midX { return nil }
            }
            neighbor = movable[next]
        }
        guard row.filter({ $0.id == neighbor.id }).count == 1 else { return nil }
        let target = ReorderDrop(source: source, neighbor: neighbor, after: after, session: session)
        if session == .unconfirmed {
            // Window sampling can miss a whole drag under load. Only offer
            // a single, deliberate swap, even for a grab right at the edge.
            let distance = after ? neighbor.rect.maxX - source.rect.maxX : source.rect.minX - neighbor.rect.minX
            let travel = after ? drop.x - press.x : press.x - drop.x
            guard target.canSwapNeighbor, travel >= max(28, distance * 0.8) else { return nil }
        }
        if session != .interrupted, crossed != nil {
            // Keep marking an adjacent wide swap across the midpoint. If
            // macOS completes it, the post-release order check does nothing.
            guard target.canSwapNeighbor, neighbor.rect.minX - 3 <= drop.x, drop.x <= neighbor.rect.maxX + 3,
                  let index = movable.firstIndex(where: { $0.id == neighbor.id }),
                  let sourceIndex = movable.firstIndex(where: { $0.id == source.id }),
                  abs(index - sourceIndex) == 1 else { return nil }
            if let visited {
                let first = min(index, sourceIndex), last = max(index, sourceIndex)
                if first > movable.startIndex, visited.lowerBound <= movable[first - 1].rect.midX { return nil }
                if last + 1 < movable.endIndex, visited.upperBound >= movable[last + 1].rect.midX { return nil }
            }
        }
        return target
    }
}

/// One instance per physical press. A late observation can't arm a later drag.
@MainActor
final class DragRecovery {
    private let group: String
    private let frame: CGRect
    private let press: CGPoint
    private let bar: CGRect
    private let keys = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
    private let initialLayout: Task<[BarSlot], Never>?
    private var task: Task<Void, Never>?
    private var layout: [BarSlot]?
    private var session = ReorderDrop.Session.unconfirmed
    private var visited: ClosedRange<CGFloat>
    private var latest: CGPoint
    private var marker: NSPanel?
    private var underline: NSPanel?
    private var marked: ReorderDrop?

    init(source: BarSlot, press: CGPoint, bar: CGRect) {
        group = source.id
        frame = source.rect
        self.press = press
        self.bar = bar
        latest = press
        visited = press.x...press.x
        // Get the original neighbors before macOS starts sliding them around.
        initialLayout = ReorderDrop.isWide(source.rect) ? Self.readLayout(at: press, bar: bar, preserving: source) : nil
    }

    private static func readLayout(at point: CGPoint, bar: CGRect, preserving pressed: BarSlot? = nil) -> Task<[BarSlot], Never> {
        Task.detached(priority: .userInitiated) {
            let center = CGPoint(x: point.x, y: bar.midY)
            guard let rows = try? Inventory.bars(includeOwn: true, containing: center),
                  let row = rows.first else { return [] }
            return MenuBarOrder.slots(in: row.groups, preserving: pressed)
        }
    }

    private var keysUnchanged: Bool {
        keys == CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
    }

    func move(_ point: CGPoint) {
        latest = point
        guard keysUnchanged, bar.contains(point) else { cancel(); return }
        visited = min(visited.lowerBound, point.x)...max(visited.upperBound, point.x)
        if layout != nil { updateMarker(); return }
        guard task == nil, abs(point.x - press.x) >= 1 else { return }
        task = Task { [weak self, press, bar, initialLayout, frame] in
            // Let the press layout drive the wide-item marker immediately.
            // Waiting for a window sample used to lose very brief drags.
            async let observation = DragWindowWatch.observe(press: press, bar: bar, wideFrame: initialLayout == nil ? nil : frame)
            if let initialLayout {
                let slots = await initialLayout.value
                guard !Task.isCancelled, CGEventSource.buttonState(.combinedSessionState, button: .left) else { return }
                self?.layout = slots
                self?.updateMarker()
            }
            let result = await observation
            guard !Task.isCancelled else { return }
            switch result {
            case .moving(let id) where initialLayout != nil: self?.session = .moving(id)
            case .interrupted:
                self?.session = .interrupted
                Diagnostics.log("Native menu bar drag ended while still pressed")
                if initialLayout == nil {
                    let slots = await Self.readLayout(at: press, bar: bar).value
                    guard !Task.isCancelled, CGEventSource.buttonState(.combinedSessionState, button: .left) else { return }
                    self?.layout = slots
                }
            default: return
            }
            guard let self, !Task.isCancelled, keysUnchanged,
                  CGEventSource.buttonState(.combinedSessionState, button: .left) else { return }
            updateMarker()
        }
    }

    private func drop(_ point: CGPoint) -> ReorderDrop? {
        guard let layout, keysUnchanged,
              let target = ReorderDrop.resolve(layout, group: group, press: press, drop: point, bar: bar,
                                               session: session, visited: visited) else { return nil }
        if initialLayout != nil, abs(target.source.rect.midX - frame.midX) > 2 { return nil }
        return target
    }

    private func updateMarker() {
        guard let primary = NSScreen.screens.first else { cancel(); return }
        // When the floating widget vanished, keep its width and grab point
        // visible without capturing pixels or covering the menu bar.
        if initialLayout != nil, session == .interrupted, layout?.isEmpty == false {
            let trail = underline ?? PillDrag.makeMarker()
            underline = trail
            let x = min(max(frame.minX + latest.x - press.x, bar.minX), bar.maxX - frame.width)
            trail.setFrame(NSRect(x: x.rounded() + 2, y: primary.frame.maxY - bar.maxY + 2,
                                  width: frame.width - 4, height: 3), display: true)
            if !trail.isVisible { trail.orderFrontRegardless() }
        }
        marked = drop(latest)
        guard let target = marked else {
            marker?.orderOut(nil)
            return
        }
        let line = marker ?? PillDrag.makeMarker()
        marker = line
        let r = target.neighbor.rect
        let x = target.after ? r.maxX : r.minX
        line.setFrameOrigin(NSPoint(x: (x - 1.5).rounded(), y: (primary.frame.maxY - r.midY - 9).rounded()))
        if !line.isVisible { line.orderFrontRegardless() }
    }

    func release(_ point: CGPoint, commandHeld: Bool) -> ReorderDrop? {
        defer { cancel() }
        guard let target = drop(point), target.acceptsRelease(marked: marked, commandHeld: commandHeld) else { return nil }
        return target
    }

    func cancel() {
        initialLayout?.cancel()
        task?.cancel()
        layout = nil
        marked = nil
        marker?.orderOut(nil)
        underline?.orderOut(nil)
    }
}

/// Quartz can report the same global event count for several consecutive
/// presses. Watch actual input for the lifetime of this one assisted move.
/// No event is filtered or changed, and no key or pointer data is stored.
final class ReorderInput: @unchecked Sendable {
    private let lock = NSLock()
    private var left = false, clicked = false, moved = false, cancelled = false
    @MainActor private var monitors: [Any] = []

    @MainActor func start() -> Bool {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                                           .mouseMoved, .leftMouseDragged, .scrollWheel, .keyDown]
        func record(_ event: NSEvent) {
            guard event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
            observe(event.type)
        }
        guard let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: record) else { return false }
        monitors.append(global)
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            record(event)
            return event
        }) { monitors.append(local) }
        return true
    }

    @MainActor func stop() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
    }

    func observe(_ type: NSEvent.EventType) {
        lock.withLock {
            switch type {
            case .leftMouseDown: left = true; clicked = true
            case .rightMouseDown, .otherMouseDown: clicked = true
            case .mouseMoved, .leftMouseDragged: moved = true
            case .scrollWheel, .keyDown: break
            default: return
            }
            cancelled = true
        }
    }

    var newLeftClick: Bool { lock.withLock { left } }
    var newClick: Bool { lock.withLock { clicked } }
    var pointerMoved: Bool { lock.withLock { moved } }
    var unchanged: Bool { lock.withLock { !cancelled } }
}

/// A drag number joins the press, every delta and the release. Seed once
/// per recovery instead of asking the delayed system counter on each retry.
struct DragNumbers {
    private var value: UInt32

    init(seed: UInt32) { value = seed }

    mutating func next() -> Int64 {
        value = value % UInt32(Int16.max) + 1
        return Int64(value)
    }
}
