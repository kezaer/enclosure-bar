# Enclosure Bar

A macOS menu bar app that keeps selected status items in a pill. Click the Enclosure Bar icon or an empty part of the menu bar to open it. Right-click the icon to open Settings, move items between Shown and Hidden, or enable launch at login.

## Build

On macOS 27 or later with the macOS 27 SDK and Swift toolchain installed, run:

```sh
./build.sh
```

The script produces `EnclosureBar.app` in the project directory. It reuses the signing identity of a previous build when available. A fresh checkout uses ad hoc signing by default. Set `SIGN_IDENTITY` to your code signing identity to keep macOS permission grants across rebuilds.
