#!/bin/bash
# Builds build/Flick.app (arm64, release) from the Swift package.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64

APP=build/Flick.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --arch arm64 --show-bin-path)/Flick" "$APP/Contents/MacOS/Flick"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# One stable self-signed cert keeps macOS privacy permissions across builds and updates (SPEC §1).
IDENTITY="${FLICK_SIGN_IDENTITY:-Flick Signing}"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    codesign --force --sign "$IDENTITY" "$APP"
else
    echo "warning: no '$IDENTITY' certificate in the keychain; signing ad hoc, so Accessibility must be re-granted after every build" >&2
    codesign --force --sign - "$APP"
fi

echo "Built $APP"
