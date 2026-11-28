#!/bin/sh
set -eu
cd "$(dirname "$0")"
bundle=EnclosureBar.app
mkdir -p "$bundle/Contents/MacOS"
export MACOSX_DEPLOYMENT_TARGET=27.0
# Reuse the existing signing identity so ordinary rebuilds keep the macOS grants.
previous=$(codesign -dv --verbose=2 "$bundle" 2>&1 | sed -n 's/^Authority=//p' | head -1)
identity=${SIGN_IDENTITY:-${previous:--}}
obj=$(mktemp -d)
trap 'rm -f "$obj/visibility.o"; rmdir "$obj"' EXIT
xcrun clang -fobjc-arc -O2 -c Sources/Visibility.m -o "$obj/visibility.o"
swiftc -swift-version 5 -O -import-objc-header Sources/Visibility.h Sources/*.swift "$obj/visibility.o" -o "$bundle/Contents/MacOS/enclosure-bar"
codesign --force --sign "$identity" --timestamp=none "$bundle"
codesign --verify --strict "$bundle"
