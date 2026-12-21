#!/bin/bash
# Copy the prebuilt whisper-cli and its dylibs from Homebrew into vendor/,
# and fetch the pinned llama.cpp prebuilt engine into vendor/llama/.
# Binaries are NOT committed to git; every checkout fetches/copies them locally.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/vendor"
BREW_PREFIX="${HOMEBREW_PREFIX:-/opt/homebrew}"

WHISPER_BIN="${WHISPER_BIN:-$BREW_PREFIX/bin/whisper-cli}"
WHISPER_LIB="${WHISPER_LIB:-$BREW_PREFIX/opt/whisper-cpp/lib}"
GGML_LIB="${GGML_LIB:-$BREW_PREFIX/opt/ggml/lib}"
GGML_LIBEXEC="${GGML_LIBEXEC:-$BREW_PREFIX/opt/ggml/libexec}"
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
need "$GGML_LIBEXEC/libggml-metal.so"
need "$GGML_LIBEXEC/libggml-blas.so"

mkdir -p "$VENDOR" "$VENDOR/backends"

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
for backend in "$GGML_LIBEXEC"/libggml-*.so; do
    copy "$backend" "$VENDOR/backends/$(basename "$backend")"
done

# ---------------------------------------------------------------------------
# Pinned llama.cpp prebuilt (one-shot llama-completion + dylib closure).
# Artifact: llama-b13578-bin-macos-arm64.tar.gz (llama.cpp 1.2.0-dev, build
# 13578, commit 58b4833a3, SHA-256 e12f19fb5564ddc0e198f4f75efbd11dc00b2037d3bb831ebe30f272d33e38fa).
# Keep LLAMA_VERSION in sync with scripts/build-app.sh, scripts/check.sh and
# docs/r1-postprocessing.md; keep the SHA-256 in sync with
# docs/r1-postprocessing.md.
# ---------------------------------------------------------------------------
LLAMA_VERSION="b13578"
LLAMA_TARBALL_NAME="llama-${LLAMA_VERSION}-bin-macos-arm64.tar.gz"
LLAMA_TARBALL_URL="https://github.com/ggml-org/llama.cpp/releases/download/${LLAMA_VERSION}/${LLAMA_TARBALL_NAME}"
LLAMA_TARBALL_SHA256="e12f19fb5564ddc0e198f4f75efbd11dc00b2037d3bb831ebe30f272d33e38fa"
LLAMA_DIR="$VENDOR/llama"
LLAMA_CACHE="$VENDOR/cache"
LLAMA_FILES=(
    llama-completion
    libggml-base.1.dylib
    libggml-blas.1.dylib
    libggml-cpu.1.dylib
    libggml-metal.1.dylib
    libggml-rpc.1.dylib
    libggml.1.dylib
    libllama-common.1.dylib
    libllama-completion-impl.dylib
    libllama.1.dylib
)

llama_vendor_ok() {
    [ -x "$LLAMA_DIR/llama-completion" ] || return 1
    [ -f "$LLAMA_DIR/LICENSE" ] || return 1
    local f
    for f in "${LLAMA_FILES[@]}"; do
        [ -f "$LLAMA_DIR/$f" ] || return 1
    done
    [ "$(cat "$LLAMA_DIR/.version" 2>/dev/null || true)" = "$LLAMA_VERSION" ] || return 1
    return 0
}

sha256_file() {
    shasum -a 256 "$1" | awk '{print $1}'
}

if llama_vendor_ok; then
    echo "fetch-vendor: llama.cpp $LLAMA_VERSION already present"
else
    mkdir -p "$LLAMA_CACHE"
    cached="$LLAMA_CACHE/$LLAMA_TARBALL_NAME"
    tarball=""

    if [ -n "${LLAMA_CPP_TARBALL:-}" ]; then
        if [ ! -f "$LLAMA_CPP_TARBALL" ]; then
            echo "fetch-vendor: LLAMA_CPP_TARBALL not found: $LLAMA_CPP_TARBALL" >&2
            exit 1
        fi
        tarball="$LLAMA_CPP_TARBALL"
    elif [ -f "$cached" ]; then
        if [ "$(sha256_file "$cached")" = "$LLAMA_TARBALL_SHA256" ]; then
            tarball="$cached"
        else
            echo "fetch-vendor: cached llama.cpp tarball checksum mismatch; re-downloading" >&2
            rm -f "$cached"
        fi
    fi

    if [ -z "$tarball" ]; then
        echo "fetch-vendor: downloading llama.cpp $LLAMA_VERSION"
        tmp_dl="$cached.part"
        rm -f "$tmp_dl"
        if ! curl -fL --retry 3 --connect-timeout 20 -o "$tmp_dl" "$LLAMA_TARBALL_URL"; then
            rm -f "$tmp_dl"
            echo "fetch-vendor: failed to download $LLAMA_TARBALL_URL" >&2
            echo "fetch-vendor: set LLAMA_CPP_TARBALL=/path/to/$LLAMA_TARBALL_NAME for a local copy" >&2
            exit 1
        fi
        got_sha="$(sha256_file "$tmp_dl")"
        if [ "$got_sha" != "$LLAMA_TARBALL_SHA256" ]; then
            rm -f "$tmp_dl"
            echo "fetch-vendor: llama.cpp tarball SHA-256 mismatch (got $got_sha, expected $LLAMA_TARBALL_SHA256)" >&2
            exit 1
        fi
        mv -f "$tmp_dl" "$cached"
        tarball="$cached"
    fi

    got_sha="$(sha256_file "$tarball")"
    if [ "$got_sha" != "$LLAMA_TARBALL_SHA256" ]; then
        echo "fetch-vendor: llama.cpp tarball SHA-256 mismatch for $tarball (got $got_sha, expected $LLAMA_TARBALL_SHA256)" >&2
        exit 1
    fi
    # Keep a verified local copy in the cache for offline rebuilds.
    if [ "$tarball" != "$cached" ]; then
        cp -f "$tarball" "$cached"
        tarball="$cached"
    fi

    tmp_extract="$(mktemp -d "${TMPDIR:-/tmp}/smersh-llama.XXXXXX")"
    cleanup_llama() {
        rm -rf "$tmp_extract"
    }
    trap cleanup_llama EXIT
    if ! tar -xzf "$tarball" -C "$tmp_extract"; then
        echo "fetch-vendor: failed to extract $tarball" >&2
        exit 1
    fi
    src_bin="$(find "$tmp_extract" -maxdepth 2 -type f -name llama-completion -print -quit)"
    if [ -z "$src_bin" ]; then
        echo "fetch-vendor: llama-completion not found in $tarball" >&2
        exit 1
    fi
    src_dir="$(dirname "$src_bin")"
    stage="$VENDOR/.llama-stage"
    rm -rf "$stage"
    mkdir -p "$stage"
    for f in "${LLAMA_FILES[@]}"; do
        if [ ! -e "$src_dir/$f" ]; then
            echo "fetch-vendor: missing $f in llama.cpp tarball" >&2
            rm -rf "$stage"
            exit 1
        fi
        # -L resolves the versioned symlinks to the real dylib files while
        # keeping the basenames referenced by @rpath in the binaries.
        cp -Lf "$src_dir/$f" "$stage/$f"
        chmod u+w "$stage/$f"
        if [ "$f" = "llama-completion" ]; then
            chmod 755 "$stage/$f"
        else
            chmod 644 "$stage/$f"
        fi
    done
    if [ ! -f "$src_dir/LICENSE" ]; then
        echo "fetch-vendor: missing LICENSE in llama.cpp tarball" >&2
        rm -rf "$stage"
        exit 1
    fi
    cp -f "$src_dir/LICENSE" "$stage/LICENSE"
    chmod 644 "$stage/LICENSE"
    printf '%s\n' "$LLAMA_VERSION" > "$stage/.version"
    rm -rf "$LLAMA_DIR"
    mv "$stage" "$LLAMA_DIR"
    rm -rf "$tmp_extract"
    trap - EXIT
    echo "fetch-vendor: llama.cpp $LLAMA_VERSION installed ($LLAMA_DIR)"
fi

echo "fetch-vendor: ok ($VENDOR)"
