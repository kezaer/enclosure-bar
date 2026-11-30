#!/bin/sh
# Builds EnclosureBar.app in the project directory.
set -eu
cd "$(dirname "$0")"

bundle=EnclosureBar.app
mkdir -p "$bundle/Contents/MacOS"
export MACOSX_DEPLOYMENT_TARGET=27.0
Vendor/fetch-sparkle.sh

# Reuse the previous signing identity so rebuilds keep the macOS permission grants.
previous=$(codesign -dv --verbose=2 "$bundle" 2>&1 | sed -n 's/^Authority=//p' | head -1)
identity=${SIGN_IDENTITY:-${previous:--}}

obj=$(mktemp -d)
trap 'rm -rf "$obj"' EXIT

xcrun clang -fobjc-arc -O2 -c Sources/System/Visibility.m -o "$obj/visibility.o"
swiftc -swift-version 5 -O \
    -import-objc-header Sources/System/Visibility.h \
    -F Vendor/Sparkle -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    $(find Sources -name '*.swift' | sort) "$obj/visibility.o" \
    -o "$bundle/Contents/MacOS/enclosure-bar"

# Embed Sparkle. The app is not sandboxed, so Sparkle's XPC services are not needed.
rm -rf "$bundle/Contents/Frameworks"
mkdir -p "$bundle/Contents/Frameworks"
ditto Vendor/Sparkle/Sparkle.framework "$bundle/Contents/Frameworks/Sparkle.framework"
rm -rf "$bundle/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" \
       "$bundle/Contents/Frameworks/Sparkle.framework/XPCServices"

# Sparkle's MIT license must ship with the app.
mkdir -p "$bundle/Contents/Resources"
cp Vendor/Sparkle/LICENSE "$bundle/Contents/Resources/Sparkle-LICENSE.txt"

# App icon: every size macOS asks for, from the 1024 px master.
iconset="$obj/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    sips -z $size $size Assets/AppIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) Assets/AppIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$bundle/Contents/Resources/AppIcon.icns"

# Hardened runtime is required for notarization. Release builds also need a
# secure timestamp, which contacts Apple's timestamp server. Sign inside out.
if [ "${RELEASE:-}" = 1 ]; then timestamp=--timestamp; else timestamp=--timestamp=none; fi
sign() { codesign --force --options runtime --sign "$identity" $timestamp "$@"; }
sparkle="$bundle/Contents/Frameworks/Sparkle.framework/Versions/B"
sign "$sparkle/Autoupdate"
sign "$sparkle/Updater.app"
sign "$bundle/Contents/Frameworks/Sparkle.framework"
sign "$bundle"
codesign --verify --strict --deep "$bundle"
echo "Built $bundle"
