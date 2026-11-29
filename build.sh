#!/bin/sh
# Builds EnclosureBar.app in the project directory.
set -eu
cd "$(dirname "$0")"

bundle=EnclosureBar.app
mkdir -p "$bundle/Contents/MacOS"
export MACOSX_DEPLOYMENT_TARGET=27.0

# Reuse the previous signing identity so rebuilds keep the macOS permission grants.
previous=$(codesign -dv --verbose=2 "$bundle" 2>&1 | sed -n 's/^Authority=//p' | head -1)
identity=${SIGN_IDENTITY:-${previous:--}}

obj=$(mktemp -d)
trap 'rm -rf "$obj"' EXIT

xcrun clang -fobjc-arc -O2 -c Sources/System/Visibility.m -o "$obj/visibility.o"
swiftc -swift-version 5 -O \
    -import-objc-header Sources/System/Visibility.h \
    $(find Sources -name '*.swift' | sort) "$obj/visibility.o" \
    -o "$bundle/Contents/MacOS/enclosure-bar"

# Hardened runtime is required for notarization. Release builds also need a
# secure timestamp, which contacts Apple's timestamp server.
if [ "${RELEASE:-}" = 1 ]; then timestamp=--timestamp; else timestamp=--timestamp=none; fi
codesign --force --options runtime --sign "$identity" $timestamp "$bundle"
codesign --verify --strict "$bundle"
echo "Built $bundle"
