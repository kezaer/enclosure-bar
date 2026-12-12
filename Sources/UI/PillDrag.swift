import AppKit

/// Dragging an icon out of the pill or Settings. A copy of the icon
/// follows the pointer, and a marker shows where it will go while the pointer
/// is over a menu bar.
@MainActor
final class PillDrag {
    private let ghost: NSPanel
    private let marker: NSPanel
    private var layouts = [[BarSlot]]()
    private var loading: Task<Void, Never>?
    private var pointer = NSPoint.zero
    private var allowsBar = true

    init(icon: NSImage, initialSlots: [BarSlot] = [], allowedIDs: Set<String>? = nil) {
        if !initialSlots.isEmpty { layouts = [initialSlots.filter { allowedIDs?.contains($0.id) ?? true }] }
        let size = NSSize(width: max(18, min(icon.size.width, 60)) + 12, height: 26)
        ghost = Self.panel(NSRect(origin: .zero, size: size))
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .menu
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 7
        let image = NSImageView(frame: background.bounds.insetBy(dx: 6, dy: 4))
        image.image = icon
        image.imageScaling = .scaleProportionallyDown
        image.contentTintColor = icon.isTemplate ? .labelColor : nil
        background.addSubview(image)
        ghost.contentView = background
        ghost.alphaValue = 0.85

        marker = Self.makeMarker()

        loading = Task { [weak self] in
            let layouts = await Task.detached(priority: .userInitiated) { (try? MenuBarOrder.layouts()) ?? [] }.value
            guard let self, !Task.isCancelled, !layouts.isEmpty else { return }
            self.layouts = layouts.map { row in row.filter { allowedIDs?.contains($0.id) ?? true } }
            self.move(to: self.pointer, toBar: self.allowsBar)
        }
    }

    static func makeMarker() -> NSPanel {
        let marker = Self.panel(NSRect(x: 0, y: 0, width: 3, height: 18))
        let line = NSView(frame: marker.contentView!.bounds)
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        line.layer?.cornerRadius = 1.5
        line.autoresizingMask = [.width, .height]
        marker.contentView = line
        return marker
    }

    private static func panel(_ frame: NSRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        return panel
    }

    /// `point` is in screen coordinates, bottom-left origin. `toBar` false
    /// hides the menu bar marker, as when the pointer is back over the pill.
    func move(to point: NSPoint, toBar: Bool = true) {
        pointer = point
        allowsBar = toBar
        let size = ghost.frame.size
        // Below the pointer, so it doesn't cover the marker in the menu bar.
        ghost.setFrameOrigin(NSPoint(x: (point.x - size.width / 2).rounded(), y: (point.y - size.height - 14).rounded()))
        if !ghost.isVisible { ghost.orderFrontRegardless() }

        guard toBar, let target = Self.barPoint(for: point), let gap = destination(at: target) else {
            marker.orderOut(nil)
            return
        }
        let primary = NSScreen.screens.first?.frame.height ?? 0
        let height = max(14, gap.reference.height - 8)
        marker.setFrame(NSRect(x: (gap.x - 1.5).rounded(), y: (primary - gap.reference.midY - height / 2).rounded(),
                               width: 3, height: height), display: true)
        if !marker.isVisible { marker.orderFrontRegardless() }
    }

    struct Destination {
        let before: String?
        let x: CGFloat
        let reference: CGRect
    }

    /// Use the same neighbor for the insertion line and for the edit.
    func destination(at target: CGPoint) -> Destination? {
        for layout in layouts {
            if let gap = Self.destination(in: layout, at: target) { return gap }
        }
        return nil
    }

    static func destination(in slots: [BarSlot], at target: CGPoint) -> Destination? {
        let layout = row(in: slots, at: target)
        guard let last = layout.last else { return nil }
        let anchor = anchor(inRow: layout, at: target.x)
        let x: CGFloat
        if let anchor {
            let previous = layout.last { $0.rect.midX < anchor.rect.midX }
            x = previous.map { ($0.rect.maxX + anchor.rect.minX) / 2 } ?? anchor.rect.minX - 3
        } else {
            x = last.rect.maxX + 3
        }
        return Destination(before: anchor?.id, x: x, reference: (anchor ?? last).rect)
    }

    /// Closes the drag. Returns the drop point in menu bar coordinates (top-left
    /// origin), or nil if the pointer isn't over a menu bar.
    func finish(at point: NSPoint) -> CGPoint? {
        cancel()
        return Self.barPoint(for: point)
    }

    func cancel() {
        loading?.cancel()
        ghost.orderOut(nil)
        marker.orderOut(nil)
    }

    /// `point` in top-left coordinates when it's over a display's menu bar.
    static func barPoint(for point: NSPoint) -> CGPoint? {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) else { return nil }
        let thickness = max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY)
        // A little leeway below the bar, where the pointer usually ends up.
        guard screen.frame.maxY - point.y <= thickness + 6 else { return nil }
        let primary = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: point.x, y: primary - point.y)
    }

    private static func screen(containing rect: CGRect) -> NSScreen? {
        let primary = NSScreen.screens.first?.frame.height ?? 0
        let center = NSPoint(x: rect.midX, y: primary - rect.midY)
        return NSScreen.screens.first { NSMouseInRect(center, $0.frame, false) }
    }

    /// The item the dropped icon goes before: the first one right of the
    /// pointer on the same display, but never after Control Center or the clock.
    static func anchor(in slots: [BarSlot], at point: CGPoint) -> BarSlot? {
        anchor(inRow: row(in: slots, at: point), at: point.x)
    }

    private static func anchor(inRow row: [BarSlot], at x: CGFloat) -> BarSlot? {
        row.first { $0.rect.midX > x || SettingsItem.pinnedGroups.contains($0.id) }
    }

    private static func row(in slots: [BarSlot], at point: CGPoint) -> [BarSlot] {
        guard let display = screen(containing: CGRect(origin: point, size: .zero)) else { return [] }
        return slots
            .filter { abs($0.rect.midY - point.y) < 40 && screen(containing: $0.rect) == display }
            .sorted { $0.rect.midX < $1.rect.midX }
    }
}
