import AppKit

/// The group being hidden is fixed at mouse-down. A sideways drag can put
/// another app under that coordinate before the first drag event arrives.
struct MenuBarDrag {
    enum Change: Equatable {
        case began(CGPoint)
        case moved(CGPoint)
        case ended(groupID: String, at: CGPoint)
        case cancelled
    }

    private var pressed: (groupID: String, start: CGPoint)?
    private var dragging = false

    mutating func press(_ groupID: String, at point: CGPoint) {
        pressed = (groupID, point)
        dragging = false
    }

    mutating func move(to point: CGPoint) -> Change? {
        guard let pressed else { return nil }
        if dragging { return .moved(point) }
        guard hypot(point.x - pressed.start.x, point.y - pressed.start.y) >= 4 else { return nil }
        dragging = true
        return .began(point)
    }

    mutating func release(at point: CGPoint) -> Change? {
        defer { pressed = nil; dragging = false }
        guard let pressed, dragging else { return nil }
        return .ended(groupID: pressed.groupID, at: point)
    }

    mutating func cancel() -> Change? {
        defer { pressed = nil; dragging = false }
        return dragging ? .cancelled : nil
    }

    /// Hit-test the button's vertical center, even for presses at the top
    /// edge where AX can return a generic container. Never rescan the old x.
    static func source(at center: CGPoint) -> String? {
        guard let hit = AX.hitTest(center) else { return nil }
        let pid = AX.pid(hit)
        guard pid != getpid(), let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.1)
        if owner == Inventory.agentID {
            let id = AX.string(hit, "AXIdentifier")
            return id.hasPrefix("com.apple.menuextra.") ? id : nil
        }

        // The front app's ordinary menus also report AXMenuBarItem. Only
        // buttons belonging to its extras bar are status items.
        guard AX.buttonRoles.contains(AX.role(hit)), let parent = AX.element(hit, "AXParent") else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let extras = AX.element(app, "AXExtrasMenuBar"), CFEqual(parent, extras) else { return nil }

        // Apps are hidden as a group, except for Kilobat's independent switches.
        guard owner == Kilobat.owner else { return owner }
        let description = AX.string(hit, "AXDescription")
        let label = description.isEmpty ? AX.string(hit, "AXTitle") : description
        return Kilobat.key(for: Item(element: hit, itemID: "", label: label)).map(Kilobat.id(for:))
    }
}
