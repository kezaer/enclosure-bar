#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
# macOS stops saving settings for an account with tens of thousands of settings files.
ours='unit-tests|enclosure'
prefs_before=$(ls ~/Library/Preferences | grep -i -E "$ours" | sort)
MACOSX_DEPLOYMENT_TARGET=$(plutil -extract LSMinimumSystemVersion raw EnclosureBar.app/Contents/Info.plist)
export MACOSX_DEPLOYMENT_TARGET
# swiftc otherwise defaults to the build host's macOS minor version.
target="$(uname -m)-apple-macosx$MACOSX_DEPLOYMENT_TARGET"
xcrun clang -target "$target" -fobjc-arc -c Sources/System/Visibility.m -o "$out/visibility.o"
Vendor/fetch-sparkle.sh >/dev/null
Vendor/fetch-toml.sh
xcrun clang++ -target "$target" -std=c++17 -fobjc-arc -c Sources/Agents/AgentTOML.mm -o "$out/toml.o"
swiftc -target "$target" -swift-version 5 -import-objc-header Sources/System/Visibility.h \
    -F Vendor/Sparkle -framework Sparkle -Xlinker -rpath -Xlinker "$PWD/Vendor/Sparkle" \
    $(find Sources -name '*.swift' ! -path 'Sources/App/main.swift' | sort) Tests/Unit/*.swift \
    "$out/visibility.o" "$out/toml.o" -lc++ -o "$out/unit-tests"
if [ "${EB_MENU_BAR_DRAG_PROBE:-}" = 1 ]; then
    "$out/unit-tests" --probe-menu-bar-drags
fi
if [ -n "${EB_LIVE_ICON_PROBE:-}" ]; then
    "$out/unit-tests" --probe-live-icons "$EB_LIVE_ICON_PROBE"
fi
mkdir "$out/home"
set -o pipefail
env HOME="$out/home" CFFIXED_USER_HOME="$out/home" "$out/unit-tests" | tee "$out/results"
if ! grep -qx 'All unit tests passed' "$out/results"; then
    echo "FAIL: the test process exited before completing the suite" >&2
    exit 1
fi
set +o pipefail
prefs_after=$(ls ~/Library/Preferences | grep -i -E "$ours" | sort)
added=$(comm -13 <(echo "$prefs_before") <(echo "$prefs_after"))
if [ -n "$added" ]; then
    echo "FAIL: the tests left settings files behind: $added" >&2
    exit 1
fi
