import AppKit
import SwiftUI

struct PillEntry: Identifiable {
    let groupID: String
    let glyphIndex: Int
    let name: String
    let icon: NSImage
    let liveItem: LivePillItem?
    var id: String { "\(groupID)#\(glyphIndex)" }

    var liveSlotWidth: CGFloat? { liveItem == nil ? nil : 28 }

    @MainActor
    func visual(using liveIcons: [LivePillItem: LivePillIcon]) -> (image: NSImage, help: String) {
        if let liveItem, let live = liveIcons[liveItem], let image = LivePillImage.image(for: live.shape) {
            return (image, live.help)
        }
        return (icon, name)
    }
}

@MainActor
@Observable
final class PillModel {
    var entries = [PillEntry]()
    var liveIcons: [LivePillItem: LivePillIcon] = [:]
    var scrolls = false
    /// The entry being opened, drawn with a spinner.
    var opening: String?
    /// The entry being dragged toward the menu bar, drawn dimmed.
    var dragging: String?
    /// A menu bar item is being dragged over the pill.
    var receivingDrop = false
    /// The entry a dropped item goes before; nil for the end.
    var dropBefore: String?
    /// Each entry's frame in the hosting view, top-left origin, for right-clicks.
    @ObservationIgnored var frames = [String: CGRect]()

    func entry(at point: CGPoint) -> PillEntry? {
        entries.first { frames[$0.id]?.contains(point) == true }
    }
}

@MainActor
final class PillPanel {
    private let model = PillModel()
    private let panel: Panel
    private let host: NSHostingView<PillView>

    private var displayedGroups: [Group]?
    private var layoutArea: NSRect?
    private var press: (entry: PillEntry, start: NSPoint)?
    private var drag: PillDrag?
    private var liveIconsEnabled = false
    private lazy var liveIcons = PillLiveIcons { [weak model] in model?.liveIcons = $0 }
    private let drop: (PillEntry, CGPoint) -> Void
    private let reorder: (PillEntry, PillEntry?) -> Void

    var isVisible: Bool { panel.isVisible }

    /// Shown on a right-click in the pill outside its app icons.
    var menu: NSMenu? {
        get { panel.contextMenu }
        set { panel.contextMenu = newValue }
    }

    /// `drop` gets the entry and where it was dropped on a menu bar, top-left
    /// origin. `reorder` gets an entry dropped back in the pill and the entry
    /// it goes before, nil for the end.
    init(open: @escaping (PillEntry) -> Void, openMenu: @escaping (PillEntry) -> Void, openSettings: @escaping () -> Void,
         drop: @escaping (PillEntry, CGPoint) -> Void, reorder: @escaping (PillEntry, PillEntry?) -> Void) {
        self.drop = drop
        self.reorder = reorder
        panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        host = FirstClickHostingView(rootView: PillView(model: model, open: open, openSettings: openSettings))
        panel.contentView = host
        panel.onCancel = { [weak self] in self?.hide() }
        // A right-click on an app's icon opens that app's own context menu.
        panel.onSecondaryClick = { [model, host] event in
            var point = host.convert(event.locationInWindow, from: nil)
            if !host.isFlipped { point.y = host.bounds.height - point.y }
            guard let entry = model.entry(at: point) else { return false }
            if model.opening == nil { openMenu(entry) }
            return true
        }
        panel.onLeftMouse = { [weak self] event in self?.track(event) ?? event }
    }

    /// Follows a left-button press on an app's icon. Past a few points it
    /// becomes a drag to the menu bar, and the icon's button doesn't see the rest.
    private func track(_ event: NSEvent) -> NSEvent? {
        let mouse = NSEvent.mouseLocation
        switch event.type {
        case .leftMouseDown:
            drag = nil
            var point = host.convert(event.locationInWindow, from: nil)
            if !host.isFlipped { point.y = host.bounds.height - point.y }
            press = model.opening == nil ? model.entry(at: point).map { ($0, mouse) } : nil
            return event
        case .leftMouseDragged:
            guard let press else { return event }
            if drag == nil {
                guard hypot(mouse.x - press.start.x, mouse.y - press.start.y) >= 5 else { return event }
                drag = PillDrag(icon: press.entry.visual(using: model.liveIcons).image)
                model.dragging = press.entry.id
                updateLiveIcons()
            }
            let target = reorderTarget(for: press.entry, at: mouse)
            model.receivingDrop = target != nil
            model.dropBefore = target??.id
            drag?.move(to: mouse, toBar: !isOverPill(mouse))
            return nil
        case .leftMouseUp:
            defer {
                press = nil
                drag = nil
                if model.dragging != nil {
                    model.dragging = nil
                    updateLiveIcons()
                }
                model.receivingDrop = false
            }
            guard let entry = press?.entry, let drag else { return event }
            let overPill = isOverPill(mouse)
            let target = reorderTarget(for: entry, at: mouse)
            let point = drag.finish(at: mouse)
            if let target { reorder(entry, target) }
            else if !overPill, let point { drop(entry, point) }
            // Release the button away from it, so it doesn't open the app.
            return NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000),
                                      modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                                      windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
                                      clickCount: event.clickCount, pressure: 0) ?? event
        default:
            return event
        }
    }

    func update(groups: [Group]) {
        guard groups != displayedGroups else { return }
        displayedGroups = groups
        layoutArea = nil
        model.entries = groups.flatMap { group in
            let liveItem = LivePillItem(groupID: group.id, glyphCount: group.glyphs.count)
            return group.glyphs.indices.map { index in
                let glyph = group.glyphs[index]
                let label = glyph.label.components(separatedBy: .newlines)[0]
                let name = label.isEmpty || label == group.displayName ? group.displayName : "\(group.displayName) · \(label)"
                return PillEntry(groupID: group.id, glyphIndex: index, name: name,
                                 icon: IconRenderer.icon(for: group, glyph: glyph), liveItem: liveItem)
            }
        }
    }

    func layout(in area: NSRect) -> NSPanel {
        if layoutArea == area { return panel }
        layoutArea = area
        let maxWidth = area.width - 2 * UILayout.Pill.screenInset

        model.scrolls = false
        host.layoutSubtreeIfNeeded()
        var size = host.fittingSize
        if size.width > maxWidth {
            model.scrolls = true
            size.width = maxWidth
        }
        let frame = NSRect(x: (area.midX - size.width / 2).rounded(),
                           y: area.maxY - size.height + UILayout.Pill.shadowRoom - 6,
                           width: size.width, height: size.height)
        panel.setFrame(frame, display: true)
        return panel
    }

    /// `focus` false shows the pill without making it key, as a drop target
    /// during a menu bar drag: losing key closes the pill, which would drop
    /// the target mid-drag.
    func show(groups: [Group], on display: NSScreen? = nil, focus: Bool = true) {
        update(groups: groups)
        let mouse = NSEvent.mouseLocation
        guard let screen = display ?? NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let wasVisible = panel.isVisible
        let panel = layout(in: screen.visibleFrame)
        // MenuBarAgent owns the entire incoming gesture. The monitor only
        // observes it, so the panel must not steal the release or a button click.
        panel.ignoresMouseEvents = !focus
        liveIconsEnabled = focus
        defer { updateLiveIcons() }
        guard !wasVisible else { return }
        guard focus else { panel.orderFrontRegardless(); return }
        panel.makeKeyAndOrderFront(nil)
        // With Keyboard navigation on, AppKit focuses the first button and draws
        // its focus ring.
        panel.makeFirstResponder(nil)
    }

    func prepare(groups: [Group]) {
        guard !isVisible, !groups.isEmpty, let screen = NSScreen.main else { return }
        update(groups: groups)
        layout(in: screen.visibleFrame).displayIfNeeded()
    }

    func refresh(groups: [Group]) {
        if panel.isVisible { show(groups: groups, on: panel.screen, focus: liveIconsEnabled) }
    }

    private func updateLiveIcons() {
        guard panel.isVisible, liveIconsEnabled, model.opening == nil, model.dragging == nil else {
            liveIcons.pause()
            return
        }
        liveIcons.request(Set(model.entries.compactMap(\.liveItem)))
    }

    /// Where a menu bar item dragged to `point` (Quartz coordinates) would go:
    /// nil if it isn't over the pill, else the entry it goes before, if any.
    func dropPosition(at point: CGPoint) -> PillEntry?? {
        guard panel.isVisible, let primary = NSScreen.screens.first, let layoutArea else { return nil }
        let screenPoint = NSPoint(x: point.x, y: primary.frame.maxY - point.y)
        // The pill's hit slop extends two points into the menu bar. A release
        // there is still a native reorder, even directly above an entry.
        guard layoutArea.contains(screenPoint), isOverPill(screenPoint) else { return nil }
        var local = host.convert(panel.convertPoint(fromScreen: screenPoint), from: nil)
        if !host.isFlipped { local.y = host.bounds.height - local.y }
        return .some(model.entries.first { (model.frames[$0.id]?.midX ?? 0) > local.x })
    }

    private func isOverPill(_ mouse: NSPoint) -> Bool {
        let inset = UILayout.Pill.shadowRoom - 8
        return panel.isVisible && panel.frame.insetBy(dx: inset, dy: inset).contains(mouse)
    }

    /// Where an entry dragged within the pill would go: nil when the pointer
    /// isn't over the pill or the drop would leave the order as it is.
    private func reorderTarget(for entry: PillEntry, at mouse: NSPoint) -> PillEntry?? {
        guard let primary = NSScreen.screens.first,
              let position = dropPosition(at: CGPoint(x: mouse.x, y: primary.frame.maxY - mouse.y)) else { return nil }
        let entries = model.entries
        guard let last = entries.lastIndex(where: { $0.groupID == entry.groupID }) else { return nil }
        if let before = position {
            if before.groupID == entry.groupID { return nil }
            if entries.indices.contains(last + 1), entries[last + 1].id == before.id { return nil }
        } else if last == entries.count - 1 {
            return nil
        }
        return .some(position)
    }

    /// Highlights the pill while a menu bar item is dragged over it.
    func showDrop(at point: CGPoint?) {
        let position = point.flatMap(dropPosition(at:))
        model.receivingDrop = position != nil
        model.dropBefore = position??.id
    }

    func showOpening(_ entryID: String) {
        model.opening = entryID
        updateLiveIcons()
    }

    func hide() {
        liveIconsEnabled = false
        liveIcons.pause()
        model.opening = nil
        model.receivingDrop = false
        if let drag {
            _ = drag.finish(at: .zero)
            self.drag = nil
            press = nil
            model.dragging = nil
        }
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }

    private final class Panel: NSPanel {
        var onCancel: () -> Void = {}
        var contextMenu: NSMenu?
        /// Handles a right-click on an app icon; false leaves it to `contextMenu`.
        var onSecondaryClick: (NSEvent) -> Bool = { _ in false }
        /// Sees left-button events first; returns the event to deliver, if any.
        var onLeftMouse: (NSEvent) -> NSEvent? = { $0 }
        override var canBecomeKey: Bool { true }

        // NSHostingView ignores its menu property, and the buttons take
        // right-clicks themselves, so right-clicks are routed here.
        override func sendEvent(_ event: NSEvent) {
            let rightClick = event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            if !rightClick, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) {
                if let event = onLeftMouse(event) { super.sendEvent(event) }
                return
            }
            guard rightClick else { return super.sendEvent(event) }
            if onSecondaryClick(event) { return }
            guard let contextMenu, let view = contentView else { return }
            NSMenu.popUpContextMenu(contextMenu, with: event, for: view)
        }
        override func cancelOperation(_ sender: Any?) { onCancel() }
        override func resignKey() {
            super.resignKey()
            onCancel()
        }
    }
}

final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct PillView: View {
    let model: PillModel
    let open: (PillEntry) -> Void
    let openSettings: () -> Void

    var body: some View {
        SwiftUI.Group {
            if model.scrolls {
                ScrollView(.horizontal, showsIndicators: false) { content }
            } else {
                content
            }
        }
        .glassEffect(.regular, in: .capsule)
        .overlay {
            // Only for items coming from the menu bar, not for reordering.
            if model.receivingDrop && model.dragging == nil { Capsule().strokeBorder(Color.accentColor, lineWidth: 2) }
        }
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .padding(UILayout.Pill.shadowRoom)
    }

    private var content: some View {
        HStack(spacing: 2) {
            ForEach(model.entries) { entry in
                let visual = entry.visual(using: model.liveIcons)
                PillButton(help: visual.help) { open(entry) } label: {
                    MenuIcon(image: visual.image, maxWidth: entry.liveSlotWidth ?? 120)
                        .frame(width: entry.liveSlotWidth)
                        .opacity(model.opening == entry.id ? 0.25 : model.dragging == entry.id ? 0.35 : 1)
                        .overlay { if model.opening == entry.id { ProgressView().controlSize(.small) } }
                }
                .disabled(model.opening != nil)
                .overlay(alignment: .leading) {
                    if model.receivingDrop && model.dropBefore == entry.id { DropMarker().offset(x: -2) }
                }
                .overlay(alignment: .trailing) {
                    if model.receivingDrop && model.dropBefore == nil && entry.id == model.entries.last?.id { DropMarker().offset(x: 2) }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.frames[entry.id] = $0 }
            }
            Divider()
                .frame(height: 16)
                .padding(.horizontal, 5)
            PillButton(help: "Enclosure Bar Settings", action: openSettings) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .fixedSize()
    }
}

private struct DropMarker: View {
    var body: some View {
        Capsule().fill(Color.accentColor).frame(width: 3, height: 20)
    }
}

private struct PillButton<Label: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label
                .frame(minWidth: IconRenderer.maxHeight, minHeight: IconRenderer.maxHeight)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .contentShape(Capsule())
        }
        .buttonStyle(PillButtonStyle(hovering: hovering))
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct PillButtonStyle: ButtonStyle {
    let hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Capsule().fill(.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.09 : 0))
            }
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

struct MenuIcon: View {
    let image: NSImage
    var maxHeight: CGFloat = IconRenderer.maxHeight
    var maxWidth: CGFloat = 120

    var body: some View {
        let size = fitted
        Image(nsImage: image)
            .renderingMode(image.isTemplate ? .template : .original)
            .resizable()
            .interpolation(.high)
            .frame(width: size.width, height: size.height)
            .foregroundStyle(.primary)
            .clipShape(RoundedRectangle(cornerRadius: image.isTemplate ? 0 : 3))
    }

    private var fitted: CGSize {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return CGSize(width: maxHeight, height: maxHeight) }
        let scale = min(1, maxHeight / size.height, maxWidth / size.width)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
}
