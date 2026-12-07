#!/bin/bash
# Package dist/Smersh.app + a short install guide as a GitHub Release asset.
# Usage: scripts/package-release.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/Smersh.app"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
ZIP="$ROOT/dist/Smersh-$VERSION.zip"
STAGE="$ROOT/build/release/Smersh-$VERSION"

if [ ! -d "$APP" ]; then
    echo "release: $APP not found; run make first" >&2
    exit 1
fi

rm -rf "$STAGE"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Smersh.app"
cp "$ROOT/INSTALL.txt" "$STAGE/INSTALL.txt"
cp "$ROOT/RELEASE_NOTES.md" "$STAGE/RELEASE_NOTES.md"

rm -f "$ZIP" "$ZIP.sha256"
echo "release: packing $APP"
ditto -c -k --sequesterRsrc --keepParent "$STAGE" "$ZIP"
(cd "$ROOT/dist" && shasum -a 256 "$(basename "$ZIP")") > "$ZIP.sha256"

echo "release: $ZIP ($(du -h "$ZIP" | cut -f1))"
echo "release: checksum in $ZIP.sha256"
