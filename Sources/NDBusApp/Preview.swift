import AppKit
import SwiftUI
import NDBusCore

/// Offscreen UI preview renderer for documentation screenshots and visual checks (`--preview <scene> --out <png> [--lang <code>]`).
enum PreviewScene: String, CaseIterable {
    case controllerOn = "controller-on"
    case controllerOffSettings = "controller-off-settings"
    case controllerAdvancedScroll = "controller-advanced-scroll"
    case agent = "agent"
    case controllerOnDark = "controller-on-dark"
    case signalPath = "signal-path"
    case hudBitExact = "hud-bit-exact"
    case hudProcessed = "hud-processed"
    case setupMain = "setup-main"
    case setupRemote = "setup-remote"

    init?(cliName: String) {
        switch cliName {
        case "controller-on", "studio-on": self = .controllerOn
        case "controller-off-settings", "studio-off-settings": self = .controllerOffSettings
        case "controller-advanced-scroll": self = .controllerAdvancedScroll
        case "agent", "mini": self = .agent
        case "controller-on-dark", "studio-on-dark": self = .controllerOnDark
        case "signal-path": self = .signalPath
        case "hud-bit-exact": self = .hudBitExact
        case "hud-processed": self = .hudProcessed
        case "setup-main": self = .setupMain
        case "setup-remote": self = .setupRemote
        default: return nil
        }
    }

    private static var sampleBitExactSignalPath: AudioSignalPath {
        let integrity = StreamIntegrityStatus(
            verifiedWindows: 142,
            mismatchedWindows: 0,
            lastVerifiedCRC32: 0x62D4_13C4,
            lastVerifiedAtMs: 100_000,
            lastMismatchAtMs: nil
        )
        return AudioSignalPath(
            grade: .bitExact,
            sourceDeviceName: "Mac mini Speakers",
            sourceSampleRate: 96_000,
            sourceChannels: 2,
            bitDepth: 32,
            bitrateMbps: AudioSignalPath.bitrateMbps(sampleRate: 96_000, channels: 2, bitDepth: 32),
            rttMilliseconds: 0.4,
            framesLost: 0,
            underruns: 0,
            volume: 1.0,
            isVolumeBypassed: true,
            isPassthroughActive: true,
            driftCorrectionPPM: 0.0,
            isSampleRateMatched: true,
            outputDeviceName: "USB Hi-Fi DAC",
            outputSampleRate: 96_000,
            integrity: integrity,
            isCRCVerified: true,
            peerSupportsChecksum: true
        )
    }

    private static var sampleProcessedSignalPath: AudioSignalPath {
        AudioSignalPath(
            grade: .processed,
            sourceDeviceName: "Mac mini Speakers",
            sourceSampleRate: 96_000,
            sourceChannels: 2,
            bitDepth: 32,
            bitrateMbps: AudioSignalPath.bitrateMbps(sampleRate: 96_000, channels: 2, bitDepth: 32),
            rttMilliseconds: 0.4,
            framesLost: 0,
            underruns: 0,
            volume: 0.80,
            isVolumeBypassed: false,
            isPassthroughActive: false,
            driftCorrectionPPM: 1.2,
            isSampleRateMatched: false,
            outputDeviceName: "USB Hi-Fi DAC",
            outputSampleRate: 48_000,
            integrity: StreamIntegrityStatus(),
            isCRCVerified: false,
            peerSupportsChecksum: true
        )
    }

    private static var sampleActivePeakMeter: PeakMeterState {
        PeakMeterState(leftDB: -8.2, rightDB: -10.5, leftHoldDB: -4.2, rightHoldDB: -6.4)
    }

    private static var sampleProcessedPeakMeter: PeakMeterState {
        PeakMeterState(leftDB: -12.6, rightDB: -14.2, leftHoldDB: -7.8, rightHoldDB: -9.5)
    }

    func snapshot(languageOverride: String? = "en") -> PanelSnapshot {
        let l10n = L10n(languageOverride: languageOverride)
        var s = PanelSnapshot()
        s.languageOverride = languageOverride
        s.l10n = l10n
        s.bridgeSummary = "bridge0 · 169.254.42.10"
        s.showSampleRateInMenuBar = true
        s.hudMode = .autoToast
        s.outputDevices = [
            DeviceChoice(uid: "usb-dac", name: "USB Hi-Fi DAC"),
            DeviceChoice(uid: "speakers", name: "Mac Speakers"),
        ]
        s.selectedOutputUID = "usb-dac"
        s.inputDevices = [
            DeviceChoice(uid: "studio-mic", name: "USB Condenser Mic"),
            DeviceChoice(uid: "builtin-mic", name: "Built-in Microphone"),
        ]
        s.selectedInputUID = "studio-mic"
        s.captureDevices = [
            DeviceChoice(uid: "remote-default", name: "Remote Mac Speakers"),
            DeviceChoice(uid: "remote-hdmi", name: "HDMI Output"),
        ]
        s.selectedCaptureUID = "remote-default"
        s.virtualMic = .ndbusMic
        s.virtualMicStreaming = true

        switch self {
        case .controllerOn, .controllerOnDark, .controllerAdvancedScroll:
            s.role = .controller
            s.peerName = "Mac mini"
            s.rtt = 0.4
            s.micRoute = true
            s.signalPath = Self.sampleBitExactSignalPath
            s.peakMeter = Self.sampleActivePeakMeter
            s.activeStreamSampleRateHz = 96_000
            s.qualityLine = Wording.quality(masterEnabled: true, format: PCMFormat(sampleRate: 96_000, channels: 2),
                                            rtt: 0.4, underruns: 0, passthrough: true, l10n: l10n)
        case .signalPath:
            s.role = .controller
            s.peerName = "Mac mini"
            s.rtt = 0.4
            s.micRoute = true
            s.hudMode = .pinned
            s.signalPath = Self.sampleBitExactSignalPath
            s.peakMeter = Self.sampleActivePeakMeter
            s.activeStreamSampleRateHz = 96_000
            s.qualityLine = Wording.quality(masterEnabled: true, format: PCMFormat(sampleRate: 96_000, channels: 2),
                                            rtt: 0.4, underruns: 0, passthrough: true, l10n: l10n)
        case .hudBitExact:
            s.role = .controller
            s.peerName = "Mac mini"
            s.rtt = 0.4
            s.hudMode = .pinned
            s.signalPath = Self.sampleBitExactSignalPath
            s.peakMeter = Self.sampleActivePeakMeter
            s.activeStreamSampleRateHz = 96_000
        case .hudProcessed:
            s.role = .controller
            s.peerName = "Mac mini"
            s.rtt = 0.4
            s.volume = 0.80
            s.hudMode = .pinned
            s.signalPath = Self.sampleProcessedSignalPath
            s.peakMeter = Self.sampleProcessedPeakMeter
            s.activeStreamSampleRateHz = 96_000
        case .controllerOffSettings:
            s.role = .controller
            s.masterEnabled = false
            s.volume = 0.8
            s.signalPath = .idle
            s.peakMeter = .zero
            s.qualityLine = Wording.quality(masterEnabled: false, format: nil, rtt: nil, underruns: 0, passthrough: false, l10n: l10n)
        case .agent:
            s.role = .agent
            s.peerName = "MacBook Pro"
            s.rtt = 0.4
            s.activeStreamSampleRateHz = 96_000
            s.qualityLine = Wording.quality(masterEnabled: true, format: PCMFormat(sampleRate: 96_000, channels: 2),
                                            rtt: 0.4, underruns: nil, passthrough: false, l10n: l10n)
        case .setupMain:
            s.role = .controller
            s.connected = false
            s.bridgeSummary = "bridge0 · 169.254.42.10"
            s.virtualMic = .missing
            s.virtualMicStreaming = false
            s.permissions = SetupPermissionsSnapshot(
                localNetwork: .granted,
                microphone: .denied,
                systemAudioCapture: .notDetermined
            )
        case .setupRemote:
            s.role = .agent
            s.connected = false
            s.bridgeSummary = nil
            s.virtualMic = .blackHole
            s.virtualMicStreaming = false
            s.canInstallEmbeddedDriver = true
            s.permissions = SetupPermissionsSnapshot(
                localNetwork: .granted,
                microphone: .notDetermined,
                systemAudioCapture: .notDetermined
            )
        }
        return s
    }

    var dark: Bool { true }

    var advancedOpen: Bool { self == .controllerOffSettings || self == .controllerAdvancedScroll }
    var signalPathExpanded: Bool { self == .signalPath }
    var isHUDOnly: Bool { self == .hudBitExact || self == .hudProcessed }
    var scrollableInPreview: Bool {
        switch self {
        case .controllerOn, .controllerOnDark, .controllerAdvancedScroll, .agent: true
        default: false
        }
    }

    var maxPanelHeightOverride: CGFloat? {
        switch self {
        case .controllerAdvancedScroll: 760
        case .controllerOn, .controllerOnDark, .agent: PanelScrollLayout.maxPanelHeight(screenVisibleHeight: 1410)
        default: nil
        }
    }
}

private struct PreviewCanvas: View {
    let scene: PreviewScene
    let languageOverride: String?

    var body: some View {
        let snap = scene.snapshot(languageOverride: languageOverride)
        let model = AppModel.preview(snap)
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "applelogo")
                Text(NDBusAppInfo.name).fontWeight(.semibold)
                Spacer()
                MenuBarLabel(status: snap.menuBar)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 5))
                Image(systemName: "wifi")
                Text("9:41")
            }
            .font(.system(size: 13))
            .padding(.horizontal, 14).frame(height: 28)
            .background(.black.opacity(0.42))
            .foregroundStyle(.white)

            HStack {
                Spacer()
                PanelView(
                    model: model,
                    advancedOpen: scene.advancedOpen,
                    optionsOpen: scene == .controllerOn,
                    signalPathExpanded: scene.signalPathExpanded,
                    scrollable: scene.scrollableInPreview,
                    maxPanelHeightOverride: scene.maxPanelHeightOverride
                )
                .shadow(color: .black.opacity(0.68), radius: 26, y: 12)
                .padding(.trailing, 46).padding(.top, 10)
            }
            Spacer(minLength: 26)
        }
        .frame(width: 560)
        .environment(\.controlActiveState, .key)
        .background(
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.065, green: 0.072, blue: 0.092),
                        Color(red: 0.095, green: 0.105, blue: 0.132),
                        Color(red: 0.045, green: 0.050, blue: 0.065),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(red: 0.80, green: 0.86, blue: 0.96).opacity(0.085), .clear],
                    center: UnitPoint(x: 0.80, y: 0.18),
                    startRadius: 15,
                    endRadius: 340
                )
            }
        )
    }
}

private struct HUDPreviewCanvas: View {
    let scene: PreviewScene
    let languageOverride: String?

    var body: some View {
        let snap = scene.snapshot(languageOverride: languageOverride)

        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "applelogo")
                Text(NDBusAppInfo.name).fontWeight(.semibold)
                Spacer()
                MenuBarLabel(status: snap.menuBar)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
                Image(systemName: "wifi")
                Text("9:41")
            }
            .font(.system(size: 13))
            .padding(.horizontal, 14).frame(height: 28)
            .background(.black.opacity(0.50))
            .foregroundStyle(.white)

            HStack {
                Spacer()
                MiniHUDView(
                    signalPath: snap.signalPath,
                    peakMeter: snap.peakMeter,
                    peerName: snap.peerName,
                    hudMode: snap.hudMode,
                    l10n: snap.l10n,
                    usesVisualEffectBackdrop: false,
                    onUnpin: {}
                )
                .shadow(color: .black.opacity(0.72), radius: 24, y: 12)
                .padding(.trailing, 24)
                .padding(.top, 20)
                .padding(.bottom, 28)
            }
        }
        .frame(width: 440)
        .environment(\.controlActiveState, .key)
        .background(
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.060, green: 0.068, blue: 0.088),
                        Color(red: 0.095, green: 0.106, blue: 0.134),
                        Color(red: 0.042, green: 0.047, blue: 0.062),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(red: 0.82, green: 0.88, blue: 0.98).opacity(0.09), .clear],
                    center: UnitPoint(x: 0.72, y: 0.48),
                    startRadius: 10,
                    endRadius: 230
                )
                RadialGradient(
                    colors: [Color.white.opacity(0.05), .clear],
                    center: UnitPoint(x: 0.12, y: 0.85),
                    startRadius: 10,
                    endRadius: 210
                )
            }
        )
    }
}

@MainActor
enum PreviewRenderer {
    static func render(_ scene: PreviewScene, languageOverride: String? = "en", to url: URL) throws {
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.accessory)
        let host: NSView
        if scene == .setupMain || scene == .setupRemote {
            let model = AppModel.preview(scene.snapshot(languageOverride: languageOverride))
            let view = SetupGuideView(model: model, onDone: {})
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.18), Color.white.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                )
                .shadow(color: .black.opacity(0.65), radius: 24, y: 10)
                .padding(24)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.065, green: 0.072, blue: 0.092), Color(red: 0.042, green: 0.047, blue: 0.062)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .environment(\.controlActiveState, .key)
            host = NSHostingView(rootView: view)
        } else if scene.isHUDOnly {
            host = NSHostingView(rootView: HUDPreviewCanvas(scene: scene, languageOverride: languageOverride))
        } else {
            host = NSHostingView(rootView: PreviewCanvas(scene: scene, languageOverride: languageOverride))
        }
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scene.dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderBack(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        window.setContentSize(host.frame.size)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        let scale = 2
        let size = host.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw NDBusError("bitmap allocation failed")
        }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw NDBusError("png encode failed") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url, options: .atomic)
        window.close()
    }
}
