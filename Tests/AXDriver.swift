import AppKit
import ApplicationServices

// Private SkyLight calls to place a window on another Space without switching to it.
@_silgen_name("SLSMainConnectionID") func SLSMainConnectionID() -> Int32
@_silgen_name("SLSMoveWindowsToManagedSpace") func SLSMoveWindowsToManagedSpace(_ cid: Int32, _ windows: CFArray, _ space: UInt64)
@_silgen_name("SLSGetActiveSpace") func SLSGetActiveSpace(_ cid: Int32) -> UInt64

func attr(_ e: AXUIElement, _ k: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, k as CFString, &v); return v }
func str(_ e: AXUIElement, _ k: String) -> String { attr(e, k) as? String ?? "" }
func kids(_ e: AXUIElement) -> [AXUIElement] { attr(e, "AXChildren") as? [AXUIElement] ?? [] }
func actions(_ e: AXUIElement) -> [String] { var n: CFArray?; AXUIElementCopyActionNames(e, &n); return n as? [String] ?? [] }
func label(_ e: AXUIElement) -> String { [str(e, "AXDescription"), str(e, "AXTitle"), str(e, "AXValue")].first { !$0.isEmpty } ?? "" }

let running = NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.kezaer.enclosure-bar").first
if running == nil && !["bar", "space"].contains(CommandLine.arguments.dropFirst().first ?? "") { print("not running"); exit(1) }
let app = running ?? NSRunningApplication.current
let root = AXUIElementCreateApplication(app.processIdentifier)
func window() -> AXUIElement? { (attr(root, "AXWindows") as? [AXUIElement])?.first { str($0, "AXTitle") == "Enclosure Bar" } }
func all(_ e: AXUIElement, depth: Int = 0, into out: inout [(AXUIElement, Int)]) {
    out.append((e, depth)); for k in kids(e) { all(k, depth: depth + 1, into: &out) }
}
func elements() -> [AXUIElement] { guard let w = window() else { return [] }; var o = [(AXUIElement, Int)](); all(w, into: &o); return o.map(\.0) }
func find(_ key: String) -> AXUIElement? {
    let es = elements()
    return es.first { str($0, "AXIdentifier") == key } ?? es.first { label($0) == key }
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "tree":
    guard let w = window() else { print("no settings window"); exit(1) }
    var o = [(AXUIElement, Int)](); all(w, into: &o)
    for (e, d) in o {
        let acts = actions(e).map { $0.components(separatedBy: "\n")[0].replacingOccurrences(of: "Name:", with: "") }
        print(String(repeating: "  ", count: d) + "\(str(e, "AXRole")) id=\(str(e, "AXIdentifier")) label=\(label(e).prefix(40)) \(acts.isEmpty ? "" : "actions=\(acts)")")
    }
case "row":
    let parts = elements().compactMap { e -> String? in
        if str(e, "AXRole") == "AXStaticText" && label(e) == "Enclosure Bar" { return "||" }
        return str(e, "AXRole") == "AXButton" && !str(e, "AXIdentifier").isEmpty ? str(e, "AXIdentifier") : nil
    }
    print(parts.joined(separator: " "))
case "act":
    guard let e = find(args[1]) else { print("not found: \(args[1])"); exit(1) }
    let wanted = args.count > 2 ? args[2] : "AXPress"
    guard let name = actions(e).first(where: { $0 == wanted || $0.contains("Name:\(wanted)") }) else { print("no action \(wanted) in \(actions(e))"); exit(1) }
    print("perform", wanted, AXUIElementPerformAction(e, name as CFString).rawValue)
case "value":
    guard let e = find(args[1]) else { print("not found"); exit(1) }
    print(attr(e, "AXValue") ?? "nil")
case "toSpace":
    let cid = SLSMainConnectionID()
    let infos = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String: Any]]
    let ids = infos.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 0 }.compactMap { $0[kCGWindowNumber as String] as? Int }
    SLSMoveWindowsToManagedSpace(cid, ids as CFArray, UInt64(args[1])!)
    print("moved", ids, "active space", SLSGetActiveSpace(cid))
case "bar":  // the active menu bar: on macOS 27 only it lays out apps' items
    guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first else { exit(1) }
    var bars = [[(CGFloat, String)]]()
    for w in attr(AXUIElementCreateApplication(agent.processIdentifier), "AXWindows") as? [AXUIElement] ?? [] {
        var bar = CGRect.zero
        if let v = attr(w, "AXFrame") { AXValueGetValue(v as! AXValue, .cgRect, &bar) }
        guard bar.height > 0, bar.height <= 80 else { continue }
        var items = [(CGFloat, String)]()
        for wrapper in kids(w) where str(wrapper, "AXRole") == "AXGroup" {
            var el = kids(wrapper).first
            while let x = el, { var p: pid_t = 0; AXUIElementGetPid(x, &p); return p }() == agent.processIdentifier, str(x, "AXRole") == "AXGroup" { el = kids(x).first }
            guard let e = el else { continue }
            var pid: pid_t = 0; AXUIElementGetPid(e, &pid)
            var f = CGRect.zero
            if let v = attr(e, "AXFrame") { AXValueGetValue(v as! AXValue, .cgRect, &f) }
            guard f.width > 0, bar.intersects(f) else { continue }
            let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "?"
            items.append((f.minX, id == "com.apple.MenuBarAgent" ? str(e, "AXIdentifier") : id))
        }
        bars.append(items)
    }
    let active = bars.max { $0.count < $1.count } ?? []
    print(active.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: " "))
case "space":
    print(SLSGetActiveSpace(SLSMainConnectionID()))
case "bounds":  // bounds <display id>: x y width height
    let b = CGDisplayBounds(CGDirectDisplayID(UInt32(args[1])!))
    print(Int(b.minX), Int(b.minY), Int(b.width), Int(b.height))
case "click":  // click <x> <y>: a real click, e.g. to make a display's menu bar the active one
    let point = CGPoint(x: Double(args[1])!, y: Double(args[2])!)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
case "windows":  // x y of each of the app's on-screen windows, with its layer
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where (w["kCGWindowOwnerPID"] as? Int32) == app.processIdentifier {
        let b = w["kCGWindowBounds"] as? [String: Double] ?? [:]
        print(w["kCGWindowLayer"] ?? 0, Int(b["X"] ?? 0), Int(b["Y"] ?? 0))
    }
default:
    print("usage: tree | row | act <id> [action] | value <id> | toSpace <sid> | space | bar | bounds <display> | click <x> <y> | windows")
}
