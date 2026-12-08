#!/bin/bash
# Packages a built LLM-Director.app into a DMG and a ZIP with checksums.
# Usage: scripts/package.sh <path/to/LLM-Director.app> <version> <output-dir>
set -euo pipefail
app="$1"; version="$2"; out="$3"
mkdir -p "$out"
name="LLM-Director-$version"

ditto -c -k --keepParent "$app" "$out/$name.zip"

staging=$(mktemp -d)
cp -R "$app" "$staging/"
ln -s /Applications "$staging/Applications"
hdiutil create -volname "LLM Director" -srcfolder "$staging" -ov -format UDZO "$out/$name.dmg"
rm -rf "$staging"

(cd "$out" && shasum -a 256 "$name.dmg" "$name.zip" > SHA256SUMS.txt)
ls -lh "$out"
