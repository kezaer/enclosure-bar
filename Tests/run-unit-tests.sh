#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
# macOS stops saving settings for an account with tens of thousands of settings files.
ours='unit-tests|enclosure'
prefs_before=$(ls ~/Library/Preferences | grep -i -E "$ours" | sort)
export MACOSX_DEPLOYMENT_TARGET=27.0
xcrun clang -fobjc-arc -c Sources/System/Visibility.m -o "$out/visibility.o"
Vendor/fetch-sparkle.sh >/dev/null
swiftc -swift-version 5 -import-objc-header Sources/System/Visibility.h \
    -F Vendor/Sparkle -framework Sparkle -Xlinker -rpath -Xlinker "$PWD/Vendor/Sparkle" \
    $(find Sources -name '*.swift' ! -path 'Sources/App/main.swift' | sort) Tests/Unit/main.swift \
    "$out/visibility.o" -o "$out/unit-tests"
"$out/unit-tests"
prefs_after=$(ls ~/Library/Preferences | grep -i -E "$ours" | sort)
added=$(comm -13 <(echo "$prefs_before") <(echo "$prefs_after"))
if [ -n "$added" ]; then
    echo "FAIL: the tests left settings files behind: $added" >&2
    exit 1
fi
