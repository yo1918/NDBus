#!/bin/bash
# Builds, signs, optionally notarizes, and packages NDBus for GitHub Releases (.zip + .dmg + SHA256SUMS).
#   Scripts/release.sh [--version <semver>] [--build-number <n>] [--arch native|universal]
#                      [--sign-identity <id>] [--notarize] [--keychain-profile <profile>]
#                      [--output <dir>] [--skip-dmg]
set -euo pipefail

VERSION="${NDBUS_VERSION:-1.0.0}"
BUILD_NUMBER="${NDBUS_BUILD_NUMBER:-1}"
ARCH=universal
SIGN_IDENTITY="${NDBUS_SIGN_IDENTITY:--}"
NOTARIZE=0
KEYCHAIN_PROFILE="${NDBUS_NOTARY_PROFILE:-}"
OUTPUT=release
SKIP_DMG=0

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
        echo "Error: --notarize requires --keychain-profile <name> (created via xcrun notarytool store-credentials)." >&2
        exit 2
    fi
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

ARCH_LABEL="$( [[ "$ARCH" == universal ]] && echo "Universal" || uname -m )"
PKG_NAME="NDBus-${VERSION}-macOS-${ARCH_LABEL}"
STAGE_DIR="$OUTPUT/${PKG_NAME}"
TMP_DIR="$OUTPUT/.release-tmp.$$"
cleanup() { rm -rf "$TMP_DIR"; }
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

echo "==> 3/5 Copying installers and docs"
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

echo "==> 5/5 Creating release archives"
ZIP_PATH="$OUTPUT/${PKG_NAME}.zip"
rm -f "$ZIP_PATH"
(cd "$OUTPUT" && ditto -c -k --sequesterRsrc --keepParent "$PKG_NAME" "${PKG_NAME}.zip")

DMG_PATH="$OUTPUT/${PKG_NAME}.dmg"
if [[ "$SKIP_DMG" == 0 ]]; then
    rm -f "$DMG_PATH"
    DMG_STAGE="$TMP_DIR/dmg-root"
    mkdir -p "$DMG_STAGE"
    ditto "$STAGE_DIR/NDBus.app" "$DMG_STAGE/NDBus.app"
    ln -s /Applications "$DMG_STAGE/Applications"
    cp "$STAGE_DIR/Uninstall.command" "$DMG_STAGE/Uninstall.command"
    cp "$STAGE_DIR/Install.command" "$DMG_STAGE/Install.command"
    cp "$STAGE_DIR/install-driver.sh" "$DMG_STAGE/install-driver.sh"
    ditto "$STAGE_DIR/NDBusMic.driver" "$DMG_STAGE/NDBusMic.driver"
    [[ -f "$STAGE_DIR/README.md" ]] && cp "$STAGE_DIR/README.md" "$DMG_STAGE/README.md"
    [[ -f "$STAGE_DIR/LICENSE" ]] && cp "$STAGE_DIR/LICENSE" "$DMG_STAGE/LICENSE"
    hdiutil create -volname "NDBus ${VERSION}" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH"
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
