#!/bin/bash
# Install Smersh.app into /Applications (or $SMERSH_INSTALL_DIR) and optionally
# register a login LaunchAgent. The agent launches the .app through `open` so
# TCC keeps attributing microphone/accessibility permission to Smersh.app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/Smersh.app"
DEST_DIR="${SMERSH_INSTALL_DIR:-/Applications}"
DEST="$DEST_DIR/Smersh.app"

if [ ! -d "$APP" ]; then
    echo "install: $APP not found; run make first" >&2
    exit 1
fi

echo "install: $APP -> $DEST"
mkdir -p "$DEST_DIR"
if [ -w "$DEST_DIR" ]; then
    rm -rf "$DEST"
    ditto "$APP" "$DEST"
else
    echo "install: $DEST_DIR is not writable." >&2
    echo "        Re-run just the copy with: sudo ditto \"$APP\" \"$DEST\"" >&2
    echo "        Then run: scripts/install-launchagent.sh \"$DEST\"" >&2
    exit 1
fi

# A locally built app has no quarantine; make sure an AirDropped copy does not
# block after install either.
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

if [ "${NO_LAUNCH_AGENT:-0}" != "1" ]; then
    "$ROOT/scripts/install-launchagent.sh" "$DEST"
fi

echo "install: done"
if [ "${NO_START:-0}" != "1" ]; then
    open "$DEST"
fi
