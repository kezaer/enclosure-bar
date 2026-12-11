import AppKit

enum StatusIconStyle: String, CaseIterable, Identifiable {
    case middleDot, dot, ring, bar, verticalDots, dots, pill

    var id: String { rawValue }

    var name: String {
        switch self {
        case .middleDot: "Middle Dot"
        case .dot: "Dot"
        case .ring: "Ring"
        case .bar: "Bar"
        case .verticalDots: "Vertical Dots"
        case .dots: "Dots"
        case .pill: "Pill"
        }
    }

    private var size: NSSize {
        switch self {
        case .middleDot: NSSize(width: 3, height: 3)
        case .dot, .ring: NSSize(width: 8, height: 8)
        case .bar: NSSize(width: 3, height: 12)
        case .verticalDots: NSSize(width: 4, height: 14)
        case .dots: NSSize(width: 14, height: 4)
        case .pill: NSSize(width: 12, height: 6)
        }
    }

    var itemLength: CGFloat { max(12, size.width + 8) }

    var image: NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.set()
            switch self {
            case .middleDot:
                NSBezierPath(ovalIn: rect.insetBy(dx: 0.25, dy: 0.25)).fill()
            case .dot:
                NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            case .ring:
                let path = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
                path.lineWidth = 1.5
                path.stroke()
            case .bar:
                NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
            case .verticalDots:
                for i in 0..<3 {
                    NSBezierPath(ovalIn: NSRect(x: 0, y: CGFloat(i) * 5, width: 4, height: 4)).fill()
                }
            case .dots:
                for i in 0..<3 {
                    NSBezierPath(ovalIn: NSRect(x: CGFloat(i) * 5, y: 0, width: 4, height: 4)).fill()
                }
            case .pill:
                NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Enclosure Bar"
        return image
    }
}

@MainActor
@Observable
final class Preferences {
    static let shared = Preferences()

    private static let showIconKey = "ShowStatusIcon"
    private static let iconStyleKey = "StatusIconStyle"
    private static let captureKey = "RevealDuringCapture"

    var allowAgents: Bool {
        didSet {
            UserDefaults.standard.set(allowAgents, forKey: "AllowAgents")
            if !allowAgents { onAgentControlDisabled() }
        }
    }

    @ObservationIgnored var onAgentControlDisabled: () -> Void = {}

    var showsStatusIcon: Bool {
        didSet { UserDefaults.standard.set(showsStatusIcon, forKey: Self.showIconKey); onChange() }
    }

    var showsRecordingIndicator: Bool {
        didSet { UserDefaults.standard.set(showsRecordingIndicator, forKey: Self.captureKey); onChange() }
    }

    var iconStyle: StatusIconStyle {
        didSet { UserDefaults.standard.set(iconStyle.rawValue, forKey: Self.iconStyleKey); onChange() }
    }

    /// When hidden icons are shown for a moment to photograph them again, as
    /// macOS doesn't draw them while hidden. Being tried out, so it's read
    /// from `defaults write io.github.kezaer.enclosure-bar IconRefresh …`.
    enum IconRefresh: String { case popout, periodic, idle, off }
    var iconRefresh: IconRefresh {
        UserDefaults.standard.string(forKey: "IconRefresh").flatMap(IconRefresh.init) ?? .periodic
    }

    /// Not saved: Enclosure Bar hides apps again at the next launch.
    var isPaused = false {
        didSet { if isPaused != oldValue { onPauseChange() } }
    }

    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored var onPauseChange: () -> Void = {}

    private init() {
        let defaults = UserDefaults.standard
        allowAgents = defaults.object(forKey: "AllowAgents") as? Bool ?? true
        showsStatusIcon = defaults.object(forKey: Self.showIconKey) as? Bool ?? true
        iconStyle = defaults.string(forKey: Self.iconStyleKey).flatMap(StatusIconStyle.init) ?? .middleDot
        showsRecordingIndicator = defaults.object(forKey: Self.captureKey) as? Bool ?? true
    }
}
