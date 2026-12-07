#!/bin/bash
# Remove the app and its LaunchAgent. Config and logs are kept; PURGE=1 removes
# them too. The install location can be overridden with SMERSH_INSTALL_DIR.
set -euo pipefail

DEST_DIR="${SMERSH_INSTALL_DIR:-/Applications}"
DEST="$DEST_DIR/Smersh.app"
PLIST="$HOME/Library/LaunchAgents/com.smersh.app.plist"
UID_NUM="$(id -u)"

if [ -f "$PLIST" ]; then
    launchctl bootout "gui/$UID_NUM" "$PLIST" >/dev/null 2>&1 || true
    rm -f "$PLIST"
    echo "uninstall: removed $PLIST"
fi

pkill -x Smersh >/dev/null 2>&1 || true
pkill -x smersh-daemon >/dev/null 2>&1 || true
pkill -x smersh-rec >/dev/null 2>&1 || true
pkill -x smersh-pb >/dev/null 2>&1 || true

if [ -d "$DEST" ]; then
    if [ -w "$DEST_DIR" ]; then
        rm -rf "$DEST"
        echo "uninstall: removed $DEST"
    else
        echo "uninstall: cannot remove $DEST without admin rights" >&2
    fi
fi

if [ "${PURGE:-0}" = "1" ]; then
    rm -rf "$HOME/.config/smersh" "$HOME/.local/state/smersh"
    echo "uninstall: purged config and logs"
fi

echo "uninstall: done"
