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

## For coding agents

Open **Agents…** from the Enclosure Bar menu, or choose **Settings → Agents**. Select the coding tools you use and choose **Install for N**. The skill teaches an agent when to clear the menu bar, how to find the test app’s icon and how to restore your icons. The MCP server lets it do that through the installed app’s Accessibility grant. The shared **.agents** option installs the skill alone.

| Provider | Personal skill directory (under your home) | User MCP configuration |
| --- | --- | --- |
| Claude Code | `.claude/skills/enclosure-bar/` | `.claude.json` |
| Codex CLI | `.codex/skills/enclosure-bar/` | `.codex/config.toml` |
| Cursor | `.cursor/skills/enclosure-bar/` | `.cursor/mcp.json` |
| Gemini CLI | `.gemini/skills/enclosure-bar/` | `.gemini/settings.json` |
| .agents | `.agents/skills/enclosure-bar/` | — |

Each directory contains a versioned `SKILL.md`. The installer registers `enclosure-bar` with the executable inside the running app bundle and the argument `mcp`. It saves the previous config beside it as a private `.bak` before an edit. On launch, Enclosure Bar updates installed skills and repairs registered executable paths if the app moved. **Remove** removes the provider’s copy. An agent that also discovers the shared skill can still use that copy.

For a shell setup, use the app executable directly or choose **Install enclosure-bar command** in Settings. It links the executable in a writable Homebrew bin directory or falls back to `~/.local/bin`. Include that directory on your PATH to use the short command.

```sh
bar=/Applications/EnclosureBar.app/Contents/MacOS/enclosure-bar
"$bar" agents status --json
"$bar" agents install                         # detected providers plus .agents
"$bar" agents install --providers claude,codex
"$bar" agents install --providers agents --no-mcp
"$bar" agents uninstall --providers codex --no-skill   # remove just the MCP entry
```

Open a new agent session to pick up the skill and MCP tools. **Allow agents to control Enclosure Bar** is enabled by default for local processes under your account. Settings also lets you copy the Claude Code and Codex MCP configurations. Use `get_status` to check permissions. Screen Recording supplies icon previews.

### A typical test

1. Call `begin_test_session` with `{"hide":"all","keep_visible":["com.example.myapp"],"label":"Menu smoke test"}`. The app under test can launch later. Check `unapplied` for any exceptions.
2. Launch the app and call `wait_for_item` with `{"bundle_id":"com.example.myapp"}`. It returns a hit-tested frame in Quartz screen points. It can expand the « overflow without moving the pointer.
3. Run the test. In cleanup, call `end_test_session` and check `unrestored`. The menu bar icon also offers **End Test Session**.

| Tool | Arguments and behavior |
| --- | --- |
| `list_items` | `include_macos` defaults to true. Each item has an ID, name, bundle ID, kind, visible or hidden state, and an `on_screen` flag. Reachable items include a frame. |
| `begin_test_session` | `hide` accepts `"all"` (default), `"none"` (keep existing choices), or an array of item or bundle IDs. `keep_visible` overrides hiding. `new_items` accepts `"show"` (default) or `"hide"`. Optional arguments are `include_macos` (default false), `ttl_seconds` (1–86400, default 3600), `label`, `end_on_disconnect`, and `replace`. Use `preset` instead of `hide` to start from saved visibility. |
| `set_items` | Pass `{"items":[{"item":"com.example.myapp","visible":true}]}` during a session. An ordinary app's icons share a visibility setting. Kilobat's buttons can be controlled individually. |
| `wait_for_item` | Supply one of `bundle_id` or `name`, optional `timeout_seconds` (0–300, default 15) and `ensure_visible` (default true). Waiting for a hidden item or expanding overflow outside a session starts a restorable session. |
| `end_test_session` | No arguments. Restores the snapshot and returns any differences, including original slots whose apps have quit. If `active` remains true, a switch or rule still needs restoration and the app retries. Safe to repeat. |
| `get_status` | No arguments. Returns the version, permissions, pause state, and session ID, label, start, expiry and controlled groups. |
| `save_preset`, `apply_preset`, `delete_preset` | Each takes `{"name":"smoke-test"}`. Saving replaces the named preset. Applying uses the current session or starts one with the default TTL and macOS policy. |
| `list_presets` | No arguments. Returns saved names. |

Only one session can run at a time. A second begin fails unless `replace` is true. Sessions normally survive client disconnects. The app journals the original state before changing it and restores it on expiry or relaunch. Temporary choices leave your saved Enclosure Bar settings intact. macOS can hide apps running outside `/Applications` whenever an allow-list is active, including development builds. A test that needs both hiding and a reachable icon should launch its app from `/Applications`.

Scripts can use the same commands and JSON arguments through `ctl`. For example:

```sh
bar=/Applications/EnclosureBar.app/Contents/MacOS/enclosure-bar
"$bar" ctl test-begin --hide all --show com.example.myapp
trap '"$bar" ctl test-end' EXIT
"$bar" ctl list --json
"$bar" ctl wait_for_item '{"bundle_id":"com.example.myapp","timeout_seconds":20}'
```

Run `ctl --help` for the full input schemas. With `ctl test-begin --end-on-disconnect`, the command prints the session and holds it until stdin closes or the process exits. Both clients connect to the same-user socket at `~/Library/Application Support/Enclosure Bar/control.sock` and can launch Enclosure Bar on demand.

[Development](docs/DEVELOPMENT.md) · [Architecture](docs/ARCHITECTURE.md) · [Changelog](CHANGELOG.md) · [GPL-3.0](LICENSE), includes [Sparkle](https://sparkle-project.org) (MIT)
