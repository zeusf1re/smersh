#!/bin/bash
# Memory regression tests: GUI Settings-window soak and daemon 40-cycle soak.
#
# Runs the app and daemon in isolated temporary HOME/CFFIXED_USER_HOME/TMPDIR
# with network, update checks, history, sounds and post-processing disabled.
# No microphone, Accessibility automation, network, or large model is needed
# for the GUI soak; the daemon soak uses stub recorder/whisper/paste helpers.
#
# Safety: this script never kills broadly. Before starting it aborts if
# another Smersh GUI/daemon/helper copy is running. Cleanup waits and then
# kills only the GUI PID and the daemon PID recorded in the isolated
# status.json (plus the directly launched soak daemon in the second phase),
# then removes its temporary directory.
#
# Defaults are the full measurement (30 s warmup + 120 s soak). The timing
# env vars are development overrides only; check.sh uses the defaults.
#
# The GUI soak requires the Settings window to actually open before warmup
# (test-only marker written by SMERSH_TEST_SETTINGS_OPENED_FILE). If
# SMERSH_MEMORY_APP is set explicitly (e.g. an older pre-fix binary for A/B
# comparison that lacks the marker hook), a missing marker is only a warning
# and the soak continues so the memory slope can still be measured; the
# default dist build fails when the marker is not created.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${SMERSH_MEMORY_APP:-$ROOT/dist/Smersh.app}"
GUI="$APP/Contents/MacOS/Smersh"
DAEMON="$APP/Contents/Helpers/smersh-daemon"
APP_OVERRIDE=0
if [ -n "${SMERSH_MEMORY_APP:-}" ]; then
    APP_OVERRIDE=1
fi

WARMUP_SECS="${SMERSH_MEMORY_WARMUP:-30}"
DURATION_SECS="${SMERSH_MEMORY_DURATION:-120}"
INTERVAL_SECS=10

MAX_FP_GROWTH_BYTES=$((4 * 1024 * 1024)) # 4 MiB
MAX_RSS_GROWTH_KB=$((4 * 1024))          # 4 MiB
MAX_FP_SLOPE_BPS=$((24 * 1024))          # 24 KiB/s

FAIL=0
TMP=""
GUI_PID=""
GUI_STATUS=""
GUI_APP=""
DAEMON_PID=""
DAEMON_STATUS=""
DAEMON_STUBS=""
DAEMON_REC_PIDFILE=""

ok()   { printf '  \033[32mok\033[0m   %s\n' "$*"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$*"; FAIL=1; }
warn() { printf '  \033[33mwarn\033[0m %s\n' "$*"; }

stop_pid() {
    local pid="$1" n=0
    [ -n "$pid" ] || return 0
    kill -0 "$pid" 2>/dev/null || return 0
    # Redirect the wait/poll group so bash does not print a job-termination
    # notice for the intentionally killed background GUI.
    {
        kill -TERM "$pid" 2>/dev/null || true
        while [ "$n" -lt 60 ] && kill -0 "$pid" 2>/dev/null; do
            sleep 0.05
            n=$((n + 1))
        done
        if kill -0 "$pid" 2>/dev/null; then
            kill -KILL "$pid" 2>/dev/null || true
        fi
        wait "$pid" 2>/dev/null || true
    } 2>/dev/null
}

stop_gui_and_daemon() {
    local pid="" cmd=""
    if [ -n "$GUI_PID" ]; then
        stop_pid "$GUI_PID"
        GUI_PID=""
    fi
    if [ -n "$GUI_STATUS" ] && [ -f "$GUI_STATUS" ] && [ -n "$GUI_APP" ]; then
        pid="$(sed -n 's/.*"pid":\([0-9][0-9]*\).*/\1/p' "$GUI_STATUS" 2>/dev/null | head -1)"
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            cmd="$(ps -o command= -p "$pid" 2>/dev/null || true)"
            case "$cmd" in
                *"$GUI_APP/Contents/Helpers/smersh-daemon"*)
                    stop_pid "$pid"
                    ;;
            esac
        fi
    fi
    GUI_STATUS=""
    GUI_APP=""
}

stop_soak_daemon() {
    local pid=""
    if [ -n "$DAEMON_PID" ]; then
        stop_pid "$DAEMON_PID"
        DAEMON_PID=""
    fi
    # If the daemon had to be SIGKILLed mid-cycle, its recorded stub recorder
    # could survive; only terminate that exact isolated stub PID if still alive.
    if [ -n "$DAEMON_REC_PIDFILE" ] && [ -f "$DAEMON_REC_PIDFILE" ] && [ -n "$DAEMON_STUBS" ]; then
        pid="$(tr -d '[:space:]' < "$DAEMON_REC_PIDFILE" 2>/dev/null || true)"
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            cmd="$(ps -o command= -p "$pid" 2>/dev/null || true)"
            case "$cmd" in
                *"$DAEMON_STUBS/rec.sh"*) stop_pid "$pid" ;;
            esac
        fi
    fi
    DAEMON_STATUS=""
    DAEMON_STUBS=""
    DAEMON_REC_PIDFILE=""
}

cleanup() {
    stop_gui_and_daemon
    stop_soak_daemon
    if [ -n "$TMP" ] && [ -d "$TMP" ]; then
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT

check_positive_int() {
    local name="$1" value="$2"
    case "$value" in
        ''|*[!0-9]*)
            echo "FAIL: $name must be a positive integer (got [$value])" >&2
            exit 1
            ;;
    esac
    if [ "$value" -le 0 ]; then
        echo "FAIL: $name must be positive (got [$value])" >&2
        exit 1
    fi
}

check_positive_int "SMERSH_MEMORY_WARMUP" "$WARMUP_SECS"
check_positive_int "SMERSH_MEMORY_DURATION" "$DURATION_SECS"
if [ $((DURATION_SECS / INTERVAL_SECS)) -lt 6 ]; then
    echo "FAIL: need at least 6 samples (duration/interval = $((DURATION_SECS / INTERVAL_SECS)))" >&2
    exit 1
fi

# Resolve footprint and require it; missing tooling is a hard failure.
FOOTPRINT="$(command -v footprint 2>/dev/null || true)"
if [ -z "$FOOTPRINT" ] && [ -x /usr/bin/footprint ]; then
    FOOTPRINT=/usr/bin/footprint
fi
if [ -z "$FOOTPRINT" ] || [ ! -x "$FOOTPRINT" ]; then
    echo "FAIL/BLOCKED: /usr/bin/footprint not available; cannot measure physical footprint" >&2
    exit 1
fi

if [ ! -x "$GUI" ]; then
    echo "FAIL/BLOCKED: missing GUI executable $GUI (run make app first)" >&2
    exit 1
fi
if [ ! -x "$DAEMON" ]; then
    echo "FAIL/BLOCKED: missing daemon executable $DAEMON (run make app first)" >&2
    exit 1
fi

# Standalone safety: do not interact with a user's running Smersh or daemon.
existing="$(pgrep -f '/Contents/MacOS/Smersh($| )|/Contents/Helpers/smersh-(daemon|rec|pb|llm)($| )|/Contents/Helpers/(whisper-cli|llama-completion)($| )' 2>/dev/null || true)"
if [ -n "$existing" ]; then
    echo "BLOCKED: another Smersh GUI/daemon/helper copy is already running; close it before running this test:" >&2
    ps -o pid=,command= -p $(printf '%s ' $existing) 2>/dev/null >&2 || true
    exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/smersh-memtest.XXXXXX")" || {
    echo "FAIL/BLOCKED: cannot create temporary directory" >&2
    exit 1
}

read_rss_kb() {
    local pid="$1" value
    value="$(ps -o rss= -p "$pid" 2>/dev/null | tr -d '[:space:]')"
    case "$value" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$value" -gt 0 ] || return 1
    printf '%s\n' "$value"
}

read_footprint_bytes() {
    local pid="$1" out value
    out="$("$FOOTPRINT" -f bytes -p "$pid" 2>/dev/null)" || return 1
    value="$(printf '%s\n' "$out" | awk '/^[[:space:]]*phys_footprint:/ { print $2; exit }')"
    case "$value" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$value" -gt 0 ] || return 1
    printf '%s\n' "$value"
}

# Prints: fp_first fp_last fp_delta rss_first rss_last rss_delta slope_bps
compute_stats() {
    local samples="$1" n
    n="$(wc -l < "$samples" | tr -d ' ')"
    if [ "$n" -lt 6 ]; then
        return 1
    fi
    awk '
        function med3(a, b, c, t) {
            if (a > b) { t = a; a = b; b = t }
            if (b > c) { t = b; b = c; c = t }
            if (a > b) { t = a; a = b; b = t }
            return b
        }
        { n++; t[n] = $1; r[n] = $2; f[n] = $3 }
        END {
            fp1 = med3(f[1], f[2], f[3])
            fp2 = med3(f[n - 2], f[n - 1], f[n])
            rss1 = med3(r[1], r[2], r[3])
            rss2 = med3(r[n - 2], r[n - 1], r[n])
            sx = 0; sy = 0; sxx = 0; sxy = 0
            for (i = 1; i <= n; i++) {
                sx += t[i]; sy += f[i]
                sxx += t[i] * t[i]; sxy += t[i] * f[i]
            }
            denom = n * sxx - sx * sx
            slope = (denom == 0) ? 0 : (n * sxy - sx * sy) / denom
            printf "%.0f %.0f %.0f %.0f %.0f %.0f %.3f\n", \
                fp1, fp2, fp2 - fp1, rss1, rss2, rss2 - rss1, slope
        }
    ' "$samples"
}

print_samples() {
    local samples="$1" title="$2"
    printf '  %s\n' "$title"
    printf '  %-4s %-8s %-11s %-12s %s\n' "#" "t(s)" "RSS(MiB)" "Footprint(MiB)" "Footprint bytes"
    awk '{
        printf "  %-4d %-8d %-11.2f %-15.2f %d\n", NR, $1, $2 / 1024.0, $3 / 1048576.0, $3
    }' "$samples"
}

# ---------------------------------------------------------------------------
# 1. GUI Settings-window soak.
# ---------------------------------------------------------------------------
echo "== GUI settings-window memory soak =="
G="$TMP/gui"
mkdir -p "$G/home/.config/smersh" "$G/tmp"
cat > "$G/home/.config/smersh/config" <<'EOF'
lang=ru
max_seconds=120
paste=1
sounds=0
threads=4
ui_lang=ru
update_check=0
history=0
post_enabled=0
net_enabled=0
EOF

GUI_STATUS="$G/home/.local/state/smersh/status.json"
GUI_APP="$APP"
GUI_LOGS="$G"
GUI_SETTINGS_MARKER="$G/settings-opened"

# Launch the executable directly (no --background) so the Settings window
# opens like a normal user launch. env -i drops inherited SMERSH_*/test
# overrides; only PATH and the isolated paths are provided.
# SMERSH_TEST_SKIP_MIC_PROMPT=1 keeps the Settings window's onAppear from
# requesting microphone access (which would prompt/mutate TCC state on a clean
# system), and SMERSH_TEST_SETTINGS_OPENED_FILE is a test-only marker proving
# the Settings window actually appeared before we measure its memory.
env -i \
    PATH="$PATH" \
    HOME="$G/home" \
    CFFIXED_USER_HOME="$G/home" \
    TMPDIR="$G/tmp" \
    USER="$(id -un)" \
    LOGNAME="$(id -un)" \
    LANG="${LANG:-en_US.UTF-8}" \
    SMERSH_TEST_SKIP_MIC_PROMPT=1 \
    SMERSH_TEST_SETTINGS_OPENED_FILE="$GUI_SETTINGS_MARKER" \
    "$GUI" >"$G/gui.out" 2>"$G/gui.err" &
GUI_PID=$!

wait_gui_started() {
    local n=0
    while [ "$n" -lt 150 ]; do
        if ! kill -0 "$GUI_PID" 2>/dev/null; then
            return 1
        fi
        if [ -f "$GUI_STATUS" ] && grep -q '"pid"' "$GUI_STATUS" 2>/dev/null; then
            return 0
        fi
        sleep 0.1
        n=$((n + 1))
    done
    return 1
}

wait_settings_marker() {
    local n=0
    while [ "$n" -lt 100 ]; do
        if ! kill -0 "$GUI_PID" 2>/dev/null; then
            return 1
        fi
        if [ -f "$GUI_SETTINGS_MARKER" ]; then
            return 0
        fi
        sleep 0.1
        n=$((n + 1))
    done
    return 1
}

gui_failed=0
if ! wait_gui_started; then
    bad "GUI did not start or did not write status.json"
    [ -s "$G/gui.err" ] && sed -n '1,20p' "$G/gui.err" | sed 's/^/  stderr: /'
    gui_failed=1
fi

if [ "$gui_failed" -eq 0 ]; then
    if wait_settings_marker; then
        ok "Settings window opened before warmup"
    elif [ "$APP_OVERRIDE" -eq 1 ]; then
        warn "Settings window marker not created; continuing because SMERSH_MEMORY_APP is overridden (pre-fix A/B mode)"
    else
        bad "Settings window did not open before warmup (marker $GUI_SETTINGS_MARKER missing); refusing to measure a background-only GUI"
        gui_failed=1
    fi
fi

if [ "$gui_failed" -eq 0 ]; then
    echo "  warmup ${WARMUP_SECS}s..."
    n=0
    while [ "$n" -lt "$WARMUP_SECS" ]; do
        if ! kill -0 "$GUI_PID" 2>/dev/null; then
            bad "GUI exited during warmup"
            gui_failed=1
            break
        fi
        sleep 1
        n=$((n + 1))
    done
fi

SAMPLES=$((DURATION_SECS / INTERVAL_SECS))
if [ "$gui_failed" -eq 0 ]; then
    : > "$G/samples.txt"
    i=1
    while [ "$i" -le "$SAMPLES" ]; do
        if ! kill -0 "$GUI_PID" 2>/dev/null; then
            bad "GUI exited during soak (before sample $i)"
            gui_failed=1
            break
        fi
        sleep "$INTERVAL_SECS"
        if ! kill -0 "$GUI_PID" 2>/dev/null; then
            bad "GUI exited during soak (sample $i)"
            gui_failed=1
            break
        fi
        rss="$(read_rss_kb "$GUI_PID")" || {
            bad "could not read GUI RSS at sample $i"
            gui_failed=1
            break
        }
        fp="$(read_footprint_bytes "$GUI_PID")" || {
            bad "could not read GUI footprint at sample $i"
            gui_failed=1
            break
        }
        printf '%d %d %d\n' "$((i * INTERVAL_SECS))" "$rss" "$fp" >> "$G/samples.txt"
        i=$((i + 1))
    done
fi

if [ "$gui_failed" -eq 0 ]; then
    print_samples "$G/samples.txt" "GUI samples (${SAMPLES} x ${INTERVAL_SECS}s after ${WARMUP_SECS}s warmup):"
    if read -r fp_first fp_last fp_delta rss_first rss_last rss_delta slope < <(compute_stats "$G/samples.txt"); then
        printf '  footprint medians: first3=%.2f MiB last3=%.2f MiB delta=%+.2f MiB (limit %.2f MiB)\n' \
            "$(awk -v v="$fp_first" 'BEGIN {print v/1048576}')" \
            "$(awk -v v="$fp_last" 'BEGIN {print v/1048576}')" \
            "$(awk -v v="$fp_delta" 'BEGIN {print v/1048576}')" \
            "$(awk -v v="$MAX_FP_GROWTH_BYTES" 'BEGIN {print v/1048576}')"
        printf '  RSS medians: first3=%.2f MiB last3=%.2f MiB delta=%+.2f MiB (limit %.2f MiB)\n' \
            "$(awk -v v="$rss_first" 'BEGIN {print v/1024}')" \
            "$(awk -v v="$rss_last" 'BEGIN {print v/1024}')" \
            "$(awk -v v="$rss_delta" 'BEGIN {print v/1024}')" \
            "$(awk -v v="$MAX_RSS_GROWTH_KB" 'BEGIN {print v/1024}')"
        printf '  footprint least-squares slope: %.2f KiB/s (limit %.2f KiB/s)\n' \
            "$(awk -v v="$slope" 'BEGIN {print v/1024}')" \
            "$(awk -v v="$MAX_FP_SLOPE_BPS" 'BEGIN {print v/1024}')"

        if [ "$fp_delta" -le "$MAX_FP_GROWTH_BYTES" ]; then
            ok "GUI footprint growth $((fp_delta / 1024)) KiB <= $((MAX_FP_GROWTH_BYTES / 1024)) KiB"
        else
            bad "GUI footprint growth $((fp_delta / 1024)) KiB > $((MAX_FP_GROWTH_BYTES / 1024)) KiB"
        fi
        if [ "$rss_delta" -le "$MAX_RSS_GROWTH_KB" ]; then
            ok "GUI RSS growth ${rss_delta} KiB <= ${MAX_RSS_GROWTH_KB} KiB"
        else
            bad "GUI RSS growth ${rss_delta} KiB > ${MAX_RSS_GROWTH_KB} KiB"
        fi
        if awk -v s="$slope" -v m="$MAX_FP_SLOPE_BPS" 'BEGIN { exit !(s <= m) }'; then
            ok "GUI footprint slope <= $((MAX_FP_SLOPE_BPS / 1024)) KiB/s"
        else
            bad "GUI footprint slope > $((MAX_FP_SLOPE_BPS / 1024)) KiB/s"
        fi
    else
        bad "could not compute GUI soak statistics (too few samples)"
    fi
fi

# Stop the GUI and its isolated daemon before the next phase.
stop_gui_and_daemon

# ---------------------------------------------------------------------------
# 2. Daemon 40-cycle dictation soak with stub helpers.
# ---------------------------------------------------------------------------
echo "== daemon 40-cycle memory soak =="
D="$TMP/daemon"
DSTUB="$D/stubs"
DSTATUS="$D/home/.local/state/smersh/status.json"
DAEMON_STATUS="$DSTATUS"
DAEMON_STUBS="$DSTUB"
DAEMON_REC_PIDFILE="$D/rec.pid"
mkdir -p "$D/home" "$D/tmp" "$DSTUB"
: > "$DSTUB/model.bin"

cat > "$DSTUB/rec.sh" <<'EOF'
#!/bin/bash
wav="$1"
if [ -n "${SMERSH_TEST_REC_PIDFILE:-}" ]; then
    printf '%s\n' "$$" > "$SMERSH_TEST_REC_PIDFILE"
fi
trap 'exit 0' USR1 TERM INT
head -c 64000 /dev/zero > "$wav"
if [ -n "${SMERSH_TEST_REC_READY:-}" ]; then : > "$SMERSH_TEST_REC_READY"; fi
while true; do sleep 0.05; done
EOF

cat > "$DSTUB/whisper.sh" <<'EOF'
#!/bin/bash
printf '%s' "${SMERSH_TEST_TRANSCRIPT:-}"
exit 0
EOF

cat > "$DSTUB/pb.sh" <<'EOF'
#!/bin/bash
path="$2"
if [ -n "${SMERSH_TEST_PASTE_OUT:-}" ] && [ -f "$path" ]; then
    cp "$path" "$SMERSH_TEST_PASTE_OUT.tmp" && mv "$SMERSH_TEST_PASTE_OUT.tmp" "$SMERSH_TEST_PASTE_OUT"
fi
exit 0
EOF
chmod +x "$DSTUB/rec.sh" "$DSTUB/whisper.sh" "$DSTUB/pb.sh"

cat > "$D/config" <<'EOF'
lang=ru
sounds=0
paste=1
threads=1
history=0
max_seconds=120
post_enabled=0
net_enabled=0
EOF

daemon_env=(
    PATH="$PATH"
    HOME="$D/home"
    TMPDIR="$D/tmp"
    SMERSH_CONFIG="$D/config"
    SMERSH_REC_HELPER="$DSTUB/rec.sh"
    SMERSH_WHISPER="$DSTUB/whisper.sh"
    SMERSH_MODEL="$DSTUB/model.bin"
    SMERSH_PB_HELPER="$DSTUB/pb.sh"
    SMERSH_TEST_TRANSCRIPT="Ну, эээ, тест памяти."
    SMERSH_TEST_REC_READY="$D/rec.ready"
    SMERSH_TEST_PASTE_OUT="$D/paste.txt"
    SMERSH_TEST_REC_PIDFILE="$D/rec.pid"
)
env -i "${daemon_env[@]}" "$DAEMON" >"$D/daemon.out" 2>"$D/daemon.err" &
DAEMON_PID=$!

wait_daemon_state() {
    local want="$1" attempts="${2:-100}" n=0
    while [ "$n" -lt "$attempts" ]; do
        if ! kill -0 "$DAEMON_PID" 2>/dev/null; then
            return 1
        fi
        if [ -f "$DSTATUS" ] && grep -q "\"pid\":$DAEMON_PID" "$DSTATUS" 2>/dev/null && \
           grep -q "\"state\":\"$want\"" "$DSTATUS" 2>/dev/null; then
            return 0
        fi
        sleep 0.05
        n=$((n + 1))
    done
    return 1
}

run_daemon_cycle() {
    local idx="$1" n=0
    rm -f "$D/rec.ready" "$D/paste.txt"
    if ! wait_daemon_state idle 100; then
        echo "  cycle $idx: daemon not idle before start" >&2
        return 1
    fi
    kill -USR2 "$DAEMON_PID" 2>/dev/null || return 1
    while [ "$n" -lt 120 ] && [ ! -f "$D/rec.ready" ]; do
        kill -0 "$DAEMON_PID" 2>/dev/null || return 1
        sleep 0.05
        n=$((n + 1))
    done
    [ -f "$D/rec.ready" ] || return 1
    sleep 0.15
    kill -USR2 "$DAEMON_PID" 2>/dev/null || return 1
    n=0
    while [ "$n" -lt 240 ]; do
        if [ -s "$D/paste.txt" ] && \
           grep -q "\"pid\":$DAEMON_PID" "$DSTATUS" 2>/dev/null && \
           grep -q '"state":"idle"' "$DSTATUS" 2>/dev/null; then
            return 0
        fi
        kill -0 "$DAEMON_PID" 2>/dev/null || return 1
        sleep 0.05
        n=$((n + 1))
    done
    return 1
}

daemon_failed=0
if ! wait_daemon_state idle 100; then
    bad "daemon did not start or did not report idle"
    [ -s "$D/daemon.err" ] && sed -n '1,20p' "$D/daemon.err" | sed 's/^/  stderr: /'
    daemon_failed=1
fi

WARMUP_CYCLES=3
SOAK_CYCLES=40
if [ "$daemon_failed" -eq 0 ]; then
    c=1
    while [ "$c" -le "$WARMUP_CYCLES" ]; do
        if ! run_daemon_cycle "warmup-$c"; then
            bad "daemon soak warmup cycle $c failed"
            daemon_failed=1
            break
        fi
        c=$((c + 1))
    done
fi

if [ "$daemon_failed" -eq 0 ]; then
    sleep 0.3
    base_rss="$(read_rss_kb "$DAEMON_PID")" || {
        bad "could not read baseline daemon RSS"
        daemon_failed=1
    }
    base_fp="$(read_footprint_bytes "$DAEMON_PID")" || {
        bad "could not read baseline daemon footprint"
        daemon_failed=1
    }
fi

if [ "$daemon_failed" -eq 0 ]; then
    echo "  warmup: ${WARMUP_CYCLES} cycles (RSS ${base_rss} KiB, footprint ${base_fp} B); running ${SOAK_CYCLES} cycles..."
    c=1
    while [ "$c" -le "$SOAK_CYCLES" ]; do
        if ! run_daemon_cycle "$c"; then
            bad "daemon soak cycle $c/$SOAK_CYCLES failed"
            daemon_failed=1
            break
        fi
        c=$((c + 1))
    done
fi

if [ "$daemon_failed" -eq 0 ]; then
    sleep 0.3
    end_rss="$(read_rss_kb "$DAEMON_PID")" || {
        bad "could not read final daemon RSS"
        daemon_failed=1
    }
    end_fp="$(read_footprint_bytes "$DAEMON_PID")" || {
        bad "could not read final daemon footprint"
        daemon_failed=1
    }
fi

if [ "$daemon_failed" -eq 0 ]; then
    rss_delta=$((end_rss - base_rss))
    fp_delta=$((end_fp - base_fp))
    printf '  daemon RSS: %s -> %s KiB (delta %+d KiB, limit +%d KiB)\n' \
        "$base_rss" "$end_rss" "$rss_delta" "$MAX_RSS_GROWTH_KB"
    printf '  daemon footprint: %s -> %s B (delta %+d B = %+.2f MiB, limit +2.00 MiB)\n' \
        "$base_fp" "$end_fp" "$fp_delta" \
        "$(awk -v v="$fp_delta" 'BEGIN {print v/1048576}')"

    if [ "$fp_delta" -le $((2 * 1024 * 1024)) ]; then
        ok "daemon footprint growth $((fp_delta / 1024)) KiB <= 2048 KiB"
    else
        bad "daemon footprint growth $((fp_delta / 1024)) KiB > 2048 KiB"
    fi
    if [ "$rss_delta" -le "$MAX_RSS_GROWTH_KB" ]; then
        ok "daemon RSS growth ${rss_delta} KiB <= ${MAX_RSS_GROWTH_KB} KiB"
    else
        bad "daemon RSS growth ${rss_delta} KiB > ${MAX_RSS_GROWTH_KB} KiB"
    fi

    leftover_stubs="$(pgrep -f "$DSTUB/" 2>/dev/null | tr '\n' ' ' || true)"
    leftover_children="$(pgrep -P "$DAEMON_PID" 2>/dev/null | tr '\n' ' ' || true)"
    if [ -z "$leftover_stubs" ] && [ -z "$leftover_children" ]; then
        ok "no leftover helper processes while daemon idle"
    else
        bad "leftover helper processes: stubs=[$leftover_stubs] children=[$leftover_children]"
    fi

    leftover_tmp="$(find "$D/tmp" -mindepth 1 -print 2>/dev/null | head -20)"
    if [ -z "$leftover_tmp" ]; then
        ok "no leftover temp files after ${SOAK_CYCLES} cycles"
    else
        bad "leftover temp files: $(printf '%s' "$leftover_tmp" | tr '\n' ' ')"
    fi
fi

stop_soak_daemon
sleep 0.2
if pgrep -f "$DSTUB/" >/dev/null 2>&1; then
    bad "leftover stub helper process after daemon shutdown"
else
    ok "no leftover helper processes after daemon shutdown"
fi
leftover_tmp="$(find "$D/tmp" -mindepth 1 -print 2>/dev/null | head -20)"
if [ -n "$leftover_tmp" ]; then
    bad "temp files left after daemon shutdown: $(printf '%s' "$leftover_tmp" | tr '\n' ' ')"
fi

echo
if [ "$FAIL" -eq 0 ]; then
    echo "MEMORY TESTS: PASS"
else
    echo "MEMORY TESTS: FAIL"
fi
exit "$FAIL"
