#!/bin/sh
# Points the Homebrew cask (kezaer/homebrew-tap) at a published release.
# release.sh runs it; run it again by hand if that step failed.
#
#   ./bump-cask.sh 1.0.8
set -eu
version=${1:?usage: ./bump-cask.sh <version>}
repo=kezaer/enclosure-bar
asset="EnclosureBar-$version.zip"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Hash the file users will download, not a local copy.
gh release download "v$version" --repo "$repo" --pattern "$asset" --dir "$work"
sum=$(shasum -a 256 "$work/$asset" | cut -d' ' -f1)

gh repo clone kezaer/homebrew-tap "$work/tap" -- -q
cask="$work/tap/Casks/enclosure-bar.rb"
sed -i '' -e "s/^  version \".*\"/  version \"$version\"/" \
          -e "s/^  sha256 \".*\"/  sha256 \"$sum\"/" "$cask"
grep -q "^  version \"$version\"$" "$cask" && grep -q "^  sha256 \"$sum\"$" "$cask" || {
    echo "The cask's version or sha256 line has an unexpected format; update $cask by hand." >&2
    exit 1
}
if git -C "$work/tap" diff --quiet; then
    echo "The cask already points at $version."
    exit 0
fi
git -C "$work/tap" commit -q -am "Update Enclosure Bar to $version"
git -C "$work/tap" push -q
echo "Homebrew cask now points at $version."
