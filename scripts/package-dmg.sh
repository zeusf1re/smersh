#!/bin/bash
# Build a styled DMG: Smersh.app + Applications alias, Finder drag layout.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/Smersh.app"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
VOLUME="Smersh $VERSION"
DMG="$ROOT/dist/Smersh-$VERSION.dmg"
STAGE="$ROOT/build/dmg/Smersh-$VERSION"
RW="$ROOT/build/dmg/Smersh-$VERSION-rw.dmg"
MOUNT="/Volumes/$VOLUME"

if [ ! -d "$APP" ]; then
    echo "dmg: $APP not found; run make first" >&2
    exit 1
fi
if [ ! -f "$ROOT/resources/dmg-background.png" ]; then
    echo "dmg: resources/dmg-background.png missing" >&2
    exit 1
fi

rm -rf "$STAGE" "$RW" "$MOUNT" "$DMG" "$DMG.sha256"
mkdir -p "$STAGE/.background"

ditto "$APP" "$STAGE/Smersh.app"
ln -s /Applications "$STAGE/Applications"
cp "$ROOT/resources/dmg-background.png" "$STAGE/.background/background.png"

echo "dmg: creating writable image"
hdiutil create -volname "$VOLUME" -srcfolder "$STAGE" -ov -format UDRW -fs HFS+ "$RW" >/dev/null
hdiutil attach "$RW" -readwrite >/dev/null

# Volume icon.
cp "$ROOT/resources/AppIcon.icns" "$MOUNT/.VolumeIcon.icns"
SetFile -a C "$MOUNT" >/dev/null 2>&1 || true

echo "dmg: arranging Finder window"
set +e
osascript <<EOF
tell application "Finder"
    tell disk "$VOLUME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {400, 200, 1060, 648}
        set theViewOptions to the icon view options of container window
        set arrangement of theViewOptions to not arranged
        set icon size of theViewOptions to 128
        set text size of theViewOptions to 13
        set background picture of theViewOptions to file ".background:background.png"
        set position of item "Smersh.app" of container window to {180, 230}
        set position of item "Applications" of container window to {480, 230}
        update without registering applications
        delay 1
        close
    end tell
end tell
EOF
FINDER_STATUS=$?
set -e
if [ "$FINDER_STATUS" -ne 0 ]; then
    echo "dmg: WARNING: Finder layout failed (Automation permission?); basic DMG will still work" >&2
fi

sync
hdiutil detach "$MOUNT" >/dev/null 2>&1 || hdiutil detach "$MOUNT" -force >/dev/null 2>&1 || true

echo "dmg: compressing"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG" >/dev/null
rm -rf "$STAGE" "$RW" "$MOUNT"
(cd "$ROOT/dist" && shasum -a 256 "$(basename "$DMG")") > "$DMG.sha256"

echo "dmg: $DMG ($(du -h "$DMG" | cut -f1))"
echo "dmg: checksum in $DMG.sha256"
