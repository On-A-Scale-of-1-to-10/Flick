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

# shortcut: ad-hoc signature, so TCC permissions reset on every rebuild; switch to the stable self-signed cert (SPEC §1) before the first release.
codesign --force --sign "${FLICK_SIGN_IDENTITY:--}" "$APP"

echo "Built $APP"
