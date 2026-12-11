import AppKit
import SwiftUI

/// Exercise the same template rendering as the pill. A symbol name can load
/// successfully yet lose its variable layers when rendered as a template.
@MainActor
func livePillRenderTests() {
    let variants: [[LivePillIcon.Shape]] = [
        [.symbol("wifi.slash"), .wifi(bars: 0), .wifi(bars: 1), .wifi(bars: 2), .wifi(bars: 3)],
        [.battery(percent: 0, charging: false), .battery(percent: 50, charging: false), .battery(percent: 100, charging: false),
         .battery(percent: 20, charging: true), .battery(percent: 80, charging: true)],
        [.symbol("speaker.slash.fill"), .symbol("speaker.fill"), .symbol("speaker.wave.1.fill"),
         .symbol("speaker.wave.2.fill"), .symbol("speaker.wave.3.fill")],
        [.bluetooth(on: false), .bluetooth(on: true)],
        [.symbol("cloud"), .symbol("cloud.fill")],
    ]
    for shapes in variants {
        var seen = Set<Data>()
        for shape in shapes {
            guard let image = LivePillImage.image(for: shape) else {
                expect(false, "missing picture for \(shape)")
                continue
            }
            let renderer = ImageRenderer(content: MenuIcon(image: image, maxWidth: 28).frame(width: 28, height: 18))
            renderer.scale = 2
            guard let cg = renderer.cgImage, let bitmap = Bitmap(cg) else {
                expect(false, "could not render \(shape)")
                continue
            }
            var alpha = Data()
            for y in 0..<bitmap.height {
                for x in 0..<bitmap.width { alpha.append(bitmap[x, y].a) }
            }
            expect(alpha.contains { $0 > 0 }, "empty image for \(shape)")
            expect(seen.insert(alpha).inserted, "indistinguishable picture for \(shape)")
        }
    }
}

/// Explicit local check only. Reads the real adapters and renders their icons
/// off-screen without creating a status item or opening another copy of EB.
@MainActor
func probeLivePillIcons(at directory: URL) async throws {
    let items = LivePillItem.allCases
    var values = [LivePillItem: LivePillIcon]()
    for item in items {
        let start = ContinuousClock.now
        values[item] = await LivePillSignals.read(item)
        print("\(item.rawValue)   \(values[item]?.help ?? "fallback")   \(ContinuousClock.now - start)")
    }
    let pictures = items.compactMap { values[$0].flatMap { LivePillImage.image(for: $0.shape) } }
    guard !pictures.isEmpty else { throw BarError("No live pictures available") }
    let row = HStack(spacing: 14) {
        ForEach(pictures.indices, id: \.self) { i in
            MenuIcon(image: pictures[i], maxWidth: 28).frame(width: 28, height: 18)
        }
    }
    .padding(12).environment(\.colorScheme, .light).background(Color.white)
    let renderer = ImageRenderer(content: row)
    renderer.scale = 3
    guard let cg = renderer.cgImage,
          let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
        throw BarError("Could not draw live icons")
    }
    try png.write(to: directory.appendingPathComponent("live-icons.png"))
}
