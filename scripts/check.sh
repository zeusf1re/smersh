#!/bin/bash
# Automated part of the SPEC.md checklist. Run: make check
# Exit status is non-zero if any hard check fails.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/Smersh.app"
BIN="$APP/Contents/MacOS/smersh"
WHISPER="$APP/Contents/Helpers/whisper-cli"
MODEL="$APP/Contents/Resources/models/ggml-large-v3-turbo-q5_0.bin"
IDLE_WAIT="${IDLE_WAIT:-30}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/smersh-check.XXXXXX")"
PID=""

FAIL=0
ok()   { printf '  \033[32mok\033[0m   %s\n' "$*"; }
warn() { printf '  \033[33mwarn\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$*"; FAIL=1; }

cleanup() {
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
        kill "$PID" 2>/dev/null || true
        wait "$PID" 2>/dev/null || true
    fi
    rm -rf "$TMP"
}
trap cleanup EXIT

find_pid() {
    pgrep -f "^${1}$" | head -1
}

wait_for_pid() {
    local bin="$1" n=0 pid=""
    while [ "$n" -lt 40 ]; do
        pid="$(find_pid "$bin")"
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            echo "$pid"
            return 0
        fi
        sleep 0.25
        n=$((n + 1))
    done
    return 1
}

echo "== bundle =="
if [ -d "$APP" ]; then ok "$APP"; else bad "missing $APP"; exit 1; fi
for f in "Contents/Info.plist" "Contents/MacOS/smersh" "Contents/Helpers/smersh-rec" \
         "Contents/Helpers/smersh-hotkey" "Contents/Helpers/smersh-pb" \
         "Contents/Helpers/whisper-cli" \
         "Contents/Resources/models/ggml-large-v3-turbo-q5_0.bin"; do
    if [ -f "$APP/$f" ]; then ok "$f"; else bad "missing $f"; fi
done
for lib in libwhisper.1.dylib libggml.0.dylib libggml-base.0.dylib libomp.dylib; do
    if [ -f "$APP/Contents/Frameworks/$lib" ]; then ok "Frameworks/$lib"; else bad "missing $lib"; fi
done

echo "== plist =="
if plutil -lint "$APP/Contents/Info.plist" >/dev/null 2>&1; then ok "Info.plist is valid"; else bad "Info.plist invalid"; fi
if [ "$(plutil -extract LSUIElement raw "$APP/Contents/Info.plist" 2>/dev/null)" = "true" ]; then
    ok "LSUIElement=true"
else
    bad "LSUIElement is not true"
fi
if [ -n "$(plutil -extract NSMicrophoneUsageDescription raw "$APP/Contents/Info.plist" 2>/dev/null)" ]; then
    ok "NSMicrophoneUsageDescription present"
else
    bad "NSMicrophoneUsageDescription missing"
fi

echo "== signature =="
if codesign --verify --deep --strict "$APP" >/dev/null 2>&1; then
    ok "codesign --verify --deep --strict"
else
    bad "signature verification failed"
fi
if codesign -dv "$APP" 2>&1 | grep -q 'Signature=adhoc'; then
    ok "ad-hoc signature"
else
    bad "not ad-hoc signed"
fi

echo "== no absolute Homebrew paths =="
abs_bad=0
for bin in "$APP/Contents/MacOS/smersh" "$APP/Contents/Helpers/smersh-rec" \
           "$APP/Contents/Helpers/smersh-hotkey" \
           "$APP/Contents/Helpers/smersh-pb" "$WHISPER" "$APP/Contents/Frameworks/"*.dylib; do
    if otool -L "$bin" 2>/dev/null | grep -Eq '(/opt/homebrew/|/usr/local/)'; then
        bad "absolute path in $bin"
        abs_bad=1
    fi
done
[ "$abs_bad" -eq 0 ] && ok "all Mach-O dependencies are bundle-relative"

echo "== model =="
model_bytes=$(stat -f%z "$MODEL" 2>/dev/null || echo 0)
if [ "$model_bytes" -gt 100000000 ]; then
    ok "model present ($(du -h "$MODEL" | cut -f1))"
else
    bad "model missing or too small"
fi

echo "== whisper-cli =="
if "$WHISPER" --version >/dev/null 2>&1; then
    ok "bundled whisper-cli starts"
else
    bad "bundled whisper-cli does not start"
fi
if command -v say >/dev/null 2>&1 && say -v '?' 2>/dev/null | grep -q '^Milena '; then
    say -v Milena -o "$TMP/speech.aiff" "проверка распознавания речи" 2>/dev/null
    afconvert -f WAVE -d LEI16@16000 -c 1 "$TMP/speech.aiff" "$TMP/speech.wav" >/dev/null 2>&1
    if out="$("$WHISPER" -m "$MODEL" -f "$TMP/speech.wav" -l ru -nt -np -sns 2>/dev/null)" \
        && [ -n "$out" ]; then
        ok "recognition smoke test: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-60)"
    else
        bad "recognition smoke test failed"
    fi
else
    warn "no Russian say voice (Milena); skipping recognition smoke test"
fi

echo "== relocated copy =="
mkdir -p "$TMP/copy"
ditto "$APP" "$TMP/copy/Smersh.app" 2>/dev/null
if "$TMP/copy/Smersh.app/Contents/Helpers/whisper-cli" --version >/dev/null 2>&1; then
    ok "bundled whisper-cli works from a copied app"
else
    bad "bundled whisper-cli fails from a copied app"
fi

echo "== idle process =="
pkill -f "^${BIN}$" >/dev/null 2>&1 || true
pkill -f "^${APP}/Contents/Helpers/smersh-hotkey$" >/dev/null 2>&1 || true
sleep 0.5
open -n --env SMERSH_NO_AX_PROMPT=1 "$APP" 2>/dev/null
if PID="$(wait_for_pid "$BIN")"; then
    ok "app started (pid $PID)"
    printf '  ... waiting %s s for idle RSS\n' "$IDLE_WAIT"
    sleep "$IDLE_WAIT"
    if kill -0 "$PID" 2>/dev/null; then
        rss=$(ps -o rss= -p "$PID" | tr -d ' ')
        if [ -n "$rss" ] && [ "$rss" -le 10240 ]; then
            ok "idle RSS ${rss} KB (<= 10240 KB)"
        else
            bad "idle RSS ${rss:-?} KB (> 10240 KB)"
        fi
        hk=$(pgrep -f "^${APP}/Contents/Helpers/smersh-hotkey$" | wc -l | tr -d ' ')
        if [ "$hk" = "1" ]; then ok "hotkey helper running"; else bad "hotkey helper count: $hk"; fi
        helpers=$(pgrep -f 'smersh-(rec|pb)|whisper-cli' | wc -l | tr -d ' ')
        if [ "$helpers" = "0" ]; then ok "no recording/paste/whisper helpers while idle"; else bad "$helpers helper(s) resident while idle"; fi
    else
        bad "app exited during idle measurement"
    fi
    kill "$PID" 2>/dev/null || true
    wait "$PID" 2>/dev/null || true
    pkill -f "^${APP}/Contents/Helpers/smersh-hotkey$" >/dev/null 2>&1 || true
    PID=""
else
    bad "app did not start"
fi

echo
if [ "$FAIL" -eq 0 ]; then
    echo "CHECK RESULT: PASS"
else
    echo "CHECK RESULT: FAIL"
fi
exit "$FAIL"
