import AppKit

@MainActor
final class PillLiveIcons {
    typealias Icons = [LivePillItem: LivePillIcon]
    typealias Read = @Sendable (LivePillItem) async -> LivePillIcon?

    private let read: Read
    private let onChange: (Icons) -> Void
    private var requested: Set<LivePillItem> = []
    private var icons: Icons = [:]
    private var workers: [LivePillItem: Task<Void, Never>] = [:]

    init(read: @escaping Read = { await LivePillSignals.read($0) }, onChange: @escaping (Icons) -> Void) {
        self.read = read
        self.onChange = onChange
    }

    deinit { for worker in workers.values { worker.cancel() } }

    /// Pause without switching back to old pictures under a drag or spinner.
    /// The last reading provides the first frame when the pill reopens.
    func pause() {
        requested = []
        for worker in workers.values { worker.cancel() }
    }

    func request(_ items: Set<LivePillItem>) {
        for item in requested.subtracting(items) { workers[item]?.cancel() }
        requested = items
        let kept = icons.filter { items.contains($0.key) }
        if icons != kept {
            icons = kept
            onChange(icons)
        }
        for item in items { start(item) }
    }

    private func start(_ item: LivePillItem) {
        // Keep an in-flight read in its slot until it returns, even on a quick
        // close/reopen. A slow command can't delay volume or signal changes.
        guard requested.contains(item), workers[item] == nil else { return }
        let interval: Duration = switch item {
        case .wifi, .sound: .seconds(1)
        case .battery, .kumo, .bluetooth: .seconds(3)
        }
        workers[item] = Task { [weak self, read] in
            while !Task.isCancelled {
                let value = await read(item)
                guard !Task.isCancelled else { break }
                self?.set(value, for: item)
                try? await Task.sleep(for: interval)
            }
            self?.workers[item] = nil
            self?.start(item)
        }
    }

    private func set(_ value: LivePillIcon?, for item: LivePillItem) {
        guard icons[item] != value else { return }
        icons[item] = value
        onChange(icons)
    }
}

@MainActor
enum LivePillImage {
    private static var images: [LivePillIcon.Shape: NSImage] = [:]

    static func image(for shape: LivePillIcon.Shape) -> NSImage? {
        if let image = images[shape] { return image }
        let image: NSImage?
        switch shape {
        case .symbol(let name):
            image = symbol(NSImage(systemSymbolName: name, accessibilityDescription: nil))
        case .wifi(let bars):
            // Use the middle of each range to avoid rounding at the layer boundaries.
            let strength: Double = switch bars { case 0: 0; case 1: 0.25; case 2: 0.6; default: 1 }
            image = symbol(NSImage(systemSymbolName: "wifi", variableValue: strength, accessibilityDescription: nil))
        case .battery(let percent, let charging):
            image = battery(percent: percent, charging: charging)
        case .bluetooth(let on):
            image = bluetooth(on: on)
        }
        image?.isTemplate = true
        images[shape] = image
        return image
    }

    private static func symbol(_ image: NSImage?) -> NSImage? {
        image?.withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
    }

    /// The system charging symbol always appears full. Cut the bolt out of
    /// the actual charge level so both are readable at menu bar size.
    private static func battery(percent: Int, charging: Bool) -> NSImage {
        NSImage(size: NSSize(width: 26, height: 18), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setStrokeColor(NSColor.black.cgColor)
            context.setFillColor(NSColor.black.cgColor)
            context.setLineWidth(1.2)
            context.setAlpha(0.65)
            let body = CGRect(x: 1, y: 3.5, width: 21.5, height: 11)
            context.addPath(CGPath(roundedRect: body, cornerWidth: 3, cornerHeight: 3, transform: nil))
            context.strokePath()
            context.fillEllipse(in: CGRect(x: 24, y: 7, width: 1.6, height: 4))
            context.setAlpha(1)
            var fill = body.insetBy(dx: 1.5, dy: 1.5)
            fill.size.width *= CGFloat(percent) / 100
            if percent > 0 {
                fill.size.width = max(1, fill.width)
                context.addPath(CGPath(roundedRect: fill, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
                context.fillPath()
            }
            if charging {
                let bolt = CGMutablePath()
                bolt.addLines(between: [CGPoint(x: 14, y: 17), CGPoint(x: 7, y: 8), CGPoint(x: 11, y: 8),
                                        CGPoint(x: 9.5, y: 1), CGPoint(x: 16.5, y: 10), CGPoint(x: 12.5, y: 10)])
                bolt.closeSubpath()
                context.setLineJoin(.round)
                context.setLineWidth(2)
                context.setBlendMode(.clear)
                context.addPath(bolt)
                context.drawPath(using: .fillStroke)
                context.setBlendMode(.normal)
                context.addPath(bolt)
                context.fillPath()
            }
            return true
        }
    }

    private static func bluetooth(on: Bool) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 17), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineWidth(1.5)
            let points = [CGPoint(x: 3.5, y: 4.5), CGPoint(x: 10.5, y: 12),
                          CGPoint(x: 7, y: 15.5), CGPoint(x: 7, y: 1.5),
                          CGPoint(x: 10.5, y: 5), CGPoint(x: 3.5, y: 12.5)]
            context.addLines(between: points)
            context.strokePath()
            if !on {
                let slash = [CGPoint(x: 1.3, y: 14.7), CGPoint(x: 12.7, y: 2.3)]
                context.setBlendMode(.clear)
                context.setLineWidth(3.3)
                context.addLines(between: slash)
                context.strokePath()
                context.setBlendMode(.normal)
                context.setLineWidth(1.5)
                context.addLines(between: slash)
                context.strokePath()
            }
            return true
        }
    }
}
