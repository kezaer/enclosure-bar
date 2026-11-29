#!/bin/sh
# Downloads the pinned Sparkle release into Vendor/Sparkle (not committed).
set -eu
cd "$(dirname "$0")"
version=2.10.1
sha256=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
[ -f Sparkle/.version ] && [ "$(cat Sparkle/.version)" = "$version" ] && exit 0
archive=$(mktemp)
trap 'rm -f "$archive"' EXIT
curl -sSfL -o "$archive" "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz"
echo "$sha256  $archive" | shasum -a 256 -c - >/dev/null
rm -rf Sparkle && mkdir Sparkle
tar -xf "$archive" -C Sparkle Sparkle.framework bin LICENSE
echo "$version" > Sparkle/.version
echo "Fetched Sparkle $version"
