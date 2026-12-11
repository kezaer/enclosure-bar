import AppKit

@MainActor
final class PillLiveIcons {
    typealias Icons = [LivePillItem: LivePillIcon]
    typealias Read = @Sendable (Set<LivePillItem>) async -> Icons

    private let read: Read
    private let onChange: (Icons) -> Void
    private var requested: Set<LivePillItem> = []
    private var icons: Icons = [:]
    private var task: Task<Void, Never>?

    init(read: @escaping Read = { await LivePillSignals.read($0) }, onChange: @escaping (Icons) -> Void) {
        self.read = read
        self.onChange = onChange
    }

    deinit { task?.cancel() }

    func request(_ items: Set<LivePillItem>) {
        guard items != requested else { return }
        requested = items
        task?.cancel()
        update(icons.filter { items.contains($0.key) })
        start()
    }

    private func start() {
        // The cancelled worker owns its slot until its current read returns.
        guard task == nil, !requested.isEmpty else { return }
        let items = requested
        let system = items.subtracting([.kumo])
        let clock = ContinuousClock()
        task = Task { [weak self, read] in
            var nextKumo = clock.now
            while !Task.isCancelled {
                if !system.isEmpty {
                    let values = await read(system)
                    guard !Task.isCancelled else { break }
                    self?.replace(system, with: values)
                }
                if items.contains(.kumo), clock.now >= nextKumo {
                    let values = await read([.kumo])
                    guard !Task.isCancelled else { break }
                    self?.replace([.kumo], with: values)
                    nextKumo = clock.now + .seconds(3)
                }
                try? await Task.sleep(for: system.isEmpty ? .seconds(3) : .seconds(1))
            }
            self?.task = nil
            self?.start()
        }
    }

    private func replace(_ items: Set<LivePillItem>, with values: Icons) {
        var updated = icons
        for item in items { updated[item] = values[item] }
        update(updated)
    }

    private func update(_ values: Icons) {
        guard values != icons else { return }
        icons = values
        onChange(values)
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
            image = symbol(NSImage(systemSymbolName: "wifi", variableValue: Double(bars) / 3, accessibilityDescription: nil))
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
