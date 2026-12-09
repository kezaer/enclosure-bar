import AppKit
import SwiftUI

/// While the allow-list hides apps, macOS also hides its own indicator naming
/// the app that records (see RuntimeVisibility). This orange icon stands in for
/// it, beside the clock, and shows who is recording when clicked.
///
/// The item stays in the bar at zero width while nothing records: macOS puts a
/// status item that was hidden and shown again somewhere else, and moving it
/// back takes a drag that has to wait for a pause in the user's input.
@MainActor
final class RecordingIndicator {
    private var item: NSStatusItem?
    private var capture: CaptureMonitor.Capture?
    private var since = Date()
    private var card: NSPanel?
    private var outsideClicks: [Any] = []
    /// Called by the card's Hide This Icon button.
    var onTurnOff: () -> Void = {}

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
        if !isShown { since = Date() }
        isShown = true
        self.capture = capture
        item.length = NSStatusItem.squareLength
        item.button?.image = Self.image(camera: capture.microphone.isEmpty && capture.camera)
        item.button?.toolTip = nil
        if card != nil { showCard() }
    }

    /// Shrinks to zero width in place.
    func hide() {
        isShown = false
        capture = nil
        closeCard()
        item?.length = 0
        item?.button?.image = nil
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
        item.button?.setAccessibilityLabel(Self.label)
        item.button?.target = self
        item.button?.action = #selector(toggleCard)
        return item
    }

    @objc private func toggleCard() {
        if card != nil { closeCard() } else { showCard() }
    }

    private func showCard() {
        guard let capture, let button = item?.button, let window = button.window else { return }
        let view = RecordingCard(camera: capture.microphone.isEmpty, summary: Self.summary(for: capture), detail: Self.detail(for: capture, since: since),
                                 showTitle: capture.apps.first.flatMap { $0.url == nil ? nil : "Show " + $0.name },
                                 show: { [weak self] in self?.showApp() },
                                 turnOff: { [weak self] in self?.closeCard(); self?.onTurnOff() })
        let panel = card ?? Self.makePanel()
        let hosting = NSHostingView(rootView: view)
        let effect = panel.contentView as! NSVisualEffectView
        effect.subviews.forEach { $0.removeFromSuperview() }
        hosting.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor), hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: effect.topAnchor), hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        panel.setContentSize(hosting.fittingSize)
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let x = min(max(anchor.midX - panel.frame.width / 2, screen.minX + 8), screen.maxX - panel.frame.width - 8)
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: anchor.minY - 6))
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        if card == nil {
            card = panel
            button.highlight(true)
            let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
            if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
                MainActor.assumeIsolated { self?.closeCard() }
            }) { outsideClicks.append(global) }
            if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, event.window !== self.card, event.window !== self.item?.button?.window else { return }
                    self.closeCard()
                }
                return event
            }) { outsideClicks.append(local) }
        }
    }

    private func closeCard() {
        outsideClicks.forEach(NSEvent.removeMonitor)
        outsideClicks = []
        card?.orderOut(nil)
        card = nil
        item?.button?.highlight(false)
    }

    private func showApp() {
        closeCard()
        guard let app = capture?.apps.first else { return }
        if let url = app.url { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                            backing: .buffered, defer: false)
        let effect = NSVisualEffectView()
        effect.material = .menu
        effect.state = .active
        // A mask image rounds the material and the window's shadow alike.
        effect.maskImage = NSImage(size: NSSize(width: 25, height: 25), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
            return true
        }
        effect.maskImage?.capInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        effect.maskImage?.resizingMode = .stretch
        panel.contentView = effect
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        return panel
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

    /// "Granola is recording", "Granola and Zoom are recording".
    nonisolated static func summary(for capture: CaptureMonitor.Capture) -> String {
        let names = capture.microphone
        guard !names.isEmpty else { return "The camera is in use" }
        let list = ListFormatter.localizedString(byJoining: names)
        return list + (names.count == 1 ? " is recording" : " are recording")
    }

    nonisolated static func detail(for capture: CaptureMonitor.Capture, since: Date, now: Date = Date()) -> String {
        let source = capture.microphone.isEmpty ? "Camera" : capture.camera ? "Microphone and camera" : "Microphone"
        let minutes = Int(now.timeIntervalSince(since) / 60)
        let duration = minutes < 1 ? "just started" : minutes < 60 ? "\(minutes) min"
            : "\(minutes / 60) h \(minutes % 60) min"
        return source + " · " + duration
    }
}

private struct RecordingCard: View {
    let camera: Bool
    let summary: String
    let detail: String
    let showTitle: String?
    let show: () -> Void
    let turnOff: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: camera ? "video.fill" : "mic.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.orange))
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            // Small buttons set their labels at 11 pt, the size of the detail
            // line, so they stay below the title in weight.
            // Right-aligned like a dialog's buttons, the main one last.
            HStack(spacing: 8) {
                Spacer()
                Button("Hide This Icon", action: turnOff)
                    .help("Recording continues. Enclosure Bar stops showing this icon; turn it on again in Settings.")
                if let showTitle { Button(showTitle, action: show).keyboardShortcut(.defaultAction) }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 270)
    }
}
