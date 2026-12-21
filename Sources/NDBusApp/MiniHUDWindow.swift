import AppKit
import Observation
import SwiftUI
import NDBusCore

// MARK: - Floating Dark-Glass DAC Mini HUD View

/// Compact flagship-DAC floating telemetry HUD (304pt wide) used both inside `MiniHUDWindowController`
/// and in offscreen documentation previews.
struct MiniHUDView: View {
    let signalPath: AudioSignalPath
    let peakMeter: PeakMeterState
    let peerName: String?
    let hudMode: HUDDisplayMode
    let l10n: L10n
    var usesVisualEffectBackdrop: Bool = false
    var animateWaveform: Bool = false
    var overridePhase: Double? = nil
    var onUnpin: (() -> Void)? = nil

    @State private var isHovering = false

    private var theme: SignalPathTheme { .forGrade(signalPath.grade) }
    private var isActive: Bool { signalPath.grade != .idle }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            topRow
            heroSpecRow
            routeAndProofRow
            ObsidianDivider()
            StudioPeakMeterView(
                levels: peakMeter,
                isActive: isActive,
                showNumericDB: true,
                showScaleLegend: true,
                barHeight: 5.5
            )
        }
        .padding(16)
        .frame(width: 304, alignment: .leading)
        .background(
            ObsidianGlassBackground(
                grade: signalPath.grade,
                cornerRadius: 18,
                translucentForBackdrop: usesVisualEffectBackdrop,
                showWaveformWatermark: true,
                watermarkAlignment: .center,
                peakMeter: peakMeter,
                animateWaveform: animateWaveform,
                overridePhase: overridePhase
            )
        )
        .overlay(alignment: .top) {
            if hudMode == .pinned {
                Capsule()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 24, height: 2.5)
                    .padding(.top, 5)
                    .opacity(isHovering ? 1 : 0)
                    .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(.dark)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
    }

    // MARK: Top Branding & Grade Row

    private var topRow: some View {
        HStack(spacing: 7) {
            if let icon = AppIcon.loadMasterImage() {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.85))
            }

            Text(NDBusAppInfo.name)
                .font(.system(size: 12, weight: .semibold))
                .tracking(0.35)
                .foregroundStyle(Color.white.opacity(0.88))

            Spacer(minLength: 4)

            HStack(spacing: 5.5) {
                OpticalStatusDot(color: theme.dot, size: 5.5, haloSize: 11, active: isActive)
                Text(Wording.signalGrade(signalPath.grade, short: true, l10n: l10n))
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.2)
                    .foregroundStyle(theme.labelTint)
                    .lineLimit(1)
            }
            .padding(.leading, 5.5)
            .padding(.trailing, 9)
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

            if hudMode == .pinned, let onUnpin {
                Button(action: onUnpin) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.white.opacity(isHovering ? 0.90 : 0.48))
                        .frame(width: 20, height: 20)
                        .background(ObsidianPalette.controlFill, in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.65))
                }
                .buttonStyle(.plain)
                .help(l10n.string("hud.unpin_tooltip"))
            }
        }
    }

    // MARK: Center Hero Sample Rate & Precision Spec

    private var heroSpecRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let srcRate = signalPath.sourceSampleRate, isActive {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Wording.sampleRateNumber(srcRate))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("kHz")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.54))
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 3) {
                    Text(l10n.string("signal.float_pcm"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .lineLimit(1)

                    Text(secondarySpecLine)
                        .font(.system(size: 10.2, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(
                            (!signalPath.isSampleRateMatched || !signalPath.isVolumeBypassed)
                                ? ObsidianPalette.iceSapphire.opacity(0.90)
                                : ObsidianPalette.textSecondary
                        )
                        .lineLimit(1)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("—")
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.28))
                    Text("kHz")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.30))
                }
                Spacer(minLength: 6)
                Text(l10n.string("signal.waiting_stream"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.50))
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
            }
        }
    }

    private var secondarySpecLine: String {
        var parts: [String] = []
        if !signalPath.isSampleRateMatched, let outRate = signalPath.outputSampleRate {
            parts.append("→ \(Wording.kilohertz(outRate))")
        } else if let mbps = signalPath.bitrateMbps {
            parts.append(String(format: "%.2f Mbps", mbps))
        }
        if !signalPath.isVolumeBypassed {
            let pct = Int((Double(signalPath.volume) * 100).rounded(.down))
            parts.append("\(pct)%")
        } else if let rtt = signalPath.rttMilliseconds {
            parts.append(l10n.format("signal.link_rtt", rtt))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Route & Proof Row

    private var routeAndProofRow: some View {
        let sourceLabel = peerName ?? signalPath.sourceDeviceName ?? l10n.string("role.agent")
        let outputLabel = signalPath.outputDeviceName ?? l10n.string("card.system_default_device")

        return HStack(spacing: 6) {
            HStack(spacing: 4) {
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
            .font(.system(size: 10.8, weight: .medium))
            .foregroundStyle(ObsidianPalette.textSecondary)

            Spacer(minLength: 4)

            hudProofBadge
        }
    }

    @ViewBuilder
    private var hudProofBadge: some View {
        if signalPath.isCRCVerified {
            hudSmokedPill(text: "CRC32", dotColor: ObsidianPalette.mintPlatinum, monospaced: true)
        } else if signalPath.integrity.mismatchedWindows > 0 {
            hudSmokedPill(text: l10n.string("signal.crc_mismatch"), dotColor: ObsidianPalette.warmAmber, monospaced: false)
        } else if isActive && !signalPath.isSampleRateMatched {
            hudSmokedPill(text: "ASRC", dotColor: ObsidianPalette.iceSapphire, monospaced: true)
        } else if isActive && signalPath.isSampleRateMatched {
            hudSmokedPill(text: "1:1", dotColor: ObsidianPalette.mintPlatinum, monospaced: true)
        }
    }

    private func hudSmokedPill(text: String, dotColor: Color, monospaced: Bool) -> some View {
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
}

// MARK: - Live SwiftUI Host Wrapper

private struct LiveMiniHUDHostView: View {
    let model: AppModel
    let onUnpin: () -> Void

    var body: some View {
        let s = model.snapshot
        MiniHUDView(
            signalPath: s.signalPath,
            peakMeter: s.peakMeter,
            peerName: s.peerName,
            hudMode: s.hudMode,
            l10n: s.l10n,
            usesVisualEffectBackdrop: true,
            animateWaveform: model.isMeterPollingActive,
            onUnpin: onUnpin
        )
    }
}

// MARK: - HUD Window Geometry & Multi-Monitor Clamping

enum HUDWindowPosition {
    static let pinnedOriginXKey = "ndbus.hud.pinnedOriginX"
    static let pinnedOriginYKey = "ndbus.hud.pinnedOriginY"
    static let closeZoneSize: CGFloat = 44
    static let minVisibleWidth: CGFloat = 60
    static let minVisibleHeight: CGFloat = 40

    /// Excludes the top-right 44×44 corner (AppKit bottom-left origin) so clicking the `×` unpin button works reliably.
    static func isInCloseButtonZone(locationInWindow: NSPoint, panelSize: CGSize) -> Bool {
        locationInWindow.x >= panelSize.width - closeZoneSize
            && locationInWindow.y >= panelSize.height - closeZoneSize
    }

    /// Clamps a panel origin against the nearest screen `visibleFrame` (supporting multi-monitor negative coordinates)
    /// while guaranteeing at least 60pt horizontally and 40pt vertically remain visible below the menu bar.
    static func clampedOrigin(_ origin: NSPoint, panelSize: CGSize, visibleFrames: [NSRect]) -> NSPoint {
        guard !visibleFrames.isEmpty else { return origin }

        let center = NSPoint(
            x: origin.x + panelSize.width * 0.5,
            y: origin.y + panelSize.height * 0.5
        )
        let target = visibleFrames.min { a, b in
            squaredDistance(from: center, to: a) < squaredDistance(from: center, to: b)
        } ?? visibleFrames[0]

        let visibleW = min(minVisibleWidth, panelSize.width)
        let visibleH = min(minVisibleHeight, panelSize.height)

        let minX = target.minX + visibleW - panelSize.width
        let maxX = target.maxX - visibleW
        let clampedX = minX <= maxX ? min(max(origin.x, minX), maxX) : target.minX

        let minY = target.minY + visibleH - panelSize.height
        let maxY = target.maxY - panelSize.height
        let clampedY = minY <= maxY ? min(max(origin.y, minY), maxY) : target.minY

        return NSPoint(x: clampedX, y: clampedY)
    }

    private static func squaredDistance(from point: NSPoint, to rect: NSRect) -> CGFloat {
        let clampedX = min(max(point.x, rect.minX), rect.maxX)
        let clampedY = min(max(point.y, rect.minY), rect.maxY)
        let dx = point.x - clampedX
        let dy = point.y - clampedY
        return dx * dx + dy * dy
    }
}

// MARK: - Non-Activating Floating NSPanel with Explicit Focus-Free Drag

private final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var allowsDrag = false
    var onDidFinishDrag: ((NSPoint) -> Void)?

    private var dragStartMouse: NSPoint?
    private var dragStartOrigin: NSPoint?

    func beginDrag(startMouse: NSPoint) {
        dragStartMouse = startMouse
        dragStartOrigin = frame.origin
    }

    func updateDrag(currentMouse: NSPoint) {
        guard let startMouse = dragStartMouse, let startOrigin = dragStartOrigin else { return }
        let dx = currentMouse.x - startMouse.x
        let dy = currentMouse.y - startMouse.y
        setFrameOrigin(NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy))
    }

    @discardableResult
    func endDrag(visibleFrames: [NSRect]) -> NSPoint {
        let clamped = HUDWindowPosition.clampedOrigin(
            frame.origin,
            panelSize: frame.size,
            visibleFrames: visibleFrames
        )
        setFrameOrigin(clamped)
        dragStartMouse = nil
        dragStartOrigin = nil
        return clamped
    }

    override func sendEvent(_ event: NSEvent) {
        if allowsDrag,
           event.type == .leftMouseDown,
           !HUDWindowPosition.isInCloseButtonZone(locationInWindow: event.locationInWindow, panelSize: frame.size) {
            beginDrag(startMouse: NSEvent.mouseLocation)
            NSCursor.closedHand.push()
            defer { NSCursor.pop() }

            trackEvents(
                matching: [.leftMouseDragged, .leftMouseUp],
                timeout: .greatestFiniteMagnitude,
                mode: .eventTracking
            ) { [weak self] tracked, stop in
                guard let self, let tracked else {
                    stop.pointee = true
                    return
                }
                switch tracked.type {
                case .leftMouseDragged:
                    self.updateDrag(currentMouse: NSEvent.mouseLocation)
                case .leftMouseUp:
                    stop.pointee = true
                default:
                    break
                }
            }

            let visibleFrames = NSScreen.screens.map(\.visibleFrame)
            let finalOrigin = endDrag(visibleFrames: visibleFrames)
            onDidFinishDrag?(finalOrigin)
            return
        }
        super.sendEvent(event)
    }
}

/// Manages the floating dark-glass DAC Mini HUD across `.off`, `.autoToast`, and `.pinned` modes
/// without ever stealing keyboard focus or interrupting full-screen apps.
@MainActor
final class MiniHUDWindowController {
    static let shared = MiniHUDWindowController()

    private let defaults: UserDefaults
    private weak var model: AppModel?
    private var panel: NonActivatingHUDPanel?
    private var hasPositionedPinned = false
    private var visibilityGeneration: UInt64 = 0
    private var toastHideTask: Task<Void, Never>?
    private var crcWatchTask: Task<Void, Never>?

    private var wasStreamActive = false
    private var lastSampleRate: Double?
    private var hadBitExactCRC = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // Internal test hooks
    var panelOriginForTesting: NSPoint? { panel?.frame.origin }
    var panelAllowsDragForTesting: Bool { panel?.allowsDrag == true }
    var isPanelVisibleForTesting: Bool { panel?.isVisible == true }

    @discardableResult
    func simulateDragForTesting(from start: NSPoint, to end: NSPoint, visibleFrames: [NSRect]) -> NSPoint? {
        guard let panel, panel.allowsDrag else { return nil }
        panel.beginDrag(startMouse: start)
        panel.updateDrag(currentMouse: end)
        let finalOrigin = panel.endDrag(visibleFrames: visibleFrames)
        panel.onDidFinishDrag?(finalOrigin)
        return finalOrigin
    }

    private func loadSavedPinnedOrigin() -> NSPoint? {
        guard defaults.object(forKey: HUDWindowPosition.pinnedOriginXKey) != nil,
              defaults.object(forKey: HUDWindowPosition.pinnedOriginYKey) != nil else {
            return nil
        }
        let x = defaults.double(forKey: HUDWindowPosition.pinnedOriginXKey)
        let y = defaults.double(forKey: HUDWindowPosition.pinnedOriginYKey)
        guard x.isFinite, y.isFinite else { return nil }
        return NSPoint(x: x, y: y)
    }

    private func savePinnedOrigin(_ origin: NSPoint) {
        defaults.set(Double(origin.x), forKey: HUDWindowPosition.pinnedOriginXKey)
        defaults.set(Double(origin.y), forKey: HUDWindowPosition.pinnedOriginYKey)
    }

    func attach(model: AppModel) {
        self.model = model
        model.onHUDModeChanged = { [weak self] _ in
            self?.syncModeAndTriggers()
        }
        observeEngine()
        syncModeAndTriggers()
    }

    func detach() {
        toastHideTask?.cancel()
        toastHideTask = nil
        crcWatchTask?.cancel()
        crcWatchTask = nil
        panel?.orderOut(nil)
        panel = nil
        model?.setHUDVisible(false)
        model = nil
    }

    // MARK: Engine Observation (Zero Idle Polling)

    private func observeEngine() {
        guard let engine = model?.engine else { return }
        withObservationTracking {
            _ = engine.config.hudMode
            _ = engine.config.masterEnabled
            _ = engine.config.volume
            _ = engine.activeRoutes
            _ = engine.streamFormats
            _ = engine.connectionState
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.model != nil else { return }
                self.syncModeAndTriggers()
                self.observeEngine()
            }
        }
    }

    private func syncModeAndTriggers() {
        guard let model else { return }
        let snap = model.snapshot
        let mode = snap.hudMode
        let path = snap.signalPath
        let isActive = path.grade != .idle
        let rate = path.sourceSampleRate
        let isBitExactCRC = path.grade == .bitExact && path.isCRCVerified

        switch mode {
        case .off:
            crcWatchTask?.cancel()
            crcWatchTask = nil
            hidePanel(animated: false)
            wasStreamActive = isActive
            lastSampleRate = rate
            hadBitExactCRC = isBitExactCRC

        case .pinned:
            toastHideTask?.cancel()
            toastHideTask = nil
            crcWatchTask?.cancel()
            crcWatchTask = nil
            showPinned()
            wasStreamActive = isActive
            lastSampleRate = rate
            hadBitExactCRC = isBitExactCRC

        case .autoToast:
            let started = isActive && !wasStreamActive
            let rateChanged = isActive && rate != nil && lastSampleRate != nil && abs((rate ?? 0) - (lastSampleRate ?? 0)) > 0.5
            let crcJustVerified = isBitExactCRC && !hadBitExactCRC

            wasStreamActive = isActive
            lastSampleRate = rate
            hadBitExactCRC = isBitExactCRC

            if started || rateChanged || crcJustVerified {
                showAutoToast()
            } else if !isActive {
                crcWatchTask?.cancel()
                crcWatchTask = nil
                if panel?.isVisible == true && toastHideTask == nil {
                    hidePanel(animated: true)
                }
            } else if panel?.isVisible == true && toastHideTask == nil {
                // Transitioned from pinned -> autoToast
                hidePanel(animated: true)
            }

            if isActive && !isBitExactCRC {
                startBoundedCRCWatch()
            } else if !isActive || isBitExactCRC {
                crcWatchTask?.cancel()
                crcWatchTask = nil
            }
        }
    }

    /// Briefly watches for the first CRC32 confirmation after a stream starts in `.autoToast` mode.
    private func startBoundedCRCWatch() {
        guard crcWatchTask == nil else { return }
        crcWatchTask = Task { @MainActor [weak self] in
            defer { self?.crcWatchTask = nil }
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, let model = self.model else { return }
                let snap = model.snapshot
                guard snap.hudMode == .autoToast, snap.signalPath.grade != .idle else { return }
                if snap.signalPath.grade == .bitExact && snap.signalPath.isCRCVerified {
                    if !self.hadBitExactCRC {
                        self.hadBitExactCRC = true
                        self.showAutoToast()
                    }
                    return
                }
            }
        }
    }

    // MARK: Panel Lifecycle & Animations

    private func ensurePanel() -> NonActivatingHUDPanel? {
        if let panel { return panel }
        guard let model else { return nil }

        let initialRect = NSRect(x: 0, y: 0, width: 304, height: 186)
        let panel = NonActivatingHUDPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0

        let effectView = NSVisualEffectView(frame: initialRect)
        effectView.material = .hudWindow
        effectView.appearance = NSAppearance(named: .darkAqua)
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 18
        effectView.layer?.masksToBounds = true

        let hostView = NSHostingView(rootView: LiveMiniHUDHostView(model: model) { [weak model] in
            model?.setHUDMode(.autoToast)
        })
        hostView.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(hostView)
        NSLayoutConstraint.activate([
            hostView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            hostView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            hostView.topAnchor.constraint(equalTo: effectView.topAnchor),
            hostView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
        ])

        panel.contentView = effectView
        let fitSize = hostView.fittingSize
        if fitSize.width > 0, fitSize.height > 0 {
            panel.setContentSize(fitSize)
        }
        panel.onDidFinishDrag = { [weak self] origin in
            self?.savePinnedOrigin(origin)
        }
        self.panel = panel
        return panel
    }

    private func syncContentSize(_ panel: NSPanel) {
        if let effectView = panel.contentView, let host = effectView.subviews.first {
            let fit = host.fittingSize
            if fit.width > 0, fit.height > 0 {
                panel.setContentSize(fit)
            }
        }
    }

    private func positionTopRight(_ panel: NSPanel) {
        syncContentSize(panel)
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = panel.frame.size
        let origin = NSPoint(
            x: visible.maxX - size.width - 16,
            y: visible.maxY - size.height - 12
        )
        panel.setFrameOrigin(origin)
    }

    private func showPinned() {
        guard let panel = ensurePanel() else { return }
        visibilityGeneration &+= 1
        panel.ignoresMouseEvents = false
        panel.allowsDrag = true
        panel.isMovable = true
        panel.isMovableByWindowBackground = true

        syncContentSize(panel)
        if let savedOrigin = loadSavedPinnedOrigin() {
            let visibleFrames = NSScreen.screens.map(\.visibleFrame)
            let clamped = HUDWindowPosition.clampedOrigin(
                savedOrigin,
                panelSize: panel.frame.size,
                visibleFrames: visibleFrames
            )
            panel.setFrameOrigin(clamped)
            hasPositionedPinned = true
        } else if !hasPositionedPinned {
            positionTopRight(panel)
            hasPositionedPinned = true
        }

        model?.setHUDVisible(true)
        if !panel.isVisible || panel.alphaValue < 0.99 {
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.20
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            }
        }
    }

    private func showAutoToast() {
        guard let panel = ensurePanel() else { return }
        visibilityGeneration &+= 1
        toastHideTask?.cancel()
        toastHideTask = nil

        panel.ignoresMouseEvents = true
        panel.allowsDrag = false
        panel.isMovableByWindowBackground = false
        positionTopRight(panel)
        model?.setHUDVisible(true)
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1.0
        }

        toastHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled, let self else { return }
            self.toastHideTask = nil
            guard self.model?.snapshot.hudMode == .autoToast else { return }
            self.hidePanel(animated: true)
        }
    }

    private func hidePanel(animated: Bool) {
        visibilityGeneration &+= 1
        let gen = visibilityGeneration
        toastHideTask?.cancel()
        toastHideTask = nil
        guard let panel else {
            model?.setHUDVisible(false)
            return
        }
        panel.allowsDrag = false
        panel.ignoresMouseEvents = true
        if !animated {
            panel.alphaValue = 0
            panel.orderOut(nil)
            model?.setHUDVisible(false)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.36
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                guard let self, self.visibilityGeneration == gen, let panel else { return }
                panel.orderOut(nil)
                self.model?.setHUDVisible(false)
            }
        })
    }
}
