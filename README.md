# Enclosure Bar

A macOS menu bar app that tucks selected status items into a floating glass capsule. Open it by clicking the Enclosure Bar icon, clicking an empty part of the menu bar, or pressing ⌥Space. Right-click the icon for Settings, where you move items between the menu bar and Enclosure Bar, reorder them, and turn on launch at login.

Settings can hide the Enclosure Bar icon (the pill then opens from an empty spot in the menu bar or ⌥Space) and offers seven small icon styles. Hidden items are restored when the app quits.

## Build

On macOS 27 or later with the macOS 27 SDK and Swift toolchain installed, run:

```sh
./build.sh
```

The script produces `EnclosureBar.app` in the project directory. It reuses the signing identity of a previous build when available. A fresh checkout uses ad hoc signing by default. Set `SIGN_IDENTITY` to your code signing identity to keep macOS permission grants across rebuilds.

## Layout

- `Sources/App` — app lifecycle (`AppController`), the engine that hides, restores and reveals items (`Enclosure`), the serial work queue and the ⌥Space hotkey.
- `Sources/Model` — persisted selection (`Group`, `Glyph`, `Store`).
- `Sources/System` — menu bar access: Accessibility helpers, the live item inventory, System Settings → Menu Bar switches, Kilobat's per-button preferences, the runtime visibility service, menu bar reordering and the blank-bar click monitor.
- `Sources/UI` — the pill, the Settings window, and `IconRenderer`, which strips the menu bar background from captured icons so they adapt to light and dark appearance.

## Tests

- `Tests/run-unit-tests.sh` — fast logic tests (Settings row moves, drag insertion, icon cleanup). No permissions needed; nothing in the menu bar changes.
- `Tests/run-ax-tests.sh` — end-to-end tests of the installed app, driven only through Accessibility. Settings is moved to another desktop so the run stays out of your way. It covers reordering, hiding and showing, icon options, and that quitting restores hidden items. It puts everything back afterwards. Pass the managed space id of another desktop (see `defaults read com.apple.spaces`):

  ```sh
  SPACE=280 Tests/run-ax-tests.sh
  ```

  Reordering still moves the cursor briefly: macOS only lets apps reorder menu bar items with a Command-drag.

## Release

`./release.sh <version>` builds with the hardened runtime, notarizes, staples and zips the app into `dist/`; add `--publish` to tag the release and create it on GitHub. See the header of `release.sh` for the one-time signing and notarization setup.
