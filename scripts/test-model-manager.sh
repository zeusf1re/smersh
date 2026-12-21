#!/bin/bash
# Focused tests for R1 M3: LLM model catalog, storage paths, installed-size
# checks, streaming SHA-256 verification and free-space math (LLMModels.swift).
#
# Always uses temporary HOME/TMPDIR; never touches the real
# ~/.local/share/smersh/models/llm or ~/.config/smersh.
set -uo pipefail

unset SMERSH_LLM_MODEL_DIR
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/smersh-modeltest.XXXXXX")"
BIN="$TMP/LLMModelsTests"
mkdir -p "$TMP/home" "$TMP/tmp"
export HOME="$TMP/home"
export TMPDIR="$TMP/tmp"

cleanup() {
    rm -rf "$TMP"
}
trap cleanup EXIT

echo "== LLM model manager =="
if ! xcrun swiftc -O -parse-as-library \
        "$ROOT/src/gui/LLMModels.swift" "$ROOT/src/gui/Ollama.swift" \
        "$ROOT/src/gui/L10n.swift" \
        "$ROOT/tests/LLMModelsTests.swift" \
        -o "$BIN" -framework CryptoKit >"$TMP/build.log" 2>&1; then
    echo "  FAIL could not compile model manager tests"
    cat "$TMP/build.log"
    echo "MODEL MANAGER TESTS: FAIL"
    exit 1
fi
if "$BIN"; then
    exit 0
else
    echo "MODEL MANAGER TESTS: FAIL"
    exit 1
fi
