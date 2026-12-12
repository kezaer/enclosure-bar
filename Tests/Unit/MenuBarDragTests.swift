import AppKit

func menuBarDragTests() {
    let start = CGPoint(x: 1175, y: 2)
    let target = CGPoint(x: 940, y: 58)
    var drag = MenuBarDrag()
    expect(drag.move(to: target) == nil, "an unrelated drag never opens the pill")
    drag.press("original", at: start, barBottom: 39)
    expect(drag.move(to: CGPoint(x: 1177, y: 3)) == nil, "jitter remains a click")
    expect(drag.release(at: start) == nil, "a Command-click leaves the pill closed")

    // The leftmost icon can traverse the whole bar with no pill work.
    for direction in [-1.0, 1.0] {
        drag.press("leftmost", at: start, barBottom: 39)
        for dx in 1...500 {
            let point = CGPoint(x: start.x + CGFloat(dx) * direction, y: CGFloat(dx % 39))
            expect(drag.move(to: point) == nil, "sideways motion never touches the pill")
        }
        expect(drag.release(at: CGPoint(x: 1675, y: 38)) == nil, "sideways release stays a native reorder")
        expect(drag.move(to: target) == nil, "a completed reorder cannot later hide an item")
    }

    drag.press("original", at: start, barBottom: 39)
    expect(drag.move(to: CGPoint(x: 1590, y: 30)) == nil, "a sideways move stays native")
    expect(drag.move(to: target) == .began(target), "turning down opens the pill")
    let edge = CGPoint(x: target.x, y: 38)
    expect(drag.move(to: edge) == .moved(edge), "small edge jitter does not reopen the panel")
    expect(drag.move(to: start) == .cancelled, "returning into the bar closes the target")
    expect(drag.move(to: target) == .began(target), "turning down again reuses the original press")
    expect(drag.release(at: target) == .ended(groupID: "original", at: target), "press identity survives multiple turns")
    expect(drag.release(at: target) == nil, "the same drop is handled only once")

    drag.press("edge", at: CGPoint(x: 700, y: 37), barBottom: 39)
    expect(drag.move(to: CGPoint(x: 701, y: 40)) == nil, "jitter at the bottom edge still needs a deliberate drag")
    expect(drag.move(to: target) == .began(target), "drag straight down from the bottom edge")
    expect(drag.release(at: edge) == .cancelled, "a final release in the bar cancels even without another move")
    drag.press("cancelled", at: start, barBottom: 39)
    _ = drag.move(to: target)
    expect(drag.cancel() == .cancelled, "a new press cancels the previous drop target")
    expect(drag.release(at: target) == nil, "a cancelled drag cannot hide anything")

    drag.press("other display", at: CGPoint(x: -1400, y: -230), barBottom: -220)
    let secondTarget = CGPoint(x: -1000, y: -208)
    expect(drag.move(to: secondTarget) == .began(secondTarget), "the threshold is relative to the source display")
}

/// Replay a sideways drag and a downward turn against the actual offscreen
/// pill layout. No mouse event is posted to the session.
@MainActor
func menuBarDropTests(pill: PillPanel, panel: NSPanel, area: NSRect) {
    guard let primary = NSScreen.screens.first else { return expect(false, "a screen is required") }
    func quartz(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x, y: primary.frame.maxY - y)
    }
    let start = quartz(panel.frame.maxX, area.maxY + 22)
    let x = panel.frame.minX + UILayout.Pill.shadowRoom + 7
    let sideways = quartz(x, area.maxY + 1)
    let target = quartz(x, panel.frame.midY)
    var drag = MenuBarDrag()
    drag.press("other.app", at: start, barBottom: primary.frame.maxY - area.maxY)
    expect(drag.move(to: sideways) == nil, "pure horizontal motion leaves the panel alone")
    expect(pill.dropPosition(at: sideways) == nil, "a native reorder cannot drop in the pill's shadow")
    expect(drag.move(to: target) == .began(target), "turning down starts the drop interaction")
    expect(pill.dropPosition(at: target)??.groupID == "pill-item-0", "a downward turn can insert at the first tile")
    let end = quartz(panel.frame.maxX - UILayout.Pill.shadowRoom - 6, panel.frame.midY)
    if case .some(.none) = pill.dropPosition(at: end) {} else { expect(false, "the trailing edge appends") }
    expect(pill.dropPosition(at: quartz(x, panel.frame.minY - 2)) == nil, "release below pill cancels")
    expect(drag.release(at: target) == .ended(groupID: "other.app", at: target), "original app delivered at release")
}

/// Optional read-only integration check. Use real AX elements but pass events
/// straight to an unregistered monitor. Never post input or open the pill.
@MainActor
func probeMenuBarDrags() throws {
    let display = CGDisplayBounds(CGMainDisplayID())
    let slots = try MenuBarOrder.layouts().flatMap { $0 }.filter { slot in
        display.contains(CGPoint(x: slot.rect.midX, y: slot.rect.midY)) &&
        !slot.id.hasPrefix("io.github.kezaer.enclosure-bar") &&
        AX.isButton(of: AX.pid(slot.item.element), centeredIn: slot.rect)
    }
    guard !slots.isEmpty else { throw BarError("No visible status items to probe.") }
    let monitor = MenuBarClickMonitor(open: { expect(false, "opened on a drag") }, dismiss: {})
    var changes = [MenuBarDrag.Change]()
    monitor.onBarDrag = { changes.append($0) }
    func send(_ type: CGEventType, _ point: CGPoint, local: Bool = false) throws {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        else { throw BarError("Cannot create an in-memory event.") }
        event.flags = .maskCommand
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        guard let mouse = NSEvent(cgEvent: event) else { throw BarError("Cannot convert an in-memory event.") }
        monitor.handle(mouse, local: local)
    }
    let first = slots.min { $0.rect.midX < $1.rect.midX }!
    for slot in slots {
        let id = String(slot.id.prefix { $0 != "|" })
        for top in [true, false] {
            changes.removeAll()
            let press = CGPoint(x: slot.rect.midX, y: top ? display.minY + 1 : slot.rect.midY)
            let sideways = CGPoint(x: slot.id == first.id ? press.x + 180 : display.midX, y: press.y)
            let down = CGPoint(x: sideways.x, y: display.minY + 60)
            try send(.leftMouseDown, press)
            try send(.leftMouseDragged, sideways)
            try send(.leftMouseUp, sideways, local: top)
            expect(changes.isEmpty, "sideways reorder for \(id) should not show the pill")
            changes.removeAll()
            try send(.leftMouseDown, press)
            try send(.leftMouseDragged, sideways)
            try send(.leftMouseDragged, down, local: top)
            try send(.leftMouseUp, down, local: top)
            expect(changes == [.began(down), .ended(groupID: id, at: down)],
                   "drag for \(id) from \(press) gave \(changes)")
        }
    }
    changes.removeAll()
    try send(.leftMouseDown, CGPoint(x: display.minX + 22, y: display.minY + 10))
    try send(.leftMouseDragged, CGPoint(x: display.midX, y: display.minY + 60))
    try send(.leftMouseUp, CGPoint(x: display.midX, y: display.minY + 60))
    expect(changes.isEmpty, "dragging the Apple menu is not a status item gesture")
    print("Replayed \(slots.count * 2) native reorders and \(slots.count * 2) turns down across \(slots.count) visible status items, \(failures) failures")
}

func interruptedDragTests() {
    var numbers = DragNumbers(seed: 12_590)
    expect(numbers.next() == 12_591 && numbers.next() == 12_592, "rapid retries have distinct event numbers")
    var wrap = DragNumbers(seed: 32_766)
    expect(wrap.next() == 32_767 && wrap.next() == 1, "drag event numbers stay nonzero at rollover")
    let input = ReorderInput()
    input.observe(.leftMouseUp)
    expect(input.unchanged, "the original release cannot cancel recovery")
    input.observe(.mouseMoved)
    expect(!input.unchanged && input.pointerMoved && !input.newLeftClick, "yield to motion but balance the synthetic press")
    input.observe(.leftMouseDown)
    expect(input.newLeftClick && input.newClick, "never release a later press")
    for type in [NSEvent.EventType.scrollWheel, .keyDown, .otherMouseDown, .rightMouseDown, .leftMouseDragged] {
        let other = ReorderInput()
        other.observe(type)
        expect(!other.unchanged && !other.newLeftClick, "new input supersedes a recovery immediately")
    }
    let bar = CGRect(x: 0, y: 0, width: 1800, height: 39)
    let press = CGPoint(x: 1170, y: 2)
    let window = CGRect(x: 1134, y: -41, width: 72, height: 80)
    var watch = DragWindowWatch()
    func sample(_ frames: [Int: CGRect], _ time: Double, held: Bool = true) -> DragWindowWatch.Result {
        watch.sample(frames, press: press, bar: bar, time: time, held: held)
    }
    expect(sample([:], 0) == .waiting, "a missing window alone cannot trigger recovery")
    expect(sample([53: window.offsetBy(dx: 120, dy: 0)], 0.02) == .waiting, "ignore unrelated windows")
    expect(sample([:], 0.04) == .waiting, "other windows disappearing does not arm recovery")
    expect(sample([10: window], 0.06) == .waiting, "the native drag appears")
    let started = watch
    expect(sample([:], 0.11) == .waiting, "a single missed observation is inconclusive")
    expect(sample([:], 0.13) == .interrupted, "recover a short-lived stationary window while still held")
    watch = started
    expect(sample([10: window.offsetBy(dx: 7, dy: 0)], 0.08) == .moving(10), "retain the exact native window")
    watch = started
    expect(sample([10: window], 0.26) == .ignore, "a sustained stationary window is inconclusive")
    watch = started
    expect(sample([:], 0.14, held: false) == .ignore, "never retry a normal mouse-up")
    watch = started
    _ = sample([:], 0.08)
    _ = sample([10: window], 0.10)
    expect(sample([:], 0.12) == .waiting, "a reappearing window resets the missing count")
    watch = DragWindowWatch()
    _ = sample([54: window.offsetBy(dx: 18, dy: 0)], 0.02)
    _ = sample([:], 0.06)
    expect(sample([:], 0.08) == .interrupted, "a quick start can put the first frame past the press")
    watch = started
    expect(sample([:], 0.215) == .waiting && sample([:], 0.23) == .interrupted,
           "the disappearance must start within 160 ms, the confirmation can come later")
    watch = DragWindowWatch()
    let widget = CGRect(x: 1086, y: 4, width: 168, height: 32)
    let fast = CGRect(x: 1159, y: -41, width: 168, height: 80)
    _ = watch.sample([24: fast], press: press, bar: bar, time: 0, held: true,
                     wideFrame: widget, pointer: CGPoint(x: 1250, y: 19))
    expect(sample([24: fast.offsetBy(dx: 7, dy: 0)], 0.03) == .moving(24), "fast wide drag follows the pointer")
    watch = DragWindowWatch()
    _ = watch.sample([24: fast], press: press, bar: bar, time: 0, held: true,
                     wideFrame: widget, pointer: CGPoint(x: 1300, y: 19))
    _ = sample([:], 0.03)
    expect(sample([:], 0.05) == .waiting, "a distant window with matching width is not evidence")

    func slot(_ id: String, _ x: CGFloat, width: CGFloat = 40) -> BarSlot {
        let item = Item(element: AX.system, itemID: id, label: id)
        return BarSlot(id: id, item: item, rect: CGRect(x: x, y: 5, width: width, height: 29))
    }
    let row = [slot("a", 1150), slot("b", 1190), slot("c", 1230, width: 150), slot("com.apple.menuextra.clock", 1380)]
    func drop(_ x: CGFloat, _ y: CGFloat = 15, from start: CGPoint = press,
              group: String = "a", slots: [BarSlot]? = nil) -> ReorderDrop? {
        ReorderDrop.resolve(slots ?? row, group: group, press: start, drop: CGPoint(x: x, y: y), bar: bar, session: .interrupted)
    }
    expect(drop(1218)?.neighbor.id == "b" && drop(1218)?.after == true, "leftmost crosses one neighbor")
    expect(drop(1270)?.neighbor.id == "b", "a wide icon must be crossed halfway")
    expect(drop(1390)?.neighbor.id == "c", "skip the pinned clock")
    expect(drop(1155, from: CGPoint(x: 1300, y: 15), group: "c")?.after == false, "can move to the beginning")
    expect(drop(1199) == nil && drop(1175) == nil, "a drop within the same gap stays put")
    expect(drop(1218, 40) == nil && drop(1218, -2) == nil, "do not recover on another surface")
    expect(drop(1218, from: CGPoint(x: 1170, y: -15)) == nil, "a press on another display cannot start a reorder")
    expect(drop(1218, group: "b") == nil, "an item that moved out of the pressed slot is left alone")
    expect(drop(1218, slots: row + [slot("a|other", 1480)]) == nil, "do not guess the button of a multi-item app")
    expect(drop(1218, from: CGPoint(x: 1400, y: 10), group: "com.apple.menuextra.clock") == nil,
           "never move the clock")

    let wide = [slot("left", 1195.5, width: 46), slot("widget", 1241.5, width: 167),
                slot("right", 1408.5, width: 64), slot("com.apple.menuextra.clock", 1472.5)]
    let owner = AXUIElementCreateApplication(getpid())
    let pressed = BarSlot(id: "widget", item: Item(element: owner, itemID: "", label: ""), rect: wide[1].rect)
    let lifted = Item(element: owner, itemID: "live", label: "", observedFrame: .zero)
    let record = Group(id: "widget", name: "Widget", settingsNames: [], glyphs: [])
    func layout(_ items: [Item], press: BarSlot? = nil) -> [BarSlot] {
        MenuBarOrder.slots(in: ["widget": LiveGroup(record: record, items: items)], preserving: press)
    }
    let saved = layout([lifted], press: pressed).only
    expect(saved?.rect == pressed.rect && saved?.item.itemID == "live", "use the press position with the current AX item")
    expect(layout([lifted]).isEmpty, "ordinary inventory still omits zero frames")
    expect(layout([lifted, lifted], press: pressed).isEmpty, "never guess a lifted multi-button item")
    let replacement = Item(element: AXUIElementCreateApplication(1), itemID: "new", label: "", observedFrame: .zero)
    expect(layout([replacement], press: pressed).isEmpty, "a relaunched app cannot inherit an old press")
    var relocated = lifted
    relocated.observedFrame = pressed.rect.offsetBy(dx: 64, dy: 0)
    expect(layout([relocated]).only?.rect == relocated.observedFrame, "ordinary inventory follows the current position")
    expect(!pressed.matches(.zero) && !pressed.matches(pressed.rect.offsetBy(dx: 64, dy: 0)),
           "an actual change still prevents an assisted press")
    expect(pressed.matches(pressed.rect.offsetBy(dx: 1, dy: 0)), "allow AX rounding at the press")
    let center = CGPoint(x: pressed.rect.midX, y: pressed.rect.midY)
    expect(pressed.classify(at: center, role: "AXMenuBar", sameProcess: false, frame: bar) == .background,
           "the bar can remain exposed after a native drag restores both frames")
    expect(pressed.classify(at: center, role: "AXMenuBarItem", sameProcess: true, frame: pressed.rect) == .button,
           "only a button at its original center is ready")
    expect(pressed.classify(at: center, role: "AXButton", sameProcess: false, frame: pressed.rect) == .changed &&
           pressed.classify(at: center, role: "AXButton", sameProcess: true,
                            frame: pressed.rect.offsetBy(dx: 15, dy: 0)) == .changed &&
           pressed.classify(at: center, role: "AXWindow", sameProcess: false, frame: bar) == .changed &&
           pressed.classify(at: center, role: "AXMenuBar", sameProcess: false, frame: .zero) == .changed,
           "a new owner, moved button, overlay or missing bar invalidates the press")
    var relaunched = replacement
    relaunched.observedFrame = pressed.rect
    expect(layout([relaunched], press: pressed).isEmpty, "even an identical position cannot pass a press to a new process")
    for x: CGFloat in [1324.5, 1342.5, 1373.5, 1393.5, 1418.5] {
        var floating = lifted
        floating.observedFrame = pressed.rect.offsetBy(dx: x - pressed.rect.midX, dy: 0)
        let slots = layout([floating], press: pressed) + [wide[2]]
        let target = ReorderDrop.resolve(slots, group: "widget", press: CGPoint(x: 1340, y: 16),
                                         drop: CGPoint(x: 1418.5, y: 16), bar: bar, session: .moving(42))
        expect(target?.neighbor.id == "right" && target?.source.rect == pressed.rect,
               "the recorded floating positions all produce the same target")
    }
    func swap(_ x: CGFloat, start: CGFloat = 1325, session: ReorderDrop.Session = .moving(42),
              visited: ClosedRange<CGFloat>? = nil) -> ReorderDrop? {
        ReorderDrop.resolve(wide, group: "widget", press: CGPoint(x: start, y: 19),
                            drop: CGPoint(x: x, y: 19), bar: bar, session: session, visited: visited)
    }
    expect(swap(1279)?.neighbor.id == "left" && swap(1279)?.session == .moving(42), "one slot left inside a wide item")
    expect(swap(1389)?.neighbor.id == "right" && swap(1389)?.after == true, "one wider slot right")
    let leftPath = swap(1279)?.path(releasedAt: CGPoint(x: 1279, y: 4))
    expect(leftPath?.start.x == 1279 && leftPath?.end.x == 1208.5, "resume at release and clear the left neighbor")
    let rightPath = swap(1389)?.path(releasedAt: CGPoint(x: 1389, y: 20))
    expect(rightPath?.start.x == 1389 && rightPath?.end.x == 1450.5, "shorten a rightward recovery too")
    let longPath = swap(1214, session: .interrupted)?.path(releasedAt: CGPoint(x: 1214, y: 19))
    expect(longPath?.start.x == 1255.5, "the recovered press stays inside the original wide button")
    let narrowPath = drop(1218)?.path(releasedAt: CGPoint(x: 1218, y: 19))
    expect(narrowPath?.start.x == 1170 && narrowPath?.end.x == 1225, "retain the narrow drag path")
    expect(swap(1279, session: .interrupted)?.neighbor.id == "left", "the same short drop after an interruption")
    expect(swap(1300) == nil && swap(1370) == nil, "ignore small movements relative to each slot")
    expect(swap(1320, start: 1390) == nil && swap(1279, start: 1260) == nil, "do not swap back toward the center")
    expect(swap(1214)?.session == .moving(42) && swap(1445)?.session == .moving(42),
           "keep checking a marked swap until macOS has placed the item")
    expect(swap(1445, visited: 1200...1445) == nil && swap(1180) == nil, "do not take over a longer native drag")
    let rightSwap = swap(1418.5, start: 1340)
    expect(rightSwap?.isPlaced(sourceFrame: wide[1].rect.offsetBy(dx: 125, dy: 0), neighborFrame: wide[2].rect) == false,
           "passing the neighbor in midair is not a completed swap")
    expect(rightSwap?.isPlaced(sourceFrame: wide[1].rect.offsetBy(dx: 64, dy: 0),
                               neighborFrame: wide[2].rect.offsetBy(dx: -167, dy: 0)) == true,
           "confirm a rightward swap from both buttons")
    expect(swap(1279)?.isPlaced(sourceFrame: wide[1].rect.offsetBy(dx: -46, dy: 0),
                                neighborFrame: wide[0].rect.offsetBy(dx: 167, dy: 0)) == true,
           "confirm a leftward swap from both buttons")
    let landingRight = (0...12).map { ReorderDrop.landingX(from: 1392.5, to: 1451.5, step: $0) }
    let landingLeft = (0...12).map { ReorderDrop.landingX(from: 1321.5, to: 1262.5, step: $0) }
    expect(landingRight.first == 1448.5 && landingRight.last == 1451.5 && landingRight == landingRight.sorted(),
           "the first frame starts over the neighbor and settles without reversing")
    expect(landingLeft.first == 1265.5 && landingLeft.last == 1262.5 && landingLeft == landingLeft.sorted(by: >),
           "leftward placement also stays in the target slot")
    expect(ReorderDrop.landingX(from: 90, to: 94, step: 0) == 92, "never start behind the press on a tiny move")
    for width: CGFloat in [20, 33, 46, 59, 64, 66] {
        let small = slot("small", 1406.5, width: width)
        let request = ReorderDrop(source: wide[1], neighbor: small, after: true, session: .interrupted)
        let path = request.path(releasedAt: CGPoint(x: 1389, y: 16))
        let first = ReorderDrop.landingX(from: path.start.x, to: path.end.x, step: 0)
        expect(first > small.rect.midX + 0.5 && first < small.rect.maxX,
               "a first-frame drop crosses even the half-point AX rounding gap")
    }
    expect(rightSwap?.canSwapNeighbor == true && rightSwap?.swapPath().start.x == 1440.5 &&
           rightSwap?.swapPath().end.x == 1273.5, "the small neighbor can move left instead of lifting Pacemark again")
    let leftSwap = swap(1214, start: 1280, session: .interrupted)
    expect(leftSwap?.canSwapNeighbor == true && leftSwap?.swapPath().start.x == 1218.5 &&
           leftSwap?.swapPath().end.x == 1385.5, "swap the narrow button to the right")
    expect(swap(1356, start: 1292)?.neighbor.id == "right", "one slot from an off-center grab")
    expect(swap(1330, start: 1266) == nil, "a return to center cancels an off-center grab")
    func reversible(_ neighbor: BarSlot) -> Bool {
        ReorderDrop(source: wide[1], neighbor: neighbor, after: true, session: .interrupted).canSwapNeighbor
    }
    expect(!reversible(slot("com.apple.menuextra.battery", 1408.5)) && !reversible(slot("other|button", 1408.5)) &&
           !reversible(slot("other/key", 1408.5)), "never substitute system or multi-button items")
    expect(!reversible(slot("other", 1428)) && !reversible(slot("other", 1408.5, width: 16)) &&
           !reversible(slot("other", 1408.5, width: 100)), "never reverse across a gap, spacer or another wide item")
    expect(swap(1214, session: .interrupted)?.neighbor.id == "left", "an interrupted long drag still crosses the neighbor")
    expect(swap(1279, visited: 1200...1325) == nil && swap(1389, visited: 1325...1450) == nil,
           "returning after crossing a neighbor cancels the shortcut")
    // Replay the 63 pt off-center grab that failed when a 193 ms system
    // drag ended outside the watcher's interruption window.
    let reversed = [slot("small", 1241.5, width: 64), slot("widget", 1305.5, width: 167)]
    let missed = ReorderDrop.resolve(reversed, group: "widget", press: CGPoint(x: 1328.5, y: 16),
                                     drop: CGPoint(x: 1265.5, y: 16), bar: bar, session: .unconfirmed)
    expect(missed?.neighbor.id == "small" && missed?.after == false, "mark the swap without a window sample")
    expect(missed?.acceptsRelease(marked: missed, commandHeld: true) == true, "complete a marked Command-drag")
    expect(missed?.acceptsRelease(marked: nil, commandHeld: true) == false &&
           missed?.acceptsRelease(marked: missed, commandHeld: false) == false &&
           missed?.acceptsRelease(marked: rightSwap, commandHeld: true) == false,
           "a missing or different marker or releasing Command cancels an unconfirmed swap")
    expect(swap(1389, session: .unconfirmed)?.neighbor.id == "right", "a short full-slot drag can mark early")
    expect(swap(1442, start: 1405, session: .unconfirmed) == nil, "an edge grab must travel far enough")
    expect(swap(1389, session: .unconfirmed, visited: 1325...1450) == nil &&
           swap(1180, session: .unconfirmed) == nil, "skip reversals and overshoots without a window sample")
    expect(ReorderDrop.resolve(row, group: "a", press: press, drop: CGPoint(x: 1220, y: 19),
                               bar: bar, session: .unconfirmed) == nil, "an unseen narrow drag stays native")
    expect(ReorderDrop.resolve(row, group: "a", press: press, drop: CGPoint(x: 1220, y: 19),
                               bar: bar, session: .moving(42)) == nil, "narrow native drags stay native")
}
