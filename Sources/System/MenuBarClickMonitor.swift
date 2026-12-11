import AppKit

@MainActor
final class MenuBarClickMonitor {
    private var monitors = [Any]()
    private var downPoint: CGPoint?
    private let open: () -> Void
    private let dismiss: () -> Void

    var onBarDrag: (MenuBarDrag.Change) -> Void = { _ in }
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
            if let change = barDrag.cancel() { onBarDrag(change) }
            if !local, event.type == .leftMouseDown, event.modifierFlags.contains(.command),
               event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()),
               let center = barCenter(at: point), let id = MenuBarDrag.source(at: center) {
                downPoint = nil
                dismiss()
                barDrag.press(id, at: point)
                return
            }
        case .leftMouseDragged:
            if let change = barDrag.move(to: point) { onBarDrag(change) }
            return
        case .leftMouseUp:
            if let change = barDrag.release(at: point) {
                onBarDrag(change)
                return
            }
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

    private func barScreen(at point: CGPoint) -> NSScreen? {
        guard let primary = NSScreen.screens.first else { return nil }
        let cocoa = NSPoint(x: point.x, y: primary.frame.maxY - point.y)
        return NSScreen.screens.first { screen in
            let strip = max(screen.safeAreaInsets.top + 2, NSStatusBar.system.thickness + 2)
            return (screen.frame.minX..<screen.frame.maxX).contains(cocoa.x)
                && cocoa.y <= screen.frame.maxY && cocoa.y > screen.frame.maxY - strip
        }
    }

    private func barCenter(at point: CGPoint) -> CGPoint? {
        guard let screen = barScreen(at: point), let primary = NSScreen.screens.first else { return nil }
        let top = primary.frame.maxY - screen.frame.maxY
        return CGPoint(x: point.x, y: top + max(screen.safeAreaInsets.top, NSStatusBar.system.thickness) / 2)
    }

    /// MenuBarAgent may deliver our status button's mouse-down globally and
    /// forward its mouse-up to AppKit.
    private func isOwnStatusButton(at point: CGPoint) -> Bool {
        guard let center = barCenter(at: point), let hit = AX.hitTest(center), AX.pid(hit) == getpid() else { return false }
        return AX.buttonRoles.contains(AX.role(hit))
    }

    private func isBlankBar(at point: CGPoint) -> Bool {
        guard let screen = barScreen(at: point), let primary = NSScreen.screens.first else { return false }
        func bar(at y: CGFloat) -> AXUIElement? {
            guard let hit = AX.hitTest(CGPoint(x: point.x, y: y)), AX.role(hit) == "AXMenuBar" else { return nil }
            return hit
        }
        guard let background = bar(at: point.y) else { return false }
        let frame = AX.frame(background)
        guard frame.contains(point), abs(frame.minY - (primary.frame.maxY - screen.frame.maxY)) < 2,
              frame.height > 0, frame.height <= 80 else { return false }
        // Above or below a short status button the first hit can be the bar
        // itself, but the button owns its column across the full bar height.
        return bar(at: frame.midY) != nil
    }
}
