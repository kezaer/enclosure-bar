#!/bin/sh
# Compiles the app sources (without the app's entry point) with the unit tests and runs them.
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
# Tests must never leave settings files behind (an account with tens of
# thousands of them stops saving settings): fail if the folder grows.
prefs_before=$(ls ~/Library/Preferences | wc -l)
export MACOSX_DEPLOYMENT_TARGET=27.0
xcrun clang -fobjc-arc -c Sources/System/Visibility.m -o "$out/visibility.o"
Vendor/fetch-sparkle.sh >/dev/null
swiftc -swift-version 5 -import-objc-header Sources/System/Visibility.h \
    -F Vendor/Sparkle -framework Sparkle -Xlinker -rpath -Xlinker "$PWD/Vendor/Sparkle" \
    $(find Sources -name '*.swift' ! -path 'Sources/App/main.swift' | sort) Tests/Unit/main.swift \
    "$out/visibility.o" -o "$out/unit-tests"
"$out/unit-tests"
prefs_after=$(ls ~/Library/Preferences | wc -l)
if [ "$prefs_after" -gt "$prefs_before" ]; then
    echo "FAIL: the tests added $((prefs_after - prefs_before)) file(s) to ~/Library/Preferences" >&2
    exit 1
fi
