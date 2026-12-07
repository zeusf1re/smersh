#!/bin/bash
# Generate resources/AppIcon.icns from a 1024 px source rendered by AppKit.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ICONSET="$ROOT/build/AppIcon.iconset"
SOURCE="$ROOT/build/AppIcon-1024.png"

mkdir -p "$ROOT/build"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"

swift "$ROOT/scripts/make-icon.swift" "$SOURCE"

for spec in \
    "16 icon_16x16.png" \
    "32 icon_16x16@2x.png" \
    "32 icon_32x32.png" \
    "64 icon_32x32@2x.png" \
    "128 icon_128x128.png" \
    "256 icon_128x128@2x.png" \
    "256 icon_256x256.png" \
    "512 icon_256x256@2x.png" \
    "512 icon_512x512.png" \
    "1024 icon_512x512@2x.png"; do
    set -- $spec
    px="$1"
    name="$2"
    cp "$SOURCE" "$ICONSET/$name"
    sips -z "$px" "$px" "$ICONSET/$name" >/dev/null
done

iconutil -c icns "$ICONSET" -o "$ROOT/resources/AppIcon.icns"
echo "make-icon: $ROOT/resources/AppIcon.icns"
