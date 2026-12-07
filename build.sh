#!/bin/sh
set -eu
cd "$(dirname "$0")"

bundle=EnclosureBar.app
mkdir -p "$bundle/Contents/MacOS"
export MACOSX_DEPLOYMENT_TARGET=27.0
Vendor/fetch-sparkle.sh
Vendor/fetch-toml.sh

# Reuse the previous signing identity so rebuilds keep the macOS permission grants.
previous=$(codesign -dv --verbose=2 "$bundle" 2>&1 | sed -n 's/^Authority=//p' | head -1)
identity=${SIGN_IDENTITY:-${previous:--}}

obj=$(mktemp -d)
trap 'rm -rf "$obj"' EXIT

sources=$(find Sources -name '*.swift' | sort)
if [ "${RELEASE:-}" = 1 ]; then
    cache="$obj"
    flags="-O"
else
    # swiftc uses the output map and build record to compile only affected files.
    # A changed SDK, toolchain or bridging header gets fresh objects.
    key=$({ swiftc -version 2>&1; xcrun --show-sdk-path; xcrun --show-sdk-build-version
            cat Sources/System/Visibility.h Sources/Agents/AgentTOML.h Vendor/fetch-toml.sh Vendor/Sparkle/.version build.sh
            echo "$sources"; } | shasum | cut -d' ' -f1)
    cache=".build/dev/$key"
    mkdir -p "$cache"
    if [ ! -f "$cache/outputs.json" ]; then
        awk -v cache="$cache" '
            BEGIN { print "{" }
            { stem=$0; sub(/\.swift$/, "", stem); gsub("/", "_", stem)
              printf "\"%s\": {\"object\": \"%s/%s.o\", \"swift-dependencies\": \"%s/%s.swiftdeps\"},\n", $0, cache, stem, cache, stem }
            END { printf "\"\": {\"swift-dependencies\": \"%s/master.swiftdeps\"}}\n", cache }
        ' > "$obj/outputs.json" <<EOF
$sources
EOF
        mv "$obj/outputs.json" "$cache/outputs.json"
    fi
    flags="-Onone -incremental -enable-batch-mode -j4 -output-file-map $cache/outputs.json"
fi

if [ ! -f "$cache/visibility.o" ] || [ Sources/System/Visibility.m -nt "$cache/visibility.o" ]; then
    xcrun clang -fobjc-arc -O2 -c Sources/System/Visibility.m -o "$obj/visibility-new.o"
    mv "$obj/visibility-new.o" "$cache/visibility.o"
fi
if [ ! -f "$cache/toml.o" ] || [ Sources/Agents/AgentTOML.mm -nt "$cache/toml.o" ]; then
    xcrun clang++ -std=c++17 -fobjc-arc -O2 -c Sources/Agents/AgentTOML.mm -o "$obj/toml.o"
    mv "$obj/toml.o" "$cache/toml.o"
fi
swiftc -swift-version 5 $flags \
    -import-objc-header Sources/System/Visibility.h \
    -F Vendor/Sparkle -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    $sources "$cache/visibility.o" "$cache/toml.o" -lc++ -o "$cache/enclosure-bar"
cp "$cache/enclosure-bar" "$obj/unsigned-binary"
mv -f "$obj/unsigned-binary" "$bundle/Contents/MacOS/enclosure-bar"

# Sparkle's MIT license must ship with the app.
mkdir -p "$bundle/Contents/Resources"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$bundle/Contents/Info.plist")
mkdir -p "$bundle/Contents/Resources/enclosure-bar"
sed "s/@APP_VERSION@/$version/g" Resources/enclosure-bar/SKILL.md > "$bundle/Contents/Resources/enclosure-bar/SKILL.md"
sed -n '/^\/\/ MIT License$/,/^\/\/----/{ /^\/\/----/!s,^\/\/ *,,p; }' Vendor/toml/toml-3.4.0.hpp > "$bundle/Contents/Resources/toml-LICENSE.txt"
cp Vendor/Sparkle/LICENSE "$bundle/Contents/Resources/Sparkle-LICENSE.txt"

if [ ! -f "$cache/AppIcon.icns" ] || [ Assets/AppIcon.png -nt "$cache/AppIcon.icns" ]; then
    iconset="$obj/AppIcon.iconset"
    mkdir -p "$iconset"
    for size in 16 32 128 256 512; do
        sips -z $size $size Assets/AppIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
        sips -z $((size * 2)) $((size * 2)) Assets/AppIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$iconset" -o "$obj/rendered.icns"
    mv "$obj/rendered.icns" "$cache/AppIcon.icns"
fi
cp "$cache/AppIcon.icns" "$bundle/Contents/Resources/AppIcon.icns"

# Hardened runtime is required for notarization. Release builds also need a
# secure timestamp, which contacts Apple's timestamp server. Sign inside out.
if [ "${RELEASE:-}" = 1 ]; then timestamp=--timestamp; else timestamp=--timestamp=none; fi
sign() { codesign --force --options runtime --sign "$identity" $timestamp "$@"; }
# Sign the pinned framework once per development identity. Release builds
# always use a fresh temporary directory and timestamp every nested signature.
signKey=$(echo "$identity" | shasum | cut -d' ' -f1)
framework="$cache/$signKey/Sparkle.framework"
if [ ! -d "$framework" ]; then
    staged="$obj/Sparkle.framework"
    ditto Vendor/Sparkle/Sparkle.framework "$staged"
    rm -rf "$staged/Versions/B/XPCServices" "$staged/XPCServices"
    sign "$staged/Versions/B/Autoupdate"
    sign "$staged/Versions/B/Updater.app"
    sign "$staged"
    mkdir -p "$cache/$signKey"
    mv "$staged" "$framework"
fi
rm -rf "$bundle/Contents/Frameworks"
mkdir -p "$bundle/Contents/Frameworks"
ditto "$framework" "$bundle/Contents/Frameworks/Sparkle.framework"
sign "$bundle"
codesign --verify --strict --deep "$bundle"
echo "Built $bundle"
