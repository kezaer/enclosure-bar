#!/bin/sh
# Compiles the app sources (without the app's entry point) with the unit tests and runs them.
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
export MACOSX_DEPLOYMENT_TARGET=27.0
xcrun clang -fobjc-arc -c Sources/System/Visibility.m -o "$out/visibility.o"
Vendor/fetch-sparkle.sh >/dev/null
swiftc -swift-version 5 -import-objc-header Sources/System/Visibility.h \
    -F Vendor/Sparkle -framework Sparkle -Xlinker -rpath -Xlinker "$PWD/Vendor/Sparkle" \
    $(find Sources -name '*.swift' ! -path 'Sources/App/main.swift' | sort) Tests/Unit/main.swift \
    "$out/visibility.o" -o "$out/unit-tests"
"$out/unit-tests"
