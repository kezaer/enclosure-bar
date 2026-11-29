import AppKit

/// A user-facing error. The message is shown as is.
struct BarError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Thin, failure-tolerant wrappers around the Accessibility C API.
enum AX {
    static let system = AXUIElementCreateSystemWide()
    static let buttonRoles: Set<String> = ["AXMenuBarItem", "AXButton", "AXMenuButton"]
    /// Where the user grants Accessibility access on this macOS version.
    static let permissionHint = "Enable Enclosure Bar in System Settings → Privacy & Security → Device Control and Data Access, then try again."

    static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    static func element(_ element: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = attribute(element, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func children(_ element: AXUIElement, _ key: String = "AXChildren") -> [AXUIElement] {
        attribute(element, key) as? [AXUIElement] ?? []
    }

    static func string(_ element: AXUIElement, _ key: String) -> String {
        attribute(element, key) as? String ?? ""
    }

    static func role(_ element: AXUIElement) -> String { string(element, "AXRole") }

    static func pid(_ element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid
    }

    /// The element's frame in Quartz (top-left origin) coordinates, or `.zero`.
    static func frame(_ element: AXUIElement) -> CGRect {
        guard let value = attribute(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return .zero }
        var rect = CGRect.zero
        AXValueGetValue(value as! AXValue, .cgRect, &rect)
        return rect
    }

    static func hitTest(_ point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        return hit
    }

    @discardableResult
    static func press(_ element: AXUIElement) -> AXError {
        AXUIElementPerformAction(element, "AXPress" as CFString)
    }

    /// True when the button under the center of `rect` belongs to `pid` and
    /// sits at that position. Overflowed or animating items fail this check.
    static func isButton(of pid: pid_t, centeredIn rect: CGRect, tolerance: CGFloat = 2) -> Bool {
        guard let hit = hitTest(CGPoint(x: rect.midX, y: rect.midY)), AX.pid(hit) == pid,
              buttonRoles.contains(role(hit)) else { return false }
        let frame = frame(hit)
        return abs(frame.midX - rect.midX) <= tolerance && abs(frame.midY - rect.midY) <= tolerance
    }
}

extension Array {
    /// The sole element, or nil when the array is empty or ambiguous.
    var only: Element? { count == 1 ? first : nil }
}
