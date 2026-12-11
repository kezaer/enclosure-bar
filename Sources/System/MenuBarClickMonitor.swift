import AppKit

@MainActor
final class MenuBarClickMonitor {
    private var monitors = [Any]()
    private var downPoint: CGPoint?
    private let open: () -> Void
    private let dismiss: () -> Void

    /// A Command-drag of another app's menu bar item, in Quartz coordinates.
    enum BarDrag {
        case began
        case moved(CGPoint)
        /// macOS moves the item to follow the pointer, so by the drop its old
        /// place may hold another one. `slot` reads the bar as it was at the
        /// press; `item` is the element pressed, for when that read fails.
        case ended(slot: Task<String?, Never>, item: AXUIElement?, at: CGPoint)
    }
    var onBarDrag: (BarDrag) -> Void = { _ in }
    private var barDrag: (slot: Task<String?, Never>, item: AXUIElement?, agent: pid_t?, windows: Set<Int>, start: CGPoint, began: Bool)?

    init(open: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.open = open
        self.dismiss = dismiss
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, local: false) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, local: true) }
            return event
        }) { monitors.append(local) }
    }

    private func handle(_ event: NSEvent, local: Bool) {
        // CGEvent and AX share the top-left Quartz coordinate system.
        guard let point = event.cgEvent?.location else { return }
        if !local, trackBarDrag(event, at: point) { return }
        if event.type == .leftMouseDragged { return }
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

    /// Follows a Command-drag that starts on a menu bar item. It counts as a
    /// drag of the item once MenuBarAgent shows the item in its drag window.
    /// Returns true for the events it handles.
    private func trackBarDrag(_ event: NSEvent, at point: CGPoint) -> Bool {
        switch event.type {
        case .leftMouseDown:
            barDrag = nil
            // Enclosure Bar's own reordering drags come from this process.
            let source = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID)
            guard event.modifierFlags.contains(.command), source != Int64(getpid()), barScreen(at: point) != nil,
                  !isBlankBar(at: point), !isOwnStatusButton(at: point) else { return false }
            let agent = NSRunningApplication.runningApplications(withBundleIdentifier: Inventory.agentID).first?.processIdentifier
            // MenuBarAgent can be slow to answer as the drag starts, so try a few times.
            let slot = Task.detached(priority: .userInitiated) { () -> String? in
                for _ in 0..<3 {
                    if let id = try? MenuBarOrder.slotID(at: point) { return id }
                    try? await Task.sleep(for: .milliseconds(30))
                }
                return nil
            }
            barDrag = (slot, AX.hitTest(point), agent, agent.map(MenuBarOrder.agentWindows) ?? [], point, false)
            return false
        case .leftMouseDragged:
            guard var drag = barDrag else { return false }
            if !drag.began {
                guard hypot(point.x - drag.start.x, point.y - drag.start.y) >= 4, let agent = drag.agent,
                      !MenuBarOrder.agentWindows(agent).subtracting(drag.windows).isEmpty else { return true }
                drag.began = true
                barDrag = drag
                onBarDrag(.began)
            }
            onBarDrag(.moved(point))
            return true
        case .leftMouseUp:
            guard let drag = barDrag else { return false }
            barDrag = nil
            guard drag.began else { drag.slot.cancel(); return false }
            onBarDrag(.ended(slot: drag.slot, item: drag.item, at: point))
            return true
        default:
            return false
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

    /// MenuBarAgent may deliver our status button's mouse-down globally and
    /// forward its mouse-up to AppKit.
    private func isOwnStatusButton(at point: CGPoint) -> Bool {
        guard let screen = barScreen(at: point), let primary = NSScreen.screens.first else { return false }
        let top = primary.frame.maxY - screen.frame.maxY
        let midY = top + max(screen.safeAreaInsets.top, NSStatusBar.system.thickness) / 2
        guard let hit = AX.hitTest(CGPoint(x: point.x, y: midY)), AX.pid(hit) == getpid() else { return false }
        return ["AXMenuBarItem", "AXButton"].contains(AX.role(hit))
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
