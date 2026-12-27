import AppKit

struct SettingIndex {
    let switches: [String: [AXUIElement]]
    /// The "Always Show / Show When Active" menus beside some of macOS's
    /// switches (Sound, Focus, Display, Now Playing…), by the switch's key.
    var modes: [String: AXUIElement] = [:]
    var isRead = true

    /// System Settings wasn't read: no item needed a switch, or it was unavailable.
    static let unread = SettingIndex(switches: [:], isRead: false)

    private static let systemKeys = ["com.apple.campo": "spotlight", "com.apple.TextInputMenuAgent": "textInput"]

    fileprivate static func systemKey(for group: Group) -> String? {
        guard group.isSystemExtra || systemKeys[group.id] != nil else { return nil }
        let suffix = systemKeys[group.id] ?? String(group.id.dropFirst("com.apple.menuextra.".count))
        return "controlcenter-\(suffix)-id".lowercased()
    }

    func control(for group: Group) -> AXUIElement? {
        if let key = Self.systemKey(for: group) { return switches[key]?.only }
        let matches = group.settingsNames.flatMap { switches[$0.lowercased()] ?? [] }
        return Array(Set(matches)).only
    }

    /// The item's "Show When Active" menu, if its switch has one.
    func mode(for group: Group) -> AXUIElement? {
        Self.systemKey(for: group).flatMap { modes[$0] }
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

    /// A lazy compactMap followed by first can run the successful lookup
    /// twice and force-unwrap the second result. A live pane can disappear
    /// between those reads. Keep the first result as soon as we get it.
    static func firstMatch<Value>(in elements: [AXUIElement], _ lookup: (AXUIElement) -> Value?) -> Value? {
        for element in elements {
            if let match = lookup(element) { return match }
        }
        return nil
    }

    private static func read() -> SettingIndex? {
        func visit(_ element: AXUIElement, depth: Int) -> SettingIndex? {
            guard depth < 10 else { return nil }
            let nodes = AX.children(element)
            if AX.role(element) == "AXScrollArea" {
                let groups = nodes.filter { AX.role($0) == "AXGroup" }
                var foundPane = false
                var switches = [String: [AXUIElement]]()
                var modes = [String: AXUIElement]()
                for group in groups {
                    for child in AX.children(group) {
                        let values = AX.attributes(child, ["AXRole", "AXIdentifier"])
                        let role = values["AXRole"] as? String
                        var key = (values["AXIdentifier"] as? String ?? "").lowercased()
                        if key == "autohide-menubar" { foundPane = true }
                        if role == "AXPopUpButton", key.hasPrefix("controlcenter-") {
                            modes[key] = child
                        } else if role == "AXCheckBox" {
                            if key.isEmpty, let label = AX.element(child, "AXTitleUIElement") {
                                key = AX.string(label, "AXValue").lowercased()
                            }
                            if !key.isEmpty { switches[key, default: []].append(child) }
                        }
                    }
                }
                guard foundPane else { return nil }
                return SettingIndex(switches: switches, modes: modes)
            }
            for child in nodes.reversed() where ["AXGroup", "AXSplitGroup", "AXScrollArea"].contains(AX.role(child)) {
                if let index = visit(child, depth: depth + 1) { return index }
            }
            return nil
        }
        return firstMatch(in: windows) { visit($0, depth: 0) }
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
            return firstMatch(in: AX.children(element)) { button(in: $0, depth: depth + 1) }
        }
        if let pane = firstMatch(in: windows, { button(in: $0, depth: 0) }) { AX.press(pane) }
    }

    @MainActor private static var lastIndex: SettingIndex?
    @MainActor private static var warming: Task<Void, Never>?

    /// Opening a hidden pane can overlap the time spent choosing an item.
    /// Leave an already running Settings app on the user's chosen pane.
    @MainActor static func prepare() {
        guard warming == nil, Permissions.accessibility else { return }
        let needsLaunch = app == nil
        guard needsLaunch || lastIndex == nil else { return }
        warming = Task {
            defer { warming = nil }
            if needsLaunch, app == nil, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                config.hides = true
                _ = try? await NSWorkspace.shared.open([paneURL], withApplicationAt: url, configuration: config)
            }
            lastIndex = await Task.detached(priority: .utility) { read() }.value
        }
    }

    @MainActor static func load(for groups: [Group] = []) async throws -> SettingIndex {
        if let warming { await warming.value }
        if !groups.isEmpty, let lastIndex, let pid = app?.processIdentifier {
            let valid = await Task.detached(priority: .userInitiated) {
                groups.allSatisfy { group in
                    guard let key = SettingIndex.systemKey(for: group), let box = lastIndex.control(for: group),
                          AX.pid(box) == pid else { return false }
                    let fields = AX.attributes(box, ["AXRole", "AXIdentifier", "AXValue"])
                    guard fields["AXRole"] as? String == "AXCheckBox",
                          (fields["AXIdentifier"] as? String)?.lowercased() == key,
                          fields["AXValue"] is NSNumber else { return false }
                    guard let popup = lastIndex.mode(for: group) else { return true }
                    return AX.string(popup, "AXIdentifier").lowercased() == key && AX.role(popup) == "AXPopUpButton"
                }
            }.value
            if valid { return lastIndex }
        }
        busy()
        defer { scheduleReturn() }
        let index = try await settledIndex(for: groups, initial: readPane)
        lastIndex = index
        return index
    }

    /// The auto-hide control can appear before the native switches. Wait
    /// briefly for requested rows, without pressing anything or navigating
    /// away from a pane the user switched to while we were waiting.
    @MainActor static func settledIndex(for groups: [Group], initial: () async throws -> SettingIndex,
                                       refresh: () async throws -> SettingIndex? = {
        try await Task.sleep(for: .milliseconds(250))
        return await Task.detached(priority: .userInitiated) { read() }.value
    }) async throws -> SettingIndex {
        var index = try await initial()
        let requested = groups.filter { SettingIndex.systemKey(for: $0) != nil }
        for _ in 0..<8 {
            if requested.allSatisfy({ index.control(for: $0) != nil }) { break }
            if let current = try await refresh() { index = current }
        }
        return index
    }

    /// The pane the user had open before Enclosure Bar switched System
    /// Settings to Menu Bar, to go back to once it's done.
    @MainActor private static var returnTitle: String?

    /// The title of the System Settings window the user can see, if any.
    @MainActor private static func visibleWindowTitle() async -> String? {
        guard let app, !app.isHidden else { return nil }
        let pid = app.processIdentifier
        return await Task.detached {
            let root = AXUIElementCreateApplication(pid)
            guard let list = AX.attribute(root, "AXWindows") as? [AXUIElement] else { return "" }
            return list.first { AX.attribute($0, "AXMinimized") as? Bool != true }.map { AX.string($0, "AXTitle") }
        }.value
    }

    /// Showing System Settings while Enclosure Bar reads the pane means the
    /// user brought it forward meanwhile: leave it to them.
    @MainActor private static func checkForVisibleWindow() async throws {
        guard returnTitle == nil, await visibleWindowTitle() != nil else { return }
        throw BarError("Open Menu Bar in System Settings to let Enclosure Bar read its switches.")
    }

    /// True while a shown item needs its switch turned off again later.
    @MainActor static var holdsPane = false
    @MainActor private static var returnTask: Task<Void, Never>?

    /// Goes back to the user's pane two seconds after Enclosure Bar last used
    /// Menu Bar, unless an item shown for its menu still needs the pane.
    @MainActor static func scheduleReturn() {
        returnTask?.cancel()
        guard returnTitle != nil else { return }
        returnTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, !holdsPane else { return }
            await returnToPreviousPane()
        }
    }

    @MainActor private static func busy() { returnTask?.cancel() }

    /// Goes back right away, for quitting.
    @MainActor static func returnNow() async {
        returnTask?.cancel()
        await returnToPreviousPane()
    }

    /// Goes back to the pane the user had open, once Enclosure Bar no longer
    /// needs Menu Bar. Leaves System Settings alone if the user moved on.
    @MainActor private static func returnToPreviousPane() async {
        guard let title = returnTitle else { return }
        returnTitle = nil
        lastIndex = nil
        guard let pid = app?.processIdentifier else { return }
        let back = await Task.detached { () -> String? in
            let root = AXUIElementCreateApplication(pid)
            guard let window = (AX.attribute(root, "AXWindows") as? [AXUIElement])?.first,
                  read() != nil, AX.string(window, "AXTitle") != title else { return nil }
            func button(in element: AXUIElement, depth: Int) -> AXUIElement? {
                if AX.role(element) == "AXButton", AX.string(element, "AXIdentifier") == "chevron.backward" { return element }
                guard depth < 6 else { return nil }
                for child in AX.attribute(element, "AXChildren") as? [AXUIElement] ?? [] {
                    if let found = button(in: child, depth: depth + 1) { return found }
                }
                return nil
            }
            guard let go = button(in: window, depth: 0) else { return "no Go Back button" }
            AXUIElementPerformAction(go, kAXPressAction as CFString)
            return "went back to \(title)"
        }.value
        if let back { Diagnostics.log("System Settings: \(back)") }
    }

    @MainActor private static func readPane() async throws -> SettingIndex {
        guard Permissions.accessibility else { throw BarError(AX.permissionHint) }
        if let current = await Task.detached(priority: .userInitiated, operation: { read() }).value { return current }
        guard let settingsApp = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw BarError("System Settings is unavailable.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = app?.isHidden ?? true
        // The user's open pane comes back once the switch is set again.
        if returnTitle == nil, let title = await visibleWindowTitle() { returnTitle = title }
        do {
            _ = try await NSWorkspace.shared.open([paneURL], withApplicationAt: settingsApp, configuration: config)
        } catch {
            // Launch Services can be unavailable briefly at login. The loop
            // below already retries the URL and respects a user-opened pane.
            try Task.checkCancellation()
            Diagnostics.log("Menu Bar pane launch: \(error.localizedDescription)")
        }
        // System Settings can be slow or busy (for example while the user grants a
        // permission in it, or on a new Mac still indexing): click its sidebar
        // entry, then ask for the pane again. Gives up after about 15 seconds.
        for attempt in 0..<100 {
            if let index = await Task.detached(priority: .userInitiated, operation: { read() }).value { return index }
            if [4, 24, 50, 70].contains(attempt) { try await checkForVisibleWindow() }
            if attempt == 4 || attempt == 50 { await Task.detached { openSidebarPane() }.value }
            if attempt == 24 || attempt == 70 { _ = try? await NSWorkspace.shared.open([paneURL], withApplicationAt: settingsApp, configuration: config) }
            // After a macOS update System Settings can keep running with no
            // window at all, and asking it for the pane again does nothing.
            if attempt == 40, let stuck = app, await Task.detached(operation: {
                let root = AXUIElementCreateApplication(stuck.processIdentifier)
                return (AX.attribute(root, "AXWindows") as? [AXUIElement])?.isEmpty == true
            }).value {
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

    struct SwitchUnavailable: LocalizedError {
        var errorDescription: String? { "A Menu Bar switch is no longer available. Try again." }
    }

    static func isOn(_ box: AXUIElement) throws -> Bool {
        guard let value = AX.attribute(box, "AXValue") as? NSNumber else {
            throw SwitchUnavailable()
        }
        return value.boolValue
    }

    static func set(_ box: AXUIElement, on: Bool) async throws {
        guard try isOn(box) != on else { return }
        await busy()
        defer { Task { @MainActor in scheduleReturn() } }
        // A busy System Settings, such as right after it opens, answers after the
        // messaging timeout: the press still lands, so wait for the switch to move.
        let result = AX.press(box)
        guard result == .success || result == .cannotComplete else {
            Diagnostics.log("Menu Bar switch press failed: AXError \(result.rawValue)")
            throw BarError("System Settings could not change the Menu Bar switch.")
        }
        let poll = MenuBarPoll(timeout: 3.2, backoff: 80)
        repeat {
            if (try? isOn(box)) == on { return }
            try await poll.wait()
        } while !poll.expired
        Diagnostics.log("Menu Bar switch did not move after press (AXError \(result.rawValue))")
        throw BarError("System Settings did not confirm the Menu Bar change.")
    }

    /// Choices of an "Always Show / Show When Active" menu, in its order.
    enum ShowMode: Int { case always = 0, whenActive = 1 }

    static func showMode(_ popup: AXUIElement) async throws -> ShowMode {
        guard let mode = await withModeMenu(popup, { items in
            [ShowMode.always, .whenActive].first { !AX.string(items[$0.rawValue], "AXMenuItemMarkChar").isEmpty }
        }) else { throw BarError("Could not read the original Menu Bar show mode.") }
        return mode
    }

    /// Reads the checked choice and selects its replacement in the same menu.
    /// Record a temporary change before pressing so it can be restored after a crash.
    @discardableResult
    static func setShowMode(_ popup: AXUIElement, _ mode: ShowMode,
                            beforeTemporaryChange: (() async -> Void)? = nil) async throws -> Bool {
        await busy()
        defer { Task { @MainActor in scheduleReturn() } }
        let before = AX.string(popup, "AXValue")
        enum Selection { case unchanged, pressed(AXError) }
        let selection = await withModeMenu(popup) { items -> Selection? in
            if !AX.string(items[mode.rawValue], "AXMenuItemMarkChar").isEmpty { return .unchanged }
            if let beforeTemporaryChange {
                guard !AX.string(items[ShowMode.whenActive.rawValue], "AXMenuItemMarkChar").isEmpty else { return .unchanged }
                await beforeTemporaryChange()
            }
            return .pressed(AX.press(items[mode.rawValue]))
        }
        guard let selection else {
            // Some macOS switches have no active mode menu.
            if beforeTemporaryChange != nil { return false }
            throw BarError("System Settings could not change the Menu Bar setting.")
        }
        guard case let .pressed(result) = selection else { return false }
        guard result == .success || result == .cannotComplete else {
            throw BarError("System Settings could not select the Menu Bar setting.")
        }
        let poll = MenuBarPoll(timeout: 2, backoff: 80)
        repeat {
            let value = AX.string(popup, "AXValue")
            if !value.isEmpty && value != before { return true }
            try await poll.wait()
        } while !poll.expired
        Diagnostics.log("Show When Active menu did not change after choosing \(mode)")
        throw BarError("System Settings did not confirm the Menu Bar change.")
    }

    /// Opens the popup, hands its items to `body`, and closes it again unless
    /// `body` chose one. Nil when the menu didn't open or isn't two choices.
    private static func withModeMenu<T>(_ popup: AXUIElement, _ body: ([AXUIElement]) async -> T?) async -> T? {
        guard AX.attribute(popup, "AXEnabled") as? Bool == true else { return nil }
        AXUIElementSetMessagingTimeout(popup, 1)
        let result = AX.press(popup)
        guard result == .success || result == .cannotComplete else { return nil }
        var menu: AXUIElement?
        let poll = MenuBarPoll(timeout: 1, backoff: 50)
        repeat {
            menu = AX.children(popup).first { AX.role($0) == "AXMenu" }
            if menu != nil { break }
            try? await poll.wait()
        } while !poll.expired && !Task.isCancelled
        guard let menu else { return nil }
        let items = AX.children(menu).filter { AX.role($0) == "AXMenuItem" }
        let value = items.count == 2 ? await body(items) : nil
        if AX.children(popup).contains(where: { AX.role($0) == "AXMenu" }) {
            AXUIElementPerformAction(menu, "AXCancel" as CFString)
        }
        return value
    }
}
