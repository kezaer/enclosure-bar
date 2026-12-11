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
