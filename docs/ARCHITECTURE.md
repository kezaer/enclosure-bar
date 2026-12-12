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

- The pill lists macOS items and hidden apps that are running. Quitting an app leaves its saved choice in place for the next launch.
- Some of macOS's items (Sound, Focus, Display, Now Playing, Timer…) have an "Always Show / Show When Active" menu beside their switch. Set to Show When Active, the item stays out of the bar when its switch turns on, so it is set to Always Show for the reveal and back before it hides. `SavedState.showWhenActive` records it first, so a crash is undone at the next hide or quit. Enclosure Bar reads the current choice by position and checkmark, then selects the replacement in the same menu (`MenuSettings.setShowMode`).
- The pill keeps a spinner on the item until its menu opens. Enclosure Bar waits up to 3 seconds for a macOS item to appear and up to 10 seconds for an app.
- An item that lands behind macOS's « overflow is shown by expanding the overflow, which is collapsed again when the item hides.
- Opening an item leaves the pointer in place. If AXPress opens nothing, including for Kilobat's buttons, the item stays visible for 10 s so the user can click it. Hovering over the item extends the wait.

## Pictures in the pill

`PillPanel` asks for updates only for the supported items in the open pill. Each adapter matches a specific group ID with exactly one glyph. `LivePillSignals` reads local state, `LivePillIcon` interprets it, and `LivePillImage` draws template images. The image and its accessible label change together inside a fixed slot. The original group ID and glyph index still identify the target of a click or drag.

| Item | What the picture means |
| --- | --- |
| Wi-Fi | Radio power, association and signal strength from CoreWLAN. No network name, location permission or internet probe is needed. |
| Battery | Internal battery level and charging state from IOKit. Hover for the percentage. |
| Sound | Volume and mute on the current default output from Core Audio. |
| Bluetooth | Controller power from the local System Information report. |
| Kumo | A filled cloud means the core reports `running` and `controllerReady`. An outline means `stopped`. This measures core readiness only. Enclosure Bar runs `status --json` using the executable of a running copy at `/Applications/Kumo.app`. |

Live images stay in memory. When an adapter has no reliable reading, or an item has no adapter, the pill uses the same `IconRenderer` path as Settings. It tries the saved menu bar picture first, then a system symbol or app icon. Screen Recording is optional. With permission, `Inventory.snapshot` can save a picture before an item is hidden and after a menu closes if the button was actually shown and can be verified. Settings can also preview visible items. Opening the pill or Settings never reveals a hidden item to fill a missing picture. The former `IconRefresh` defaults key is ignored.

## Reading the menu bar

The menu bar is drawn by MenuBarAgent, one window per bar. `Inventory` reads each window's items through Accessibility; the owning app is the process behind each item's remote view. With several displays only the active one's bar (the display last clicked) lays out apps' items; the others hold 0×0 placeholders at the origin, as can a stale copy at the same frame. The bar with the most items actually laid out wins (`Inventory.isPlaced`), so reading, reordering and opening items follow the active display. Order is shared: a reorder on one display shows on all.

The running-app list is watched with KVO on `NSWorkspace.runningApplications`, not the launch notifications, which skip apps without a Dock icon. The allow-list must name every running app that may show.

## Reordering

Dragging a hidden tile out of Settings hands its preview to `PillDrag`. The window supplies screen coordinates and keeps the original SwiftUI gesture until release. The insertion line and drop use the same neighbor on the target display. Back inside the window, the row preview resumes. A release away from both destinations cancels the drag.

The drop goes through the regular Settings edit queue. It shows the whole group, requests its position, then reconciles both rows against macOS. If a quick release beats the first layout, the queued edit resolves the point against fresh menu bar slots before changing visibility.

On macOS 27.2.1, MenuBarAgent sometimes closes the floating icon while the mouse is still down. The same failure occurs with Enclosure Bar and Magnet both quit. For a horizontal Command-drag, `DragWindowWatch` briefly samples window bounds off the main thread. It recognizes an interruption when a stationary MenuBarAgent overlay at the press disappears within 160 ms and stays absent for two samples. A sustained stationary window is inconclusive.

When that failure is confirmed, `DragRecovery` marks the insertion point between visible items. A downward turn into the pill cancels recovery. On release, `MenuBarOrder` checks both buttons on the original display again before each attempt. It briefly hides the pointer during the assisted move, checks the resulting order through Accessibility and stops on new input. Recovery skips ambiguous items, pinned controls, paused mode and active agent sessions.

The Quartz event count can lag behind a press. Each assisted gesture allocates consecutive nonzero event numbers for its attempts. During recovery, temporary AppKit monitors notice new clicks, movement, scrolling and typing. They ignore events from Enclosure Bar and retain only cancellation flags. A new left click takes ownership of the button immediately. Otherwise, an interrupted attempt balances its own press before yielding.

For wide items, `DragRecovery` reads the layout on the pressed display. During one drag, Accessibility can alternate between the original frame, the floating icon’s position and a zero frame. For a single button with the same owner and process, the drag plan always uses the mouse-down position. A swap counts as placed only once the small neighbor has moved across the original center too. Live geometry and hit tests still guard every assisted press. Moving a 167-point item past a 46-point neighbor shifts it only 46 points. A short drag in that direction can mark the swap even when the pointer is still inside the item. If the floating window disappears early, an underline follows the original grab point without taking a screenshot.

For an adjacent swap with a small, single-button third-party app, the marker can appear as soon as the layout is available. It stays visible as the pointer crosses the neighbor’s center. If the window observation is inconclusive, the gesture must travel at least 28 points and 80% of the slot displacement, with Command held through release over the marked destination. In that case every MenuBarAgent overlay must close before any assistance.

On release, Enclosure Bar waits for any moving native window to close and checks the actual order. If both buttons remain in their original positions, the first assisted drag event already crosses the neighbor’s center. On macOS 27.2.1, MenuBarAgent can place the item at that first event even when WindowServer refuses to move the floating window. The app checks the order after an early end too. If the swap still has not landed, moving the smaller button in the opposite direction produces the same order. System controls, spacers, multi-button apps and moves across a gap use only the direct path.

When the native window closes, Accessibility can report the final frames while hit tests still return the bare menu bar. Before the first assisted swap, Enclosure Bar gives that specific result up to 120 ms to clear. A change in button positions, a different hit or new input cancels the attempt. The cursor stays visible during this check.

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

`enclosurebar update` and `enclosure-bar update` enter `UpdateCLI` before the GUI starts. Both resolve the enclosing app through the executable symlink. A command-line Sparkle user driver uses the same feed and public key as the app. Checks use Sparkle’s information-only API. Installation checks the agent session journal before starting and again before relaunch. The command reads the replaced bundle’s Info.plist directly to verify the installed version and build.

`release.sh` builds, notarizes and staples the app, then publishes three files to a GitHub release: the zip (the archive Sparkle updates from, listed in `appcast.xml`), a disk image for manual installs (`make-dmg.sh`, notarized separately) and the update feed. It then runs `bump-cask.sh`, which points the Homebrew cask in `kezaer/homebrew-tap` at the published zip; if that step fails, run it again by hand.
