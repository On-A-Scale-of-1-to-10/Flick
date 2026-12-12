#!/bin/bash
# Builds, zips and publishes a GitHub release for the version in Resources/Info.plist.
#   FFMPEG_DIR=/path/to/static/ffmpeg ./scripts/release.sh
# Bump CFBundleShortVersionString (and CFBundleVersion) first. Always sign with the same "Flick Signing"
# certificate, or everyone's permissions reset (SPEC §1).
set -euo pipefail
cd "$(dirname "$0")/.."

[ -n "${FFMPEG_DIR:-}" ] || { echo "Set FFMPEG_DIR to a static ffmpeg build: releases must bundle it (SPEC §1)." >&2; exit 1; }
security find-certificate -c "${FLICK_SIGN_IDENTITY:-Flick Signing}" >/dev/null 2>&1 \
    || { echo "The signing certificate isn't in this keychain; releases must use the stable one." >&2; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
./scripts/build-app.sh
ZIP="build/Flick-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent build/Flick.app "$ZIP"
echo "Built $ZIP"

if [ "${1:-}" = "--publish" ]; then
    gh release create "v$VERSION" "$ZIP" --title "Flick $VERSION" --generate-notes
else
    echo "Check it, then run: ./scripts/release.sh --publish"
fi
