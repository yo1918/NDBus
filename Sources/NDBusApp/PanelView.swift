import SwiftUI
import NDBusCore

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
    let model: AppModel
    @State private var advancedOpen: Bool
    @State private var optionsOpen: Bool
    @State private var signalPathExpanded: Bool
    @State private var manualHostDraft: String = ""

    init(model: AppModel, advancedOpen: Bool = false, optionsOpen: Bool = false, signalPathExpanded: Bool = false) {
        self.model = model
        _advancedOpen = State(initialValue: advancedOpen)
        _optionsOpen = State(initialValue: optionsOpen)
        _signalPathExpanded = State(initialValue: signalPathExpanded)
    }

    var body: some View {
        let s = model.snapshot
        VStack(alignment: .leading, spacing: 12) {
            header(s)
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
                    isExpanded: $signalPathExpanded,
                    onTogglePinnedHUD: model.togglePinnedHUD
                )
                listenCard(s)
                micCard(s)
            } else {
                agentCard(s)
                summary
            }
            advanced(s)
            footer(s)
        }
        .padding(16)
        .frame(width: 392)
        .background(ObsidianShellBackground(cornerRadius: 16))
        .preferredColorScheme(.dark)
        .onAppear {
            manualHostDraft = s.manualPeerHost ?? ""
            model.setPopoverVisible(true)
        }
        .onDisappear {
            model.setPopoverVisible(false)
        }
        .onChange(of: s.manualPeerHost) { _, newValue in manualHostDraft = newValue ?? "" }
        .task {
            model.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                model.refreshVirtualMic()
            }
        }
        .onChange(of: s.connected) { model.refresh() }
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
            Toggle(s.l10n.string("header.master_toggle_label"), isOn: Binding(get: { s.masterEnabled }, set: model.setMaster))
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
        return card(title, isOn: Binding(get: { s.listenRoute }, set: model.setListen), dimmed: !s.masterEnabled) {
            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(ObsidianPalette.textSecondary)
                ObsidianSlider(
                    value: s.volume,
                    onChange: model.setVolume,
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
                onSelect: model.setOutputDevice
            )

            obsidianDisclosure(s.l10n.string("card.options"), isExpanded: $optionsOpen) {
                VStack(alignment: .leading, spacing: 9) {
                    switchRow(
                        s.l10n.string("card.mute_remote_speaker"),
                        isOn: Binding(get: { s.muteRemoteSpeaker }, set: model.setMuteRemoteSpeaker)
                    )
                    devicePicker(
                        s.l10n.string("card.remote_capture_device"),
                        devices: s.captureDevices,
                        selected: s.selectedCaptureUID,
                        emptyText: s.connected ? s.l10n.string("card.no_devices") : s.l10n.string("card.select_after_connect"),
                        l10n: s.l10n,
                        onSelect: model.setCaptureDevice
                    )
                }
                .padding(.top, 6)
            }
        }
    }

    private func micCard(_ s: PanelSnapshot) -> some View {
        let title = Wording.micTitle(peerName: s.peerName, l10n: s.l10n)
        return card(title, isOn: Binding(get: { s.micRoute }, set: model.setMic), dimmed: !s.masterEnabled) {
            devicePicker(
                s.l10n.string("card.input_device"),
                devices: s.inputDevices,
                selected: s.selectedInputUID,
                allowsDefault: true,
                l10n: s.l10n,
                onSelect: model.setInputDevice
            )
            switchRow(
                s.l10n.string("card.voice_processing"),
                isOn: Binding(get: { s.voiceProcessing }, set: model.setVoiceProcessing)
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
                                onSelect: model.setBufferPreset
                            )
                        }
                        switchRow(
                            s.l10n.string("advanced.sample_rate_sync"),
                            isOn: Binding(get: { s.sampleRateSync }, set: model.setSampleRateSync)
                        )
                        Button(s.l10n.string("advanced.sync_now")) { model.syncNow() }
                            .buttonStyle(ObsidianButtonStyle(variant: .compact))
                            .disabled(!s.connected)
                            .opacity(s.connected ? 1 : 0.45)

                        switchRow(
                            s.l10n.string("advanced.show_sample_rate"),
                            isOn: Binding(get: { s.showSampleRateInMenuBar }, set: model.setShowSampleRateInMenuBar)
                        )
                        labeledMenuRow(s.l10n.string("advanced.hud_mode")) {
                            ObsidianMenuPicker(
                                selection: s.hudMode,
                                options: HUDDisplayMode.allCases.map {
                                    ObsidianMenuOption(value: $0, label: Wording.hudModeName($0, l10n: s.l10n))
                                },
                                maxWidth: 164,
                                onSelect: model.setHUDMode
                            )
                        }
                    } else {
                        switchRow(
                            s.l10n.string("advanced.show_sample_rate"),
                            isOn: Binding(get: { s.showSampleRateInMenuBar }, set: model.setShowSampleRateInMenuBar)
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
                            onSelect: model.setRole
                        )
                    }

                    labeledMenuRow(s.l10n.string("advanced.language")) {
                        ObsidianMenuPicker(
                            selection: s.languageOverride,
                            options: [ObsidianMenuOption(value: String?.none, label: s.l10n.string("advanced.language_system"))]
                                + AppLanguage.supported.map { ObsidianMenuOption(value: String?.some($0.code), label: $0.nativeName) },
                            maxWidth: 164,
                            onSelect: model.setLanguage
                        )
                    }

                    row(s.l10n.string("advanced.bridge_label"), s.bridgeSummary ?? s.l10n.string("advanced.bridge_none"))

                    HStack(spacing: 6) {
                        Text(s.l10n.string("advanced.manual_ip"))
                            .font(.system(size: 12))
                            .foregroundStyle(ObsidianPalette.textSecondary)
                        Spacer()
                        TextField(s.l10n.string("advanced.manual_ip_placeholder"), text: $manualHostDraft)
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
                }
                .padding(.top, 10)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(ObsidianCardSurface(cornerRadius: 13))
    }

    private func footer(_ s: PanelSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let error = s.lastError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(ObsidianPalette.roseClip)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ObsidianDivider()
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
            isOn: Binding(get: { s.launchAtLogin }, set: model.setLaunchAtLogin)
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
