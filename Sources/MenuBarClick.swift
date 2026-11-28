import AppKit

@MainActor
final class MenuBarClickMonitor {
    private var global: Any?
    private var local: Any?
    private var downPoint: CGPoint?
    private let open: () -> Void
    private let dismiss: () -> Void

    init(open: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.open = open
        self.dismiss = dismiss
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown]
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, local: false) }
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, local: true) }
            return event
        }
    }

    deinit {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
    }

    private func handle(_ event: NSEvent, local: Bool) {
        guard let point = event.cgEvent?.location else { return }
        if event.type == .leftMouseUp {
            defer { downPoint = nil }
            guard let start = downPoint, hypot(start.x - point.x, start.y - point.y) <= 4,
                  isBlankBar(at: point) else { return }
            DispatchQueue.main.async { self.open() }
        } else {
            downPoint = nil
            if event.type == .leftMouseDown, event.clickCount <= 1,
               event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty,
               isBlankBar(at: point) {
                downPoint = point
            } else if !local && !(event.type == .leftMouseDown && isEnclosureButton(at: point)) {
                dismiss()
            }
        }
    }

    // MenuBarAgent may deliver the status button's mouse-down globally, then
    // forward its mouse-up to AppKit. Let the button toggle the pill once.
    private func isEnclosureButton(at point: CGPoint) -> Bool {
        guard let screen = barScreen(at: point) else { return false }
        let top = NSScreen.screens[0].frame.maxY - screen.frame.maxY
        let midY = top + max(screen.safeAreaInsets.top, NSStatusBar.system.thickness) / 2
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(midY), &hit) == .success,
              let hit, elementPID(hit) == getpid() else { return false }
        return ["AXMenuBarItem", "AXButton"].contains(string(hit, "AXRole"))
    }

    private func barScreen(at point: CGPoint) -> NSScreen? {
        let displays = NSScreen.screens
        guard let primary = displays.first else { return nil }
        let cocoa = NSPoint(x: point.x, y: primary.frame.maxY - point.y)
        return displays.first { $0.frame.minX <= cocoa.x && cocoa.x < $0.frame.maxX && cocoa.y <= $0.frame.maxY && cocoa.y > $0.frame.maxY - max($0.safeAreaInsets.top + 2, NSStatusBar.system.thickness + 2) }
    }

    private func isBlankBar(at point: CGPoint) -> Bool {
        // CGEvent and AX both use the upper-left Quartz coordinate system.
        // First reject clicks outside a display's top strip without any AX IPC.
        guard let screen = barScreen(at: point), let primary = NSScreen.screens.first else { return false }
        let system = AXUIElementCreateSystemWide()
        func bar(at y: CGFloat) -> AXUIElement? {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(y), &hit) == .success,
                  let hit, string(hit, "AXRole") == "AXMenuBar" else { return nil }
            return hit
        }
        guard let background = bar(at: point.y) else { return false }
        let frame = bounds(background)
        guard frame.contains(point), abs(frame.minY - (primary.frame.maxY - screen.frame.maxY)) < 2,
              frame.height > 0, frame.height <= 80 else { return false }
        // Above or below a short status button the first hit can be the bar.
        // Its horizontal slot still belongs to the button across the full bar.
        return bar(at: frame.midY) != nil
    }
}
