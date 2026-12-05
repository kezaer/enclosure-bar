<p align="center"><img src="Assets/AppIcon.png" width="128" alt=""></p>

<h1 align="center">Enclosure Bar</h1>

<p align="center">Tuck the menu bar items you don't need into a glass capsule.<br>Open it with ⌥Space or a click on an empty spot in the menu bar.</p>

<p align="center"><img src="docs/images/enclosure.png" width="640" alt="The enclosure open below the menu bar, holding hidden menu bar items"></p>

<p align="center"><img src="docs/images/settings.png" width="640" alt="Settings: the items in the menu bar and in Enclosure Bar, and options"></p>

## Install

```sh
brew trust kezaer/tap
brew install --cask kezaer/tap/enclosure-bar
```

Or download the disk image from the [latest release](https://github.com/kezaer/enclosure-bar/releases/latest). Requires macOS 27.

<p align="center"><img src="docs/images/installer.png" width="480" alt="The installer window: drag Enclosure Bar into the enclosure"> <img src="docs/images/welcome.png" width="400" alt="The welcome window listing the permissions to allow"></p>

## Good to know

- Click an item in Settings to move it between the menu bar and Enclosure Bar. Drag to reorder.
- Right-click Enclosure Bar or its menu bar icon for Settings, Pause and Quit.
- Quitting shows every hidden item again.
- While apps are hidden, macOS also hides menu bar apps that run from outside /Applications, and clicking the clock doesn't open Notification Center. Both come from the macOS mechanism Enclosure Bar uses to hide apps.
- Something wrong? **Copy Diagnostics** in Settings and paste it into an [issue](https://github.com/kezaer/enclosure-bar/issues). Read it first: it lists your Mac, displays and menu bar apps.

[Development](docs/DEVELOPMENT.md) · [Architecture](docs/ARCHITECTURE.md) · [Changelog](CHANGELOG.md) · [GPL-3.0](LICENSE), includes [Sparkle](https://sparkle-project.org) (MIT)
