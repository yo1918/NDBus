#!/bin/bash
# Builds the standalone NDBus.app bundle (with 10-language localizations, official app icon, and signing).
#   Scripts/build-app.sh [--configuration debug|release] [--arch native|universal]
#                        [--version <semver>] [--build-number <n>] [--sign-identity <id>]
#                        [--output <dir>] [--scratch-path <path>]
#   Scripts/build-app.sh --print-info-plist     Print generated Info.plist and exit
set -euo pipefail

CONFIGURATION=release
ARCH=native
VERSION="${NDBUS_VERSION:-1.0.1}"
BUILD_NUMBER="${NDBUS_BUILD_NUMBER:-2}"
SIGN_IDENTITY="${NDBUS_SIGN_IDENTITY:--}"
OUTPUT=dist
SCRATCH=""
PRINT_PLIST=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --configuration) CONFIGURATION="${2:?--configuration requires a value}"; shift 2 ;;
        --arch) ARCH="${2:?--arch requires a value}"; shift 2 ;;
        --version) VERSION="${2:?--version requires a value}"; shift 2 ;;
        --build-number) BUILD_NUMBER="${2:?--build-number requires a value}"; shift 2 ;;
        --sign-identity) SIGN_IDENTITY="${2:?--sign-identity requires a value}"; shift 2 ;;
        --output) OUTPUT="${2:?--output requires a value}"; shift 2 ;;
        --scratch-path) SCRATCH="${2:?--scratch-path requires a value}"; shift 2 ;;
        --print-info-plist) PRINT_PLIST=1; shift ;;
        -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

[[ "$CONFIGURATION" == debug || "$CONFIGURATION" == release ]] || { echo "--configuration must be debug or release." >&2; exit 2; }
[[ "$ARCH" == native || "$ARCH" == universal ]] || { echo "--arch must be native or universal." >&2; exit 2; }

xml_escape() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

info_plist() {
    local ver_xml build_xml
    ver_xml="$(xml_escape "$VERSION")"
    build_xml="$(xml_escape "$BUILD_NUMBER")"
    cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>ko</string>
        <string>ja</string>
        <string>zh-Hans</string>
        <string>zh-Hant</string>
        <string>es</string>
        <string>de</string>
        <string>fr</string>
        <string>pt-BR</string>
        <string>ru</string>
    </array>
    <key>CFBundleIdentifier</key><string>com.ndbus.app</string>
    <key>CFBundleName</key><string>NDBus</string>
    <key>CFBundleDisplayName</key><string>NDBus</string>
    <key>CFBundleExecutable</key><string>NDBus</string>
    <key>CFBundleIconFile</key><string>NDBus</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$ver_xml</string>
    <key>CFBundleVersion</key><string>$build_xml</string>
    <key>LSMinimumSystemVersion</key><string>14.2</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHumanReadableCopyright</key><string>MIT License · NDBus Contributors</string>
    <key>NSAudioCaptureUsageDescription</key><string>NDBus captures system audio on the Remote Mac to stream uncompressed PCM to the Main Mac.</string>
    <key>NSMicrophoneUsageDescription</key><string>NDBus uses your microphone to stream voice input to the Remote Mac's virtual microphone.</string>
    <key>NSLocalNetworkUsageDescription</key><string>NDBus discovers and streams audio with your other Mac over the Thunderbolt Bridge.</string>
    <key>NSBonjourServices</key>
    <array><string>_ndbus._udp</string></array>
</dict>
</plist>
PLIST
}

if [[ "$PRINT_PLIST" == 1 ]]; then info_plist; exit 0; fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

build_product() {
    local args=(-c "$CONFIGURATION" --product NDBusApp)
    [[ -n "$SCRATCH" ]] && args+=(--scratch-path "$SCRATCH")
    if (( $# > 0 )); then args+=("$@"); fi
    swift build "${args[@]}" >&2
    local bin_dir
    bin_dir="$(swift build "${args[@]}" --show-bin-path)"
    printf '%s/NDBusApp\n' "$bin_dir"
}

APP="$OUTPUT/NDBus.app"
to_trash() { [[ -e "$1" ]] && { /usr/bin/trash "$1" >/dev/null 2>&1 || mv "$1" "$HOME/.Trash/$(basename "$1").$$.$RANDOM"; }; return 0; }
mkdir -p "$OUTPUT"
STAGING="$OUTPUT/.NDBus.build.$$"
ICONSET_DIR="$OUTPUT/.NDBus.icon.$$"
cleanup() { to_trash "$STAGING"; to_trash "$ICONSET_DIR"; }
trap cleanup EXIT
mkdir -p "$STAGING/NDBus.app/Contents/MacOS" "$STAGING/NDBus.app/Contents/Resources"
NEW="$STAGING/NDBus.app"

if [[ "$ARCH" == universal ]]; then
    echo "==> Building Universal Binary ($CONFIGURATION: arm64 + x86_64)"
    ARM_BIN="$(build_product --arch arm64)"
    [[ -x "$ARM_BIN" ]] || { echo "arm64 binary not found." >&2; exit 1; }
    cp "$ARM_BIN" "$STAGING/NDBus.arm64"
    X86_BIN="$(build_product --arch x86_64)"
    [[ -x "$X86_BIN" ]] || { echo "x86_64 binary not found." >&2; exit 1; }
    cp "$X86_BIN" "$STAGING/NDBus.x86_64"
    lipo -create "$STAGING/NDBus.arm64" "$STAGING/NDBus.x86_64" -output "$NEW/Contents/MacOS/NDBus"
    chmod +x "$NEW/Contents/MacOS/NDBus"
    lipo -info "$NEW/Contents/MacOS/NDBus"
else
    echo "==> Building ($CONFIGURATION, native)"
    EXECUTABLE="$(build_product)"
    [[ -x "$EXECUTABLE" ]] || { echo "Executable not found: $EXECUTABLE" >&2; exit 1; }
    cp "$EXECUTABLE" "$NEW/Contents/MacOS/NDBus"
fi

echo "==> Assembling bundle: $NEW"
info_plist > "$NEW/Contents/Info.plist"
printf 'APPL????' > "$NEW/Contents/PkgInfo"

echo "==> Copying localizations and icon resource"
RES_SRC="$ROOT/Sources/NDBusApp/Resources"
for lproj in "$RES_SRC"/*.lproj; do
    [[ -d "$lproj" ]] || continue
    cp -R "$lproj" "$NEW/Contents/Resources/"
done
for strings_file in "$NEW/Contents/Resources"/*.lproj/*.strings; do
    plutil -lint "$strings_file" >/dev/null
done
cp "$RES_SRC/AppIcon.png" "$NEW/Contents/Resources/AppIcon.png"

echo "==> Embedding virtual mic driver & helper script"
"$ROOT/Drivers/NDBusMic/build-driver.sh" \
    --sign-identity "$SIGN_IDENTITY" \
    "$NEW/Contents/Resources" >/dev/null
cp "$ROOT/Scripts/install-driver.sh" "$NEW/Contents/Resources/install-driver.sh"
chmod +x "$NEW/Contents/Resources/install-driver.sh"

echo "==> Generating app icon"
"$NEW/Contents/MacOS/NDBus" --write-iconset "$ICONSET_DIR/NDBus.iconset" >/dev/null
iconutil -c icns "$ICONSET_DIR/NDBus.iconset" -o "$NEW/Contents/Resources/NDBus.icns"
echo "    Created NDBus.icns"

echo "==> Verifying & signing (identity: $SIGN_IDENTITY)"
plutil -lint "$NEW/Contents/Info.plist" >/dev/null
# Sign inner driver first (already signed above), then outer app bundle WITHOUT --deep so the embedded driver keeps its clean signature without app entitlements.
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - "$NEW"
else
    ENTITLEMENTS="$ROOT/Scripts/NDBus.entitlements"
    codesign --force --options runtime --timestamp \
        --entitlements "$ENTITLEMENTS" \
        --sign "$SIGN_IDENTITY" "$NEW"
fi
codesign -vvv --strict "$NEW/Contents/Resources/NDBusMic.driver"
codesign -vvv --deep --strict "$NEW"

echo "==> Installing staged bundle to: $APP"
if [[ -e "$APP" ]]; then
    BACKUP="$OUTPUT/.NDBus.old.$$"
    mv "$APP" "$BACKUP"
    if ! mv "$NEW" "$APP"; then mv "$BACKUP" "$APP"; echo "Failed to replace existing bundle; restored previous copy." >&2; exit 1; fi
    to_trash "$BACKUP"
else
    mv "$NEW" "$APP"
fi
echo "Done: $APP"
