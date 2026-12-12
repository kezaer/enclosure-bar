import AppKit

@MainActor
func settingsDropTests() async {
    guard let screen = NSScreen.screens.first else { return expect(false, "a screen is required") }
    let x = screen.frame.midX
    func slot(_ id: String, _ offset: CGFloat) -> BarSlot {
        BarSlot(id: id, item: Item(element: AX.system, itemID: id, label: id),
                rect: CGRect(x: x + offset, y: 3, width: 40, height: 24))
    }
    let control = "com.apple.menuextra.controlcenter"
    let row = [slot("a", 0), slot("b", 40), slot(control, 80), slot(clock, 120)]
    let point = CGPoint(x: x + 42, y: 15)
    let gap = PillDrag.destination(in: row, at: point)
    expect(gap?.before == "b" && gap?.x == x + 40, "the insertion line matches the selected neighbor")
    expect(PillDrag.destination(in: row, at: CGPoint(x: x - 55, y: 2))?.before == "a",
           "empty space on the left inserts at the beginning")
    expect(PillDrag.destination(in: row, at: CGPoint(x: x + 160, y: 15))?.before == control,
           "drop past the clock stays before Control Center")
    expect(PillDrag.destination(in: Array(row.prefix(2)), at: CGPoint(x: x + 100, y: 15))?.before == nil,
           "the last gap is available on a bar without pinned items")
    expect(PillDrag.destination(in: row, at: CGPoint(x: x, y: 140)) == nil, "no marker away from the bar")
    expect(PillDrag.barPoint(for: NSPoint(x: point.x, y: screen.frame.maxY - 15)) == point,
           "translate the outside pointer into menu bar coordinates")
    expect(PillDrag.barPoint(for: NSPoint(x: point.x, y: screen.frame.midY)) == nil,
           "releasing over the desktop has no destination")

    let tiles = [item("a"), item("b"), item(control), item(clock),
                 item("app|1", group: "app"), item("app|2", group: "app"), item("other")]
    let m = model(tiles, hidden: ["app", "other"])
    m.dropOnBar("app|2", at: point, gap: gap)
    expect(m.shown == ["a", "app|1", "app|2", "b", control, clock] && m.hidden == ["other"],
           "both rows reflect the whole group immediately")
    expect(m.pending == 1, "one external drop queues a single Settings edit")
    if m.pending == 1 {
        let edit = await nextChoice(m)
        expect(edit?.shown == m.shown && edit?.hiddenGroups == ["other"] && edit?.moved == ["app|1", "app|2"],
               "persist the new hidden list and place both restored buttons")
        expect(edit?.unresolvedBarPoint == nil, "preserve the marked neighbor when the layout is available")
        m.editSucceeded(nativeOrder: ["app|1", "app|2", "a", "b", control, clock])
        expect(m.shown.first == "app|1" && m.hidden == ["other"] && m.pending == 0,
               "the rows settle to the verified native order")
    }
    m.dropOnBar("app|2", at: point, gap: gap)
    m.dropOnBar(clock, at: point, gap: gap)
    expect(m.pending == 0, "an already shown or pinned tile cannot be restored twice")

    let quick = model(tiles, hidden: ["app", "other"])
    quick.dropOnBar("app|2", at: point, gap: nil)
    guard quick.pending == 1, let edit = await nextChoice(quick) else { return expect(false, "queue a quick release") }
    let resolved = try? edit.resolved(in: row)
    expect(resolved?.shown == ["a", "app|1", "app|2", "b", control, clock] &&
           resolved?.hiddenGroups == ["other"] && resolved?.moved == ["app|1", "app|2"],
           "a drop before the preview loads uses the release point once the layout arrives")
    expect((try? edit.resolved(in: [])) == nil, "a vanished display cannot silently append the group")

    let saved = ["a", "closed", "b", "other", "also-closed"].map {
        Group(id: $0, name: $0, settingsNames: [], glyphs: [])
    }
    let same = SettingsChoice(hiddenGroups: ["a", "b", "other"], shown: [], moved: [])
    expect(same.orderedGroups(saved) == saved, "showing an unrelated tile leaves closed apps in place")
    let reorder = SettingsChoice(hiddenGroups: ["b", "other", "a"], shown: [], moved: [])
    expect(reorder.orderedGroups(saved).map(\.id) == ["b", "closed", "other", "a", "also-closed"],
           "reorder only the listed slots while preserving every hidden group")

    let locked = model([item("hidden", lockReason: "Locked"), item("a")], hidden: ["hidden"])
    locked.dropOnBar("hidden", at: point, gap: gap)
    expect(locked.pending == 0 && locked.hidden == ["hidden"], "lock rules also apply to an external drop")
    let cancelled = model(tiles, hidden: ["other"])
    cancelled.dragChanged("other", to: .zero)
    cancelled.cancelDrag()
    cancelled.dragEnded()
    expect(cancelled.pending == 0 && cancelled.drag == nil && cancelled.hidden == ["other"], "cancel discards the press")
    cancelled.finish()
    cancelled.dropOnBar("other", at: point, gap: gap)
    expect(cancelled.pending == 0 && cancelled.hidden == ["other"], "closing Settings invalidates a drop")
}
