import AppKit

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var screenCapture: Bool { CGPreflightScreenCaptureAccess() }

    /// Opens the Accessibility list in System Settings. `showingPrompt` also
    /// shows macOS's prompt, which adds Enclosure Bar to that list.
    static func openAccessibilitySettings(showingPrompt prompt: Bool) {
        if prompt {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if AXIsProcessTrustedWithOptions(options) { return }
        }
        openPane("Privacy_Accessibility")
    }

    static func requestScreenCapture() {
        if !screenCapture && !CGRequestScreenCaptureAccess() { openPane("Privacy_ScreenCapture") }
    }

    private static func openPane(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
