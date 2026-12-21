import SwiftUI
import NDBusCore

// MARK: - Restrained Optical Theme Palette

/// Restrained monochrome obsidian + micro-accent optical palette keyed by `SignalPathGrade`.
struct SignalPathTheme {
    let dot: Color
    let edgeTint: Color
    let labelTint: Color
    let conduitTint: Color

    static func forGrade(_ grade: SignalPathGrade) -> SignalPathTheme {
        switch grade {
        case .bitExact:
            return SignalPathTheme(
                dot: ObsidianPalette.mintPlatinum,
                edgeTint: ObsidianPalette.mintPlatinum.opacity(0.24),
                labelTint: ObsidianPalette.textPrimary,
                conduitTint: ObsidianPalette.mintPlatinum.opacity(0.55)
            )
        case .processed:
            return SignalPathTheme(
                dot: ObsidianPalette.iceSapphire,
                edgeTint: ObsidianPalette.iceSapphire.opacity(0.24),
                labelTint: ObsidianPalette.textPrimary,
                conduitTint: ObsidianPalette.iceSapphire.opacity(0.55)
            )
        case .degraded:
            return SignalPathTheme(
                dot: ObsidianPalette.warmAmber,
                edgeTint: ObsidianPalette.warmAmber.opacity(0.28),
                labelTint: ObsidianPalette.warmAmber,
                conduitTint: ObsidianPalette.warmAmber.opacity(0.55)
            )
        case .idle:
            return SignalPathTheme(
                dot: ObsidianPalette.titaniumSlate,
                edgeTint: Color.white.opacity(0.10),
                labelTint: ObsidianPalette.textSecondary,
                conduitTint: Color.white.opacity(0.18)
            )
        }
    }
}

// MARK: - Obsidian Velvet Black Glass Surface (with Crystal Waveform Watermark)

/// Pure deep obsidian velvet black glass housing with whisper-subtle platinum reflection,
/// embedded refractive crystal waveform silhouette, and hairline optical edge tint.
struct ObsidianGlassBackground: View {
    let grade: SignalPathGrade
    var cornerRadius: CGFloat = 15
    var translucentForBackdrop: Bool = false
    var showWaveformWatermark: Bool = true
    var watermarkAlignment: Alignment = .center
    var peakMeter: PeakMeterState = .zero
    var animateWaveform: Bool = false
    var overridePhase: Double? = nil

    var body: some View {
        let theme = SignalPathTheme.forGrade(grade)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            if translucentForBackdrop {
                shape.fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.036, green: 0.042, blue: 0.056).opacity(0.84),
                            Color(red: 0.018, green: 0.021, blue: 0.029).opacity(0.90),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            } else {
                shape.fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.055, green: 0.062, blue: 0.080),
                            Color(red: 0.031, green: 0.035, blue: 0.047),
                            Color(red: 0.018, green: 0.020, blue: 0.028),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            }

            // Whisper-subtle cool platinum crystal reflection across upper glass edge (zero color fog)
            shape.fill(
                RadialGradient(
                    colors: [
                        Color(red: 0.84, green: 0.90, blue: 1.0).opacity(0.065),
                        Color.white.opacity(0.02),
                        .clear,
                    ],
                    center: UnitPoint(x: 0.24, y: 0.0),
                    startRadius: 2,
                    endRadius: 200
                )
            )

            shape.fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.065), Color.white.opacity(0.012), .clear],
                    startPoint: .top,
                    endPoint: UnitPoint(x: 0.5, y: 0.26)
                )
            )

            // Barely-visible refractive crystal waveform echoing AppIcon.png (animates when live audio plays)
            if showWaveformWatermark {
                CrystalWaveformWatermark(
                    opacityScale: grade == .idle ? 0.65 : 1.0,
                    peakMeter: peakMeter,
                    isActive: grade != .idle,
                    accentColor: theme.dot,
                    animateWhenPlaying: animateWaveform,
                    overridePhase: overridePhase
                )
                .frame(height: 68)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: watermarkAlignment)
                .padding(.horizontal, 6)
                .clipShape(shape)
            }
        }
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.20),
                        Color.white.opacity(0.055),
                        theme.edgeTint,
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.9
            )
        )
        .overlay(
            shape.stroke(Color.black.opacity(0.65), lineWidth: 0.5)
        )
    }
}

// MARK: - Delicate Glowing Optical Micro-Dot

struct OpticalStatusDot: View {
    let color: Color
    var size: CGFloat = 6
    var haloSize: CGFloat = 12
    var active: Bool = true

    var body: some View {
        ZStack {
            if active {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [color.opacity(0.68), color.opacity(0.22), .clear],
                            center: .center,
                            startRadius: 0,
                            endRadius: haloSize / 2
                        )
                    )
                    .frame(width: haloSize, height: haloSize)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
                .overlay(
                    Circle()
                        .fill(Color.white.opacity(active ? 0.72 : 0.22))
                        .frame(width: size * 0.36, height: size * 0.36)
                        .offset(x: -size * 0.12, y: -size * 0.12)
                )
        }
        .frame(width: haloSize, height: haloSize)
    }
}

// MARK: - Poetic Liquid Crystal Glass L/R Peak Meter

/// Sculptural liquid-crystal glass L/R mastering meter (-48 dB .. 0 dB) with continuous quartz-silver
/// refraction, pearl-white tip glow, floating crystal peak-hold filament, and hairline dBFS scale.
struct StudioPeakMeterView: View {
    let levels: PeakMeterState
    let isActive: Bool
    var showNumericDB: Bool = true
    var showScaleLegend: Bool = true
    var barHeight: CGFloat = 6.0

    private let floorDB: Double = -48.0
    private let clipThresholdDB: Float = -1.5

    var body: some View {
        VStack(alignment: .leading, spacing: 5.5) {
            channelRow(label: "L", db: levels.leftDB, holdDB: levels.leftHoldDB)
            channelRow(label: "R", db: levels.rightDB, holdDB: levels.rightHoldDB)
            if showScaleLegend {
                scaleLegend
                    .padding(.top, 0.5)
            }
        }
    }

    private func channelRow(label: String, db: Float, holdDB: Float) -> some View {
        let levelFrac = isActive ? PeakMeterState.normalized(db) : 0
        let holdFrac = isActive ? PeakMeterState.normalized(holdDB) : 0
        let isNearClip = isActive && db >= clipThresholdDB
        let isHoldNearClip = isActive && holdDB >= clipThresholdDB
        let showHold = isActive && holdDB > Float(floorDB) + 0.5

        return HStack(spacing: 7) {
            Text(label)
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.white.opacity(isActive ? 0.44 : 0.24))
                .frame(width: 9, alignment: .leading)

            GeometryReader { geo in
                let trackW = max(1, geo.size.width)
                let fillW = trackW * CGFloat(levelFrac)
                let holdX = min(trackW - 1, max(1, trackW * CGFloat(holdFrac)))
                let midY = geo.size.height / 2

                ZStack(alignment: .leading) {
                    // 1. Recessed obsidian glass trough
                    Capsule()
                        .fill(ObsidianPalette.troughFill)
                        .frame(height: barHeight)
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [Color.black.opacity(0.92), Color.white.opacity(0.12)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.6
                                )
                        )

                    // 2. Continuous translucent liquid-crystal bar
                    if fillW > 1.0 {
                        let tipColor: Color = isNearClip
                            ? ObsidianPalette.roseClip
                            : Color(red: 0.949, green: 0.965, blue: 0.988) // #F2F6FC pearl-crystal

                        // Seamless smoked titanium -> translucent quartz silver -> luminous pearl-crystal tip
                        Capsule()
                            .fill(
                                LinearGradient(
                                    stops: [
                                        .init(color: Color(red: 0.133, green: 0.157, blue: 0.196), location: 0.0),   // #222832
                                        .init(color: Color(red: 0.34, green: 0.39, blue: 0.46), location: 0.45),
                                        .init(color: Color(red: 0.56, green: 0.61, blue: 0.69), location: 0.78),   // #8C99AB
                                        .init(color: tipColor, location: 1.0),
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(barHeight, fillW), height: barHeight - 1.0)
                            .padding(.horizontal, 0.5)
                            .overlay(
                                // Razor-thin 1pt specular crystal highlight ribbon along top edge
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.12), Color.white.opacity(0.52), Color.white.opacity(0.88)],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: max(barHeight - 2, fillW - 2), height: 1.0)
                                    .padding(.top, 0.7),
                                alignment: .top
                            )
                            .shadow(color: tipColor.opacity(isNearClip ? 0.38 : 0.28), radius: 3.5)
                    }

                    // 3. Floating crystal peak-hold filament needle
                    if showHold {
                        let filamentColor: Color = isHoldNearClip ? ObsidianPalette.roseClip : Color.white
                        Capsule()
                            .fill(filamentColor.opacity(0.95))
                            .frame(width: 1.5, height: barHeight + 3.0)
                            .shadow(color: filamentColor.opacity(0.82), radius: 3.5)
                            .position(x: holdX, y: midY)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .frame(height: barHeight + 4)

            if showNumericDB {
                Text(isActive ? PeakMeterState.formattedDB(db) : "−∞")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(numericColor(db: db))
                    .frame(width: 34, alignment: .trailing)
            }
        }
    }

    private func numericColor(db: Float) -> Color {
        guard isActive, db > Float(floorDB) + 0.5 else {
            return ObsidianPalette.textMuted.opacity(0.75)
        }
        if db >= clipThresholdDB {
            return ObsidianPalette.roseClip
        }
        return Color.white.opacity(0.76)
    }

    private var scaleLegend: some View {
        HStack(spacing: 7) {
            Color.clear.frame(width: 9, height: 1)
            GeometryReader { geo in
                let width = geo.size.width
                let marks: [(label: String, db: Double, edge: HorizontalAlignment)] = [
                    ("-48", -48, .leading),
                    ("-24", -24, .center),
                    ("-12", -12, .center),
                    ("-6", -6, .center),
                    ("0", 0, .trailing),
                ]
                ZStack(alignment: .topLeading) {
                    ForEach(marks, id: \.label) { mark in
                        let frac = (mark.db - floorDB) / (0.0 - floorDB)
                        let tickX: CGFloat = {
                            switch mark.edge {
                            case .leading: return 1
                            case .trailing: return max(1, width - 1)
                            default: return width * frac
                            }
                        }()
                        let labelX: CGFloat = {
                            switch mark.edge {
                            case .leading: return 9
                            case .trailing: return max(0, width - 3)
                            default: return width * frac
                            }
                        }()
                        // Delicate 0.5pt hairline calibration tick
                        Rectangle()
                            .fill(Color.white.opacity(mark.db == 0 ? 0.34 : 0.18))
                            .frame(width: 0.6, height: 3)
                            .position(x: tickX, y: 1.5)

                        Text(mark.label)
                            .font(.system(size: 7.8, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(mark.db == 0 ? 0.50 : 0.34))
                            .fixedSize()
                            .position(x: labelX, y: 9)
                    }
                }
            }
            .frame(height: 14)
            if showNumericDB {
                Text("dBFS")
                    .font(.system(size: 7.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.30))
                    .frame(width: 34, alignment: .trailing)
                    .padding(.top, 3)
            }
        }
    }
}

// MARK: - Signal Path Instrumentation Card

/// Obsidian velvet-black DAC instrumentation card with sculptural liquid-crystal peak meter,
/// concise 1-word grade pill, restrained CRC32 proof, and expandable 4-stage fiber-optic timeline.
struct SignalPathCardView: View {
    let signalPath: AudioSignalPath
    let peakMeter: PeakMeterState
    let peerName: String?
    let hudMode: HUDDisplayMode
    let l10n: L10n
    var animateWaveform: Bool = false
    var overridePhase: Double? = nil
    @Binding var isExpanded: Bool
    let onTogglePinnedHUD: () -> Void

    private var theme: SignalPathTheme { .forGrade(signalPath.grade) }
    private var isActive: Bool { signalPath.grade != .idle }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            oledHeaderRow
            heroSpecRow
            if isActive {
                compactRouteProofRow
            }
            ObsidianDivider()
            StudioPeakMeterView(
                levels: peakMeter,
                isActive: isActive,
                showNumericDB: true,
                showScaleLegend: true,
                barHeight: 6.0
            )
            if isExpanded {
                ObsidianDivider()
                    .padding(.top, 1)
                fiberOpticTimeline
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ObsidianGlassBackground(
                grade: signalPath.grade,
                cornerRadius: 15,
                showWaveformWatermark: true,
                watermarkAlignment: isExpanded ? .top : .center,
                peakMeter: peakMeter,
                animateWaveform: animateWaveform,
                overridePhase: overridePhase
            )
        )
        .shadow(color: Color.black.opacity(0.45), radius: 12, y: 5)
    }

    // MARK: Top OLED Header

    private var oledHeaderRow: some View {
        HStack(spacing: 7) {
            // Ultra-concise 1-word grade pill (e.g. "● Bit-Exact", "● Hi-Res")
            HStack(spacing: 5.5) {
                OpticalStatusDot(color: theme.dot, size: 6, haloSize: 12, active: isActive)
                Text(Wording.signalGrade(signalPath.grade, short: false, l10n: l10n))
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.2)
                    .foregroundStyle(theme.labelTint)
                    .lineLimit(1)
            }
            .padding(.leading, 6)
            .padding(.trailing, 9.5)
            .padding(.vertical, 3.5)
            .background(Color(red: 0.075, green: 0.085, blue: 0.110), in: Capsule())
            .overlay(
                Capsule().strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.16), theme.edgeTint],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
            )

            Spacer(minLength: 4)

            // Mini HUD pin toggle button
            Button(action: onTogglePinnedHUD) {
                Image(systemName: hudMode == .pinned ? "pip.fill" : "pip.enter")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(hudMode == .pinned ? ObsidianPalette.textPrimary : ObsidianPalette.textSecondary)
                    .frame(width: 25, height: 23)
                    .background(
                        hudMode == .pinned ? Color.white.opacity(0.14) : ObsidianPalette.controlFill,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                hudMode == .pinned ? Color.white.opacity(0.28) : Color.white.opacity(0.11),
                                lineWidth: 0.75
                            )
                    )
            }
            .buttonStyle(.plain)
            .help(l10n.string(hudMode == .pinned ? "hud.unpin_tooltip" : "hud.pin_tooltip"))

            // Expand / collapse 4-stage Signal Path timeline
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(ObsidianPalette.textSecondary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .frame(width: 25, height: 23)
                    .background(ObsidianPalette.controlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .help(l10n.string(isExpanded ? "signal.details_collapse" : "signal.details_expand"))
        }
    }

    // MARK: Hero Numeric Spec Readout

    private var heroSpecRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let srcRate = signalPath.sourceSampleRate, isActive {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Wording.sampleRateNumber(srcRate))
                        .font(.system(size: 31, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(ObsidianPalette.textPrimary)
                    Text("kHz")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ObsidianPalette.textSecondary)
                    if !signalPath.isSampleRateMatched, let outRate = signalPath.outputSampleRate {
                        Text("→ \(Wording.kilohertz(outRate))")
                            .font(.system(size: 9.8, weight: .semibold, design: .monospaced))
                            .foregroundStyle(ObsidianPalette.iceSapphire)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.06), in: Capsule())
                            .overlay(Capsule().strokeBorder(ObsidianPalette.iceSapphire.opacity(0.28), lineWidth: 0.6))
                            .baselineOffset(2)
                    }
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 3) {
                    Text(l10n.format("signal.bit_depth_ch", signalPath.bitDepth, signalPath.sourceChannels))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ObsidianPalette.textPrimary.opacity(0.88))
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        if let mbps = signalPath.bitrateMbps {
                            Text(String(format: "%.2f Mbps", mbps))
                        }
                        if let rtt = signalPath.rttMilliseconds {
                            Text("·")
                                .foregroundStyle(Color.white.opacity(0.28))
                            Text(l10n.format("signal.link_rtt", rtt))
                        }
                    }
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(ObsidianPalette.textSecondary)
                    .lineLimit(1)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("—")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.26))
                    Text("kHz")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.28))
                }
                Spacer(minLength: 8)
                Text(l10n.string("signal.waiting_stream"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ObsidianPalette.textMuted)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
            }
        }
    }

    // MARK: Compact Route & Restrained CRC32 Strip

    private var compactRouteProofRow: some View {
        let sourceLabel = peerName ?? signalPath.sourceDeviceName ?? l10n.string("role.agent")
        let outputLabel = signalPath.outputDeviceName ?? l10n.string("card.system_default_device")

        return HStack(spacing: 6) {
            HStack(spacing: 4.5) {
                Text(sourceLabel)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "arrow.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(ObsidianPalette.textMuted)
                Text(outputLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(ObsidianPalette.textSecondary)

            Spacer(minLength: 4)

            compactProofChip
        }
    }

    @ViewBuilder
    private var compactProofChip: some View {
        if signalPath.isCRCVerified, let crc = signalPath.integrity.lastVerifiedCRC32 {
            let hex = Wording.formatCRC32Hex(crc)
            smokedProofCapsule(text: "CRC32 \(hex)", dotColor: ObsidianPalette.mintPlatinum, monospaced: true)
        } else if signalPath.integrity.mismatchedWindows > 0 {
            smokedProofCapsule(text: l10n.string("signal.crc_mismatch"), dotColor: ObsidianPalette.warmAmber, monospaced: false)
        } else if !signalPath.isVolumeBypassed {
            let pct = Int((Double(signalPath.volume) * 100).rounded(.down))
            smokedProofCapsule(text: l10n.format("signal.volume_scaled", pct), dotColor: ObsidianPalette.iceSapphire, monospaced: true)
        } else if signalPath.peerSupportsChecksum {
            smokedProofCapsule(text: l10n.string("signal.crc_pending"), dotColor: ObsidianPalette.titaniumSlate, monospaced: false)
        } else if signalPath.isSampleRateMatched {
            smokedProofCapsule(text: "1:1", dotColor: ObsidianPalette.mintPlatinum, monospaced: true)
        }
    }

    private func smokedProofCapsule(text: String, dotColor: Color, monospaced: Bool) -> some View {
        HStack(spacing: 4.5) {
            Circle()
                .fill(dotColor)
                .frame(width: 4.5, height: 4.5)
                .shadow(color: dotColor.opacity(0.65), radius: 2)
            Text(text)
                .font(monospaced ? .system(size: 9.2, weight: .medium, design: .monospaced) : .system(size: 9.2, weight: .medium))
                .foregroundStyle(ObsidianPalette.textPrimary.opacity(0.86))
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Color(red: 0.072, green: 0.082, blue: 0.106), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7))
        .fixedSize()
    }

    // MARK: Expanded 4-Stage Fiber-Optic Timeline

    private var fiberOpticTimeline: some View {
        let mint = ObsidianPalette.mintPlatinum
        let ice = ObsidianPalette.iceSapphire
        let amber = ObsidianPalette.warmAmber
        let slate = ObsidianPalette.titaniumSlate

        let stage1Color = isActive ? mint : slate
        let stage2Color: Color = !isActive ? slate : (signalPath.hasRecentTransportIssue ? amber : mint)
        let stage3Color: Color = {
            guard isActive else { return slate }
            if signalPath.integrity.mismatchedWindows > 0 { return amber }
            if signalPath.isVolumeBypassed && abs(signalPath.driftCorrectionPPM) < 0.5 && signalPath.isPassthroughActive {
                return mint
            }
            return ice
        }()
        let stage4Color: Color = !isActive ? slate : (signalPath.isSampleRateMatched ? mint : ice)

        return VStack(alignment: .leading, spacing: 8) {
            Text(l10n.string("signal.title").uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(1.4)
                .foregroundStyle(ObsidianPalette.textMuted)

            VStack(alignment: .leading, spacing: 0) {
                timelineStage(
                    stageLabel: l10n.string("signal.stage_capture"),
                    primaryText: signalPath.sourceDeviceName ?? peerName ?? l10n.string("role.agent"),
                    secondaryText: captureDetailLine,
                    nodeColor: stage1Color,
                    nextLineColor: stage2Color,
                    isLast: false
                )

                timelineStage(
                    stageLabel: l10n.string("signal.stage_link"),
                    primaryText: linkPrimaryLine,
                    secondaryText: linkSecondaryLine,
                    nodeColor: stage2Color,
                    nextLineColor: stage3Color,
                    isLast: false
                )

                timelineStage(
                    stageLabel: l10n.string("signal.stage_processing"),
                    primaryText: processingPrimaryLine,
                    secondaryText: l10n.format("signal.asrc_ppm", signalPath.driftCorrectionPPM),
                    nodeColor: stage3Color,
                    nextLineColor: stage4Color,
                    isLast: false
                ) {
                    crcProofRow
                }

                timelineStage(
                    stageLabel: l10n.string("signal.stage_output"),
                    primaryText: signalPath.outputDeviceName ?? l10n.string("card.system_default_device"),
                    secondaryText: outputDetailLine,
                    nodeColor: stage4Color,
                    nextLineColor: nil,
                    isLast: true
                )
            }
        }
    }

    private var captureDetailLine: String {
        guard let rate = signalPath.sourceSampleRate else {
            return l10n.string("signal.waiting_stream")
        }
        return "\(Wording.kilohertz(rate)) · \(l10n.format("signal.bit_depth_ch", signalPath.bitDepth, signalPath.sourceChannels))"
    }

    private var linkPrimaryLine: String {
        if let mbps = signalPath.bitrateMbps {
            return l10n.format("signal.mbps_uncompressed", mbps)
        }
        return l10n.string("signal.waiting_stream")
    }

    private var linkSecondaryLine: String {
        var parts: [String] = []
        if let rtt = signalPath.rttMilliseconds {
            parts.append(l10n.format("signal.link_rtt", rtt))
        }
        parts.append(l10n.format("signal.loss_count", signalPath.framesLost))
        if signalPath.underruns > 0 {
            parts.append(l10n.format("signal.underrun_count", signalPath.underruns))
        }
        return parts.joined(separator: " · ")
    }

    private var processingPrimaryLine: String {
        let vol: String
        if signalPath.isVolumeBypassed {
            vol = l10n.string("signal.volume_bypass")
        } else {
            let pct = Int((Double(signalPath.volume) * 100).rounded(.down))
            vol = l10n.format("signal.volume_scaled", pct)
        }
        return "\(vol) · \(l10n.string("signal.no_dsp"))"
    }

    private var outputDetailLine: String {
        guard let outRate = signalPath.outputSampleRate else {
            return l10n.string("signal.waiting_stream")
        }
        let rateStr = Wording.kilohertz(outRate)
        if signalPath.isSampleRateMatched {
            return l10n.format("signal.matched_1to1", rateStr)
        }
        return l10n.format("signal.resampled", rateStr)
    }

    @ViewBuilder
    private var crcProofRow: some View {
        HStack(spacing: 6) {
            if signalPath.isCRCVerified, let crc = signalPath.integrity.lastVerifiedCRC32 {
                let hex = Wording.formatCRC32Hex(crc)
                smokedProofCapsule(text: "CRC32 \(hex)", dotColor: ObsidianPalette.mintPlatinum, monospaced: true)
                if signalPath.integrity.verifiedWindows > 0 {
                    Text(l10n.format("signal.crc_windows", signalPath.integrity.verifiedWindows))
                        .font(.system(size: 9.2, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(ObsidianPalette.textMuted)
                        .lineLimit(1)
                }
            } else if signalPath.integrity.mismatchedWindows > 0 {
                smokedProofCapsule(text: l10n.string("signal.crc_mismatch"), dotColor: ObsidianPalette.warmAmber, monospaced: false)
            } else if signalPath.peerSupportsChecksum {
                smokedProofCapsule(text: l10n.string("signal.crc_pending"), dotColor: ObsidianPalette.titaniumSlate, monospaced: false)
            } else if isActive {
                smokedProofCapsule(text: l10n.string("signal.crc_unsupported"), dotColor: ObsidianPalette.titaniumSlate, monospaced: false)
            }
        }
        .padding(.top, 2.5)
    }

    private func timelineStage(
        stageLabel: String,
        primaryText: String,
        secondaryText: String,
        nodeColor: Color,
        nextLineColor: Color?,
        isLast: Bool
    ) -> some View {
        timelineStage(
            stageLabel: stageLabel,
            primaryText: primaryText,
            secondaryText: secondaryText,
            nodeColor: nodeColor,
            nextLineColor: nextLineColor,
            isLast: isLast
        ) {
            EmptyView()
        }
    }

    private func timelineStage<Extra: View>(
        stageLabel: String,
        primaryText: String,
        secondaryText: String,
        nodeColor: Color,
        nextLineColor: Color?,
        isLast: Bool,
        @ViewBuilder extra: () -> Extra
    ) -> some View {
        HStack(alignment: .top, spacing: 9) {
            VStack(spacing: 0) {
                OpticalStatusDot(color: nodeColor, size: 6.0, haloSize: 12, active: isActive)
                    .padding(.top, 1)
                if !isLast {
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.28), (nextLineColor ?? nodeColor).opacity(0.32)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 1.2)
                        .frame(maxHeight: .infinity)
                        .padding(.vertical, 1)
                }
            }
            .frame(width: 14)

            VStack(alignment: .leading, spacing: 2) {
                Text(stageLabel)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(ObsidianPalette.textSecondary)
                Text(primaryText)
                    .font(.system(size: 11.2, weight: .semibold))
                    .foregroundStyle(ObsidianPalette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(secondaryText)
                    .font(.system(size: 9.8, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(ObsidianPalette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                extra()
            }
            .padding(.bottom, isLast ? 2 : 10)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
