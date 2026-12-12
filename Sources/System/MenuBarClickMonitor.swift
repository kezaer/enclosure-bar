import AppKit

@MainActor
final class MenuBarClickMonitor {
    private var monitors = [Any]()
    private var downPoint: CGPoint?
    private let open: () -> Void
    private let dismiss: () -> Void

    var onBarDrag: (MenuBarDrag.Change) -> Void = { _ in }
    var canRecover: () -> Bool = { false }
    var onInterruptedDrop: (ReorderDrop, CGPoint) -> Void = { _, _ in }
    private var recovery: DragRecovery?
    private var barDrag = MenuBarDrag()

    init(open: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.open = open
        self.dismiss = dismiss
    }

    func start() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, local: false) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, local: true) }
            return event
        }) { monitors.append(local) }
    }

    func handle(_ event: NSEvent, local: Bool) {
        // CGEvent and AX share the top-left Quartz coordinate system.
        guard let point = event.cgEvent?.location else { return }
        // AppKit can deliver the end of a global drag to a local window.
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            recovery?.cancel()
            recovery = nil
            if let change = barDrag.cancel() { onBarDrag(change) }
            if !local, event.type == .leftMouseDown, event.modifierFlags.contains(.command),
               event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()),
               let bar = barFrame(at: point),
               let source = MenuBarDrag.source(at: CGPoint(x: point.x, y: bar.midY)) {
                downPoint = nil
                dismiss()
                barDrag.press(source.id, at: point, barBottom: bar.maxY)
                if canRecover(), !SettingsItem.pinnedGroups.contains(source.id) {
                    recovery = DragRecovery(source: source, press: point, bar: bar)
                }
                return
            }
        case .leftMouseDragged:
            if let change = barDrag.move(to: point) {
                recovery?.cancel()
                recovery = nil
                onBarDrag(change)
            } else if event.modifierFlags.contains(.command) {
                recovery?.move(point)
            } else {
                recovery?.cancel()
                recovery = nil
            }
            return
        case .leftMouseUp:
            let drop = recovery?.release(point, commandHeld: event.modifierFlags.contains(.command))
            recovery = nil
            if let change = barDrag.release(at: point) {
                onBarDrag(change)
                return
            }
            if let drop, canRecover() { onInterruptedDrop(drop, point) }
        default: break
        }
        if event.type == .leftMouseUp {
            defer { downPoint = nil }
            guard let start = downPoint, hypot(start.x - point.x, start.y - point.y) <= 4, isBlankBar(at: point) else { return }
            DispatchQueue.main.async { self.open() }
            return
        }
        downPoint = nil
        let plainClick = event.type == .leftMouseDown && event.clickCount <= 1
            && event.modifierFlags.isDisjoint(with: [.command, .control, .shift, .option])
        if plainClick && isBlankBar(at: point) {
            downPoint = point
        } else if !local && !(event.type == .leftMouseDown && isOwnStatusButton(at: point)) {
            dismiss()
        }
    }

    /// Quartz points on the display where the press started. On a notched
    /// display the reserved menu bar can be taller than the status buttons.
    private func barFrame(at point: CGPoint) -> CGRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        for screen in NSScreen.screens {
            let frame = screen.frame
            let height = max(NSStatusBar.system.thickness, screen.safeAreaInsets.top, frame.maxY - screen.visibleFrame.maxY)
            let bar = CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: height)
            if bar.contains(point) { return bar }
        }
        return nil
    }

    /// MenuBarAgent may deliver our status button's mouse-down globally and
    /// forward its mouse-up to AppKit.
    private func isOwnStatusButton(at point: CGPoint) -> Bool {
        guard let bar = barFrame(at: point), let hit = AX.hitTest(CGPoint(x: point.x, y: bar.midY)),
              AX.pid(hit) == getpid() else { return false }
        return AX.buttonRoles.contains(AX.role(hit))
    }

    private func isBlankBar(at point: CGPoint) -> Bool {
        guard let strip = barFrame(at: point) else { return false }
        func bar(at y: CGFloat) -> AXUIElement? {
            guard let hit = AX.hitTest(CGPoint(x: point.x, y: y)), AX.role(hit) == "AXMenuBar" else { return nil }
            return hit
        }
        guard let background = bar(at: point.y) else { return false }
        let frame = AX.frame(background)
        guard frame.contains(point), abs(frame.minY - strip.minY) < 2,
              frame.height > 0, frame.height <= 80 else { return false }
        // Above or below a short status button the first hit can be the bar
        // itself, but the button owns its column across the full bar height.
        return bar(at: frame.midY) != nil
    }
}
