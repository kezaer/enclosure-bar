---
name: enclosure-bar
description: Use when testing, screenshotting, or automating a macOS app with a menu bar icon or status item, when menu bar icons flash, disappear, or reshuffle during a test, or when a crowded menu bar hides the icon you need.
version: "1.3.16"
---

# Test a macOS menu bar item

## Quick start

Run `enclosure-bar ctl status --json` first, or call `get_status` if MCP is connected. A response confirms the app is running (the command can launch it). Read `app_version`, `permissions.accessibility`, `permissions.screen_recording`, and `active_session`. If another session is active, leave it with its owner.

## Setup when needed

- Use connected Enclosure Bar MCP tools when available. Otherwise locate the CLI with `command -v enclosure-bar`, then try `/Applications/EnclosureBar.app/Contents/MacOS/enclosure-bar`.
- If the app is missing, ask before running `brew install --cask kezaer/tap/enclosure-bar`. Verify installation with a successful `ctl status`.
- To check for a new Enclosure Bar release, run `enclosurebar update --check --json`. When the user requests an upgrade, run `enclosurebar update --json` outside a test session. This can restart Enclosure Bar. Inspect `status` and `version` and reconnect MCP if needed. Both commands also work with `enclosure-bar` or the full executable path starting in 1.3.16.
- For missing permissions, direct the user to **System Settings → Privacy & Security → Accessibility** for menu bar control, or **Screen & System Audio Recording** under Privacy & Security for icon previews. Have them enable **Enclosure Bar**, then recheck status. Never grant or bypass permissions yourself.
- MCP is optional. If the user wants it, ask before editing client setup. Inspect `enclosure-bar agents status --json` and the client's existing MCP entries. Leave an existing entry alone. For a client without one, run e.g. `enclosure-bar agents install --providers codex` (use `claude`, `cursor`, or `antigravity` as appropriate). Open a new client session for the tools. Use the CLI in the meantime.

## Output contract

A successful `ctl` command exits 0 and prints one JSON object on stdout, with operation-specific fields directly at the top level. JSON is the default. Usage errors and runtime failures both exit 1 with a message on stderr. Inspect result fields even on success. Run `enclosure-bar ctl --help` for aliases and input schemas.

## Test workflow

Use the installed test build's real path and bundle ID. Run the entire test in one shell so cleanup covers failed assertions and interrupts. The example checks for session-ID cleanup before changing visibility. On older builds, use `test-begin --end-on-disconnect` with stdin held open through the test, then close it in cleanup to release your session.

```sh
set -eu
bar=$(command -v enclosure-bar || echo /Applications/EnclosureBar.app/Contents/MacOS/enclosure-bar)
"$bar" ctl --help | jq -e 'any(.commands[]; .name == "end_test_session" and .inputSchema.properties.session_id != null)' >/dev/null
app=/path/to/MyApp.app
bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")
begin=
cleanup() {
    [ -n "$begin" ] || return 0
    id=$(printf '%s\n' "$begin" | jq -er '.session_id')
    end=$("$bar" ctl test-end --session-id "$id") || exit 1
    printf '%s\n' "$end" >&2
    printf '%s\n' "$end" | jq -e '.active == false and .unrestored == []' >/dev/null || exit 1
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
begin=$("$bar" ctl test-begin --hide all --show "$bundle" --label "Menu bar test")
printf '%s\n' "$begin" >&2
printf '%s\n' "$begin" | jq -e '.unapplied == []' >/dev/null
open "$app"
"$bar" ctl wait_for_item --bundle-id "$bundle" --timeout-seconds 20
"$bar" ctl click_item --bundle-id "$bundle"
# Run assertions here. click_item again to close a popover.
```

`--show` supplies `keep_visible`, including for an app that has yet to launch. `click_item` clicks the app's status item once, showing it first if it is hidden or in overflow, and returns its frame. It needs an active session and fails if the app has several status items. To click with your own UI driver instead, the frame uses Quartz screen points: click at `(x + width/2, y + height/2)` and fetch a fresh frame if icons shift. With MCP, put `end_test_session` with the returned `session_id` in a finally block. Report any `unapplied` or `unrestored` entries. If `active` remains true, recheck status and retry cleanup for that ID.

## Command map

| CLI after `enclosure-bar ctl` | MCP tool |
| --- | --- |
| `status` | `get_status` |
| `list` | `list_items` |
| `test-begin` | `begin_test_session` |
| `set_items` | `set_items` |
| `wait_for_item` | `wait_for_item` |
| `click_item` | `click_item` |
| `test-end` | `end_test_session` |
| `list_presets` | `list_presets` |
| `save_preset` | `save_preset` |
| `apply_preset` | `apply_preset` |
| `delete_preset` | `delete_preset` |

## Safety rules

- Always end a session you start. Never end or replace another owner's session.
- Limit clicks and moves to the app under test. Leave the user's apps running. Change Enclosure Bar preferences or presets only when asked.
- Enable `include_macos` for a test session only when it needs a macOS item. Changing those items is slow and touches System Settings.
- Test builds can run from anywhere, such as Xcode's DerivedData. When `--show` names an app outside `/Applications`, or one macOS doesn't know yet, the session hides other apps with their System Settings switches (`hides_with` is `system_settings_switches`). That takes a few seconds and `new_items: hide` isn't available. Outside a session, macOS hides menu bar apps running from outside `/Applications` while Enclosure Bar hides apps.
