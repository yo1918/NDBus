#!/bin/bash
# Builds, signs, optionally notarizes, and packages NDBus for GitHub Releases (.zip + .dmg + SHA256SUMS).
#   Scripts/release.sh [--version <semver>] [--build-number <n>] [--arch native|universal]
#                      [--sign-identity <id>] [--notarize] [--keychain-profile <profile>]
#                      [--output <dir>] [--skip-dmg] [--plain-dmg]
set -euo pipefail

VERSION="${NDBUS_VERSION:-1.0.0}"
BUILD_NUMBER="${NDBUS_BUILD_NUMBER:-1}"
ARCH=universal
SIGN_IDENTITY="${NDBUS_SIGN_IDENTITY:--}"
NOTARIZE=0
KEYCHAIN_PROFILE="${NDBUS_NOTARY_PROFILE:-}"
OUTPUT=release
SKIP_DMG=0
PLAIN_DMG=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) VERSION="${2:?--version requires a value}"; shift 2 ;;
        --build-number) BUILD_NUMBER="${2:?--build-number requires a value}"; shift 2 ;;
        --arch) ARCH="${2:?--arch requires a value}"; shift 2 ;;
        --sign-identity) SIGN_IDENTITY="${2:?--sign-identity requires a value}"; shift 2 ;;
        --notarize) NOTARIZE=1; shift ;;
        --keychain-profile) KEYCHAIN_PROFILE="${2:?--keychain-profile requires a value}"; shift 2 ;;
        --output) OUTPUT="${2:?--output requires a value}"; shift 2 ;;
        --skip-dmg) SKIP_DMG=1; shift ;;
        --plain-dmg) PLAIN_DMG=1; shift ;;
        -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

if [[ "$NOTARIZE" == 1 ]]; then
    if [[ "$SIGN_IDENTITY" == "-" ]]; then
        echo "Error: --notarize requires a Developer ID --sign-identity (ad-hoc '-' cannot be notarized)." >&2
        exit 2
    fi
    if [[ -z "$KEYCHAIN_PROFILE" ]]; then
        echo "Error: --keychain-profile <name> is required with --notarize (created via xcrun notarytool store-credentials)." >&2
        exit 2
    fi
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

ARCH_LABEL="$( [[ "$ARCH" == universal ]] && echo "Universal" || uname -m )"
PKG_NAME="NDBus-${VERSION}-macOS-${ARCH_LABEL}"
STAGE_DIR="$OUTPUT/${PKG_NAME}"
TMP_DIR="$OUTPUT/.release-tmp.$$"
DMG_DEV=""

cleanup() {
    if [[ -n "$DMG_DEV" ]]; then
        hdiutil detach "$DMG_DEV" >/dev/null 2>&1 || hdiutil detach -force "$DMG_DEV" >/dev/null 2>&1 || true
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR" "$TMP_DIR"

echo "==> 1/5 Building NDBus.app (version $VERSION, arch $ARCH)"
"$ROOT/Scripts/build-app.sh" \
    --configuration release \
    --arch "$ARCH" \
    --version "$VERSION" \
    --build-number "$BUILD_NUMBER" \
    --sign-identity "$SIGN_IDENTITY" \
    --output "$STAGE_DIR"

echo "==> 2/5 Building NDBusMic.driver (Universal arm64 + x86_64)"
"$ROOT/Drivers/NDBusMic/build-driver.sh" \
    --sign-identity "$SIGN_IDENTITY" \
    "$STAGE_DIR"

echo "==> 3/5 Copying CLI installers and docs for .zip archive"
cp "$ROOT/Scripts/Install.command" "$STAGE_DIR/Install.command"
cp "$ROOT/Scripts/Uninstall.command" "$STAGE_DIR/Uninstall.command"
cp "$ROOT/Scripts/install-driver.sh" "$STAGE_DIR/install-driver.sh"
chmod +x "$STAGE_DIR/Install.command" "$STAGE_DIR/Uninstall.command" "$STAGE_DIR/install-driver.sh"
[[ -f "$ROOT/README.md" ]] && cp "$ROOT/README.md" "$STAGE_DIR/README.md"
[[ -f "$ROOT/LICENSE" ]] && cp "$ROOT/LICENSE" "$STAGE_DIR/LICENSE"

if [[ "$NOTARIZE" == 1 ]]; then
    echo "==> 4/5 Submitting app & driver for Apple notarization (profile: $KEYCHAIN_PROFILE)"
    ditto -c -k --keepParent "$STAGE_DIR/NDBus.app" "$TMP_DIR/app.zip"
    xcrun notarytool submit "$TMP_DIR/app.zip" --keychain-profile "$KEYCHAIN_PROFILE" --wait
    xcrun stapler staple "$STAGE_DIR/NDBus.app"
    xcrun stapler validate "$STAGE_DIR/NDBus.app"

    ditto -c -k --keepParent "$STAGE_DIR/NDBusMic.driver" "$TMP_DIR/driver.zip"
    xcrun notarytool submit "$TMP_DIR/driver.zip" --keychain-profile "$KEYCHAIN_PROFILE" --wait

    spctl -a -vvv "$STAGE_DIR/NDBus.app"
else
    echo "==> 4/5 Skipping notarization (pass --sign-identity + --notarize --keychain-profile after Developer ID approval)"
fi

echo "==> 5/5 Creating release archives (.zip + obsidian 2-icon .dmg)"
ZIP_PATH="$OUTPUT/${PKG_NAME}.zip"
rm -f "$ZIP_PATH"
(cd "$OUTPUT" && ditto -c -k --sequesterRsrc --keepParent "$PKG_NAME" "${PKG_NAME}.zip")

DMG_PATH="$OUTPUT/${PKG_NAME}.dmg"
if [[ "$SKIP_DMG" == 0 ]]; then
    rm -f "$DMG_PATH"
    VOL_NAME="NDBus ${VERSION}"
    DMG_STAGE="$TMP_DIR/dmg-root"
    DMG_BG_TMP="$TMP_DIR/dmg-bg"
    RW_DMG="$TMP_DIR/rw.dmg"
    mkdir -p "$DMG_STAGE/.background" "$DMG_BG_TMP"

    # Only two visible root items in the DMG: NDBus.app and Applications symlink
    ditto "$STAGE_DIR/NDBus.app" "$DMG_STAGE/NDBus.app"
    ln -s /Applications "$DMG_STAGE/Applications"

    # Generate Retina obsidian glass background TIFF (1x 72 DPI + 2x 144 DPI)
    "$STAGE_DIR/NDBus.app/Contents/MacOS/NDBus" --write-dmg-bg "$DMG_BG_TMP" >/dev/null
    /usr/bin/tiffutil -cathidpicheck \
        "$DMG_BG_TMP/dmg-bg.png" \
        "$DMG_BG_TMP/dmg-bg@2x.png" \
        -out "$DMG_STAGE/.background/background.tiff" >/dev/null

    STAGE_KB="$(du -sk "$DMG_STAGE" | awk '{print $1}')"
    DMG_MB="$(( (STAGE_KB / 1024) + 28 ))"

    hdiutil create \
        -volname "$VOL_NAME" \
        -srcfolder "$DMG_STAGE" \
        -size "${DMG_MB}m" \
        -fs HFS+ \
        -fsargs "-c c=64,a=16,e=16" \
        -ov \
        -format UDRW \
        "$RW_DMG" >/dev/null

    ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
    DMG_DEV="$(printf '%s\n' "$ATTACH_OUT" | awk '/^\/dev\// { print $1; exit }')"
    MOUNT_POINT="$(printf '%s\n' "$ATTACH_OUT" | awk -F'\t' '/\/Volumes\// { gsub(/^[ \t]+|[ \t]+$/, "", $NF); print $NF; exit }')"
    if [[ -z "$DMG_DEV" || -z "$MOUNT_POINT" || ! -d "$MOUNT_POINT" ]]; then
        echo "Error: Failed to determine mounted DMG device/path from hdiutil attach:" >&2
        echo "$ATTACH_OUT" >&2
        exit 1
    fi
    MOUNTED_NAME="$(basename "$MOUNT_POINT")"
    mdutil -i off "$MOUNT_POINT" >/dev/null 2>&1 || true

    if [[ "$PLAIN_DMG" == 0 ]]; then
        echo "    Styling Finder installer window (660x420 obsidian glass layout)..."
        BG_POSIX="$MOUNT_POINT/.background/background.tiff"
        /usr/bin/osascript - "$MOUNTED_NAME" "$BG_POSIX" <<'APPLESCRIPT'
on run argv
    set diskName to item 1 of argv
    set bgPosixPath to item 2 of argv
    set bgFile to POSIX file bgPosixPath
    tell application "Finder"
        tell disk diskName
            open
            set current view of container window to icon view
            set toolbar visible of container window to false
            set statusbar visible of container window to false
            try
                set pathbar visible of container window to false
            end try
            try
                set sidebar width of container window to 0
            end try
            set the bounds of container window to {200, 120, 860, 540}
            set viewOptions to the icon view options of container window
            set arrangement of viewOptions to not arranged
            set icon size of viewOptions to 128
            set text size of viewOptions to 13
            set background picture of viewOptions to bgFile
            set position of item "NDBus.app" of container window to {180, 215}
            set position of item "Applications" of container window to {480, 215}
            close
            open
            update without registering applications
            delay 1
            close
        end tell
    end tell
end run
APPLESCRIPT
        for _ in 1 2 3 4 5; do
            [[ -f "$MOUNT_POINT/.DS_Store" ]] && break
            sleep 1
        done
    else
        echo "    Skipping Finder window styling (--plain-dmg)"
    fi

    # Install custom volume icon and Finder visibility flags after Finder finishes writing .DS_Store
    cp "$STAGE_DIR/NDBus.app/Contents/Resources/NDBus.icns" "$MOUNT_POINT/.VolumeIcon.icns"
    if [[ -x /usr/bin/SetFile ]]; then
        /usr/bin/SetFile -a V "$MOUNT_POINT/.VolumeIcon.icns"
        /usr/bin/SetFile -a V "$MOUNT_POINT/.background"
        /usr/bin/SetFile -a C "$MOUNT_POINT"
    fi

    sync

    DETACHED=0
    for _ in 1 2 3 4 5; do
        if hdiutil detach "$DMG_DEV" >/dev/null 2>&1; then
            DETACHED=1
            break
        fi
        sleep 1
    done
    if [[ "$DETACHED" == 0 ]]; then
        hdiutil detach "$DMG_DEV"
    fi
    DMG_DEV=""

    hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG_PATH" >/dev/null
    rm -f "$RW_DMG"

    if [[ "$NOTARIZE" == 1 ]]; then
        codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
        xcrun notarytool submit "$DMG_PATH" --keychain-profile "$KEYCHAIN_PROFILE" --wait
        xcrun stapler staple "$DMG_PATH"
        xcrun stapler validate "$DMG_PATH"
        spctl -a -t open --context context:primary-signature -vvv "$DMG_PATH"
    fi
fi

(
    cd "$OUTPUT"
    ARTIFACTS=("${PKG_NAME}.zip")
    [[ "$SKIP_DMG" == 0 ]] && ARTIFACTS+=("${PKG_NAME}.dmg")
    shasum -a 256 "${ARTIFACTS[@]}" > SHA256SUMS.txt
)

echo "Release artifacts ready in: $OUTPUT/"
ls -lh "$OUTPUT/${PKG_NAME}.zip" $( [[ "$SKIP_DMG" == 0 ]] && echo "$DMG_PATH" ) "$OUTPUT/SHA256SUMS.txt"
