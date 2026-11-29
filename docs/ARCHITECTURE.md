# Architecture

Enclosure Bar is a single-process AppKit + SwiftUI menu bar app for macOS 27, built with `swiftc` by `build.sh` (no Xcode project). Its only dependency is [Sparkle](https://sparkle-project.org) for updates.

## How items are hidden

macOS has no public API for hiding other apps' menu bar items. Enclosure Bar uses three mechanisms, chosen per item in `Enclosure.swift`:

| Item | Mechanism | If the app crashes |
|---|---|---|
| Third-party apps | The menu bar allow-list behind macOS 27's assessment mode (`MenuBarClientCore`, private; `Visibility.m`, `RuntimeVisibility.swift`) | macOS drops the rule with the process: everything shows again |
| macOS's own items | Their switch in System Settings → Menu Bar, flipped through Accessibility (`MenuSettings.swift`) | Stays off until the next quit; `SavedState.owned` records every switch first, so a relaunch and quit restores it |
| Kilobat's three buttons | Kilobat's own per-button preferences (`Kilobat.swift`) | As above |

The allow-list approach and its limits were measured and documented by [Hidden Bar](https://github.com/consolelabs/hidden); Enclosure Bar follows the same findings:

- The allow-list is per app: an app with several icons hides or shows them together.
- macOS only honors it for apps in an Applications folder. Elsewhere it hides allowed apps too, including Enclosure Bar's own icon, so the rule is never applied while the app runs from elsewhere (`Relocation.swift` offers to move it).
- While the rule is active macOS hides the indicator naming the app that uses the microphone or camera. `CaptureMonitor` lifts the rule while capture runs.
- Hidden Bar reports that the clock stops opening Notification Center while the rule is active (their #410). Not worked around yet.

## Opening a hidden item

A status item's menu is drawn by its own app and anchored to its button, so a hidden item is briefly shown, clicked, and hidden again once its menu closes (`Enclosure.open`). For apps that still expose their AppKit status menu, it is pressed directly instead.

## Reordering

macOS only lets apps reorder menu bar items by a Command-drag. `MenuBarOrder` synthesizes that drag and verifies the result.

## Layout

- `Sources/App` — lifecycle (`AppController`), the hiding engine (`Enclosure`), the serial queue for menu bar edits (`SerialGate`), hotkey, updater, relocation.
- `Sources/Model` — persisted selection and preferences. The `Codable` keys in `Models.swift` are persisted; keep them stable.
- `Sources/System` — Accessibility helpers, the live item inventory, System Settings switches, Kilobat, the allow-list, reordering, the blank-menu-bar click monitor, the capture monitor.
- `Sources/UI` — the pill, the Settings window, and `IconRenderer` (removes the captured menu bar background so icons follow the appearance).

## Tests

- `Tests/run-unit-tests.sh` — logic only (Settings model, icon cleanup); no permissions.
- `Tests/run-ax-tests.sh` — end-to-end against the installed app, driven only through Accessibility on another desktop.
