#!/bin/bash
# Builds the static arm64 ffmpeg + ffprobe that releases bundle (SPEC §1), from pinned sources:
#   ffmpeg 9.1 (GPL build) + libx264 r3222 (GPL) + LAME 4.1 (LGPL). Only macOS system libraries are linked.
#   ./scripts/build-ffmpeg.sh            → build/ffmpeg/ffmpeg, build/ffmpeg/ffprobe
#   FFMPEG_DIR=build/ffmpeg ./scripts/release.sh
# Needs Xcode or Command Line Tools; no Homebrew packages.
set -euo pipefail
cd "$(dirname "$0")/.."

FFMPEG_URL=https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz
FFMPEG_SHA=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
LAME_URL=https://downloads.sourceforge.net/project/lame/lame/4.1/lame-4.1.tar.gz
LAME_SHA=9e429838b6f7d222c1c8b13aba22adf51a3dbb5e85ef835a1a9dc3d17967bb11
X264_GIT=https://code.videolan.org/videolan/x264.git
X264_REV=b35605ace3ddf7c1a5d67a2eb553f034aef41d55

ROOT="$PWD/build/ffmpeg-src"
PREFIX="$ROOT/prefix"
OUT="$PWD/build/ffmpeg"
JOBS=$(sysctl -n hw.ncpu)
export CFLAGS="-arch arm64 -mmacosx-version-min=14.0 -O2"
export LDFLAGS="-arch arm64 -mmacosx-version-min=14.0"
mkdir -p "$ROOT" "$PREFIX" "$OUT"

fetch() {  # url sha256 → verified file in $ROOT
    local file="$ROOT/$(basename "$1")"
    [ -f "$file" ] || curl -fL --retry 3 -o "$file" "$1"
    echo "$2  $file" | shasum -a 256 -c - >/dev/null || { echo "checksum mismatch: $file" >&2; rm -f "$file"; exit 1; }
    echo "$file"
}

echo "== x264"
if [ ! -d "$ROOT/x264" ]; then git clone --quiet "$X264_GIT" "$ROOT/x264"; fi
git -C "$ROOT/x264" checkout --quiet "$X264_REV"
(cd "$ROOT/x264" && ./configure --prefix="$PREFIX" --enable-static --disable-cli --enable-pic \
    --extra-cflags="$CFLAGS" --extra-ldflags="$LDFLAGS" >/dev/null && make -j"$JOBS" >/dev/null && make install >/dev/null)

echo "== LAME"
tar -xzf "$(fetch "$LAME_URL" "$LAME_SHA")" -C "$ROOT"
(cd "$ROOT"/lame-4.1 && ./configure --prefix="$PREFIX" --enable-static --disable-shared --disable-frontend --disable-decoder >/dev/null \
    && make -j"$JOBS" >/dev/null && make install >/dev/null)

# ffmpeg finds x264 through pkg-config, which macOS doesn't ship; this stand-in answers for the static build above.
cat > "$ROOT/pkg-config" <<EOF
#!/bin/bash
case "\$*" in
  --version) echo 0.29.2; exit 0 ;;
  *--modversion*) echo 0.164 ;;
  *--cflags*) echo "-I$PREFIX/include" ;;
  *--libs*) echo "-L$PREFIX/lib -lx264 -lpthread -lm" ;;
esac
case "\$*" in *x264*) exit 0 ;; *) exit 1 ;; esac
EOF
chmod +x "$ROOT/pkg-config"

echo "== ffmpeg"
tar -xJf "$(fetch "$FFMPEG_URL" "$FFMPEG_SHA")" -C "$ROOT"
cd "$ROOT"/ffmpeg-9.1
./configure --prefix="$PREFIX" --pkg-config="$ROOT/pkg-config" --cc=clang --arch=arm64 \
    --enable-gpl --enable-static --disable-shared --disable-autodetect --disable-network --disable-doc --disable-ffplay --disable-debug \
    --enable-videotoolbox --enable-audiotoolbox --enable-zlib --enable-libx264 --enable-libmp3lame \
    --extra-cflags="$CFLAGS -I$PREFIX/include" --extra-ldflags="$LDFLAGS -L$PREFIX/lib" >/dev/null
make -j"$JOBS" >/dev/null
cp ffmpeg ffprobe "$OUT/"
strip "$OUT/ffmpeg" "$OUT/ffprobe"

if otool -L "$OUT/ffmpeg" "$OUT/ffprobe" | grep -v ':$' | grep -v -E "/usr/lib/|/System/Library/" | grep -q .; then
    echo "error: the build links non-system libraries" >&2; exit 1
fi
"$OUT/ffmpeg" -hide_banner -version | head -1
echo "Built $OUT/ffmpeg and $OUT/ffprobe"
