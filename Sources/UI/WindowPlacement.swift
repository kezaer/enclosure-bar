import AppKit

extension NSWindow {
    /// Sizes the window to its SwiftUI content, then centers it on the screen in
    /// use. Centering before the content is laid out centers a window that then
    /// grows to the right.
    func centerOnActiveScreen() {
        if let view = contentViewController?.view {
            view.layoutSubtreeIfNeeded()
            setContentSize(view.fittingSize)
        }
        guard let area = (NSScreen.main ?? screen)?.visibleFrame else { center(); return }
        setFrameOrigin(NSPoint(x: (area.midX - frame.width / 2).rounded(), y: (area.midY - frame.height / 2).rounded()))
    }
}
