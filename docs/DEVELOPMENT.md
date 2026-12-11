# Development

## Build

With the macOS 27 SDK and Swift toolchain installed:

```sh
./build.sh
```

This fetches the pinned Sparkle release into `Vendor/` and produces `EnclosureBar.app` in the project directory. It reuses the signing identity of a previous build when available; a fresh checkout signs ad hoc. Set `SIGN_IDENTITY` to your code signing identity to keep macOS permission grants across rebuilds.

To try a local build, quit Enclosure Bar and move the installed copy to the Trash before copying the new one in: macOS protects installed, notarized apps from being overwritten.

See [ARCHITECTURE.md](ARCHITECTURE.md) for how hiding works.

## Tests

- `Tests/run-unit-tests.sh` — fast logic tests for Settings row moves, drag insertion, and icon cleanup. Off-screen checks measure width and bottom clearance for Settings and Onboarding with long text and for the pill in its natural and scrolling layouts. No permissions are needed, and the menu bar stays untouched. `release.sh` runs these first.
- Set `EB_MENU_BAR_DRAG_PROBE=1` when running the unit tests on a Mac with Accessibility permission to replay sideways drags against real menu bar items. The probe feeds events directly to the handler. It leaves the pointer and menu bar untouched.
- To check the live icons on the build Mac, set `EB_LIVE_ICON_PROBE` to an existing output directory when running the unit tests. The optional probe reads all five adapters once with the current user’s environment, prints the state or fallback for each, and draws the available icons to `live-icons.png` off-screen. It leaves the menu bar alone. The regular tests use simulated states and require no running apps.
- After building, run `Tests/run-update-test.py` with OpenSSL 3 or newer on PATH. It exercises the update command through a temporary symlink, checks the active-session guard and installs a signed fixture from a loopback feed. It uses a separate bundle identifier and temporary home. For direct CLI tests on macOS 27, set `SIGN_IDENTITY` when building so the hardened executable can load Sparkle.
- `Tests/run-ax-tests.sh` — end-to-end tests of the installed app, driven only through Accessibility. Settings is moved to another desktop so the run stays out of your way. It covers reordering, hiding and showing, icon options, and that quitting restores hidden items, and it puts everything back afterwards. Pass the managed space id of another desktop (see `defaults read com.apple.spaces`):

  ```sh
  SPACE=280 Tests/run-ax-tests.sh
  ```

  Add `DISPLAYS=1` to also test on a virtual second display (`Tests/VirtualDisplay.m`): Settings, reordering, hiding and ⌥Space on it, and unplugging it while items are hidden. It appears beside your screens for about a minute and the suite clicks on it. macOS keeps one colour profile for it in `/Library/ColorSync/Profiles/Displays/`, reused on every run.

  Reordering still moves the cursor briefly: macOS only lets apps reorder menu bar items with a Command-drag.

## Release

1. Add a `## <version>` section to `CHANGELOG.md` and commit.
2. Run `./release.sh <version> --publish`. It builds with the hardened runtime, notarizes and staples, zips, makes the disk image (`make-dmg.sh`), writes the signed Sparkle feed (`appcast.xml`), tags the version, creates the GitHub release with all three files and updates the Homebrew cask in [kezaer/homebrew-tap](https://github.com/kezaer/homebrew-tap) (`bump-cask.sh`, safe to re-run if that step fails).

The one-time signing, notarization and update-key setup is described at the top of `release.sh`. Updates only reach users while the repository's releases are public.
