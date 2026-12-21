#!/bin/bash
# Focused tests for R1 M4b: palette rewrite helper invocation, argument
# passing, temp handling, typed errors, timeout and cancellation
# (TextRewrite.swift).
#
# Always uses temporary HOME/TMPDIR and stubs; never touches the real
# ~/.config/smersh or ~/.local/share/smersh.
set -uo pipefail

unset SMERSH_POST_HELPER SMERSH_LLAMA_BIN SMERSH_LLM_MODEL_DIR \
    SMERSH_OLLAMA_URL SMERSH_CURL_BIN
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/smersh-rewritetest.XXXXXX")"
BIN="$TMP/TextRewriteTests"
mkdir -p "$TMP/home" "$TMP/tmp"
export HOME="$TMP/home"
export TMPDIR="$TMP/tmp"

cleanup() {
    rm -rf "$TMP"
}
trap cleanup EXIT

echo "== text rewrite =="
if ! xcrun swiftc -O -parse-as-library \
        "$ROOT/src/gui/TextRewrite.swift" \
        "$ROOT/tests/TextRewriteTests.swift" \
        -o "$BIN" >"$TMP/build.log" 2>&1; then
    echo "  FAIL could not compile text rewrite tests"
    cat "$TMP/build.log"
    echo "TEXT REWRITE TESTS: FAIL"
    exit 1
fi
if "$BIN"; then
    exit 0
else
    echo "TEXT REWRITE TESTS: FAIL"
    exit 1
fi
