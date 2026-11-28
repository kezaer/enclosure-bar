import AppKit
import ServiceManagement

/// The picker and the pill share the same snapshot and fallback icons.
@MainActor
func menuIcon(for group: Group, glyph: Glyph? = nil) -> NSImage {
    if let glyph, let data = glyph.snapshot, let image = NSImage(data: data), image.size.width > 0 {
        let width = min(max(12, glyph.width), 144)
        let height = min(24, image.size.height * width / image.size.width)
        image.size = NSSize(width: width, height: height)
        return image
    }
    let symbols = [
        "com.apple.campo": "magnifyingglass", "com.apple.menuextra.spotlight": "magnifyingglass",
        "com.apple.menuextra.battery": "battery.75", "com.apple.menuextra.wifi": "wifi",
        "com.apple.menuextra.clock": "clock", "com.apple.menuextra.controlcenter": "switch.2",
        "com.apple.TextInputMenuAgent": "keyboard", "com.user.enclosure-bar": "rectangle.stack",
        Kilobat.owner + "/mainMenuVisible": "waveform.path.ecg",
        Kilobat.owner + "/wifiMenuVisible": "personalhotspot",
        Kilobat.owner + "/awakeMenuVisible": "cup.and.saucer"
    ]
    if let name = symbols[group.id], let symbol = NSImage(systemSymbolName: name, accessibilityDescription: group.displayName) {
        return symbol.withSymbolConfiguration(.init(pointSize: 17, weight: .medium)) ?? symbol
    }
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: group.ownerID) {
        let image = NSWorkspace.shared.icon(forFile: url.path)
        image.size = NSSize(width: 23, height: 23)
        return image
    }
    return NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: group.displayName)!
}

struct PickerItem {
    let id: String
    let group: String
    let name: String
    let icon: NSImage
    let unavailable: String?
    var pinned: Bool { ["com.apple.menuextra.controlcenter", "com.apple.menuextra.clock"].contains(group) }
}

struct PickerContents {
    let items: [PickerItem]
    let groups: [String: Group]
    let hiddenGroups: [String]
    let settings: SettingIndex
}

struct PickerChoice {
    let hidden: [String]
    let shown: [String]
    let moved: Set<String>
}

@MainActor
private final class IconButton: NSButton {
    var track: ((NSEvent, Bool) -> Void)?
    private var origin = CGPoint.zero
    private var dragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        origin = event.locationInWindow
        dragging = false
        highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        if hypot(point.x - origin.x, point.y - origin.y) >= 4 { dragging = true }
        if dragging { track?(event, false) }
    }

    override func mouseUp(with event: NSEvent) {
        highlight(false)
        if dragging { track?(event, true) }
        else if bounds.contains(convert(event.locationInWindow, from: nil)) { _ = sendAction(action, to: target) }
        dragging = false
    }
}

@MainActor
private final class IconTray: NSScrollView {
    let canvas = NSView()
    let marker = NSView()
    var buttons: [IconButton] = []

    init(frame: NSRect, title: String) {
        super.init(frame: frame)
        drawsBackground = false
        hasHorizontalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        documentView = canvas
        setAccessibilityLabel(title)
        marker.wantsLayer = true
        marker.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        marker.layer?.cornerRadius = 1.5
        marker.isHidden = true
        canvas.addSubview(marker)
    }

    required init?(coder: NSCoder) { fatalError() }

    func populate(_ items: [PickerItem], owner: ItemPicker) {
        canvas.subviews.filter { $0 !== marker }.forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        var x: CGFloat = 10
        for item in items {
            let button = IconButton(image: item.icon, target: owner, action: #selector(ItemPicker.toggleItem(_:)))
            button.identifier = .init(item.id)
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            button.bezelStyle = .regularSquare
            button.isBordered = false
            button.contentTintColor = .labelColor
            button.setAccessibilityLabel(item.name)
            button.setAccessibilityIdentifier(item.id)
            button.toolTip = [item.name, item.unavailable].compactMap { $0 }.joined(separator: " · ")
            button.isEnabled = !item.pinned
            button.alphaValue = item.pinned ? 0.55 : 1
            button.frame = NSRect(x: x, y: 8, width: max(34, min(144, item.icon.size.width) + 10), height: 38)
            button.track = { [weak owner] event, ended in owner?.track(item, point: event.locationInWindow, ended: ended) }
            canvas.addSubview(button)
            buttons.append(button)
            x = button.frame.maxX + 3
        }
        canvas.setFrameSize(NSSize(width: max(bounds.width, x + 7), height: 54))
        if items.isEmpty {
            let label = NSTextField(labelWithString: "Drop items here")
            label.textColor = .secondaryLabelColor
            label.sizeToFit()
            label.frame.origin = NSPoint(x: 16, y: (54 - label.frame.height) / 2)
            canvas.addSubview(label)
        }
    }
}

@MainActor
final class ItemPicker: NSObject, NSWindowDelegate {
    private var hidden = [String]()
    private var shown = [String]()
    private var items = [String: PickerItem]()
    private enum PickerEvent {
        case edit(Int, PickerChoice)
        case refreshPreviews
    }
    private let edits = AsyncStream<PickerEvent>.makeStream()
    private let previewStatus = NSTextField(labelWithString: "✓  Icon previews enabled")
    private lazy var previewButton = NSButton(title: "Enable icon previews…", target: self, action: #selector(requestPreviews))
    private let loginSwitch = NSSwitch()
    private lazy var approvalButton = NSButton(title: "Approve in Login Items…", target: self, action: #selector(openLoginItems))
    private var captureGranted: Bool?
    private var generation = 0
    private var pending = 0
    private var reloading = false
    private var closing = false
    private var window: NSWindow?
    private var trays = [IconTray]()
    private let hint = NSTextField(labelWithString: "")
    private var restingHint: String { pending == 0 ? "Click to switch rows. Drag to set the order." : "Updating menu bar…" }

    private func load(_ contents: PickerContents) {
        items = Dictionary(uniqueKeysWithValues: contents.items.map { ($0.id, $0) })
        hidden = contents.hiddenGroups.flatMap { group in contents.items.filter { $0.group == group }.map(\.id) }
        shown = contents.items.map(\.id).filter { !hidden.contains($0) }
        refresh()
    }

    func choose(_ contents: PickerContents, apply: (PickerChoice) async throws -> [String],
                reload: () async throws -> PickerContents) async throws {
        let width = min(780, (NSScreen.main?.visibleFrame.width ?? 820) - 48)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 336),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Enclosure Bar Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        guard let view = window.contentView else { return }
        for (index, title) in ["Shown items", "Hidden items"].enumerated() {
            let y = CGFloat(242 - index * 86)
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 14, weight: .semibold)
            label.frame = NSRect(x: 22, y: y + 60, width: 200, height: 20)
            view.addSubview(label)
            let tray = IconTray(frame: NSRect(x: 22, y: y, width: width - 44, height: 54), title: title)
            let background = NSBox(frame: tray.frame)
            background.boxType = .custom
            background.titlePosition = .noTitle
            background.fillColor = NSColor.systemBlue.withAlphaComponent(0.24)
            background.borderColor = NSColor.systemBlue.withAlphaComponent(0.5)
            background.borderWidth = 1
            background.cornerRadius = 14
            background.setAccessibilityElement(false)
            view.addSubview(background)
            trays.append(tray)
            view.addSubview(tray)
        }
        let separator = NSBox(frame: NSRect(x: 22, y: 138, width: width - 44, height: 1))
        separator.boxType = .separator
        view.addSubview(separator)

        previewStatus.textColor = .systemGreen
        previewStatus.setAccessibilityLabel("Icon previews enabled")
        previewButton.toolTip = "Allow Screen Recording to show the actual menu bar icons."
        previewButton.bezelStyle = .rounded
        let previews = NSStackView(views: [previewStatus, previewButton])
        previews.detachesHiddenViews = true
        previews.frame = NSRect(x: 22, y: 98, width: width - 44, height: 30)
        previews.distribution = .gravityAreas
        view.addSubview(previews)

        loginSwitch.controlSize = .small
        loginSwitch.setAccessibilityLabel("Launch at login")
        loginSwitch.target = self
        loginSwitch.action = #selector(toggleLogin)
        approvalButton.bezelStyle = .rounded
        let login = NSStackView(views: [loginSwitch, NSTextField(labelWithString: "Launch at login"), approvalButton])
        login.frame = NSRect(x: 22, y: 62, width: width - 44, height: 30)
        login.spacing = 8
        login.distribution = .gravityAreas
        view.addSubview(login)
        refreshSettings()

        hint.frame = NSRect(x: 22, y: 12, width: width - 128, height: 34)
        hint.maximumNumberOfLines = 2
        hint.lineBreakMode = .byWordWrapping
        hint.textColor = .secondaryLabelColor
        view.addSubview(hint)
        let done = NSButton(title: "Done", target: self, action: #selector(finish))
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"
        done.frame = NSRect(x: width - 98, y: 17, width: 80, height: 32)
        view.addSubview(done)
        hint.stringValue = restingHint
        load(contents)
        window.center()
        bringForward()
        defer { window.orderOut(nil); self.window = nil }

        // Keep AppKit's main run loop free. Consume drops in order even if the
        // user closes settings while macOS is still processing the last one.
        for await event in edits.stream {
            if case .refreshPreviews = event {
                guard !closing else { continue }
                do {
                    let updated = try await reload()
                    for item in updated.items where items[item.id] != nil { items[item.id] = item }
                    refresh()
                } catch { hint.stringValue = error.localizedDescription }
                continue
            }
            guard case let .edit(version, choice) = event, version == generation else { continue }
            do {
                let nativeOrder = try await apply(choice)
                pending -= 1
                if pending == 0 {
                    let rank = Dictionary(nativeOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
                    let actual = shown.sorted { rank[$0, default: .max] < rank[$1, default: .max] }
                    if actual != shown { shown = actual; refresh() }
                }
                hint.stringValue = restingHint
            } catch {
                if closing { throw error }
                generation += 1
                pending = 0
                reloading = true
                load(try await reload())
                reloading = false
                if closing { throw error }
                hint.stringValue = error.localizedDescription
                hint.toolTip = error.localizedDescription
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshSettings() }

    private func refreshSettings() {
        let granted = CGPreflightScreenCaptureAccess()
        previewButton.isHidden = granted
        previewStatus.isHidden = !granted
        if let previous = captureGranted, previous != granted { edits.continuation.yield(.refreshPreviews) }
        captureGranted = granted
        let login = SMAppService.mainApp.status
        loginSwitch.state = login == .enabled ? .on : .off
        approvalButton.isHidden = login != .requiresApproval
    }

    @objc private func requestPreviews() {
        if !CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
        refreshSettings()
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if loginSwitch.state == .on {
                if service.status == .requiresApproval { openLoginItems() }
                else if service.status != .enabled { try service.register() }
            } else if service.status != .notRegistered {
                try service.unregister()
            }
        } catch {
            if service.status != .requiresApproval { hint.stringValue = error.localizedDescription }
        }
        refreshSettings()
    }

    @objc private func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    func bringForward() {
        guard !closing else { return }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func refresh() {
        for (tray, ids) in zip(trays, [shown, hidden]) {
            tray.populate(ids.compactMap { items[$0] }, owner: self)
        }
    }

    @objc fileprivate func toggleItem(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let item = items[id] else { return }
        let toHidden = shown.contains(id)
        move(item, toHidden: toHidden, before: toHidden ? nil : shown.first { items[$0]?.pinned == true }, placeOnBar: false)
    }

    fileprivate func track(_ item: PickerItem, point: CGPoint, ended: Bool) {
        trays.forEach { $0.marker.isHidden = true }
        hint.stringValue = ended ? restingHint : item.name
        guard let row = trays.firstIndex(where: { $0.bounds.contains($0.convert(point, from: nil)) }) else { return }
        let tray = trays[row]
        if !ended {
            let local = tray.convert(point, from: nil)
            let delta: CGFloat = local.x < 24 ? -12 : (local.x > tray.bounds.width - 24 ? 12 : 0)
            if delta != 0 {
                let visible = tray.documentVisibleRect
                tray.canvas.scroll(NSPoint(x: max(0, min(tray.canvas.bounds.width - visible.width, visible.minX + delta)), y: 0))
            }
        }
        let x = tray.canvas.convert(point, from: nil).x
        let ids = row == 1 ? hidden : shown
        let crossing = hidden.contains(item.id) != (row == 1)
        if crossing && item.unavailable != nil { return }
        let peers = tray.buttons.filter { button in
            guard let id = button.identifier?.rawValue else { return false }
            return crossing ? items[id]?.group != item.group : id != item.id
        }
        let before = peers.first { $0.frame.midX > x || (row == 0 && items[$0.identifier!.rawValue]?.pinned == true) }
        if ended {
            move(item, toHidden: row == 1, before: before?.identifier?.rawValue, placeOnBar: true)
        } else {
            let edge = before?.frame.minX ?? tray.buttons.last?.frame.maxX ?? 12
            tray.marker.frame = NSRect(x: edge - 2, y: 10, width: 3, height: 34)
            tray.marker.isHidden = false
            if ids.isEmpty { tray.canvas.addSubview(tray.marker, positioned: .above, relativeTo: nil) }
        }
    }

    private func move(_ item: PickerItem, toHidden: Bool, before anchor: String?, placeOnBar: Bool) {
        guard !closing, !reloading else { return }
        let previousShown = shown
        let previousHidden = hidden
        let crossing = hidden.contains(item.id) != toHidden
        guard !crossing || item.unavailable == nil else { hint.stringValue = item.unavailable ?? restingHint; return }
        let source = hidden.contains(item.id) ? hidden : shown
        let affected = crossing ? source.filter { items[$0]?.group == item.group } : [item.id]
        shown.removeAll(where: affected.contains)
        hidden.removeAll(where: affected.contains)
        var target = toHidden ? hidden : shown
        target.insert(contentsOf: affected, at: anchor.flatMap { target.firstIndex(of: $0) } ?? target.count)
        if toHidden { hidden = target } else { shown = target }
        guard shown != previousShown || hidden != previousHidden else { return }
        let choice = PickerChoice(hidden: hidden.compactMap { items[$0]?.group }, shown: shown,
                                  moved: toHidden || !placeOnBar ? [] : Set(affected))
        hint.toolTip = nil
        pending += 1
        refresh()
        hint.stringValue = restingHint
        edits.continuation.yield(.edit(generation, choice))
    }

    @objc func finish() {
        guard !closing else { return }
        closing = true
        window?.orderOut(nil)
        edits.continuation.finish()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { finish(); return false }
}
