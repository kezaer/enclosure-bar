import AppKit
import ScreenCaptureKit

/// One menu bar window hosted by MenuBarAgent (one per display).
struct NativeBar {
    let frame: CGRect
    let groups: [String: LiveGroup]
    let placedCount: Int
}

/// Reads the status items that are currently in the menu bar.
enum Inventory {
    static let agentID = "com.apple.MenuBarAgent"

    /// MenuBarAgent hosts remote views. The PID of each child identifies the
    /// owning app, even when its icon has moved into the system overflow.
    static func bars(includeOwn: Bool) throws -> [NativeBar] {
        guard Permissions.accessibility else {
            throw BarError(AX.permissionHint)
        }
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: agentID).first else {
            throw BarError("The macOS menu bar is unavailable.")
        }
        let agentPID = agent.processIdentifier
        var bars = [NativeBar]()
        for window in AX.children(AXUIElementCreateApplication(agentPID), "AXWindows") {
            let frame = AX.frame(window)
            guard !frame.isEmpty, frame.height <= 80 else { continue }
            var placedCount = 0
            var groups = [String: LiveGroup]()
            for wrapper in AX.children(window) where AX.role(wrapper) == "AXGroup" {
                guard let e = remoteView(in: wrapper, agentPID: agentPID) else { continue }
                let pid = AX.pid(e)
                guard includeOwn || pid != getpid(),
                      let app = NSRunningApplication(processIdentifier: pid),
                      let owner = app.bundleIdentifier else { continue }
                let identifier = AX.string(e, "AXIdentifier")
                let isSystemItem = owner == agentID
                guard !isSystemItem || identifier.hasPrefix("com.apple.menuextra.") else { continue }

                let id = isSystemItem ? identifier : owner
                let description = AX.string(e, "AXDescription").components(separatedBy: .newlines)[0]
                let name = isSystemItem ? (description.isEmpty ? identifier : description) : app.localizedName ?? owner
                var group = groups[id] ?? LiveGroup(
                    record: Group(id: id, name: name, settingsNames: settingsNames(for: app, name: name, owner: owner), glyphs: []),
                    items: [])
                let itemID = uniqueID(identifier, among: group.items)
                let title = AX.string(e, "AXTitle")
                let label = !description.isEmpty ? description : (title.isEmpty ? name : title)
                group.items.append(Item(element: e, itemID: itemID, label: label))
                groups[id] = group
                if isPlaced(AX.frame(e), in: frame) { placedCount += 1 }
            }
            bars.append(NativeBar(frame: frame, groups: groups, placedCount: placedCount))
        }
        // Inactive displays can publish empty remote views. Prefer the most
        // complete bar and use the primary display as the tie-breaker.
        let primary = CGDisplayBounds(CGMainDisplayID())
        return bars.sorted { a, b in
            if a.placedCount != b.placedCount { return a.placedCount > b.placedCount }
            return primary.contains(a.frame) && !primary.contains(b.frame)
        }
    }

    /// The status item's remote view inside MenuBarAgent's wrapper groups.
    static func remoteView(in wrapper: AXUIElement, agentPID: pid_t) -> AXUIElement? {
        var element = AX.children(wrapper).first
        while let e = element, AX.pid(e) == agentPID, AX.role(e) == "AXGroup" {
            element = AX.children(e).first
        }
        return element
    }

    /// Whether an item is laid out in a menu bar window. MenuBarAgent can keep a
    /// stale copy of the bar whose app items are empty frames at the origin;
    /// those must not count, or the stale copy wins and loses every position.
    static func isPlaced(_ item: CGRect, in bar: CGRect) -> Bool {
        !item.isEmpty && bar.intersects(item)
    }

    /// The item's identifier, or its position when the identifier is missing or
    /// repeated. Many apps only provide a changing status description, so that
    /// never becomes part of the identity.
    private static func uniqueID(_ identifier: String, among items: [Item]) -> String {
        identifier.isEmpty || items.contains(where: { $0.itemID == identifier }) ? "#\(items.count)" : identifier
    }

    private static func settingsNames(for app: NSRunningApplication, name: String, owner: String) -> [String] {
        var names = [name, owner, app.bundleURL?.deletingPathExtension().lastPathComponent ?? name]
        if let url = app.bundleURL, let bundle = Bundle(url: url) {
            for key in ["CFBundleName", "CFBundleDisplayName"] {
                if let value = bundle.object(forInfoDictionaryKey: key) as? String { names.append(value) }
            }
        }
        return names
    }

    /// All live groups, merged across displays.
    static func read(includeOwn: Bool = false) throws -> [String: LiveGroup] {
        try bars(includeOwn: includeOwn).reduce(into: [:]) { result, bar in
            result.merge(bar.groups) { first, _ in first }
        }
    }

    /// The AppKit status items an app still owns, read from the app itself.
    static func nativeExtras(of app: NSRunningApplication) -> LiveGroup? {
        guard let id = app.bundleIdentifier, !id.hasPrefix("com.apple."), app.processIdentifier != getpid(),
              app.activationPolicy != .prohibited else { return nil }
        let owner = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(owner, 0.12)
        guard let bar = AX.element(owner, "AXExtrasMenuBar") else { return nil }
        let name = app.localizedName ?? id
        var group = LiveGroup(record: Group(id: id, name: name, settingsNames: settingsNames(for: app, name: name, owner: id), glyphs: []),
                              items: [])
        for e in AX.children(bar) where AX.role(e) == "AXMenuBarItem" {
            let identifier = AX.string(e, "AXIdentifier")
            let label = [AX.string(e, "AXDescription"), AX.string(e, "AXTitle")].first { !$0.isEmpty } ?? name
            group.items.append(Item(element: e, itemID: uniqueID(identifier, among: group.items), label: label))
        }
        return group.items.isEmpty ? nil : group
    }

    /// The menu bar inventory plus status items another organizer has concealed.
    static func settingsInventory() throws -> [String: LiveGroup] {
        var result = try read(includeOwn: true)
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, result[id] == nil, let extra = nativeExtras(of: app) else { continue }
            result[id] = extra
        }
        return result
    }

    /// An AppKit status menu often remains reachable in its owning app while its
    /// host view is hidden. Pressing it opens the native menu in place.
    static func nativeMenu(for group: Group, glyph: Glyph) -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: group.ownerID).first,
              let bar = AX.element(AXUIElementCreateApplication(app.processIdentifier), "AXExtrasMenuBar") else { return nil }
        let items = AX.children(bar)
        let item: AXUIElement?
        if items.count == 1 && group.glyphs.count == 1 {
            item = items[0]
        } else {
            item = items.filter { element in
                AX.string(element, "AXIdentifier") == glyph.itemID
                    || (!glyph.label.isEmpty && [AX.string(element, "AXDescription"), AX.string(element, "AXTitle")].contains(glyph.label))
            }.only
        }
        guard let item, AX.children(item).contains(where: { AX.role($0) == "AXMenu" }) else { return nil }
        return item
    }

    /// Clicks a newly inserted item once the menu bar has finished laying it out.
    /// Returns false when the item never settled under the pointer.
    @MainActor static func clickWhenPlaced(_ item: Item) async throws -> Bool {
        let pid = AX.pid(item.element)
        try await Task.sleep(for: .milliseconds(450))
        var previous = CGRect.zero
        // The host publishes an AX button before layout ends. Click only after
        // two identical frames and an independent hit test.
        for _ in 0..<16 {
            try await Task.sleep(for: .milliseconds(90))
            let rect = AX.frame(item.element)
            defer { previous = rect }
            guard !rect.isEmpty, rect == previous, AX.isButton(of: pid, centeredIn: rect),
                  let hit = AX.hitTest(CGPoint(x: rect.midX, y: rect.midY)) else { continue }
            let point = CGPoint(x: rect.midX, y: rect.midY)
            // Re-enter the status item so SwiftUI-based items register the hover.
            Mouse.move(to: CGPoint(x: point.x, y: rect.maxY + 20))
            try await Task.sleep(for: .milliseconds(50))
            Mouse.move(to: point)
            try await Task.sleep(for: .milliseconds(60))
            guard AX.frame(item.element) == rect, let finalHit = AX.hitTest(point), CFEqual(hit, finalHit) else { continue }
            Mouse.post(.leftMouseDown, at: point)
            try? await Task.sleep(for: .milliseconds(60))
            Mouse.post(.leftMouseUp, at: point)
            return true
        }
        return false
    }

    /// Captures the item's current appearance. Returns a glyph without a
    /// snapshot when screen capture is unavailable or the item is obscured.
    @MainActor static func snapshot(_ item: Item, afterPlacement: Bool = false) async -> Glyph {
        let fallback = Glyph(itemID: item.itemID, label: item.label, snapshot: nil, width: 0)
        guard Permissions.screenCapture else { return fallback }
        // The hit target moves ahead of the drawn icon during insertion, so
        // persistent previews wait for the animation to finish.
        if afterPlacement { try? await Task.sleep(for: .milliseconds(550)) }
        let rect = AX.frame(item.element)
        guard (4...420).contains(rect.width), (4...60).contains(rect.height) else { return fallback }
        // Overflowed items share coordinates with other controls. Never save an
        // unrelated app's icon as this item's preview.
        let pid = AX.pid(item.element)
        func isVisible() -> Bool {
            guard AX.isButton(of: pid, centeredIn: rect),
                  let hit = AX.hitTest(CGPoint(x: rect.midX, y: rect.midY)) else { return false }
            return AX.frame(hit).intersection(rect).width >= rect.width * 0.8
        }
        guard isVisible(), let image = try? await SCScreenshotManager.captureImage(in: rect),
              AX.frame(item.element) == rect, isVisible() else { return fallback }
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        return Glyph(itemID: item.itemID, label: item.label, snapshot: png, width: rect.width, settled: afterPlacement)
    }
}

/// Synthetic mouse events in Quartz coordinates.
enum Mouse {
    static func post(_ type: CGEventType, at point: CGPoint, flags: CGEventFlags? = nil) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
        if let flags {
            event.flags = flags
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        event.post(tap: .cghidEventTap)
    }

    static func move(to point: CGPoint) { post(.mouseMoved, at: point) }
}
