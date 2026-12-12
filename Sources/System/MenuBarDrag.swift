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

    private var pressed: (groupID: String, barBottom: CGFloat, showAt: CGFloat)?
    private var showingTarget = false

    mutating func press(_ groupID: String, at point: CGPoint, barBottom: CGFloat) {
        pressed = (groupID, barBottom, max(barBottom, point.y + 4))
        showingTarget = false
    }

    mutating func move(to point: CGPoint) -> Change? {
        guard let pressed else { return nil }
        if showingTarget {
            // Leave a few points between showing and closing so a shaky
            // pointer at the edge doesn't repeatedly open the panel.
            if point.y <= pressed.barBottom - 4 {
                showingTarget = false
                return .cancelled
            }
            return .moved(point)
        }
        // Reordering inside the bar belongs to macOS. Don't order a window
        // above MenuBarAgent, lay out the pill or update drop markers there.
        guard point.y >= pressed.showAt else { return nil }
        showingTarget = true
        return .began(point)
    }

    mutating func release(at point: CGPoint) -> Change? {
        defer { self = MenuBarDrag() }
        guard let pressed, showingTarget else { return nil }
        guard point.y >= pressed.barBottom else { return .cancelled }
        return .ended(groupID: pressed.groupID, at: point)
    }

    mutating func cancel() -> Change? {
        defer { self = MenuBarDrag() }
        return showingTarget ? .cancelled : nil
    }

    /// Hit-test the button's vertical center, even for presses at the top
    /// edge where AX can return a generic container. Never rescan the old x.
    static func source(at center: CGPoint) -> BarSlot? {
        guard let hit = AX.hitTest(center) else { return nil }
        let pid = AX.pid(hit)
        guard pid != getpid(), let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.1)
        let frame = AX.frame(hit)
        func slot(_ id: String) -> BarSlot {
            BarSlot(id: id, item: Item(element: hit, itemID: "", label: ""), rect: frame)
        }
        if owner == Inventory.agentID {
            let id = AX.string(hit, "AXIdentifier")
            return id.hasPrefix("com.apple.menuextra.") ? slot(id) : nil
        }

        // The front app's ordinary menus also report AXMenuBarItem. Only
        // buttons belonging to its extras bar are status items.
        guard AX.buttonRoles.contains(AX.role(hit)), let parent = AX.element(hit, "AXParent") else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let extras = AX.element(app, "AXExtrasMenuBar"), CFEqual(parent, extras) else { return nil }

        // Apps are hidden as a group, except for Kilobat's independent switches.
        guard owner == Kilobat.owner else { return slot(owner) }
        let description = AX.string(hit, "AXDescription")
        let label = description.isEmpty ? AX.string(hit, "AXTitle") : description
        guard let key = Kilobat.key(for: Item(element: hit, itemID: "", label: label)) else { return nil }
        return slot(Kilobat.id(for: key))
    }
}
