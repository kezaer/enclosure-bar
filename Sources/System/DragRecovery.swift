import AppKit

/// On 27.2.1 MenuBarAgent sometimes closes its floating item before
/// WindowServer starts moving it. Require positive evidence of that sequence.
/// A missing window alone could mean a slow start or a non-draggable item.
struct DragWindowWatch {
    enum Result { case waiting, tracking, interrupted }
    private var first: (id: Int, center: CGPoint, time: TimeInterval)?
    private var missing = false

    mutating func sample(_ windows: [Int: CGRect], press: CGPoint, bar: CGRect,
                         time: TimeInterval, held: Bool) -> Result {
        guard held else { return .tracking }
        guard let first else {
            // The first frame is centered on the drag recognizer's initial
            // movement, which can be several samples beyond the actual press.
            let candidates = windows.filter { _, r in
                abs(r.maxY - bar.maxY) <= 6 && r.height >= bar.height &&
                r.width < bar.width / 2 && abs(r.midX - press.x) <= min(r.width / 2, 48)
            }
            if let w = candidates.first, candidates.count == 1 {
                first = (w.key, CGPoint(x: w.value.midX, y: w.value.midY), time)
            }
            return .waiting
        }
        // A sustained window, or one that followed the pointer, belongs
        // entirely to the system, even if the person cancels it later.
        guard time - first.time < 0.16 else { return .tracking }
        if let r = windows[first.id] {
            missing = false
            return hypot(r.midX - first.center.x, r.midY - first.center.y) > 3 ? .tracking : .waiting
        }
        if missing { return .interrupted }
        missing = true
        return .waiting
    }

    static func interrupted(press: CGPoint, bar: CGRect) async -> Bool {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: Inventory.agentID).first else { return false }
        var watch = DragWindowWatch()
        let start = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled && ProcessInfo.processInfo.systemUptime - start < 0.42 {
            let held = CGEventSource.buttonState(.combinedSessionState, button: .left)
            guard held, let windows = MenuBarOrder.overlays(agent.processIdentifier) else { return false }
            switch watch.sample(windows, press: press, bar: bar, time: ProcessInfo.processInfo.systemUptime, held: held) {
            case .tracking: return false
            case .interrupted: return true
            case .waiting: try? await Task.sleep(for: .milliseconds(8))
            }
        }
        return false
    }
}

struct ReorderDrop {
    let source: BarSlot
    let neighbor: BarSlot
    let after: Bool

    static func resolve(_ slots: [BarSlot], group: String, press: CGPoint, drop: CGPoint, bar: CGRect) -> ReorderDrop? {
        guard bar.contains(press), bar.contains(drop), abs(press.x - drop.x) >= 8 else { return nil }
        let row = slots.filter { bar.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) && $0.rect.width > 3 }
        guard let source = row.filter({ String($0.id.prefix { $0 != "|" }) == group }).only,
              source.rect.minX <= press.x, press.x < source.rect.maxX,
              !SettingsItem.pinnedGroups.contains(group) else { return nil }
        let movable = row.prefix { !SettingsItem.pinnedGroups.contains($0.id) }
        guard movable.contains(where: { $0.id == source.id }),
              let first = movable.first, let last = movable.last,
              drop.x >= first.rect.minX - 32, drop.x <= last.rect.maxX + 32 else { return nil }
        // Only move past neighbors whose centers the pointer actually crossed.
        let after = drop.x > source.rect.midX
        let neighbor = after ? movable.last { source.rect.midX < $0.rect.midX && $0.rect.midX < drop.x }
                             : movable.first { drop.x < $0.rect.midX && $0.rect.midX < source.rect.midX }
        guard let neighbor, row.filter({ $0.id == neighbor.id }).count == 1 else { return nil }
        return ReorderDrop(source: source, neighbor: neighbor, after: after)
    }
}

/// One instance per physical press. A late observation can't arm a later drag.
@MainActor
final class DragRecovery {
    private let group: String
    private let press: CGPoint
    private let bar: CGRect
    private let keys = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
    private var task: Task<Void, Never>?
    private var layout: [BarSlot]?
    private var latest: CGPoint
    private var marker: NSPanel?

    init(group: String, press: CGPoint, bar: CGRect) {
        self.group = group
        self.press = press
        self.bar = bar
        latest = press
    }

    private var keysUnchanged: Bool {
        keys == CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
    }

    func move(_ point: CGPoint) {
        latest = point
        guard keysUnchanged, bar.contains(point) else { cancel(); return }
        if layout != nil { updateMarker(); return }
        guard task == nil, abs(point.x - press.x) >= 1 else { return }
        task = Task { [weak self, press, bar] in
            guard await DragWindowWatch.interrupted(press: press, bar: bar), !Task.isCancelled else { return }
            Diagnostics.log("Native menu bar drag ended while still pressed")
            let slots = await Task.detached(priority: .userInitiated) {
                (try? MenuBarOrder.layouts().flatMap { $0 }) ?? []
            }.value
            guard let self, !Task.isCancelled, keysUnchanged,
                  CGEventSource.buttonState(.combinedSessionState, button: .left) else { return }
            layout = slots
            updateMarker()
        }
    }

    private func drop(_ point: CGPoint) -> ReorderDrop? {
        guard let layout, keysUnchanged else { return nil }
        return ReorderDrop.resolve(layout, group: group, press: press, drop: point, bar: bar)
    }

    private func updateMarker() {
        guard let target = drop(latest), let primary = NSScreen.screens.first else {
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

    func release(_ point: CGPoint) -> ReorderDrop? {
        defer { cancel() }
        return drop(point)
    }

    func cancel() {
        task?.cancel()
        layout = nil
        marker?.orderOut(nil)
    }
}

/// Recovery posts only presses, drags and releases. A new click, scroll,
/// keystroke or free pointer movement supersedes the old gesture.
final class ReorderInput {
    private static func count(_ type: CGEventType) -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
    }

    private let moved = ReorderInput.count(.mouseMoved)
    private let clicks = ReorderInput.count(.leftMouseDown)
    private let right = ReorderInput.count(.rightMouseDown)
    private let other = ReorderInput.count(.otherMouseDown)
    private let keys = ReorderInput.count(.keyDown)
    private let scroll = ReorderInput.count(.scrollWheel)
    private var presses: UInt32 = 0

    func expectPress() { presses += 1 }
    var newLeftClick: Bool { Self.count(.leftMouseDown) &- clicks > presses }
    var newClick: Bool {
        newLeftClick || Self.count(.rightMouseDown) != right || Self.count(.otherMouseDown) != other
    }
    var pointerMoved: Bool { Self.count(.mouseMoved) != moved }
    var unchanged: Bool {
        !pointerMoved && !newClick && Self.count(.keyDown) == keys && Self.count(.scrollWheel) == scroll
    }
}
