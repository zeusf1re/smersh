#!/bin/bash
# Focused tests for R1 M1/M2: smersh-llm rule-based cleaner, llama.cpp
# provider (stub binary; no model download), provider fallback, CLI error
# handling, and async daemon integration.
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
    SMERSH_OLLAMA_URL SMERSH_CURL_BIN \
    SMERSH_TEST_REC_READY SMERSH_TEST_TRANSCRIPT SMERSH_TEST_PASTE_OUT \
    SMERSH_TEST_POST_MARKER SMERSH_TEST_POST_PIDFILE SMERSH_TEST_STDERR_MARKER \
    SMERSH_TEST_HELPER_ARGS STUB_ARGV_LOG STUB_PROMPT_COPY STUB_PROMPT_MODE_LOG \
    STUB_OUTPUT STUB_EXIT STUB_CALLED_FILE STUB_PIDFILE STUB_CHILD_PIDFILE \
    STUB_REQ_COPY STUB_REQ_MODE_LOG STUB_RESP_MODE_LOG STUB_RESPONSE_FILE \
    LLAMA_STUB_FILE

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${SMERSH_APP:-$ROOT/dist/Smersh.app}"
HELPER="$APP/Contents/Helpers/smersh-llm"
DAEMON="$APP/Contents/Helpers/smersh-daemon"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/smersh-posttest.XXXXXX")"
STUBS="$TMP/stubs"
FAIL=0
DAEMON_PID=""

# Isolate direct helper tests from the user's real model directory.
mkdir -p "$TMP/home" "$STUBS"
export HOME="$TMP/home"

ok()  { printf '  \033[32mok\033[0m   %s\n' "$*"; }
bad() { printf '  \033[31mFAIL\033[0m %s\n' "$*"; FAIL=1; }

now_ms() {
    perl -MTime::HiRes=time -e 'printf "%d\n", time() * 1000'
}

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
    rm -f "$DIRECT/out.txt" "$DIRECT/out.txt.meta" "$DIRECT/stdout.txt" "$DIRECT/stderr.txt"
    if ! "$HELPER" --provider "$provider" --model light --lang ru \
            --input "$DIRECT/in.txt" --output "$DIRECT/out.txt" \
            >"$DIRECT/stdout.txt" 2>"$DIRECT/stderr.txt"; then
        bad "helper $name: non-zero exit ($(cat "$DIRECT/stderr.txt"))"
        rm -f "$DIRECT/out.txt.meta"
        return
    fi
    if [ -s "$DIRECT/stdout.txt" ] || [ -s "$DIRECT/stderr.txt" ]; then
        bad "helper $name: unexpected stdout/stderr output"
        rm -f "$DIRECT/out.txt.meta"
        return
    fi
    if cmp -s "$DIRECT/out.txt" "$DIRECT/expected.txt"; then
        ok "helper $name"
    else
        bad "helper $name: got [$(cat "$DIRECT/out.txt")] expected [$(cat "$DIRECT/expected.txt")]"
    fi
    if [ "$provider" = "rules" ] && [ -e "$DIRECT/out.txt.meta" ]; then
        bad "helper $name: rules provider wrote metadata sidecar"
    fi
    rm -f "$DIRECT/out.txt.meta"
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

# Ollama provider writes metadata for its rules fallback.
printf '%s' "Ну, эээ, тест." > "$DIRECT/ollama.in.txt"
rm -f "$DIRECT/ollama.out.txt" "$DIRECT/ollama.out.txt.meta" "$DIRECT/ollama-expected-meta.txt"
if "$HELPER" --provider ollama --model light --lang ru \
        --input "$DIRECT/ollama.in.txt" --output "$DIRECT/ollama.out.txt" \
        >/dev/null 2>&1; then
    printf 'result=rules\nfallback=ollama_model_missing\n' > "$DIRECT/ollama-expected-meta.txt"
    if cmp -s "$DIRECT/ollama.out.txt.meta" "$DIRECT/ollama-expected-meta.txt"; then
        ok "helper ollama metadata: result=rules fallback=ollama_model_missing"
    else
        bad "helper ollama metadata mismatch [$(cat "$DIRECT/ollama.out.txt.meta" 2>/dev/null)]"
    fi
else
    bad "helper ollama metadata test failed to run"
fi
rm -f "$DIRECT/ollama.out.txt.meta"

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
# Direct llama.cpp provider tests (stub llama-completion; no real model).
# ---------------------------------------------------------------------------
LLAMA_TEST="$TMP/llama-direct"
LLM_MODELS="$TMP/llm-models"
LLM_EMPTY="$TMP/llm-models-empty"
mkdir -p "$LLAMA_TEST" "$LLM_MODELS" "$LLM_EMPTY"
: > "$LLM_MODELS/Qwen3.5-2B-Q4_K_M.gguf"
: > "$LLM_MODELS/Qwen3.5-9B-Q4_K_M.gguf"

cat > "$STUBS/llama_ok.sh" <<'EOF'
#!/bin/bash
if [ -n "${STUB_ARGV_LOG:-}" ]; then
    : > "$STUB_ARGV_LOG"
    for arg in "$@"; do
        printf '%s\n' "$arg" >> "$STUB_ARGV_LOG"
    done
fi
prompt=""
prev=""
for arg in "$@"; do
    if [ "$prev" = "-f" ]; then prompt="$arg"; fi
    prev="$arg"
done
if [ -n "${STUB_PROMPT_COPY:-}" ] && [ -n "$prompt" ] && [ -f "$prompt" ]; then
    cp "$prompt" "$STUB_PROMPT_COPY"
fi
if [ -n "${STUB_PROMPT_MODE_LOG:-}" ] && [ -n "$prompt" ] && [ -f "$prompt" ]; then
    stat -f '%Lp' "$prompt" > "$STUB_PROMPT_MODE_LOG"
fi
if [ -n "${STUB_OUTPUT+x}" ]; then
    printf '%s' "$STUB_OUTPUT"
fi
exit "${STUB_EXIT:-0}"
EOF

cat > "$STUBS/llama_raw.sh" <<'EOF'
#!/bin/bash
if [ -n "${STUB_CALLED_FILE:-}" ]; then : > "$STUB_CALLED_FILE"; fi
if [ -n "${LLAMA_STUB_FILE:-}" ] && [ -f "$LLAMA_STUB_FILE" ]; then
    cat "$LLAMA_STUB_FILE"
fi
exit "${STUB_EXIT:-0}"
EOF

cat > "$STUBS/llama_sleep.sh" <<'EOF'
#!/bin/bash
if [ -n "${STUB_CALLED_FILE:-}" ]; then : > "$STUB_CALLED_FILE"; fi
if [ -n "${STUB_PIDFILE:-}" ]; then printf '%s\n' "$$" > "$STUB_PIDFILE"; fi
exec sleep 10
EOF

cat > "$STUBS/llama_grandchild.sh" <<'EOF'
#!/bin/bash
if [ -n "${STUB_CALLED_FILE:-}" ]; then : > "$STUB_CALLED_FILE"; fi
if [ -n "${STUB_CHILD_PIDFILE:-}" ]; then
    sleep 30 &
    printf '%s\n' "$!" > "$STUB_CHILD_PIDFILE"
    wait
else
    exec sleep 30
fi
EOF
chmod +x "$STUBS/llama_ok.sh" "$STUBS/llama_raw.sh" "$STUBS/llama_sleep.sh" \
    "$STUBS/llama_grandchild.sh"

check_llama_arg() {
    local argv_file="$1" flag="$2" value="$3" name="$4"
    if grep -A1 -Fx -e "$flag" "$argv_file" 2>/dev/null | grep -Fxq -e "$value"; then
        ok "llama args: $name"
    else
        bad "llama args: missing $name ($flag $value)"
    fi
}

TRANSCRIPT_LLAMA="Ну, эээ, проверка."
EXPECTED_RULES_LLAMA="Ну, проверка."

# Success path: arguments, prompt contents, validation, cleanup, mode 600.
printf '%s' "$TRANSCRIPT_LLAMA" > "$LLAMA_TEST/in.txt"
out="$LLAMA_TEST/out.txt"
ARGV="$LLAMA_TEST/argv.txt"
PROMPT_COPY="$LLAMA_TEST/prompt.txt"
rm -f "$out" "$out.prompt" "$out.llama-out" "$out.meta" "$ARGV" "$PROMPT_COPY" \
    "$LLAMA_TEST/prompt.mode" "$LLAMA_TEST/stdout.txt" "$LLAMA_TEST/stderr.txt"
if env SMERSH_LLAMA_BIN="$STUBS/llama_ok.sh" SMERSH_LLM_MODEL_DIR="$LLM_MODELS" \
        STUB_ARGV_LOG="$ARGV" STUB_PROMPT_COPY="$PROMPT_COPY" \
        STUB_PROMPT_MODE_LOG="$LLAMA_TEST/prompt.mode" \
        STUB_OUTPUT="Очищенный текст." \
        "$HELPER" --provider llama --model light --lang ru \
        --input "$LLAMA_TEST/in.txt" --output "$out" --timeout 15 \
        >"$LLAMA_TEST/stdout.txt" 2>"$LLAMA_TEST/stderr.txt"; then
    ok "llama success: helper exit 0"
else
    bad "llama success: helper failed: $(cat "$LLAMA_TEST/stderr.txt")"
fi
printf '%s' "Очищенный текст." > "$LLAMA_TEST/expected.txt"
if cmp -s "$out" "$LLAMA_TEST/expected.txt"; then
    ok "llama success: stub transformed text written"
else
    bad "llama success: output mismatch: [$(cat "$out" 2>/dev/null)]"
fi
if [ "$(stat -f '%Lp' "$out" 2>/dev/null)" = "600" ]; then
    ok "llama success: output mode is 600"
else
    bad "llama success: output mode is [$(stat -f '%Lp' "$out" 2>/dev/null)]"
fi
if [ -s "$LLAMA_TEST/stdout.txt" ] || [ -s "$LLAMA_TEST/stderr.txt" ]; then
    bad "llama success: unexpected helper stdout/stderr"
else
    ok "llama success: helper stdout/stderr empty"
fi
if grep -Fq 'проверка' "$LLAMA_TEST/stdout.txt" "$LLAMA_TEST/stderr.txt" 2>/dev/null; then
    bad "llama success: transcript leaked to helper stdout/stderr"
else
    ok "llama success: no transcript in helper stdout/stderr"
fi
if [ ! -e "$out.prompt" ] && [ ! -e "$out.llama-out" ]; then
    ok "llama success: prompt/llama-out temp files removed"
else
    bad "llama success: prompt/llama-out temp files left behind"
fi
if [ -f "$out.meta" ] && [ "$(cat "$out.meta")" = "result=llama" ] && \
   [ "$(stat -f '%Lp' "$out.meta" 2>/dev/null)" = "600" ]; then
    ok "llama success: metadata sidecar result=llama mode 600"
else
    bad "llama success: metadata sidecar missing/wrong mode/content [$(cat "$out.meta" 2>/dev/null)]"
fi
rm -f "$out.meta"
if [ "$(cat "$LLAMA_TEST/prompt.mode" 2>/dev/null)" = "600" ]; then
    ok "llama success: prompt file mode is 600"
else
    bad "llama success: prompt file mode is [$(cat "$LLAMA_TEST/prompt.mode" 2>/dev/null)]"
fi

if [ -f "$PROMPT_COPY" ]; then
    if [ "$(head -c 18 "$PROMPT_COPY")" = "<|im_start|>system" ] && \
       grep -Fq -e '<|im_start|>user' "$PROMPT_COPY" && \
       grep -Fq -e '<|im_end|>' "$PROMPT_COPY"; then
        ok "llama prompt: ChatML system/user markers"
    else
        bad "llama prompt: missing ChatML markers"
    fi
    if grep -Fq -e "$TRANSCRIPT_LLAMA" "$PROMPT_COPY" && \
       grep -Fq -e 'редактор' "$PROMPT_COPY" && \
       grep -Fq -e 'слова-паразиты' "$PROMPT_COPY"; then
        ok "llama prompt: Russian system prompt and transcript"
    else
        bad "llama prompt: Russian system prompt or transcript missing"
    fi
    # Qwen3.5 official chat_template for enable_thinking not true renders
    # <|im_start|>assistant\n<think>\n\n</think>\n\n; llama.cpp's -f pops
    # one trailing newline, so the prompt file keeps one extra newline.
    printf '<|im_start|>assistant\n<think>\n\n</think>\n\n\n' > "$LLAMA_TEST/expected.suffix"
    suffix_bytes="$(wc -c < "$LLAMA_TEST/expected.suffix" | tr -d ' ')"
    tail -c "$suffix_bytes" "$PROMPT_COPY" > "$LLAMA_TEST/actual.suffix"
    if cmp -s "$LLAMA_TEST/expected.suffix" "$LLAMA_TEST/actual.suffix"; then
        ok "llama prompt: thinking-disabled assistant prefix with think tags"
    else
        bad "llama prompt: wrong assistant prefix (got $(od -An -tx1 "$LLAMA_TEST/actual.suffix" | tr -d '\n'))"
    fi
else
    bad "llama success: stub did not capture prompt file"
fi

if [ -f "$ARGV" ]; then
    check_llama_arg "$ARGV" "-m" "$LLM_MODELS/Qwen3.5-2B-Q4_K_M.gguf" "light model"
    check_llama_arg "$ARGV" "-f" "$out.prompt" "prompt path"
    check_llama_arg "$ARGV" "-n" "256" "bounded n_predict minimum"
    check_llama_arg "$ARGV" "-c" "8192" "context size"
    check_llama_arg "$ARGV" "--temp" "0" "temperature 0"
    check_llama_arg "$ARGV" "--top-k" "1" "top-k 1"
    check_llama_arg "$ARGV" "--top-p" "1" "top-p 1"
    check_llama_arg "$ARGV" "-co" "off" "color off"
    check_llama_arg "$ARGV" "-lv" "0" "verbosity 0"
    for flag in --offline --no-escape -no-cnv --no-display-prompt --no-perf; do
        if grep -Fxq -e "$flag" "$ARGV"; then
            ok "llama args: $flag"
        else
            bad "llama args: missing $flag"
        fi
    done
    if grep -Fq -e "$TRANSCRIPT_LLAMA" "$ARGV"; then
        bad "llama args: transcript leaked into argv"
    else
        ok "llama args: no transcript in argv"
    fi
else
    bad "llama success: stub did not log argv"
fi

# Success with smart preset and lang=en (English system prompt + 9B model).
printf '%s' 'uh, hello world' > "$LLAMA_TEST/in-en.txt"
out_en="$LLAMA_TEST/out-en.txt"
ARGV_EN="$LLAMA_TEST/argv-en.txt"
PROMPT_EN="$LLAMA_TEST/prompt-en.txt"
rm -f "$out_en" "$out_en.prompt" "$out_en.llama-out" "$out_en.meta" \
    "$ARGV_EN" "$PROMPT_EN"
if env SMERSH_LLAMA_BIN="$STUBS/llama_ok.sh" SMERSH_LLM_MODEL_DIR="$LLM_MODELS" \
        STUB_ARGV_LOG="$ARGV_EN" STUB_PROMPT_COPY="$PROMPT_EN" \
        STUB_OUTPUT="Hello world." \
        "$HELPER" --provider llama --model smart --lang en \
        --input "$LLAMA_TEST/in-en.txt" --output "$out_en" --timeout 15 \
        >"$LLAMA_TEST/stdout-en.txt" 2>"$LLAMA_TEST/stderr-en.txt"; then
    ok "llama smart/en: helper exit 0"
else
    bad "llama smart/en: helper failed"
fi
printf '%s' "Hello world." > "$LLAMA_TEST/expected-en.txt"
if cmp -s "$out_en" "$LLAMA_TEST/expected-en.txt" && \
   [ ! -e "$out_en.prompt" ] && [ ! -e "$out_en.llama-out" ]; then
    ok "llama smart/en: output matches and temp files removed"
else
    bad "llama smart/en: output mismatch or temp files left"
fi
if [ -f "$out_en.meta" ] && [ "$(cat "$out_en.meta")" = "result=llama" ]; then
    ok "llama smart/en: metadata sidecar result=llama"
else
    bad "llama smart/en: metadata sidecar missing or wrong"
fi
rm -f "$out_en.meta"
if grep -Fq -e 'editor of spoken text' "$PROMPT_EN" 2>/dev/null && \
   grep -Fq -e 'filler words' "$PROMPT_EN" 2>/dev/null && \
   ! grep -Fq -e 'редактор' "$PROMPT_EN" 2>/dev/null; then
    ok "llama smart/en: English system prompt"
else
    bad "llama smart/en: wrong system prompt language"
fi
if [ -f "$ARGV_EN" ]; then
    check_llama_arg "$ARGV_EN" "-m" "$LLM_MODELS/Qwen3.5-9B-Q4_K_M.gguf" "smart model"
else
    bad "llama smart/en: stub did not log argv"
fi

check_llama_fallback() {
    local name="$1" input="$2" expected="$3" stub="$4" model_dir="$5" expected_reason="$6"
    shift 6
    local in="$LLAMA_TEST/fb-in.txt" out="$LLAMA_TEST/fb-out.txt"
    local marker="$LLAMA_TEST/called.txt"
    printf '%s' "$input" > "$in"
    printf '%s' "$expected" > "$LLAMA_TEST/fb-expected.txt"
    printf 'result=rules\nfallback=%s\n' "$expected_reason" > "$LLAMA_TEST/fb-expected-meta.txt"
    rm -f "$out" "$out.prompt" "$out.llama-out" "$out.meta" "$marker" \
        "$LLAMA_TEST/fb-stdout.txt" "$LLAMA_TEST/fb-stderr.txt"
    if ! env SMERSH_LLAMA_BIN="$stub" SMERSH_LLM_MODEL_DIR="$model_dir" \
            STUB_CALLED_FILE="$marker" "$@" \
            "$HELPER" --provider llama --model light --lang ru \
            --input "$in" --output "$out" --timeout 15 \
            >"$LLAMA_TEST/fb-stdout.txt" 2>"$LLAMA_TEST/fb-stderr.txt"; then
        bad "llama fallback $name: non-zero exit"
        rm -f "$out.meta"
        return
    fi
    if [ -s "$LLAMA_TEST/fb-stdout.txt" ] || [ -s "$LLAMA_TEST/fb-stderr.txt" ]; then
        bad "llama fallback $name: unexpected helper stdout/stderr"
    elif ! cmp -s "$out" "$LLAMA_TEST/fb-expected.txt"; then
        bad "llama fallback $name: got [$(cat "$out" 2>/dev/null)] expected [$expected]"
    elif [ -e "$out.prompt" ] || [ -e "$out.llama-out" ]; then
        bad "llama fallback $name: temp files left behind"
    elif [ ! -f "$out.meta" ] || ! cmp -s "$out.meta" "$LLAMA_TEST/fb-expected-meta.txt"; then
        bad "llama fallback $name: metadata mismatch [$(cat "$out.meta" 2>/dev/null)] expected reason=$expected_reason"
    else
        ok "llama fallback $name (reason=$expected_reason)"
    fi
    rm -f "$out.meta"
}

check_llama_fallback "missing model" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_EMPTY" "model_missing"
if [ -e "$LLAMA_TEST/called.txt" ]; then
    bad "llama fallback missing model: stub was spawned"
else
    ok "llama fallback missing model: stub not spawned"
fi

check_llama_fallback "missing llama binary" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$LLAMA_TEST/no-such-llama" "$LLM_MODELS" "bin_missing"
if [ -e "$LLAMA_TEST/called.txt" ]; then
    bad "llama fallback missing binary: stub was spawned"
else
    ok "llama fallback missing binary: stub not spawned"
fi

check_llama_fallback "stub nonzero exit" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "exit_nonzero" STUB_EXIT=1

check_llama_fallback "empty output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "empty_output"

printf '   \n\t  ' > "$LLAMA_TEST/ws-out.txt"
check_llama_fallback "whitespace output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "empty_output" \
    LLAMA_STUB_FILE="$LLAMA_TEST/ws-out.txt"

printf 'ok \377\376 text' > "$LLAMA_TEST/badutf8-out.txt"
check_llama_fallback "invalid UTF-8 output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "invalid_output" \
    LLAMA_STUB_FILE="$LLAMA_TEST/badutf8-out.txt"

printf 'bad\000output' > "$LLAMA_TEST/nul-out.txt"
check_llama_fallback "embedded NUL output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "invalid_output" \
    LLAMA_STUB_FILE="$LLAMA_TEST/nul-out.txt"

printf '%s' '<|im_start|>assistant\nпривет<|im_end|>' > "$LLAMA_TEST/template-out.txt"
check_llama_fallback "template artifact output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "artifact" \
    LLAMA_STUB_FILE="$LLAMA_TEST/template-out.txt"

printf '%s' '<think>думаю</think>привет' > "$LLAMA_TEST/think-out.txt"
check_llama_fallback "thinking artifact output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "artifact" \
    LLAMA_STUB_FILE="$LLAMA_TEST/think-out.txt"

printf '%s' '```\nпривет\n```' > "$LLAMA_TEST/fence-out.txt"
check_llama_fallback "markdown fence output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "artifact" \
    LLAMA_STUB_FILE="$LLAMA_TEST/fence-out.txt"

head -c 4096 /dev/zero | tr '\0' 'x' > "$LLAMA_TEST/long-out.txt"
check_llama_fallback "absurdly long output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "too_long" \
    LLAMA_STUB_FILE="$LLAMA_TEST/long-out.txt"

printf '%s' '... !!!' > "$LLAMA_TEST/punct-out.txt"
check_llama_fallback "no letter or digit output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "invalid_output" \
    LLAMA_STUB_FILE="$LLAMA_TEST/punct-out.txt"

printf '%s' '___' > "$LLAMA_TEST/underscore-out.txt"
check_llama_fallback "underscore-only output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "invalid_output" \
    LLAMA_STUB_FILE="$LLAMA_TEST/underscore-out.txt"

printf '%s' '___ ...' > "$LLAMA_TEST/underscore-punct-out.txt"
check_llama_fallback "underscore and punctuation output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "invalid_output" \
    LLAMA_STUB_FILE="$LLAMA_TEST/underscore-punct-out.txt"

# Trailer-only output (with or without surrounding whitespace) must not be
# accepted as literal "[end of text]": it collapses to empty_output.
printf '%s' ' [end of text]' > "$LLAMA_TEST/eog-only-out.txt"
check_llama_fallback "trailer-only output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "empty_output" \
    LLAMA_STUB_FILE="$LLAMA_TEST/eog-only-out.txt"

printf '  \n\t [end of text]\n\n' > "$LLAMA_TEST/eog-only-ws-out.txt"
check_llama_fallback "whitespace-padded trailer-only output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "empty_output" \
    LLAMA_STUB_FILE="$LLAMA_TEST/eog-only-ws-out.txt"

printf '%s' ' [end of text] [end of text]' > "$LLAMA_TEST/eog-only-multi-out.txt"
check_llama_fallback "repeated trailer-only output" "$TRANSCRIPT_LLAMA" "$EXPECTED_RULES_LLAMA" \
    "$STUBS/llama_raw.sh" "$LLM_MODELS" "empty_output" \
    LLAMA_STUB_FILE="$LLAMA_TEST/eog-only-multi-out.txt"


# Inputs at or above 64 bytes need output at least input_len/4 bytes long.
LONG_SHORT_IN="Ну, эээ, это длинный надиктованный текст для проверки короткого ответа модели."
LONG_SHORT_RULES="Ну, это длинный надиктованный текст для проверки короткого ответа модели."
check_llama_fallback "short output for long input" "$LONG_SHORT_IN" "$LONG_SHORT_RULES" \
    "$STUBS/llama_ok.sh" "$LLM_MODELS" "too_short" STUB_OUTPUT="Да."

# Input over the 8000-byte LLM cap falls back to rules without spawning llama.
LONG_IN="$LLAMA_TEST/long-in.txt"
LONG_OUT="$LLAMA_TEST/long-out.txt"
LONG_RULES_OUT="$LLAMA_TEST/long-expected.txt"
LONG_MARKER="$LLAMA_TEST/long.called"
: > "$LONG_IN"
while [ "$(wc -c < "$LONG_IN" | tr -d ' ')" -le 8000 ]; do
    printf 'Это длинный текст для проверки ограничения ввода. ' >> "$LONG_IN"
done
rm -f "$LONG_OUT" "$LONG_OUT.prompt" "$LONG_OUT.llama-out" "$LONG_OUT.meta" \
    "$LONG_RULES_OUT" "$LONG_MARKER" "$LLAMA_TEST/long.stdout" "$LLAMA_TEST/long.stderr"
if "$HELPER" --provider rules --model light --lang ru \
        --input "$LONG_IN" --output "$LONG_RULES_OUT" >/dev/null 2>&1 && \
   env SMERSH_LLAMA_BIN="$STUBS/llama_raw.sh" SMERSH_LLM_MODEL_DIR="$LLM_MODELS" \
        STUB_CALLED_FILE="$LONG_MARKER" \
        "$HELPER" --provider llama --model light --lang ru \
        --input "$LONG_IN" --output "$LONG_OUT" --timeout 15 \
        >"$LLAMA_TEST/long.stdout" 2>"$LLAMA_TEST/long.stderr"; then
    printf 'result=rules\nfallback=input_too_long\n' > "$LLAMA_TEST/long-expected-meta.txt"
    if [ -s "$LLAMA_TEST/long.stdout" ] || [ -s "$LLAMA_TEST/long.stderr" ]; then
        bad "llama fallback long input: unexpected helper stdout/stderr"
    elif ! cmp -s "$LONG_OUT" "$LONG_RULES_OUT"; then
        bad "llama fallback long input: output mismatch"
    elif [ -e "$LONG_MARKER" ]; then
        bad "llama fallback long input: llama stub was spawned"
    elif [ -e "$LONG_OUT.prompt" ] || [ -e "$LONG_OUT.llama-out" ]; then
        bad "llama fallback long input: temp files left behind"
    elif [ ! -f "$LONG_OUT.meta" ] || ! cmp -s "$LONG_OUT.meta" "$LLAMA_TEST/long-expected-meta.txt"; then
        bad "llama fallback long input: metadata mismatch [$(cat "$LONG_OUT.meta" 2>/dev/null)]"
    else
        ok "llama fallback long input over 8000-byte cap -> rules (reason=input_too_long)"
    fi
else
    bad "llama fallback long input: helper failed"
fi
rm -f "$LONG_OUT.meta"

# Accepted LLM output is only trimmed at the outer edges.
printf '  привет  \n' > "$LLAMA_TEST/trim-out.txt"
TRIM_OUT="$LLAMA_TEST/trim-result.txt"
rm -f "$TRIM_OUT" "$TRIM_OUT.prompt" "$TRIM_OUT.llama-out" "$TRIM_OUT.meta" "$LLAMA_TEST/trim.stdout" "$LLAMA_TEST/trim.stderr"
if env SMERSH_LLAMA_BIN="$STUBS/llama_raw.sh" SMERSH_LLM_MODEL_DIR="$LLM_MODELS" \
        LLAMA_STUB_FILE="$LLAMA_TEST/trim-out.txt" \
        "$HELPER" --provider llama --model light --lang ru \
        --input "$LLAMA_TEST/in.txt" --output "$TRIM_OUT" --timeout 15 \
        >"$LLAMA_TEST/trim.stdout" 2>"$LLAMA_TEST/trim.stderr"; then
    printf '%s' 'привет' > "$LLAMA_TEST/trim-expected.txt"
    if cmp -s "$TRIM_OUT" "$LLAMA_TEST/trim-expected.txt" && \
       [ ! -e "$TRIM_OUT.prompt" ] && [ ! -e "$TRIM_OUT.llama-out" ]; then
        ok "llama output: outer whitespace trimmed, temp files removed"
    else
        bad "llama output: trim mismatch [$(cat "$TRIM_OUT" 2>/dev/null)]"
    fi
    if [ -f "$TRIM_OUT.meta" ] && [ "$(cat "$TRIM_OUT.meta")" = "result=llama" ]; then
        ok "llama output: metadata sidecar result=llama"
    else
        bad "llama output: metadata sidecar missing or wrong"
    fi
    rm -f "$TRIM_OUT.meta"
else
    bad "llama output: trim test failed"
fi

# llama-completion in -no-cnv mode appends an EOG trailer token
# " [end of text]"; the helper strips only trailing exact trailer(s) before
# validation, keeping unrelated/mid-text bracket text intact.
printf 'Очищенное предложение. [end of text]\n\n' > "$LLAMA_TEST/eog-out.txt"
EOG_OUT="$LLAMA_TEST/eog-result.txt"
rm -f "$EOG_OUT" "$EOG_OUT.prompt" "$EOG_OUT.llama-out" "$EOG_OUT.meta" \
    "$LLAMA_TEST/eog.stdout" "$LLAMA_TEST/eog.stderr"
if env SMERSH_LLAMA_BIN="$STUBS/llama_raw.sh" SMERSH_LLM_MODEL_DIR="$LLM_MODELS" \
        LLAMA_STUB_FILE="$LLAMA_TEST/eog-out.txt" \
        "$HELPER" --provider llama --model light --lang ru \
        --input "$LLAMA_TEST/in.txt" --output "$EOG_OUT" --timeout 15 \
        >"$LLAMA_TEST/eog.stdout" 2>"$LLAMA_TEST/eog.stderr"; then
    printf '%s' 'Очищенное предложение.' > "$LLAMA_TEST/eog-expected.txt"
    if cmp -s "$EOG_OUT" "$LLAMA_TEST/eog-expected.txt" && \
       [ ! -e "$EOG_OUT.prompt" ] && [ ! -e "$EOG_OUT.llama-out" ]; then
        ok "llama output: trailing [end of text] trailer stripped"
    else
        bad "llama output: trailer strip mismatch [$(cat "$EOG_OUT" 2>/dev/null)]"
    fi
    if [ -f "$EOG_OUT.meta" ] && [ "$(cat "$EOG_OUT.meta")" = "result=llama" ]; then
        ok "llama output: trailer strip metadata result=llama"
    else
        bad "llama output: trailer strip metadata missing or wrong [$(cat "$EOG_OUT.meta" 2>/dev/null)]"
    fi
else
    bad "llama output: trailer strip test failed"
fi
rm -f "$EOG_OUT.meta"

printf 'Текст [end of text] в середине.' > "$LLAMA_TEST/eog-mid-out.txt"
EOG_MID_OUT="$LLAMA_TEST/eog-mid-result.txt"
rm -f "$EOG_MID_OUT" "$EOG_MID_OUT.prompt" "$EOG_MID_OUT.llama-out" "$EOG_MID_OUT.meta" \
    "$LLAMA_TEST/eog-mid.stdout" "$LLAMA_TEST/eog-mid.stderr"
if env SMERSH_LLAMA_BIN="$STUBS/llama_raw.sh" SMERSH_LLM_MODEL_DIR="$LLM_MODELS" \
        LLAMA_STUB_FILE="$LLAMA_TEST/eog-mid-out.txt" \
        "$HELPER" --provider llama --model light --lang ru \
        --input "$LLAMA_TEST/in.txt" --output "$EOG_MID_OUT" --timeout 15 \
        >"$LLAMA_TEST/eog-mid.stdout" 2>"$LLAMA_TEST/eog-mid.stderr"; then
    if cmp -s "$EOG_MID_OUT" "$LLAMA_TEST/eog-mid-out.txt"; then
        ok "llama output: mid-text [end of text] is not stripped"
    else
        bad "llama output: mid-text bracket text changed [$(cat "$EOG_MID_OUT" 2>/dev/null)]"
    fi
else
    bad "llama output: mid-text bracket test failed"
fi
rm -f "$EOG_MID_OUT.meta"

# Repeated trailing exact trailers are all stripped.
printf 'Очищенное предложение. [end of text]  [end of text]\n' > "$LLAMA_TEST/eog-multi-out.txt"
EOG_MULTI_OUT="$LLAMA_TEST/eog-multi-result.txt"
rm -f "$EOG_MULTI_OUT" "$EOG_MULTI_OUT.prompt" "$EOG_MULTI_OUT.llama-out" \
    "$EOG_MULTI_OUT.meta" "$LLAMA_TEST/eog-multi.stdout" "$LLAMA_TEST/eog-multi.stderr"
if env SMERSH_LLAMA_BIN="$STUBS/llama_raw.sh" SMERSH_LLM_MODEL_DIR="$LLM_MODELS" \
        LLAMA_STUB_FILE="$LLAMA_TEST/eog-multi-out.txt" \
        "$HELPER" --provider llama --model light --lang ru \
        --input "$LLAMA_TEST/in.txt" --output "$EOG_MULTI_OUT" --timeout 15 \
        >"$LLAMA_TEST/eog-multi.stdout" 2>"$LLAMA_TEST/eog-multi.stderr"; then
    printf '%s' 'Очищенное предложение.' > "$LLAMA_TEST/eog-multi-expected.txt"
    if cmp -s "$EOG_MULTI_OUT" "$LLAMA_TEST/eog-multi-expected.txt" && \
       [ ! -e "$EOG_MULTI_OUT.prompt" ] && [ ! -e "$EOG_MULTI_OUT.llama-out" ]; then
        ok "llama output: repeated [end of text] trailers stripped"
    else
        bad "llama output: repeated trailer strip mismatch [$(cat "$EOG_MULTI_OUT" 2>/dev/null)]"
    fi
    if [ -f "$EOG_MULTI_OUT.meta" ] && [ "$(cat "$EOG_MULTI_OUT.meta")" = "result=llama" ]; then
        ok "llama output: repeated trailer strip metadata result=llama"
    else
        bad "llama output: repeated trailer strip metadata missing or wrong [$(cat "$EOG_MULTI_OUT.meta" 2>/dev/null)]"
    fi
else
    bad "llama output: repeated trailer strip test failed"
fi
rm -f "$EOG_MULTI_OUT.meta"

# Default binary resolution: llama-completion beside the helper executable.
SIBLING_DIR="$LLAMA_TEST/sibling"
mkdir -p "$SIBLING_DIR"
cp "$HELPER" "$SIBLING_DIR/smersh-llm"
cp "$STUBS/llama_ok.sh" "$SIBLING_DIR/llama-completion"
chmod +x "$SIBLING_DIR/smersh-llm" "$SIBLING_DIR/llama-completion"
SIBLING_OUT="$LLAMA_TEST/sibling-out.txt"
rm -f "$SIBLING_OUT" "$SIBLING_OUT.prompt" "$SIBLING_OUT.llama-out" "$SIBLING_OUT.meta"
if env SMERSH_LLM_MODEL_DIR="$LLM_MODELS" STUB_OUTPUT="Соседний helper." \
        "$SIBLING_DIR/smersh-llm" --provider llama --model light --lang ru \
        --input "$LLAMA_TEST/in.txt" --output "$SIBLING_OUT" --timeout 15 \
        >"$LLAMA_TEST/sibling.stdout" 2>"$LLAMA_TEST/sibling.stderr"; then
    printf '%s' 'Соседний helper.' > "$LLAMA_TEST/sibling-expected.txt"
    if cmp -s "$SIBLING_OUT" "$LLAMA_TEST/sibling-expected.txt" && \
       [ ! -e "$SIBLING_OUT.prompt" ] && [ ! -e "$SIBLING_OUT.llama-out" ]; then
        ok "llama default: sibling llama-completion resolved"
    else
        bad "llama default: sibling llama-completion output mismatch"
    fi
else
    bad "llama default: sibling llama-completion test failed"
fi
rm -f "$SIBLING_OUT.meta"

# Timeout: internal timeout kills the llama child and falls back to rules.
TIMEOUT_OUT="$LLAMA_TEST/timeout-out.txt"
TIMEOUT_EXPECTED="$LLAMA_TEST/timeout-expected.txt"
TIMEOUT_PID="$LLAMA_TEST/timeout.pid"
TIMEOUT_MARKER="$LLAMA_TEST/timeout.called"
printf '%s' "$EXPECTED_RULES_LLAMA" > "$TIMEOUT_EXPECTED"
rm -f "$TIMEOUT_OUT" "$TIMEOUT_OUT.prompt" "$TIMEOUT_OUT.llama-out" "$TIMEOUT_OUT.meta" \
    "$TIMEOUT_PID" "$TIMEOUT_MARKER" "$LLAMA_TEST/timeout.stdout" "$LLAMA_TEST/timeout.stderr"
start_ts="$(date +%s)"
if env SMERSH_LLAMA_BIN="$STUBS/llama_sleep.sh" SMERSH_LLM_MODEL_DIR="$LLM_MODELS" \
        STUB_PIDFILE="$TIMEOUT_PID" STUB_CALLED_FILE="$TIMEOUT_MARKER" \
        "$HELPER" --provider llama --model light --lang ru \
        --input "$LLAMA_TEST/in.txt" --output "$TIMEOUT_OUT" --timeout 2 \
        >"$LLAMA_TEST/timeout.stdout" 2>"$LLAMA_TEST/timeout.stderr"; then
    end_ts="$(date +%s)"
    elapsed=$((end_ts - start_ts))
    ok "llama timeout: helper exit 0 after ${elapsed}s"
    if cmp -s "$TIMEOUT_OUT" "$TIMEOUT_EXPECTED"; then
        ok "llama timeout: rules fallback output"
    else
        bad "llama timeout: wrong fallback output [$(cat "$TIMEOUT_OUT" 2>/dev/null)]"
    fi
    if [ -s "$TIMEOUT_PID" ]; then
        spid="$(tr -d '[:space:]' < "$TIMEOUT_PID")"
        if kill -0 "$spid" 2>/dev/null; then
            bad "llama timeout: llama child $spid still running"
        else
            ok "llama timeout: llama child killed"
        fi
    else
        bad "llama timeout: stub did not record pid"
    fi
    if [ -f "$TIMEOUT_OUT.meta" ] && \
       [ "$(cat "$TIMEOUT_OUT.meta")" = "result=rules"$'\n'"fallback=timeout" ]; then
        ok "llama timeout: metadata sidecar fallback=timeout"
    else
        bad "llama timeout: metadata sidecar missing or wrong"
    fi
    rm -f "$TIMEOUT_OUT.meta"
    if [ "$elapsed" -le 5 ]; then
        ok "llama timeout: completed quickly"
    else
        bad "llama timeout: took ${elapsed}s (internal timeout not enforced)"
    fi
    if [ ! -e "$TIMEOUT_OUT.prompt" ] && [ ! -e "$TIMEOUT_OUT.llama-out" ]; then
        ok "llama timeout: prompt/llama-out temp files removed"
    else
        bad "llama timeout: temp files left behind"
    fi
    if [ -s "$LLAMA_TEST/timeout.stdout" ] || [ -s "$LLAMA_TEST/timeout.stderr" ]; then
        bad "llama timeout: unexpected helper stdout/stderr"
    else
        ok "llama timeout: helper stdout/stderr empty"
    fi
else
    bad "llama timeout: helper exited non-zero"
fi
if [ -e "$TIMEOUT_MARKER" ]; then
    ok "llama timeout: timeout stub was spawned"
else
    bad "llama timeout: timeout stub was not spawned"
fi

# Timeout=1 helper/daemon race: with a 1 s daemon post_timeout the helper's
# internal llama budget is 75% (~750 ms), so it kills the sleeping child, writes
# rules fallback + metadata, and exits 0 in under ~2 s.
TIMEOUT1_OUT="$LLAMA_TEST/timeout1-out.txt"
TIMEOUT1_EXPECTED="$LLAMA_TEST/timeout1-expected.txt"
TIMEOUT1_PID="$LLAMA_TEST/timeout1.pid"
TIMEOUT1_MARKER="$LLAMA_TEST/timeout1.called"
printf '%s' "$EXPECTED_RULES_LLAMA" > "$TIMEOUT1_EXPECTED"
rm -f "$TIMEOUT1_OUT" "$TIMEOUT1_OUT.prompt" "$TIMEOUT1_OUT.llama-out" \
    "$TIMEOUT1_OUT.meta" "$TIMEOUT1_PID" "$TIMEOUT1_MARKER" \
    "$LLAMA_TEST/timeout1.stdout" "$LLAMA_TEST/timeout1.stderr"
start_ms="$(now_ms)"
if env SMERSH_LLAMA_BIN="$STUBS/llama_sleep.sh" SMERSH_LLM_MODEL_DIR="$LLM_MODELS" \
        STUB_PIDFILE="$TIMEOUT1_PID" STUB_CALLED_FILE="$TIMEOUT1_MARKER" \
        "$HELPER" --provider llama --model light --lang ru \
        --input "$LLAMA_TEST/in.txt" --output "$TIMEOUT1_OUT" --timeout 1 \
        >"$LLAMA_TEST/timeout1.stdout" 2>"$LLAMA_TEST/timeout1.stderr"; then
    end_ms="$(now_ms)"
    elapsed_ms=$((end_ms - start_ms))
    ok "llama timeout=1: helper exit 0 in ${elapsed_ms}ms"
    if [ "$elapsed_ms" -lt 2000 ]; then
        ok "llama timeout=1: completed in ${elapsed_ms}ms (<2000ms)"
    else
        bad "llama timeout=1: took ${elapsed_ms}ms (expected <2000ms)"
    fi
    if cmp -s "$TIMEOUT1_OUT" "$TIMEOUT1_EXPECTED"; then
        ok "llama timeout=1: rules fallback output"
    else
        bad "llama timeout=1: wrong fallback output [$(cat "$TIMEOUT1_OUT" 2>/dev/null)]"
    fi
    if [ -s "$TIMEOUT1_PID" ]; then
        spid="$(tr -d '[:space:]' < "$TIMEOUT1_PID")"
        if kill -0 "$spid" 2>/dev/null; then
            bad "llama timeout=1: llama child $spid still running"
        else
            ok "llama timeout=1: llama child killed"
        fi
    else
        bad "llama timeout=1: stub did not record pid"
    fi
    if [ -f "$TIMEOUT1_OUT.meta" ] && \
       [ "$(cat "$TIMEOUT1_OUT.meta")" = "result=rules"$'\n'"fallback=timeout" ]; then
        ok "llama timeout=1: metadata sidecar result=rules fallback=timeout"
    else
        bad "llama timeout=1: metadata sidecar missing or wrong [$(cat "$TIMEOUT1_OUT.meta" 2>/dev/null)]"
    fi
    rm -f "$TIMEOUT1_OUT.meta"
    if [ ! -e "$TIMEOUT1_OUT.prompt" ] && [ ! -e "$TIMEOUT1_OUT.llama-out" ]; then
        ok "llama timeout=1: prompt/llama-out temp files removed"
    else
        bad "llama timeout=1: temp files left behind"
    fi
    if [ -s "$LLAMA_TEST/timeout1.stdout" ] || [ -s "$LLAMA_TEST/timeout1.stderr" ]; then
        bad "llama timeout=1: unexpected helper stdout/stderr"
    else
        ok "llama timeout=1: helper stdout/stderr empty"
    fi
else
    bad "llama timeout=1: helper exited non-zero"
fi
if [ -e "$TIMEOUT1_MARKER" ]; then
    ok "llama timeout=1: timeout stub was spawned"
else
    bad "llama timeout=1: timeout stub was not spawned"
fi

if find "$TMP" \( -name '*.prompt' -o -name '*.llama-out' -o -name '*.meta' \) 2>/dev/null | grep -q .; then
    bad "llama direct: temp/meta files left behind"
else
    ok "llama direct: no .prompt/.llama-out/.meta temp files left"
fi
if pgrep -f "$STUBS/llama" >/dev/null 2>&1; then
    bad "llama direct: leftover llama stub process"
else
    ok "llama direct: no leftover llama stub processes"
fi

# ---------------------------------------------------------------------------
# Direct Ollama provider tests (stub curl binary; no real Ollama server).
# ---------------------------------------------------------------------------
OLLAMA_TEST="$TMP/ollama-direct"
mkdir -p "$OLLAMA_TEST"

cat > "$STUBS/curl_ok.sh" <<'EOF'
#!/bin/bash
if [ -n "${STUB_ARGV_LOG:-}" ]; then
    : > "$STUB_ARGV_LOG"
    for arg in "$@"; do
        printf '%s\n' "$arg" >> "$STUB_ARGV_LOG"
    done
fi
req=""
for arg in "$@"; do
    case "$arg" in
        @*) req="${arg#@}" ;;
    esac
done
if [ -n "${STUB_REQ_COPY:-}" ] && [ -n "$req" ] && [ -f "$req" ]; then
    cp "$req" "$STUB_REQ_COPY"
fi
if [ -n "${STUB_REQ_MODE_LOG:-}" ] && [ -n "$req" ] && [ -f "$req" ]; then
    stat -f '%Lp' "$req" > "$STUB_REQ_MODE_LOG"
fi
if [ -n "${STUB_RESP_MODE_LOG:-}" ]; then
    resp_path="$(lsof -a -p $$ -d 1 -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)"
    if [ -n "$resp_path" ] && [ -e "$resp_path" ]; then
        stat -f '%Lp' "$resp_path" > "$STUB_RESP_MODE_LOG"
    fi
fi
if [ -n "${STUB_CALLED_FILE:-}" ]; then : > "$STUB_CALLED_FILE"; fi
if [ -n "${STUB_RESPONSE_FILE:-}" ] && [ -f "$STUB_RESPONSE_FILE" ]; then
    cat "$STUB_RESPONSE_FILE"
elif [ -n "${STUB_OUTPUT+x}" ]; then
    printf '%s' "$STUB_OUTPUT"
fi
exit "${STUB_EXIT:-0}"
EOF

cat > "$STUBS/curl_sleep.sh" <<'EOF'
#!/bin/bash
if [ -n "${STUB_CALLED_FILE:-}" ]; then : > "$STUB_CALLED_FILE"; fi
if [ -n "${STUB_PIDFILE:-}" ]; then printf '%s\n' "$$" > "$STUB_PIDFILE"; fi
if [ -n "${STUB_ARGV_LOG:-}" ]; then
    : > "$STUB_ARGV_LOG"
    for arg in "$@"; do
        printf '%s\n' "$arg" >> "$STUB_ARGV_LOG"
    done
fi
exec sleep 30
EOF
chmod +x "$STUBS/curl_ok.sh" "$STUBS/curl_sleep.sh"

TRANSCRIPT_OLLAMA="Ну, эээ, проверка."
EXPECTED_OLLAMA_RULES="Ну, проверка."
MODEL_128="$(head -c 128 /dev/zero | tr '\0' 'a')"
MODEL_129="$(head -c 129 /dev/zero | tr '\0' 'a')"

check_ollama_arg() {
    local argv_file="$1" flag="$2" value="$3" name="$4"
    if grep -A1 -Fx -e "$flag" "$argv_file" 2>/dev/null | grep -Fxq -e "$value"; then
        ok "ollama args: $name"
    else
        bad "ollama args: missing $name ($flag $value)"
    fi
}

# Success path: curl argv, request JSON, modes, output cleanup and metadata.
printf '%s' "$TRANSCRIPT_OLLAMA" > "$OLLAMA_TEST/in.txt"
out="$OLLAMA_TEST/out.txt"
ARGV="$OLLAMA_TEST/argv.txt"
REQ_COPY="$OLLAMA_TEST/req.json"
rm -f "$out" "$out.ollama-req" "$out.ollama-resp" "$out.meta" "$ARGV" \
    "$REQ_COPY" "$OLLAMA_TEST/req.mode" "$OLLAMA_TEST/resp.mode" \
    "$OLLAMA_TEST/called.txt" "$OLLAMA_TEST/stdout.txt" "$OLLAMA_TEST/stderr.txt"
if env SMERSH_CURL_BIN="$STUBS/curl_ok.sh" \
        SMERSH_OLLAMA_URL="http://127.0.0.1:11434" \
        STUB_ARGV_LOG="$ARGV" STUB_REQ_COPY="$REQ_COPY" \
        STUB_REQ_MODE_LOG="$OLLAMA_TEST/req.mode" \
        STUB_RESP_MODE_LOG="$OLLAMA_TEST/resp.mode" \
        STUB_CALLED_FILE="$OLLAMA_TEST/called.txt" \
        STUB_OUTPUT='{"model":"qwen3:8b","message":{"role":"assistant","content":"Очищенный текст."},"done":true}' \
        "$HELPER" --provider ollama --model light --lang ru \
        --input "$OLLAMA_TEST/in.txt" --output "$out" --timeout 15 \
        --ollama-model qwen3:8b \
        >"$OLLAMA_TEST/stdout.txt" 2>"$OLLAMA_TEST/stderr.txt"; then
    ok "ollama success: helper exit 0"
else
    bad "ollama success: helper failed: $(cat "$OLLAMA_TEST/stderr.txt")"
fi
printf '%s' 'Очищенный текст.' > "$OLLAMA_TEST/expected.txt"
if cmp -s "$out" "$OLLAMA_TEST/expected.txt"; then
    ok "ollama success: response content written"
else
    bad "ollama success: output mismatch: [$(cat "$out" 2>/dev/null)]"
fi
if [ "$(stat -f '%Lp' "$out" 2>/dev/null)" = "600" ]; then
    ok "ollama success: output mode is 600"
else
    bad "ollama success: output mode is [$(stat -f '%Lp' "$out" 2>/dev/null)]"
fi
if [ -s "$OLLAMA_TEST/stdout.txt" ] || [ -s "$OLLAMA_TEST/stderr.txt" ]; then
    bad "ollama success: unexpected helper stdout/stderr"
else
    ok "ollama success: helper stdout/stderr empty"
fi
if grep -Fq "$TRANSCRIPT_OLLAMA" "$OLLAMA_TEST/stdout.txt" "$OLLAMA_TEST/stderr.txt" \
        "$ARGV" 2>/dev/null; then
    bad "ollama success: transcript leaked to argv/stdout/stderr"
else
    ok "ollama success: no transcript in argv/stdout/stderr"
fi
if [ ! -e "$out.ollama-req" ] && [ ! -e "$out.ollama-resp" ]; then
    ok "ollama success: request/response temp files removed"
else
    bad "ollama success: request/response temp files left behind"
fi
if [ -f "$out.meta" ] && [ "$(cat "$out.meta")" = "result=ollama" ] && \
   [ "$(stat -f '%Lp' "$out.meta" 2>/dev/null)" = "600" ]; then
    ok "ollama success: metadata sidecar result=ollama mode 600"
else
    bad "ollama success: metadata sidecar missing/wrong [$(cat "$out.meta" 2>/dev/null)]"
fi
rm -f "$out.meta"
if [ "$(cat "$OLLAMA_TEST/req.mode" 2>/dev/null)" = "600" ]; then
    ok "ollama success: request file mode is 600"
else
    bad "ollama success: request file mode is [$(cat "$OLLAMA_TEST/req.mode" 2>/dev/null)]"
fi
if [ "$(cat "$OLLAMA_TEST/resp.mode" 2>/dev/null)" = "600" ]; then
    ok "ollama success: response file mode is 600"
else
    bad "ollama success: response file mode is [$(cat "$OLLAMA_TEST/resp.mode" 2>/dev/null)]"
fi
if [ -f "$ARGV" ]; then
    if [ "$(sed -n '1p' "$ARGV" 2>/dev/null)" = "-q" ]; then
        ok "ollama args: -q is argv[1] (ignores ~/.curlrc)"
    else
        bad "ollama args: -q is not argv[1] [$(sed -n '1p' "$ARGV" 2>/dev/null)]"
    fi
    for flag in --silent --show-error --fail; do
        if grep -Fxq -e "$flag" "$ARGV"; then
            ok "ollama args: $flag"
        else
            bad "ollama args: missing $flag"
        fi
    done
    for flag in -L --location; do
        if grep -Fxq -e "$flag" "$ARGV"; then
            bad "ollama args: forbidden redirect flag present: $flag"
        else
            ok "ollama args: no $flag"
        fi
    done
    check_ollama_arg "$ARGV" "--noproxy" "*" "noproxy *"
    check_ollama_arg "$ARGV" "--proto" "=http" "http-only protocol"
    check_ollama_arg "$ARGV" "--max-redirs" "0" "no redirects"
    check_ollama_arg "$ARGV" "--connect-timeout" "3" "connect timeout 3s"
    check_ollama_arg "$ARGV" "--max-time" "11.250" "internal max-time under 15s timeout"
    check_ollama_arg "$ARGV" "-H" "Content-Type: application/json" "JSON content type"
    check_ollama_arg "$ARGV" "--data-binary" "@$out.ollama-req" "request file passed via @file"
    if grep -Fxq -e 'http://127.0.0.1:11434/api/chat' "$ARGV"; then
        ok "ollama args: loopback /api/chat endpoint"
    else
        bad "ollama args: missing loopback /api/chat endpoint"
    fi
else
    bad "ollama success: stub did not log argv"
fi
if [ -f "$REQ_COPY" ] && perl -MJSON::PP -MEncode=encode_utf8 -e '
    use utf8;
    local $/; open my $fh, "<:raw", $ARGV[0] or exit 1; my $raw = <$fh>; close $fh;
    my $j = eval { decode_json($raw) } or exit 1;
    exit 1 unless ref($j) eq "HASH";
    exit 1 unless ($j->{model} // "") eq "qwen3:8b";
    exit 1 unless ref($j->{messages}) eq "ARRAY" && @{$j->{messages}} == 2;
    my $sys = $j->{messages}[0]; my $usr = $j->{messages}[1];
    exit 1 unless ref($sys) eq "HASH" && ref($usr) eq "HASH";
    exit 1 unless ($sys->{role} // "") eq "system" && ($usr->{role} // "") eq "user";
    exit 1 unless encode_utf8($usr->{content} // "") eq $ARGV[1];
    exit 1 unless ($sys->{content} // "") =~ /редактор/;
    exit 1 unless ($sys->{content} // "") =~ /слова-паразиты/;
    exit 1 unless exists $j->{stream} && !$j->{stream};
    exit 1 unless exists $j->{think} && !$j->{think};
    exit 1 unless ref($j->{options}) eq "HASH";
    exit 1 unless defined $j->{options}{temperature} && $j->{options}{temperature} == 0;
    exit 1 unless defined $j->{options}{num_predict} && $j->{options}{num_predict} == 256;
' "$REQ_COPY" "$TRANSCRIPT_OLLAMA"; then
    ok "ollama request JSON: model/messages/system/user/stream/think/options"
else
    bad "ollama request JSON: missing fields or invalid JSON"
fi

# English system prompt uses the same llama editor prompt.
printf '%s' 'uh, hello world' > "$OLLAMA_TEST/en-in.txt"
EN_OUT="$OLLAMA_TEST/en-out.txt"
EN_REQ="$OLLAMA_TEST/en-req.json"
rm -f "$EN_OUT" "$EN_OUT.ollama-req" "$EN_OUT.ollama-resp" "$EN_OUT.meta" "$EN_REQ"
if env SMERSH_CURL_BIN="$STUBS/curl_ok.sh" \
        SMERSH_OLLAMA_URL="http://127.0.0.1:11434" STUB_REQ_COPY="$EN_REQ" \
        STUB_OUTPUT='{"message":{"content":"Hello world."}}' \
        "$HELPER" --provider ollama --model light --lang en \
        --input "$OLLAMA_TEST/en-in.txt" --output "$EN_OUT" --timeout 15 \
        --ollama-model qwen3:8b >/dev/null 2>&1 && \
   [ -f "$EN_REQ" ] && perl -MJSON::PP -e '
    local $/; open my $fh, "<:raw", $ARGV[0] or exit 1; my $raw = <$fh>; close $fh;
    my $j = eval { decode_json($raw) } or exit 1;
    my $sys = $j->{messages}[0]{content} // "";
    my $usr = $j->{messages}[1]{content} // "";
    exit 1 unless $sys =~ /editor of spoken text/ && $sys =~ /filler words/;
    exit 1 if $sys =~ /редактор/;
    exit 1 unless $usr eq "uh, hello world";
' "$EN_REQ"; then
    ok "ollama request JSON: English system prompt for lang=en"
else
    bad "ollama request JSON: English system prompt check failed"
fi
rm -f "$EN_OUT.meta"

# Request escaping: quotes, backslashes, newlines and UTF-8 are preserved.
TRANSCRIPT_ESCAPE=$'Он сказал: "да" \\ путь\nэээ, тест.'
printf '%s' "$TRANSCRIPT_ESCAPE" > "$OLLAMA_TEST/escape-in.txt"
ESC_OUT="$OLLAMA_TEST/escape-out.txt"
ESC_REQ="$OLLAMA_TEST/escape-req.json"
rm -f "$ESC_OUT" "$ESC_OUT.ollama-req" "$ESC_OUT.ollama-resp" "$ESC_OUT.meta" "$ESC_REQ"
if env SMERSH_CURL_BIN="$STUBS/curl_ok.sh" \
        SMERSH_OLLAMA_URL="http://127.0.0.1:11434" STUB_REQ_COPY="$ESC_REQ" \
        STUB_OUTPUT='{"message":{"content":"Очищено: «да»."}}' \
        "$HELPER" --provider ollama --model light --lang ru \
        --input "$OLLAMA_TEST/escape-in.txt" --output "$ESC_OUT" --timeout 15 \
        --ollama-model qwen3:8b >/dev/null 2>&1; then
    ok "ollama escape request: helper exit 0"
else
    bad "ollama escape request: helper failed"
fi
if [ -f "$ESC_REQ" ] && perl -MJSON::PP -MEncode=encode_utf8 -e '
    local $/; open my $fh, "<:raw", $ARGV[0] or exit 1; my $raw = <$fh>; close $fh;
    my $j = eval { decode_json($raw) } or exit 1;
    my $usr = $j->{messages}[1]{content} // "";
    exit 1 unless encode_utf8($usr) eq $ARGV[1];
' "$ESC_REQ" "$TRANSCRIPT_ESCAPE"; then
    ok "ollama escape request: JSON round-trips quotes/backslash/newline/UTF-8"
else
    bad "ollama escape request: JSON escaping mismatch"
fi
if [ -f "$ESC_REQ" ] && grep -Fq 'Он сказал' "$ESC_REQ" && \
   grep -Fq '\"да\"' "$ESC_REQ"; then
    ok "ollama escape request: UTF-8 preserved and quotes escaped"
else
    bad "ollama escape request: raw request escaping/UTF-8 check failed"
fi
if [ -f "$ESC_OUT.meta" ] && [ "$(cat "$ESC_OUT.meta")" = "result=ollama" ] && \
   [ ! -e "$ESC_OUT.ollama-req" ] && [ ! -e "$ESC_OUT.ollama-resp" ]; then
    ok "ollama escape request: result=ollama and temp files cleaned"
else
    bad "ollama escape request: metadata/temp cleanup failed"
fi
rm -f "$ESC_OUT.meta"

# Response unescaping incl. surrogate pairs and slash/quote/backslash/newline.
cat > "$OLLAMA_TEST/resp-escape.json" <<'EOF'
{"message":{"content":"\u041f\u0440\u0438\u0432\u0435\u0442 \ud83d\udc4b \"ok\" \\ \/ \nline2"}}
EOF
printf '%s' $'Привет 👋 "ok" \\ / \nline2' > "$OLLAMA_TEST/escape-expected.txt"
RESP_OUT="$OLLAMA_TEST/resp-out.txt"
rm -f "$RESP_OUT" "$RESP_OUT.ollama-req" "$RESP_OUT.ollama-resp" "$RESP_OUT.meta"
if env SMERSH_CURL_BIN="$STUBS/curl_ok.sh" \
        SMERSH_OLLAMA_URL="http://127.0.0.1:11434" \
        STUB_RESPONSE_FILE="$OLLAMA_TEST/resp-escape.json" \
        "$HELPER" --provider ollama --model light --lang ru \
        --input "$OLLAMA_TEST/in.txt" --output "$RESP_OUT" --timeout 15 \
        --ollama-model qwen3:8b >/dev/null 2>&1; then
    ok "ollama response unescape: helper exit 0"
else
    bad "ollama response unescape: helper failed"
fi
if cmp -s "$RESP_OUT" "$OLLAMA_TEST/escape-expected.txt"; then
    ok "ollama response unescape: \\uXXXX surrogate pairs and escapes decoded"
else
    bad "ollama response unescape: got [$(cat "$RESP_OUT" 2>/dev/null)]"
fi
if [ -f "$RESP_OUT.meta" ] && [ "$(cat "$RESP_OUT.meta")" = "result=ollama" ]; then
    ok "ollama response unescape: metadata result=ollama"
else
    bad "ollama response unescape: metadata missing or wrong"
fi
rm -f "$RESP_OUT.meta"

# Ollama content is not an EOG stream; [end of text] must not be stripped.
EOG_OUT="$OLLAMA_TEST/ollama-eog-out.txt"
printf '%s' 'Очищено. [end of text]' > "$OLLAMA_TEST/ollama-eog-expected.txt"
rm -f "$EOG_OUT" "$EOG_OUT.ollama-req" "$EOG_OUT.ollama-resp" "$EOG_OUT.meta"
if env SMERSH_CURL_BIN="$STUBS/curl_ok.sh" \
        SMERSH_OLLAMA_URL="http://127.0.0.1:11434" \
        STUB_OUTPUT='{"message":{"content":"Очищено. [end of text]"}}' \
        "$HELPER" --provider ollama --model light --lang ru \
        --input "$OLLAMA_TEST/in.txt" --output "$EOG_OUT" --timeout 15 \
        --ollama-model qwen3:8b >/dev/null 2>&1; then
    if cmp -s "$EOG_OUT" "$OLLAMA_TEST/ollama-eog-expected.txt" && \
       [ -f "$EOG_OUT.meta" ] && [ "$(cat "$EOG_OUT.meta")" = "result=ollama" ]; then
        ok "ollama output: [end of text] is preserved (not stripped)"
    else
        bad "ollama output: [end of text] was altered or metadata wrong"
    fi
else
    bad "ollama output: [end of text] test failed"
fi
rm -f "$EOG_OUT.meta"

# Accepted loopback URL overrides (localhost, IPv6, alternate port).
for test_url in "http://localhost:11434" "http://localhost" \
        "http://[::1]:11434" "http://[::1]" \
        "http://127.0.0.1:9999"; do
    url_out="$OLLAMA_TEST/url-out.txt"
    url_argv="$OLLAMA_TEST/url-argv.txt"
    rm -f "$url_out" "$url_out.ollama-req" "$url_out.ollama-resp" "$url_out.meta" "$url_argv"
    if env SMERSH_CURL_BIN="$STUBS/curl_ok.sh" SMERSH_OLLAMA_URL="$test_url" \
            STUB_ARGV_LOG="$url_argv" \
            STUB_OUTPUT='{"message":{"content":"Ответ."}}' \
            "$HELPER" --provider ollama --model light --lang ru \
            --input "$OLLAMA_TEST/in.txt" --output "$url_out" --timeout 15 \
            --ollama-model qwen3:8b >/dev/null 2>&1 && \
       [ "$(cat "$url_out" 2>/dev/null)" = "Ответ." ] && \
       [ -f "$url_out.meta" ] && [ "$(cat "$url_out.meta")" = "result=ollama" ] && \
       grep -Fxq -e "$test_url/api/chat" "$url_argv"; then
        ok "ollama URL accepted: $test_url"
    else
        bad "ollama URL accepted check failed: $test_url"
    fi
    rm -f "$url_out.meta"
done

# Model-name boundary: exactly 128 UTF-8 bytes is accepted and preserved in
# the request JSON; 129 bytes is rejected.
B128_OUT="$OLLAMA_TEST/boundary-128-out.txt"
B128_REQ="$OLLAMA_TEST/boundary-128-req.json"
B128_ARGV="$OLLAMA_TEST/boundary-128-argv.txt"
rm -f "$B128_OUT" "$B128_OUT.ollama-req" "$B128_OUT.ollama-resp" "$B128_OUT.meta" \
    "$B128_REQ" "$B128_ARGV"
if env SMERSH_CURL_BIN="$STUBS/curl_ok.sh" SMERSH_OLLAMA_URL="http://127.0.0.1:11434" \
        STUB_ARGV_LOG="$B128_ARGV" STUB_REQ_COPY="$B128_REQ" \
        STUB_OUTPUT='{"message":{"content":"Ответ."}}' \
        "$HELPER" --provider ollama --model light --lang ru \
        --input "$OLLAMA_TEST/in.txt" --output "$B128_OUT" --timeout 15 \
        --ollama-model "$MODEL_128" >/dev/null 2>&1; then
    if [ -f "$B128_REQ" ] && grep -Fq "\"model\":\"$MODEL_128\"" "$B128_REQ" && \
       [ "$(cat "$B128_OUT" 2>/dev/null)" = "Ответ." ] && \
       [ -f "$B128_OUT.meta" ] && [ "$(cat "$B128_OUT.meta")" = "result=ollama" ]; then
        ok "ollama model boundary: 128-byte name accepted and sent in request JSON"
    else
        bad "ollama model boundary: 128-byte name not preserved in request/output"
    fi
else
    bad "ollama model boundary: 128-byte model helper failed"
fi
rm -f "$B128_OUT.meta"

check_ollama_fallback() {
    local name="$1" input="$2" expected="$3" expected_reason="$4" \
          curl_bin="$5" base_url="$6" model="$7"
    shift 7
    local in="$OLLAMA_TEST/fb-in.txt" out="$OLLAMA_TEST/fb-out.txt"
    local marker="$OLLAMA_TEST/fb-called.txt"
    printf '%s' "$input" > "$in"
    printf '%s' "$expected" > "$OLLAMA_TEST/fb-expected.txt"
    printf 'result=rules\nfallback=%s\n' "$expected_reason" > "$OLLAMA_TEST/fb-expected-meta.txt"
    rm -f "$out" "$out.ollama-req" "$out.ollama-resp" "$out.meta" "$marker" \
        "$OLLAMA_TEST/fb-stdout.txt" "$OLLAMA_TEST/fb-stderr.txt"
    local rc
    if [ "$model" = "__OMIT__" ]; then
        env SMERSH_CURL_BIN="$curl_bin" SMERSH_OLLAMA_URL="$base_url" \
            STUB_CALLED_FILE="$marker" "$@" \
            "$HELPER" --provider ollama --model light --lang ru \
            --input "$in" --output "$out" --timeout 15 \
            >"$OLLAMA_TEST/fb-stdout.txt" 2>"$OLLAMA_TEST/fb-stderr.txt"
        rc=$?
    else
        env SMERSH_CURL_BIN="$curl_bin" SMERSH_OLLAMA_URL="$base_url" \
            STUB_CALLED_FILE="$marker" "$@" \
            "$HELPER" --provider ollama --model light --lang ru \
            --input "$in" --output "$out" --timeout 15 --ollama-model "$model" \
            >"$OLLAMA_TEST/fb-stdout.txt" 2>"$OLLAMA_TEST/fb-stderr.txt"
        rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
        bad "ollama fallback $name: non-zero exit ($rc)"
        rm -f "$out.meta"
        return
    fi
    if [ -s "$OLLAMA_TEST/fb-stdout.txt" ] || [ -s "$OLLAMA_TEST/fb-stderr.txt" ]; then
        bad "ollama fallback $name: unexpected helper stdout/stderr"
    elif ! cmp -s "$out" "$OLLAMA_TEST/fb-expected.txt"; then
        bad "ollama fallback $name: got [$(cat "$out" 2>/dev/null)] expected [$expected]"
    elif [ -e "$out.ollama-req" ] || [ -e "$out.ollama-resp" ]; then
        bad "ollama fallback $name: request/response temp files left behind"
    elif [ ! -f "$out.meta" ] || ! cmp -s "$out.meta" "$OLLAMA_TEST/fb-expected-meta.txt"; then
        bad "ollama fallback $name: metadata mismatch [$(cat "$out.meta" 2>/dev/null)] expected reason=$expected_reason"
    else
        ok "ollama fallback $name (reason=$expected_reason)"
    fi
    rm -f "$out.meta"
}

OLLAMA_OK_CURL="$STUBS/curl_ok.sh"
OLLAMA_URL="http://127.0.0.1:11434"
OLLAMA_MODEL="qwen3:8b"

check_ollama_fallback "missing model (empty)" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_model_missing" "$OLLAMA_OK_CURL" "$OLLAMA_URL" ""
if [ -e "$OLLAMA_TEST/fb-called.txt" ]; then bad "ollama fallback missing model: curl was spawned"; else ok "ollama fallback missing model: curl not spawned"; fi

check_ollama_fallback "missing model (omitted arg)" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_model_missing" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "__OMIT__"
if [ -e "$OLLAMA_TEST/fb-called.txt" ]; then bad "ollama fallback omitted model: curl was spawned"; else ok "ollama fallback omitted model: curl not spawned"; fi

LONG_OLLAMA_MODEL="$MODEL_129"
check_ollama_fallback "model too long (129 bytes)" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_model_invalid" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$LONG_OLLAMA_MODEL"
if [ -e "$OLLAMA_TEST/fb-called.txt" ]; then bad "ollama fallback model 129: curl was spawned"; else ok "ollama fallback model 129: curl not spawned"; fi
check_ollama_fallback "model control char" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_model_invalid" "$OLLAMA_OK_CURL" "$OLLAMA_URL" $'bad\tmodel'
if [ -e "$OLLAMA_TEST/fb-called.txt" ]; then bad "ollama fallback invalid model: curl was spawned"; else ok "ollama fallback invalid model: curl not spawned"; fi

check_ollama_fallback "non-loopback URL" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_url_rejected" "$OLLAMA_OK_CURL" "http://192.168.1.5:11434" "$OLLAMA_MODEL"
if [ -e "$OLLAMA_TEST/fb-called.txt" ]; then bad "ollama fallback non-loopback: curl was spawned"; else ok "ollama fallback non-loopback: curl not spawned"; fi
check_ollama_fallback "https URL" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_url_rejected" "$OLLAMA_OK_CURL" "https://127.0.0.1:11434" "$OLLAMA_MODEL"
check_ollama_fallback "URL with path" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_url_rejected" "$OLLAMA_OK_CURL" "http://127.0.0.1:11434/api" "$OLLAMA_MODEL"
check_ollama_fallback "bare IPv6 loopback" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_url_rejected" "$OLLAMA_OK_CURL" "http://::1" "$OLLAMA_MODEL"
if [ -e "$OLLAMA_TEST/fb-called.txt" ]; then bad "ollama fallback bare IPv6: curl was spawned"; else ok "ollama fallback bare IPv6: curl not spawned"; fi
check_ollama_fallback "bare IPv6 loopback with port" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_url_rejected" "$OLLAMA_OK_CURL" "http://::1:11434" "$OLLAMA_MODEL"
if [ -e "$OLLAMA_TEST/fb-called.txt" ]; then bad "ollama fallback bare IPv6 port: curl was spawned"; else ok "ollama fallback bare IPv6 port: curl not spawned"; fi

check_ollama_fallback "curl missing" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_curl_missing" "$OLLAMA_TEST/no-such-curl" "$OLLAMA_URL" "$OLLAMA_MODEL"
if [ -e "$OLLAMA_TEST/fb-called.txt" ]; then bad "ollama fallback curl missing: marker found"; else ok "ollama fallback curl missing: no curl spawned"; fi
check_ollama_fallback "curl nonzero" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_curl_failed" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" STUB_EXIT=1
if [ -e "$OLLAMA_TEST/fb-called.txt" ]; then ok "ollama fallback curl nonzero: stub was spawned"; else bad "ollama fallback curl nonzero: stub was not spawned"; fi

check_ollama_fallback "curl exit 28 timeout" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_timeout" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" STUB_EXIT=28
if [ -e "$OLLAMA_TEST/fb-called.txt" ]; then ok "ollama fallback curl exit 28: stub was spawned"; else bad "ollama fallback curl exit 28: stub was not spawned"; fi

check_ollama_fallback "error JSON" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_response_error" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_OUTPUT='{"error":"model not found"}'
check_ollama_fallback "malformed JSON" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_response_invalid" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_OUTPUT='not json'
check_ollama_fallback "missing content field" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_response_invalid" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_OUTPUT='{"done":true}'
check_ollama_fallback "empty content" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_empty_output" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_OUTPUT='{"message":{"content":""}}'
check_ollama_fallback "whitespace content" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_empty_output" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_OUTPUT='{"message":{"content":"   "}}'
check_ollama_fallback "NUL escape content" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_response_invalid" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_OUTPUT='{"message":{"content":"ok\u0000x"}}'
printf '{"message":{"content":"ok\000x"}}' > "$OLLAMA_TEST/raw-nul.json"
check_ollama_fallback "raw NUL response" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_response_invalid" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_RESPONSE_FILE="$OLLAMA_TEST/raw-nul.json"
printf '{"message":{"content":"ok \377"}}' > "$OLLAMA_TEST/bad-utf8.json"
check_ollama_fallback "invalid UTF-8 response" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_response_invalid" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_RESPONSE_FILE="$OLLAMA_TEST/bad-utf8.json"

check_ollama_fallback "artifact content" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_artifact" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_OUTPUT='{"message":{"content":"<think>думаю</think>привет"}}'
check_ollama_fallback "no letter or digit content" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_invalid_output" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_OUTPUT='{"message":{"content":"... !!!"}}'
{
    printf '{"message":{"content":"'
    head -c 4096 /dev/zero | tr '\0' 'x'
    printf '"}}'
} > "$OLLAMA_TEST/long-content.json"
check_ollama_fallback "too-long content" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_too_long" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_RESPONSE_FILE="$OLLAMA_TEST/long-content.json"

LONG_SHORT_IN="Ну, эээ, это длинный надиктованный текст для проверки короткого ответа модели."
LONG_SHORT_RULES="Ну, это длинный надиктованный текст для проверки короткого ответа модели."
check_ollama_fallback "too-short content for long input" "$LONG_SHORT_IN" "$LONG_SHORT_RULES" \
    "ollama_too_short" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_OUTPUT='{"message":{"content":"Да."}}'

head -c 2097153 /dev/zero | tr '\0' 'x' > "$OLLAMA_TEST/large-response.json"
check_ollama_fallback "response over 2MB cap" "$TRANSCRIPT_OLLAMA" "$EXPECTED_OLLAMA_RULES" \
    "ollama_response_too_large" "$OLLAMA_OK_CURL" "$OLLAMA_URL" "$OLLAMA_MODEL" \
    STUB_RESPONSE_FILE="$OLLAMA_TEST/large-response.json"

# Input over the 8000-byte cap falls back without spawning curl.
OLLAMA_LONG_OUT="$OLLAMA_TEST/long-out.txt"
OLLAMA_LONG_MARKER="$OLLAMA_TEST/long-called.txt"
OLLAMA_LONG_META="$OLLAMA_TEST/long-expected-meta.txt"
printf 'result=rules\nfallback=ollama_input_too_long\n' > "$OLLAMA_LONG_META"
rm -f "$OLLAMA_LONG_OUT" "$OLLAMA_LONG_OUT.ollama-req" "$OLLAMA_LONG_OUT.ollama-resp" \
    "$OLLAMA_LONG_OUT.meta" "$OLLAMA_LONG_MARKER"
if env SMERSH_CURL_BIN="$OLLAMA_OK_CURL" SMERSH_OLLAMA_URL="$OLLAMA_URL" \
        STUB_CALLED_FILE="$OLLAMA_LONG_MARKER" \
        "$HELPER" --provider ollama --model light --lang ru \
        --input "$LONG_IN" --output "$OLLAMA_LONG_OUT" --timeout 15 \
        --ollama-model "$OLLAMA_MODEL" >/dev/null 2>&1; then
    if cmp -s "$OLLAMA_LONG_OUT" "$LONG_RULES_OUT" && \
       [ -f "$OLLAMA_LONG_OUT.meta" ] && cmp -s "$OLLAMA_LONG_OUT.meta" "$OLLAMA_LONG_META" && \
       [ ! -e "$OLLAMA_LONG_MARKER" ] && \
       [ ! -e "$OLLAMA_LONG_OUT.ollama-req" ] && [ ! -e "$OLLAMA_LONG_OUT.ollama-resp" ]; then
        ok "ollama fallback long input over 8000-byte cap -> rules (reason=ollama_input_too_long)"
    else
        bad "ollama fallback long input: output/meta/marker mismatch"
    fi
else
    bad "ollama fallback long input: helper failed"
fi
rm -f "$OLLAMA_LONG_OUT.meta"

# Timeout: internal 75% budget kills the sleeping curl stub and falls back.
OLLAMA_TIMEOUT_OUT="$OLLAMA_TEST/timeout-out.txt"
OLLAMA_TIMEOUT_EXPECTED="$OLLAMA_TEST/timeout-expected.txt"
OLLAMA_TIMEOUT_PID="$OLLAMA_TEST/timeout.pid"
OLLAMA_TIMEOUT_MARKER="$OLLAMA_TEST/timeout.called"
printf '%s' "$EXPECTED_OLLAMA_RULES" > "$OLLAMA_TIMEOUT_EXPECTED"
rm -f "$OLLAMA_TIMEOUT_OUT" "$OLLAMA_TIMEOUT_OUT.ollama-req" \
    "$OLLAMA_TIMEOUT_OUT.ollama-resp" "$OLLAMA_TIMEOUT_OUT.meta" \
    "$OLLAMA_TIMEOUT_PID" "$OLLAMA_TIMEOUT_MARKER" \
    "$OLLAMA_TEST/timeout.stdout.txt" "$OLLAMA_TEST/timeout.stderr.txt"
start_ts="$(date +%s)"
if env SMERSH_CURL_BIN="$STUBS/curl_sleep.sh" SMERSH_OLLAMA_URL="$OLLAMA_URL" \
        STUB_PIDFILE="$OLLAMA_TIMEOUT_PID" STUB_CALLED_FILE="$OLLAMA_TIMEOUT_MARKER" \
        "$HELPER" --provider ollama --model light --lang ru \
        --input "$OLLAMA_TEST/in.txt" --output "$OLLAMA_TIMEOUT_OUT" --timeout 2 \
        --ollama-model "$OLLAMA_MODEL" \
        >"$OLLAMA_TEST/timeout.stdout.txt" 2>"$OLLAMA_TEST/timeout.stderr.txt"; then
    end_ts="$(date +%s)"
    elapsed=$((end_ts - start_ts))
    ok "ollama timeout: helper exit 0 after ${elapsed}s"
    if cmp -s "$OLLAMA_TIMEOUT_OUT" "$OLLAMA_TIMEOUT_EXPECTED"; then
        ok "ollama timeout: rules fallback output"
    else
        bad "ollama timeout: wrong fallback output [$(cat "$OLLAMA_TIMEOUT_OUT" 2>/dev/null)]"
    fi
    if [ -s "$OLLAMA_TIMEOUT_PID" ]; then
        spid="$(tr -d '[:space:]' < "$OLLAMA_TIMEOUT_PID")"
        if kill -0 "$spid" 2>/dev/null; then
            bad "ollama timeout: sleeping curl stub $spid still running"
        else
            ok "ollama timeout: sleeping curl stub killed"
        fi
    else
        bad "ollama timeout: stub did not record pid"
    fi
    if [ -f "$OLLAMA_TIMEOUT_OUT.meta" ] && \
       [ "$(cat "$OLLAMA_TIMEOUT_OUT.meta")" = "result=rules"$'\n'"fallback=ollama_timeout" ]; then
        ok "ollama timeout: metadata result=rules fallback=ollama_timeout"
    else
        bad "ollama timeout: metadata missing or wrong [$(cat "$OLLAMA_TIMEOUT_OUT.meta" 2>/dev/null)]"
    fi
    rm -f "$OLLAMA_TIMEOUT_OUT.meta"
    if [ "$elapsed" -le 5 ]; then
        ok "ollama timeout: completed quickly"
    else
        bad "ollama timeout: took ${elapsed}s (internal timeout not enforced)"
    fi
    if [ ! -e "$OLLAMA_TIMEOUT_OUT.ollama-req" ] && [ ! -e "$OLLAMA_TIMEOUT_OUT.ollama-resp" ]; then
        ok "ollama timeout: request/response temp files removed"
    else
        bad "ollama timeout: temp files left behind"
    fi
    if [ -s "$OLLAMA_TEST/timeout.stdout.txt" ] || [ -s "$OLLAMA_TEST/timeout.stderr.txt" ]; then
        bad "ollama timeout: unexpected helper stdout/stderr"
    else
        ok "ollama timeout: helper stdout/stderr empty"
    fi
else
    bad "ollama timeout: helper exited non-zero"
fi
if [ -e "$OLLAMA_TIMEOUT_MARKER" ]; then
    ok "ollama timeout: curl stub was spawned"
else
    bad "ollama timeout: curl stub was not spawned"
fi

if find "$TMP" \( -name '*.ollama-req' -o -name '*.ollama-resp' -o -name '*.meta' \) 2>/dev/null | grep -q .; then
    bad "ollama direct: temp/meta files left behind"
else
    ok "ollama direct: no .ollama-req/.ollama-resp/.meta temp files left"
fi
if pgrep -f "$STUBS/curl" >/dev/null 2>&1; then
    bad "ollama direct: leftover curl stub process"
else
    ok "ollama direct: no leftover curl stub processes"
fi

# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# Daemon integration stubs.
# ---------------------------------------------------------------------------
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
out=""
prev=""
for arg in "$@"; do
    if [ "$prev" = "--output" ]; then out="$arg"; fi
    prev="$arg"
done
if [ -n "$out" ]; then
    printf 'stub prompt' > "$out.prompt"
    printf 'stub llama out' > "$out.llama-out"
fi
exec sleep 30
EOF

cat > "$STUBS/post_wrapper.sh" <<'EOF'
#!/bin/bash
if [ -n "${SMERSH_TEST_HELPER_ARGS:-}" ]; then
    : > "$SMERSH_TEST_HELPER_ARGS"
    for arg in "$@"; do printf '%s\n' "$arg" >> "$SMERSH_TEST_HELPER_ARGS"; done
fi
exec "$SMERSH_TEST_REAL_HELPER" "$@"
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
        SMERSH_TEST_HELPER_ARGS="$dir/helper.args"
        SMERSH_TEST_REAL_HELPER="$HELPER"
    )
    if [ -n "${CASE_POST_HELPER:-}" ]; then
        env_args+=(SMERSH_POST_HELPER="$CASE_POST_HELPER")
    fi
    if [ -n "${CASE_LLAMA_BIN:-}" ]; then
        env_args+=(SMERSH_LLAMA_BIN="$CASE_LLAMA_BIN")
    fi
    if [ -n "${CASE_LLM_MODEL_DIR:-}" ]; then
        env_args+=(SMERSH_LLM_MODEL_DIR="$CASE_LLM_MODEL_DIR")
    fi
    if [ -n "${CASE_LLAMA_ARGV_LOG:-}" ]; then
        env_args+=(STUB_ARGV_LOG="$CASE_LLAMA_ARGV_LOG")
    fi
    if [ -n "${CASE_LLAMA_OUTPUT:-}" ]; then
        env_args+=(STUB_OUTPUT="$CASE_LLAMA_OUTPUT")
    fi
    if [ -n "${CASE_LLAMA_CHILD_PIDFILE:-}" ]; then
        env_args+=(STUB_CHILD_PIDFILE="$CASE_LLAMA_CHILD_PIDFILE")
    fi
    if [ -n "${CASE_CURL_BIN:-}" ]; then
        env_args+=(SMERSH_CURL_BIN="$CASE_CURL_BIN")
    fi
    if [ -n "${CASE_CURL_REQ_COPY:-}" ]; then
        env_args+=(STUB_REQ_COPY="$CASE_CURL_REQ_COPY")
    fi
    if [ -n "${CASE_OLLAMA_URL:-}" ]; then
        env_args+=(SMERSH_OLLAMA_URL="$CASE_OLLAMA_URL")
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

# (p) Daemon integration with provider=llama, stub llama-completion and dummy
# model through the bundled smersh-llm helper (via SMERSH_POST_HELPER override).
CASE_DIR="$TMP/case-p"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=llama" \
    "post_model=light" "post_timeout=15"
CASE_POST_HELPER="$STUBS/post_wrapper.sh"
CASE_LLAMA_BIN="$STUBS/llama_ok.sh"
CASE_LLM_MODEL_DIR="$LLM_MODELS"
CASE_LLAMA_ARGV_LOG="$CASE_DIR/llama.args"
CASE_LLAMA_OUTPUT="Очищенный llama текст."
CASE_TRANSCRIPT="Ну, эээ, llama."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "llama-daemon: transcription completed"
    expect_final_text "$CASE_DIR" "Очищенный llama текст." "llama-daemon"
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'post-processing finished (provider=llama, model=light' "$log" && \
       grep -Fq 'result=llama' "$log"; then
        ok "llama-daemon: llama provider finished with result=llama"
    else
        bad "llama-daemon: llama provider completion log missing result=llama"
    fi
    if grep -Fq "$CASE_TRANSCRIPT" "$log" "$CASE_DIR/llama.args" "$CASE_DIR/helper.args" 2>/dev/null; then
        bad "llama-daemon: transcript leaked into logs or argv"
    else
        ok "llama-daemon: no transcript in logs or argv"
    fi
    if grep -A1 -Fx -e '--timeout' "$CASE_DIR/helper.args" 2>/dev/null | grep -Fxq -e '15'; then
        ok "llama-daemon: passes --timeout 15 to smersh-llm"
    else
        bad "llama-daemon: missing --timeout 15 in helper args"
    fi
    if grep -A1 -Fx -e '--provider' "$CASE_DIR/helper.args" 2>/dev/null | grep -Fxq -e 'llama'; then
        ok "llama-daemon: passes provider=llama to smersh-llm"
    else
        bad "llama-daemon: helper args missing provider llama"
    fi
    if grep -Fxq -e '--ollama-model' "$CASE_DIR/helper.args" 2>/dev/null; then
        ok "llama-daemon: passes --ollama-model always"
    else
        bad "llama-daemon: helper args missing --ollama-model"
    fi
    if [ -f "$CASE_DIR/llama.args" ] && \
       grep -Fq -e "$LLM_MODELS/Qwen3.5-2B-Q4_K_M.gguf" "$CASE_DIR/llama.args"; then
        ok "llama-daemon: stub llama invoked with dummy light model"
    else
        bad "llama-daemon: llama stub args missing dummy model"
    fi
    if [ -e "$CASE_DIR/llama.args" ] && grep -Fq -e '<|im_start|>system' "$CASE_DIR/llama.args"; then
        bad "llama-daemon: prompt leaked into argv"
    else
        ok "llama-daemon: prompt not in argv"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "llama-daemon"
else
    bad "llama-daemon: transcription did not complete (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi
unset CASE_POST_HELPER CASE_LLAMA_BIN CASE_LLM_MODEL_DIR CASE_LLAMA_ARGV_LOG CASE_LLAMA_OUTPUT
unset CASE_LLAMA_CHILD_PIDFILE

# (q) Missing model with provider=llama: real helper writes meta fallback reason
# and rules-cleaned output; daemon logs the rules fallback reason.
CASE_DIR="$TMP/case-q"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=llama" \
    "post_model=light" "post_timeout=15"
CASE_POST_HELPER="$HELPER"
CASE_LLAMA_BIN="$STUBS/llama_raw.sh"
CASE_LLM_MODEL_DIR="$LLM_EMPTY"
CASE_TRANSCRIPT="Ну, эээ, модель."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "llama-missing-model: transcription completed with rules fallback"
    expect_final_text "$CASE_DIR" "Ну, модель." "llama-missing-model"
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'post-processing rules fallback (provider=llama' "$log" && \
       grep -Fq 'reason=model_missing' "$log"; then
        ok "llama-missing-model: fallback reason metadata logged"
    else
        bad "llama-missing-model: fallback reason metadata missing from log"
    fi
    if grep -Fq "$CASE_TRANSCRIPT" "$log" "$CASE_DIR/daemon.out" "$CASE_DIR/daemon.err" 2>/dev/null; then
        bad "llama-missing-model: transcript leaked into logs"
    else
        ok "llama-missing-model: no transcript in logs"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "llama-missing-model"
else
    bad "llama-missing-model: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (r) Timeout with real helper + llama stub that spawns a `sleep 30` grandchild:
# the grandchild must be dead after the timeout fallback completes.
CASE_DIR="$TMP/case-r"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=llama" \
    "post_model=light" "post_timeout=2"
CASE_POST_HELPER="$HELPER"
CASE_LLAMA_BIN="$STUBS/llama_grandchild.sh"
CASE_LLM_MODEL_DIR="$LLM_MODELS"
CASE_LLAMA_CHILD_PIDFILE="$CASE_DIR/llama-child.pid"
CASE_TRANSCRIPT="Ну, эээ, таймаут llama."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid" 400; then
    ok "llama-timeout-grandchild: daemon returned to idle with rules fallback"
    expect_final_text "$CASE_DIR" "Ну, таймаут llama." "llama-timeout-grandchild"
    if [ -s "$CASE_DIR/llama-child.pid" ]; then
        cpid="$(tr -d '[:space:]' < "$CASE_DIR/llama-child.pid")"
        dead=0
        n=0
        while [ "$n" -lt 40 ]; do
            if ! kill -0 "$cpid" 2>/dev/null; then dead=1; break; fi
            sleep 0.05
            n=$((n + 1))
        done
        if [ "$dead" = "1" ]; then
            ok "llama-timeout-grandchild: llama sleep grandchild killed"
        else
            bad "llama-timeout-grandchild: llama sleep grandchild $cpid still running"
        fi
    else
        bad "llama-timeout-grandchild: stub did not record child pid"
    fi
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'post-processing rules fallback (provider=llama' "$log" && \
       grep -Fq 'reason=timeout' "$log"; then
        ok "llama-timeout-grandchild: fallback reason=timeout logged"
    else
        bad "llama-timeout-grandchild: fallback reason missing from log"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "llama-timeout-grandchild"
else
    bad "llama-timeout-grandchild: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi

# (s) SIGTERM during llama: daemon kills the helper process group, including
# the llama-completion stub and its `sleep 30` grandchild.
CASE_DIR="$TMP/case-s"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=llama" \
    "post_model=light" "post_timeout=30"
CASE_POST_HELPER="$HELPER"
CASE_LLAMA_BIN="$STUBS/llama_grandchild.sh"
CASE_LLM_MODEL_DIR="$LLM_MODELS"
CASE_LLAMA_CHILD_PIDFILE="$CASE_DIR/llama-child.pid"
CASE_TRANSCRIPT="Ну, эээ, завершение llama."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid"; then
    n=0
    while [ "$n" -lt 400 ] && [ ! -s "$CASE_DIR/llama-child.pid" ]; do
        sleep 0.05
        n=$((n + 1))
    done
    if [ -s "$CASE_DIR/llama-child.pid" ]; then
        cpid="$(tr -d '[:space:]' < "$CASE_DIR/llama-child.pid")"
        kill -TERM "$pid" 2>/dev/null || true
        n=0
        while [ "$n" -lt 200 ] && kill -0 "$pid" 2>/dev/null; do
            sleep 0.05
            n=$((n + 1))
        done
        if kill -0 "$pid" 2>/dev/null; then
            bad "sigterm-llama: daemon did not exit after SIGTERM"
            stop_daemon
        else
            ok "sigterm-llama: daemon exited on SIGTERM"
            wait "$pid" 2>/dev/null || true
            DAEMON_PID=""
            dead=0
            n=0
            while [ "$n" -lt 40 ]; do
                if ! kill -0 "$cpid" 2>/dev/null; then dead=1; break; fi
                sleep 0.05
                n=$((n + 1))
            done
            if [ "$dead" = "1" ]; then
                ok "sigterm-llama: llama sleep grandchild killed"
            else
                bad "sigterm-llama: llama sleep grandchild $cpid still running"
            fi
            expect_final_text "$CASE_DIR" "Ну, эээ, завершение llama." "sigterm-llama"
            log="$CASE_DIR/home/.local/state/smersh/smersh.log"
            if grep -Fq 'shutdown during post-processing' "$log"; then
                ok "sigterm-llama: shutdown fallback logged"
            else
                bad "sigterm-llama: shutdown fallback log missing"
            fi
            check_no_leftovers "$CASE_DIR" "sigterm-llama"
        fi
    else
        bad "sigterm-llama: llama child did not start"
        stop_daemon
    fi
else
    bad "sigterm-llama: dictation did not start (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi
unset CASE_POST_HELPER CASE_LLAMA_BIN CASE_LLM_MODEL_DIR CASE_LLAMA_CHILD_PIDFILE

# (t) Daemon integration with provider=ollama and stub curl via real helper.
CASE_DIR="$TMP/case-t"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=ollama" \
    "post_model=light" "post_ollama_model=qwen3:8b" "post_timeout=15"
CASE_POST_HELPER="$STUBS/post_wrapper.sh"
CASE_CURL_BIN="$STUBS/curl_ok.sh"
CASE_OLLAMA_URL="http://127.0.0.1:11434"
CASE_LLAMA_ARGV_LOG="$CASE_DIR/curl.args"
CASE_LLAMA_OUTPUT='{"model":"qwen3:8b","message":{"role":"assistant","content":"Очищенный ollama текст."},"done":true}'
CASE_TRANSCRIPT="Ну, эээ, ollama."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "ollama-daemon: transcription completed"
    expect_final_text "$CASE_DIR" "Очищенный ollama текст." "ollama-daemon"
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'post-processing finished (provider=ollama, model=light' "$log" && \
       grep -Fq 'result=ollama' "$log"; then
        ok "ollama-daemon: ollama provider finished with result=ollama"
    else
        bad "ollama-daemon: completion log missing result=ollama"
    fi
    if grep -Fq "$CASE_TRANSCRIPT" "$log" "$CASE_DIR/curl.args" \
            "$CASE_DIR/helper.args" "$CASE_DIR/daemon.out" "$CASE_DIR/daemon.err" 2>/dev/null; then
        bad "ollama-daemon: transcript leaked into logs or argv"
    else
        ok "ollama-daemon: no transcript in logs or argv"
    fi
    if grep -Fxq -e '--provider' "$CASE_DIR/helper.args" 2>/dev/null && \
       grep -Fxq -e 'ollama' "$CASE_DIR/helper.args" 2>/dev/null; then
        ok "ollama-daemon: passes provider=ollama to smersh-llm"
    else
        bad "ollama-daemon: helper args missing provider ollama"
    fi
    if grep -A1 -Fx -e '--ollama-model' "$CASE_DIR/helper.args" 2>/dev/null | grep -Fxq -e 'qwen3:8b'; then
        ok "ollama-daemon: passes --ollama-model qwen3:8b to smersh-llm"
    else
        bad "ollama-daemon: helper args missing --ollama-model qwen3:8b"
    fi
    if [ -f "$CASE_DIR/curl.args" ] && \
       grep -Fxq -e 'http://127.0.0.1:11434/api/chat' "$CASE_DIR/curl.args"; then
        ok "ollama-daemon: stub curl invoked with loopback /api/chat"
    else
        bad "ollama-daemon: curl args missing loopback /api/chat"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "ollama-daemon"
else
    bad "ollama-daemon: transcription did not complete (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi
unset CASE_POST_HELPER CASE_CURL_BIN CASE_OLLAMA_URL CASE_LLAMA_ARGV_LOG CASE_LLAMA_OUTPUT

# (u) Daemon integration with provider=ollama missing model: real helper writes
# rules fallback metadata and daemon accepts the ollama_* reason token.
CASE_DIR="$TMP/case-u"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=ollama" \
    "post_model=light" "post_timeout=15"
CASE_POST_HELPER="$HELPER"
CASE_TRANSCRIPT="Ну, эээ, ollama fallback."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "ollama-missing-model-daemon: transcription completed with rules fallback"
    expect_final_text "$CASE_DIR" "Ну, ollama fallback." "ollama-missing-model-daemon"
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'post-processing rules fallback (provider=ollama' "$log" && \
       grep -Fq 'reason=ollama_model_missing' "$log"; then
        ok "ollama-missing-model-daemon: fallback reason metadata logged"
    else
        bad "ollama-missing-model-daemon: fallback reason metadata missing from log"
    fi
    if grep -Fq "$CASE_TRANSCRIPT" "$log" "$CASE_DIR/daemon.out" "$CASE_DIR/daemon.err" 2>/dev/null; then
        bad "ollama-missing-model-daemon: transcript leaked into logs"
    else
        ok "ollama-missing-model-daemon: no transcript in logs"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "ollama-missing-model-daemon"
else
    bad "ollama-missing-model-daemon: daemon did not complete fallback (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi
unset CASE_POST_HELPER

# (v) 128-byte Ollama model name survives config -> daemon -> helper arg and
# request JSON (config buffer must not truncate valid names).
CASE_DIR="$TMP/case-v"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=ollama" \
    "post_model=light" "post_ollama_model=$MODEL_128" "post_timeout=15"
CASE_POST_HELPER="$STUBS/post_wrapper.sh"
CASE_CURL_BIN="$STUBS/curl_ok.sh"
CASE_OLLAMA_URL="http://127.0.0.1:11434"
CASE_CURL_REQ_COPY="$CASE_DIR/request.json"
CASE_LLAMA_ARGV_LOG="$CASE_DIR/curl.args"
CASE_LLAMA_OUTPUT='{"model":"'"$MODEL_128"'","message":{"role":"assistant","content":"Очищенный текст."},"done":true}'
CASE_TRANSCRIPT="Ну, эээ, граница."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "ollama-model-128: transcription completed"
    expect_final_text "$CASE_DIR" "Очищенный текст." "ollama-model-128"
    if grep -A1 -Fx -e '--ollama-model' "$CASE_DIR/helper.args" 2>/dev/null | grep -Fxq -e "$MODEL_128"; then
        ok "ollama-model-128: full 128-byte model passed to helper"
    else
        bad "ollama-model-128: helper arg missing/truncated 128-byte model"
    fi
    if [ -f "$CASE_DIR/request.json" ] && \
       grep -Fq "\"model\":\"$MODEL_128\"" "$CASE_DIR/request.json"; then
        ok "ollama-model-128: request JSON contains full 128-byte model"
    else
        bad "ollama-model-128: request JSON missing/truncated 128-byte model"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "ollama-model-128"
else
    bad "ollama-model-128: transcription did not complete (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi
unset CASE_POST_HELPER CASE_CURL_BIN CASE_OLLAMA_URL CASE_LLAMA_ARGV_LOG \
    CASE_LLAMA_OUTPUT CASE_CURL_REQ_COPY

# (w) 129-byte Ollama model name in config is rejected by the helper (not
# truncated to a valid 128-byte name) and falls back to rules.
CASE_DIR="$TMP/case-w"
write_config "$CASE_DIR" "post_enabled=1" "post_provider=ollama" \
    "post_model=light" "post_ollama_model=$MODEL_129" "post_timeout=15"
CASE_POST_HELPER="$HELPER"
CASE_CURL_BIN="$STUBS/curl_ok.sh"
CASE_OLLAMA_URL="http://127.0.0.1:11434"
CASE_TRANSCRIPT="Ну, эээ, слишком длинная."
start_daemon "$CASE_DIR"
pid="$DAEMON_PID"
if run_dictation "$CASE_DIR" "$pid" && wait_for_result "$CASE_DIR" "$pid"; then
    ok "ollama-model-129: transcription completed with rules fallback"
    expect_final_text "$CASE_DIR" "Ну, слишком длинная." "ollama-model-129"
    log="$CASE_DIR/home/.local/state/smersh/smersh.log"
    if grep -Fq 'post-processing rules fallback (provider=ollama' "$log" && \
       grep -Fq 'reason=ollama_model_invalid' "$log"; then
        ok "ollama-model-129: rejected with reason=ollama_model_invalid"
    else
        bad "ollama-model-129: fallback reason missing/wrong in log"
    fi
    if [ -e "$CASE_DIR/curl.args" ]; then
        bad "ollama-model-129: curl was spawned despite invalid model"
    else
        ok "ollama-model-129: curl not spawned"
    fi
    stop_daemon
    check_no_leftovers "$CASE_DIR" "ollama-model-129"
else
    bad "ollama-model-129: transcription did not complete (state=$(daemon_state "$CASE_DIR"))"
    stop_daemon
fi
unset CASE_POST_HELPER CASE_CURL_BIN CASE_OLLAMA_URL CASE_LLAMA_ARGV_LOG \
    CASE_LLAMA_OUTPUT CASE_CURL_REQ_COPY

if [ "$FAIL" -eq 0 ]; then
    echo "POSTPROCESS TESTS: PASS"
else
    echo "POSTPROCESS TESTS: FAIL"
fi
exit "$FAIL"
