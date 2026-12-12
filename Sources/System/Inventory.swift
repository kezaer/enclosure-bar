import AppKit
import ScreenCaptureKit

struct NativeBar {
    let frame: CGRect
    let groups: [String: LiveGroup]
    let placedCount: Int
}

struct CaptureStability {
    private var previous: (rect: CGRect, png: Data, time: TimeInterval)?

    mutating func matches(_ png: Data, at rect: CGRect, time: TimeInterval) -> Bool {
        guard let previous, previous.rect == rect, previous.png == png else {
            previous = (rect, png, time)
            return false
        }
        // Two reads within one compositor frame can be the same stale image.
        return time - previous.time >= 0.032
    }
}

/// Only display scans reuse metadata. Geometry, action targets and drag guards
/// are always read live. Concurrent publications must respect scan start order.
struct WrapperCache<Value> {
    private var entries = [AXUIElement: Value]()
    private var refreshedAt = -TimeInterval.infinity
    private var lastScan = -TimeInterval.infinity
    private(set) var generation = 0

    func snapshot(at time: TimeInterval) -> [AXUIElement: Value] {
        time - refreshedAt < 3 ? entries : [:]
    }

    mutating func publish(_ observed: [AXUIElement: Value], started: TimeInterval, generation: Int, fresh: Bool) {
        guard generation == self.generation, started >= lastScan else { return }
        if fresh { refreshedAt = started }
        lastScan = started
        entries = observed
    }

    mutating func invalidate() {
        generation += 1
        entries.removeAll()
    }
}

enum Inventory {
    static let agentID = "com.apple.MenuBarAgent"

    private struct RemoteItem {
        let element: AXUIElement
        let pid: pid_t
        let owner: String
        let identifier: String
        let record: Group
        let label: String
        let app: NSRunningApplication
    }

    private static let lock = NSLock()
    private static var wrappers = WrapperCache<RemoteItem>()
    private static var misses = [pid_t: TimeInterval]()

    static func invalidate() {
        lock.withLock {
            wrappers.invalidate()
            misses.removeAll()
        }
    }

    /// MenuBarAgent hosts remote views. The PID of each child identifies the
    /// owning app, even when its icon has moved into the system overflow.
    static func bars(includeOwn: Bool, owners: Set<String>? = nil, useCache: Bool = false) throws -> [NativeBar] {
        guard Permissions.accessibility else {
            throw BarError(AX.permissionHint)
        }
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: agentID).first else {
            throw BarError("The macOS menu bar is unavailable.")
        }
        let agentPID = agent.processIdentifier
        let now = ProcessInfo.processInfo.systemUptime
        let (epoch, cached) = lock.withLock {
            (wrappers.generation, useCache ? wrappers.snapshot(at: now) : [:])
        }
        var observed = [AXUIElement: RemoteItem]()
        var bars = [NativeBar]()
        for window in AX.children(AXUIElementCreateApplication(agentPID), "AXWindows") {
            let frame = AX.frame(window)
            guard !frame.isEmpty, frame.height <= 80 else { continue }
            var placedCount = 0
            var groups = [String: LiveGroup]()
            for wrapper in AX.children(window) {
                let remote: RemoteItem
                let rect: CGRect
                if let hit = cached[wrapper], !hit.app.isTerminated {
                    remote = hit
                    rect = AX.frame(hit.element)
                } else {
                    guard AX.role(wrapper) == "AXGroup",
                          let e = remoteView(in: wrapper, agentPID: agentPID) else { continue }
                    let pid = AX.pid(e)
                    guard includeOwn || pid != getpid(),
                          let app = NSRunningApplication(processIdentifier: pid), let owner = app.bundleIdentifier,
                          owners?.contains(owner) != false else { continue }
                    AXUIElementSetMessagingTimeout(e, 0.25)
                    let values = AX.attributes(e, ["AXIdentifier", "AXDescription", "AXTitle", "AXFrame"])
                    guard !values.isEmpty else { continue }
                    let identifier = values["AXIdentifier"] as? String ?? ""
                    let system = owner == agentID
                    guard !system || identifier.hasPrefix("com.apple.menuextra.") else { continue }
                    let description = (values["AXDescription"] as? String ?? "").components(separatedBy: .newlines)[0]
                    let title = values["AXTitle"] as? String ?? ""
                    let name = system ? (description.isEmpty ? identifier : description) : app.localizedName ?? owner
                    let record = Group(id: system ? identifier : owner, name: name,
                                       settingsNames: settingsNames(for: app, name: name, owner: owner), glyphs: [])
                    remote = RemoteItem(element: e, pid: pid, owner: owner, identifier: identifier, record: record,
                                        label: description.isEmpty ? (title.isEmpty ? name : title) : description, app: app)
                    rect = AX.rect(from: values["AXFrame"])
                }
                guard includeOwn || remote.pid != getpid(), owners?.contains(remote.owner) != false else { continue }
                if useCache { observed[wrapper] = remote }
                let id = remote.record.id
                var group = groups[id] ?? LiveGroup(record: remote.record, items: [])
                let itemID = uniqueID(remote.identifier, among: group.items)
                group.items.append(Item(element: remote.element, itemID: itemID, label: remote.label, observedFrame: rect))
                groups[id] = group
                if isPlaced(rect, in: frame) { placedCount += 1 }
            }
            bars.append(NativeBar(frame: frame, groups: groups, placedCount: placedCount))
        }
        if useCache {
            lock.withLock {
                wrappers.publish(observed, started: now, generation: epoch, fresh: cached.isEmpty)
            }
        }
        // Inactive displays can publish empty remote views.
        let primary = CGDisplayBounds(CGMainDisplayID())
        return bars.sorted { a, b in
            if a.placedCount != b.placedCount { return a.placedCount > b.placedCount }
            return primary.contains(a.frame) && !primary.contains(b.frame)
        }
    }

    static func remoteView(in wrapper: AXUIElement, agentPID: pid_t) -> AXUIElement? {
        var element = AX.children(wrapper).first
        while let e = element, AX.pid(e) == agentPID, AX.role(e) == "AXGroup" {
            element = AX.children(e).first
        }
        return element
    }

    /// MenuBarAgent can keep a
    /// stale copy of the bar whose app items are empty frames at the origin;
    /// those must not count, or the stale copy wins and loses every position.
    static func isPlaced(_ item: CGRect, in bar: CGRect) -> Bool {
        !item.isEmpty && bar.intersects(item)
    }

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

    static func read(includeOwn: Bool = false, owners: Set<String>? = nil, useCache: Bool = false) throws -> [String: LiveGroup] {
        try bars(includeOwn: includeOwn, owners: owners, useCache: useCache).reduce(into: [:]) { result, bar in
            result.merge(bar.groups) { first, _ in first }
        }
    }

    private static func extrasBar(of app: NSRunningApplication) -> AXUIElement? {
        let pid = app.processIdentifier
        let now = ProcessInfo.processInfo.systemUptime
        let (epoch, lastMiss) = lock.withLock { (wrappers.generation, misses[pid]) }
        if let lastMiss, now - lastMiss < 2 { return nil }
        let owner = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(owner, 0.12)
        guard let bar = AX.element(owner, "AXExtrasMenuBar") else {
            lock.withLock { if epoch == wrappers.generation { misses[pid] = now } }
            return nil
        }
        AXUIElementSetMessagingTimeout(bar, 0.12)
        return bar
    }

    static func nativeExtras(of app: NSRunningApplication) -> LiveGroup? {
        guard let id = app.bundleIdentifier, !id.hasPrefix("com.apple."), app.processIdentifier != getpid(),
              app.activationPolicy != .prohibited else { return nil }
        guard let bar = extrasBar(of: app) else { return nil }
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

    static func inventoryIncludingConcealed(hosted: [String: LiveGroup]? = nil) async throws -> [String: LiveGroup] {
        var result = try hosted ?? read(includeOwn: true, useCache: true)
        let candidates = NSWorkspace.shared.runningApplications.filter {
            guard let id = $0.bundleIdentifier else { return false }
            return result[id] == nil && !id.hasPrefix("com.apple.") && $0.activationPolicy != .prohibited
        }
        // Independent processes can answer concurrently. Keep a bound on
        // outstanding AX requests and preserve workspace order for duplicate IDs.
        let workers = min(4, candidates.count)
        var extras = [(Int, LiveGroup)]()
        await withTaskGroup(of: [(Int, LiveGroup)].self) { tasks in
            for offset in 0..<workers {
                tasks.addTask {
                    stride(from: offset, to: candidates.count, by: workers).compactMap { i in
                        nativeExtras(of: candidates[i]).map { (i, $0) }
                    }
                }
            }
            for await batch in tasks { extras.append(contentsOf: batch) }
        }
        for (_, group) in extras.sorted(by: { $0.0 < $1.0 }) where result[group.record.id] == nil {
            result[group.record.id] = group
        }
        return result
    }

    /// An AppKit status menu often remains reachable in its owning app while its
    /// host view is hidden. Pressing it opens the native menu in place.
    static func nativeMenu(for group: Group, glyph: Glyph) -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: group.ownerID).first else { return nil }
        guard let bar = extrasBar(of: app) else { return nil }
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

    static func snapshot(_ item: Item, afterPlacement: Bool = false, settledFrame: CGRect? = nil) async -> Glyph {
        let fallback = Glyph(itemID: item.itemID, label: item.label, snapshot: nil, pointWidth: 0)
        guard Permissions.screenCapture else { return fallback }
        let pid = AX.pid(item.element)
        let poll = MenuBarPoll(timeout: 0.65, backoff: 45)
        var stability = CaptureStability()
        repeat {
            if afterPlacement && Overflow.isExpanded { return fallback }
            let rect = AX.frame(item.element)
            func visible() -> Bool {
                guard (4...420).contains(rect.width), (4...60).contains(rect.height),
                      AX.isButton(of: pid, centeredIn: rect),
                      let hit = AX.hitTest(CGPoint(x: rect.midX, y: rect.midY)) else { return false }
                return AX.frame(hit).intersection(rect).width >= rect.width * 0.8
            }
            if visible(), let image = try? await SCScreenshotManager.captureImage(in: rect),
               AX.frame(item.element) == rect, visible(), let bitmap = Bitmap(image),
               !bitmap.isCutOff(), bitmap.containsInk(),
               let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                let stable = stability.matches(png, at: rect, time: ProcessInfo.processInfo.systemUptime)
                if !afterPlacement || stable || settledFrame == rect {
                    if afterPlacement && Overflow.isExpanded { return fallback }
                    return Glyph(itemID: item.itemID, label: item.label, snapshot: png,
                                 pointWidth: rect.width, isSettled: afterPlacement)
                }
            } else {
                stability = CaptureStability()
            }
            guard afterPlacement, !Task.isCancelled else { break }
            try? await poll.wait()
        } while !poll.expired
        return fallback
    }
}

enum Mouse {
    /// When this app last posted a mouse event, as system uptime.
    nonisolated(unsafe) private static var lastPost: TimeInterval = 0

    /// Waits until the person has left the mouse alone for `quiet` seconds,
    /// at most `limit`. A synthetic drag that meets real movement is pulled
    /// back and forth between the two, and MenuBarAgent drops it.
    static func waitForStill(quiet: TimeInterval = 0.15, limit: TimeInterval = 2) {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .scrollWheel]
        let deadline = ProcessInfo.processInfo.systemUptime + limit
        while ProcessInfo.processInfo.systemUptime < deadline {
            let now = ProcessInfo.processInfo.systemUptime
            let since = types.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
            // This app's own events can count as input; only later ones are the person's.
            if now - since <= lastPost + 0.005 || since >= quiet { return }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    /// `number` tags a press, its drags and its release as one gesture, as
    /// hardware events are; MenuBarAgent's drags need it.
    static func post(_ type: CGEventType, at point: CGPoint, flags: CGEventFlags? = nil, number: Int64? = nil,
                     button: CGMouseButton = .left, source: CGEventSource? = nil, deltaX: Int64 = 0) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        if let flags {
            event.flags = flags
            if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: 1) }
        }
        if let number { event.setIntegerValueField(.mouseEventNumber, value: number) }
        if deltaX != 0 { event.setIntegerValueField(.mouseEventDeltaX, value: deltaX) }
        lastPost = ProcessInfo.processInfo.systemUptime
        event.post(tap: .cghidEventTap)
    }

    /// A click at `point`, as a person would make one. After a left click the
    /// pointer goes back where it was: status items open their menus on the
    /// press. A context menu can close when the pointer jumps away (Kilobat's
    /// does), so after a right click it stays, as it would for a person.
    static func click(at point: CGPoint, button: CGMouseButton) {
        let pointer = CGEvent(source: nil)
        let (down, up): (CGEventType, CGEventType) = button == .right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        let number = Int64(CGEventSource.counterForEventType(.combinedSessionState, eventType: down)) + 1
        post(.mouseMoved, at: point, flags: [])
        Thread.sleep(forTimeInterval: 0.015)
        post(down, at: point, flags: [], number: number, button: button)
        Thread.sleep(forTimeInterval: 0.04)
        post(up, at: point, flags: [], number: number, button: button)
        guard button != .right, let pointer else { return }
        CGWarpMouseCursorPosition(pointer.location)
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}
