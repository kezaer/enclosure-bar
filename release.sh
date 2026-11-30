#!/bin/sh
# Builds a notarized release and its Sparkle update feed; with --publish, creates
# the GitHub release.
#
#   ./release.sh 1.0.0            # build, sign, notarize, staple, zip, dmg, appcast into dist/1.0.0
#   ./release.sh 1.0.0 --publish  # same, then tag v1.0.0, upload the dmg, zip and appcast.xml,
#                                 # and point the Homebrew cask (kezaer/homebrew-tap) at it
#
# One-time setup on the release machine:
#   - A "Developer ID Application" certificate (SIGN_IDENTITY, default: the identity
#     the previous build was signed with).
#   - Notarization credentials stored as a notarytool profile (NOTARY_PROFILE,
#     default "enclosure-bar"):
#       xcrun notarytool store-credentials enclosure-bar --apple-id "you@example.com" --team-id TEAMID
#   - The Sparkle signing key in the login keychain under the account "enclosure-bar"
#     (Vendor/Sparkle/bin/generate_keys --account enclosure-bar). Its public half is
#     SUPublicEDKey in Info.plist. Back it up: generate_keys --account enclosure-bar -x key.txt
set -eu
cd "$(dirname "$0")"

version=${1:?usage: ./release.sh <version> [--publish]}
publish=${2:-}
profile=${NOTARY_PROFILE:-enclosure-bar}
repo=kezaer/enclosure-bar
bundle=EnclosureBar.app
out="dist/$version"
zip="$out/EnclosureBar-$version.zip"
dmg="dist/EnclosureBar-$version.dmg"  # outside $out, so the update feed lists only the zip

if [ -n "$(git status --porcelain)" ]; then
    echo "Commit or stash your changes first." >&2
    exit 1
fi
grep -q "^## $version\$" CHANGELOG.md || { echo "Add a '## $version' section to CHANGELOG.md first." >&2; exit 1; }

plist="$bundle/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD)" "$plist"

RELEASE=1 ./build.sh
rm -rf "$out"
mkdir -p "$out"

# Notarize a zip of the app, staple the ticket to the app, then zip the stapled app.
ditto -c -k --keepParent "$bundle" "$zip"
xcrun notarytool submit "$zip" --keychain-profile "$profile" --wait
xcrun stapler staple "$bundle"
rm "$zip"
ditto -c -k --keepParent "$bundle" "$zip"
spctl --assess --type execute --verbose "$bundle"

# Release notes for the update window: this version's CHANGELOG section.
awk -v v="## $version" '$0 == v {on = 1; next} /^## / {on = 0} on' CHANGELOG.md > "$out/EnclosureBar-$version.md"
Vendor/Sparkle/bin/generate_appcast --account enclosure-bar \
    --download-url-prefix "https://github.com/$repo/releases/download/v$version/" \
    --embed-release-notes "$out"

# Disk image for manual installs: drag the app onto the Applications shortcut.
# Signed, notarized and stapled itself, so Gatekeeper accepts it offline too.
./make-dmg.sh "$bundle" "$dmg"
identity=$(codesign -dv --verbose=2 "$bundle" 2>&1 | sed -n 's/^Authority=//p' | head -1)
codesign --force --sign "$identity" --timestamp "$dmg"
xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"
mv "$dmg" "$out/"
dmg="$out/$(basename "$dmg")"
echo "Built $zip, $dmg and $out/appcast.xml"

if [ "$publish" = "--publish" ]; then
    git commit -q -m "Release $version" "$plist"
    git tag "v$version"
    git push origin HEAD "v$version"
    gh release create "v$version" "$dmg" "$zip" "$out/appcast.xml" \
        --repo "$repo" --title "Enclosure Bar $version" --notes-file "$out/EnclosureBar-$version.md"

    # Homebrew: brew install --cask kezaer/tap/enclosure-bar
    tap=$(mktemp -d)
    gh repo clone kezaer/homebrew-tap "$tap" -- -q
    sum=$(shasum -a 256 "$zip" | cut -d' ' -f1)
    sed -i '' -e "s/^  version \".*\"/  version \"$version\"/" \
              -e "s/^  sha256 \".*\"/  sha256 \"$sum\"/" "$tap/Casks/enclosure-bar.rb"
    git -C "$tap" commit -q -am "Update Enclosure Bar to $version"
    git -C "$tap" push -q
    rm -rf "$tap"
fi
