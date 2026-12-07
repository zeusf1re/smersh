#!/bin/bash
# Register ~/Library/LaunchAgents/com.smersh.app.plist so Smersh starts at login.
# Uses `open -g -a` rather than the raw binary: TCC attributes microphone and
# accessibility access to the app bundle, not to launchd.
set -euo pipefail

APP="${1:-/Applications/Smersh.app}"
PLIST="$HOME/Library/LaunchAgents/com.smersh.app.plist"
UID_NUM="$(id -u)"

if [ ! -d "$APP" ]; then
    echo "launchagent: $APP not found" >&2
    exit 1
fi

escaped_app="$(printf '%s' "$APP" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g')"
mkdir -p "$HOME/Library/LaunchAgents"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.smersh.app</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/open</string>
        <string>-g</string>
        <string>-a</string>
        <string>$escaped_app</string>
        <string>--args</string>
        <string>--background</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>ProcessType</key>
    <string>Background</string>
</dict>
</plist>
EOF

echo "launchagent: wrote $PLIST"

if [ "${NO_LOAD:-0}" = "1" ]; then
    exit 0
fi

# Boot out an old definition first; ignore errors when it is not loaded yet.
launchctl bootout "gui/$UID_NUM" "$PLIST" >/dev/null 2>&1 || true
if ! launchctl bootstrap "gui/$UID_NUM" "$PLIST" >/dev/null 2>&1; then
    launchctl load -w "$PLIST" >/dev/null 2>&1 || true
fi
echo "launchagent: loaded for gui/$UID_NUM"
