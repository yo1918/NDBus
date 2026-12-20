#!/bin/bash
set -euo pipefail

driver_dir="${BASH_SOURCE[0]%/*}"
if [[ "$driver_dir" == "${BASH_SOURCE[0]}" ]]; then driver_dir=.; fi
cd "$driver_dir/../.."
driver_dir=Drivers/NDBusMic
artifacts="$PWD/.build-virtual-mic/driver"
"$driver_dir/build-driver.sh" "$artifacts"

/usr/bin/xcrun clang -std=c11 -dynamiclib -Wall -Wextra -Werror \
    -I Sources/CNDBusAtomics/include \
    "$driver_dir/DriverHarness.c" -framework CoreFoundation -o "$artifacts/DriverHarness.dylib"

NDBUS_DRIVER_HARNESS="$artifacts/DriverHarness.dylib" \
NDBUS_DRIVER_EXECUTABLE="$artifacts/NDBusMic.driver/Contents/MacOS/NDBusMic" \
swift test --scratch-path .build-virtual-mic --filter NDBusVirtualMicTests
