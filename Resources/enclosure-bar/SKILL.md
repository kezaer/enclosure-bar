---
name: enclosure-bar
description: Use Enclosure Bar when testing, screenshotting, or automating a macOS app with a menu bar icon or status item, or when a crowded menu bar hides the icon you need.
version: "@APP_VERSION@"
---

# Test a menu bar item

Run Enclosure Bar and the app under test from /Applications (a subfolder works). macOS can hide status items from other locations whenever Enclosure Bar is hiding apps. In particular, launch the installed test build, not a copy in DerivedData.

Prefer the Enclosure Bar MCP tools. Before launching the app under test, call `begin_test_session` with `{"hide":"all","keep_visible":["com.example.MyApp"],"label":"Menu bar test"}`, using its real bundle ID. Inspect `unapplied` for exceptions. If another session is active, leave it with its owner.

Launch the app, then call `wait_for_item` with `{"bundle_id":"com.example.MyApp","timeout_seconds":20}`. Use the center of the returned `frame` in Quartz screen points for the click. The tool can expand the overflow. Read a fresh frame after layout changes.

Always call `end_test_session` in cleanup after a successful begin, including on failure or cancellation. Check `unrestored` and report any differences. If `active` remains true, check restoration again. Never leave a test session running.

## CLI fallback

Use the installed command or the executable inside EnclosureBar.app/Contents/MacOS. A shell test can use an exit trap:

```sh
set -eu
bar=$(command -v enclosure-bar || echo /Applications/EnclosureBar.app/Contents/MacOS/enclosure-bar)
"$bar" ctl test-begin --hide all --show com.example.MyApp --label "Menu bar test"
trap '"$bar" ctl test-end' EXIT
trap 'exit 1' HUP INT TERM
open /Applications/MyApp.app
"$bar" ctl wait_for_item '{"bundle_id":"com.example.MyApp","timeout_seconds":20}'
# Click the frame and run assertions here, inside this shell.
```

All ctl commands emit JSON. Example fields from begin, wait and end, respectively:

```json
{"keep_visible":["com.example.MyApp"],"unapplied":[]}
{"bundle_id":"com.example.MyApp","on_screen":true,"frame":{"x":1200,"y":0,"width":28,"height":24}}
{"session_id":"8BE37785-FD8D-4C6F-BE7A-E926676B85C8","active":false,"unrestored":[]}
```

Use `enclosure-bar ctl status` for the session and permissions, or `enclosure-bar ctl --help` for tool arguments.
