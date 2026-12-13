# Flick

Long-press the middle mouse button on a file in Finder or on the Desktop, and flick a radial menu to convert it: documents → PDF, video → YouTube or a smaller file, images → email-ready or cropped, and more. Everything runs in the background. The only regular sign is a progress ring in the menu bar and a "done" notification.

Apple Silicon · macOS 14+ · GPL-3.0 · design decisions in [SPEC.md](SPEC.md)

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/On-A-Scale-of-1-to-10/Flick/main/scripts/install.sh | bash
```

Or download the zip from [Releases](https://github.com/On-A-Scale-of-1-to-10/Flick/releases), move Flick.app to Applications and open it. Flick isn't notarized, so the first time macOS blocks it: open **System Settings → Privacy & Security** and click **Open Anyway**.

On first launch Flick opens its Settings, which lists each permission with a **Fix** button:

- **Accessibility**: the middle-button trigger and finding the file under the cursor.
- **Automation** for Finder (reading the selection), Keynote and Pages (exporting PDFs). macOS asks the first time each is used.
- **Notifications**: done and failure messages.

Updating: run the install line again, or use **Check for Updates…** in the menu. Your permissions carry over.

## Use

- **Hold the middle button** on a file (about ¼ s) and the ring appears at the cursor. **Flick** toward a slice and **let go** to run it. A short middle-click still does whatever it did before.
- **Let go in the middle** to keep the ring open: click a slice, or use the arrow keys or 1–8 then Return. Escape or a click elsewhere closes it; the centre goes back from a submenu.
- **⌃⌥Space** opens the ring for the Finder selection, for trackpads.
- Holding on a selected file acts on the whole selection, as right-click does. Mixed selections show one slice per type.
- Cropping one image opens a small window with the box placed on the subject: drag it, drag a corner to resize, Return to save. Hold **⌥** while choosing to skip the window and save the automatic framing. Batches are always automatic.
- **Markup** (one image) opens a small window to draw, add arrows, rectangles, ellipses and text. Return saves a `_markup` copy.
- Output goes next to the original (`Clip_youtube.mp4`, `Shot_email.jpg`) and never overwrites anything. Strip metadata replaces the file and moves the original to the Trash.
- Click the menu-bar icon to see jobs, time left, and cancel.

## Custom actions

Drop a JSON file in `~/Library/Application Support/Flick/Actions/` and it appears in the ring at once, marked "custom". The built-in video presets in [`presets/`](presets) use the same format, so copy one to start. A file with the same `id` as a built-in replaces it.

```json
{
  "name": "ProRes Proxy",
  "icon": "film.stack",
  "types": ["public.movie"],
  "ring": "video.more",
  "queue": "serial",
  "suffix": "_proxy",
  "ext": "mov",
  "command": ["ffmpeg", "-i", "{input}", "-c:v", "prores_videotoolbox", "-profile:v", "proxy", "-c:a", "pcm_s16le", "{output}"]
}
```

`command` is an executable plus arguments (never a shell string), or a list of them for multi-pass. `ffmpeg` means the copy inside Flick. The placeholders and ring names are listed in [SPEC.md §6](SPEC.md#6-custom-actions).

## Build

Needs the Swift toolchain (Xcode or Command Line Tools) on Apple Silicon.

```bash
./scripts/build-app.sh
open build/Flick.app
```

- **Signing:** builds are signed with a self-signed code-signing certificate named **Flick Signing**, made in Certificate Assistant (`/System/Library/CoreServices/Certificate Assistant.app` → Create a Certificate…, Identity Type: Self Signed Root, Certificate Type: Code Signing). A stable certificate keeps macOS permissions across builds and updates; without it the script signs ad hoc and Accessibility has to be granted again after every build. **Back the certificate up** (export a .p12 from Keychain Access): every release must be signed with it.
- **ffmpeg:** releases bundle a static arm64 ffmpeg and ffprobe built from pinned sources by `./scripts/build-ffmpeg.sh` (ffmpeg 9.1 + x264 + LAME, about 10 minutes, output in `build/ffmpeg`). Without it, dev builds use Homebrew's ffmpeg.
- **Release:** bump the version in `Resources/Info.plist`, then `FFMPEG_DIR=build/ffmpeg ./scripts/release.sh`, check the zip, and `./scripts/release.sh --publish` (uploads that same zip; commit and push first).

## Licence

GPL-3.0. Releases bundle ffmpeg (GPL build), x264 (GPL) and LAME (LGPL); see [Resources/THIRD-PARTY.txt](Resources/THIRD-PARTY.txt) for versions and source links.

Developer checks, all run against the built binary:

```bash
build/Flick.app/Contents/MacOS/Flick --self-test                       # logic checks
build/Flick.app/Contents/MacOS/Flick --run image.email ~/Desktop/a.jpg   # run one action headless (no id lists them)
build/Flick.app/Contents/MacOS/Flick --debug-ring /tmp/ring.png a.mov  # render the ring for some files to PNGs
build/Flick.app/Contents/MacOS/Flick --debug-ax 400 300                 # log Finder's Accessibility tree at a point
```
