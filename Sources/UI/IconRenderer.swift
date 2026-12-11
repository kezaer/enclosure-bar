import AppKit

@MainActor
enum IconRenderer {
    static let maxHeight: CGFloat = 18

    private static let cache = NSCache<NSData, NSImage>()

    static func icon(for group: Group, glyph: Glyph? = nil) -> NSImage {
        if let glyph, let data = glyph.snapshot, let image = processed(data, pointWidth: glyph.pointWidth) {
            return image
        }
        return fallback(for: group)
    }

    private static let symbols = [
        "com.apple.campo": "magnifyingglass", "com.apple.menuextra.spotlight": "magnifyingglass",
        "com.apple.menuextra.battery": "battery.75percent", "com.apple.menuextra.wifi": "wifi",
        "com.apple.menuextra.clock": "clock", "com.apple.menuextra.controlcenter": "switch.2",
        "com.apple.menuextra.sound": "speaker.wave.2.fill", "com.apple.menuextra.bluetooth": "bluetooth",
        "com.apple.TextInputMenuAgent": "keyboard",
        Kilobat.id(for: "mainMenuVisible"): "waveform.path.ecg",
        Kilobat.id(for: "wifiMenuVisible"): "personalhotspot",
        Kilobat.id(for: "awakeMenuVisible"): "cup.and.saucer",
    ]

    private static func fallback(for group: Group) -> NSImage {
        if group.id == Bundle.main.bundleIdentifier { return Preferences.shared.iconStyle.image }
        if let name = symbols[group.id],
           let symbol = NSImage(systemSymbolName: name, accessibilityDescription: group.displayName)?
               .withSymbolConfiguration(.init(pointSize: 14, weight: .medium)) {
            return symbol
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: group.ownerID) {
            let image = NSWorkspace.shared.icon(forFile: url.path)
            image.size = NSSize(width: maxHeight, height: maxHeight)
            return image
        }
        return NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: group.displayName)!
    }

    private static func processed(_ data: Data, pointWidth: CGFloat) -> NSImage? {
        if let cached = cache.object(forKey: data as NSData) { return cached }
        guard let source = NSBitmapImageRep(data: data)?.cgImage, source.width > 0, source.height > 0 else { return nil }
        let scale = pointWidth > 0 ? max(1, CGFloat(source.width) / pointWidth) : 2
        let image = Bitmap(source).flatMap { clean($0, scale: scale) }
            ?? NSImage(cgImage: source, size: NSSize(width: CGFloat(source.width) / scale, height: CGFloat(source.height) / scale))
        cache.setObject(image, forKey: data as NSData)
        return image
    }

    /// Removes the captured menu bar background and trims to the glyph, sized in points.
    private static func clean(_ bitmap: Bitmap, scale: CGFloat) -> NSImage? {
        guard let background = bitmap.flatBorderColor() else { return nil }
        var output = bitmap
        var minX = bitmap.width, minY = bitmap.height, maxX = -1, maxY = -1
        var colorful = false
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width {
                let pixel = bitmap[x, y]
                let (alpha, color) = colorToAlpha(removing: background, from: pixel)
                output[x, y] = Pixel(premultiplying: color, alpha: alpha)
                guard alpha > 0.06 else { continue }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                if alpha > 0.5 && color.saturation > 0.28 { colorful = true }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let crop = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        guard let cgImage = output.makeImage()?.cropping(to: crop) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: crop.width / scale, height: crop.height / scale))
        image.isTemplate = !colorful
        return image
    }

    private static let noiseAlpha = 0.035

    private static func colorToAlpha(removing background: RGB, from pixel: Pixel) -> (Double, RGB) {
        let c = pixel.unpremultipliedRGB
        func channelAlpha(_ value: Double, _ bg: Double) -> Double {
            if value > bg { return (value - bg) / (1 - bg) }
            if value < bg { return (bg - value) / bg }
            return 0
        }
        var alpha = max(channelAlpha(c.r, background.r), channelAlpha(c.g, background.g), channelAlpha(c.b, background.b))
        alpha = min(1, alpha) * pixel.alpha
        if alpha < noiseAlpha { return (0, RGB(r: 0, g: 0, b: 0)) }
        func unblend(_ value: Double, _ bg: Double) -> Double { min(1, max(0, (value - bg) / alpha + bg)) }
        return (alpha, RGB(r: unblend(c.r, background.r), g: unblend(c.g, background.g), b: unblend(c.b, background.b)))
    }
}

struct RGB {
    var r, g, b: Double

    var saturation: Double {
        let high = max(r, g, b), low = min(r, g, b)
        return high == 0 ? 0 : (high - low) / high
    }

    func distance(to other: RGB) -> Double {
        max(abs(r - other.r), abs(g - other.g), abs(b - other.b))
    }
}

struct Pixel {
    var r, g, b, a: UInt8

    var alpha: Double { Double(a) / 255 }

    var unpremultipliedRGB: RGB {
        guard a > 0 else { return RGB(r: 0, g: 0, b: 0) }
        let scale = 255 * alpha
        return RGB(r: min(1, Double(r) / scale), g: min(1, Double(g) / scale), b: min(1, Double(b) / scale))
    }

    init(r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        (self.r, self.g, self.b, self.a) = (r, g, b, a)
    }

    init(premultiplying color: RGB, alpha: Double) {
        func byte(_ value: Double) -> UInt8 { UInt8(max(0, min(255, (value * alpha * 255).rounded()))) }
        self.init(r: byte(color.r), g: byte(color.g), b: byte(color.b), a: UInt8(max(0, min(255, (alpha * 255).rounded()))))
    }
}

struct Bitmap {
    let width: Int
    let height: Int
    private var pixels: [Pixel]

    init?(_ image: CGImage) {
        width = image.width
        height = image.height
        pixels = Array(repeating: Pixel(r: 0, g: 0, b: 0, a: 0), count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
    }

    /// Row 0 is the top row.
    subscript(x: Int, y: Int) -> Pixel {
        get { pixels[y * width + x] }
        set { pixels[y * width + x] = newValue }
    }

    func flatBorderColor() -> RGB? {
        guard width >= 3, height >= 3 else { return nil }
        var border = [RGB]()
        for x in 0..<width { border.append(self[x, 0].unpremultipliedRGB); border.append(self[x, height - 1].unpremultipliedRGB) }
        for y in 1..<(height - 1) { border.append(self[0, y].unpremultipliedRGB); border.append(self[width - 1, y].unpremultipliedRGB) }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        let background = RGB(r: median(border.map(\.r)), g: median(border.map(\.g)), b: median(border.map(\.b)))
        let matching = border.filter { $0.distance(to: background) < 0.1 }.count
        let opaque = (0..<width).allSatisfy { self[$0, 0].a > 250 }
        return opaque && Double(matching) / Double(border.count) >= 0.8 ? background : nil
    }

    /// A status item's button pads its icon, so a capture with ink in its
    /// first or last column shows something else, such as an app's menu
    /// title or the « button.
    func isCutOff() -> Bool {
        guard let background = flatBorderColor() else { return false }
        return [0, width - 1].contains { x in
            (0..<height).contains { self[x, $0].unpremultipliedRGB.distance(to: background) > 0.3 }
        }
    }

    /// During insertion the button can be reachable before its glyph is drawn.
    func containsInk() -> Bool {
        guard let background = flatBorderColor() else { return true }
        return pixels.contains { $0.unpremultipliedRGB.distance(to: background) > 0.1 }
    }

    static func isCutOff(_ image: CGImage) -> Bool { Bitmap(image)?.isCutOff() ?? false }

    /// A capture with see-through pixels, laid over the color of its opaque
    /// border pixels; nil when it is fully opaque already.
    static func flattened(png: Data) -> Data? {
        guard let image = NSBitmapImageRep(data: png)?.cgImage, var bitmap = Bitmap(image) else { return nil }
        var border = [Pixel]()
        for x in 0..<bitmap.width { border += [bitmap[x, 0], bitmap[x, bitmap.height - 1]] }
        for y in 0..<bitmap.height { border += [bitmap[0, y], bitmap[bitmap.width - 1, y]] }
        let opaque = border.filter { $0.a == 255 }
        guard opaque.count < border.count, !opaque.isEmpty else { return nil }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        let rgb = opaque.map(\.unpremultipliedRGB)
        let bg = RGB(r: median(rgb.map(\.r)), g: median(rgb.map(\.g)), b: median(rgb.map(\.b)))
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width {
                let p = bitmap[x, y]
                guard p.a < 255 else { continue }
                let a = p.alpha, c = p.unpremultipliedRGB
                bitmap[x, y] = Pixel(premultiplying: RGB(r: c.r * a + bg.r * (1 - a), g: c.g * a + bg.g * (1 - a), b: c.b * a + bg.b * (1 - a)), alpha: 1)
            }
        }
        guard let flat = bitmap.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: flat).representation(using: .png, properties: [:])
    }

    static func isCutOff(png: Data) -> Bool {
        NSBitmapImageRep(data: png)?.cgImage.map { isCutOff($0) } ?? false
    }

    func makeImage() -> CGImage? {
        var copy = pixels
        return copy.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }
}
