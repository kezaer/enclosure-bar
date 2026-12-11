import AppKit
import ScreenCaptureKit

/// Lays a still picture of each menu bar over it, so hidden icons can be
/// shown and photographed underneath without the bar visibly shifting.
/// Captures leave the cover out, and it ignores the mouse, so accessibility
/// hit tests reach the real items beneath it.
@MainActor final class BarCover {
    /// The cover windows to leave out of captures, while a cover is up.
    nonisolated(unsafe) private static var hiddenFromCapture: [SCWindow] = []
    nonisolated(unsafe) private static var displays: [SCDisplay] = []

    private let windows: [NSWindow]

    private init(windows: [NSWindow]) { self.windows = windows }

    /// Covers every visible menu bar; nil when there is none to cover or a
    /// picture of it couldn't be taken.
    static func show() async -> BarCover? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        displays = content.displays
        var windows = [NSWindow]()
        for screen in NSScreen.screens {
            let height = screen.frame.maxY - screen.visibleFrame.maxY
            guard height >= 10, let rect = globalRect(of: screen, height: height),
                  let image = await capture(rect) else { continue }
            let window = NSWindow(contentRect: NSRect(x: screen.frame.minX, y: screen.frame.maxY - height, width: screen.frame.width, height: height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = true
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            let view = NSImageView(image: NSImage(cgImage: image, size: rect.size))
            view.imageScaling = .scaleAxesIndependently
            window.contentView = view
            window.orderFrontRegardless()
            windows.append(window)
        }
        guard !windows.isEmpty else { return nil }
        // The window server lists a new window only after it's drawn.
        for _ in 0..<10 {
            if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) {
                let ids = Set(windows.map { CGWindowID($0.windowNumber) })
                let found = content.windows.filter { ids.contains($0.windowID) }
                if found.count == windows.count {
                    hiddenFromCapture = found
                    return BarCover(windows: windows)
                }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        windows.forEach { $0.orderOut(nil) }
        return nil
    }

    /// Waits for the bar underneath to stop moving, then fades the cover out.
    func remove() async {
        let rects = NSScreen.screens.compactMap { screen -> CGRect? in
            let height = screen.frame.maxY - screen.visibleFrame.maxY
            return height >= 10 ? Self.globalRect(of: screen, height: height) : nil
        }
        var previous: [Data?] = []
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(80))
            var shots: [Data?] = []
            for rect in rects {
                shots.append(await Self.capture(rect).flatMap { NSBitmapImageRep(cgImage: $0).tiffRepresentation })
            }
            if shots == previous { break }
            previous = shots
        }
        await NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            windows.forEach { $0.animator().alphaValue = 0 }
        }
        windows.forEach { $0.orderOut(nil) }
        Self.hiddenFromCapture = []
    }

    /// A picture of `rect` (global, top-left origin) without the cover.
    static func capture(_ rect: CGRect) async -> CGImage? {
        guard !hiddenFromCapture.isEmpty, let display = displays.first(where: { $0.frame.intersects(rect) }) else {
            return try? await SCScreenshotManager.captureImage(in: rect)
        }
        let filter = SCContentFilter(display: display, excludingWindows: hiddenFromCapture)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.sourceRect = rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = Int((rect.width * scale).rounded())
        config.height = Int((rect.height * scale).rounded())
        config.showsCursor = false
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// The top `height` points of `screen` in global top-left coordinates.
    private static func globalRect(of screen: NSScreen, height: CGFloat) -> CGRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY, width: screen.frame.width, height: height)
    }
}
