#!/bin/bash
# Builds, zips and publishes a GitHub release for the version in Resources/Info.plist.
#   FFMPEG_DIR=build/ffmpeg ./scripts/release.sh     build and zip
#   ./scripts/release.sh --publish                   upload that zip as a GitHub release
# Bump CFBundleShortVersionString (and CFBundleVersion) first. Always sign with the same "Flick Signing"
# certificate, or everyone's permissions reset (SPEC §1).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
ZIP="build/Flick-$VERSION.zip"

if [ "${1:-}" = "--publish" ]; then
    # Publishes the zip you already built and checked, not a fresh build.
    [ -f "$ZIP" ] || { echo "No $ZIP yet: run ./scripts/release.sh first." >&2; exit 1; }
    git diff --quiet HEAD || { echo "Commit and push first: the release is tagged at HEAD." >&2; exit 1; }
    gh release create "v$VERSION" "$ZIP" --target "$(git rev-parse HEAD)" --title "Flick $VERSION" --generate-notes
    exit 0
fi

[ -n "${FFMPEG_DIR:-}" ] || { echo "Set FFMPEG_DIR to a static ffmpeg build (./scripts/build-ffmpeg.sh): releases must bundle it (SPEC §1)." >&2; exit 1; }
security find-certificate -c "${FLICK_SIGN_IDENTITY:-Flick Signing}" >/dev/null 2>&1 \
    || { echo "The signing certificate isn't in this keychain; releases must use the stable one." >&2; exit 1; }

./scripts/build-app.sh
[ -x build/Flick.app/Contents/Resources/bin/ffmpeg ] || { echo "ffmpeg didn't get bundled." >&2; exit 1; }
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent build/Flick.app "$ZIP"
echo "Built $ZIP"
echo "Check it, then run: ./scripts/release.sh --publish"
