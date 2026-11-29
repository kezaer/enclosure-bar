import AppKit

/// The look of Enclosure Bar's own menu bar icon.
enum StatusIconStyle: String, CaseIterable, Identifiable {
    case dot, middleDot, ring, pill, dots, bar

    var id: String { rawValue }

    var name: String {
        switch self {
        case .dot: "Dot"
        case .middleDot: "Middle Dot"
        case .ring: "Ring"
        case .pill: "Pill"
        case .dots: "Dots"
        case .bar: "Bar"
        }
    }

    /// A small template image drawn for the menu bar.
    var image: NSImage {
        let size: NSSize = switch self {
        case .dot, .ring: NSSize(width: 8, height: 8)
        case .middleDot: NSSize(width: 4, height: 4)
        case .pill: NSSize(width: 12, height: 6)
        case .dots: NSSize(width: 14, height: 4)
        case .bar: NSSize(width: 3, height: 12)
        }
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.set()
            switch self {
            case .dot, .middleDot:
                NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            case .ring:
                let path = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
                path.lineWidth = 1.5
                path.stroke()
            case .pill:
                NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            case .dots:
                for i in 0..<3 {
                    NSBezierPath(ovalIn: NSRect(x: CGFloat(i) * 5, y: 0, width: 4, height: 4)).fill()
                }
            case .bar:
                NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Enclosure Bar"
        return image
    }
}

/// User preferences that affect the app chrome.
@MainActor
@Observable
final class Preferences {
    static let shared = Preferences()

    private static let showIconKey = "ShowStatusIcon"
    private static let iconStyleKey = "StatusIconStyle"

    /// When false, the pill opens only from an empty spot in the menu bar or ⌥Space.
    var showsStatusIcon: Bool {
        didSet { UserDefaults.standard.set(showsStatusIcon, forKey: Self.showIconKey); onChange() }
    }

    var iconStyle: StatusIconStyle {
        didSet { UserDefaults.standard.set(iconStyle.rawValue, forKey: Self.iconStyleKey); onChange() }
    }

    @ObservationIgnored var onChange: () -> Void = {}

    private init() {
        let defaults = UserDefaults.standard
        showsStatusIcon = defaults.object(forKey: Self.showIconKey) as? Bool ?? true
        iconStyle = defaults.string(forKey: Self.iconStyleKey).flatMap(StatusIconStyle.init) ?? .dot
    }
}
