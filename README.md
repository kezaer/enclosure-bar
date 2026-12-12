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
- Drag an icon from the pill or the **Enclosure Bar** row in Settings directly onto the macOS menu bar. Release at the insertion line to show it there. Settings updates both rows automatically.
- Hold Command and drag sideways to reorder menu bar items. Drag down out of the menu bar to open Enclosure Bar, then drop the item into it to hide it.
- To swap a wide item like Pacemark with a smaller neighbor, Command-drag it about the width of the smaller icon. Release when the vertical line marks the spot you want. If macOS drops the item early, Enclosure Bar may slide the smaller icon across to finish the swap.
- If the icon snaps back while you’re still dragging sideways, keep dragging. A line marks the new position. Release there to let Enclosure Bar finish the move.
- Drag an app within Enclosure Bar to reorder it.
- Right-click Enclosure Bar or its menu bar icon for Settings, Pause and Quit.
- While Enclosure Bar is open, Wi-Fi, Battery, Sound, Bluetooth and Kumo update from local status information. Hover for details. These updates work without Screen Recording.
- Other items keep their last picture, or show an app icon if there’s no picture yet. With Screen Recording allowed, Enclosure Bar can save a new picture when you hide an item or finish using its menu. It never brings an item back just to photograph it.
- Quitting shows every hidden item again.
- While apps are hidden, macOS also hides menu bar apps that run from outside /Applications, and clicking the clock doesn't open Notification Center. Both come from the macOS mechanism Enclosure Bar uses to hide apps.
- Something wrong? **Copy Diagnostics** in Settings and paste it into an [issue](https://github.com/kezaer/enclosure-bar/issues). Read it first: it lists your Mac, displays and menu bar apps.

## For coding agents

Open **Settings → Agents** or **Agents…** in the Enclosure Bar menu. With **Allow agents to control Enclosure Bar** on, **Connect your agents** lists your clients: select them and choose **Install for N**. The welcome window offers the same setup. Each client gets a skill for isolating a menu bar icon, testing it and restoring the menu bar, plus the MCP tools. The shared **.agents** directory always receives just the skill. **Other agent apps…** copies a generic MCP stdio configuration.

| Provider | Personal skill directory (under your home) | User MCP configuration |
| --- | --- | --- |
| Claude Code | `.claude/skills/enclosure-bar/` | `.claude.json` |
| Codex CLI | `.codex/skills/enclosure-bar/` | `.codex/config.toml` |
| Cursor | `.cursor/skills/enclosure-bar/` | `.cursor/mcp.json` |
| Antigravity CLI (formerly Gemini CLI) | `.gemini/config/skills/enclosure-bar/` | `.gemini/config/mcp_config.json` |
| .agents | `.agents/skills/enclosure-bar/` | — |

Each directory contains a versioned `SKILL.md`. When MCP is selected, the installer registers `enclosure-bar` with the executable inside the running app bundle and the argument `mcp`. It saves the previous config beside it as a private `.bak` before an edit. On launch, Enclosure Bar updates installed skills and repairs registered executable paths if the app moved. **Remove** removes the provider’s copy. An agent that also discovers the shared skill can still use that copy.

For shell use, the Homebrew cask and agent setup in Settings install both `enclosurebar` and `enclosure-bar`. Settings links the executable in a writable Homebrew bin directory or falls back to `~/.local/bin`. Include that directory on your PATH or use the executable directly.

### Update Enclosure Bar

Starting in 1.3.16, the CLI uses the app’s signed Sparkle updates. For older versions, upgrade once from the app menu or Homebrew.

```sh
enclosurebar update --check --json   # check without installing
enclosurebar update --json           # install and restart a running copy
```

Omit `--json` for a human-readable message. Both commands return zero on success. The JSON field `status` is `up_to_date`, `available` or `updated`. The `version` and `build` fields identify the installed copy. A check that finds a newer release adds `available_version` and `available_build`. Failures return a nonzero exit code and an `error` field. Finish any active menu bar test session before installing.

### Manage agent integrations

```sh
bar=/Applications/EnclosureBar.app/Contents/MacOS/enclosure-bar
"$bar" agents status --json
"$bar" agents install                         # detected providers plus .agents
"$bar" agents install --providers claude,codex
"$bar" agents install --providers claude,codex --no-mcp   # skill only
"$bar" agents uninstall --providers codex --no-skill   # remove just the MCP entry
```

Open a new agent session to pick up the skill and MCP tools. **Allow agents to control Enclosure Bar** is enabled by default for local processes under your account.

### A typical test

1. Run `enclosure-bar ctl status --json` or call `get_status`. Check the app version, Accessibility and Screen Recording permissions, and active session. Leave another owner's session alone.
2. Run `ctl test-begin --hide all --show com.example.myapp` with the real bundle ID. Save the returned `session_id`, arrange cleanup immediately, and check `unapplied`.
3. Launch the test build from wherever it was built. Run `ctl wait_for_item --bundle-id com.example.myapp`, then `ctl click_item --bundle-id com.example.myapp` to click its icon (or click the center of the returned frame, in Quartz screen points, with your own driver). Run your assertions.
4. In a shell exit trap or a finally block, run `ctl test-end --session-id "$id"` with the ID from step 2. Inspect `unrestored`. If `active` is true, recheck status and retry for that session.

The [bundled skill](Resources/enclosure-bar/SKILL.md) includes the shell example and a CLI-to-MCP command map. Successful `ctl` calls print an operation-specific JSON object and exit 0. Errors print a diagnostic on stderr and exit 1.

| Tool | Arguments and behavior |
| --- | --- |
| `list_items` | `include_macos` defaults to true. Each item has an ID, name, bundle ID, kind, visible or hidden state, and an `on_screen` flag. Reachable items include a frame. |
| `begin_test_session` | `hide` accepts `"all"` (default), `"none"` (keep existing choices), or an array of item or bundle IDs. `keep_visible` overrides hiding. `new_items` accepts `"show"` (default) or `"hide"`. Optional arguments are `include_macos` (default false), `ttl_seconds` (1–86400, default 3600), `label`, `end_on_disconnect`, and `replace`. Use `preset` instead of `hide` to start from saved visibility. |
| `set_items` | Pass `{"items":[{"item":"com.example.myapp","visible":true}]}` during a session. An ordinary app's icons share a visibility setting. Kilobat's buttons can be controlled individually. |
| `wait_for_item` | Supply one of `bundle_id` or `name`, optional `timeout_seconds` (0–300, default 15) and `ensure_visible` (default true). Waiting for a hidden item or expanding overflow outside a session starts a restorable session. |
| `click_item` | Requires `bundle_id`; optional `session_id` and `timeout_seconds` (0–300, default 15). Needs an active session. Clicks the app's status item once like a person would, after showing it if it is hidden or in overflow, and returns the item with its `frame`, `clicked: true` and the `click_point`. Fails if the app has several status items. |
| `end_test_session` | An optional `session_id` limits cleanup to the session you started. Restores the snapshot and returns any differences, including original slots whose apps have quit. If `active` remains true, a switch or rule still needs restoration and the app retries. Safe to repeat. |
| `get_status` | No arguments. Returns the version, permissions, pause state, and session ID, label, start, expiry and controlled groups. |
| `save_preset`, `apply_preset`, `delete_preset` | Each takes `{"name":"smoke-test"}`. Saving replaces the named preset. Applying uses the current session or starts one with the default TTL and macOS policy. |
| `list_presets` | No arguments. Returns saved names. |

Only one session can run at a time. A second begin fails unless `replace` is true. Sessions normally survive client disconnects. The app journals the original state before changing it and restores it on expiry or relaunch. Temporary choices leave your saved Enclosure Bar settings intact. macOS hides apps running outside `/Applications` whenever an allow-list is active, including development builds. So when `keep_visible` names such an app, or one macOS doesn't know yet, the session lifts the allow-list and hides other apps with their System Settings switches instead; the result's `hides_with` says which. This takes a few seconds, and `new_items: "hide"` isn't available then. If the kept app launches from outside `/Applications` during an allow-list session, the session switches over.

Run `ctl --help` for the full input schemas. With `ctl test-begin --end-on-disconnect`, the command prints the session and holds it until stdin closes or the process exits. Both clients connect to the same-user socket at `~/Library/Application Support/Enclosure Bar/control.sock` and can launch Enclosure Bar on demand.

[Development](docs/DEVELOPMENT.md) · [Architecture](docs/ARCHITECTURE.md) · [Changelog](CHANGELOG.md) · [GPL-3.0](LICENSE), includes [Sparkle](https://sparkle-project.org) (MIT)
