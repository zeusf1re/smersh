#!/bin/bash
# Build dist/Smersh.app: SwiftUI app, engine daemon, helpers, whisper-cli,
# dylibs, model, app icon, ad-hoc signature. No Xcode required.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
DIST="$ROOT/dist"
APP="$DIST/Smersh.app"
VENDOR="$ROOT/vendor"
MODEL_NAME="ggml-large-v3-turbo-q5_0.bin"

CC="${CC:-clang}"
SWIFTC="${SWIFTC:-swiftc}"
ARCH_FLAGS="-arch arm64"
MIN_MACOS="-mmacosx-version-min=13.0"
CFLAGS="-std=c11 -O2 -g0 -Wall -Wextra -Wno-unused-parameter $ARCH_FLAGS $MIN_MACOS"
OBJCFLAGS="-fobjc-arc -O2 -g0 -Wall -Wextra $ARCH_FLAGS $MIN_MACOS"
SDK="$(xcrun --show-sdk-path)"

mkdir -p "$BUILD"

echo "build: compiling smersh-daemon"
# shellcheck disable=SC2086
$CC $CFLAGS \
    "$ROOT/src/smersh.c" "$ROOT/src/util.c" "$ROOT/src/vocab.c" \
    -o "$BUILD/smersh-daemon" \
    -framework CoreFoundation

echo "build: compiling recording helper"
# shellcheck disable=SC2086
$CC $CFLAGS \
    "$ROOT/src/rec_main.c" "$ROOT/src/audio.c" "$ROOT/src/util.c" \
    -o "$BUILD/smersh-rec" \
    -framework CoreFoundation -framework AudioToolbox

echo "build: compiling pasteboard helper"
# shellcheck disable=SC2086
$CC $OBJCFLAGS \
    "$ROOT/src/pb_helper.m" \
    -o "$BUILD/smersh-pb" \
    -framework Cocoa -framework ApplicationServices

echo "build: compiling smersh-cli"
# shellcheck disable=SC2086
$CC $CFLAGS \
    "$ROOT/src/cli.c" "$ROOT/src/vocab.c" \
    -o "$BUILD/smersh-cli"

echo "build: compiling LLM post-processing helper"
# shellcheck disable=SC2086
$CC $CFLAGS \
    "$ROOT/src/llm_main.c" "$ROOT/src/postprocess.c" \
    -o "$BUILD/smersh-llm"

echo "build: compiling SwiftUI app"
# shellcheck disable=SC2086
$SWIFTC -O -parse-as-library -target arm64-apple-macosx27.0 -sdk "$SDK" \
    -module-name Smersh \
    -o "$BUILD/Smersh" \
    "$ROOT"/src/gui/*.swift \
    -framework SwiftUI -framework AppKit -framework Carbon \
    -framework AVFoundation -framework ApplicationServices -framework Network

echo "build: assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" \
         "$APP/Contents/Frameworks" "$APP/Contents/Resources/models" \
         "$APP/Contents/Resources/licenses"

cp "$ROOT/resources/Info.plist" "$APP/Contents/Info.plist"
if [ ! -f "$ROOT/resources/AppIcon.icns" ]; then
    echo "build: missing resources/AppIcon.icns (run scripts/make-icon.sh)" >&2
    exit 1
fi
cp "$ROOT/resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
for lproj in en ru; do
    if [ -d "$ROOT/resources/$lproj.lproj" ]; then
        cp -R "$ROOT/resources/$lproj.lproj" "$APP/Contents/Resources/$lproj.lproj"
    fi
done

install -m 755 "$BUILD/Smersh" "$APP/Contents/MacOS/Smersh"
install -m 755 "$BUILD/smersh-daemon" "$APP/Contents/Helpers/smersh-daemon"
install -m 755 "$BUILD/smersh-rec" "$APP/Contents/Helpers/smersh-rec"
install -m 755 "$BUILD/smersh-pb" "$APP/Contents/Helpers/smersh-pb"
install -m 755 "$BUILD/smersh-cli" "$APP/Contents/Helpers/smersh-cli"
install -m 755 "$BUILD/smersh-llm" "$APP/Contents/Helpers/smersh-llm"

if [ -x "$VENDOR/whisper-cli" ]; then
    install -m 755 "$VENDOR/whisper-cli" "$APP/Contents/Helpers/whisper-cli"
    for lib in libwhisper.1.dylib libggml.0.dylib libggml-base.0.dylib libomp.dylib; do
        if [ ! -f "$VENDOR/$lib" ]; then
            echo "build: missing vendor/$lib (run scripts/fetch-vendor.sh)" >&2
            exit 1
        fi
        cp -L "$VENDOR/$lib" "$APP/Contents/Frameworks/$lib"
        chmod u+w "$APP/Contents/Frameworks/$lib"
    done
    # ggml discovers backend plugins in the whisper-cli directory.
    for backend in "$VENDOR"/backends/libggml-*.so; do
        [ -f "$backend" ] || continue
        cp -L "$backend" "$APP/Contents/Helpers/$(basename "$backend")"
        chmod u+w "$APP/Contents/Helpers/$(basename "$backend")"
    done
else
    echo "build: WARNING: vendor/whisper-cli missing; app will use Homebrew if available" >&2
fi

# Pinned llama.cpp one-shot engine (M2): llama-completion + dylib closure.
LLAMA_VERSION="b13578"
LLAMA_LIBS="libggml-base.1.dylib libggml-blas.1.dylib libggml-cpu.1.dylib libggml-metal.1.dylib libggml-rpc.1.dylib libggml.1.dylib libllama-common.1.dylib libllama-completion-impl.dylib libllama.1.dylib"
LLAMA_VENDOR="$VENDOR/llama"
if [ ! -x "$LLAMA_VENDOR/llama-completion" ]; then
    echo "build: missing vendor/llama/llama-completion (run scripts/fetch-vendor.sh)" >&2
    exit 1
fi
if [ ! -f "$LLAMA_VENDOR/.version" ] || [ "$(cat "$LLAMA_VENDOR/.version")" != "$LLAMA_VERSION" ]; then
    echo "build: vendor/llama/.version is missing or not $LLAMA_VERSION (run scripts/fetch-vendor.sh)" >&2
    exit 1
fi
install -m 755 "$LLAMA_VENDOR/llama-completion" "$APP/Contents/Helpers/llama-completion"
for lib in $LLAMA_LIBS; do
    if [ ! -f "$LLAMA_VENDOR/$lib" ]; then
        echo "build: missing vendor/llama/$lib (run scripts/fetch-vendor.sh)" >&2
        exit 1
    fi
    cp -L "$LLAMA_VENDOR/$lib" "$APP/Contents/Frameworks/$lib"
    chmod u+w "$APP/Contents/Frameworks/$lib"
done
if [ ! -f "$LLAMA_VENDOR/LICENSE" ]; then
    echo "build: missing vendor/llama/LICENSE (run scripts/fetch-vendor.sh)" >&2
    exit 1
fi
install -m 644 "$LLAMA_VENDOR/LICENSE" \
    "$APP/Contents/Resources/licenses/llama.cpp-LICENSE.txt"

MODEL_SRC="$VENDOR/models/$MODEL_NAME"
if [ -f "$MODEL_SRC" ]; then
    echo "build: installing model (copy-on-write if possible)"
    if ! cp -c "$MODEL_SRC" "$APP/Contents/Resources/models/$MODEL_NAME" 2>/dev/null; then
        cp "$MODEL_SRC" "$APP/Contents/Resources/models/$MODEL_NAME"
    fi
else
    echo "build: WARNING: model not found in vendor/models; run 'make model'" >&2
fi

# ---------------------------------------------------------------------------
# Rewrite all Homebrew paths to bundle-relative paths.
# ---------------------------------------------------------------------------
rewrite_deps() {
    local bin="$1" prefix="$2"
    local dep
    while IFS= read -r dep; do
        case "$dep" in
            /opt/homebrew/*|/usr/local/*)
                local base
                base="$(basename "$dep")"
                install_name_tool -change "$dep" "@${prefix}/${base}" "$bin"
                ;;
            @rpath/*)
                local base
                base="$(basename "$dep")"
                install_name_tool -change "$dep" "@${prefix}/${base}" "$bin"
                ;;
        esac
    done < <(otool -L "$bin" | tail -n +2 | awk 'NF >= 1 {print $1}')
}

if [ -f "$APP/Contents/Helpers/whisper-cli" ]; then
    echo "build: fixing whisper-cli dependencies"
    rewrite_deps "$APP/Contents/Helpers/whisper-cli" "executable_path/../Frameworks"
    install_name_tool -add_rpath "@executable_path/../Frameworks" \
        "$APP/Contents/Helpers/whisper-cli" 2>/dev/null || true

    for lib in libwhisper.1.dylib libggml.0.dylib libggml-base.0.dylib libomp.dylib; do
        f="$APP/Contents/Frameworks/$lib"
        [ -f "$f" ] || continue
        install_name_tool -id "@rpath/$lib" "$f"
        rewrite_deps "$f" "loader_path"
    done
    for f in "$APP/Contents/Helpers/"*.so; do
        [ -f "$f" ] || continue
        # Backends live beside whisper-cli, one level above Frameworks.
        rewrite_deps "$f" "loader_path/../Frameworks"
    done
fi

if [ -f "$APP/Contents/Helpers/llama-completion" ]; then
    echo "build: fixing llama-completion dependencies"
    rewrite_deps "$APP/Contents/Helpers/llama-completion" "executable_path/../Frameworks"
    install_name_tool -add_rpath "@executable_path/../Frameworks" \
        "$APP/Contents/Helpers/llama-completion" 2>/dev/null || true

    for lib in $LLAMA_LIBS; do
        f="$APP/Contents/Frameworks/$lib"
        [ -f "$f" ] || continue
        install_name_tool -id "@rpath/$lib" "$f"
        rewrite_deps "$f" "loader_path"
    done
fi

# ---------------------------------------------------------------------------
# Verify there are no absolute Homebrew references left.
# ---------------------------------------------------------------------------
check_binary() {
    local bin="$1"
    if otool -L "$bin" | grep -Eq '(/opt/homebrew/|/usr/local/)'; then
        echo "build: ERROR: $bin still references absolute Homebrew paths:" >&2
        otool -L "$bin" >&2
        exit 1
    fi
}
for bin in "$APP/Contents/MacOS/Smersh" "$APP/Contents/Helpers/smersh-daemon" \
           "$APP/Contents/Helpers/smersh-rec" "$APP/Contents/Helpers/smersh-pb" \
           "$APP/Contents/Helpers/smersh-llm" \
           "$APP/Contents/Helpers/whisper-cli" \
           "$APP/Contents/Helpers/llama-completion" \
           "$APP/Contents/Helpers/"*.so \
           "$APP/Contents/Frameworks/"*.dylib; do
    [ -f "$bin" ] && check_binary "$bin"
done

# ---------------------------------------------------------------------------
# Ad-hoc code signature. TCC identifies the app by bundle id + cdhash; after a
# rebuild macOS may ask for microphone/accessibility permissions again.
# ---------------------------------------------------------------------------
echo "build: signing (ad-hoc)"
for f in "$APP/Contents/Frameworks/"*.dylib "$APP/Contents/Helpers/"*.so \
         "$APP/Contents/Helpers/whisper-cli" \
         "$APP/Contents/Helpers/llama-completion" \
         "$APP/Contents/Helpers/smersh-daemon" "$APP/Contents/Helpers/smersh-rec" \
         "$APP/Contents/Helpers/smersh-pb" "$APP/Contents/Helpers/smersh-llm" \
         "$APP/Contents/MacOS/Smersh"; do
    [ -f "$f" ] || continue
    codesign --force --sign - --timestamp=none "$f" >/dev/null 2>&1
done
codesign --force --sign - --timestamp=none "$APP" >/dev/null

echo "build: done -> $APP"
