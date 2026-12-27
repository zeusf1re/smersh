#!/bin/bash
# Automated part of the SPEC.md checklist. Run: make check
# Exit status is non-zero if any hard check fails.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/Smersh.app"
GUI="$APP/Contents/MacOS/Smersh"
DAEMON="$APP/Contents/Helpers/smersh-daemon"
WHISPER="$APP/Contents/Helpers/whisper-cli"
LLAMA="$APP/Contents/Helpers/llama-completion"
MODEL="$APP/Contents/Resources/models/ggml-large-v3-turbo-q5_0.bin"
IDLE_WAIT="${IDLE_WAIT:-30}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/smersh-check.XXXXXX")"
GUI_PID=""
DAEMON_PID=""

FAIL=0
ok()   { printf '  \033[32mok\033[0m   %s\n' "$*"; }
warn() { printf '  \033[33mwarn\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$*"; FAIL=1; }

cleanup() {
    if [ -n "$GUI_PID" ] && kill -0 "$GUI_PID" 2>/dev/null; then
        kill "$GUI_PID" 2>/dev/null || true
    fi
    if [ -n "$DAEMON_PID" ] && kill -0 "$DAEMON_PID" 2>/dev/null; then
        kill "$DAEMON_PID" 2>/dev/null || true
    fi
    pkill -f "^${GUI}( |$)" >/dev/null 2>&1 || true
    pkill -f "^${DAEMON}( |$)" >/dev/null 2>&1 || true
    # Also stop another installed copy, otherwise it owns the daemon and
    # status file and the idle measurements below test the wrong instance.
    pkill -f '/Smersh\.app/Contents/' >/dev/null 2>&1 || true
    rm -rf "$TMP"
}
trap cleanup EXIT

find_pid() {
    pgrep -f "^${1}( |$)" | head -1
}

wait_for_pid() {
    local bin="$1" n=0 pid=""
    while [ "$n" -lt 60 ]; do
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

wait_for_other_smersh_exit() {
    local n=0
    while pgrep -f '/Smersh\.app/Contents/' >/dev/null 2>&1 && [ "$n" -lt 40 ]; do
        sleep 0.25
        n=$((n + 1))
    done
}

echo "== bundle =="
if [ -d "$APP" ]; then ok "$APP"; else bad "missing $APP"; exit 1; fi
for f in "Contents/Info.plist" "Contents/MacOS/Smersh" \
         "Contents/Helpers/smersh-daemon" "Contents/Helpers/smersh-rec" \
         "Contents/Helpers/smersh-pb" "Contents/Helpers/smersh-cli" \
         "Contents/Helpers/smersh-llm" \
         "Contents/Helpers/whisper-cli" \
         "Contents/Helpers/llama-completion" \
         "Contents/Resources/AppIcon.icns" \
         "Contents/Resources/licenses/llama.cpp-LICENSE.txt" \
         "Contents/Resources/models/ggml-large-v3-turbo-q5_0.bin"; do
    if [ -f "$APP/$f" ]; then ok "$f"; else bad "missing $f"; fi
done
for lib in libwhisper.1.dylib libggml.0.dylib libggml-base.0.dylib libomp.dylib; do
    if [ -f "$APP/Contents/Frameworks/$lib" ]; then ok "Frameworks/$lib"; else bad "missing $lib"; fi
done
for lib in libggml-base.1.dylib libggml-blas.1.dylib libggml-cpu.1.dylib \
           libggml-metal.1.dylib libggml-rpc.1.dylib libggml.1.dylib \
           libllama-common.1.dylib libllama-completion-impl.dylib libllama.1.dylib; do
    if [ -f "$APP/Contents/Frameworks/$lib" ]; then ok "Frameworks/$lib"; else bad "missing $lib"; fi
done
for backend in libggml-metal.so libggml-blas.so libggml-cpu-apple_m4.so; do
    if [ -f "$APP/Contents/Helpers/$backend" ]; then ok "Helpers/$backend"; else bad "missing $backend"; fi
done

echo "== localization =="
dups="$(grep -oE '^[[:space:]]*"[^"]+":' "$ROOT/src/gui/L10n.swift" | sed -E 's/^[[:space:]]*//' | LC_ALL=C sort | LC_ALL=C uniq -d)"
if [ -z "$dups" ]; then
    ok "no duplicate localization keys"
else
    bad "duplicate localization keys: $dups"
fi

echo "== plist =="
if plutil -lint "$APP/Contents/Info.plist" >/dev/null 2>&1; then ok "Info.plist is valid"; else bad "Info.plist invalid"; fi
if [ "$(plutil -extract LSUIElement raw "$APP/Contents/Info.plist" 2>/dev/null)" = "true" ]; then
    ok "LSUIElement=true"
else
    bad "LSUIElement is not true"
fi
if [ "$(plutil -extract CFBundleExecutable raw "$APP/Contents/Info.plist" 2>/dev/null)" = "Smersh" ]; then
    ok "CFBundleExecutable=Smersh"
else
    bad "CFBundleExecutable is not Smersh"
fi
if [ "$(plutil -extract CFBundleIconFile raw "$APP/Contents/Info.plist" 2>/dev/null)" = "AppIcon" ]; then
    ok "CFBundleIconFile=AppIcon"
else
    bad "CFBundleIconFile is not AppIcon"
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
for bin in "$GUI" "$DAEMON" "$APP/Contents/Helpers/smersh-rec" \
           "$APP/Contents/Helpers/smersh-pb" "$APP/Contents/Helpers/smersh-cli" \
           "$APP/Contents/Helpers/smersh-llm" \
           "$WHISPER" "$LLAMA" "$APP/Contents/Helpers/"*.so \
           "$APP/Contents/Frameworks/"*.dylib; do
    if otool -L "$bin" 2>/dev/null | grep -Eq '(/opt/homebrew/|/usr/local/)'; then
        bad "absolute path in $bin"
        abs_bad=1
    fi
done
[ "$abs_bad" -eq 0 ] && ok "all Mach-O dependencies are bundle-relative"

echo "== icon =="
icon_bytes=$(stat -f%z "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null || echo 0)
if [ "$icon_bytes" -gt 10000 ]; then
    ok "AppIcon.icns present ($(du -h "$APP/Contents/Resources/AppIcon.icns" | cut -f1))"
else
    bad "AppIcon.icns missing or too small"
fi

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

llama_version_out="$("$LLAMA" --version 2>&1 || true)"
if printf '%s' "$llama_version_out" | grep -Fq 'build 13578' && \
   printf '%s' "$llama_version_out" | grep -Fq '58b4833a3'; then
    ok "bundled llama-completion pinned build 13578 / commit 58b4833a3"
else
    bad "unexpected bundled llama-completion version: $llama_version_out"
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
if "$TMP/copy/Smersh.app/Contents/Helpers/llama-completion" --version >/dev/null 2>&1; then
    ok "bundled llama-completion works from a copied app"
else
    bad "bundled llama-completion fails from a copied app"
fi
if [ -x "$TMP/copy/Smersh.app/Contents/MacOS/Smersh" ] && \
   [ -x "$TMP/copy/Smersh.app/Contents/Helpers/smersh-daemon" ]; then
    ok "GUI and daemon present in copied app"
else
    bad "GUI or daemon missing in copied app"
fi

echo "== post-processing =="
if bash "$ROOT/scripts/test-postprocess.sh"; then
    ok "post-processing tests passed"
else
    bad "post-processing tests failed"
fi

echo "== llm model manager =="
if bash "$ROOT/scripts/test-model-manager.sh"; then
    ok "model manager tests passed"
else
    bad "model manager tests failed"
fi

echo "== text rewrite =="
if bash "$ROOT/scripts/test-text-rewrite.sh"; then
    ok "text rewrite tests passed"
else
    bad "text rewrite tests failed"
fi

echo "== memory soak =="
# The memory soak itself refuses to run while another Smersh GUI/daemon/helper
# copy is alive, so stop any copies first (same isolation as the idle check)
# and wait (bounded, up to ~10 s) for them to disappear instead of a fixed sleep.
pkill -f '/Smersh\.app/Contents/' >/dev/null 2>&1 || true
wait_for_other_smersh_exit
if bash "$ROOT/scripts/test-memory.sh"; then
    ok "memory soak tests passed"
else
    bad "memory soak tests failed"
fi

echo "== idle process =="
pkill -f "^${GUI}( |$)" >/dev/null 2>&1 || true
pkill -f "^${DAEMON}( |$)" >/dev/null 2>&1 || true
pkill -f '/Smersh\.app/Contents/' >/dev/null 2>&1 || true
wait_for_other_smersh_exit
# Run the idle check in an isolated temporary HOME/config so it never touches
# the user's real config, log, status or history.
IDLE_HOME="$TMP/idle/home"
IDLE_TMP="$TMP/idle/tmp"
mkdir -p "$IDLE_HOME/.config/smersh" "$IDLE_TMP"
cat > "$IDLE_HOME/.config/smersh/config" <<'EOF'
update_check=0
net_enabled=0
post_enabled=0
history=0
sounds=0
EOF
STATUS="$IDLE_HOME/.local/state/smersh/status.json"
# Launch the built binary directly: `open` would resolve the bundle id to
# an installed copy in /Applications and test the wrong app.
env -i \
    PATH="$PATH" \
    HOME="$IDLE_HOME" \
    CFFIXED_USER_HOME="$IDLE_HOME" \
    TMPDIR="$IDLE_TMP" \
    USER="$(id -un)" \
    LOGNAME="$(id -un)" \
    LANG="${LANG:-en_US.UTF-8}" \
    "$GUI" --background >/dev/null 2>&1 &
GUI_JOB=$!
disown "$GUI_JOB" 2>/dev/null || true
if GUI_PID="$(wait_for_pid "$GUI")"; then
    ok "GUI started (pid $GUI_PID)"
    if DAEMON_PID="$(wait_for_pid "$DAEMON")"; then
        ok "engine started (pid $DAEMON_PID)"
        for _ in $(seq 1 40); do
            if [ -f "$STATUS" ] && grep -q "\"pid\":$DAEMON_PID" "$STATUS" 2>/dev/null; then
                break
            fi
            sleep 0.25
        done
        if [ -f "$STATUS" ] && grep -q '"state":"idle"' "$STATUS" 2>/dev/null; then
            ok "status file reports idle"
        else
            bad "status file does not report idle"
        fi

        printf '  ... waiting %s s for idle RSS\n' "$IDLE_WAIT"
        sleep "$IDLE_WAIT"

        if kill -0 "$DAEMON_PID" 2>/dev/null; then
            rss=$(ps -o rss= -p "$DAEMON_PID" | tr -d ' ')
            if [ -n "$rss" ] && [ "$rss" -le 10240 ]; then
                ok "engine idle RSS ${rss} KB (<= 10240 KB)"
            else
                bad "engine idle RSS ${rss:-?} KB (> 10240 KB)"
            fi
            gui_rss=$(ps -o rss= -p "$GUI_PID" 2>/dev/null | tr -d ' ')
            [ -n "$gui_rss" ] && ok "GUI RSS ${gui_rss} KB (not part of the 10 MB engine budget)"
            helpers=$(pgrep -f 'smersh-(rec|pb|llm)|whisper-cli|llama-completion' | wc -l | tr -d ' ')
            if [ "$helpers" = "0" ]; then ok "no recording/paste/post/whisper/llama helpers while idle"; else bad "$helpers helper(s) resident while idle"; fi
        else
            bad "engine exited during idle measurement"
        fi
    else
        bad "engine did not start"
    fi
else
    bad "GUI did not start"
fi

echo
if [ "$FAIL" -eq 0 ]; then
    echo "CHECK RESULT: PASS"
else
    echo "CHECK RESULT: FAIL"
fi
exit "$FAIL"
