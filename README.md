# Enclosure Bar

A macOS menu bar organizer. Enclosure Bar tucks the menu bar items you choose into a floating glass capsule, so your menu bar shows only what you need.

Open the capsule by clicking an empty spot in the menu bar, pressing ⌥Space, or clicking the Enclosure Bar icon. Click an item in the capsule to open its menu.

Requires macOS 27 or later.

## Install

With [Homebrew](https://brew.sh):

```sh
brew trust kezaer/tap
brew install --cask kezaer/tap/enclosure-bar
```

Then open it and grant the permissions in step 3. Or install by hand:

1. Download `EnclosureBar-<version>.dmg` from the [latest release](https://github.com/kezaer/enclosure-bar/releases/latest), open it and drag **Enclosure Bar** onto **Applications**.
2. Open Enclosure Bar from your Applications folder. (macOS only honors its hiding rule for apps in an Applications folder; a copy opened from elsewhere offers to move itself.)
3. Grant the permissions its welcome window lists (System Settings → Privacy & Security):
   - **Accessibility** (*Device Control and Data Access*), to read and arrange the menu bar.
   - **Screen & System Audio Recording**, optional, to show the real menu bar icons instead of app icons.

Enclosure Bar updates itself; you can also use **Check for Updates…** in its menu.

Something not working? Click **Copy Diagnostics** in Settings and paste the report into a [GitHub issue](https://github.com/kezaer/enclosure-bar/issues). It lists your Mac model and macOS version, Enclosure Bar's location, its permissions, your displays, the apps in your menu bar and Enclosure Bar's recent activity. Read it before posting it publicly.

## Use

- **Settings** (right-click the icon, or the slider button at the end of the capsule): click an item to move it between the menu bar and Enclosure Bar; drag to reorder the real menu bar.
- **Menu bar icon**: seven small styles, or hide it entirely and open Enclosure Bar from an empty spot in the menu bar or ⌥Space.
- **Show who is recording**: while a microphone or camera is in use, hidden apps return to the menu bar so macOS can show which app is recording.
- **Quitting** shows every hidden item again. If Enclosure Bar crashes, hidden third-party apps come back by themselves; hidden system items (Wi-Fi, Sound…) come back the next time you open and quit Enclosure Bar.

Opening a hidden item briefly shows it in the menu bar: macOS anchors every menu to its own menu bar button.

## Build

With the macOS 27 SDK and Swift toolchain installed:

```sh
./build.sh
```

This fetches the pinned Sparkle release into `Vendor/` and produces `EnclosureBar.app` in the project directory. It reuses the signing identity of a previous build when available; a fresh checkout signs ad hoc. Set `SIGN_IDENTITY` to your code signing identity to keep macOS permission grants across rebuilds.

To try a local build, quit Enclosure Bar and move the installed copy to the Trash before copying the new one in: macOS protects installed, notarized apps from being overwritten.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how hiding works.

## Tests

- `Tests/run-unit-tests.sh` — fast logic tests (Settings row moves, drag insertion, icon cleanup). No permissions needed; nothing in the menu bar changes.
- `Tests/run-ax-tests.sh` — end-to-end tests of the installed app, driven only through Accessibility. Settings is moved to another desktop so the run stays out of your way. It covers reordering, hiding and showing, icon options, and that quitting restores hidden items, and it puts everything back afterwards. Pass the managed space id of another desktop (see `defaults read com.apple.spaces`):

  ```sh
  SPACE=280 Tests/run-ax-tests.sh
  ```

  Reordering still moves the cursor briefly: macOS only lets apps reorder menu bar items with a Command-drag.

## Release

1. Add a `## <version>` section to `CHANGELOG.md` and commit.
2. Run `./release.sh <version> --publish`. It builds with the hardened runtime, notarizes and staples, zips, makes the disk image (`make-dmg.sh`), writes the signed Sparkle feed (`appcast.xml`), tags the version, creates the GitHub release with all three files and updates the Homebrew cask in [kezaer/homebrew-tap](https://github.com/kezaer/homebrew-tap) (`bump-cask.sh`, safe to re-run if that step fails).

The one-time signing, notarization and update-key setup is described at the top of `release.sh`. Updates only reach users while the repository's releases are public.

## License

Enclosure Bar is licensed under the [GNU General Public License v3.0](LICENSE). It includes [Sparkle](https://sparkle-project.org) (MIT license).
