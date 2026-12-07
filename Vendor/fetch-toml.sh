#!/bin/sh
set -eu
cd "$(dirname "$0")"
version=3.4.0
sha256=6b5172ad4dd6519aec67b919181fa7a38a2234131e5b2afa232dfe444819783e
mkdir -p toml
header="toml/toml-$version.hpp"
[ -f "$header" ] && exit 0
tmp=$(mktemp "$header.XXXXXX")
trap 'rm -f "$tmp"' EXIT
curl -fsSL "https://raw.githubusercontent.com/marzer/tomlplusplus/v$version/toml.hpp" -o "$tmp"
echo "$sha256  $tmp" | shasum -a 256 -c - >/dev/null
mv "$tmp" "$header"
