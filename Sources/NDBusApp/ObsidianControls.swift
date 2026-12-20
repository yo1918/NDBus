import SwiftUI

// MARK: - Obsidian Velvet Black Glass Palette

enum ObsidianPalette {
    static let shellTop = Color(red: 0.047, green: 0.055, blue: 0.075)
    static let shellMid = Color(red: 0.031, green: 0.036, blue: 0.049)
    static let shellBottom = Color(red: 0.022, green: 0.025, blue: 0.035)

    static let cardTop = Color(red: 0.072, green: 0.082, blue: 0.106)
    static let cardBottom = Color(red: 0.052, green: 0.059, blue: 0.078)

    static let controlFill = Color(red: 0.078, green: 0.089, blue: 0.118)
    static let controlFillHover = Color(red: 0.106, green: 0.120, blue: 0.156)
    static let troughFill = Color(red: 0.022, green: 0.026, blue: 0.036)

    static let textPrimary = Color(red: 0.945, green: 0.960, blue: 0.985)
    static let textSecondary = Color(red: 0.600, green: 0.640, blue: 0.710)
    static let textMuted = Color(red: 0.400, green: 0.440, blue: 0.515)

    // Restrained optical micro-dot accents
    static let mintPlatinum = Color(red: 0.431, green: 0.906, blue: 0.718)   // #6EE7B7
    static let iceSapphire = Color(red: 0.576, green: 0.773, blue: 0.992)    // #93C5FD
    static let warmAmber = Color(red: 0.984, green: 0.749, blue: 0.141)      // #FBBF24
    static let roseClip = Color(red: 0.941, green: 0.541, blue: 0.424)       // #F08A6C
    static let titaniumSlate = Color(red: 0.490, green: 0.530, blue: 0.600)  // #7D8799
}

// MARK: - Double-Chamfered Obsidian Shell Surface

/// Full-panel obsidian velvet black glass background with a double-chamfered bezel echoing `AppIcon.png`.
struct ObsidianShellBackground: View {
    var cornerRadius: CGFloat = 16

    var body: some View {
        let outer = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let inner = RoundedRectangle(cornerRadius: max(0, cornerRadius - 2), style: .continuous)
        ZStack {
            outer.fill(
                LinearGradient(
                    colors: [ObsidianPalette.shellTop, ObsidianPalette.shellMid, ObsidianPalette.shellBottom],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            // Whisper-subtle cool platinum top edge light
            outer.fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.045), .clear],
                    startPoint: .top,
                    endPoint: UnitPoint(x: 0.5, y: 0.22)
                )
            )
        }
        .overlay(
            outer.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.19), Color.white.opacity(0.05), Color.white.opacity(0.11)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
        )
        .overlay(
            inner
                .strokeBorder(Color.white.opacity(0.045), lineWidth: 0.6)
                .padding(2.5)
        )
    }
}

/// Matte smoked obsidian glass inner card surface with hairline top-lit bevel.
struct ObsidianCardSurface: View {
    var cornerRadius: CGFloat = 14
    var accentBorder: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(
                LinearGradient(
                    colors: [ObsidianPalette.cardTop, ObsidianPalette.cardBottom],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            shape.fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.032), .clear],
                    startPoint: .top,
                    endPoint: UnitPoint(x: 0.5, y: 0.35)
                )
            )
        }
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        (accentBorder ?? Color.white).opacity(accentBorder == nil ? 0.13 : 0.34),
                        Color.white.opacity(0.04),
                        (accentBorder ?? Color.white).opacity(accentBorder == nil ? 0.06 : 0.18),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.75
            )
        )
    }
}

// MARK: - Refractive Crystal Waveform Watermark

/// Damped acoustic wave packet echoing the floating crystal waveform in `AppIcon.png`.
private struct AcousticWavePacketShape: Shape {
    var phase: Double = 0
    var frequency: Double = 2.65
    var amplitudeScale: Double = 1.0

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let steps = 120
        let midY = rect.midY
        let maxAmp = rect.height * 0.44 * amplitudeScale

        for i in 0...steps {
            let t = Double(i) / Double(steps) // 0 ... 1
            let centered = (t - 0.5) * 2.0    // -1 ... +1
            // Smooth Gaussian envelope matching the sculptural central peak of AppIcon.png
            let envelope = exp(-centered * centered * 3.8)
            let wave = sin(centered * .pi * frequency + phase) * envelope
            let x = rect.minX + CGFloat(t) * rect.width
            let y = midY - CGFloat(wave) * maxAmp
            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return path
    }
}

/// Barely-visible refractive dual-filament crystal waveform silhouette embedded inside obsidian panels.
struct CrystalWaveformWatermark: View {
    var opacityScale: Double = 1.0

    var body: some View {
        ZStack {
            // Subtle refractive depth fill between the two crystal filaments
            AcousticWavePacketShape(phase: 0.35, frequency: 2.65, amplitudeScale: 1.0)
                .stroke(
                    LinearGradient(
                        colors: [
                            .clear,
                            Color.white.opacity(0.06 * opacityScale),
                            Color(red: 0.84, green: 0.91, blue: 1.0).opacity(0.13 * opacityScale),
                            Color.white.opacity(0.07 * opacityScale),
                            .clear,
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
                )

            AcousticWavePacketShape(phase: 0.72, frequency: 2.45, amplitudeScale: 0.72)
                .stroke(
                    LinearGradient(
                        colors: [
                            .clear,
                            Color.white.opacity(0.04 * opacityScale),
                            Color(red: 0.78, green: 0.86, blue: 0.98).opacity(0.085 * opacityScale),
                            Color.white.opacity(0.03 * opacityScale),
                            .clear,
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 0.8, lineCap: .round, lineJoin: .round)
                )
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Bespoke Obsidian Toggle Style

struct ObsidianToggleStyle: ToggleStyle {
    enum Size {
        case large, regular, small

        var width: CGFloat {
            switch self {
            case .large: 42
            case .regular: 36
            case .small: 30
            }
        }

        var height: CGFloat {
            switch self {
            case .large: 23
            case .regular: 20
            case .small: 17
            }
        }

        var knobSize: CGFloat { height - 4 }
    }

    var size: Size = .regular
    var accentTint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        let travel = (size.width - size.knobSize - 4) / 2

        Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                configuration.isOn.toggle()
            }
        } label: {
            ZStack {
                // Track
                Capsule()
                    .fill(
                        isOn
                            ? LinearGradient(
                                colors: [
                                    Color(red: 0.11, green: 0.30, blue: 0.24),
                                    Color(red: 0.07, green: 0.20, blue: 0.16),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            : LinearGradient(
                                colors: [
                                    Color(red: 0.065, green: 0.075, blue: 0.100),
                                    Color(red: 0.095, green: 0.108, blue: 0.140),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
                    .overlay(
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(isOn ? 0.14 : 0.03), .clear],
                                    startPoint: .top,
                                    endPoint: .center
                                )
                            )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isOn
                                    ? (accentTint ?? ObsidianPalette.mintPlatinum).opacity(0.45)
                                    : Color.white.opacity(0.11),
                                lineWidth: 0.8
                            )
                    )

                // Sculpted crystal-glass knob
                Circle()
                    .fill(
                        isOn
                            ? LinearGradient(
                                colors: [Color.white, Color(red: 0.84, green: 0.88, blue: 0.94)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            : LinearGradient(
                                colors: [Color(red: 0.48, green: 0.52, blue: 0.59), Color(red: 0.34, green: 0.38, blue: 0.45)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(isOn ? 0.65 : 0.18), lineWidth: 0.6)
                    )
                    .frame(width: size.knobSize, height: size.knobSize)
                    .shadow(color: Color.black.opacity(0.55), radius: 2.5, y: 1)
                    .offset(x: isOn ? travel : -travel)
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Bespoke Obsidian Menu Picker

struct ObsidianMenuOption<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var id: Value { value }
}

/// Sleek smoked-glass dropdown menu replacing native gray `NSPopUpButton`.
struct ObsidianMenuPicker<Value: Hashable>: View {
    let selection: Value
    let options: [ObsidianMenuOption<Value>]
    let placeholder: String
    let maxWidth: CGFloat?
    let onSelect: (Value) -> Void

    @State private var isHovering = false

    init(
        selection: Value,
        options: [ObsidianMenuOption<Value>],
        placeholder: String = "",
        maxWidth: CGFloat? = 192,
        onSelect: @escaping (Value) -> Void
    ) {
        self.selection = selection
        self.options = options
        self.placeholder = placeholder
        self.maxWidth = maxWidth
        self.onSelect = onSelect
    }

    private var currentLabel: String {
        options.first(where: { $0.value == selection })?.label ?? placeholder
    }

    var body: some View {
        Menu {
            ForEach(options) { option in
                Button {
                    onSelect(option.value)
                } label: {
                    if option.value == selection {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(currentLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ObsidianPalette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ObsidianPalette.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovering ? ObsidianPalette.controlFillHover : ObsidianPalette.controlFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(isHovering ? 0.20 : 0.14), Color.white.opacity(0.05)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: maxWidth == nil, vertical: true)
        .onHover { isHovering = $0 }
    }
}

// MARK: - Bespoke Obsidian Slim Volume Slider

/// Sculpted 4pt recessed obsidian track + brushed crystal-platinum bar + 14pt glass knob.
struct ObsidianSlider: View {
    let value: Double
    let onChange: (Double) -> Void
    var onDoubleTap: (() -> Void)? = nil

    private let trackHeight: CGFloat = 4
    private let knobSize: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let clamped = min(1, max(0, value))
            let usableWidth = max(1, geo.size.width - knobSize)
            let knobCenterX = (knobSize / 2) + usableWidth * CGFloat(clamped)

            ZStack(alignment: .leading) {
                // Recessed obsidian groove
                Capsule()
                    .fill(ObsidianPalette.troughFill)
                    .frame(height: trackHeight)
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.black.opacity(0.7), Color.white.opacity(0.11)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.6
                            )
                    )

                // Brushed platinum-crystal active fill
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.25, green: 0.29, blue: 0.37),
                                Color(red: 0.66, green: 0.72, blue: 0.80),
                                Color(red: 0.93, green: 0.95, blue: 0.99),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(trackHeight, knobCenterX), height: trackHeight)
                    .overlay(
                        Capsule()
                            .fill(Color.white.opacity(0.35))
                            .frame(height: 1),
                        alignment: .top
                    )

                // Sculpted circular glass knob
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.white, Color(red: 0.80, green: 0.84, blue: 0.90)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.75), lineWidth: 0.7)
                    )
                    .frame(width: knobSize, height: knobSize)
                    .shadow(color: Color.black.opacity(0.60), radius: 3, y: 1.5)
                    .shadow(color: Color.white.opacity(0.18), radius: 2)
                    .position(x: knobCenterX, y: geo.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let raw = (drag.location.x - knobSize / 2) / usableWidth
                        let stepped = (min(1, max(0, Double(raw))) * 100).rounded() / 100
                        onChange(stepped)
                    }
            )
            .onTapGesture(count: 2) {
                onDoubleTap?()
            }
        }
        .frame(height: 20)
    }
}

// MARK: - Restrained Smoked-Glass Status Pill

struct ObsidianStatusPill: View {
    let text: String
    let dotColor: Color
    var textColor: Color = ObsidianPalette.textPrimary
    var monospaced: Bool = false

    var body: some View {
        HStack(spacing: 5.5) {
            OpticalStatusDot(color: dotColor, size: 5.5, haloSize: 11, active: true)
            Text(text)
                .font(monospaced ? .system(size: 10, weight: .semibold, design: .monospaced) : .system(size: 10.5, weight: .medium))
                .foregroundStyle(textColor)
                .lineLimit(1)
        }
        .padding(.leading, 6)
        .padding(.trailing, 9)
        .padding(.vertical, 3.5)
        .background(Color(red: 0.072, green: 0.082, blue: 0.106), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.15), Color.white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
        )
    }
}

// MARK: - Bespoke Obsidian Button Style

struct ObsidianButtonStyle: ButtonStyle {
    enum Variant {
        case standard
        case compact
        case prominent
        case compactProminent
        case destructive
    }

    var variant: Variant = .standard
    var fullWidth: Bool = false
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let isCompact = (variant == .compact || variant == .compactProminent)
        let cornerRadius: CGFloat = isCompact ? 7 : 9

        configuration.label
            .font(isCompact ? .system(size: 11, weight: .semibold) : .system(size: 12, weight: .semibold))
            .foregroundStyle(foregroundColor(pressed: pressed))
            .padding(.horizontal, isCompact ? 10 : 13)
            .padding(.vertical, isCompact ? 4.5 : 7)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(backgroundFill(pressed: pressed), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderGradient(pressed: pressed), lineWidth: 0.75)
            )
            .scaleEffect(pressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: pressed)
            .onHover { isHovering = $0 }
    }

    private func foregroundColor(pressed: Bool) -> Color {
        switch variant {
        case .prominent, .compactProminent:
            return Color(red: 0.04, green: 0.05, blue: 0.07)
        case .destructive:
            return isHovering ? Color(red: 0.98, green: 0.62, blue: 0.60) : ObsidianPalette.textSecondary
        case .standard, .compact:
            return pressed ? Color.white : ObsidianPalette.textPrimary
        }
    }

    private func backgroundFill(pressed: Bool) -> LinearGradient {
        switch variant {
        case .prominent, .compactProminent:
            return LinearGradient(
                colors: pressed
                    ? [Color(red: 0.80, green: 0.84, blue: 0.90), Color(red: 0.70, green: 0.75, blue: 0.82)]
                    : [Color(red: 0.94, green: 0.96, blue: 0.99), Color(red: 0.80, green: 0.84, blue: 0.90)],
                startPoint: .top,
                endPoint: .bottom
            )
        case .destructive:
            return LinearGradient(
                colors: isHovering
                    ? [Color(red: 0.18, green: 0.08, blue: 0.09), Color(red: 0.12, green: 0.06, blue: 0.07)]
                    : [Color(red: 0.082, green: 0.092, blue: 0.118), Color(red: 0.060, green: 0.068, blue: 0.090)],
                startPoint: .top,
                endPoint: .bottom
            )
        case .standard, .compact:
            return LinearGradient(
                colors: pressed
                    ? [Color(red: 0.13, green: 0.15, blue: 0.19), Color(red: 0.10, green: 0.11, blue: 0.15)]
                    : (isHovering
                        ? [Color(red: 0.115, green: 0.130, blue: 0.168), Color(red: 0.086, green: 0.098, blue: 0.128)]
                        : [Color(red: 0.088, green: 0.100, blue: 0.130), Color(red: 0.064, green: 0.073, blue: 0.098)]),
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func borderGradient(pressed: Bool) -> LinearGradient {
        switch variant {
        case .prominent, .compactProminent:
            return LinearGradient(colors: [Color.white.opacity(0.85), Color.white.opacity(0.35)], startPoint: .top, endPoint: .bottom)
        case .destructive:
            return LinearGradient(
                colors: isHovering
                    ? [Color(red: 0.95, green: 0.45, blue: 0.45).opacity(0.35), Color.white.opacity(0.06)]
                    : [Color.white.opacity(0.13), Color.white.opacity(0.05)],
                startPoint: .top,
                endPoint: .bottom
            )
        case .standard, .compact:
            return LinearGradient(
                colors: [Color.white.opacity(pressed ? 0.24 : (isHovering ? 0.19 : 0.14)), Color.white.opacity(0.05)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

// MARK: - Subtle Hairline Divider

struct ObsidianDivider: View {
    var body: some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [.clear, Color.white.opacity(0.10), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(height: 1)
    }
}
