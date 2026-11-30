#!/bin/bash
#   SPACE=<managed space id> Tests/run-ax-tests.sh
#
# Optional: APP (default /Applications/EnclosureBar.app), REORDER_ITEM and
# TOGGLE_ITEM (Settings tile ids; picked automatically when unset), DISPLAYS=1
# to also test on a virtual second display (it appears to the right of your
# screens for about a minute; the suite clicks on it).
set -u
cd "$(dirname "$0")"
APP=${APP:-/Applications/EnclosureBar.app}
BUNDLE=io.github.kezaer.enclosure-bar
SPACE=${SPACE:?set SPACE to the id of another desktop (see defaults read com.apple.spaces)}
work=$(mktemp -d)
T=$work/axdriver
swiftc -O AXDriver.swift -o "$T" -F /System/Library/PrivateFrameworks -framework SkyLight || exit 1

# A menu-bar-only app (no Dock icon), the kind macOS's launch notifications
# skip. macOS only shows allowed apps from /Applications.
PROBE_ID=$BUNDLE.test-probe
PROBE=/Applications/EnclosureBarTestProbe.app
mkdir -p "$PROBE/Contents/MacOS"
swiftc -O Probe/main.swift -o "$PROBE/Contents/MacOS/probe" || exit 1
cat > "$PROBE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$PROBE_ID</string>
<key>CFBundleExecutable</key><string>probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$PROBE" 2>/dev/null
remove_probe() {
    pkill -f "$PROBE/Contents/MacOS/probe" 2>/dev/null
    rm -rf "$PROBE" "${USER_PROBE:-/nonexistent}"
    defaults delete "$PROBE_ID" 2>/dev/null
    rm -f ~/Library/Preferences/"$PROBE_ID".plist
}

pass=0; fail=0; skip=0
check() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
skip() { echo "SKIP  $1"; skip=$((skip+1)); }
wait_for() { local cond=$1 timeout=${2:-12} i; for ((i = 0; i < timeout * 4; i++)); do eval "$cond" && return 0; sleep 0.25; done; return 1; }
settings_open() { "$T" tree >/dev/null 2>&1; }
idle() { wait_for '! "$T" tree 2>/dev/null | grep -q "Updating the menu bar"' 20; }
shown() { "$T" row | sed 's/ || .*//'; }
hidden() { "$T" row | sed 's/.* || //'; }
movable() { "$T" tree | grep 'actions=.*Move Left' | sed 's/.*id=\([^ ]*\) .*/\1/'; }
single_button() { ! echo "$1" | grep -q -e '|' -e '/'; }
reopen_app() { open -a "$APP"; open -a "$APP"; }
app_of() { local id=${1%%/*}; echo "${id%%|*}"; }
open_settings() {
    reopen_app
    wait_for settings_open 30 && "$T" toSpace "$SPACE" >/dev/null
}

saved_style=$(defaults read $BUNDLE StatusIconStyle 2>/dev/null || true)
saved_icon=$(defaults read $BUNDLE ShowStatusIcon 2>/dev/null || true)
cleanup() {
    if [ -n "${hidden_item:-}" ] && settings_open && hidden | grep -qw "$hidden_item"; then
        "$T" act "$hidden_item" >/dev/null; idle
    fi
    settings_open && "$T" act Done >/dev/null
    if [ -n "$saved_style" ]; then defaults write $BUNDLE StatusIconStyle "$saved_style"; else defaults delete $BUNDLE StatusIconStyle 2>/dev/null; fi
    if [ -n "$saved_icon" ]; then defaults write $BUNDLE ShowStatusIcon -bool "$([ "$saved_icon" = 1 ] && echo true || echo false)"; else defaults delete $BUNDLE ShowStatusIcon 2>/dev/null; fi
}
trap 'cleanup; remove_probe; pkill -f "$work/vdisplay" 2>/dev/null; rm -rf "$work"' EXIT

HOME_SPACE=$("$T" space)
open_settings
icon_was_hidden=
if [ "$("$T" value "Show menu bar icon")" = 0 ]; then
    icon_was_hidden=1; "$T" act "Show menu bar icon" >/dev/null
    wait_for '[ "$("$T" value "Show menu bar icon")" = 1 ]' 4
fi
check "settings window open" settings_open
check "user stays on their Space" '[ "$("$T" space)" = "$HOME_SPACE" ]'
check "style buttons are named" '"$T" tree | grep -q "AXRadioButton id= label=Middle Dot"'
check "seven icon styles offered" '[ "$("$T" tree | grep -c AXRadioButton)" = 7 ]'
check "decorative symbols hidden" '! "$T" tree | grep -q "Rectangle"'
check "locked items have no move actions" '! "$T" tree | grep "id=com.apple.menuextra.clock" | grep -q "Move"'
if "$T" tree | grep -q "Show real icons"; then skip "real icons (Screen Recording not granted)"; fi

pick_reorder_item() {
    local row prev=; row=$(shown | tr ' ' '\n')
    for id in $row; do
        if movable | grep -qx "$id" && single_button "$id" && single_button "$prev" && [ -n "$prev" ] && [ "$prev" != "$BUNDLE" ]; then
            echo "$id"; return
        fi
        prev=$id
    done
}
ITEM=${REORDER_ITEM:-$(pick_reorder_item)}
if [ -n "$ITEM" ] && LEFT=$(shown | tr ' ' '\n' | grep -B1 -x "$ITEM" | head -1) && [ "$LEFT" != "$ITEM" ]; then
    LEFT_APP=$(app_of "$LEFT"); ITEM_APP=$(app_of "$ITEM")
    before_in_bar() {
        local order; order=$("$T" bar | tr ' ' '\n')
        local a b; a=$(echo "$order" | grep -n -x "$1" | tail -1 | cut -d: -f1); b=$(echo "$order" | grep -n -x "$2" | tail -1 | cut -d: -f1)
        [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
    }
    "$T" act "$ITEM" "Move Left" >/dev/null; idle
    check "Move Left reorders the settings row ($ITEM)" 'shown | grep -q "$ITEM $LEFT"'
    check "Move Left reorders the real menu bar" 'wait_for "before_in_bar $ITEM_APP $LEFT_APP"'
    "$T" act "$ITEM" "Move Right" >/dev/null; idle
    check "Move Right reorders the settings row" 'shown | grep -q "$LEFT $ITEM"'
    check "Move Right reorders the real menu bar" 'wait_for "before_in_bar $LEFT_APP $ITEM_APP"'
else
    skip "reorder (no movable item with a left neighbor)"
fi

TOGGLE=${TOGGLE_ITEM:-$(movable | while read -r id; do single_button "$id" && echo "$id"; done | grep -v -e '^com.apple.' -e "^$BUNDLE$" | grep -x -f <(shown | tr ' ' '\n') | head -1)}
if [ -n "$TOGGLE" ]; then
    "$T" act "$TOGGLE" >/dev/null; hidden_item=$TOGGLE; idle
    check "press hides $TOGGLE in settings" 'hidden | grep -qw "$TOGGLE"'
    check "press hides it in the menu bar" 'wait_for "! \"$T\" bar | grep -qw $TOGGLE"'
    open -g "$PROBE"
    check "a menu-bar-only app launched while hiding shows" 'wait_for "\"$T\" bar | grep -qF $PROBE_ID" 10'
    pkill -f "$PROBE/Contents/MacOS/probe"
    # macOS hides it from ~/Applications whatever the rule allows; Settings says so.
    USER_PROBE=~/Applications/EnclosureBarTestProbe.app
    wait_for '! pgrep -f "$PROBE/Contents/MacOS/probe" >/dev/null' 5
    mkdir -p ~/Applications && ditto "$PROBE" "$USER_PROBE" && open -g "$USER_PROBE"
    wait_for 'pgrep -f "$USER_PROBE/Contents/MacOS/probe" >/dev/null' 10
    "$T" act Done >/dev/null; wait_for '! settings_open' 4
    open_settings
    check "settings names an app hidden for running outside Applications" 'wait_for "\"$T\" tree | grep -q \"macOS hides\"" 10'
    pkill -f "$USER_PROBE/Contents/MacOS/probe"
    "$T" act "$TOGGLE" >/dev/null; hidden_item=; idle
    check "press shows it in settings" 'shown | grep -qw "$TOGGLE"'
    check "press shows it in the menu bar" 'wait_for "\"$T\" bar | grep -qw $TOGGLE"'
else
    skip "hide and show (no single-item app in the menu bar)"
fi

"$T" act "Middle Dot" >/dev/null
check "style Middle Dot saved" 'wait_for "[ \"\$(defaults read $BUNDLE StatusIconStyle)\" = middleDot ]" 4'
"$T" act Ring >/dev/null
check "style Ring saved" 'wait_for "[ \"\$(defaults read $BUNDLE StatusIconStyle)\" = ring ]" 4'
style_label() { case $1 in middleDot) echo "Middle Dot" ;; verticalDots) echo "Vertical Dots" ;; *) echo "$(echo "${1:0:1}" | tr a-z A-Z)${1:1}" ;; esac; }
"$T" act "$(style_label "${saved_style:-middleDot}")" >/dev/null

check "own icon can be reordered but not hidden" '"$T" tree | grep "id=$BUNDLE " | grep -q "Move Left" && ! "$T" tree | grep "id=$BUNDLE " | grep -q "Other Row"'
"$T" act "Show menu bar icon" >/dev/null
check "own tile leaves the row with the icon" 'wait_for "! \"$T\" row | grep -q $BUNDLE" 8'
check "icon toggle hides the status item" 'wait_for "! \"$T\" bar | grep -q $BUNDLE" 4'
"$T" act "Show menu bar icon" >/dev/null
check "icon toggle shows the status item" 'wait_for "\"$T\" bar | grep -q $BUNDLE" 4'
check "own tile returns with the icon" 'wait_for "\"$T\" row | grep -q $BUNDLE" 8'

if [ -n "$TOGGLE" ]; then
    "$T" act "$TOGGLE" >/dev/null; hidden_item=$TOGGLE; idle
    "$T" act Done >/dev/null
    osascript -e "tell application id \"$BUNDLE\" to quit" >/dev/null 2>&1
    check "quit restores hidden items" 'wait_for "! pgrep -f \"$APP\" >/dev/null" 30 && wait_for "\"$T\" bar | grep -qw $TOGGLE"'
    open -a "$APP"
    check "relaunch hides them again" 'wait_for "! \"$T\" bar | grep -qw $TOGGLE" 30'
    open_settings
    "$T" act "$TOGGLE" >/dev/null; hidden_item=; idle
    check "shown again for cleanup" 'wait_for "\"$T\" bar | grep -qw $TOGGLE"'
fi

# Two displays. On macOS 27 only the active display's menu bar (the one on
# the display last clicked) lays out apps' items; `bar` reads that one.
if [ "${DISPLAYS:-}" = 1 ]; then
    clang -fobjc-arc -framework AppKit VirtualDisplay.m -o "$work/vdisplay" || exit 1
    mkfifo "$work/vd.in"
    "$work/vdisplay" 1280 800 < "$work/vd.in" > "$work/vd.out" &
    exec 7> "$work/vd.in"   # the display lives until this closes
    remove_display() { exec 7>&-; wait_for '! pgrep -f "$work/vdisplay" >/dev/null' 5; }
    wait_for '[ -s "$work/vd.out" ]' 10
    read -r VX VY VW VH <<< "$("$T" bounds "$(head -1 "$work/vd.out")")"
    on_second() { [ "$1" -ge "$VX" ] && [ "$1" -lt $((VX + VW)) ]; }
    focus_second() { "$T" click $((VX + VW / 2)) $((VY + VH / 2)); sleep 1; }
    pill_on_second() {
        local x; for x in $("$T" windows | awk '$1 > 0 { print $2 }'); do on_second "$x" && return 0; done; return 1
    }
    settings_x() { osascript -e "tell application \"System Events\" to tell (first process whose bundle identifier is \"$BUNDLE\") to get item 1 of (get position of window \"Enclosure Bar\")"; }

    "$T" act Done >/dev/null; wait_for '! settings_open' 4
    sleep 2   # a new display takes a moment to accept clicks
    focus_second
    reopen_app; wait_for settings_open 30
    check "second display: Settings opens on it" 'wait_for "on_second \$(settings_x)" 4'
    if [ -n "$ITEM" ] && [ -n "${LEFT:-}" ]; then
        "$T" act "$ITEM" "Move Left" >/dev/null; idle
        check "second display: Move Left reorders its menu bar" 'wait_for "before_in_bar $ITEM_APP $LEFT_APP"'
        "$T" act "$ITEM" "Move Right" >/dev/null; idle
        check "second display: Move Right puts it back" 'wait_for "before_in_bar $LEFT_APP $ITEM_APP"'
    fi
    if [ -n "$TOGGLE" ]; then
        "$T" act "$TOGGLE" >/dev/null; hidden_item=$TOGGLE; idle
        check "second display: hiding works on its menu bar" 'wait_for "! \"$T\" bar | grep -qw $TOGGLE"'
    fi
    "$T" act Done >/dev/null; wait_for '! settings_open' 4
    focus_second
    osascript -e 'tell application "System Events" to key code 49 using option down'
    check "second display: ⌥Space opens Enclosure Bar on it" 'wait_for pill_on_second 4'
    osascript -e 'tell application "System Events" to key code 53'
    remove_display
    check "removing the display keeps hidden items hidden" '[ -z "$TOGGLE" ] || ! "$T" bar | grep -qw "$TOGGLE"'
    check "removing the display keeps the app running" 'pgrep -f "$APP" >/dev/null'
    open_settings
    if [ -n "$TOGGLE" ]; then
        "$T" act "$TOGGLE" >/dev/null; hidden_item=; idle
        check "shown again for cleanup" 'wait_for "\"$T\" bar | grep -qw $TOGGLE"'
    fi
fi

if [ -n "$icon_was_hidden" ] && [ "$("$T" value "Show menu bar icon")" = 1 ]; then
    "$T" act "Show menu bar icon" >/dev/null
    wait_for '[ "$("$T" value "Show menu bar icon")" = 0 ]' 4
fi
"$T" act Done >/dev/null
check "Done closes settings" 'wait_for "! settings_open" 4'
check "app keeps running" 'pgrep -f "$APP" >/dev/null'
echo "$pass passed, $fail failed, $skip skipped"
[ "$fail" -eq 0 ]
