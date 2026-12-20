# Releasing & Apple Notarization Guide

NDBus can be built locally with ad-hoc signing for development, or signed and notarized with an **Apple Developer ID Application** certificate for smooth Gatekeeper-approved distribution on GitHub Releases.

## 1. One-Time Setup (After Developer ID Approval)

1. Install your **Developer ID Application** certificate in Keychain Access and verify its exact identity name:
   ```bash
   security find-identity -v -p codesigning
   ```
   Copy the full string, e.g. `Developer ID Application: Your Name (ABCDE12345)`.

2. Create an app-specific password at [appleid.apple.com](https://appleid.apple.com) and save a `notarytool` keychain profile once:
   ```bash
   xcrun notarytool store-credentials "ndbus-notary" \
     --apple-id "you@example.com" \
     --team-id "ABCDE12345" \
     --password "xxxx-xxxx-xxxx-xxxx"
   ```

## 2. Run Pre-Release Verification

```bash
swift test
Drivers/NDBusMic/test-driver.sh
```

Both suites should pass with 0 failures and 0 compiler warnings.

## 3. Build, Sign, Notarize & Package

Run `Scripts/release.sh` with your Developer ID and keychain profile:

```bash
Scripts/release.sh \
  --version 1.0.0 \
  --build-number 1 \
  --arch universal \
  --sign-identity "Developer ID Application: Your Name (ABCDE12345)" \
  --notarize \
  --keychain-profile "ndbus-notary" \
  --output release
```

What this automatically performs:
1. Compiles a **Universal Binary (`arm64` + `x86_64`)** `NDBus.app` with all 10 `.lproj` localizations and icon.
2. Signs `NDBus.app` with Hardened Runtime (`--options runtime --timestamp`) and `Scripts/NDBus.entitlements` (`com.apple.security.device.audio-input`).
3. Compiles and signs the Universal `NDBusMic.driver` HAL plug-in.
4. Submits `NDBus.app` and `NDBusMic.driver` to Apple's notarization service (`xcrun notarytool submit --wait`), staples the ticket onto `NDBus.app`, and verifies via `spctl -a -vvv`.
5. Packages the release artifacts in `release/`:
   - **`NDBus-<version>-macOS-Universal.dmg`**: Modern 2-icon obsidian glass drag-and-drop installer containing only `NDBus.app` (with `NDBusMic.driver` embedded inside `Contents/Resources/` for one-click Setup Guide installation) and an `Applications` symlink, styled with a Retina multi-representation `.background/background.tiff` (`--write-dmg-bg` + `tiffutil -cathidpicheck`), `.VolumeIcon.icns`, and Finder window layout (signed, notarized, and stapled when `--notarize` is enabled).
   - **`NDBus-<version>-macOS-Universal.zip`**: Full archive containing `NDBus.app`, standalone `NDBusMic.driver`, CLI scripts (`Install.command`, `Uninstall.command`, `install-driver.sh`), `README.md`, and `LICENSE`.
   - **`SHA256SUMS.txt`**: SHA-256 checksums for both archives.

> **Headless CI note:** Pass `--plain-dmg` to `Scripts/release.sh` when running on a headless CI runner without a logged-in Finder GUI session to skip AppleScript window styling while still bundling the 2-icon layout, `.background/background.tiff`, and `.VolumeIcon.icns`.

## 4. Publish on GitHub Releases

1. Tag the release:
   ```bash
   git tag -a v1.0.0 -m "Release v1.0.0"
   git push origin v1.0.0
   ```
2. Upload the generated files from `release/` to the GitHub Release:
   - `NDBus-1.0.0-macOS-Universal.dmg`
   - `NDBus-1.0.0-macOS-Universal.zip`
   - `SHA256SUMS.txt`

> **Building without a Developer ID yet?** Omit `--sign-identity`, `--notarize`, and `--keychain-profile` to generate an ad-hoc signed Universal `.zip` and `.dmg` for local testing.
