import AppKit

struct BarError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum AX {
    static let system = AXUIElementCreateSystemWide()
    static let buttonRoles: Set<String> = ["AXMenuBarItem", "AXButton", "AXMenuButton"]
    static let permissionHint = "Enable Enclosure Bar in System Settings → Privacy & Security → Device Control and Data Access, then try again."

    static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    static func attributes(_ element: AXUIElement, _ keys: [String]) -> [String: AnyObject] {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &values) == .success,
              let values = values as? [AnyObject] else { return [:] }
        return Dictionary(uniqueKeysWithValues: zip(keys, values))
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
        rect(from: attribute(element, "AXFrame"))
    }

    static func rect(from value: AnyObject?) -> CGRect {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return .zero }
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

    static func isButton(of pid: pid_t, centeredIn rect: CGRect, tolerance: CGFloat = 2) -> Bool {
        guard let hit = hitTest(CGPoint(x: rect.midX, y: rect.midY)), AX.pid(hit) == pid,
              buttonRoles.contains(role(hit)) else { return false }
        let frame = frame(hit)
        return abs(frame.midX - rect.midX) <= tolerance && abs(frame.midY - rect.midY) <= tolerance
    }
}

extension Array {
    var only: Element? { count == 1 ? first : nil }
}
