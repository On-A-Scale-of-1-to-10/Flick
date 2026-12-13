#!/bin/bash
# Builds build/Flick.app (arm64, release) from the Swift package.
#   FFMPEG_DIR=/path/to/static/ffmpeg-build ./scripts/build-app.sh   bundles ffmpeg + ffprobe (SPEC §1)
#   FLICK_SIGN_IDENTITY="Other Cert" ./scripts/build-app.sh          signs with a different certificate
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 2>&1 | grep -v -E "xcrun: error|XCTest|^\s*$" || true
BIN="$(swift build -c release --arch arm64 --show-bin-path 2>/dev/null)/Flick"
[ -x "$BIN" ] || { echo "build failed" >&2; exit 1; }
"$BIN" --self-test >/dev/null

APP=build/Flick.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Flick"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R presets "$APP/Contents/Resources/presets"
cp Resources/THIRD-PARTY.txt LICENSE "$APP/Contents/Resources/"

if [ -n "${FFMPEG_DIR:-}" ]; then
    mkdir -p "$APP/Contents/Resources/bin"
    for tool in ffmpeg ffprobe; do
        cp "$FFMPEG_DIR/$tool" "$APP/Contents/Resources/bin/$tool"
        # A Homebrew build links dozens of dylibs that won't exist on teammates' Macs.
        if otool -L "$APP/Contents/Resources/bin/$tool" | tail -n +2 | grep -v -E "/usr/lib/|/System/Library/" | grep -q .; then
            echo "error: $FFMPEG_DIR/$tool isn't a static build (it links non-system libraries)" >&2
            exit 1
        fi
    done
else
    echo "note: no FFMPEG_DIR; video/audio actions will use ffmpeg from Homebrew if installed" >&2
fi

# One stable self-signed cert keeps macOS privacy permissions across builds and updates (SPEC §1).
IDENTITY="${FLICK_SIGN_IDENTITY:-Flick Signing}"
if ! security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    echo "warning: no '$IDENTITY' certificate in the keychain; signing ad hoc, so Accessibility must be re-granted after every build" >&2
    IDENTITY="-"
fi
for tool in "$APP"/Contents/Resources/bin/*; do
    [ -e "$tool" ] && codesign --force --sign "$IDENTITY" "$tool"
done
codesign --force --sign "$IDENTITY" "$APP"

echo "Built $APP"
