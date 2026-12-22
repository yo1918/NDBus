import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import NDBusCore

// MARK: - Periodic Musical Peak Simulator (Seamless Loop)

struct LaunchAudioFrame: Equatable, Sendable {
    var peakMeter: PeakMeterState
    var waveformPhase: Double
    var crc32: UInt32
    var verifiedWindows: UInt64
}

/// Generates a seamless, pre-warmed cyclic stereo peak + crystal-waveform sequence for animated launch GIFs.
enum LaunchAudioSimulator {
    static let sampleCRCs: [UInt32] = [0x62D4_13C4, 0x9A1F_08E2, 0x4E8B_21F0]

    static func generateFrames(count: Int, fps: Double) -> [LaunchAudioFrame] {
        guard count > 0, fps > 0 else { return [] }
        let dt = 1.0 / fps
        var tracker = PeakMeterTracker()

        // Pre-warm 1 full cycle so frame 0 begins with the exact decaying peak-hold carried over from frame (count - 1).
        for i in 0..<count {
            let u = Double(i) / Double(count)
            _ = tracker.update(levels: sampleLevels(at: u), now: Double(i) * dt)
        }

        var frames: [LaunchAudioFrame] = []
        frames.reserveCapacity(count)
        let baseTime = Double(count) * dt
        for i in 0..<count {
            let u = Double(i) / Double(count)
            let meter = tracker.update(levels: sampleLevels(at: u), now: baseTime + Double(i) * dt)
            let phase = 2.0 * .pi * u
            let crcIndex = (i * sampleCRCs.count) / max(1, count)
            let crc = sampleCRCs[crcIndex % sampleCRCs.count]
            let windows = UInt64(142 + crcIndex)
            frames.append(
                LaunchAudioFrame(
                    peakMeter: meter,
                    waveformPhase: phase,
                    crc32: crc,
                    verifiedWindows: windows
                )
            )
        }
        return frames
    }

    /// Periodic musical stereo envelope (4-beat kick + off-beat snare + stereo harmonic motion).
    private static func sampleLevels(at u: Double) -> StereoPeakLevels {
        // 4 bass kicks per loop
        let kickPhase = (u * 4.0).truncatingRemainder(dividingBy: 1.0)
        let kick = exp(-kickPhase * 6.5) * 0.44

        // 2 snare/mid transients per loop
        let snarePhase = ((u * 2.0) + 0.5).truncatingRemainder(dividingBy: 1.0)
        let snare = exp(-snarePhase * 9.0) * 0.24

        // Smooth melodic stereo drift (periodic over u in [0, 1))
        let melodyL = 0.22 + 0.14 * sin(2.0 * .pi * 2.0 * u) + 0.08 * sin(2.0 * .pi * 5.0 * u + 0.4)
        let melodyR = 0.20 + 0.14 * cos(2.0 * .pi * 2.0 * u + 0.35) + 0.09 * sin(2.0 * .pi * 3.0 * u + 1.1)

        let left = Float(min(0.84, max(0.06, kick + snare * 0.85 + melodyL)))
        let right = Float(min(0.80, max(0.05, kick * 0.92 + snare + melodyR)))
        return StereoPeakLevels(left: left, right: right)
    }
}

// MARK: - Pure ImageIO Animated GIF Writer

enum AnimatedGIFWriter {
    static func write(frames: [CGImage], frameDelay: Double, to url: URL) throws {
        guard !frames.isEmpty else { throw NDBusError("GIF writer received 0 frames") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.gif.identifier as CFString,
            frames.count,
            nil
        ) else {
            throw NDBusError("Could not create GIF destination at \(url.path)")
        }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
            ]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFUnclampedDelayTime: frameDelay,
                kCGImagePropertyGIFDelayTime: frameDelay,
            ]
        ]
        for frame in frames {
            CGImageDestinationAddImage(destination, frame, frameProperties as CFDictionary)
        }

        guard CGImageDestinationFinalize(destination) else {
            throw NDBusError("Could not finalize GIF at \(url.path)")
        }
    }

    /// Extracts specific 0-based frame indices from an existing GIF to PNGs for visual inspection.
    static func extractCheckFrames(from gifURL: URL, indices: [Int], prefix: String, to dir: URL) throws {
        guard let source = CGImageSourceCreateWithURL(gifURL as CFURL, nil) else {
            throw NDBusError("Could not open GIF source at \(gifURL.path)")
        }
        let count = CGImageSourceGetCount(source)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for index in indices where index >= 0 && index < count {
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            guard let png = rep.representation(using: .png, properties: [:]) else { continue }
            let outURL = dir.appendingPathComponent("\(prefix)-frame-\(String(format: "%02d", index)).png")
            try png.write(to: outURL, options: .atomic)
        }
    }
}

// MARK: - Launch Kit Studio Views

private struct StudioBackdrop: View {
    var accentGlowCenter: UnitPoint = UnitPoint(x: 0.76, y: 0.45)
    var accentGlowOpacity: Double = 0.14
    var showWave: Bool = true

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.030, green: 0.035, blue: 0.048),
                    Color(red: 0.018, green: 0.020, blue: 0.028),
                    Color(red: 0.025, green: 0.029, blue: 0.040),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [
                    ObsidianPalette.mintPlatinum.opacity(accentGlowOpacity),
                    ObsidianPalette.mintPlatinum.opacity(accentGlowOpacity * 0.25),
                    .clear,
                ],
                center: accentGlowCenter,
                startRadius: 12,
                endRadius: 460
            )

            RadialGradient(
                colors: [Color(red: 0.78, green: 0.86, blue: 1.0).opacity(0.065), .clear],
                center: UnitPoint(x: 0.18, y: 0.16),
                startRadius: 10,
                endRadius: 420
            )

            if showWave {
                CrystalWaveformWatermark(
                    opacityScale: 0.95,
                    peakMeter: PeakMeterState(leftDB: -10, rightDB: -12, leftHoldDB: -6, rightHoldDB: -8),
                    isActive: true,
                    accentColor: ObsidianPalette.mintPlatinum,
                    overridePhase: 0.45
                )
                .frame(height: 170)
                .opacity(0.65)
            }
        }
    }
}

/// GitHub Social Preview (1280×640 @2x = 2560×1280) hero banner.
private struct LaunchHeroBannerView: View {
    let languageCode: String

    var body: some View {
        let isKo = (languageCode == "ko")
        let snap = PreviewScene.controllerOn.snapshot(languageOverride: languageCode)

        HStack(spacing: 40) {
            // Left editorial branding column
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 18) {
                    if let icon = AppIcon.loadMasterImage() {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 82, height: 82)
                            .shadow(color: .black.opacity(0.68), radius: 16, y: 6)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("NDBus")
                            .font(.system(size: 54, weight: .bold, design: .rounded))
                            .tracking(-0.8)
                            .foregroundStyle(ObsidianPalette.textPrimary)
                        Text(isKo ? "macOS 썬더볼트 무손실 오디오 버스" : "Lossless Thunderbolt Audio Bus")
                            .font(.system(size: 13.5, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(ObsidianPalette.mintPlatinum)
                    }
                }

                Text(
                    isKo
                        ? "썬더볼트 직결 32-bit Float 무손실 오디오 공유.\n두 대의 Mac을 하나의 Bit-Exact DAC 시스템으로."
                        : "Lossless 32-bit Float PCM over Thunderbolt.\nUnite two Macs into one bit-exact DAC system."
                )
                .font(.system(size: 20, weight: .medium))
                .lineSpacing(5)
                .foregroundStyle(Color(red: 0.80, green: 0.84, blue: 0.90))
                .fixedSize(horizontal: false, vertical: true)

                // 3 optical spec pills
                HStack(spacing: 10) {
                    heroPill("Bit-Exact CRC32", dot: ObsidianPalette.mintPlatinum)
                    heroPill(isKo ? "전송 0.4 ms" : "Link 0.4 ms", dot: ObsidianPalette.mintPlatinum)
                    heroPill(isKo ? "10개 언어 · MIT" : "10 Languages · MIT", dot: ObsidianPalette.iceSapphire)
                }
                .padding(.top, 2)

                HStack(spacing: 10) {
                    Text("macOS 14.2+")
                    Text("·").foregroundStyle(Color.white.opacity(0.28))
                    Text("Universal Binary (Apple Silicon & Intel)")
                }
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(ObsidianPalette.textMuted)
                .padding(.top, 6)
            }
            .frame(width: 560, alignment: .leading)

            Spacer(minLength: 10)

            // Right hardware instrumentation column (strictly non-overlapping)
            VStack(alignment: .trailing, spacing: 24) {
                SignalPathCardView(
                    signalPath: snap.signalPath,
                    peakMeter: snap.peakMeter,
                    peerName: snap.peerName,
                    hudMode: .pinned,
                    l10n: snap.l10n,
                    overridePhase: 0.55,
                    isExpanded: .constant(false),
                    onTogglePinnedHUD: {}
                )
                .frame(width: 416)
                .shadow(color: .black.opacity(0.70), radius: 26, y: 12)

                MiniHUDView(
                    signalPath: snap.signalPath,
                    peakMeter: PeakMeterState(leftDB: -6.4, rightDB: -8.1, leftHoldDB: -3.2, rightHoldDB: -4.8),
                    peerName: snap.peerName,
                    hudMode: .pinned,
                    l10n: snap.l10n,
                    overridePhase: 1.35,
                    onUnpin: {}
                )
                .shadow(color: .black.opacity(0.72), radius: 24, y: 10)
                .padding(.trailing, 32)
            }
            .frame(width: 490, alignment: .trailing)
        }
        .padding(.horizontal, 68)
        .padding(.vertical, 48)
        .frame(width: 1280, height: 640)
        .background(StudioBackdrop(accentGlowCenter: UnitPoint(x: 0.78, y: 0.44), accentGlowOpacity: 0.16, showWave: true))
        .preferredColorScheme(.dark)
        .environment(\.controlActiveState, .key)
    }

    private func heroPill(_ text: String, dot: Color) -> some View {
        HStack(spacing: 6) {
            OpticalStatusDot(color: dot, size: 6, haloSize: 12, active: true)
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ObsidianPalette.textPrimary)
                .lineLimit(1)
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
        .background(Color(red: 0.075, green: 0.085, blue: 0.112), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
        .fixedSize()
    }
}

/// 3-column full feature showcase (1280×760 @2x = 2560×1520).
private struct LaunchShowcaseView: View {
    let languageCode: String

    var body: some View {
        let isKo = (languageCode == "ko")
        let ctrlSnap = PreviewScene.controllerOn.snapshot(languageOverride: languageCode)
        let sigSnap = PreviewScene.signalPath.snapshot(languageOverride: languageCode)
        let hudSnap = PreviewScene.hudBitExact.snapshot(languageOverride: languageCode)
        let setupSnap = PreviewScene.setupRemote.snapshot(languageOverride: languageCode)

        let ctrlModel = AppModel.preview(ctrlSnap)
        let sigModel = AppModel.preview(sigSnap)
        let setupModel = AppModel.preview(setupSnap)

        VStack(spacing: 18) {
            // Top bar
            HStack(spacing: 12) {
                if let icon = AppIcon.loadMasterImage() {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 28, height: 28)
                }
                Text("NDBus")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(ObsidianPalette.textPrimary)
                Text(isKo ? "— 썬더볼트 무손실 오디오 버스 전체 UI" : "— Lossless Thunderbolt Audio Bus Suite")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(ObsidianPalette.textSecondary)
                Spacer()
                HStack(spacing: 6) {
                    OpticalStatusDot(color: ObsidianPalette.mintPlatinum, size: 6, haloSize: 12, active: true)
                    Text("Bit-Exact · 96 kHz · 32-bit Float PCM")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ObsidianPalette.textPrimary.opacity(0.90))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Color(red: 0.075, green: 0.085, blue: 0.112), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
            }
            .padding(.horizontal, 40)
            .padding(.top, 24)

            // 3 balanced showcase columns
            HStack(alignment: .top, spacing: 26) {
                // Column 1: Main Menu Bar Popover (~745pt tall -> 0.79x = 589pt)
                VStack(spacing: 12) {
                    PanelView(
                        model: ctrlModel,
                        optionsOpen: true,
                        scrollable: false,
                        overrideWaveformPhase: 0.45
                    )
                    .shadow(color: .black.opacity(0.68), radius: 22, y: 10)
                    .scaleEffect(0.79)
                    .frame(width: 334, height: 604)

                    showcaseCaption(isKo ? "메뉴 막대 컨트롤 & 실시간 미터" : "Menu Bar Control & Live Meter")
                }

                // Column 2: Expanded 4-Stage Signal Path (~950pt tall -> 0.62x = 589pt)
                VStack(spacing: 12) {
                    PanelView(
                        model: sigModel,
                        optionsOpen: false,
                        signalPathExpanded: true,
                        scrollable: false,
                        overrideWaveformPhase: 1.05
                    )
                    .shadow(color: .black.opacity(0.68), radius: 22, y: 10)
                    .scaleEffect(0.62)
                    .frame(width: 320, height: 604)

                    showcaseCaption(isKo ? "4단계 신호 경로 & CRC32 무결성" : "4-Stage Signal Path & CRC32 Proof")
                }

                // Column 3: Floating Mini HUD (top) + 4-Step Setup Guide (bottom)
                VStack(spacing: 14) {
                    VStack(spacing: 8) {
                        MiniHUDView(
                            signalPath: hudSnap.signalPath,
                            peakMeter: hudSnap.peakMeter,
                            peerName: hudSnap.peerName,
                            hudMode: .pinned,
                            l10n: hudSnap.l10n,
                            overridePhase: 1.65,
                            onUnpin: {}
                        )
                        .shadow(color: .black.opacity(0.70), radius: 20, y: 9)

                        showcaseCaption(isKo ? "플로팅 다크 글래스 미니 HUD" : "Floating Dark-Glass Mini HUD")
                    }

                    VStack(spacing: 8) {
                        SetupGuideView(model: setupModel, onDone: {})
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                            )
                            .shadow(color: .black.opacity(0.68), radius: 20, y: 9)
                            .scaleEffect(0.495)
                            .frame(width: 280, height: 368)

                        showcaseCaption(isKo ? "4단계 설치 가이드 & 실시간 권한" : "4-Step Setup & Live Permissions")
                    }
                }
                .frame(width: 448)
            }
            .padding(.horizontal, 36)

            Spacer(minLength: 10)
        }
        .frame(width: 1280, height: 760)
        .background(StudioBackdrop(accentGlowCenter: UnitPoint(x: 0.50, y: 0.35), accentGlowOpacity: 0.11, showWave: false))
        .preferredColorScheme(.dark)
        .environment(\.controlActiveState, .key)
    }

    private func showcaseCaption(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .tracking(0.25)
            .foregroundStyle(ObsidianPalette.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 4.5)
            .background(Color.white.opacity(0.05), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 0.7))
    }
}

/// Realistic macOS Finder DMG window mockup (900×600 @2x = 1800×1200).
private struct DMGInstallerShowcaseView: View {
    let backgroundImage: NSImage
    let appIconImage: NSImage?
    let applicationsIcon: NSImage

    var body: some View {
        VStack(spacing: 18) {
            // Authentic macOS Dark Mode Finder window frame
            VStack(spacing: 0) {
                // Dark Finder titlebar (38pt)
                ZStack {
                    Color(red: 0.125, green: 0.132, blue: 0.150)
                    HStack(spacing: 8) {
                        Circle().fill(Color(red: 1.00, green: 0.37, blue: 0.34)).frame(width: 12, height: 12)
                        Circle().fill(Color(red: 1.00, green: 0.74, blue: 0.18)).frame(width: 12, height: 12)
                        Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25)).frame(width: 12, height: 12)
                        Spacer()
                    }
                    .padding(.leading, 14)

                    HStack(spacing: 6) {
                        Image(systemName: "externaldrive.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.white.opacity(0.65))
                        Text("NDBus \(NDBusAppInfo.shortVersion)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.88))
                    }
                }
                .frame(width: 660, height: 38)
                .overlay(Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.75), alignment: .bottom)

                // Exact 660×420 Finder content canvas with real DMGBackground + icons at {180, 215} and {480, 215}
                ZStack(alignment: .topLeading) {
                    Image(nsImage: backgroundImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 660, height: 420)

                    // Left icon: NDBus.app centered on {180, 215}
                    VStack(spacing: 6) {
                        if let appIconImage {
                            Image(nsImage: appIconImage)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 114, height: 114)
                                .shadow(color: .black.opacity(0.65), radius: 12, y: 6)
                        }
                        Text("NDBus.app")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .shadow(color: .black.opacity(0.85), radius: 3, y: 1)
                    }
                    .position(x: 180, y: 224)

                    // Right icon: /Applications folder centered on {480, 215}
                    VStack(spacing: 6) {
                        Image(nsImage: applicationsIcon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 114, height: 114)
                            .shadow(color: .black.opacity(0.60), radius: 12, y: 6)
                        Text("Applications")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .shadow(color: .black.opacity(0.85), radius: 3, y: 1)
                    }
                    .position(x: 480, y: 224)
                }
                .frame(width: 660, height: 420)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.78), radius: 32, y: 16)
        }
        .frame(width: 900, height: 600)
        .background(StudioBackdrop(accentGlowCenter: UnitPoint(x: 0.50, y: 0.52), accentGlowOpacity: 0.12, showWave: false))
        .preferredColorScheme(.dark)
        .environment(\.controlActiveState, .key)
    }
}

// MARK: - Animated GIF Frame Views (Fixed Canvas Dimensions)

private struct LivePopoverGIFFrameView: View {
    let snapshot: PanelSnapshot
    let phase: Double
    let signalPathExpanded: Bool
    let canvasSize: CGSize

    var body: some View {
        let model = AppModel.preview(snapshot)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "applelogo")
                Text(NDBusAppInfo.name).fontWeight(.semibold)
                Spacer()
                MenuBarLabel(status: snapshot.menuBar)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
                Image(systemName: "wifi")
                Text("9:41")
            }
            .font(.system(size: 12))
            .padding(.horizontal, 14)
            .frame(height: 26)
            .background(.black.opacity(0.55))
            .foregroundStyle(.white)

            PanelView(
                model: model,
                optionsOpen: false,
                signalPathExpanded: signalPathExpanded,
                scrollable: false,
                overrideWaveformPhase: phase
            )
            .id(signalPathExpanded)
            .shadow(color: .black.opacity(0.65), radius: 18, y: 8)
            .padding(.top, 12)

            Spacer(minLength: 0)
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
        .background(StudioBackdrop(accentGlowCenter: UnitPoint(x: 0.50, y: 0.24), accentGlowOpacity: 0.10, showWave: false))
        .preferredColorScheme(.dark)
        .environment(\.controlActiveState, .key)
    }
}

private struct LiveHUDGIFFrameView: View {
    let snapshot: PanelSnapshot
    let phase: Double
    let canvasSize: CGSize

    var body: some View {
        ZStack {
            StudioBackdrop(accentGlowCenter: UnitPoint(x: 0.55, y: 0.45), accentGlowOpacity: 0.14, showWave: false)
            MiniHUDView(
                signalPath: snapshot.signalPath,
                peakMeter: snapshot.peakMeter,
                peerName: snapshot.peerName,
                hudMode: .pinned,
                l10n: snapshot.l10n,
                overridePhase: phase,
                onUnpin: {}
            )
            .shadow(color: .black.opacity(0.72), radius: 22, y: 10)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .preferredColorScheme(.dark)
        .environment(\.controlActiveState, .key)
    }
}

// MARK: - Launch Kit Renderer Orchestrator

@MainActor
enum LaunchKitRenderer {
    static func renderAll(to outputDir: URL, lang: String = "both") throws {
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.accessory)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let languages: [String]
        switch lang.lowercased() {
        case "en": languages = ["en"]
        case "ko": languages = ["ko"]
        default: languages = ["en", "ko"]
        }

        // 1. Studio PNGs (2x Retina)
        for code in languages {
            try renderPNG(
                view: LaunchHeroBannerView(languageCode: code),
                size: CGSize(width: 1280, height: 640),
                scale: 2,
                to: outputDir.appendingPathComponent("hero-banner-\(code).png")
            )
            try renderPNG(
                view: LaunchShowcaseView(languageCode: code),
                size: CGSize(width: 1280, height: 760),
                scale: 2,
                to: outputDir.appendingPathComponent("showcase-\(code).png")
            )
        }

        // 2. DMG Installer Showcase (2x Retina)
        let dmgData = try DMGBackground.renderPNG(scale: 2)
        guard let dmgBgImage = NSImage(data: dmgData) else {
            throw NDBusError("Could not decode DMGBackground image")
        }
        let applicationsIcon = NSWorkspace.shared.icon(forFile: "/Applications")
        try renderPNG(
            view: DMGInstallerShowcaseView(
                backgroundImage: dmgBgImage,
                appIconImage: AppIcon.loadMasterImage(),
                applicationsIcon: applicationsIcon
            ),
            size: CGSize(width: 900, height: 600),
            scale: 2,
            to: outputDir.appendingPathComponent("dmg-installer-showcase.png")
        )

        // 3. Seamless Animated GIFs (1x crisp for instant GitHub/Reddit/X loading)
        for code in languages {
            try renderLivePopoverGIF(languageCode: code, to: outputDir.appendingPathComponent("demo-live-\(code).gif"))
            try renderSignalPathGIF(languageCode: code, to: outputDir.appendingPathComponent("demo-signal-path-\(code).gif"))
            try renderHUDGIF(languageCode: code, to: outputDir.appendingPathComponent("demo-hud-\(code).gif"))
        }

        // 4. Extract representative check frames for visual verification
        let checksDir = outputDir.appendingPathComponent("_checks", isDirectory: true)
        if languages.contains("en") {
            try AnimatedGIFWriter.extractCheckFrames(
                from: outputDir.appendingPathComponent("demo-live-en.gif"),
                indices: [0, 30],
                prefix: "demo-live-en",
                to: checksDir
            )
            try AnimatedGIFWriter.extractCheckFrames(
                from: outputDir.appendingPathComponent("demo-signal-path-en.gif"),
                indices: [4, 30],
                prefix: "demo-signal-path-en",
                to: checksDir
            )
        }
    }

    // MARK: High-DPI PNG Rendering

    private static func renderPNG<V: View>(view: V, size: CGSize, scale: Int, to url: URL) throws {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderBack(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width) * scale,
            pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            window.close()
            throw NDBusError("bitmap allocation failed for \(url.lastPathComponent)")
        }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        window.close()

        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NDBusError("PNG encode failed for \(url.lastPathComponent)")
        }
        try png.write(to: url, options: .atomic)
        print("wrote \(url.path)")
    }

    // MARK: Seamless Animated GIF Renderers

    private static func snapshot(languageCode: String, frame: LaunchAudioFrame) -> PanelSnapshot {
        var snap = PreviewScene.controllerOn.snapshot(languageOverride: languageCode)
        snap.peakMeter = frame.peakMeter
        snap.signalPath.integrity.lastVerifiedCRC32 = frame.crc32
        snap.signalPath.integrity.verifiedWindows = frame.verifiedWindows
        snap.signalPath.isCRCVerified = true
        return snap
    }

    private static func measurePanelHeight(snapshot: PanelSnapshot, signalPathExpanded: Bool) -> CGFloat {
        let model = AppModel.preview(snapshot)
        let host = NSHostingView(
            rootView: PanelView(
                model: model,
                optionsOpen: false,
                signalPathExpanded: signalPathExpanded,
                scrollable: false,
                overrideWaveformPhase: 0
            )
            .preferredColorScheme(.dark)
            .environment(\.controlActiveState, .key)
        )
        let measured = host.fittingSize.height
        return ceil(measured / 2.0) * 2.0
    }

    private static func renderLivePopoverGIF(languageCode: String, to url: URL) throws {
        let count = 60
        let fps = 20.0
        let frames = LaunchAudioSimulator.generateFrames(count: count, fps: fps)
        let sampleSnap = snapshot(languageCode: languageCode, frame: frames[0])
        let panelHeight = measurePanelHeight(snapshot: sampleSnap, signalPathExpanded: false)
        // Menu bar (26) + top gap (12) + panelHeight + bottom margin (24), rounded up to even integer
        let canvasHeight = max(660, ceil((panelHeight + 62) / 2.0) * 2.0)
        let canvasSize = CGSize(width: 460, height: canvasHeight)

        let cgFrames = try captureGIFFrames(size: canvasSize, count: count) { index in
            let frame = frames[index]
            let snap = snapshot(languageCode: languageCode, frame: frame)
            return AnyView(
                LivePopoverGIFFrameView(
                    snapshot: snap,
                    phase: frame.waveformPhase,
                    signalPathExpanded: false,
                    canvasSize: canvasSize
                )
            )
        }
        try AnimatedGIFWriter.write(frames: cgFrames, frameDelay: 1.0 / fps, to: url)
        print("wrote \(url.path)")
    }

    private static func renderSignalPathGIF(languageCode: String, to url: URL) throws {
        let count = 64
        let fps = 16.0
        let frames = LaunchAudioSimulator.generateFrames(count: count, fps: fps)
        let sampleSnap = snapshot(languageCode: languageCode, frame: frames[0])
        let expandedPanelHeight = measurePanelHeight(snapshot: sampleSnap, signalPathExpanded: true)
        // Fixed canvas height large enough for expanded 4-stage timeline so there is 0% vertical jitter.
        let canvasHeight = max(840, ceil((expandedPanelHeight + 62) / 2.0) * 2.0)
        let canvasSize = CGSize(width: 460, height: canvasHeight)

        let cgFrames = try captureGIFFrames(size: canvasSize, count: count) { index in
            let frame = frames[index]
            let snap = snapshot(languageCode: languageCode, frame: frame)
            // 0..<16 (1.0s) collapsed -> 16..<54 (2.375s) expanded -> 54..<64 (0.625s) collapsed
            let expanded = (index >= 16 && index < 54)
            return AnyView(
                LivePopoverGIFFrameView(
                    snapshot: snap,
                    phase: frame.waveformPhase,
                    signalPathExpanded: expanded,
                    canvasSize: canvasSize
                )
            )
        }
        try AnimatedGIFWriter.write(frames: cgFrames, frameDelay: 1.0 / fps, to: url)
        print("wrote \(url.path)")
    }

    private static func renderHUDGIF(languageCode: String, to url: URL) throws {
        let count = 60
        let fps = 20.0
        let canvasSize = CGSize(width: 380, height: 250)
        let frames = LaunchAudioSimulator.generateFrames(count: count, fps: fps)

        let cgFrames = try captureGIFFrames(size: canvasSize, count: count) { index in
            let frame = frames[index]
            let snap = snapshot(languageCode: languageCode, frame: frame)
            return AnyView(
                LiveHUDGIFFrameView(
                    snapshot: snap,
                    phase: frame.waveformPhase,
                    canvasSize: canvasSize
                )
            )
        }
        try AnimatedGIFWriter.write(frames: cgFrames, frameDelay: 1.0 / fps, to: url)
        print("wrote \(url.path)")
    }

    /// Reuses a single offscreen dark-mode `NSWindow` + `NSHostingView` across all frames for fast, crisp 1x capture.
    private static func captureGIFFrames(
        size: CGSize,
        count: Int,
        makeView: (Int) -> AnyView
    ) throws -> [CGImage] {
        let host = NSHostingView(rootView: makeView(0))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        // Initial warm-up pass so AppKit/SwiftUI fonts & layers settle cleanly
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))

        var images: [CGImage] = []
        images.reserveCapacity(count)

        for i in 0..<count {
            host.rootView = makeView(i)
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.015))
            host.layoutSubtreeIfNeeded()

            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width),
                pixelsHigh: Int(size.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                throw NDBusError("GIF frame bitmap allocation failed at frame \(i)")
            }
            rep.size = size
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let cg = rep.cgImage else {
                throw NDBusError("GIF CGImage extraction failed at frame \(i)")
            }
            images.append(cg)
        }
        return images
    }
}
