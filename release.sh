#!/bin/sh
# Builds a notarized release zip and, with --publish, a GitHub release.
#
#   ./release.sh 1.0.0            # build, sign, notarize, staple, zip into dist/
#   ./release.sh 1.0.0 --publish  # same, then create the GitHub release v1.0.0
#
# One-time setup:
#   SIGN_IDENTITY  your "Developer ID Application: …" identity (default: the one
#                  the previous build was signed with)
#   xcrun notarytool store-credentials enclosure-bar \
#       --apple-id <you@example.com> --team-id <TEAMID> --password <app-specific password>
#   (or set NOTARY_PROFILE to an existing notarytool profile name)
set -eu
cd "$(dirname "$0")"

version=${1:?usage: ./release.sh <version> [--publish]}
publish=${2:-}
profile=${NOTARY_PROFILE:-enclosure-bar}
bundle=EnclosureBar.app
zip="dist/EnclosureBar-$version.zip"

if [ -n "$(git status --porcelain)" ]; then
    echo "Commit or stash your changes first." >&2
    exit 1
fi

plist="$bundle/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD)" "$plist"

RELEASE=1 ./build.sh
mkdir -p dist
rm -f "$zip"

# Notarize a zip of the app, staple the ticket to the app, then zip the stapled app.
ditto -c -k --keepParent "$bundle" "$zip"
xcrun notarytool submit "$zip" --keychain-profile "$profile" --wait
xcrun stapler staple "$bundle"
rm "$zip"
ditto -c -k --keepParent "$bundle" "$zip"
spctl --assess --type execute --verbose "$bundle"
echo "Built $zip"

if [ "$publish" = "--publish" ]; then
    git commit -q -m "Release $version" "$plist"
    git tag "v$version"
    git push origin HEAD "v$version"
    gh release create "v$version" "$zip" --title "Enclosure Bar $version" --generate-notes
fi
