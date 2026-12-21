#!/bin/bash
# Focused tests for R1 M1: smersh-llm rule-based cleaner, provider fallback,
# CLI error handling, and async daemon integration.
#
# Always uses temporary HOME/TMPDIR and stubs; never touches the real
# ~/.config/smersh or ~/.local/share/smersh.
set -uo pipefail

# Isolate from inherited debug/test environment so the suite behaves the same
# when run from a shell with SMERSH_* debug vars exported.
unset SMERSH_LOG_TEXT SMERSH_DEBUG_TEXT SMERSH_LANG SMERSH_STDERR \
    SMERSH_KEEP_WAV SMERSH_FORCE_CPU SMERSH_CONFIG SMERSH_MODEL \
    SMERSH_WHISPER SMERSH_REC_HELPER SMERSH_PB_HELPER SMERSH_POST_HELPER \
    SMERSH_NO_AX_PROMPT SMERSH_LLAMA_BIN SMERSH_LLM_MODEL_DIR \
    SMERSH_TEST_REC_READY SMERSH_TEST_TRANSCRIPT SMERSH_TEST_PASTE_OUT \
    SMERSH_TEST_POST_MARKER SMERSH_TEST_POST_PIDFILE SMERSH_TEST_STDERR_MARKER

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${SMERSH_APP:-$ROOT/dist/Smersh.app}"
HELPER="$APP/Contents/Helpers/smersh-llm"
DAEMON="$APP/Contents/Helpers/smersh-daemon"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/smersh-posttest.XXXXXX")"
STUBS="$TMP/stubs"
FAIL=0
DAEMON_PID=""

ok()  { printf '  \033[32mok\033[0m   %s\n' "$*"; }
bad() { printf '  \033[31mFAIL\033[0m %s\n' "$*"; FAIL=1; }

cleanup() {
    if [ -n "$DAEMON_PID" ] && kill -0 "$DAEMON_PID" 2>/dev/null; then
        kill -TERM "$DAEMON_PID" 2>/dev/null || true
        sleep 0.2
        kill -KILL "$DAEMON_PID" 2>/dev/null || true
    fi
    pkill -f "$STUBS/" >/dev/null 2>&1 || true
    rm -rf "$TMP"
}
trap cleanup EXIT

if [ ! -x "$HELPER" ]; then
    bad "missing helper: $HELPER (run make app first)"
    exit 1
fi
if [ ! -x "$DAEMON" ]; then
    bad "missing daemon: $DAEMON (run make app first)"
    exit 1
fi

# ---------------------------------------------------------------------------
# Direct helper tests: rule-based cleaner and provider fallback.
# ---------------------------------------------------------------------------
DIRECT="$TMP/direct"
mkdir -p "$DIRECT"

check_clean() {
    local name="$1" input="$2" expected="$3" provider="${4:-rules}"
    printf '%s' "$input" > "$DIRECT/in.txt"
    printf '%s' "$expected" > "$DIRECT/expected.txt"
    rm -f "$DIRECT/out.txt" "$DIRECT/stdout.txt" "$DIRECT/stderr.txt"
    if ! "$HELPER" --provider "$provider" --model light --lang ru \
            --input "$DIRECT/in.txt" --output "$DIRECT/out.txt" \
            >"$DIRECT/stdout.txt" 2>"$DIRECT/stderr.txt"; then
        bad "helper $name: non-zero exit ($(cat "$DIRECT/stderr.txt"))"
        return
    fi
    if [ -s "$DIRECT/stdout.txt" ] || [ -s "$DIRECT/stderr.txt" ]; then
        bad "helper $name: unexpected stdout/stderr output"
        return
    fi
    if cmp -s "$DIRECT/out.txt" "$DIRECT/expected.txt"; then
        ok "helper $name"
    else
        bad "helper $name: got [$(cat "$DIRECT/out.txt")] expected [$(cat "$DIRECT/expected.txt")]"
    fi
}

check_clean "RU fillers" "Ну, эээ, давай начнём." "Ну, давай начнём."
check_clean "RU ambiguous kept" "Ну и как бы всё." "Ну и как бы всё."
check_clean "RU only fillers" "эээ эм" "эээ эм"
check_clean "RU case variants" "ЭЭЭ, привет" "привет"
check_clean "RU single vowels kept" "а и я э" "а и я э"
check_clean "spacing/punctuation" "Привет ,  мир !  " "Привет, мир!"
check_clean "duplicate commas" "Это,, тест" "Это, тест"
check_clean "duplicate commas spaced" "Это , , тест" "Это, тест"
check_clean "ellipsis preserved" "Подожди... ну вот." "Подожди... ну вот."
check_clean "EN fillers" "uh, so this is, um, a test" "so this is, a test"
check_clean "EN case variants" "Uh, hello" "hello"
check_clean "EN uppercase" "UM, yes" "yes"
check_clean "EN hmm" "hmm, okay" "okay"
check_clean "EN erm" "erm, well" "well"
check_clean "normal words kept" "umbrella human humming" "umbrella human humming"
check_clean "UTF-8 preserved" "Привет 👋 ,  мир!  Ёжик" "Привет 👋, мир! Ёжик"
check_clean "hyphen uh-huh preserved" "uh-huh, sounds good" "uh-huh, sounds good"
check_clean "hyphen uh-uh preserved" "uh-uh, no" "uh-uh, no"
check_clean "hyphen RU эм-м preserved" "эм-м, не знаю" "эм-м, не знаю"
check_clean "apostrophe joined preserved" "uh'uh, no" "uh'uh, no"
check_clean "typographic hyphen joined preserved" "uh‑huh, sounds good" "uh‑huh, sounds good"
check_clean "typographic apostrophe joined preserved" "uh’uh, no" "uh’uh, no"
check_clean "trailing filler period" "привет, эээ." "привет."
check_clean "trailing filler after comma" "ну, вот, эээ." "ну, вот."
check_clean "mid-sentence filler period RU" "Привет, эээ. Как дела?" "Привет. Как дела?"
check_clean "mid-sentence filler period EN" "Hello, uh. Next sentence." "Hello. Next sentence."
check_clean "mid-sentence filler colon RU" "Ну, эээ: тест." "Ну: тест."
check_clean "filler after sentence period comma" "Привет. Эээ, как дела?" "Привет. как дела?"
check_clean "filler after sentence exclamation comma" "Привет! Эээ, как дела?" "Привет! как дела?"
check_clean "filler after clause colon comma" "Вот: эээ, тест." "Вот: тест."
check_clean "filler after opening quote comma" "Он сказал: «эээ, привет»" "Он сказал: «привет»"
check_clean "filler-only parenthesis pair removed" "(эээ) привет" "привет"
check_clean "filler-only guillemet pair removed" "«эээ» тест" "тест"
check_clean "empty parenthesis pair preserved" "() привет" "() привет"
check_clean "empty guillemet pair preserved" "«» тест" "«» тест"
check_clean "filler after sentence before colon" "Привет. эээ: тест" "Привет. тест"
check_clean "filler after sentence before dash" "Привет. эээ — тест" "Привет. тест"
check_clean "mid-sentence filler comma RU" "привет, эээ, давай" "привет, давай"
check_clean "filler-separated ellipsis" "Привет... эээ... мир." "Привет... мир."
check_clean "leading colon after filler" "эээ: тест" "тест"
check_clean "duplicate terminator period" "Я пошёл домой. эээ." "Я пошёл домой."
check_clean "duplicate terminator question" "Вопрос? эээ." "Вопрос?"
check_clean "RU mm unit preserved" "5 мм" "5 мм"
check_clean "RU mm unit list preserved" "5 мм, 6 мм." "5 мм, 6 мм."
check_clean "RU mmm filler removed" "ммм, да" "да"
check_clean "RU em filler removed" "эм, да" "да"
check_clean "only filler period kept" "эээ." "эээ."
check_clean "only filler question kept" "uh?" "uh?"
check_clean "only filler ellipsis kept" "эээ..." "эээ..."
check_clean "only filler exclamation kept" "эээ!" "эээ!"
check_clean "punctuation-only kept" "..." "..."
check_clean "provider llama fallback" "Ну, эээ, тест." "Ну, тест." "llama"
check_clean "provider ollama fallback" "Ну, эээ, тест." "Ну, тест." "ollama"

printf 'привет \377 эээ' > "$DIRECT/badutf8.in.txt"
rm -f "$DIRECT/badutf8.out.txt"
if "$HELPER" --provider rules --model light --lang ru \
        --input "$DIRECT/badutf8.in.txt" --output "$DIRECT/badutf8.out.txt" \
        >/dev/null 2>&1 && cmp -s "$DIRECT/badutf8.in.txt" "$DIRECT/badutf8.out.txt"; then
    ok "helper malformed UTF-8 input preserved byte-for-byte"
else
    bad "helper malformed UTF-8 input was not preserved"
fi

printf '  \t\n ' > "$DIRECT/ws.in.txt"
rm -f "$DIRECT/ws.out.txt"
if "$HELPER" --provider rules --model light --lang ru \
        --input "$DIRECT/ws.in.txt" --output "$DIRECT/ws.out.txt" \
        >/dev/null 2>&1 && cmp -s "$DIRECT/ws.in.txt" "$DIRECT/ws.out.txt"; then
    ok "helper whitespace-only input returns original"
else
    bad "helper whitespace-only input did not return original"
fi

: > "$DIRECT/empty.in.txt"
rm -f "$DIRECT/empty.out.txt"
if "$HELPER" --provider rules --model light --lang ru \
        --input "$DIRECT/empty.in.txt" --output "$DIRECT/empty.out.txt" \
        >/dev/null 2>&1 && [ -f "$DIRECT/empty.out.txt" ] && [ ! -s "$DIRECT/empty.out.txt" ]; then
    ok "helper empty input returns empty output"
else
    bad "helper empty input failed"
fi

expect_helper_fail() {
    local name="$1"
    shift
    if "$HELPER" "$@" >/dev/null 2>&1; then
        bad "helper $name: expected non-zero exit"
    else
        ok "helper $name: rejected"
    fi
}
printf '%s' "тест" > "$DIRECT/arg.in.txt"
rm -f "$DIRECT/mode.out.txt"
if "$HELPER" --provider rules --model light --lang ru \
        --input "$DIRECT/arg.in.txt" --output "$DIRECT/mode.out.txt" \
        >/dev/null 2>&1; then
    mode="$(stat -f '%Lp' "$DIRECT/mode.out.txt" 2>/dev/null)"
    if [ "$mode" = "600" ]; then
        ok "helper output file mode is 600"
    else
        bad "helper output file mode is [$mode], expected 600"
    fi
else
    bad "helper output file mode test failed to run"
fi
expect_helper_fail "missing arguments"
expect_helper_fail "invalid provider" --provider bogus --model light --lang ru \
    --input "$DIRECT/arg.in.txt" --output "$DIRECT/arg.out.txt"
expect_helper_fail "invalid model" --provider rules --model huge --lang ru \
    --input "$DIRECT/arg.in.txt" --output "$DIRECT/arg.out.txt"
expect_helper_fail "unreadable input" --provider rules --model light --lang ru \
    --input "$DIRECT/missing.txt" --output "$DIRECT/arg.out.txt"
expect_helper_fail "unwritable output" --provider rules --model light --lang ru \
    --input "$DIRECT/arg.in.txt" --output "$DIRECT"

# ---------------------------------------------------------------------------
# Daemon integration stubs.
# ---------------------------------------------------------------------------
mkdir -p "$STUBS"
: > "$STUBS/model.bin"

cat > "$STUBS/rec.sh" <<'EOF'
#!/bin/bash
wav="$1"
trap 'exit 0' USR1 TERM INT
head -c 64000 /dev/zero > "$wav"
if [ -n "${SMERSH_TEST_REC_READY:-}" ]; then : > "$SMERSH_TEST_REC_READY"; fi
while true; do sleep 0.05; done
EOF

cat > "$STUBS/whisper.sh" <<'EOF'
#!/bin/bash
printf '%s' "${SMERSH_TEST_TRANSCRIPT:-}"
exit 0
EOF

cat > "$STUBS/pb.sh" <<'EOF'
#!/bin/bash
path="$2"
if [ -n "${SMERSH_TEST_PASTE_OUT:-}" ] && [ -f "$path" ]; then
    cp "$path" "$SMERSH_TEST_PASTE_OUT.tmp" && mv "$SMERSH_TEST_PASTE_OUT.tmp" "$SMERSH_TEST_PASTE_OUT"
fi
exit 0
EOF

cat > "$STUBS/post_marker.sh" <<'EOF'
#!/bin/bash
if [ -n "${SMERSH_TEST_POST_MARKER:-}" ]; then : > "$SMERSH_TEST_POST_MARKER"; fi
exit 0
EOF

cat > "$STUBS/post_fail.sh" <<'EOF'
#!/bin/bash
if [ -n "${SMERSH_TEST_POST_MARKER:-}" ]; then : > "$SMERSH_TEST_POST_MARKER"; fi
exit 1
EOF

cat > "$STUBS/post_empty.sh" <<'EOF'
#!/bin/bash
out=""
prev=""
for arg in "$@"; do
    if [ "$prev" = "--output" ]; then out="$arg"; fi
    prev="$arg"
done
if [ -n "${SMERSH_TEST_POST_MARKER:-}" ]; then : > "$SMERSH_TEST_POST_MARKER"; fi
if [ -n "$out" ]; then : > "$out"; fi
exit 0
EOF

cat > "$STUBS/post_long.sh" <<'EOF'
#!/bin/bash
out=""
prev=""
for arg in "$@"; do
    if [ "$prev" = "--output" ]; then out="$arg"; fi
    prev="$arg"
done
if [ -n "${SMERSH_TEST_POST_MARKER:-}" ]; then : > "$SMERSH_TEST_POST_MARKER"; fi
if [ -n "$out" ]; then
    head -c 4096 /dev/zero | tr '\0' 'x' > "$out"
fi
exit 0
EOF

cat > "$STUBS/post_space.sh" <<'EOF'
#!/bin/bash
out=""
prev=""
for arg in "$@"; do
    if [ "$prev" = "--output" ]; then out="$arg"; fi
    prev="$arg"
done
if [ -n "${SMERSH_TEST_POST_MARKER:-}" ]; then : > "$SMERSH_TEST_POST_MARKER"; fi
if [ -n "$out" ]; then printf '   \n\t  ' > "$out"; fi
exit 0
EOF

cat > "$STUBS/post_punct.sh" <<'EOF'
#!/bin/bash
out=""
prev=""
for arg in "$@"; do
    if [ "$prev" = "--output" ]; then out="$arg"; fi
    prev="$arg"
done
if [ -n "${SMERSH_TEST_POST_MARKER:-}" ]; then : > "$SMERSH_TEST_POST_MARKER"; fi
if [ -n "$out" ]; then printf '... !!!' > "$out"; fi
exit 0
EOF

cat > "$STUBS/post_badutf8.sh" <<'EOF'
#!/bin/bash
out=""
prev=""
for arg in "$@"; do
    if [ "$prev" = "--output" ]; then out="$arg"; fi
    prev="$arg"
done
if [ -n "${SMERSH_TEST_POST_MARKER:-}" ]; then : > "$SMERSH_TEST_POST_MARKER"; fi
if [ -n "$out" ]; then printf 'ok \377\376 text' > "$out"; fi
exit 0
EOF

cat > "$STUBS/post_nul.sh" <<'EOF'
#!/bin/bash
out=""
prev=""
for arg in "$@"; do
    if [ "$prev" = "--output" ]; then out="$arg"; fi
    prev="$arg"
done
if [ -n "${SMERSH_TEST_POST_MARKER:-}" ]; then : > "$SMERSH_TEST_POST_MARKER"; fi
if [ -n "$out" ]; then printf 'bad\000output' > "$out"; fi
exit 0
EOF

cat > "$STUBS/post_stderr.sh" <<'EOF'
#!/bin/bash
printf '%s\n' "${SMERSH_TEST_STDERR_MARKER:-STDERR_SECRET_MARKER}" >&2
if [ -n "${SMERSH_TEST_POST_MARKER:-}" ]; then : > "$SMERSH_TEST_POST_MARKER"; fi
exit 1
EOF

cat > "$STUBS/post_sleep.sh" <<'EOF'
#!/bin/bash
if [ -n "${SMERSH_TEST_POST_PIDFILE:-}" ]; then printf '%s\n' "$$" > "$SMERSH_TEST_POST_PIDFILE"; fi
if [ -n "${SMERSH_TEST_POST_MARKER:-}" ]; then : > "$SMERSH_TEST_POST_MARKER"; fi
exec sleep 30
EOF

chmod +x "$STUBS/"*.sh

write_config() {
    local dir="$1"
    shift
    mkdir -p "$dir"
    {
        printf 'lang=ru\nsounds=0\npaste=1\nthreads=1\nhistory=1\n'
        local line
        for line in "$@"; do
            printf '%s\n' "$line"
        done
    } > "$dir/config"
}

start_daemon() {
    local dir="$1"
    mkdir -p "$dir/home" "$dir/tmp"
    local env_args=(
        HOME="$dir/home"
        TMPDIR="$dir/tmp"
        SMERSH_CONFIG="$dir/config"
        SMERSH_REC_HELPER="$STUBS/rec.sh"
        SMERSH_WHISPER="$STUBS/whisper.sh"
        SMERSH_MODEL="$STUBS/model.bin"
        SMERSH_PB_HELPER="$STUBS/pb.sh"
        SMERSH_TEST_REC_READY="$dir/rec.ready"
        SMERSH_TEST_TRANSCRIPT="$CASE_TRANSCRIPT"
        SMERSH_TEST_PASTE_OUT="$dir/paste.txt"
        SMERSH_TEST_POST_MARKER="$dir/post.marker"
        SMERSH_TEST_POST_PIDFILE="$dir/post.pid"
        SMERSH_TEST_STDERR_MARKER="${CASE_STDERR_MARKER:-}"
    )
    if [ -n "${CASE_POST_HELPER:-}" ]; then
        env_args+=(SMERSH_POST_HELPER="$CASE_POST_HELPER")
    fi
    env "${env_args[@]}" "$DAEMON" >"$dir/daemon.out" 2>"$dir/daemon.err" &
    DAEMON_PID=$!
}

stop_daemon() {
    if [ -n "${DAEMON_PID:-}" ]; then
        if kill -0 "$DAEMON_PID" 2>/dev/null; then
            kill -TERM "$DAEMON_PID" 2>/dev/null || true
            local n=0
            while [ "$n" -lt 60 ] && kill -0 "$DAEMON_PID" 2>/dev/null; do
                sleep 0.05
                n=$((n + 1))
            done
            if kill -0 "$DAEMON_PID" 2>/dev/null; then
                kill -KILL "$DAEMON_PID" 2>/dev/null || true
            fi
        fi
        wait "$DAEMON_PID" 2>/dev/null || true
        DAEMON_PID=""
    fi
}

daemon_state() {
    local dir="$1"
    local status="$dir/home/.local/state/smersh/status.json"
    if [ -f "$status" ]; then
        sed -n 's/.*"state":"\([^"]*\)".*/\1/p' "$status" | head -1
    fi
}

wait_for_state() {
    local dir="$1" pid="$2" want="$3" attempts="${4:-200}"
    local status="$dir/home/.local/state/smersh/status.json"
    local n=0
    while [ "$n" -lt "$attempts" ]; do
        if [ -f "$status" ] && grep -q "\"pid\":$pid" "$status" 2>/dev/null && \
           grep -q "\"state\":\"$want\"" "$status" 2>/dev/null; then
            return 0
        fi
        sleep 0.05
        n=$((n + 1))
    done
    return 1
}

wait_for_result() {
    local dir="$1" pid="$2" attempts="${3:-240}"
    local paste="$dir/paste.txt"
    local status="$dir/home/.local/state/smersh/status.json"
    local n=0
    while [ "$n" -lt "$attempts" ]; do
        if [ -s "$paste" ] && [ -f "$status" ] && \
           grep -q "\"pid\":$pid" "$status" 2>/dev/null && \
           grep -q '"state":"idle"' "$status" 2>/dev/null; then
            return 0
        fi
        sleep 0.05
        n=$((n + 1))
    done
    return 1
}

run_dictation() {
    local dir="$1" pid="$2"
    if ! wait_for_state "$dir" "$pid" idle 150; then
        return 1
    fi
    kill -USR2 "$pid" 2>/dev/null || return 1
    local ready="$dir/rec.ready"
    local n=0
    while [ "$n" -lt 150 ] && [ ! -f "$ready" ]; do
        sleep 0.05
        n=$((n + 1))
    done
    if [ ! -f "$ready" ]; then
        return 1
    fi
    sleep 0.15
    kill -USR2 "$pid" 2>/dev/null || return 1
    return 0
}

expect_final_text() {
    local dir="$1" expected="$2" name="$3"
    local history="$dir/home/.local/share/smersh/history.jsonl"
    printf '%s' "$expected" > "$dir/expected.history"
    if [ ! -f "$history" ]; then
        bad "$name: history file missing"
        return
    fi
    local lines
    lines="$(wc -l < "$history" | tr -d ' ')"
    if [ "$lines" != "1" ]; then
        bad "$name: expected 1 history entry, got $lines"
    elif grep -Fq "\"text\":\"$expected\"" "$history"; then
        ok "$name: history stores final text once"
    else
        bad "$name: history text mismatch: $(cat "$history")"
    fi

    printf '%s ' "$expected" > "$dir/expected.paste"
    if cmp -s "$dir/paste.txt" "$dir/expected.paste"; then
        ok "$name: pasted text matches final text"
    else
        bad "$name: paste mismatch: [$(cat "$dir/paste.txt" 2>/dev/null)] expected [$(cat "$dir/expected.paste")]"
    fi
}

wait_for_log_grep() {
    local log="$1" pattern="$2" attempts="${3:-100}"
    local n=0
    while [ "$n" -lt "$attempts" ]; do
        if [ -f "$log" ] && grep -Fq "$pattern" "$log"; then
            return 0
        fi
        sleep 0.05
        n=$((n + 1))
    done
    return 1
}

check_no_leftovers() {
    local dir="$1" name="$2"
    if find "$dir/tmp" -maxdepth 1 -name 'smersh-*-post-*' 2>/dev/null | grep -q .; then
        bad "$name: post-processing temp files left behind"
    else
        ok "$name: no post-processing temp files left"
    fi
    if pgrep -f "$STUBS/" >/dev/null 2>&1; then
        bad "$name: leftover stub/helper process"
    else
        ok "$name: no leftover helper processes"
    fi
    if pgrep -f "$HELPER" >/dev/null 2>&1; then
        bad "$name: leftover real smersh-llm helper process"
    else
        ok "$name: no leftover real helper process"
    fi
}

# (a) Disabled default: helper not spawned, text unchanged.
CASE_DIR="$TMP/case-a"
write_config "$CASE_DIR"
CASE_POST_HELPER="$STUBS/post_marker.sh"
CASE_TRANSCRIPT="эээ привет"
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "disabled: transcription completed"
    if [ -e "$CASE_DIR/post.marker" ]; then
        bad "disabled: post-processing helper was spawned"
    else
        ok "disabled: post-processing helper not spawned"
    fi
    expect_final_text "$CASE_DIR" "эээ привет" "disabled"
    stop_daemon
    check_no_leftovers "$CASE_DIR" "disabled"
else
    bad "disabled: transcription did not complete (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (b) Enabled with the real rules helper: cleans text, stores and pastes it.
CASE_DIR="$TMP/case-b"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=15"
CASE_POST_HELPER="$HELPER"
CASE_TRANSCRIPT="Ну, эээ, давай начнём."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "enabled: transcription completed"
    expect_final_text "$CASE_DIR" "Ну, давай начнём." "enabled"
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'давай' "$log"; then
        bad "enabled: transcript text leaked into log"
    else
        ok "enabled: log contains no transcript text"
    fi
    if grep -Fq 'post-processing finished' "$log" && grep -Fq 'enabled=1' "$log"; then
        ok "enabled: post-processing metadata logged"
    else
        bad "enabled: post-processing metadata missing from log"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "enabled"
else
    bad "enabled: transcription did not complete (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (c) Timeout: sleeping helper killed after post_timeout, pre-post text kept.
CASE_DIR="$TMP/case-c"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=1"
CASE_POST_HELPER="$STUBS/post_sleep.sh"
CASE_TRANSCRIPT="Ну, эээ, таймаут."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid" 300; then
    ok "timeout: daemon returned to idle with fallback"
    expect_final_text "$CASE_DIR" "Ну, эээ, таймаут." "timeout"
    if [ -s "$CASE_DIR/post.pid" ]; then
        spid="$(tr -d '[:space:]' < "$CASE_DIR/post.pid")"
        if kill -0 "$spid" 2>/dev/null; then
            bad "timeout: helper process $spid still running"
        else
            ok "timeout: sleeping helper killed"
        fi
    else
        bad "timeout: helper did not start"
    fi
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'reason=timeout' "$log"; then
        ok "timeout: fallback reason logged"
    else
        bad "timeout: timeout fallback reason missing from log"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "timeout"
else
    bad "timeout: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (d) Helper non-zero exit: fallback to pre-post text, back to idle.
CASE_DIR="$TMP/case-d"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=5"
CASE_POST_HELPER="$STUBS/post_fail.sh"
CASE_TRANSCRIPT="Ну, эээ, ошибка."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "exit-nonzero: daemon returned to idle with fallback"
    expect_final_text "$CASE_DIR" "Ну, эээ, ошибка." "exit-nonzero"
    if [ -e "$CASE_DIR/post.marker" ]; then
        ok "exit-nonzero: helper was invoked"
    else
        bad "exit-nonzero: helper marker missing"
    fi
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'reason=exit_1' "$log"; then
        ok "exit-nonzero: fallback reason/exit logged"
    else
        bad "exit-nonzero: fallback reason/exit missing from log"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "exit-nonzero"
else
    bad "exit-nonzero: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (e) Empty helper output: fallback to pre-post text, back to idle.
CASE_DIR="$TMP/case-e"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=5"
CASE_POST_HELPER="$STUBS/post_empty.sh"
CASE_TRANSCRIPT="Ну, эээ, пусто."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "empty-output: daemon returned to idle with fallback"
    expect_final_text "$CASE_DIR" "Ну, эээ, пусто." "empty-output"
    if [ -e "$CASE_DIR/post.marker" ]; then
        ok "empty-output: helper was invoked"
    else
        bad "empty-output: helper marker missing"
    fi
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'reason=empty_output' "$log"; then
        ok "empty-output: fallback reason logged"
    else
        bad "empty-output: fallback reason missing from log"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "empty-output"
else
    bad "empty-output: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (f) Absurdly long helper output: rejected, fallback to pre-post text.
CASE_DIR="$TMP/case-f"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=5"
CASE_POST_HELPER="$STUBS/post_long.sh"
CASE_TRANSCRIPT="Ну, эээ, длинно."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "too-long: daemon returned to idle with fallback"
    expect_final_text "$CASE_DIR" "Ну, эээ, длинно." "too-long"
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'reason=output_too_long' "$log"; then
        ok "too-long: fallback reason logged"
    else
        bad "too-long: fallback reason missing from log"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "too-long"
else
    bad "too-long: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (g) Missing helper: pre-post text kept with reason=helper_missing.
CASE_DIR="$TMP/case-g"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=5"
CASE_POST_HELPER="$STUBS/nonexistent-post-helper.sh"
CASE_TRANSCRIPT="Ну, эээ, нет помощника."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "helper-missing: daemon returned to idle with raw fallback"
    expect_final_text "$CASE_DIR" "Ну, эээ, нет помощника." "helper-missing"
    if [ -e "$CASE_DIR/post.marker" ]; then
        bad "helper-missing: post helper marker should not exist"
    else
        ok "helper-missing: no post helper spawned"
    fi
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'reason=helper_missing' "$log"; then
        ok "helper-missing: fallback reason logged"
    else
        bad "helper-missing: fallback reason missing from log"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "helper-missing"
else
    bad "helper-missing: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (h) Whitespace-only helper output: fallback to pre-post text.
CASE_DIR="$TMP/case-h"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=5"
CASE_POST_HELPER="$STUBS/post_space.sh"
CASE_TRANSCRIPT="Ну, эээ, пробелы."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "whitespace-output: daemon returned to idle with fallback"
    expect_final_text "$CASE_DIR" "Ну, эээ, пробелы." "whitespace-output"
    if [ -e "$CASE_DIR/post.marker" ]; then
        ok "whitespace-output: helper was invoked"
    else
        bad "whitespace-output: helper marker missing"
    fi
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'reason=empty_output' "$log"; then
        ok "whitespace-output: fallback reason logged"
    else
        bad "whitespace-output: fallback reason missing from log"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "whitespace-output"
else
    bad "whitespace-output: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (i) Invalid UTF-8 helper output: rejected, fallback with reason=invalid_output.
CASE_DIR="$TMP/case-i"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=5"
CASE_POST_HELPER="$STUBS/post_badutf8.sh"
CASE_TRANSCRIPT="Ну, эээ, битые байты."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "invalid-utf8-output: daemon returned to idle with fallback"
    expect_final_text "$CASE_DIR" "Ну, эээ, битые байты." "invalid-utf8-output"
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'reason=invalid_output' "$log"; then
        ok "invalid-utf8-output: fallback reason logged"
    else
        bad "invalid-utf8-output: fallback reason missing from log"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "invalid-utf8-output"
else
    bad "invalid-utf8-output: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (j) Embedded NUL helper output: rejected, fallback with reason=invalid_output.
CASE_DIR="$TMP/case-j"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=5"
CASE_POST_HELPER="$STUBS/post_nul.sh"
CASE_TRANSCRIPT="Ну, эээ, нулевой байт."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "nul-output: daemon returned to idle with fallback"
    expect_final_text "$CASE_DIR" "Ну, эээ, нулевой байт." "nul-output"
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'reason=invalid_output' "$log"; then
        ok "nul-output: fallback reason logged"
    else
        bad "nul-output: fallback reason missing from log"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "nul-output"
else
    bad "nul-output: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (k) Helper stderr must never leak into daemon logs.
CASE_DIR="$TMP/case-k"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=5"
CASE_POST_HELPER="$STUBS/post_stderr.sh"
CASE_STDERR_MARKER="SECRET_STDERR_TRANSCRIPT_MARKER"
CASE_TRANSCRIPT="Ну, эээ, стдерр."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "stderr-leak: daemon returned to idle with fallback"
    expect_final_text "$CASE_DIR" "Ну, эээ, стдерр." "stderr-leak"
    if [ -e "$CASE_DIR/post.marker" ]; then
        ok "stderr-leak: helper was invoked"
    else
        bad "stderr-leak: helper marker missing"
    fi
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'reason=exit_1' "$log"; then
        ok "stderr-leak: fallback reason logged"
    else
        bad "stderr-leak: fallback reason missing from log"
    fi
    if grep -Fq "$CASE_STDERR_MARKER" "$log" "$CASE_DIR/daemon.out" "$CASE_DIR/daemon.err" 2>/dev/null; then
        bad "stderr-leak: helper stderr marker leaked into daemon logs"
    else
        ok "stderr-leak: helper stderr not logged by daemon"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "stderr-leak"
else
    bad "stderr-leak: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi
CASE_STDERR_MARKER=""

# (l) Invalid/clamped post config values are normalized on load and reload.
CASE_DIR="$TMP/case-l"
write_config "$CASE_DIR" "post_enabled=2" "post_provider=bogus" \
    "post_model=bogus" "post_timeout=0"
CASE_POST_HELPER="$STUBS/post_marker.sh"
CASE_TRANSCRIPT="config test"
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
log="$CASE_DIR/home/.local/state/smersh/smersh.log"
if wait_for_log_grep "$log" "post-processing: enabled=1 provider=rules model=light ollama_model=(none) timeout=1"; then
    ok "config-invalid: startup normalizes provider/model/enabled/timeout=0"
else
    bad "config-invalid: startup log missing normalized values: $(grep -F 'post-processing:' "$log" 2>/dev/null | tail -1)"
fi
write_config "$CASE_DIR" "post_enabled=1" "post_provider=bogus" \
    "post_model=smart" "post_timeout=999"
kill -HUP "$pid" 2>/dev/null || true
if wait_for_log_grep "$log" "config reloaded: lang=ru max_seconds=120 paste=1 sounds=0 threads=1 post=1 provider=rules model=smart ollama_model=(none) timeout=120"; then
    ok "config-invalid: reload normalizes provider and clamps timeout=999"
else
    bad "config-invalid: reload log missing normalized values: $(grep -F 'config reloaded' "$log" 2>/dev/null | tail -1)"
fi
stop_daemon
check_no_leftovers "$CASE_DIR" "config-invalid"

# (m) SIGTERM during post-processing finalizes with pre-processing text.
CASE_DIR="$TMP/case-m"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=30"
CASE_POST_HELPER="$STUBS/post_sleep.sh"
CASE_TRANSCRIPT="Ну, эээ, завершение."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid"; then
    n=0
    while [ "$n" -lt 200 ] && [ ! -s "$CASE_DIR/post.pid" ]; do
        sleep 0.05
        n=$((n + 1))
    done
    if [ -s "$CASE_DIR/post.pid" ]; then
        spid="$(tr -d '[:space:]' < "$CASE_DIR/post.pid")"
        kill -TERM "$pid" 2>/dev/null || true
        n=0
        while [ "$n" -lt 200 ] && kill -0 "$pid" 2>/dev/null; do
            sleep 0.05
            n=$((n + 1))
        done
        if kill -0 "$pid" 2>/dev/null; then
            bad "sigterm-post: daemon did not exit after SIGTERM"
            stop_daemon
        else
            ok "sigterm-post: daemon exited on SIGTERM"
            wait "$pid" 2>/dev/null || true
            DAEMON_PID=""
            if kill -0 "$spid" 2>/dev/null; then
                bad "sigterm-post: sleeping helper still running"
            else
                ok "sigterm-post: post helper killed during shutdown"
            fi
            expect_final_text "$CASE_DIR" "Ну, эээ, завершение." "sigterm-post"
            final_state="$(daemon_state "$CASE_DIR")"
            if [ "$final_state" = "stopped" ]; then
                ok "sigterm-post: final status is stopped"
            else
                bad "sigterm-post: final status is [$final_state], expected stopped"
            fi
            log="$CASE_DIR/home/.local/state/smersh/smersh.log"
            if grep -Fq 'shutdown during post-processing' "$log"; then
                ok "sigterm-post: shutdown fallback logged"
            else
                bad "sigterm-post: shutdown fallback log missing"
            fi
            check_no_leftovers "$CASE_DIR" "sigterm-post"
        fi
    else
        bad "sigterm-post: post helper did not start"
        stop_daemon
    fi
else
    bad "sigterm-post: dictation did not start (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (n) Punctuation-only helper output: rejected, fallback with reason=invalid_output.
CASE_DIR="$TMP/case-n"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=5"
CASE_POST_HELPER="$STUBS/post_punct.sh"
CASE_TRANSCRIPT="Ну, эээ, точки."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "punctuation-output: daemon returned to idle with fallback"
    expect_final_text "$CASE_DIR" "Ну, эээ, точки." "punctuation-output"
    if [ -e "$CASE_DIR/post.marker" ]; then
        ok "punctuation-output: helper was invoked"
    else
        bad "punctuation-output: helper marker missing"
    fi
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'reason=invalid_output' "$log"; then
        ok "punctuation-output: fallback reason logged"
    else
        bad "punctuation-output: fallback reason missing from log"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "punctuation-output"
else
    bad "punctuation-output: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (o) SMERSH_POST_HELPER unset: default resolution to the bundled helper.
CASE_DIR="$TMP/case-o"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=rules" \
    "post_model=light" "post_timeout=15"
unset CASE_POST_HELPER
unset SMERSH_POST_HELPER
CASE_TRANSCRIPT="Ну, эээ, бандл."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "default-helper: transcription completed"
    expect_final_text "$CASE_DIR" "Ну, бандл." "default-helper"
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'post-processing finished' "$log"; then
        ok "default-helper: bundled helper used via default path"
    else
        bad "default-helper: post-processing did not finish via bundled helper"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "default-helper"
else
    bad "default-helper: transcription did not complete (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

if [ "$FAIL" -eq 0 ]; then
    echo "POSTPROCESS TESTS: PASS"
else
    echo "POSTPROCESS TESTS: FAIL"
fi
exit "$FAIL"
