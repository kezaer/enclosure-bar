#!/bin/bash
# Accessibility-only test pass against the installed /Applications/EnclosureBar.app.
# Settings is moved to another Space (SPACE=<managed space id>) so the run doesn't
# cover your work. Nothing is clicked, except that reordering the real menu bar is
# a synthetic Command-drag by the app itself (macOS has no other way to do it).
# The run leaves the menu bar as it found it.
set -u
cd "$(dirname "$0")"
T=$(mktemp -d)/axdriver
swiftc -O AXDriver.swift -o "$T" -F /System/Library/PrivateFrameworks -framework SkyLight || exit 1
SPACE=${SPACE:?set SPACE to the id of another desktop (see defaults read com.apple.spaces)}
HOME_SPACE=$("$T" space)
open -a /Applications/EnclosureBar.app
open -a /Applications/EnclosureBar.app   # a second open (reopen) shows Settings
for _ in $(seq 1 40); do "$T" tree >/dev/null 2>&1 && break; sleep 0.5; done
pass=0; fail=0
check() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
shown() { $T row | sed 's/ || .*//'; }
hidden() { $T row | sed 's/.* || //'; }
wait_idle() { sleep "${1:-4}"; }

check "settings window open" '$T tree >/dev/null 2>&1'
$T toSpace $SPACE >/dev/null
check "user stays on their Space" '[ "$($T space)" = "$HOME_SPACE" ]'
check "style buttons are named" '$T tree | grep -q "AXRadioButton id= label=Ring"'
check "decorative symbols hidden" '! $T tree | grep -q "Rectangle"'
check "permission row hidden while Screen Recording is granted" '! $T tree | grep -q "Show real icons"'
check "locked item has no move actions" '! $T tree | grep "id=com.apple.menuextra.clock" | grep -q "Move"'

# Reorder Input Menu one step left and back, relative to whatever is left of it now.
ITEM=com.apple.TextInputMenuAgent
LEFT=$(shown | tr ' ' '\n' | grep -B1 -x "$ITEM" | head -1)
LEFT_APP=${LEFT%%/*}
# True if the last bar item of app $1 comes before the last of app $2.
before_in_bar() {
    local order; order=$($T bar | tr ' ' '\n')
    [ "$(echo "$order" | grep -n -x "$1" | tail -1 | cut -d: -f1)" -lt "$(echo "$order" | grep -n -x "$2" | tail -1 | cut -d: -f1)" ]
}
$T act $ITEM "Move Left" >/dev/null; wait_idle 6
check "Move Left reorders the settings row" 'shown | grep -q "$ITEM $LEFT"'
check "Move Left reorders the real menu bar" 'before_in_bar $ITEM $LEFT_APP'
$T act $ITEM "Move Right" >/dev/null; wait_idle 6
check "Move Right reorders the settings row" 'shown | grep -q "$LEFT $ITEM"'
check "Move Right reorders the real menu bar" 'before_in_bar $LEFT_APP $ITEM'

$T act com.tw93.MoleApp >/dev/null; wait_idle 5
check "press hides Mole in settings" 'hidden | grep -q MoleApp'
check "press hides Mole in the menu bar" '! $T bar | grep -q MoleApp'
$T act com.tw93.MoleApp >/dev/null; wait_idle 6
check "press shows Mole in settings" 'shown | grep -q MoleApp'
check "press shows Mole in the menu bar" '$T bar | grep -q MoleApp'

before=$(defaults read com.user.enclosure-bar StatusIconStyle 2>/dev/null || echo dot)
check "seven icon styles offered" '[ "$($T tree | grep -c AXRadioButton)" = 7 ]'
$T act "Middle Dot" >/dev/null; sleep 1
check "style Middle Dot saved" '[ "$(defaults read com.user.enclosure-bar StatusIconStyle)" = middleDot ]'
$T act Ring >/dev/null; sleep 1
check "style Ring saved" '[ "$(defaults read com.user.enclosure-bar StatusIconStyle)" = ring ]'
B=$(echo $before | sed 's/middleDot/Middle Dot/; s/verticalDots/Vertical Dots/' | awk '{print toupper(substr($0,1,1)) substr($0,2)}'); $T act "$B" >/dev/null; sleep 1
check "style restored to $before" '[ "$(defaults read com.user.enclosure-bar StatusIconStyle)" = "$before" ]'

$T act "Show menu bar icon" >/dev/null; sleep 1.5
check "icon toggle hides status item" '! $T bar | grep -q com.user.enclosure-bar'
$T act "Show menu bar icon" >/dev/null; sleep 1.5
check "icon toggle shows status item" '$T bar | grep -q com.user.enclosure-bar'

$T act Done >/dev/null; sleep 1.5
check "Done closes settings" '! $T tree >/dev/null 2>&1'
check "app keeps running" 'pgrep -f /Applications/EnclosureBar.app >/dev/null'
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
