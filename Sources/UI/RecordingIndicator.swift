import AppKit

/// While the allow-list hides apps, macOS also hides its own indicator naming
/// the app that records (see RuntimeVisibility). This orange icon stands in for
/// it, beside the clock, and lists who is recording when clicked.
@MainActor
final class RecordingIndicator {
    private var item: NSStatusItem?
    private let menu = NSMenu()

    nonisolated static let label = "Recording"

    var isShown: Bool { item?.isVisible == true }

    func show(_ capture: CaptureMonitor.Capture) {
        let item = item ?? makeItem()
        self.item = item
        item.isVisible = true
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

    /// Hidden rather than removed, so macOS keeps its place beside the clock.
    func hide() {
        item?.isVisible = false
    }

    private func makeItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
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
