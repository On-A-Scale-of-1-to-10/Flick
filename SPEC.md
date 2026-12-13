# Flick — Spec

*Status: agreed design, v1 · 2026-12-12*

Flick is a native macOS menu-bar utility. Long-press the middle mouse button on a file in Finder or on the Desktop and a radial menu appears at the cursor, offering conversions that fit the file type (documents → PDF, video → YouTube/proxy, images → email-ready/crop, and more). Everything runs silently in the background.

**Guiding principle:** invisible by default. No windows, no apps stealing focus. The only regular feedback is the menu-bar progress ring and a "done" notification.

---

## 1. Platform & distribution

| Decision | Choice |
|---|---|
| Audience | Me + my team. Not sold, not on the Mac App Store (the sandbox would block ffmpeg and Apple Events). |
| Repo | Public GitHub, **GPL-3.0** (required because ffmpeg is bundled with x264). |
| Language / UI | Swift, AppKit + SwiftUI. Menu-bar app (`LSUIElement`), no Dock icon. |
| Hardware | **Apple Silicon only** (arm64). |
| OS | **macOS 14 Sonoma+**. Liquid Glass on macOS 26 Tahoe, falling back to `NSVisualEffectView` frosted glass on 14/15. |
| Signing | **No paid Apple Developer account.** Every release is signed with one stable self-signed code-signing certificate, so macOS privacy permissions (TCC) persist across updates. Not notarized. |
| Install | Download from GitHub Releases. Teammates click "Open Anyway" once (System Settings → Privacy & Security). The README includes a one-line install script. |
| Updates | Check GitHub Releases and show a "new version available" notice. No silent auto-install. |
| ffmpeg | **Bundled** static arm64 build (~80 MB) inside the app bundle, so every Mac runs the same version. |

### Permissions required (one-time prompts)
- **Accessibility / Input Monitoring:** global event tap for the middle-button long-press and the hotkey.
- **Automation (Apple Events):** Finder (read selection), Keynote, Pages.
- **Notifications.**

The first launch includes an onboarding step that walks through granting these.

---

## 2. Invocation & targeting

- **Primary trigger:** long-press the **middle mouse button**.
  - Only triggers when **Finder or the Desktop** is under the cursor; everywhere else the middle button behaves normally.
  - A **short** middle-click is passed through unchanged (e.g. open link in new tab).
  - Hold threshold is configurable (default ~250 ms).
- **Fallback trigger:** **⌃⌥Space** (configurable), for trackpads and laptops.
- **Interaction:**
  - **Hold → flick → release** runs the slice under the cursor.
  - **Tap (quick press/release)** keeps the menu open. Then click, use arrow or number keys + Return, and Escape to close.
- **Target resolution (works like right-click):**
  - The file under the cursor is part of the current selection → act on the **whole selection**.
  - The file under the cursor isn't selected → select it and act on **just that file**.
  - The file under the cursor can't be determined via Accessibility → fall back to the current Finder selection.
- **Mixed selections:** the root ring shows **one slice per type group** ("2 images ▸", "1 video ▸", "1 Keynote ▸") plus an **"Any file" slice**. Each group slice opens that type's ring, and its actions apply only to those files.
- **Same-type multi-select:** treated as a single **batch**.

---

## 3. Radial menu design

- As native to Apple's design language as possible: SF Symbols, system materials, system accent color, light/dark aware. Follows the Human Interface Guidelines.
- About **280 px** in diameter, centered on the cursor, shifted inward near screen edges.
- **Max 8 slices per ring**, each with an icon and a short label.
- **Center hub:** shows the target ("Pitch.key", "30 images"). While a slice is hovered it previews the result ("→ 2000 px JPEG, ~400 KB").
- **Submenus swap in place** (no outward rings). The center becomes a back button. While still holding, resting on a submenu slice for ~350 ms opens it so the flick can continue; releasing on one opens it and keeps the menu open.
- **Fixed slice positions** for muscle memory, even if that leaves gaps:
  - **Top:** primary conversion
  - **Right:** share/email
  - **Left:** crop/trim
  - **Bottom:** More…
- Strong highlight on the hovered slice. Appear/transition animation ~120 ms.
- **Modifier:** holding **⌥** while choosing an action skips its adjust panel where one exists (currently crop) and saves straight away.
- **Repeat last action:** shown as a "Repeat: <action>" slice in the More… / Any file ring when the last action fits the new target. *Deviation, needs your call:* "flick toward the center" can't be told apart from "tap (release in the hub) keeps the menu open", so the center gesture isn't used for repeat.

---

## 4. Output, jobs & feedback

- **Output location:** next to the original, with a suffix: `Pitch.pdf`, `Shot_email.jpg`, `Clip_youtube.mp4`. If the name is taken, add `-2`, `-3`, and so on.
- **Never overwrite originals.** In-place actions (e.g. strip metadata) move the original to the **Trash** so it can be recovered.
- **Job queue:**
  - Video and audio jobs run **one at a time** (hardware encoder bound).
  - Image and PDF jobs run **in parallel**.
  - Document jobs run one at a time (they drive Keynote/Pages).
- **Progress:** the menu-bar icon shows a **progress ring**. Clicking it lists jobs with % and time remaining, plus ✕ to cancel.
- **Success:** a notification; clicking it **reveals the file in Finder**. Batches get one notification ("30 images done").
- **Failure:** **always** a notification with a plain-language reason ("Couldn't convert Pitch.pptx: missing font 'Gotham'"). Clicking it shows details and the log.
- **Partial output** from failed or cancelled jobs is deleted.
- **Sleep:** the app holds a power assertion while encoding.
- **Quit:** asks "N jobs running, quit anyway?" if jobs are active.

---

## 5. v1 actions

### Documents (.key, .pptx, .ppt, .docx, .doc, .pages)
- **→ PDF:** drives **Keynote** (.key/.pptx/.ppt) or **Pages** (.docx/.doc/.pages) via Apple Events.
  - The app is launched **hidden, without activating**, and never takes focus. Quit afterward only if Flick launched it.
  - If the app is already open with the user's documents, only close documents Flick opened. Don't touch the user's windows.
  - Known visible sign: the app's Dock icon may appear for a few seconds (accepted).
  - Auto-dismiss import/missing-font dialogs where possible. Hard **timeout** → fail with a notification.
  - **Warn when fonts are missing** (the main cause of bad output).
- No LibreOffice in v1.

### Video (.mov, .mp4, .m4v, .mxf, .avi, .mkv …)
Encoding defaults to **VideoToolbox (hardware)**. Each YouTube preset also has a **"max quality (slow)"** variant that uses libx264.

YouTube reference bitrates (SDR, from YouTube's published upload guidance):

| Resolution | 24/25/30 fps | 48/50/60 fps |
|---|---|---|
| 2160p | 35–45 Mbps | 53–68 Mbps |
| 1440p | 16 Mbps | 24 Mbps |
| 1080p | 8 Mbps | 12 Mbps |
| 720p | 5 Mbps | 7.5 Mbps |

- The x264 variants use these numbers. **Hardware presets use about 1.5×** to compensate for lower encoder efficiency.
- Common settings:
  - MP4 container with `+faststart`
  - H.264 High profile, 4:2:0, BT.709 tags
  - keep the **native frame rate**, deinterlace interlaced sources
  - **never upscale**
  - AAC-LC 48 kHz, 384 kbps stereo / 512 kbps 5.1

**Main ring:**
1. **YouTube (source size)**: keeps the source resolution and frame rate.
2. **YouTube 1080p**: downscales larger sources to 1080p.
3. **Compress to size…**: target picker (25 MB email/Slack, 100 MB, custom). Computes bitrate from duration. Always x264 2-pass (VideoToolbox can't hit a size reliably); lowers the resolution when the bitrate gets small (1080 → 720 → 540 → 360 short side).
4. **Extract audio**: WAV (PCM) or MP3 320k.
5. **Thumbnail frame**: midpoint frame → JPEG (option to pick a timestamp — not built yet).

**More…:**
6. **ProRes 422 Proxy** (for Resolve/Premiere editing).
7. **Vertical 9:16**: center crop, max 1080×1920.

### Audio (.wav, .aif, .mp3, .m4a, .flac)
- **Match loudness:** −14 LUFS (YouTube/streaming) or −23 LUFS (broadcast, EBU R128). Uses ffmpeg `loudnorm`, two-pass, linear gain, −1 dBTP. Output keeps the input format (lossy sources re-encoded at 320k MP3 / 256k AAC).

### Images (.png, .jpg, .heic, .tiff, .webp, .gif …)
- **Email-ready:**
  - Longest side capped at **2000 px** (never upscale).
  - **Automatic photo/screenshot detection:**
    - photo → **JPEG ~82%**
    - screenshot/flat graphic → **compressed PNG with reduced colors** (v1 shrinks the pixels instead; palette reduction isn't built yet)
  - Target **under ~500 KB**.
  - Convert to **sRGB**.
  - **Strip GPS/EXIF**, apply orientation to the pixels.
  - **Keep transparency** (never flatten to black).
  - Size cap and quality are configurable in Settings.
- **Crop:**
  - **Default (single image):** opens a small floating crop window with the box pre-placed on the subject or face (**Vision** saliency/face detection). Drag to move, drag a corner to resize (ratio locked), Return to save, Escape to cancel. *Changed 2026-12-12 at your request; this was the ⌥ behaviour.*
  - **⌥ + choose:** saves the automatic framing immediately, no UI.
  - **Batches are always automatic.**
  - Presets (checked 2026-12-12, see §9):
    - Instagram square 1080×1080, portrait 4:5 1080×1350, portrait 3:4 1080×1440 (these three share an "Instagram ›" submenu so the Crop ring stays within 8 slices), story/Reel 1080×1920
    - YouTube thumbnail 1280×720
    - LinkedIn / X link 1200×630, image 1600×900
    - Facebook cover 1640×624
    - **Custom…** (W×H or ratio)
- **HEIC → JPG**
- **Strip metadata** (no resize; original to the Trash). Keeps only the orientation tag. Lossless for PNG/TIFF; JPEG/HEIC are re-encoded at 95%.
- **Remove background:** Vision foreground mask → transparent PNG, on-device.
- **Markup** (single image; added 2026-12-12): a small Flick window over the image with pen, arrow, rectangle, ellipse and text, six colours, undo (⌘Z). Keys: P/A/R/O/T pick tools, Return saves, Escape cancels. Saves a full-resolution copy `<name>_markup.jpg` (PNG if the source is PNG or has transparency); the original is untouched. Marks can't be moved or edited after drawing; undo instead.

### PDF
- **Merge selected PDFs** (in Finder selection order; option to sort by name).
- **Compress PDF** (downsample images for email).

### Any file
- **Repeat last action**
- **Zip**
- **Copy path(s)**

---

## 6. Custom actions

- Folder: `~/Library/Application Support/Flick/Actions/`. Shared team presets live in the repo's `presets/` folder.
- One file per action (JSON or YAML) declaring:
  - `name`, `icon` (SF Symbol)
  - `types` (UTIs or extensions)
  - `ring` and optional `position`
  - `command`: **a single executable plus an argument array**, not a shell string; no shell scripts in v1
  - output suffix/extension
  - whether it's video-class (serial queue) or parallel
- Placeholders: `{input}`, `{output}`, `{basename}`, `{dir}`, `{ext}`, plus probed metadata such as `{width}`, `{height}`, `{fps}`, `{duration}`.
- `ffmpeg` resolves to the bundled binary (falls back to Homebrew's when no static build was bundled).
- Additions made while building:
  - `command` may also be an array of commands run in order (multi-pass), e.g. x264 2-pass.
  - Extra placeholders: `{half_duration}`, `{youtube_kbps}`, `{youtube_hw_kbps}` (1.5×), `{youtube_1080_kbps}`, `{youtube_1080_hw_kbps}`, `{audio_kbps}` (384 stereo / 512 surround), `{sample_rate}`, `{passlog}`.
  - Optional `id`, `preview` (hub text) and `position` (`top`, `topRight`, `right`, … `topLeft`).
  - `ring` values: `<type>.main` / `<type>.more` for `video`, `audio`, `image`, `pdf`, `document`, plus `any.main` and `video.audio` (the Extract audio submenu).
  - A user file with the same `id` as a built-in preset replaces it.
  - JSON only in v1 (no YAML).
- **The built-in video and audio presets use this same format**, so they can be tweaked without rebuilding.
- Image and document actions that need Apple frameworks (Vision, Keynote/Pages automation) remain built-in Swift.
- The folder is watched; new files appear in the ring immediately. Custom actions are marked as custom in the UI.

### Example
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

---

## 7. Settings (standard macOS Settings window)
- Trigger: middle-button hold duration, fallback hotkey (on/off; ⌃⌥Space can't be rebound yet).
- Email-ready: max dimension, quality/target size.
- Custom actions folder (reveal / reload).
- Launch at login.
- Permissions status with "Fix" buttons.

---

## 8. Later (not v1)
Trim (needs a panel) · Captions/.srt via on-device Whisper (~500 MB model) · OCR searchable PDF · GIF from clip · WebP in/out · Split PDF · Rename with date prefix · LibreOffice fallback for .docx/.pptx (fully invisible) · HEVC presets · cross-type "Make shareable" · rename the app if a better name comes along.

---

## 9. Open items to verify during build
- Confirm the social crop sizes against each platform's current specs.
  - 2026-12-12 web check (mostly third-party guides, not platform pages): Instagram 1080×1080, 1080×1350 and 1080×1920 confirmed, though some 2026 guides now recommend 3:4 (1080×1440) for portrait. YouTube thumbnail 1280×720 confirmed on YouTube Help. Link previews are usually given as 1200×630 (1.91:1) rather than 1200×627. Facebook's cover is shown at 851×315; 1640×624 and X 1600×900 weren't confirmed.
  - Decided: link preset changed to 1200×630, Instagram 3:4 (1080×1440) added, Facebook 1640×624 and X 1600×900 kept as they are.
- Confirm "Flick" doesn't clash with existing macOS apps or GitHub projects.
- Confirm that Keynote/Pages hidden launch + Apple Events export never activates the app on macOS 14–26.
- Confirm that self-signed certificate signing keeps TCC permissions across updates on macOS 14–26.
  - macOS 26.6: signing with the "Flick Signing" cert gives a designated requirement of bundle ID + certificate leaf, and Accessibility survived rebuilds with changed code. An entry granted to an older ad-hoc build doesn't match and must be cleared first (`tccutil reset Accessibility io.github.on-a-scale-of-1-to-10.flick`). Still to check: macOS 14/15, and an update installed over an older copy on a teammate's Mac.
- Check that Accessibility can reliably identify the file under the cursor in icon, list, column and gallery views and on the Desktop.
  - macOS 26.6: works in list, icon, column and gallery views. The file URL sits on the item's name field/image as a file-reference `AXURL`. Selection comes from the view's `AXSelectedRows`/`AXSelectedChildren`, and setting that attribute selects the held item. Gallery's large preview has no URL, so it falls back to the Finder selection (which is what it shows). Desktop not yet checked. When nothing identifiable is under the cursor, the Finder selection is read over Apple Events, which needs Automation permission for Finder.
- Keynote/Pages export is written but **untested**: running it needs Flick's Automation permission, granted by a person. Scripts compile against both apps' dictionaries. Font warnings only work for .docx/.pptx (Keynote/Pages files don't expose fonts).
- ⌃⌥Space is macOS's default "Select next input source" shortcut. It only clashes for people with more than one input source, but it may be worth a different default.
- ffmpeg: releases bundle a static arm64 ffmpeg/ffprobe 9.1 built from pinned sources by `scripts/build-ffmpeg.sh` (GPL build with libx264 and LAME; links only macOS system libraries). Licences and source links in `Resources/THIRD-PARTY.txt`, also shipped inside the app.
- Liquid Glass needs the macOS 26 SDK (Xcode 26). The build Mac currently has only Command Line Tools (Swift 5.10, macOS 14.4 SDK), so until Xcode is installed the menu uses the `NSVisualEffectView` fallback everywhere.
