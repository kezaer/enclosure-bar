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
        if let current = read() { return current }
        guard let settingsApp = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw BarError("System Settings is unavailable.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = app == nil
        _ = try await NSWorkspace.shared.open([paneURL], withApplicationAt: settingsApp, configuration: config)
        // System Settings can be slow or busy (for example while the user grants a
        // permission in it): click its sidebar entry, then ask for the pane again.
        for attempt in 0..<48 {
            if let index = read() { return index }
            if attempt == 4 { openSidebarPane() }
            if attempt == 24 { _ = try? await NSWorkspace.shared.open([paneURL], withApplicationAt: settingsApp, configuration: config) }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw BarError("Couldn’t read the switches in System Settings → Menu Bar. Open that pane and try again.")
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
