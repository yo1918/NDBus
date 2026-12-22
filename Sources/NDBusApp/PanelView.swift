import AppKit
import SwiftUI
import NDBusCore

// MARK: - Popover Adaptive Scroll Layout

/// Pure, testable geometry calculator keeping the menu bar popover within the active display's visible height.
enum PanelScrollLayout {
    static func maxPanelHeight(screenVisibleHeight: CGFloat) -> CGFloat {
        max(440, floor(min(screenVisibleHeight - 56, screenVisibleHeight * 0.90)))
    }

    static func maxBodyHeight(maxPanelHeight: CGFloat, headerHeight: CGFloat, footerHeight: CGFloat) -> CGFloat {
        max(220, floor(maxPanelHeight - headerHeight - footerHeight))
    }

    static func resolvedBodyHeight(contentHeight: CGFloat, maxBodyHeight: CGFloat) -> (height: CGFloat, isOverflowing: Bool) {
        if contentHeight <= maxBodyHeight {
            return (contentHeight, false)
        }
        return (maxBodyHeight, true)
    }
}

private struct PanelHeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 60
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct PanelFooterHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 72
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Top-left flipped document container so `NSScrollView` anchors content at the top edge.
private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Native AppKit scroll view hosting a SwiftUI subtree with synchronous Pass-0 height measurement.
@MainActor
private final class AdaptiveScrollNSScrollView: NSScrollView {
    let documentContainer = FlippedDocumentView()
    let hostingView: NSHostingView<AnyView>

    private var lastMeasuredHeight: CGFloat = -1
    private var lastMaxHeight: CGFloat = -1
    private var lastWidth: CGFloat = -1
    private var lastScrollToBottomToken: Int = 0

    init(rootView: AnyView, width: CGFloat) {
        self.hostingView = NSHostingView(rootView: rootView)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 1))

        drawsBackground = false
        contentView.drawsBackground = false
        borderType = .noBorder
        scrollerStyle = .overlay
        scrollerKnobStyle = .light
        autohidesScrollers = true
        hasHorizontalScroller = false
        hasVerticalScroller = false
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none

        hostingView.translatesAutoresizingMaskIntoConstraints = true
        documentContainer.addSubview(hostingView)
        documentView = documentContainer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setRootView(_ view: AnyView) {
        hostingView.rootView = view
    }

    /// Synchronously measures natural height of the hosted SwiftUI content at `width` (never returns 0 on Pass 0).
    /// Note: do NOT call `layoutSubtreeIfNeeded()` here because this runs inside SwiftUI `sizeThatFits`,
    /// where triggering `NSHostingView.layout()` causes a re-entrant AttributeGraph crash on macOS 27.
    func measureContentHeight(width: CGFloat) -> CGFloat {
        if abs(hostingView.frame.width - width) > 0.5 {
            hostingView.frame.size.width = width
        }
        let measured = ceil(hostingView.fittingSize.height)
        return max(1, measured)
    }

    /// Applies updated document geometry and scroll state only when height/maxHeight/width actually changed
    /// (preventing layout thrashing during 15 Hz peak meter updates).
    func applyLayoutIfNeeded(
        width: CGFloat,
        maxHeight: CGFloat,
        scrollToBottomToken: Int,
        onMetricsChange: @escaping @MainActor (_ measuredHeight: CGFloat, _ isOverflowing: Bool) -> Void
    ) {
        let measured = measureContentHeight(width: width)
        let resolved = PanelScrollLayout.resolvedBodyHeight(contentHeight: measured, maxBodyHeight: maxHeight)
        let visibleHeight = resolved.height
        let isOverflowing = resolved.isOverflowing

        let geometryChanged = abs(measured - lastMeasuredHeight) > 0.5
            || abs(maxHeight - lastMaxHeight) > 0.5
            || abs(width - lastWidth) > 0.5

        if geometryChanged {
            let previousScrollY = contentView.bounds.origin.y
            lastMeasuredHeight = measured
            lastMaxHeight = maxHeight
            lastWidth = width

            documentContainer.frame = NSRect(x: 0, y: 0, width: width, height: measured)
            hostingView.frame = NSRect(x: 0, y: 0, width: width, height: measured)

            hasVerticalScroller = isOverflowing
            verticalScrollElasticity = isOverflowing ? .automatic : .none

            let maxScrollY = max(0, measured - visibleHeight)
            let clampedY = min(max(0, previousScrollY), maxScrollY)
            if abs(contentView.bounds.origin.y - clampedY) > 0.5 {
                contentView.scroll(to: NSPoint(x: 0, y: clampedY))
                reflectScrolledClipView(contentView)
            }

            invalidateIntrinsicContentSize()
            DispatchQueue.main.async {
                onMetricsChange(measured, isOverflowing)
            }
        }

        if scrollToBottomToken != lastScrollToBottomToken {
            lastScrollToBottomToken = scrollToBottomToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                guard let self else { return }
                let latestMeasured = self.measureContentHeight(width: width)
                let latestVisible = min(latestMeasured, maxHeight)
                let targetY = max(0, latestMeasured - latestVisible)
                guard targetY > 1 else { return }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    self.contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: targetY))
                } completionHandler: { [weak self] in
                    Task { @MainActor in
                        guard let self else { return }
                        self.reflectScrolledClipView(self.contentView)
                    }
                }
            }
        }
    }
}

/// Single-pass synchronous scroll container that resolves exact content height on Pass 0
/// and only enables scrolling when content exceeds `maxHeight`.
@MainActor
private struct AdaptiveScrollContainer<Content: View>: NSViewRepresentable {
    let width: CGFloat
    let maxHeight: CGFloat
    let scrollToBottomToken: Int
    let onMetricsChange: @MainActor (_ measuredHeight: CGFloat, _ isOverflowing: Bool) -> Void
    let content: Content

    @Environment(\.controlActiveState) private var controlActiveState

    init(
        width: CGFloat,
        maxHeight: CGFloat,
        scrollToBottomToken: Int,
        onMetricsChange: @escaping @MainActor (_ measuredHeight: CGFloat, _ isOverflowing: Bool) -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.width = width
        self.maxHeight = maxHeight
        self.scrollToBottomToken = scrollToBottomToken
        self.onMetricsChange = onMetricsChange
        self.content = content()
    }

    private var wrappedContent: AnyView {
        AnyView(
            content
                .frame(width: width, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .preferredColorScheme(.dark)
                .environment(\.controlActiveState, controlActiveState)
        )
    }

    func makeNSView(context: Context) -> AdaptiveScrollNSScrollView {
        let scrollView = AdaptiveScrollNSScrollView(rootView: wrappedContent, width: width)
        scrollView.applyLayoutIfNeeded(
            width: width,
            maxHeight: maxHeight,
            scrollToBottomToken: scrollToBottomToken,
            onMetricsChange: onMetricsChange
        )
        return scrollView
    }

    func updateNSView(_ nsView: AdaptiveScrollNSScrollView, context: Context) {
        nsView.setRootView(wrappedContent)
        nsView.applyLayoutIfNeeded(
            width: width,
            maxHeight: maxHeight,
            scrollToBottomToken: scrollToBottomToken,
            onMetricsChange: onMetricsChange
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AdaptiveScrollNSScrollView, context: Context) -> CGSize? {
        nsView.setRootView(wrappedContent)
        let measured = nsView.measureContentHeight(width: width)
        let resolved = PanelScrollLayout.resolvedBodyHeight(contentHeight: measured, maxBodyHeight: maxHeight)
        return CGSize(width: width, height: resolved.height)
    }
}

/// Observes the visible height of the display hosting the popover window (updating on multi-monitor moves/resizes).
@MainActor
private struct WindowScreenObserver: NSViewRepresentable {
    let onScreenHeightChange: (CGFloat) -> Void

    final class ObservingView: NSView {
        var onScreenHeightChange: ((CGFloat) -> Void)?
        private nonisolated(unsafe) var windowScreenObserver: (any NSObjectProtocol)?
        private nonisolated(unsafe) var appScreenParamsObserver: (any NSObjectProtocol)?

        deinit {
            if let windowScreenObserver { NotificationCenter.default.removeObserver(windowScreenObserver) }
            if let appScreenParamsObserver { NotificationCenter.default.removeObserver(appScreenParamsObserver) }
        }

        func teardown() {
            onScreenHeightChange = nil
            if let windowScreenObserver {
                NotificationCenter.default.removeObserver(windowScreenObserver)
                self.windowScreenObserver = nil
            }
            if let appScreenParamsObserver {
                NotificationCenter.default.removeObserver(appScreenParamsObserver)
                self.appScreenParamsObserver = nil
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let windowScreenObserver {
                NotificationCenter.default.removeObserver(windowScreenObserver)
                self.windowScreenObserver = nil
            }
            if let window {
                windowScreenObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeScreenNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reportCurrentHeight() }
                }
            }
            if appScreenParamsObserver == nil {
                appScreenParamsObserver = NotificationCenter.default.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reportCurrentHeight() }
                }
            }
            reportCurrentHeight()
        }

        func reportCurrentHeight() {
            let height = window?.screen?.visibleFrame.height
                ?? NSScreen.main?.visibleFrame.height
                ?? 900
            onScreenHeightChange?(height)
        }
    }

    func makeNSView(context: Context) -> ObservingView {
        let view = ObservingView()
        view.onScreenHeightChange = onScreenHeightChange
        return view
    }

    func updateNSView(_ nsView: ObservingView, context: Context) {
        nsView.onScreenHeightChange = onScreenHeightChange
    }

    static func dismantleNSView(_ nsView: ObservingView, coordinator: ()) {
        nsView.teardown()
    }
}

/// Menu bar label: waveform icon + localized status text or live sample rate.
struct MenuBarLabel: View {
    let status: MenuBarStatus

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: status.symbol)
            Text(status.text)
                .monospacedDigit()
        }
    }
}

/// Full Obsidian Velvet Black Glass menu bar popover for both Main Mac (controller) and Remote Mac (agent) roles.
struct PanelView: View {
    static let panelWidth: CGFloat = 392

    let model: AppModel
    private let scrollable: Bool
    private let maxPanelHeightOverride: CGFloat?
    private let overrideWaveformPhase: Double?
    private let onPreferredSizeChange: ((CGSize) -> Void)?

    @State private var advancedOpen: Bool
    @State private var optionsOpen: Bool
    @State private var signalPathExpanded: Bool
    @State private var manualHostDraft: String = ""
    @State private var screenVisibleHeight: CGFloat = NSScreen.main?.visibleFrame.height ?? 900
    @State private var headerHeight: CGFloat = 60
    @State private var footerHeight: CGFloat = 72
    @State private var isOverflowing: Bool = false
    @State private var lastMeasuredBodyHeight: CGFloat = 0
    @State private var scrollToBottomToken: Int = 0

    init(
        model: AppModel,
        advancedOpen: Bool = false,
        optionsOpen: Bool = false,
        signalPathExpanded: Bool = false,
        scrollable: Bool = true,
        maxPanelHeightOverride: CGFloat? = nil,
        overrideWaveformPhase: Double? = nil,
        onPreferredSizeChange: ((CGSize) -> Void)? = nil
    ) {
        self.model = model
        self.scrollable = scrollable
        self.maxPanelHeightOverride = maxPanelHeightOverride
        self.overrideWaveformPhase = overrideWaveformPhase
        self.onPreferredSizeChange = onPreferredSizeChange
        _advancedOpen = State(initialValue: advancedOpen)
        _optionsOpen = State(initialValue: optionsOpen)
        _signalPathExpanded = State(initialValue: signalPathExpanded)
    }

    var body: some View {
        let s = model.snapshot
        let maxPanelHeight = maxPanelHeightOverride ?? PanelScrollLayout.maxPanelHeight(screenVisibleHeight: screenVisibleHeight)
        let maxBodyHeight = PanelScrollLayout.maxBodyHeight(
            maxPanelHeight: maxPanelHeight,
            headerHeight: headerHeight,
            footerHeight: footerHeight
        )
        let showDividers = scrollable && isOverflowing

        VStack(alignment: .leading, spacing: 0) {
            // Fixed Header
            header(s)
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 12)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: PanelHeaderHeightKey.self, value: geo.size.height)
                    }
                )

            if showDividers {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)
            }

            // Single-Pass Synchronous Scrollable (or Full-Height) Body
            if scrollable {
                AdaptiveScrollContainer(
                    width: Self.panelWidth,
                    maxHeight: maxBodyHeight,
                    scrollToBottomToken: scrollToBottomToken,
                    onMetricsChange: { measuredBody, overflowing in
                        if isOverflowing != overflowing {
                            isOverflowing = overflowing
                        }
                        if abs(lastMeasuredBodyHeight - measuredBody) > 0.5 {
                            lastMeasuredBodyHeight = measuredBody
                        }
                        notifyPreferredSize(maxBodyHeight: maxBodyHeight, measuredBody: measuredBody, overflowing: overflowing)
                    }
                ) {
                    bodyContent(s)
                        .padding(.horizontal, 16)
                        .padding(.top, showDividers ? 8 : 0)
                        .padding(.bottom, showDividers ? 10 : 0)
                }
                .onChange(of: advancedOpen) { _, isOpen in
                    if isOpen { scrollToBottomToken &+= 1 }
                }
                .onChange(of: optionsOpen) { _, isOpen in
                    if isOpen { scrollToBottomToken &+= 1 }
                }
            } else {
                bodyContent(s)
                    .padding(.horizontal, 16)
            }

            if showDividers {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)
            }

            // Fixed Footer
            footer(s, showTopDivider: !showDividers)
                .padding(.horizontal, 16)
                .padding(.top, showDividers ? 8 : 12)
                .padding(.bottom, 16)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: PanelFooterHeightKey.self, value: geo.size.height)
                    }
                )
        }
        .frame(width: Self.panelWidth)
        .background(ObsidianShellBackground(cornerRadius: 16))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background {
            if scrollable && maxPanelHeightOverride == nil {
                WindowScreenObserver { newHeight in
                    if newHeight > 0, abs(newHeight - screenVisibleHeight) > 0.5 {
                        screenVisibleHeight = newHeight
                    }
                }
            }
        }
        .onPreferenceChange(PanelHeaderHeightKey.self) { newValue in
            if newValue > 0, abs(newValue - headerHeight) > 0.5 {
                headerHeight = newValue
                notifyPreferredSize(maxBodyHeight: maxBodyHeight, measuredBody: lastMeasuredBodyHeight, overflowing: isOverflowing)
            }
        }
        .onPreferenceChange(PanelFooterHeightKey.self) { newValue in
            if newValue > 0, abs(newValue - footerHeight) > 0.5 {
                footerHeight = newValue
                notifyPreferredSize(maxBodyHeight: maxBodyHeight, measuredBody: lastMeasuredBodyHeight, overflowing: isOverflowing)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            manualHostDraft = s.manualPeerHost ?? ""
            model.setPopoverVisible(true)
        }
        .onDisappear {
            model.setPopoverVisible(false)
        }
        .onChange(of: s.manualPeerHost) { _, newValue in manualHostDraft = newValue ?? "" }
        .onChange(of: s.connected) { model.refresh() }
    }

    private func notifyPreferredSize(maxBodyHeight: CGFloat, measuredBody: CGFloat, overflowing: Bool) {
        guard let onPreferredSizeChange, measuredBody > 0 else { return }
        let resolvedBody = PanelScrollLayout.resolvedBodyHeight(contentHeight: measuredBody, maxBodyHeight: maxBodyHeight).height
        let dividerAllowance: CGFloat = overflowing ? 2 : 0
        let totalHeight = ceil(headerHeight + resolvedBody + footerHeight + dividerAllowance)
        onPreferredSizeChange(CGSize(width: Self.panelWidth, height: totalHeight))
    }

    @ViewBuilder
    private func bodyContent(_ s: PanelSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let conflictPeer = s.conflictingPeerName, !s.connected {
                roleConflictBanner(s, peerName: conflictPeer)
            } else if s.masterEnabled && !s.connected && s.bridgeSummary == nil {
                bridgeMissingBanner(s)
            }
            if s.role == .controller {
                SignalPathCardView(
                    signalPath: s.signalPath,
                    peakMeter: s.peakMeter,
                    peerName: s.peerName,
                    hudMode: s.hudMode,
                    l10n: s.l10n,
                    animateWaveform: model.isMeterPollingActive,
                    overridePhase: overrideWaveformPhase,
                    isExpanded: $signalPathExpanded,
                    onTogglePinnedHUD: { model.togglePinnedHUD() }
                )
                .id("signal-path-section")
                listenCard(s)
                micCard(s)
            } else {
                agentCard(s)
                summary
            }
            advanced(s)
                .id("advanced-section")
        }
    }

    // MARK: Header

    private func header(_ s: PanelSnapshot) -> some View {
        HStack(alignment: .center, spacing: 10) {
            if let icon = AppIcon.loadMasterImage() {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 28, height: 28)
                    .shadow(color: .black.opacity(0.55), radius: 4, y: 2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(s.role == .controller ? NDBusAppInfo.name : s.l10n.string("header.agent_title"))
                    .font(.system(size: 14, weight: .semibold))
                    .tracking(0.2)
                    .foregroundStyle(ObsidianPalette.textPrimary)
                HStack(spacing: 4) {
                    OpticalStatusDot(color: badgeColor(s), size: 5.5, haloSize: 10, active: s.masterEnabled)
                    Text(s.connectionText)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(ObsidianPalette.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            Text(s.masterEnabled ? s.l10n.string("menubar.on") : s.l10n.string("menubar.off"))
                .font(.system(size: 11.5, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(s.masterEnabled ? ObsidianPalette.mintPlatinum : ObsidianPalette.textMuted)
                .shadow(color: s.masterEnabled ? ObsidianPalette.mintPlatinum.opacity(0.45) : .clear, radius: 5, y: 0)
            Toggle(s.l10n.string("header.master_toggle_label"), isOn: Binding(get: { s.masterEnabled }, set: { model.setMaster($0) }))
                .toggleStyle(ObsidianToggleStyle(size: .large, accentTint: ObsidianPalette.mintPlatinum))
                .labelsHidden()
                .accessibilityLabel(s.l10n.string("header.master_toggle_label"))
        }
    }

    private func badgeColor(_ s: PanelSnapshot) -> Color {
        guard s.masterEnabled else { return ObsidianPalette.titaniumSlate }
        return s.connected ? ObsidianPalette.mintPlatinum : ObsidianPalette.warmAmber
    }

    // MARK: Role Conflict & Bridge Banners

    private func roleConflictBanner(_ s: PanelSnapshot, peerName: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Wording.roleConflictMessage(peerName: peerName, currentRole: s.role, l10n: s.l10n))
                .font(.system(size: 11.5))
                .foregroundStyle(ObsidianPalette.warmAmber)
                .fixedSize(horizontal: false, vertical: true)
            Button(Wording.roleConflictSwitchButton(targetRole: s.role.peer, l10n: s.l10n)) {
                model.setRole(s.role.peer)
            }
            .buttonStyle(ObsidianButtonStyle(variant: .compact))
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ObsidianCardSurface(cornerRadius: 12, accentBorder: ObsidianPalette.warmAmber))
    }

    private func bridgeMissingBanner(_ s: PanelSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(s.l10n.string("panel.bridge_missing_hint"))
                .font(.system(size: 11.5))
                .foregroundStyle(ObsidianPalette.warmAmber)
                .fixedSize(horizontal: false, vertical: true)
            Button(s.l10n.string("setup.open_button")) {
                model.openSetupGuide()
            }
            .buttonStyle(ObsidianButtonStyle(variant: .compact))
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ObsidianCardSurface(cornerRadius: 12, accentBorder: ObsidianPalette.warmAmber))
    }

    // MARK: Main Mac Cards

    private func listenCard(_ s: PanelSnapshot) -> some View {
        let title = Wording.listenTitle(peerName: s.peerName, l10n: s.l10n)
        return card(title, isOn: Binding(get: { s.listenRoute }, set: { model.setListen($0) }), dimmed: !s.masterEnabled) {
            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(ObsidianPalette.textSecondary)
                ObsidianSlider(
                    value: s.volume,
                    onChange: { model.setVolume($0) },
                    onDoubleTap: { model.setVolume(1) }
                )
                Text("\(Int((s.volume * 100).rounded(.down)))%")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(ObsidianPalette.textPrimary)
                    .frame(width: 40, alignment: .trailing)
            }
            HStack {
                if s.isOriginalSound {
                    ObsidianStatusPill(
                        text: s.l10n.string("card.original_sound_badge"),
                        dotColor: ObsidianPalette.mintPlatinum,
                        textColor: ObsidianPalette.textPrimary.opacity(0.90)
                    )
                } else {
                    Button(s.l10n.string("card.original_sound_button")) { model.setVolume(1) }
                        .buttonStyle(ObsidianButtonStyle(variant: .compact))
                }
                Spacer()
            }
            devicePicker(
                s.l10n.string("card.output_device"),
                devices: s.outputDevices,
                selected: s.selectedOutputUID,
                allowsDefault: true,
                l10n: s.l10n,
                onSelect: { model.setOutputDevice($0) }
            )

            obsidianDisclosure(s.l10n.string("card.options"), isExpanded: $optionsOpen) {
                VStack(alignment: .leading, spacing: 9) {
                    switchRow(
                        s.l10n.string("card.mute_remote_speaker"),
                        isOn: Binding(get: { s.muteRemoteSpeaker }, set: { model.setMuteRemoteSpeaker($0) })
                    )
                    devicePicker(
                        s.l10n.string("card.remote_capture_device"),
                        devices: s.captureDevices,
                        selected: s.selectedCaptureUID,
                        emptyText: s.connected ? s.l10n.string("card.no_devices") : s.l10n.string("card.select_after_connect"),
                        l10n: s.l10n,
                        onSelect: { model.setCaptureDevice($0) }
                    )
                }
                .padding(.top, 6)
            }
            .id("listen-options-section")
        }
    }

    private func micCard(_ s: PanelSnapshot) -> some View {
        let title = Wording.micTitle(peerName: s.peerName, l10n: s.l10n)
        return card(title, isOn: Binding(get: { s.micRoute }, set: { model.setMic($0) }), dimmed: !s.masterEnabled) {
            devicePicker(
                s.l10n.string("card.input_device"),
                devices: s.inputDevices,
                selected: s.selectedInputUID,
                allowsDefault: true,
                l10n: s.l10n,
                onSelect: { model.setInputDevice($0) }
            )
            HStack {
                ObsidianStatusPill(
                    text: Wording.virtualMic(s.virtualMic, streaming: s.virtualMicStreaming, l10n: s.l10n),
                    dotColor: s.virtualMic == .missing
                        ? ObsidianPalette.warmAmber
                        : (s.virtualMic == .unknown ? ObsidianPalette.titaniumSlate : ObsidianPalette.mintPlatinum),
                    textColor: ObsidianPalette.textPrimary.opacity(0.88)
                )
                Spacer()
            }
        }
    }

    // MARK: Remote Mac Agent Card

    private func agentCard(_ s: PanelSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            row(
                s.l10n.string("agent.peer_row"),
                s.connected ? (s.peerName ?? s.l10n.string("agent.connected")) : s.l10n.string("agent.waiting")
            )
            row(
                s.l10n.string("agent.virtual_mic_row"),
                Wording.virtualMic(s.virtualMic, streaming: s.virtualMicStreaming, l10n: s.l10n)
            )
            if s.virtualMic == .missing {
                Text(Wording.virtualMicGuide(l10n: s.l10n))
                    .font(.system(size: 11))
                    .foregroundStyle(ObsidianPalette.warmAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            loginSwitch(s)
            Text(s.l10n.string("agent.controlled_remotely"))
                .font(.system(size: 11))
                .foregroundStyle(ObsidianPalette.textMuted)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ObsidianCardSurface(cornerRadius: 14))
    }

    // MARK: Summary, Advanced, Footer

    private var summary: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Text(model.snapshot.qualityLine)
                .font(.system(size: 11, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(ObsidianPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func advanced(_ s: PanelSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            obsidianDisclosure(s.l10n.string("advanced.title"), isExpanded: $advancedOpen) {
                VStack(alignment: .leading, spacing: 10) {
                    if s.role == .controller {
                        labeledMenuRow(s.l10n.string("advanced.buffer")) {
                            ObsidianMenuPicker(
                                selection: s.bufferPreset,
                                options: BufferPreset.allCases.map {
                                    ObsidianMenuOption(value: $0, label: Wording.bufferName($0, l10n: s.l10n))
                                },
                                maxWidth: 184,
                                onSelect: { model.setBufferPreset($0) }
                            )
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                Text(s.l10n.string("advanced.sample_rate_sync"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(ObsidianPalette.textPrimary.opacity(0.88))
                                    .fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 6)
                                Button(s.l10n.string("advanced.sync_now")) { model.syncNow() }
                                    .buttonStyle(ObsidianButtonStyle(variant: .compact))
                                    .fixedSize()
                                    .disabled(!s.connected)
                                    .opacity(s.connected ? 1 : 0.45)
                                Toggle(
                                    s.l10n.string("advanced.sample_rate_sync"),
                                    isOn: Binding(get: { s.sampleRateSync }, set: { model.setSampleRateSync($0) })
                                )
                                .toggleStyle(ObsidianToggleStyle(size: .small))
                                .labelsHidden()
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                switchRow(
                                    s.l10n.string("advanced.sample_rate_sync"),
                                    isOn: Binding(get: { s.sampleRateSync }, set: { model.setSampleRateSync($0) })
                                )
                                HStack {
                                    Spacer()
                                    Button(s.l10n.string("advanced.sync_now")) { model.syncNow() }
                                        .buttonStyle(ObsidianButtonStyle(variant: .compact))
                                        .disabled(!s.connected)
                                        .opacity(s.connected ? 1 : 0.45)
                                }
                            }
                        }

                        switchRow(
                            s.l10n.string("advanced.show_sample_rate"),
                            isOn: Binding(get: { s.showSampleRateInMenuBar }, set: { model.setShowSampleRateInMenuBar($0) })
                        )
                        labeledMenuRow(s.l10n.string("advanced.hud_mode")) {
                            ObsidianMenuPicker(
                                selection: s.hudMode,
                                options: HUDDisplayMode.allCases.map {
                                    ObsidianMenuOption(value: $0, label: Wording.hudModeName($0, l10n: s.l10n))
                                },
                                maxWidth: 164,
                                onSelect: { model.setHUDMode($0) }
                            )
                        }
                    } else {
                        switchRow(
                            s.l10n.string("advanced.show_sample_rate"),
                            isOn: Binding(get: { s.showSampleRateInMenuBar }, set: { model.setShowSampleRateInMenuBar($0) })
                        )
                    }

                    labeledMenuRow(s.l10n.string("advanced.role")) {
                        ObsidianMenuPicker(
                            selection: s.roleOverride,
                            options: [
                                ObsidianMenuOption(value: NodeRole?.none, label: s.l10n.string("role.auto")),
                                ObsidianMenuOption(value: NodeRole?.some(.controller), label: s.l10n.string("role.controller")),
                                ObsidianMenuOption(value: NodeRole?.some(.agent), label: s.l10n.string("role.agent")),
                            ],
                            maxWidth: 164,
                            onSelect: { model.setRole($0) }
                        )
                    }

                    labeledMenuRow(s.l10n.string("advanced.language")) {
                        ObsidianMenuPicker(
                            selection: s.languageOverride,
                            options: [ObsidianMenuOption(value: String?.none, label: s.l10n.string("advanced.language_system"))]
                                + AppLanguage.supported.map { ObsidianMenuOption(value: String?.some($0.code), label: $0.nativeName) },
                            maxWidth: 164,
                            onSelect: { model.setLanguage($0) }
                        )
                    }

                    row(s.l10n.string("advanced.bridge_label"), s.bridgeSummary ?? s.l10n.string("advanced.bridge_none"))

                    HStack(spacing: 6) {
                        Text(s.l10n.string("advanced.manual_ip"))
                            .font(.system(size: 12))
                            .foregroundStyle(ObsidianPalette.textSecondary)
                        Spacer()
                        TextField(
                            "",
                            text: $manualHostDraft,
                            prompt: Text(s.l10n.string("advanced.manual_ip_placeholder"))
                                .foregroundStyle(Color(red: 0.56, green: 0.61, blue: 0.69))
                        )
                        .textFieldStyle(.plain)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(ObsidianPalette.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(width: 152)
                            .background(ObsidianPalette.troughFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7)
                            )
                            .onSubmit { model.setManualPeerHost(manualHostDraft) }
                        Button(s.l10n.string("advanced.manual_ip_apply")) {
                            model.setManualPeerHost(manualHostDraft)
                        }
                        .buttonStyle(ObsidianButtonStyle(variant: .compact))
                    }

                    if s.role == .controller { loginSwitch(s) }

                    HStack(spacing: 8) {
                        Button(s.l10n.string("advanced.reconnect")) { model.reconnect() }
                            .buttonStyle(ObsidianButtonStyle(variant: .compact))
                        Button(s.l10n.string("setup.open_button")) { model.openSetupGuide() }
                            .buttonStyle(ObsidianButtonStyle(variant: .compact))
                    }

                    ObsidianDivider()

                    HStack(spacing: 8) {
                        Button(s.l10n.string("about.button")) { model.openAbout() }
                            .buttonStyle(ObsidianButtonStyle(variant: .compact))
                        Spacer(minLength: 6)
                        Text(NDBusAppInfo.formattedVersion())
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(ObsidianPalette.textMuted)
                        Button {
                            NSWorkspace.shared.open(NDBusAppInfo.githubURL)
                        } label: {
                            HStack(spacing: 3) {
                                Text("GitHub")
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(ObsidianPalette.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 10)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(ObsidianCardSurface(cornerRadius: 13))
    }

    private func footer(_ s: PanelSnapshot, showTopDivider: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let error = s.lastError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(ObsidianPalette.roseClip)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showTopDivider {
                ObsidianDivider()
            }
            Button {
                model.quit()
            } label: {
                Text(s.l10n.string("footer.quit"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(ObsidianButtonStyle(variant: .destructive, fullWidth: true))
            .keyboardShortcut("q")
        }
    }

    // MARK: Components

    private func card<Content: View>(
        _ title: String,
        isOn: Binding<Bool>,
        dimmed: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ObsidianPalette.textPrimary)
                Spacer()
                Toggle(title, isOn: isOn)
                    .toggleStyle(ObsidianToggleStyle(size: .regular))
                    .labelsHidden()
            }
            VStack(alignment: .leading, spacing: 10, content: content)
                .disabled(!isOn.wrappedValue)
                .opacity(isOn.wrappedValue ? 1 : 0.42)
        }
        .padding(13)
        .background(ObsidianCardSurface(cornerRadius: 14))
        .opacity(dimmed ? 0.68 : 1)
    }

    private func devicePicker(
        _ title: String,
        devices: [DeviceChoice],
        selected: String?,
        allowsDefault: Bool = false,
        emptyText: String? = nil,
        l10n: L10n,
        onSelect: @escaping (String?) -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(ObsidianPalette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
            Spacer(minLength: 6)
            if devices.isEmpty && !allowsDefault {
                Text(emptyText ?? l10n.string("card.no_devices"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(ObsidianPalette.textMuted)
            } else {
                var options: [ObsidianMenuOption<String>] = []
                let _ = {
                    if allowsDefault {
                        options.append(ObsidianMenuOption(value: "", label: l10n.string("card.system_default_device")))
                    }
                    if let selected, !devices.contains(where: { $0.uid == selected }) {
                        options.append(ObsidianMenuOption(value: selected, label: l10n.string("card.disconnected_device")))
                    }
                    options.append(contentsOf: devices.map { ObsidianMenuOption(value: $0.uid, label: $0.name) })
                }()
                ObsidianMenuPicker(
                    selection: selected ?? "",
                    options: options,
                    placeholder: l10n.string("card.system_default_device"),
                    maxWidth: 188
                ) { uid in
                    onSelect(uid.isEmpty ? nil : uid)
                }
            }
        }
    }

    private func labeledMenuRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(ObsidianPalette.textSecondary)
            Spacer(minLength: 6)
            content()
        }
    }

    private func obsidianDisclosure<Content: View>(
        _ title: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.wrappedValue.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ObsidianPalette.textMuted)
                        .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                        .frame(width: 11)
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ObsidianPalette.textSecondary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded.wrappedValue {
                content()
            }
        }
    }

    private func switchRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(ObsidianPalette.textPrimary.opacity(0.88))
                .lineLimit(1)
            Spacer(minLength: 6)
            Toggle(title, isOn: isOn)
                .toggleStyle(ObsidianToggleStyle(size: .small))
                .labelsHidden()
        }
    }

    private func loginSwitch(_ s: PanelSnapshot) -> some View {
        switchRow(
            s.l10n.string("advanced.launch_at_login"),
            isOn: Binding(get: { s.launchAtLogin }, set: { model.setLaunchAtLogin($0) })
        )
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(ObsidianPalette.textSecondary)
            Spacer()
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(ObsidianPalette.textPrimary.opacity(0.90))
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}
