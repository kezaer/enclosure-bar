import AppKit
import SwiftUI

var failures = 0
func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if condition() { return }
    failures += 1
    print("FAIL line \(line): \(message)")
}

@MainActor
func item(_ id: String, group: String? = nil, lockReason: String? = nil) -> SettingsItem {
    SettingsItem(id: id, groupID: group ?? id, name: id, icon: NSImage(), lockReason: lockReason)
}

@MainActor
func model(_ items: [SettingsItem], hidden: [String] = []) -> SettingsModel {
    let model = SettingsModel()
    model.load(SettingsContents(items: items, groups: [:], hiddenGroups: hidden, index: .unread))
    return model
}

@MainActor
func nextChoice(_ model: SettingsModel) async -> SettingsChoice? {
    var iterator = model.events.stream.makeAsyncIterator()
    guard case let .edit(_, choice)? = await iterator.next() else { return nil }
    return choice
}

let clock = "com.apple.menuextra.clock"

@MainActor
func settingsTests() async {
    let m = model([item("a"), item("b"), item("c"), item(clock)], hidden: ["b"])
    expect(m.shown == ["a", "c", clock], "shown row after load: \(m.shown)")
    expect(m.hidden == ["b"], "hidden row after load: \(m.hidden)")

    m.toggle("a")
    let hide = await nextChoice(m)
    expect(m.hidden == ["b", "a"], "toggle appends to hidden: \(m.hidden)")
    expect(hide?.hiddenGroups == ["b", "a"] && hide?.moved.isEmpty == true, "hide choice: \(String(describing: hide))")

    m.toggle("b")
    _ = await nextChoice(m)
    expect(m.shown == ["c", "b", clock], "shown item lands before the clock: \(m.shown)")

    let pending = m.pending
    m.toggle(clock)
    m.nudge(clock, by: -1)
    expect(m.pending == pending && m.shown.last == clock, "pinned clock stays put")

    m.nudge("b", by: -1)
    let nudge = await nextChoice(m)
    expect(m.shown == ["b", "c", clock], "nudge left: \(m.shown)")
    expect(nudge?.moved == ["b"], "nudge marks the item as moved")
    let before = m.shown
    m.nudge("c", by: 1)
    expect(m.shown == before, "nudge right stops before the clock: \(m.shown)")

    let locked = model([item("x", lockReason: "Stays in the menu bar"), item(clock)])
    locked.toggle("x")
    expect(locked.shown == ["x", clock] && locked.notice == "Stays in the menu bar", "locked item refuses with a notice")

    let own = model([item("a"), item("self", lockReason: "Stays in the menu bar"), item(clock)])
    own.nudge("self", by: -1)
    let ownMove = await nextChoice(own)
    expect(own.shown == ["self", "a", clock] && ownMove?.moved == ["self"], "unhideable item reorders: \(own.shown)")

    let multi = model([item("k|1", group: "k"), item("k|2", group: "k"), item("z")])
    multi.toggle("k|2")
    let group = await nextChoice(multi)
    expect(multi.hidden == ["k|1", "k|2"] && multi.shown == ["z"], "group moves together: \(multi.hidden)")
    expect(group?.hiddenGroups == ["k"], "choice lists each group once")

    let order = model([item("a"), item("b"), item("c")])
    order.nudge("c", by: -1)
    _ = await nextChoice(order)
    order.editSucceeded(nativeOrder: ["c", "a", "b"])
    expect(order.shown == ["c", "a", "b"], "native order wins: \(order.shown)")

    let drag = model([item("a"), item("b"), item("c")])
    drag.rowFrames = [.shown: CGRect(x: 0, y: 0, width: 300, height: 40), .hidden: CGRect(x: 0, y: 60, width: 300, height: 40)]
    drag.tileFrames = ["a": CGRect(x: 10, y: 5, width: 40, height: 30),
                       "b": CGRect(x: 60, y: 5, width: 40, height: 30),
                       "c": CGRect(x: 110, y: 5, width: 40, height: 30)]
    drag.dragChanged("c", to: CGPoint(x: 55, y: 20))
    expect(drag.drag?.target == .shown && drag.drag?.before == "b", "insertion anchor: \(String(describing: drag.drag?.before))")
    drag.dragEnded()
    _ = await nextChoice(drag)
    expect(drag.shown == ["a", "c", "b"], "drop reorders: \(drag.shown)")
}

@MainActor
func cachedRowTests() {
    var a = item("a")
    a.icon = NSImage(systemSymbolName: "wifi", accessibilityDescription: nil)!
    let saved = SettingsContents(items: [a, item("b|1", group: "b"), item("b|2", group: "b")],
                                 groups: [:], hiddenGroups: ["b"], index: .unread)
    guard let bytes = try? PropertyListEncoder().encode(SettingsRowCache(saved)),
          let cache = try? PropertyListDecoder().decode(SettingsRowCache.self, from: bytes) else {
        return expect(false, "settings row cache round trip")
    }
    let display = cache.contents(running: ["b"])
    expect(display.items.map(\.id) == saved.items.map(\.id) && display.hiddenGroups == ["b"], "cached rows retain order")
    expect(cache.contents(running: []).items.map(\.id) == ["a"], "cached rows drop hidden apps that closed")
    expect(cache.tiles[0].image != nil && display.items[0].icon.isTemplate == a.icon.isTemplate, "cached thumbnail and tint")

    let m = SettingsModel()
    m.loadPreview(display)
    m.toggle("b|2")
    m.reconcile(saved)
    expect(m.pending == 1 && m.hidden.isEmpty && m.generation == 0, "matching live rows preserve a queued group move")

    let stale = SettingsModel()
    stale.loadPreview(display)
    stale.toggle("a")
    let current = SettingsContents(items: Array(saved.items.dropFirst()), groups: [:], hiddenGroups: ["b"], index: .unread)
    stale.reconcile(current)
    expect(stale.pending == 0 && stale.generation == 1 && stale.shown.isEmpty, "changed inventory discards stale edits")
}

let captureSize = NSSize(width: 40, height: 32)
let glyphRect = NSRect(x: 10, y: 8, width: 20, height: 16)
let capturePointWidth: CGFloat = 20

func capture(background: NSColor, glyph: NSColor, size: NSSize = captureSize, rect: NSRect = glyphRect) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    background.setFill(); NSRect(origin: .zero, size: size).fill()
    glyph.setFill(); rect.fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

@MainActor
func iconTests() {
    let group = Group(id: "test", name: "Test", settingsNames: [], glyphs: [])
    let white = IconRenderer.icon(for: group, glyph: Glyph(itemID: "a", label: "a",
        snapshot: capture(background: .black, glyph: .white), pointWidth: capturePointWidth, isSettled: true))
    let scale = captureSize.width / capturePointWidth
    expect(white.isTemplate, "monochrome icon becomes a template")
    expect(white.size == NSSize(width: glyphRect.width / scale, height: glyphRect.height / scale), "background trimmed away: \(white.size)")

    let red = IconRenderer.icon(for: group, glyph: Glyph(itemID: "b", label: "b",
        snapshot: capture(background: .black, glyph: .red), pointWidth: capturePointWidth, isSettled: true))
    expect(!red.isTemplate, "colored icon keeps its colors")

    // A capture of an app's menu title (1.1.7 saved "View" this way) runs into the edge.
    let padded = capture(background: .black, glyph: .white)
    let title = capture(background: .black, glyph: .white, rect: NSRect(x: 0, y: 8, width: 26, height: 16))
    let chevron = capture(background: .darkGray, glyph: .white, rect: NSRect(x: 36, y: 10, width: 4, height: 12))
    expect(!Bitmap.isCutOff(png: padded), "a padded icon is whole")
    expect(Bitmap.isCutOff(png: title), "ink in the first column is cut off")
    expect(Bitmap.isCutOff(png: chevron), "ink in the last column is cut off")

    var state = SavedState()
    state.groups = [Group(id: "a", name: "A", settingsNames: [], glyphs: [
        Glyph(itemID: "#0", label: "A", snapshot: padded, pointWidth: capturePointWidth, isSettled: true),
        Glyph(itemID: "#1", label: "A", snapshot: title, pointWidth: capturePointWidth, isSettled: true),
    ])]
    let (healed, cleared) = Store.clearingCutOffSnapshots(state)
    expect(cleared == 1, "one cut-off snapshot cleared: \(cleared)")
    expect(healed.groups[0].glyphs[0].snapshot == padded, "a whole snapshot is kept")
    let reset = healed.groups[0].glyphs[1]
    expect(reset.snapshot == nil && !reset.isSettled && reset.itemID == "#1", "a cut-off snapshot is cleared for recapture")
    expect(healed.groups.map(\.id) == ["a"] && healed.restoreOnQuit == state.restoreOnQuit, "hidden set and order unchanged")
}

@MainActor
func relocationTests() {
    let check = RuntimeVisibility.isInApplicationsFolder
    expect(check(URL(fileURLWithPath: "/Applications/EnclosureBar.app")), "/Applications counts")
    expect(check(URL(fileURLWithPath: "/Applications/Utilities/EnclosureBar.app")), "subfolders count")
    expect(!check(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/EnclosureBar.app")), "~/Applications does not")
    expect(!check(URL(fileURLWithPath: "/Users/someone/Downloads/EnclosureBar.app")), "Downloads does not")
    expect(!check(URL(fileURLWithPath: "/ApplicationsOld/EnclosureBar.app")), "a lookalike prefix does not")
}

@MainActor
func savedSwitchTests() async {
    let ids = ["com.apple.menuextra.sound", "com.apple.campo", "com.apple.menuextra.wifi"]
    let groups = ids.map { Group(id: $0, name: $0, settingsNames: [], glyphs: []) }
    let partial = SettingIndex(switches: ["controlcenter-sound-id": [AX.system]])
    let complete = SettingIndex(switches: ["controlcenter-sound-id": [AX.system],
        "controlcenter-spotlight-id": [AX.system], "controlcenter-wifi-id": [AX.system]])
    var reads = 0
    do {
        let index = try await MenuSettings.settledIndex(for: groups, initial: { partial }) {
            reads += 1
            return reads == 1 ? nil : complete
        }
        expect(reads == 2 && groups.allSatisfy { index.control(for: $0) != nil }, "wait for native rows after the pane appears")
        reads = 0
        let limited = try await MenuSettings.settledIndex(for: groups, initial: { partial }) {
            reads += 1
            return partial
        }
        expect(reads == 8 && limited.control(for: groups[0]) != nil, "missing switches leave available controls usable")
    } catch { expect(false, "unexpected switch lookup failure") }
    var visited = [String]()
    do {
        try await Enclosure.applyIndependently(groups) { group in
            visited.append(group.id)
            if group.id == ids[0] { throw BarError("unconfirmed press") }
        }
        expect(false, "must report failed switch")
    } catch {
        expect(error.localizedDescription == "unconfirmed press" && visited == ids, "continue after Sound without repeating the press")
    }
}

func menuSettingsLookupTests() {
    let windows = [AX.system, AX.system, AX.system]
    var visits = 0
    let pane = MenuSettings.firstMatch(in: windows) { _ -> String? in
        visits += 1
        return visits == 2 ? "Menu Bar" : nil
    }
    expect(pane == "Menu Bar" && visits == 2, "a changing pane must be read only once and stop at the first match")
    visits = 0
    let missing = MenuSettings.firstMatch(in: windows) { _ -> String? in
        visits += 1
        return nil
    }
    expect(missing == nil && visits == windows.count, "no match visits each window exactly once")
}

func inventoryTests() {
    let bar = CGRect(x: 0, y: 0, width: 1710, height: 38)
    expect(Inventory.isPlaced(CGRect(x: 1175, y: 7, width: 34, height: 24), in: bar), "a laid-out item is placed")
    expect(!Inventory.isPlaced(.zero, in: bar), "an empty frame at the origin is not placed")
    expect(!Inventory.isPlaced(CGRect(x: 0, y: 1200, width: 30, height: 24), in: bar), "an item on another display is not placed")
}

func matchingTests() {
    let element = AXUIElementCreateApplication(1)
    func live(_ id: String, _ label: String = "", placed: Bool = true) -> Item {
        Item(element: element, itemID: id, label: label, observedFrame: placed ? CGRect(x: 10, y: 0, width: 20, height: 24) : .zero)
    }
    let glyph = Glyph(itemID: "#0", label: "Taobao", snapshot: nil, pointWidth: 0)
    expect(Item.matching(glyph, in: [live("tray")], glyphCount: 1)?.itemID == "tray", "an app's only item matches whatever its ID")
    expect(Item.matching(glyph, in: [live("a"), live("#0")], glyphCount: 1)?.itemID == "#0", "the saved item ID wins")
    expect(Item.matching(glyph, in: [live("a"), live("b", "Taobao")], glyphCount: 1)?.itemID == "b", "a unique label matches")
    expect(Item.matching(glyph, in: [live("a", placed: false), live("b")], glyphCount: 1)?.itemID == "b", "the only placed item matches")
    expect(Item.matching(glyph, in: [live("a"), live("b")], glyphCount: 1) == nil, "two placed items without a match are ambiguous")
    expect(Item.matching(glyph, in: [live("a"), live("b", placed: false)], glyphCount: 2) == nil, "multi-item apps need an ID or label")
    expect(Item.matching(glyph, in: [], glyphCount: 1) == nil, "no items")
}

func diagnosticsLogTests() {
    for i in 0..<(Diagnostics.logLimit + 5) { Diagnostics.log("line \(i)") }
    let log = Diagnostics.recent
    expect(log.count == Diagnostics.logLimit, "log keeps \(Diagnostics.logLimit) lines: \(log.count)")
    expect(log.first?.hasSuffix("line 5") == true && log.last?.hasSuffix("line \(Diagnostics.logLimit + 4)") == true,
           "log drops the oldest lines first")
}

@MainActor
func permissionsTests() {
    var trusted = false
    var grants = 0
    let permissions = PermissionsModel(accessibility: { trusted }, screenCapture: { false })
    permissions.onAccessibilityGranted = { grants += 1 }
    permissions.refresh()
    expect(grants == 0 && !permissions.accessibility, "no grant while Accessibility is off")
    trusted = true
    permissions.refresh()
    permissions.refresh()
    expect(grants == 1 && permissions.accessibility, "granting is noticed exactly once: \(grants)")
}

// MARK: Saved state

/// Saved choices written by 1.0.0–1.0.11 must keep decoding: a failure loses them.
func savedStateTests() {
    let legacy: [String: Any] = [
        "groups": [
            ["id": "ru.keepcoder.Telegram", "name": "Telegram", "settingsNames": ["Telegram"], "usesRuntimeVisibility": true,
             "glyphs": [["itemID": "#0", "label": "Telegram", "snapshot": Data([1, 2]), "width": 22.0, "settled": true]]],
            ["id": "com.apple.menuextra.wifi", "name": "Wi-Fi", "settingsNames": [],
             "glyphs": [["itemID": "wifi", "label": "Wi-Fi", "width": 0.0]]],
        ],
        "owned": ["com.apple.menuextra.wifi"],
    ]
    let data = try! PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0)
    guard let state = try? PropertyListDecoder().decode(SavedState.self, from: data) else {
        expect(false, "1.0.x saved state decodes"); return
    }
    let telegram = state.group("ru.keepcoder.Telegram"), wifi = state.group("com.apple.menuextra.wifi")
    expect(telegram?.hiding == .allowList && telegram?.glyphs.first?.isSettled == true && telegram?.glyphs.first?.pointWidth == 22,
           "allow-list group and settled glyph survive")
    expect(wifi?.hiding == .systemSwitch && wifi?.glyphs.first?.isSettled == false && wifi?.glyphs.first?.snapshot == nil,
           "missing optional fields default")
    expect(state.restoreOnQuit == ["com.apple.menuextra.wifi"], "changes to restore survive")

    let again = try? PropertyListDecoder().decode(SavedState.self, from: PropertyListEncoder().encode(state))
    expect(again?.group("ru.keepcoder.Telegram")?.hiding == .allowList && again?.restoreOnQuit == state.restoreOnQuit, "round trip")
    let stored = (try? PropertyListSerialization.propertyList(from: PropertyListEncoder().encode(state), format: nil)) as? [String: Any]
    expect(stored?["owned"] != nil && stored?["restoreOnQuit"] == nil, "stored key names unchanged")
    expect(state.showWhenActive.isEmpty, "states saved before 1.1.10 have no Show When Active records")
    var revealing = state
    revealing.showWhenActive = ["com.apple.menuextra.sound"]
    let reread = try? PropertyListDecoder().decode(SavedState.self, from: PropertyListEncoder().encode(revealing))
    expect(reread?.showWhenActive == ["com.apple.menuextra.sound"], "Show When Active records survive a relaunch")
}

/// Settings sizes itself from its content, so a layout change can widen the
/// window or clip its bottom without any compile error. Hosts the window with
/// the longest texts it shows and checks the size it picks fits what it draws.
@MainActor
func settingsLayoutTests() {
    let names = ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l"]
    let m = model(names.map { item($0) } + [item(clock)], hidden: Array(names.suffix(4)))
    m.screenCaptureGranted = true
    m.loginStatus = .enabled
    m.showError("macOS hides ChatGPT Computer Use: apps outside Applications can’t show while Enclosure Bar hides apps.")
    // The content is 640pt wide with 15.5pt below the footer on macOS 27.2.
    // Keep the 120pt width allowance and 12pt minimum to catch both past regressions.
    checkWindowLayout(SettingsWindow.makeWindow(model: m), name: "Settings",
                      width: 0...(UILayout.Settings.minWidth + 120), minBottomMargin: 12)
}

@MainActor
func onboardingLayoutTests() {
    // The long permission details wrap in all four states. On macOS 27.2 each
    // is 520pt wide with a 24pt bottom margin. Allow 16pt and 4pt of slack.
    for accessibility in [false, true] {
        for screenCapture in [false, true] {
            let model = PermissionsModel(accessibility: { accessibility }, screenCapture: { screenCapture })
            let window = OnboardingWindow.makeWindow(model: model, onContinue: {})
            checkWindowLayout(window, name: "Onboarding (accessibility: \(accessibility), screen capture: \(screenCapture))",
                              width: 0...(UILayout.Onboarding.width + 16), minBottomMargin: UILayout.Onboarding.padding - 4)
        }
    }
}

func recordingIndicatorTests() {
    let both = CaptureMonitor.Capture(microphone: ["Zoom", "Safari"], camera: true)
    expect(RecordingIndicator.summary(for: both) == "Zoom and Safari are recording", "Summary: \(RecordingIndicator.summary(for: both))")
    expect(RecordingIndicator.summary(for: .init(microphone: ["Granola"], camera: false)) == "Granola is recording", "One recorder")
    expect(RecordingIndicator.summary(for: .init(microphone: [], camera: true)) == "The camera is in use", "Camera only")
    let start = Date(timeIntervalSince1970: 0)
    let detail = RecordingIndicator.detail(for: both, since: start, now: start.addingTimeInterval(12 * 60 + 5))
    expect(detail == "Microphone and camera · 12 min", "Detail: \(detail)")
    let own = CaptureMonitor.names(["pid \(getpid())"])
    expect(own.count == 1 && !own[0].hasPrefix("pid"), "A recorder without a bundle ID is named by its process: \(own)")
    let helper = "/Applications/Granola.app/Contents/Frameworks/Granola Helper.app/Contents/MacOS/Granola Helper"
    expect(CaptureMonitor.outermostApp(helper)?.path == "/Applications/Granola.app", "A helper belongs to its outer app")
    expect(CaptureMonitor.outermostApp("/usr/bin/say") == nil, "A tool outside an app has no app")
}

func pillAvailabilityTests() {
    func group(_ id: String) -> Group { Group(id: id, name: id, settingsNames: [], glyphs: []) }
    let running: Set<String> = ["com.example.running"]
    expect(Enclosure.isAvailable(group("com.example.running"), running: running), "A running app is missing from the pill")
    expect(!Enclosure.isAvailable(group("com.example.closed"), running: running), "A closed app is listed in the pill")
    expect(Enclosure.isAvailable(group("com.apple.menuextra.sound"), running: running), "Sound is missing from the pill")
    expect(Enclosure.isAvailable(group("com.apple.TextInputMenuAgent"), running: running), "Input Menu is missing from the pill")
}

@MainActor
func pillLayoutTests() {
    // Include four wide text glyphs among the twelve menu bar items to exercise
    // the panel's natural width and its scrolling layout on a narrow display.
    let groups = (0..<12).map { index in
        let size = NSSize(width: index.isMultiple(of: 3) ? 122 : 24, height: 20)
        let rect = NSRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
        let snapshot = capture(background: .black, glyph: .white, size: size, rect: rect)
        let glyph = Glyph(itemID: "item", label: "Menu bar status", snapshot: snapshot, pointWidth: size.width)
        return Group(id: "pill-item-\(index)", name: "Menu Bar App \(index)", settingsNames: [], glyphs: [glyph])
    }
    let wideDisplay = NSRect(x: -10000, y: -10000, width: 1440, height: 900)
    let narrowDisplay = NSRect(x: -10000, y: -10000, width: 800, height: 600)
    let widthCap = narrowDisplay.width - 2 * UILayout.Pill.screenInset
    var menuOpened = [String]()
    let pill = PillPanel(open: { _ in }, openMenu: { menuOpened.append($0.groupID) }, openSettings: {}, drop: { _, _ in }, reorder: { _, _ in })
    pill.update(groups: groups)

    // A right-click on an app icon opens that app's menu; one on the
    // Settings button falls through to Enclosure Bar's own menu.
    let panel = pill.layout(in: wideDisplay)
    panel.orderFront(nil)
    for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    menuBarDropTests(pill: pill, panel: panel, area: wideDisplay)
    func rightClick(atX x: CGFloat) {
        let y = panel.contentLayoutRect.height - UILayout.Pill.shadowRoom - 14
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: x, y: y), modifierFlags: [],
                                             timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                             eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        panel.sendEvent(event)
    }
    rightClick(atX: UILayout.Pill.shadowRoom + 24)
    expect(menuOpened == ["pill-item-0"], "Right-clicking the first icon opened \(menuOpened)")
    menuOpened.removeAll()
    pill.menu = nil
    rightClick(atX: panel.contentLayoutRect.width - UILayout.Pill.shadowRoom - 18)
    expect(menuOpened.isEmpty, "Right-clicking the Settings button opened \(menuOpened)")
    panel.orderOut(nil)

    // On macOS 27.2 the natural width is 991pt and the capped width is 760pt.
    // Both have 21pt below the bitmap content. Allow 19pt above the natural
    // width, 1pt of rounding below the cap, and 3pt below the measured margin.
    checkWindowLayout(pill.layout(in: wideDisplay), name: "Pill",
                      width: (widthCap + 1)...1010, minBottomMargin: 18)
    checkWindowLayout(pill.layout(in: narrowDisplay), name: "Scrolling pill",
                      width: (widthCap - 1)...widthCap, minBottomMargin: 18)
}

@MainActor
func checkWindowLayout(_ window: NSWindow, name: String, width: ClosedRange<CGFloat>, minBottomMargin: CGFloat) {
    window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
    window.orderFront(nil)
    defer { window.close() }
    for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }

    let actualWidth = window.contentLayoutRect.width
    expect(width.contains(actualWidth), "\(name) width is \(actualWidth)pt, expected \(width)pt")
    guard let view = window.contentView, let margin = drawnBottomMargin(in: view) else {
        return expect(false, "\(name) has no drawn content to measure")
    }
    expect(margin >= minBottomMargin, "\(name) clips its bottom: only \(margin)pt below the last content")
}

@MainActor
func drawnBottomMargin(in view: NSView) -> CGFloat? {
    // Measure what was drawn: the empty rows between the last content and the
    // window's bottom edge. SwiftUI's own size queries share the window's mistake.
    guard !view.bounds.isEmpty, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    guard let background = bitmap.colorAt(x: 0, y: bitmap.pixelsHigh - 1) else { return nil }
    func blank(_ y: Int) -> Bool {
        stride(from: 0, to: bitmap.pixelsWide, by: 2).allSatisfy { x in
            guard let c = bitmap.colorAt(x: x, y: y) else { return true }
            return abs(c.brightnessComponent - background.brightnessComponent) < 0.02
                && abs(c.alphaComponent - background.alphaComponent) < 0.02
        }
    }
    let blankRows = (0..<bitmap.pixelsHigh).reversed().prefix { blank($0) }.count
    guard blankRows < bitmap.pixelsHigh else { return nil }
    let scale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
    return CGFloat(blankRows) / scale
}

func settleTests() {
    var cache = WrapperCache<String>()
    let key = AXUIElementCreateApplication(getpid())
    let epoch = cache.generation
    cache.publish([key: "new"], started: 2, generation: epoch, fresh: true)
    cache.publish([key: "old"], started: 1, generation: epoch, fresh: true)
    expect(cache.snapshot(at: 3)[key] == "new", "a late scan cannot replace newer metadata")
    cache.publish([key: "new"], started: 4, generation: epoch, fresh: false)
    expect(cache.snapshot(at: 5).isEmpty, "display reads cannot extend stale metadata indefinitely")
    cache.invalidate()
    cache.publish([key: "stale"], started: 6, generation: epoch, fresh: true)
    expect(cache.snapshot(at: 6).isEmpty, "an in-flight scan cannot repopulate invalidated handles")

    var tracker = CaptureStability()
    let pixels = Data([1, 2, 3]), changed = Data([3, 2, 1])
    let rect = CGRect(x: 10, y: 1, width: 20, height: 20)
    let moved = rect.offsetBy(dx: 30, dy: 0)
    expect(!tracker.matches(pixels, at: rect, time: 0), "first capture needs corroboration")
    expect(!tracker.matches(pixels, at: rect, time: 0.01), "same display frame is insufficient")
    expect(!tracker.matches(pixels, at: moved, time: 0.05), "a moving button restarts confirmation")
    expect(!tracker.matches(changed, at: moved, time: 0.10), "changed pixels restart confirmation")
    expect(tracker.matches(changed, at: moved, time: 0.14), "stationary matching captures settle")
    let poll = MenuBarPoll(timeout: 2, backoff: 80)
    expect(poll.delay(elapsed: 0.29) == .milliseconds(12), "newly inserted items are polled promptly")
    expect(poll.delay(elapsed: 0.31) == .milliseconds(80), "slow items use bounded polling")
}

if CommandLine.arguments.dropFirst() == ["--probe-menu-bar-drags"] {
    try probeMenuBarDrags()
    exit(failures == 0 ? 0 : 1)
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--probe-live-icons" {
    try await probeLivePillIcons(at: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
    exit(0)
}

agentInstallerTests()
updateCLITests()
menuBarDragTests()
interruptedDragTests()
await agentTests()
settleTests()
await settingsTests()
await settingsDropTests()
await livePillLifetimeTests()
await statusCommandTests()
cachedRowTests()
settingsLayoutTests()
onboardingLayoutTests()
recordingIndicatorTests()
pillAvailabilityTests()
pillLayoutTests()
livePillIconTests()
livePillRenderTests()
savedStateTests()
permissionsTests()
diagnosticsLogTests()
menuSettingsLookupTests()
await savedSwitchTests()
inventoryTests()
matchingTests()
relocationTests()
iconTests()
print(failures == 0 ? "All unit tests passed" : "\(failures) unit test(s) failed")
exit(failures == 0 ? 0 : 1)
