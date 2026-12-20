#!/bin/bash
# Builds the universal (arm64 + x86_64) NDBusMic.driver CoreAudio HAL plug-in.
#   Drivers/NDBusMic/build-driver.sh [--sign-identity <id>] [output-directory]
set -euo pipefail

SIGN_IDENTITY="${NDBUS_SIGN_IDENTITY:--}"
POSITIONAL=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --sign-identity) SIGN_IDENTITY="${2:?--sign-identity requires a value}"; shift 2 ;;
        -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
        -*) printf 'Unknown option: %s\n' "$1" >&2; exit 2 ;;
        *) POSITIONAL+=("$1"); shift ;;
    esac
done

if (( ${#POSITIONAL[@]} > 1 )); then
    printf 'Usage: %s [--sign-identity <id>] [output-directory]\n' "$0" >&2
    exit 2
fi

driver_dir="${BASH_SOURCE[0]%/*}"
if [[ "$driver_dir" == "${BASH_SOURCE[0]}" ]]; then driver_dir=.; fi
output_dir="${POSITIONAL[0]:-$driver_dir/build}"
bundle="$output_dir/NDBusMic.driver"
mkdir -p "$bundle/Contents/MacOS"
cp "$driver_dir/Info.plist" "$bundle/Contents/Info.plist"

/usr/bin/xcrun clang -std=c11 -bundle -O2 -Wall -Wextra -Werror -fvisibility=hidden \
    -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 \
    -I "$driver_dir/../../Sources/CNDBusAtomics/include" \
    "$driver_dir/NDBusMic.c" -framework CoreFoundation \
    -o "$bundle/Contents/MacOS/NDBusMic"
/usr/bin/plutil -lint "$bundle/Contents/Info.plist" >/dev/null

if [[ "$SIGN_IDENTITY" == "-" ]]; then
    /usr/bin/codesign --force --sign - "$bundle"
else
    /usr/bin/codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$bundle"
fi
/usr/bin/codesign -vvv --strict "$bundle"
printf '%s\n' "$bundle"
