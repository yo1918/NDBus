# NDBus

**English** | [한국어](docs/README.ko.md) | [日本語](docs/README.ja.md) | [简体中文](docs/README.zh-Hans.md)

Ultra-low-latency, bit-transparent Hi-Fi audio sharing between two Macs over a **Thunderbolt Bridge** cable.

NDBus lets you hear a second Mac's system audio through your main Mac's DAC or speakers — and optionally route your main Mac's microphone back into the second Mac as a native virtual microphone — with **zero external dependencies**, uncompressed **32-bit Float Linear PCM**, automatic Hi-Res sample-rate matching (up to 192 kHz), end-to-end **CRC32 bit-exact verification**, and **10 built-in UI languages**.

<p align="center">
  <img src="docs/screenshots/preview-en.png" alt="NDBus Obsidian Menu Bar UI" width="460" />
</p>

---

## Features

- **Bit-Transparent System Audio Sharing (Remote Mac → Main Mac)**
  - Captures system audio via macOS CoreAudio Process Tap (`macOS 14.2+`) and streams uncompressed 32-bit Float Linear PCM over Thunderbolt Bridge.
  - At **100% volume**, samples bypass multiplication completely (**Bit-Transparent Passthrough**).
  - Supports **44.1 / 48 / 88.2 / 96 / 192 kHz** with automatic sample-rate matching to your DAC to avoid resampling.
  - Optional remote speaker muting (`Mute Remote Mac Speakers`) and remote output device selection from the Main Mac.
- **Hi-Fi Bit-Exact Proof & Visualization**
  - **Live Menu Bar Sample Rate**: Displays the active stream sample rate directly in the macOS menu bar (for example, `96 kHz`; toggleable in **Advanced → Show Sample Rate in Menu Bar**).
  - **Signal Path Instrumentation Card**: Embedded obsidian glass card with concise fidelity badges (`Bit-Exact` when volume is 100%, sample rates match 1:1, ASRC drift is `< 0.5 ppm`, and zero drops occur; `Hi-Res` when volume scaling or ASRC resampling is active) and an expandable 4-stage fiber timeline (`Remote Capture → Thunderbolt Link → Signal Processing → Main Output DAC`).
  - **Out-of-Band CRC32 Bit-Exact Verification**: Computes periodic IEEE 802.3 CRC32 window checksums off the real-time audio thread and verifies sender vs. receiver PCM frames over the TCP control channel while keeping the UDP v1 audio wire protocol unchanged.
  - **Liquid Crystal Glass L/R Peak Meter**: Real-time `-48` to `0 dBFS` stereo meter with a floating peak-hold filament and numeric dBFS readout.
  - **Floating DAC Mini HUD**: Non-activating dark-glass telemetry panel (`Off` / `Auto Toast` / `Pinned`) that never steals keyboard focus or interrupts full-screen apps.
  - **Unified Obsidian Velvet Black Glass UI**: Cohesive monochrome dark-glass surfaces and crystal waveform accents matching the `NDBus` app icon.
- **Bidirectional Microphone Sharing (Main Mac → Remote Mac Virtual Mic)**
  - Streams your Main Mac's microphone (in shared mode — other apps can still use it simultaneously) to the Remote Mac's virtual microphone.
  - Includes a zero-dependency C11 CoreAudio HAL virtual microphone driver (`NDBusMic.driver`, Universal `arm64` + `x86_64`) using a lock-free POSIX shared memory ring buffer.
  - Automatically falls back to **BlackHole 2ch** if preferred or if the HAL driver is not installed.
  - Captures pure, unprocessed **32-bit Float Linear PCM** directly via CoreAudio AUHAL (`kAudioUnitSubType_HALOutput`) with zero DSP coloration.
- **Zero-Config Thunderbolt Bridge Auto-Discovery**
  - Plug in a Thunderbolt cable between any two Macs — NDBus automatically detects `bridge0` (including default macOS `169.254.x.x` link-local addresses and custom bridge subnets), discovers the peer, and reconnects automatically after sleep/wake.
  - If both Macs start with the same role (for example, two MacBooks), NDBus detects the conflict and offers a one-click role switch button.
- **Native Menu Bar App & 10 Languages**
  - Lives quietly in the macOS menu bar with a one-click master ON/OFF switch, `Launch at Login` (`KeepAlive = false`, so quitting stays quit), and automatic state restoration.
  - Localized UI and macOS permission prompts in **10 languages**: English, 한국어, 日本語, 简体中文, 繁體中文, Español, Deutsch, Français, Português (Brasil), and Русский.

<p align="center">
  <img src="docs/screenshots/signal-path-en.png" alt="NDBus Expanded 4-Stage Signal Path and CRC32 Verification" width="430" />
</p>
<p align="center">
  <img src="docs/screenshots/hud-en.png" alt="NDBus Floating Dark-Glass DAC Mini HUD" width="380" />
</p>

---

## How It Works

```text
┌─────────────────────────────────────┐         Thunderbolt Bridge (bridge0)        ┌─────────────────────────────────────┐
│          Main Mac (Controller)      │◄═══ UDP 47811: 32-bit Float PCM Audio ══════│          Remote Mac (Agent)         │
│                                     │                                             │                                     │
│  • Plays audio to DAC / Speakers    │═══ UDP 47812: 32-bit Float Mic PCM ════════►│  • CoreAudio Process Tap capture    │
│  • Captures local Microphone        │                                             │  • NDBusMic.driver (HAL)            │
│  • Verifies CRC32 & Signal Path     │◄══ TCP 47810: JSON Control & CRC32 Proof ══►│    or BlackHole 2ch fallback        │
└─────────────────────────────────────┘     UDP 47813 + Bonjour: Peer Discovery     └─────────────────────────────────────┘
```

---

## Requirements

- Two Macs running **macOS 14.2 (Sonoma) or later** (Apple Silicon & Intel supported).
- A **Thunderbolt 3 / 4 / 5 cable** connecting the two Macs directly (macOS creates the **Thunderbolt Bridge** interface automatically).

---

## Quick Start

### Recommended: Drag-and-Drop Install (No Terminal Required)

1. Connect both Macs with a **Thunderbolt 3 / 4 / 5 cable**. No manual IP setup is required — macOS assigns `169.254.x.x` link-local addresses automatically.
2. Open the latest **`NDBus-*.dmg`** (a clean 2-icon **`NDBus.app → Applications`** installer) from GitHub Releases and drag **`NDBus.app`** into **`Applications`**.
3. Launch **NDBus** on each Mac. The built-in **10-language Setup Guide** opens automatically and walks you through:
   1. Choosing **Main Mac** (plays audio & sends mic) or **Remote Mac** (captures audio & receives mic).
   2. Verifying the live Thunderbolt Bridge connection.
   3. Opening macOS permission settings (**Local Network**, **Microphone** on Main Mac, **System Audio Recording** on Remote Mac).
   4. *(Remote Mac only)* Clicking **Install NDBus Mic** — the virtual mic driver is embedded right inside `NDBus.app`, so no third-party software is required.
4. Click the NDBus menu bar icon on your **Main Mac** and flip the master switch **ON**.

> **Optional fallback:** If you already use **BlackHole 2ch** (or if macOS refuses to load the built-in driver on a custom system), NDBus automatically detects `BlackHole 2ch` without extra configuration.

> **CLI scripts & standalone driver (`.zip`):** While `.dmg` provides a clean 2-icon drag-and-drop installer (with `NDBusMic.driver` bundled inside `NDBus.app` for one-click Setup Guide installation), the **`NDBus-*.zip`** release archive includes standalone CLI utilities (`Install.command`, `Uninstall.command`, `install-driver.sh`) and a standalone `NDBusMic.driver` bundle.

### Uninstalling

Drag `NDBus.app` to the Trash, or run **`Uninstall.command`** from the **`NDBus-*.zip`** archive (or `Scripts/Uninstall.command` from source) to remove the app, LaunchAgent, optional virtual mic driver, and optional settings in one step.

---

## Supported Languages

NDBus automatically matches your macOS system language and also lets you switch languages live under **Advanced → Language**:

| Language | Code | UI & Permission Prompts |
| --- | --- | --- |
| English | `en` | Full |
| 한국어 (Korean) | `ko` | Full |
| 日本語 (Japanese) | `ja` | Full |
| 简体中文 (Simplified Chinese) | `zh-Hans` | Full |
| 繁體中文 (Traditional Chinese) | `zh-Hant` | Full |
| Español (Spanish) | `es` | Full |
| Deutsch (German) | `de` | Full |
| Français (French) | `fr` | Full |
| Português (Brasil) | `pt-BR` | Full |
| Русский (Russian) | `ru` | Full |

Want to add another language? See [CONTRIBUTING.md](CONTRIBUTING.md).

---

## Building from Source

Requires Xcode / Swift 6 toolchain on macOS 14+. Zero third-party dependencies.

```bash
# Run Swift unit & integration tests (Core + VirtualMic + App + Localization)
swift test

# Run C11 CoreAudio HAL driver harness tests
Drivers/NDBusMic/test-driver.sh

# Build NDBus.app (native architecture, ad-hoc signed)
Scripts/build-app.sh --configuration release --output dist

# Build Universal Binary (arm64 + x86_64) app + driver + zip/dmg package
Scripts/release.sh --version 1.0.0 --arch universal --output release
```

For Developer ID signing and Apple notarization instructions, see [RELEASING.md](RELEASING.md).

---

## Security & Privacy

NDBus is designed specifically for **point-to-point Thunderbolt Bridge** connections between personal Macs:

- Control and audio sockets bind strictly to the Thunderbolt Bridge interface/subnet and reject peers from Wi-Fi or general LANs by default.
- Traffic over the Thunderbolt cable is unencrypted for minimum latency and zero CPU overhead; do not expose ports `47810–47813` on untrusted networks.
- The optional HAL virtual microphone uses POSIX shared memory (`/ndbus.mic.v1`, mode `0666`) to communicate with `_coreaudiod`.

Please read [SECURITY.md](SECURITY.md) for the full threat model and responsible disclosure instructions.

---

## Support / Donations

NDBus is **100% free and open source** under the MIT License — no subscriptions, no paywalls, no telemetry.

If NDBus makes your dual-Mac setup better, voluntary donations help cover Apple Developer Program fees and ongoing maintenance:

- **GitHub Sponsors**: *(Update `.github/FUNDING.yml` and this link with your GitHub username)*
- **Buy Me a Coffee / Ko-fi**: *(Optional — add your link before publishing)*

---

## License

Released under the [MIT License](LICENSE).

*Disclaimer: NDBus is an independent open-source macOS utility and is not affiliated with Apple Inc. or any commercial audio equipment manufacturer. BlackHole is a trademark of Existential Audio Inc. NDBus does not bundle, link, or redistribute BlackHole; it simply detects BlackHole 2ch if installed by the user ([existential.audio/blackhole](https://existential.audio/blackhole/)).*
