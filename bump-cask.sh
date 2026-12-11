#!/bin/sh
set -eu
version=${1:?usage: ./bump-cask.sh <version>}
repo=kezaer/enclosure-bar
asset="EnclosureBar-$version.zip"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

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
binary='  binary "#{appdir}/EnclosureBar.app/Contents/MacOS/enclosure-bar"'
for stanza in "$binary, target: \"enclosurebar\"" "$binary"; do
    if ! grep -Fxq "$stanza" "$cask"; then
        grep -Fxq '  app "EnclosureBar.app"' "$cask" || { echo "Missing Enclosure Bar app stanza." >&2; exit 1; }
        sed -i '' '/^  app "EnclosureBar\.app"$/a\
'"$stanza"'
' "$cask"
    fi
done
if git -C "$work/tap" diff --quiet; then
    echo "The cask already points at $version."
    exit 0
fi
git -C "$work/tap" commit -q -am "Update Enclosure Bar to $version"
git -C "$work/tap" push -q
echo "Homebrew cask now points at $version."
