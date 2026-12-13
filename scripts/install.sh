#!/bin/bash
# Installs or updates Flick from the latest GitHub release into /Applications.
#   curl -fsSL https://raw.githubusercontent.com/On-A-Scale-of-1-to-10/Flick/main/scripts/install.sh | bash
set -euo pipefail

REPO="On-A-Scale-of-1-to-10/Flick"
url=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" \
    | grep -o '"browser_download_url": *"[^"]*\.zip"' | head -1 | cut -d'"' -f4)
[ -n "$url" ] || { echo "No Flick release found on GitHub." >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
echo "Downloading $url"
curl -fsSL "$url" -o "$tmp/Flick.zip"
ditto -x -k "$tmp/Flick.zip" "$tmp"
[ -d "$tmp/Flick.app" ] || { echo "The download didn't contain Flick.app." >&2; exit 1; }

if pgrep -xq Flick; then osascript -e 'tell application id "io.github.on-a-scale-of-1-to-10.flick" to quit' >/dev/null 2>&1 || true; sleep 2; fi
rm -rf /Applications/Flick.app
mv "$tmp/Flick.app" /Applications/
open /Applications/Flick.app
echo "Flick is installed in /Applications. Grant the permissions it asks for in Settings."
