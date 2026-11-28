import AppKit
import ScreenCaptureKit

struct BarError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}

func children(_ element: AXUIElement, _ key: String = "AXChildren") -> [AXUIElement] {
    attribute(element, key) as? [AXUIElement] ?? []
}

func string(_ element: AXUIElement, _ key: String) -> String {
    attribute(element, key) as? String ?? ""
}

func elementPID(_ element: AXUIElement) -> pid_t {
    var pid: pid_t = 0
    AXUIElementGetPid(element, &pid)
    return pid
}

func bounds(_ element: AXUIElement) -> CGRect {
    guard let value = attribute(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return .zero }
    var rect = CGRect.zero
    AXValueGetValue(value as! AXValue, .cgRect, &rect)
    return rect
}

struct Glyph: Codable {
    let itemID: String
    let label: String
    let snapshot: Data?
    let width: CGFloat
    var settled: Bool? = nil
    var needsCapture: Bool { snapshot == nil || settled != true }

    func usingImage(from image: Glyph) -> Glyph {
        Glyph(itemID: itemID, label: label, snapshot: image.snapshot, width: image.width, settled: image.settled)
    }
}

struct Group: Codable {
    let id: String
    let name: String
    let settingsNames: [String]
    var glyphs: [Glyph]
    var usesRuntimeVisibility: Bool? = nil

    var displayName: String {
        switch id {
        case "com.apple.campo": return "Spotlight"
        case "com.apple.TextInputMenuAgent": return "Input Menu"
        default: return name
        }
    }
}

struct Item {
    let element: AXUIElement
    let itemID: String
    let label: String
}

struct LiveGroup {
    var record: Group
    var items: [Item]
}

struct NativeBar {
    let frame: CGRect
    let groups: [String: LiveGroup]
    let placedCount: Int
}

enum Inventory {
    static let agentID = "com.apple.MenuBarAgent"

    // MenuBarAgent hosts remote views. AXUIElementGetPid on the child identifies
    // the actual app even when its icon has moved into the system overflow.
    static func bars(includeOwn: Bool) throws -> [NativeBar] {
        guard AXIsProcessTrusted() else {
            throw BarError("Enable Enclosure Bar in System Settings → Privacy & Security → Device Control and Data Access, then try again.")
        }
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: agentID).first else {
            throw BarError("The macOS menu bar is unavailable.")
        }
        let windows = children(AXUIElementCreateApplication(agent.processIdentifier), "AXWindows")
        var bars = [NativeBar]()
        for window in windows {
            let frame = bounds(window)
            guard !frame.isEmpty, frame.height <= 80 else { continue }
            var placedCount = 0
            var result = [String: LiveGroup]()
            for wrapper in children(window) where string(wrapper, "AXRole") == "AXGroup" {
                var element = children(wrapper).first
                while let e = element, elementPID(e) == agent.processIdentifier, string(e, "AXRole") == "AXGroup" {
                    element = children(e).first
                }
                guard let e = element else { continue }
                let pid = elementPID(e)
                guard (includeOwn || pid != getpid()), let app = NSRunningApplication(processIdentifier: pid),
                      let owner = app.bundleIdentifier else { continue }
                let identifier = string(e, "AXIdentifier")
                let isSystemItem = owner == agentID
                guard !isSystemItem || identifier.hasPrefix("com.apple.menuextra.") else { continue }
                let id = isSystemItem ? identifier : owner
                let description = string(e, "AXDescription").components(separatedBy: .newlines)[0]
                let name = isSystemItem ? (description.isEmpty ? identifier : description) : app.localizedName ?? owner
                var names = [name, owner, app.bundleURL?.deletingPathExtension().lastPathComponent ?? name]
                if let url = app.bundleURL, let bundle = Bundle(url: url) {
                    for key in ["CFBundleName", "CFBundleDisplayName"] {
                        if let value = bundle.object(forInfoDictionaryKey: key) as? String { names.append(value) }
                    }
                }
                var group = result[id] ?? LiveGroup(record: Group(id: id, name: name, settingsNames: names, glyphs: []), items: [])
                // Many apps provide only a changing status description. Keep it out of the identity.
                let ordinal = group.items.count
                let itemID = identifier.isEmpty || group.items.contains(where: { $0.itemID == identifier }) ? "#\(ordinal)" : identifier
                let label = description.isEmpty ? (string(e, "AXTitle").isEmpty ? name : string(e, "AXTitle")) : description
                group.items.append(Item(element: e, itemID: itemID, label: label))
                result[id] = group
                if frame.intersects(bounds(e)) { placedCount += 1 }
            }
            bars.append(NativeBar(frame: frame, groups: result, placedCount: placedCount))
        }
        // Inactive displays can publish empty remote views. Prefer a complete
        // bar and use the primary display as a stable tie-breaker.
        let primary = CGDisplayBounds(CGMainDisplayID())
        return bars.sorted { a, b in
            if a.placedCount != b.placedCount { return a.placedCount > b.placedCount }
            return primary.contains(a.frame) && !primary.contains(b.frame)
        }
    }

    static func read(includeOwn: Bool = false) throws -> [String: LiveGroup] {
        let bars = try bars(includeOwn: includeOwn)
        return bars.reduce(into: [:]) { result, bar in result.merge(bar.groups) { first, _ in first } }
    }

    static func nativeExtras(of app: NSRunningApplication) -> LiveGroup? {
        guard let id = app.bundleIdentifier, !id.hasPrefix("com.apple."), app.processIdentifier != getpid(),
              app.activationPolicy != .prohibited else { return nil }
        let owner = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(owner, 0.12)
        guard let bar = attribute(owner, "AXExtrasMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        let name = app.localizedName ?? id
        var result = LiveGroup(record: Group(id: id, name: name, settingsNames: [id, name, app.bundleURL?.deletingPathExtension().lastPathComponent ?? name], glyphs: []), items: [])
        for e in children(bar as! AXUIElement) where string(e, "AXRole") == "AXMenuBarItem" {
            let identifier = string(e, "AXIdentifier")
            let label = [string(e, "AXDescription"), string(e, "AXTitle")].first { !$0.isEmpty } ?? name
            let unique = !identifier.isEmpty && !result.items.contains { $0.itemID == identifier }
            result.items.append(Item(element: e, itemID: unique ? identifier : "#\(result.items.count)", label: label))
        }
        return result.items.isEmpty ? nil : result
    }

    static func pickerInventory() throws -> [String: LiveGroup] {
        var result = try read(includeOwn: true)
        // A second organizer may conceal a host view while its original AppKit
        // menu is still present in the owning process (including Ollama).
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, result[id] == nil, let extra = nativeExtras(of: app) else { continue }
            result[id] = extra
        }
        return result
    }

    // An AppKit status menu often remains accessible in its owning app while
    // its host view is hidden. AXPress on that menu extra opens the native menu.
    static func nativeMenu(for group: Group, glyph: Glyph) -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: group.ownerID).first,
              let bar = attribute(AXUIElementCreateApplication(app.processIdentifier), "AXExtrasMenuBar"),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        let items = children(bar as! AXUIElement)
        let item: AXUIElement?
        if items.count == 1 && group.glyphs.count == 1 {
            item = items[0]
        } else {
            let matches = items.filter { element in
                string(element, "AXIdentifier") == glyph.itemID
                    || (!glyph.label.isEmpty && [string(element, "AXDescription"), string(element, "AXTitle")].contains(glyph.label))
            }
            item = matches.count == 1 ? matches[0] : nil
        }
        guard let item, children(item).contains(where: { string($0, "AXRole") == "AXMenu" }) else { return nil }
        return item
    }

    @MainActor static func clickWhenPlaced(_ item: Item) async throws -> Bool {
        let system = AXUIElementCreateSystemWide()
        let pid = elementPID(item.element)
        try await Task.sleep(for: .milliseconds(450))
        var previous = CGRect.zero
        // The host publishes an AX button before the menu bar finishes laying it
        // out. Click only after two matching frames and an independent hit test.
        for _ in 0..<16 {
            try await Task.sleep(for: .milliseconds(90))
            let rect = bounds(item.element)
            defer { previous = rect }
            guard !rect.isEmpty, rect == previous else { continue }
            let point = CGPoint(x: rect.midX, y: rect.midY)
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
                  let hit, elementPID(hit) == pid else { continue }
            let hitRect = bounds(hit)
            guard abs(hitRect.midX - point.x) <= 2, abs(hitRect.midY - point.y) <= 2,
                  ["AXMenuBarItem", "AXButton", "AXMenuButton"].contains(string(hit, "AXRole")) else { continue }
            // Re-enter the newly created SwiftUI status item. Build each event
            // just before posting so the target receives monotonic timestamps.
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: point.x, y: rect.maxY + 20), mouseButton: .left)?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(50))
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(60))
            var finalHit: AXUIElement?
            guard bounds(item.element) == rect,
                  AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &finalHit) == .success,
                  let finalHit, CFEqual(hit, finalHit),
                  let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left) else { continue }
            down.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(60))
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            return true
        }
        return false
    }

    @MainActor static func snapshot(_ item: Item, afterPlacement: Bool = false) async -> Glyph {
        let fallback = Glyph(itemID: item.itemID, label: item.label, snapshot: nil, width: 0)
        guard CGPreflightScreenCaptureAccess() else { return fallback }
        // The AX hit target moves ahead of the drawn icon during insertion.
        // Persistent previews must wait for the menu bar animation to finish.
        if afterPlacement { try? await Task.sleep(for: .milliseconds(550)) }
        let r = bounds(item.element)
        guard r.width >= 4, r.width <= 420, r.height >= 4, r.height <= 60 else { return fallback }
        // Overflow items share coordinates with other controls. Never save an
        // unrelated app's icon (or desktop content) as the user's selection.
        var hit: AXUIElement?
        let system = AXUIElementCreateSystemWide()
        let x = Float(r.midX), y = Float(r.midY)
        func hitsItem() -> Bool {
            guard AXUIElementCopyElementAtPosition(system, x, y, &hit) == .success,
                  let hit, elementPID(hit) == elementPID(item.element),
                  ["AXMenuBarItem", "AXButton", "AXMenuButton"].contains(string(hit, "AXRole")) else { return false }
            let frame = bounds(hit)
            return abs(frame.midX - r.midX) <= 2 && abs(frame.midY - r.midY) <= 2 &&
                   frame.intersection(r).width >= r.width * 0.8
        }
        guard hitsItem(), let image = try? await SCScreenshotManager.captureImage(in: r),
              bounds(item.element) == r, hitsItem() else { return fallback }
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        return Glyph(itemID: item.itemID, label: item.label, snapshot: png, width: r.width, settled: afterPlacement)
    }
}

struct SettingIndex {
    let switches: [String: [AXUIElement]]

    func control(for group: Group) -> AXUIElement? {
        let systemKeys = ["com.apple.campo": "spotlight", "com.apple.TextInputMenuAgent": "textInput"]
        if group.id.hasPrefix("com.apple.menuextra.") || systemKeys[group.id] != nil {
            let suffix = systemKeys[group.id] ?? String(group.id.dropFirst("com.apple.menuextra.".count))
            return switches["controlcenter-\(suffix)-id".lowercased()]?.only
        }
        let matches = group.settingsNames.flatMap { switches[$0.lowercased()] ?? [] }
        return Array(Set(matches)).only
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}

enum MenuSettings {
    static let bundleID = "com.apple.systempreferences"

    private static func read() -> SettingIndex? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        // Find the menu bar pane by its stable control identifier, independent of language.
        func visit(_ e: AXUIElement, depth: Int) -> SettingIndex? {
            guard depth < 10 else { return nil }
            let nodes = children(e)
            if string(e, "AXRole") == "AXScrollArea" {
                guard nodes.contains(where: { group in
                    string(group, "AXRole") == "AXGroup" && children(group).contains { string($0, "AXIdentifier") == "autohide-menubar" }
                }) else { return nil }
                var switches = [String: [AXUIElement]]()
                for group in nodes where string(group, "AXRole") == "AXGroup" {
                    for box in children(group) where string(box, "AXRole") == "AXCheckBox" {
                        var key = string(box, "AXIdentifier")
                        if key.isEmpty, let label = attribute(box, "AXTitleUIElement"), CFGetTypeID(label) == AXUIElementGetTypeID() {
                            key = string(label as! AXUIElement, "AXValue")
                        }
                        if !key.isEmpty { switches[key.lowercased(), default: []].append(box) }
                    }
                }
                return SettingIndex(switches: switches)
            }
            for child in nodes.reversed() where ["AXGroup", "AXSplitGroup", "AXScrollArea"].contains(string(child, "AXRole")) {
                if let index = visit(child, depth: depth + 1) { return index }
            }
            return nil
        }
        for window in children(AXUIElementCreateApplication(app.processIdentifier), "AXWindows") {
            if let index = visit(window, depth: 0) { return index }
        }
        return nil
    }

    private static func openSidebarPane() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return }
        func button(in element: AXUIElement, depth: Int) -> AXUIElement? {
            guard depth < 12 else { return nil }
            if string(element, "AXIdentifier") == "com.apple.settings.controlCenter",
               string(element, "AXRole") == "AXButton" { return element }
            for child in children(element) {
                if let result = button(in: child, depth: depth + 1) { return result }
            }
            return nil
        }
        for window in children(AXUIElementCreateApplication(app.processIdentifier), "AXWindows") {
            if let pane = button(in: window, depth: 0) {
                AXUIElementPerformAction(pane, "AXPress" as CFString)
                return
            }
        }
    }

    @MainActor static func load() async throws -> SettingIndex {
        guard AXIsProcessTrusted() else { throw BarError("Enclosure Bar needs Accessibility access to change Menu Bar switches.") }
        if let current = read() { return current }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { throw BarError("System Settings is unavailable.") }
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: config)
        for attempt in 0..<24 {
            if let index = read() { return index }
            if attempt == 4 { openSidebarPane() }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw BarError("Couldn’t read the switches in System Settings → Menu Bar. Open that pane and try again.")
    }

    static func isOn(_ box: AXUIElement) throws -> Bool {
        guard let value = attribute(box, "AXValue") as? NSNumber else { throw BarError("A Menu Bar switch is no longer available. Try again.") }
        return value.boolValue
    }

    @MainActor static func set(_ box: AXUIElement, on: Bool) async throws {
        guard try isOn(box) != on else { return }
        guard AXUIElementPerformAction(box, "AXPress" as CFString) == .success else { throw BarError("System Settings could not change the Menu Bar switch.") }
        for _ in 0..<16 {
            if (try? isOn(box)) == on { return }
            try await Task.sleep(for: .milliseconds(80))
        }
        throw BarError("System Settings did not confirm the Menu Bar change.")
    }
}
