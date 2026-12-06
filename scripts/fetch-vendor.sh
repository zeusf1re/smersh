#!/bin/bash
# Copy the prebuilt whisper-cli and its dylibs from Homebrew into vendor/.
# Binaries are NOT committed to git; every checkout fetches/copies them locally.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/vendor"
BREW_PREFIX="${HOMEBREW_PREFIX:-/opt/homebrew}"

WHISPER_BIN="${WHISPER_BIN:-$BREW_PREFIX/bin/whisper-cli}"
WHISPER_LIB="${WHISPER_LIB:-$BREW_PREFIX/opt/whisper-cpp/lib}"
GGML_LIB="${GGML_LIB:-$BREW_PREFIX/opt/ggml/lib}"
LIBOMP_LIB="${LIBOMP_LIB:-$BREW_PREFIX/opt/libomp/lib}"

need() {
    if [ ! -e "$1" ]; then
        echo "fetch-vendor: missing $1" >&2
        echo "Install Homebrew packages: brew install whisper-cpp ggml libomp" >&2
        exit 1
    fi
}

need "$WHISPER_BIN"
need "$WHISPER_LIB/libwhisper.1.dylib"
need "$GGML_LIB/libggml.0.dylib"
need "$GGML_LIB/libggml-base.0.dylib"
need "$LIBOMP_LIB/libomp.dylib"

mkdir -p "$VENDOR"

copy() {
    local src="$1" dst="$2"
    # -L: resolve Homebrew symlinks, -f: overwrite read-only copies.
    cp -Lf "$src" "$dst"
    chmod u+w "$dst"
}

copy "$WHISPER_BIN" "$VENDOR/whisper-cli"
copy "$WHISPER_LIB/libwhisper.1.dylib" "$VENDOR/libwhisper.1.dylib"
copy "$GGML_LIB/libggml.0.dylib" "$VENDOR/libggml.0.dylib"
copy "$GGML_LIB/libggml-base.0.dylib" "$VENDOR/libggml-base.0.dylib"
copy "$LIBOMP_LIB/libomp.dylib" "$VENDOR/libomp.dylib"

echo "fetch-vendor: ok ($VENDOR)"
