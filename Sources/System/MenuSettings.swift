import AppKit

struct SettingIndex {
    let switches: [String: [AXUIElement]]
    var isRead = true

    /// System Settings wasn't read: no item needed a switch, or it was unavailable.
    static let unread = SettingIndex(switches: [:], isRead: false)

    private static let systemKeys = ["com.apple.campo": "spotlight", "com.apple.TextInputMenuAgent": "textInput"]

    func control(for group: Group) -> AXUIElement? {
        if group.isSystemExtra || Self.systemKeys[group.id] != nil {
            let suffix = Self.systemKeys[group.id] ?? String(group.id.dropFirst("com.apple.menuextra.".count))
            return switches["controlcenter-\(suffix)-id".lowercased()]?.only
        }
        let matches = group.settingsNames.flatMap { switches[$0.lowercased()] ?? [] }
        return Array(Set(matches)).only
    }
}

enum MenuSettings {
    private static let bundleID = "com.apple.systempreferences"
    private static let paneURL = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!

    private static var app: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    private static var windows: [AXUIElement] {
        guard let app else { return [] }
        return AX.children(AXUIElementCreateApplication(app.processIdentifier), "AXWindows")
    }

    private static func read() -> SettingIndex? {
        func visit(_ element: AXUIElement, depth: Int) -> SettingIndex? {
            guard depth < 10 else { return nil }
            let nodes = AX.children(element)
            if AX.role(element) == "AXScrollArea" {
                let groups = nodes.filter { AX.role($0) == "AXGroup" }
                guard groups.contains(where: { AX.children($0).contains { AX.string($0, "AXIdentifier") == "autohide-menubar" } }) else { return nil }
                var switches = [String: [AXUIElement]]()
                for group in groups {
                    for box in AX.children(group) where AX.role(box) == "AXCheckBox" {
                        var key = AX.string(box, "AXIdentifier")
                        if key.isEmpty, let label = AX.element(box, "AXTitleUIElement") { key = AX.string(label, "AXValue") }
                        if !key.isEmpty { switches[key.lowercased(), default: []].append(box) }
                    }
                }
                return SettingIndex(switches: switches)
            }
            for child in nodes.reversed() where ["AXGroup", "AXSplitGroup", "AXScrollArea"].contains(AX.role(child)) {
                if let index = visit(child, depth: depth + 1) { return index }
            }
            return nil
        }
        return windows.lazy.compactMap { visit($0, depth: 0) }.first
    }

    /// What System Settings showed when the Menu Bar pane couldn't be found,
    /// for Copy Diagnostics: its windows and the outline of their contents.
    private static func describe() -> String {
        guard let app else { return "System Settings is not running." }
        var windows: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier), "AXWindows" as CFString, &windows)
        let list = windows as? [AXUIElement] ?? []
        var lines = ["System Settings pid \(app.processIdentifier), hidden \(app.isHidden), AXWindows \(result.rawValue), \(list.count) window(s)"]
        var budget = 80
        func outline(_ element: AXUIElement, depth: Int) {
            guard depth < 10, budget > 0 else { return }
            budget -= 1
            let id = AX.string(element, "AXIdentifier"), title = AX.string(element, "AXTitle")
            let kids = AX.children(element)
            lines.append(String(repeating: " ", count: depth * 2) + "\(AX.role(element))" + (id.isEmpty ? "" : " id=\(id)")
                + (title.isEmpty ? "" : " “\(title.prefix(40))”") + " (\(kids.count))")
            // The sidebar lists every pane (and the account's name); the pane's
            // switches and text are its contents. Their containers are enough.
            guard AX.role(element) != "AXOutline" else { return }
            for child in kids where !["AXCheckBox", "AXStaticText", "AXImage"].contains(AX.role(child)) {
                outline(child, depth: depth + 1)
            }
        }
        for window in list {
            lines.append("window “\(AX.string(window, "AXTitle"))” minimized \(AX.attribute(window, "AXMinimized") as? Bool ?? false) frame \(AX.frame(window))")
            outline(window, depth: 1)
        }
        return lines.joined(separator: "\n  ")
    }

    private static func openSidebarPane() {
        func button(in element: AXUIElement, depth: Int) -> AXUIElement? {
            guard depth < 12 else { return nil }
            if AX.string(element, "AXIdentifier") == "com.apple.settings.controlCenter", AX.role(element) == "AXButton" { return element }
            return AX.children(element).lazy.compactMap { button(in: $0, depth: depth + 1) }.first
        }
        if let pane = windows.lazy.compactMap({ button(in: $0, depth: 0) }).first { AX.press(pane) }
    }

    @MainActor static func load() async throws -> SettingIndex {
        guard Permissions.accessibility else { throw BarError(AX.permissionHint) }
        if let current = await Task.detached(priority: .userInitiated, operation: { read() }).value { return current }
        guard let settingsApp = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw BarError("System Settings is unavailable.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = app == nil
        _ = try await NSWorkspace.shared.open([paneURL], withApplicationAt: settingsApp, configuration: config)
        // System Settings can be slow or busy (for example while the user grants a
        // permission in it, or on a new Mac still indexing): click its sidebar
        // entry, then ask for the pane again. Gives up after about 15 seconds.
        for attempt in 0..<100 {
            if let index = await Task.detached(priority: .userInitiated, operation: { read() }).value { return index }
            if attempt == 4 || attempt == 50 { await Task.detached { openSidebarPane() }.value }
            if attempt == 24 || attempt == 70 { _ = try? await NSWorkspace.shared.open([paneURL], withApplicationAt: settingsApp, configuration: config) }
            // After a macOS update System Settings can keep running with no
            // window at all, and asking it for the pane again does nothing.
            if attempt == 40, let stuck = app, windows.isEmpty {
                Diagnostics.log("System Settings has no window; restarting it")
                await restart(stuck)
                _ = try? await NSWorkspace.shared.open([paneURL], withApplicationAt: settingsApp, configuration: config)
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        let detail = await Task.detached { describe() }.value
        Diagnostics.log("Menu Bar pane not found. \(detail)")
        throw BarError("Couldn’t read the switches in System Settings → Menu Bar. Open that pane and try again.")
    }

    @MainActor private static func restart(_ app: NSRunningApplication) async {
        app.terminate()
        for attempt in 0..<20 where !app.isTerminated {
            if attempt == 10 { app.forceTerminate() }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    static func isOn(_ box: AXUIElement) throws -> Bool {
        guard let value = AX.attribute(box, "AXValue") as? NSNumber else {
            throw BarError("A Menu Bar switch is no longer available. Try again.")
        }
        return value.boolValue
    }

    @MainActor static func set(_ box: AXUIElement, on: Bool) async throws {
        guard try isOn(box) != on else { return }
        // A busy System Settings, such as right after it opens, answers after the
        // messaging timeout: the press still lands, so wait for the switch to move.
        let result = AX.press(box)
        guard result == .success || result == .cannotComplete else {
            Diagnostics.log("Menu Bar switch press failed: AXError \(result.rawValue)")
            throw BarError("System Settings could not change the Menu Bar switch.")
        }
        for _ in 0..<40 {
            if (try? isOn(box)) == on { return }
            try await Task.sleep(for: .milliseconds(80))
        }
        Diagnostics.log("Menu Bar switch did not move after press (AXError \(result.rawValue))")
        throw BarError("System Settings did not confirm the Menu Bar change.")
    }
}
