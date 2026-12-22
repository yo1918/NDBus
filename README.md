# NDBus

**English** | [한국어](docs/README.ko.md) | [日本語](docs/README.ja.md) | [简体中文](docs/README.zh-Hans.md)

[![Support me on Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/dongdongdev)

썬더볼트 케이블 직결만으로 두 대의 Mac 사이에서 외부 네트워크나 압축 없이 32-bit Float 원음 오디오(`44.1 / 48 / 88.2 / 96 / 192 kHz`)와 마이크를 공유하는 무료 오픈소스 macOS 앱입니다.

**Showcase Page:** [https://yo1918.github.io/NDBus/](https://yo1918.github.io/NDBus/)

<p align="center">
  <img src="docs/screenshots/preview-en.png" alt="NDBus Menu Bar UI" width="420" />
</p>

## Download

Get **`NDBus-1.0.0-macOS-Universal.dmg`** (`arm64` + `x86_64`, **Apple Developer ID signed & notarized**) from [GitHub Releases](https://github.com/yo1918/NDBus/releases). Open the `.dmg`, drag **`NDBus.app`** into **`Applications`** on both Macs, and follow the built-in 10-language Setup Guide.

## Requirements & Limitations

- **Supported macOS:** macOS 14.2 (Sonoma) or later (required for CoreAudio Process Tap; Universal Binary for Apple Silicon `arm64` & Intel `x86_64`).
- **Sample Rates:** Uncompressed 32-bit Float Linear PCM at **44.1 / 48 / 88.2 / 96 / 192 kHz** with automatic DAC sample-rate matching.
- **Cable:** Direct **Thunderbolt 3 / 4 / 5 cable** between the two Macs (charging-only USB-C cables are not supported; macOS Thunderbolt Bridge `bridge0` connects automatically).
- **Limitations:**
  - Binds strictly to the direct Thunderbolt Bridge (`bridge0`) link and rejects Wi-Fi/LAN peers by default (only an explicitly configured manual Peer IP overrides interface trust checks; audio traffic is unencrypted for sub-millisecond latency — do not expose over untrusted networks, see [SECURITY.md](SECURITY.md)).
  - Requires macOS **Local Network**, **Microphone** (Main Mac), and **System Audio Recording** (Remote Mac) permissions.
  - Embedded **`NDBusMic.driver`** (1st priority, one-click install from Setup Guide on the Remote Mac) or non-affiliated **`BlackHole 2ch`** automatic fallback is required on the Remote Mac only for microphone sharing.
  - No built-in auto-updater in v1.0.

## Build from Source

```bash
swift test
Drivers/NDBusMic/test-driver.sh
Scripts/build-app.sh --configuration release --output dist
Scripts/release.sh --version 1.0.0 --arch universal --output release
```

For signing and notarization instructions, see [RELEASING.md](RELEASING.md).

## License

Released under the [MIT License](LICENSE).

*Disclaimer: NDBus is an independent open-source macOS utility and is not affiliated with Apple Inc. BlackHole is a trademark of Existential Audio Inc.; NDBus does not bundle, link, or redistribute BlackHole and only detects user-installed `BlackHole 2ch` ([existential.audio/blackhole](https://existential.audio/blackhole/)).*

## Support

NDBus is free and open source — donations are completely optional. If you find it useful, you can support development on [Ko-fi](https://ko-fi.com/dongdongdev).

## More from the Developer

- **NDPane** — [https://ndpane.com/?ref=ndbus](https://ndpane.com/?ref=ndbus)
