# Flick

A macOS menu-bar utility: long-press the middle mouse button on a file in Finder and flick a radial menu to convert it. See [SPEC.md](SPEC.md).

Apple Silicon · macOS 14+ · GPL-3.0

## Build

Needs the Swift toolchain (Xcode or Command Line Tools).

```bash
./scripts/build-app.sh
open build/Flick.app
```

Builds are signed with a self-signed code-signing certificate named **Flick Signing** (Keychain Access → Certificate Assistant → Create a Certificate…, Identity Type: Self Signed Root, Certificate Type: Code Signing). A stable certificate keeps macOS privacy permissions across rebuilds. Without it the script signs ad hoc and Accessibility has to be re-granted after every build. Set `FLICK_SIGN_IDENTITY` to use a different certificate name.
