import AppKit

/// Opens the pill on a plain click in an empty part of the menu bar and
/// dismisses it on any click elsewhere.
@MainActor
final class MenuBarClickMonitor {
    private var monitors = [Any]()
    private var downPoint: CGPoint?
    private let open: () -> Void
    private let dismiss: () -> Void

    init(open: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.open = open
        self.dismiss = dismiss
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, local: false) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, local: true) }
            return event
        }) { monitors.append(local) }
    }

    func invalidate() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    private func handle(_ event: NSEvent, local: Bool) {
        // CGEvent and AX share the top-left Quartz coordinate system.
        guard let point = event.cgEvent?.location else { return }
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

    /// The display whose menu bar strip contains `point`.
    private func barScreen(at point: CGPoint) -> NSScreen? {
        guard let primary = NSScreen.screens.first else { return nil }
        let cocoa = NSPoint(x: point.x, y: primary.frame.maxY - point.y)
        return NSScreen.screens.first { screen in
            let strip = max(screen.safeAreaInsets.top + 2, NSStatusBar.system.thickness + 2)
            return (screen.frame.minX..<screen.frame.maxX).contains(cocoa.x)
                && cocoa.y <= screen.frame.maxY && cocoa.y > screen.frame.maxY - strip
        }
    }

    /// MenuBarAgent may deliver our status button's mouse-down globally and
    /// forward its mouse-up to AppKit. Let the button toggle the pill itself.
    private func isOwnStatusButton(at point: CGPoint) -> Bool {
        guard let screen = barScreen(at: point), let primary = NSScreen.screens.first else { return false }
        let top = primary.frame.maxY - screen.frame.maxY
        let midY = top + max(screen.safeAreaInsets.top, NSStatusBar.system.thickness) / 2
        guard let hit = AX.hitTest(CGPoint(x: point.x, y: midY)), AX.pid(hit) == getpid() else { return false }
        return ["AXMenuBarItem", "AXButton"].contains(AX.role(hit))
    }

    private func isBlankBar(at point: CGPoint) -> Bool {
        // Reject clicks outside a display's top strip before any AX IPC.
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
