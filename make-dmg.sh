#!/bin/sh
# Packs an app into a disk image whose window shows the app next to an
# Applications shortcut, so it installs by dragging one onto the other.
#
#   ./make-dmg.sh EnclosureBar.app dist/EnclosureBar.dmg
set -eu
app=${1:?usage: ./make-dmg.sh <app> <dmg>}
dmg=${2:?usage: ./make-dmg.sh <app> <dmg>}
name=$(basename "$app" .app)
volume="Enclosure Bar"

work=$(mktemp -d)
mount="$work/mount"
trap 'hdiutil detach -quiet "$mount" 2>/dev/null || true; rm -rf "$work"' EXIT

# A writable image first, so Finder can save the window layout into it.
mkdir "$work/stage"
ditto "$app" "$work/stage/$name.app"
ln -s /Applications "$work/stage/Applications"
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
    set bounds of w to {200, 200, 740, 540}
    set opts to icon view options of w
    set arrangement of opts to not arranged
    set icon size of opts to 128
    set text size of opts to 13
    set extension hidden of item "$name.app" of root to true
    set position of item "$name.app" of root to {140, 150}
    set position of item "Applications" of root to {400, 150}
    update root without registering applications
    delay 1
    close w
end tell
EOF
sync
hdiutil detach -quiet "$mount"

rm -f "$dmg"
hdiutil convert -quiet "$work/rw.dmg" -format ULFO -o "$dmg"
echo "Built $dmg"
