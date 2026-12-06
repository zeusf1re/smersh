#!/bin/bash
# Put the whisper model into vendor/models/. Copies the local model if present,
# otherwise downloads it from Hugging Face. The model is not committed to git.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST_DIR="$ROOT/vendor/models"
MODEL_NAME="ggml-large-v3-turbo-q5_0.bin"
DEST="$DEST_DIR/$MODEL_NAME"
SRC="${SMERSH_MODEL_SRC:-$HOME/.local/share/whisper-cpp/$MODEL_NAME}"
URL="${SMERSH_MODEL_URL:-https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$MODEL_NAME}"

mkdir -p "$DEST_DIR"

if [ -f "$DEST" ]; then
    echo "model: already present ($DEST)"
    exit 0
fi

if [ -f "$SRC" ]; then
    echo "model: copying $SRC -> $DEST"
    if ! cp -c "$SRC" "$DEST" 2>/dev/null; then
        cp "$SRC" "$DEST"
    fi
else
    echo "model: $SRC not found, downloading from Hugging Face..."
    tmp="$DEST.part"
    curl -fL --retry 3 --progress-bar "$URL" -o "$tmp"
    mv "$tmp" "$DEST"
fi

if [ ! -s "$DEST" ]; then
    echo "model: failed to obtain $MODEL_NAME" >&2
    exit 1
fi

echo "model: ok ($(du -h "$DEST" | cut -f1) at $DEST)"
