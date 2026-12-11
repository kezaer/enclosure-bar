import AppKit

func menuBarDragTests() {
    let start = CGPoint(x: 1400, y: 2)
    let target = CGPoint(x: 940, y: 58)
    var drag = MenuBarDrag()
    expect(drag.move(to: target) == nil, "an unrelated drag never opens the pill")
    drag.press("original", at: start)
    expect(drag.move(to: CGPoint(x: 1402, y: 3)) == nil, "jitter remains a click")
    expect(drag.release(at: start) == nil, "a Command-click leaves the pill closed")

    for first in [CGPoint(x: 1396, y: 2), CGPoint(x: 1480, y: 2), CGPoint(x: 1400, y: 20), target] {
        drag.press("original", at: start)
        expect(drag.move(to: first) == .began(first), "first drag is recognized regardless of direction")
        expect(drag.move(to: start) == .moved(start), "crossing the origin keeps the drag alive")
        expect(drag.move(to: target) == .moved(target), "sideways drag can then enter the pill")
        expect(drag.release(at: target) == .ended(groupID: "original", at: target),
               "the original group survives passing over other items")
        expect(drag.release(at: target) == nil, "the same drop is handled only once")
    }

    drag.press("cancelled", at: start)
    _ = drag.move(to: target)
    expect(drag.cancel() == .cancelled, "a new press cancels the previous drop target")
    expect(drag.release(at: target) == nil, "a cancelled drag cannot hide anything")
    drag.press("next", at: start)
    _ = drag.move(to: target)
    expect(drag.release(at: target) == .ended(groupID: "next", at: target), "a new gesture owns its source")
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
    drag.press("other.app", at: start)
    expect(drag.move(to: sideways) == .began(sideways), "pure horizontal motion starts tracking")
    expect(pill.dropPosition(at: sideways) == nil, "a native reorder cannot drop in the pill's shadow")
    expect(drag.move(to: target) == .moved(target), "turning down continues the same drag")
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
    for slot in slots {
        let id = String(slot.id.prefix { $0 != "|" })
        for top in [true, false] {
            changes.removeAll()
            let press = CGPoint(x: slot.rect.midX, y: top ? display.minY + 1 : slot.rect.midY)
            let sideways = CGPoint(x: display.midX, y: press.y)
            let down = CGPoint(x: sideways.x, y: display.minY + 60)
            try send(.leftMouseDown, press)
            try send(.leftMouseDragged, sideways)
            try send(.leftMouseDragged, down, local: top)
            try send(.leftMouseUp, down, local: top)
            expect(changes == [.began(sideways), .moved(down), .ended(groupID: id, at: down)],
                   "drag for \(id) from \(press) gave \(changes)")
        }
    }
    changes.removeAll()
    try send(.leftMouseDown, CGPoint(x: display.minX + 22, y: display.minY + 10))
    try send(.leftMouseDragged, CGPoint(x: display.midX, y: display.minY + 60))
    try send(.leftMouseUp, CGPoint(x: display.midX, y: display.minY + 60))
    expect(changes.isEmpty, "dragging the Apple menu is not a status item gesture")
    print("Replayed \(slots.count * 2) sideways drags across \(slots.count) visible status items, \(failures) failures")
}
