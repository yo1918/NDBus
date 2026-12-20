# NDBus Mic HAL Driver Notes

`NDBusMic.driver` is a zero-dependency CoreAudio `AudioServerPlugIn` written in C11. It exposes a stereo 32-bit Float virtual input device (`NDBus Mic`) that reads uncompressed PCM frames directly from a lock-free POSIX shared memory ring buffer (`/ndbus.mic.v1`).

## Architecture & Supported Formats

- **Universal Binary**: Built for both `arm64` (Apple Silicon) and `x86_64` (Intel) via `Drivers/NDBusMic/build-driver.sh`.
- **Sample Rates**: `44.1`, `48`, `88.2`, `96`, and `192 kHz`, stereo interleaved 32-bit Float Linear PCM.
- **Realtime Safety**: The CoreAudio `DoIOOperation` callback performs no allocations, locks, or blocking syscalls. Format changes and stream discontinuities use a lock-free seqlock (`formatGeneration`, `formatStartFrame`) shared with Swift via `Sources/CNDBusAtomics/include/ndbus_atomics.h`.
- **Click-Free Transitions**: State transitions (new generation, format update, producer inactive, heartbeat timeout > 500 ms) apply a 2 ms cosine fade-out before outputting silence. Starting a fresh input session (`StartIO` 0→1) resets fade state and starts cleanly from silence.
- **Configuration Change Resilience**: If the host does not invoke `PerformDeviceConfigurationChange` or `AbortDeviceConfigurationChange` within 1.25 s, the pending action expires and is re-requested with a new token. Stale tokens are rejected.
- **Idle Re-mapping**: If the producer stops or its heartbeat exceeds 1 s, the control queue retries shared memory mapping at most once every 250 ms.

## Code Signing & macOS Audio Driver Host

- CoreAudio loads third-party HAL plug-ins inside its isolated driver host (`com.apple.audio.Core-Audio-Driver-Service`), running under `_coreaudiod` with sandbox enforcement.
- For local development, `build-driver.sh` applies an ad-hoc signature (`--sign -`). For public distribution, sign with a **Developer ID Application** certificate (`--sign-identity "Developer ID Application: ..."`) and notarize the release package.
- If macOS refuses to load an ad-hoc signed HAL driver on a given system, NDBus automatically falls back to **BlackHole 2ch** (`brew install blackhole-2ch`).

## Shared Memory Security Model

- The POSIX shared memory region `/ndbus.mic.v1` is created with mode `0666` because the producer runs under the logged-in user while the HAL plug-in runs under `_coreaudiod`.
- **Memory safety against header tampering**: When mapping the shared region, the driver reads and validates `channels` (`2`) and `capacityFrames` (power of two, ≤ 2²²) once, caches them in private process memory, and never re-reads those fields during IO. Ring index deltas are bounded by the cached capacity so corrupted headers cannot crash `coreaudiod` or cause out-of-bounds reads.
- **Residual local risk**: Because mode `0666` permits local read/write access by other processes on the same Mac, another local process could eavesdrop on or inject audio into the virtual microphone stream. NDBus is intended for trusted personal Macs; see `SECURITY.md` for details.

## Building, Testing & Installing

```bash
# Run C HAL harness + Swift virtual-mic integration tests (zero warnings under -Wall -Wextra -Werror)
Drivers/NDBusMic/test-driver.sh

# Build Universal driver bundle (ad-hoc signed by default)
Drivers/NDBusMic/build-driver.sh dist

# Build with Developer ID signing (for public distribution / notarization)
Drivers/NDBusMic/build-driver.sh --sign-identity "Developer ID Application: Your Name (TEAMID)" dist

# Install, inspect, or uninstall the driver on the Remote Mac
Scripts/install-driver.sh install
Scripts/install-driver.sh status
Scripts/install-driver.sh uninstall
```

Installing or uninstalling restarts `coreaudiod`; close active calls or recordings beforehand.
