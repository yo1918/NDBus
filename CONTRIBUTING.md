# Contributing to NDBus

Contributions are welcome — bug fixes, audio/network improvements, documentation, and new language translations!

## Project Layout

- `Sources/CNDBusAtomics/` — C11 lock-free atomics and shared-memory ABI v2 header shared between Swift and C.
- `Sources/NDBusCore/` — CoreAudio Process Tap capture, AUHAL mic capture, HAL output playback, ASRC clock-drift compensation, UDP PCM streaming, TCP control channel, and Thunderbolt Bridge discovery.
- `Sources/NDBusVirtualMic/` — Virtual microphone sink selection (`NDBusMic.driver` HAL backend + `BlackHole 2ch` automatic fallback).
- `Sources/NDBusApp/` — Native SwiftUI macOS menu bar app and 10-language `.lproj` resources.
- `Drivers/NDBusMic/` — Zero-dependency C11 CoreAudio `AudioServerPlugIn` driver + test harness.
- `Scripts/` — App bundle builder, one-click installer/uninstaller, driver manager, and notarized release packager.

## Development & Testing

```bash
# Run all Swift tests (Core, VirtualMic, App, Localization, Scripts)
swift test

# Run C11 CoreAudio HAL driver tests (-Wall -Wextra -Werror)
Drivers/NDBusMic/test-driver.sh

# Render an offscreen UI preview screenshot in any supported language
swift run NDBusApp --preview controller-on --lang en --out /tmp/preview-en.png
swift run NDBusApp --preview controller-on --lang ko --out /tmp/preview-ko.png
```

### Real-Time Audio Safety Rules

- Never allocate memory, acquire locks, call Objective-C/Swift runtime reflection, or perform syscalls/network IO inside CoreAudio IOProc callbacks (`captureIOProc`, `outputIOProc`, `microphoneInputProc`, or `DoIOOperation` in `NDBusMic.c`).
- Keep `swift test` and `test-driver.sh` at **zero warnings**.

## Adding or Improving a Translation

NDBus ships with 10 built-in languages under `Sources/NDBusApp/Resources/<lang>.lproj/`:

1. Copy `Sources/NDBusApp/Resources/en.lproj/` to `Sources/NDBusApp/Resources/<your-lang>.lproj/`.
2. Translate all values in both `Localizable.strings` and `InfoPlist.strings`, keeping format specifiers (`%@`, `%.1f`, `%llu`, `%d`) identical in count and type.
3. Add the language entry to `AppLanguage.supported` in `Sources/NDBusApp/Localization.swift` and `CFBundleLocalizations` in `Scripts/build-app.sh`.
4. Run `swift test --filter LocalizationTests` — it automatically checks every key, empty values, and format specifier parity across all languages.

## License

By contributing, you agree that your contributions will be licensed under the [MIT License](LICENSE).
