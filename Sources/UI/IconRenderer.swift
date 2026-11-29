import AppKit

/// Turns menu bar captures into clean icons.
///
/// A capture includes the menu bar behind the icon. When that background is a
/// flat color it is removed (color-to-alpha), the result is trimmed to the
/// drawn pixels, and monochrome icons become template images so they follow
/// the current appearance. Colored icons keep their colors.
@MainActor
enum IconRenderer {
    /// Icons are drawn no taller than this, in points.
    static let maxHeight: CGFloat = 18

    private static let cache = NSCache<NSData, NSImage>()

    static func icon(for group: Group, glyph: Glyph? = nil) -> NSImage {
        if let glyph, let data = glyph.snapshot, let image = processed(data, pointWidth: glyph.width) {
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
        let image = Bitmap(source).flatMap(clean)
            ?? NSImage(cgImage: source, size: NSSize(width: source.width, height: source.height))
        image.size = NSSize(width: image.size.width / scale, height: image.size.height / scale)
        cache.setObject(image, forKey: data as NSData)
        return image
    }

    /// Removes a flat background, trims, and marks monochrome icons as templates.
    /// Returns nil when the background is not flat enough to remove safely.
    /// The returned image's size is in pixels; the caller applies the scale.
    private static func clean(_ bitmap: Bitmap) -> NSImage? {
        guard let background = bitmap.flatBorderColor() else { return nil }
        var output = bitmap
        var minX = bitmap.width, minY = bitmap.height, maxX = -1, maxY = -1
        var colorful = false
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width {
                let pixel = bitmap[x, y]
                let (alpha, color) = removing(background, from: pixel)
                output[x, y] = Pixel(premultiplying: color, alpha: alpha)
                guard alpha > 0.06 else { continue }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                if alpha > 0.5 && color.saturation > 0.28 { colorful = true }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let crop = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        guard let cgImage = output.makeImage()?.cropping(to: crop) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: crop.width, height: crop.height))
        image.isTemplate = !colorful
        return image
    }

    /// GIMP-style color-to-alpha: the least alpha that explains `pixel` as a
    /// blend of some color over `background`.
    private static func removing(_ background: RGB, from pixel: Pixel) -> (Double, RGB) {
        let c = pixel.rgb
        func channelAlpha(_ value: Double, _ bg: Double) -> Double {
            if value > bg { return (value - bg) / (1 - bg) }
            if value < bg { return (bg - value) / bg }
            return 0
        }
        var alpha = max(channelAlpha(c.r, background.r), channelAlpha(c.g, background.g), channelAlpha(c.b, background.b))
        alpha = min(1, alpha) * pixel.alpha
        // Ignore compression-level noise in the background.
        if alpha < 0.035 { return (0, RGB(r: 0, g: 0, b: 0)) }
        func unblend(_ value: Double, _ bg: Double) -> Double { min(1, max(0, (value - bg) / alpha + bg)) }
        return (alpha, RGB(r: unblend(c.r, background.r), g: unblend(c.g, background.g), b: unblend(c.b, background.b)))
    }
}

// MARK: - Pixel access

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

    /// Straight (unpremultiplied) color.
    var rgb: RGB {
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

/// A premultiplied RGBA8 copy of an image.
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

    /// The median border color, if nearly the whole border is that color.
    func flatBorderColor() -> RGB? {
        guard width >= 3, height >= 3 else { return nil }
        var border = [RGB]()
        for x in 0..<width { border.append(self[x, 0].rgb); border.append(self[x, height - 1].rgb) }
        for y in 1..<(height - 1) { border.append(self[0, y].rgb); border.append(self[width - 1, y].rgb) }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        let background = RGB(r: median(border.map(\.r)), g: median(border.map(\.g)), b: median(border.map(\.b)))
        let matching = border.filter { $0.distance(to: background) < 0.1 }.count
        // Opaque border required: a transparent capture has nothing to remove.
        let opaque = (0..<width).allSatisfy { self[$0, 0].a > 250 }
        return opaque && Double(matching) / Double(border.count) >= 0.8 ? background : nil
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
