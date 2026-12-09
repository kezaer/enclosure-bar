import AppKit

/// While the allow-list hides apps, macOS also hides its own indicator naming
/// the app that records (see RuntimeVisibility). This orange icon stands in for
/// it, beside the clock, and lists who is recording when clicked.
///
/// The item stays in the bar at zero width while nothing records: macOS puts a
/// status item that was hidden and shown again somewhere else, and moving it
/// back takes a drag that has to wait for a pause in the user's input.
@MainActor
final class RecordingIndicator {
    private var item: NSStatusItem?
    private let menu = NSMenu()

    nonisolated static let label = "Recording"
    private static let placedKey = "RecordingIndicatorPlaced"

    private(set) var isShown = false

    /// Whether the item has been dragged beside the clock. macOS restores the
    /// place of a status item that is present when the app launches.
    var isPlaced: Bool {
        get { UserDefaults.standard.bool(forKey: Self.placedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.placedKey) }
    }

    /// Adds the zero-width item, or removes it while the feature is off.
    func setInstalled(_ installed: Bool) {
        if installed {
            let item = item ?? makeItem()
            self.item = item
            item.isVisible = true
        } else {
            hide()
            item?.isVisible = false
        }
    }

    func show(_ capture: CaptureMonitor.Capture) {
        setInstalled(true)
        guard let item else { return }
        isShown = true
        item.length = NSStatusItem.squareLength
        let lines = Self.lines(for: capture)
        item.button?.image = Self.image(camera: capture.microphone.isEmpty && capture.camera)
        item.button?.toolTip = lines.joined(separator: "\n")
        menu.removeAllItems()
        for line in lines {
            let entry = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            entry.isEnabled = false
            menu.addItem(entry)
        }
    }

    /// Shrinks to zero width in place.
    func hide() {
        isShown = false
        item?.length = 0
        item?.button?.image = nil
        item?.button?.toolTip = nil
        menu.removeAllItems()
    }

    /// Gives the empty item its width so it can be dragged; `hide()` ends this.
    func widenForPlacement() {
        guard !isShown else { return }
        item?.length = NSStatusItem.squareLength
    }

    private func makeItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: 0)
        item.autosaveName = "RecordingIndicator"
        item.behavior = []
        item.menu = menu
        item.button?.setAccessibilityLabel(Self.label)
        return item
    }

    private static func image(camera: Bool) -> NSImage? {
        let name = camera ? "video.fill" : "mic.fill"
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            .applying(.init(paletteColors: [.systemOrange]))
        let image = NSImage(systemSymbolName: name, accessibilityDescription: camera ? "Camera in use" : "Microphone in use")?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = false
        return image
    }

    nonisolated static func lines(for capture: CaptureMonitor.Capture) -> [String] {
        capture.microphone.map { $0 + " is using the microphone" } + (capture.camera ? ["The camera is in use"] : [])
    }
}
