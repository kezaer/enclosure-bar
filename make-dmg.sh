#!/bin/sh
set -eu
app=${1:?usage: ./make-dmg.sh <app> <dmg>}
dmg=${2:?usage: ./make-dmg.sh <app> <dmg>}
name=$(basename "$app" .app)
volume="Enclosure Bar"

work=$(cd "$(mktemp -d)" && pwd -P)  # resolved, to match the paths mount lists
mount="$work/mount"
# Finder can hold the volume for a moment after closing its window.
detach() {
    mount | grep -q " on $mount " || return 0
    for _ in 1 2 3 4 5; do
        hdiutil detach -quiet "$mount" 2>/dev/null && return 0
        sleep 1
    done
    hdiutil detach -quiet -force "$mount"
}
trap 'detach && rm -rf "$work"' EXIT

# A writable image first, so Finder can save the window layout into it.
mkdir "$work/stage"
ditto "$app" "$work/stage/$name.app"
ln -s /Applications "$work/stage/Applications"
app_x=150; app_y=196; applications_x=460; applications_y=196
swiftc "$(dirname "$0")/Assets/render-dmg-background.swift" -o "$work/render-dmg" 2>/dev/null
"$work/render-dmg" "$work" $app_x $app_y $applications_x $applications_y
mkdir "$work/stage/.background"
tiffutil -cathidpicheck "$work/dmg-background.png" "$work/dmg-background@2x.png" \
    -out "$work/stage/.background/background.tiff" >/dev/null 2>&1
hdiutil create -quiet -fs APFS -volname "$volume" -srcfolder "$work/stage" -format UDRW "$work/rw.dmg"
mkdir "$mount"
hdiutil attach -quiet -noautoopen -mountpoint "$mount" "$work/rw.dmg"

osascript <<EOF
tell application "Finder"
    set root to (POSIX file "$mount" as alias)
    open root
    set w to container window of root
    set current view of w to icon view
    set toolbar visible of w to false
    set statusbar visible of w to false
    -- 640 × 400 of content below the title bar
    set bounds of w to {200, 120, 840, 548}
    set opts to icon view options of w
    set arrangement of opts to not arranged
    set icon size of opts to 128
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff" of root
    set position of item "$name.app" of root to {$app_x, $app_y}
    set position of item "Applications" of root to {$applications_x, $applications_y}
    update root without registering applications
    delay 1
    close w
end tell
EOF
# Finder metadata on the signed app (including a forced hidden extension)
# breaks strict signature verification even when the bundle contents match.
codesign --verify --deep --strict "$mount/$name.app"
sync
detach

rm -f "$dmg"
hdiutil convert -quiet "$work/rw.dmg" -format ULFO -o "$dmg"
echo "Built $dmg"
