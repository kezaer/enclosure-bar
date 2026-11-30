import AppKit

/// A plain-text report for troubleshooting on another Mac: the system, the
/// permissions, the displays and everything Enclosure Bar reads from the menu
/// bar, plus a short log of recent menu bar work.
enum Diagnostics {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var entries: [String] = []

    static let logLimit = 300

    /// The log, oldest first.
    static var recent: [String] { lock.withLock { entries } }

    /// Keeps the last `logLimit` lines in memory; nothing is written to disk.
    static func log(_ message: @autoclosure () -> String) {
        let line = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second().secondFraction(.fractional(3))) + "  " + message()
        lock.withLock {
            entries.append(line)
            if entries.count > logLimit { entries.removeFirst(entries.count - logLimit) }
        }
    }

    /// Reads the menu bar, including this app's own item, so it runs off the
    /// main actor (see BarSlot).
    nonisolated static func report(hidden: [String], runtimeHidden: [String]) async -> String {
        var lines: [String] = []
        func add(_ line: String = "") { lines.append(line) }
        let info = Bundle.main.infoDictionary ?? [:]
        let os = ProcessInfo.processInfo.operatingSystemVersion

        add("Report from \(Date().formatted(date: .abbreviated, time: .standard)) (local time)")
        add("Enclosure Bar \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))")
        add("macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) (\(sysctl("kern.osversion"))), \(sysctl("hw.model"))")
        add("App: \(Bundle.main.bundlePath) (Applications folder: \(yes(RuntimeVisibility.isInApplicationsFolder(Bundle.main.bundleURL))))")
        add("Permissions: Accessibility \(yes(Permissions.accessibility)), Screen Recording \(yes(Permissions.screenCapture)), post events \(yes(CGPreflightPostEventAccess()))")
        add("Allow-list hiding: supported \(yes(RuntimeVisibility.isSupported)), hiding \(runtimeHidden.isEmpty ? "nothing" : runtimeHidden.joined(separator: ", "))")
        add("Hidden in Enclosure Bar: \(hidden.isEmpty ? "nothing" : hidden.joined(separator: ", "))")

        add()
        add("Displays (Quartz coordinates):")
        for screen in await MainActor.run(body: { NSScreen.screens.map(ScreenInfo.init) }) {
            add("  \(screen.description)")
        }

        add()
        add("Menu bar windows (MenuBarAgent):")
        lines += menuBarWindows()

        add()
        add("Order Settings shows (left to right):")
        do {
            let live = try Inventory.settingsInventory()
            let slots = MenuBarOrder.slots(in: live)
            for slot in slots {
                add("  \(slot.id)  x=\(Int(slot.rect.minX)) w=\(Int(slot.rect.width)) y=\(Int(slot.rect.minY))  reachable \(yes(AX.isButton(of: AX.pid(slot.item.element), centeredIn: slot.rect)))")
            }
            let unplaced = live.flatMap { owner, group in
                group.items.filter { AX.frame($0.element).isEmpty }.map { "\(owner) \"\($0.label)\"" }
            }.sorted()
            if !unplaced.isEmpty { add("  Without a position: \(unplaced.joined(separator: ", "))") }
        } catch {
            add("  Couldn’t read: \(error.localizedDescription)")
        }

        add()
        add("Recent activity:")
        lines += recent.isEmpty ? ["  (none)"] : recent.map { "  " + $0 }
        return lines.joined(separator: "\n")
    }

    /// Every window MenuBarAgent hosts, including ones Enclosure Bar skips
    /// (overflow, other displays), with each item's owner and frame.
    private static func menuBarWindows() -> [String] {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: Inventory.agentID).first else {
            return ["  MenuBarAgent is not running"]
        }
        let agentPID = agent.processIdentifier
        var lines: [String] = []
        for (index, window) in AX.children(AXUIElementCreateApplication(agentPID), "AXWindows").enumerated() {
            let frame = AX.frame(window)
            lines.append("  Window \(index): \(rect(frame)) role=\(AX.role(window)) subrole=\(AX.string(window, "AXSubrole")) title=\"\(AX.string(window, "AXTitle"))\"")
            for wrapper in AX.children(window) {
                let element = Inventory.remoteView(in: wrapper, agentPID: agentPID) ?? wrapper
                let pid = AX.pid(element)
                let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "pid \(pid)"
                let itemFrame = AX.frame(element)
                // An empty frame would hit-test the screen corner instead.
                let hit = itemFrame.isEmpty ? "-" : AX.hitTest(CGPoint(x: itemFrame.midX, y: itemFrame.midY)).map { NSRunningApplication(processIdentifier: AX.pid($0))?.bundleIdentifier ?? "pid \(AX.pid($0))" } ?? "nothing"
                lines.append("    \(owner) id=\"\(AX.string(element, "AXIdentifier"))\" role=\(AX.role(element)) \(rect(itemFrame)) inBar \(yes(Inventory.isPlaced(itemFrame, in: frame))) underPointer=\(hit)")
            }
        }
        return lines.isEmpty ? ["  (no windows)"] : lines
    }

    private struct ScreenInfo: Sendable {
        let description: String

        @MainActor init(_ screen: NSScreen) {
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
            let bounds = CGDisplayBounds(id)
            var text = "\(screen.localizedName): \(Diagnostics.rect(bounds)) scale \(screen.backingScaleFactor)"
            if id == CGMainDisplayID() { text += " main" }
            if screen.safeAreaInsets.top > 0 {
                let left = screen.auxiliaryTopLeftArea.map { Int($0.maxX) } ?? 0
                let right = screen.auxiliaryTopRightArea.map { Int($0.minX) } ?? 0
                text += ", notch from x=\(left) to x=\(right) (relative to the display)"
            }
            text += ", menu bar height \(Int(screen.frame.maxY - screen.visibleFrame.maxY))"
            description = text
        }
    }

    private static func rect(_ r: CGRect) -> String {
        "x=\(Int(r.minX)) y=\(Int(r.minY)) w=\(Int(r.width)) h=\(Int(r.height))"
    }

    private static func yes(_ value: Bool) -> String { value ? "yes" : "no" }

    private static func sysctl(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "?" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "?" }
        return String(cString: buffer)
    }
}
