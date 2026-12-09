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
- macOS only honors it for apps in /Applications or its subfolders (not ~/Applications). Elsewhere it hides allowed apps too, including Enclosure Bar's own icon and any other menu bar app running from outside /Applications, so the rule is never applied while the app runs from elsewhere (`Relocation.swift` offers to move it). Settings names other apps hidden this way; a hidden item leaves no trace in Accessibility, so it counts apps seen in the bar earlier and standalone menu-bar-only apps (`Enclosure.concealedOutsideApplications`).
- While the rule is active macOS hides the indicator naming the app that uses the microphone or camera, even when that app is allowed (measured on macOS 27.2.1); the orange dot by the clock stays. With Show who is recording on (the default), `CaptureMonitor` listens for CoreAudio and CoreMediaIO changes (process list, devices, running state), so App Nap can't delay it, and confirms them by polling: capture counts once it has lasted 0.4 s, and its end once it has lasted 3 s. `RecordingIndicator` then shows Enclosure Bar's own orange microphone, whose card names the apps recording (a helper process is named by the app bundle it lives in), for how long, with Show and Hide This Icon. Hidden apps stay hidden. macOS 27 ignores a status item's preferred position and puts an item that was hidden and shown again somewhere else, so the indicator stays in the bar at zero width while nothing records. It is Command-dragged beside Control Center once, during a pause in the user's input, ahead of the first recording; macOS restores that place on later launches. `CaptureMonitor` ignores Siri's speech listener (`com.apple.CoreSpeech`), which reads the microphone during media playback without the indicator naming it.
- Hidden Bar reports that the clock stops opening Notification Center while the rule is active (their #410). Not worked around yet.

## Opening a hidden item

A status item's menu is drawn by its own app and anchored to its button, so a hidden item is briefly shown, pressed through Accessibility (AXPress), and hidden again once its menu closes (`Enclosure.open`). For apps that still expose their AppKit status menu, it is pressed directly instead. Details:

- An app that isn't running is launched first; the pill lists every hidden app.
- Some of macOS's items (Sound, Focus, Display, Now Playing, Timer…) have an "Always Show / Show When Active" menu beside their switch. Set to Show When Active, the item stays out of the bar when its switch turns on, so it is set to Always Show for the reveal and back before it hides. `SavedState.showWhenActive` records it first, so a crash is undone at the next hide or quit. Enclosure Bar reads the current choice by position and checkmark, then selects the replacement in the same menu (`MenuSettings.setShowMode`).
- The pill keeps a spinner on the item until its menu opens. macOS's own items appear within a fraction of a second once shown, so their wait gives up after 3 s (10 s for apps, 15 s for one just launched).
- An item that lands behind macOS's « overflow is shown by expanding the overflow, which is collapsed again when the item hides.
- Opening an item leaves the pointer in place. If AXPress opens nothing, including for Kilobat's buttons, the item stays visible for 10 s so the user can click it. Hovering over the item extends the wait.

## Reading the menu bar

The menu bar is drawn by MenuBarAgent, one window per bar. `Inventory` reads each window's items through Accessibility; the owning app is the process behind each item's remote view. With several displays only the active one's bar (the display last clicked) lays out apps' items; the others hold 0×0 placeholders at the origin, as can a stale copy at the same frame. The bar with the most items actually laid out wins (`Inventory.isPlaced`), so reading, reordering and opening items follow the active display. Order is shared: a reorder on one display shows on all.

The running-app list is watched with KVO on `NSWorkspace.runningApplications`, not the launch notifications, which skip apps without a Dock icon. The allow-list must name every running app that may show.

## Reordering

macOS only lets apps reorder menu bar items by a Command-drag. `MenuBarOrder` synthesizes that drag and verifies the result. Each attempt is logged in memory (`Diagnostics.log`) for the Copy Diagnostics report in Settings, which also lists the displays, permissions and every MenuBarAgent window and item, for debugging Macs we can't see.

## Layout

- `Sources/App` — lifecycle (`AppController`), the hiding engine (`Enclosure`), the serial queue for menu bar edits (`SerialGate`), hotkey, updater, relocation.
- `Sources/Model` — persisted selection and preferences. The `Codable` keys in `Models.swift` are persisted; keep them stable.
- `Sources/System` — Accessibility helpers, permissions, the live item inventory, System Settings switches, Kilobat, the allow-list, reordering, the blank-menu-bar click monitor, the capture monitor, diagnostics.
- `Sources/UI` — the pill, the Settings window, the first-run permissions window (`Onboarding`), and `IconRenderer` (removes the captured menu bar background so icons follow the appearance).

## Tests

- `Tests/run-unit-tests.sh` — logic only (Settings model, icon cleanup, the Applications-folder check, bar placement); no permissions. Fails if a run leaves a settings file behind.
- `Tests/run-ax-tests.sh` — end-to-end against the installed app, driven only through Accessibility on another desktop.

## Releases

`release.sh` builds, notarizes and staples the app, then publishes three files to a GitHub release: the zip (the archive Sparkle updates from, listed in `appcast.xml`), a disk image for manual installs (`make-dmg.sh`, notarized separately) and the update feed. It then runs `bump-cask.sh`, which points the Homebrew cask in `kezaer/homebrew-tap` at the published zip; if that step fails, run it again by hand.
