import AppKit

// Fast logic tests: no permissions, no menu bar changes. Run Tests/run-unit-tests.sh.

var failures = 0
func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if condition() { return }
    failures += 1
    print("FAIL line \(line): \(message)")
}

// MARK: Settings model

@MainActor
func item(_ id: String, group: String? = nil, note: String? = nil) -> SettingsItem {
    SettingsItem(id: id, group: group ?? id, name: id, icon: NSImage(), note: note)
}

@MainActor
func model(_ items: [SettingsItem], hidden: [String] = []) -> SettingsModel {
    let model = SettingsModel()
    model.load(SettingsContents(items: items, groups: [:], hiddenGroups: hidden, index: SettingIndex(switches: [:])))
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
    // Loading splits rows by hidden group and keeps the given order.
    let m = model([item("a"), item("b"), item("c"), item(clock)], hidden: ["b"])
    expect(m.shown == ["a", "c", clock], "shown row after load: \(m.shown)")
    expect(m.hidden == ["b"], "hidden row after load: \(m.hidden)")

    // Clicking a shown item hides it; no menu bar drag is needed.
    m.toggle("a")
    let hide = await nextChoice(m)
    expect(m.hidden == ["b", "a"], "toggle appends to hidden: \(m.hidden)")
    expect(hide?.hidden == ["b", "a"] && hide?.moved.isEmpty == true, "hide choice: \(String(describing: hide))")

    // Showing an item places it before the pinned clock.
    m.toggle("b")
    _ = await nextChoice(m)
    expect(m.shown == ["c", "b", clock], "shown item lands before the clock: \(m.shown)")

    // Pinned items never move.
    let pending = m.pending
    m.toggle(clock)
    m.nudge(clock, by: -1)
    expect(m.pending == pending && m.shown.last == clock, "pinned clock stays put")

    // Nudging reorders and asks for a menu bar drag; it can't pass the clock.
    m.nudge("b", by: -1)
    let nudge = await nextChoice(m)
    expect(m.shown == ["b", "c", clock], "nudge left: \(m.shown)")
    expect(nudge?.moved == ["b"], "nudge marks the item as moved")
    let before = m.shown
    m.nudge("c", by: 1)
    expect(m.shown == before, "nudge right stops before the clock: \(m.shown)")

    // Items with a note (cannot be hidden) explain why instead of moving.
    let locked = model([item("x", note: "Stays in the menu bar"), item(clock)])
    locked.toggle("x")
    expect(locked.shown == ["x", clock] && locked.notice == "Stays in the menu bar", "locked item refuses with a notice")

    // An item that can't be hidden can still be reordered within its row.
    let own = model([item("a"), item("self", note: "Stays in the menu bar"), item(clock)])
    own.nudge("self", by: -1)
    let ownMove = await nextChoice(own)
    expect(own.shown == ["self", "a", clock] && ownMove?.moved == ["self"], "unhideable item reorders: \(own.shown)")

    // A multi-item group crosses rows as one.
    let multi = model([item("k|1", group: "k"), item("k|2", group: "k"), item("z")])
    multi.toggle("k|2")
    let group = await nextChoice(multi)
    expect(multi.hidden == ["k|1", "k|2"] && multi.shown == ["z"], "group moves together: \(multi.hidden)")
    expect(group?.hidden == ["k", "k"], "choice lists the group per item")

    // Once edits settle, the row follows the order macOS reports.
    let order = model([item("a"), item("b"), item("c")])
    order.nudge("c", by: -1)
    _ = await nextChoice(order)
    order.editSucceeded(nativeOrder: ["c", "a", "b"])
    expect(order.shown == ["c", "a", "b"], "native order wins: \(order.shown)")

    // Dragging over a row picks the first tile to the right of the pointer.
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

// MARK: Icon cleanup

/// A PNG of a flat background with a filled square in the middle.
func capture(background: NSColor, glyph: NSColor) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    background.setFill(); NSRect(x: 0, y: 0, width: 40, height: 32).fill()
    glyph.setFill(); NSRect(x: 10, y: 8, width: 20, height: 16).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

@MainActor
func iconTests() {
    let group = Group(id: "test", name: "Test", settingsNames: [], glyphs: [])
    // 40 px captured over 20 pt means 2x; the 20×16 px square trims to 10×8 pt.
    let white = IconRenderer.icon(for: group, glyph: Glyph(itemID: "a", label: "a",
        snapshot: capture(background: .black, glyph: .white), width: 20, settled: true))
    expect(white.isTemplate, "monochrome icon becomes a template")
    expect(white.size == NSSize(width: 10, height: 8), "background trimmed away: \(white.size)")

    let red = IconRenderer.icon(for: group, glyph: Glyph(itemID: "b", label: "b",
        snapshot: capture(background: .black, glyph: .red), width: 20, settled: true))
    expect(!red.isTemplate, "colored icon keeps its colors")
}

// MARK: Applications folder

@MainActor
func relocationTests() {
    let check = RuntimeVisibility.isInApplicationsFolder
    expect(check(URL(fileURLWithPath: "/Applications/EnclosureBar.app")), "/Applications counts")
    expect(check(URL(fileURLWithPath: "/Applications/Utilities/EnclosureBar.app")), "subfolders count")
    expect(check(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/EnclosureBar.app")), "~/Applications counts")
    expect(!check(URL(fileURLWithPath: "/Users/someone/Downloads/EnclosureBar.app")), "Downloads does not")
    expect(!check(URL(fileURLWithPath: "/ApplicationsOld/EnclosureBar.app")), "a lookalike prefix does not")
}

// MARK: Menu bar windows

func inventoryTests() {
    let bar = CGRect(x: 0, y: 0, width: 1710, height: 38)
    expect(Inventory.isPlaced(CGRect(x: 1175, y: 7, width: 34, height: 24), in: bar), "a laid-out item is placed")
    // A stale duplicate bar reports its app items as 0×0 at the origin.
    expect(!Inventory.isPlaced(.zero, in: bar), "an empty frame at the origin is not placed")
    expect(!Inventory.isPlaced(CGRect(x: 0, y: 1200, width: 30, height: 24), in: bar), "an item on another display is not placed")
}

func diagnosticsLogTests() {
    for i in 0..<(Diagnostics.logLimit + 5) { Diagnostics.log("line \(i)") }
    let log = Diagnostics.recent
    expect(log.count == Diagnostics.logLimit, "log keeps \(Diagnostics.logLimit) lines: \(log.count)")
    expect(log.first?.hasSuffix("line 5") == true && log.last?.hasSuffix("line \(Diagnostics.logLimit + 4)") == true,
           "log drops the oldest lines first")
}

await settingsTests()
diagnosticsLogTests()
inventoryTests()
relocationTests()
iconTests()
print(failures == 0 ? "All unit tests passed" : "\(failures) unit test(s) failed")
exit(failures == 0 ? 0 : 1)
