import SwiftUI
import NDBusCore

/// Menu bar label: waveform icon + localized status text.
struct MenuBarLabel: View {
    let status: MenuBarStatus

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: status.symbol)
            Text(status.text)
        }
    }
}

/// Menu bar popover for both Main Mac (controller) and Remote Mac (agent) roles.
struct PanelView: View {
    let model: AppModel
    @State private var advancedOpen: Bool
    @State private var optionsOpen: Bool
    @State private var manualHostDraft: String = ""

    init(model: AppModel, advancedOpen: Bool = false, optionsOpen: Bool = false) {
        self.model = model
        _advancedOpen = State(initialValue: advancedOpen)
        _optionsOpen = State(initialValue: optionsOpen)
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
                listenCard(s)
                micCard(s)
            } else {
                agentCard(s)
            }
            summary
            advanced(s)
            footer(s)
        }
        .padding(16)
        .frame(width: 364)
        .onAppear { manualHostDraft = s.manualPeerHost ?? "" }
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
            VStack(alignment: .leading, spacing: 3) {
                Text(s.role == .controller ? NDBusAppInfo.name : s.l10n.string("header.agent_title"))
                    .font(.headline)
                HStack(spacing: 6) {
                    Circle().fill(badgeColor(s)).frame(width: 8, height: 8)
                    Text(s.connectionText).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(s.masterEnabled ? s.l10n.string("menubar.on") : s.l10n.string("menubar.off"))
                .font(.callout.weight(.bold))
                .foregroundStyle(s.masterEnabled ? Color.green : Color.secondary)
            Toggle(s.l10n.string("header.master_toggle_label"), isOn: Binding(get: { s.masterEnabled }, set: model.setMaster))
                .toggleStyle(.switch).labelsHidden().controlSize(.large)
                .accessibilityLabel(s.l10n.string("header.master_toggle_label"))
        }
    }

    private func badgeColor(_ s: PanelSnapshot) -> Color {
        guard s.masterEnabled else { return .gray }
        return s.connected ? .green : .orange
    }

    // MARK: Role Conflict Helper

    private func roleConflictBanner(_ s: PanelSnapshot, peerName: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Wording.roleConflictMessage(peerName: peerName, currentRole: s.role, l10n: s.l10n))
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            Button(Wording.roleConflictSwitchButton(targetRole: s.role.peer, l10n: s.l10n)) {
                model.setRole(s.role.peer)
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func bridgeMissingBanner(_ s: PanelSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(s.l10n.string("panel.bridge_missing_hint"))
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            Button(s.l10n.string("setup.open_button")) {
                model.openSetupGuide()
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Main Mac Cards

    private func listenCard(_ s: PanelSnapshot) -> some View {
        let title = Wording.listenTitle(peerName: s.peerName, l10n: s.l10n)
        return card(title, isOn: Binding(get: { s.listenRoute }, set: model.setListen), dimmed: !s.masterEnabled) {
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(value: Binding(get: { s.volume }, set: model.setVolume), in: 0...1, step: 0.01)
                Text("\(Int((s.volume * 100).rounded(.down)))%").monospacedDigit().frame(width: 40, alignment: .trailing)
            }
            HStack {
                if s.isOriginalSound {
                    badge(s.l10n.string("card.original_sound_badge"), color: .green)
                } else {
                    Button(s.l10n.string("card.original_sound_button")) { model.setVolume(1) }.controlSize(.small)
                }
                Spacer()
            }
            devicePicker(s.l10n.string("card.output_device"), devices: s.outputDevices, selected: s.selectedOutputUID,
                         allowsDefault: true, l10n: s.l10n, onSelect: model.setOutputDevice)
            DisclosureGroup(s.l10n.string("card.options"), isExpanded: $optionsOpen) {
                VStack(alignment: .leading, spacing: 8) {
                    switchRow(s.l10n.string("card.mute_remote_speaker"),
                              isOn: Binding(get: { s.muteRemoteSpeaker }, set: model.setMuteRemoteSpeaker))
                    devicePicker(s.l10n.string("card.remote_capture_device"), devices: s.captureDevices,
                                 selected: s.selectedCaptureUID,
                                 emptyText: s.connected ? s.l10n.string("card.no_devices") : s.l10n.string("card.select_after_connect"),
                                 l10n: s.l10n, onSelect: model.setCaptureDevice)
                }
                .padding(.top, 6)
            }
            .font(.callout)
        }
    }

    private func micCard(_ s: PanelSnapshot) -> some View {
        let title = Wording.micTitle(peerName: s.peerName, l10n: s.l10n)
        return card(title, isOn: Binding(get: { s.micRoute }, set: model.setMic), dimmed: !s.masterEnabled) {
            devicePicker(s.l10n.string("card.input_device"), devices: s.inputDevices, selected: s.selectedInputUID,
                         allowsDefault: true, l10n: s.l10n, onSelect: model.setInputDevice)
            switchRow(s.l10n.string("card.voice_processing"),
                      isOn: Binding(get: { s.voiceProcessing }, set: model.setVoiceProcessing))
            HStack {
                badge(Wording.virtualMic(s.virtualMic, streaming: s.virtualMicStreaming, l10n: s.l10n),
                      color: s.virtualMic == .missing ? .orange : (s.virtualMic == .unknown ? .gray : .green))
                Spacer()
            }
        }
    }

    // MARK: Remote Mac Agent Card

    private func agentCard(_ s: PanelSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row(s.l10n.string("agent.peer_row"),
                s.connected ? (s.peerName ?? s.l10n.string("agent.connected")) : s.l10n.string("agent.waiting"))
            row(s.l10n.string("agent.virtual_mic_row"),
                Wording.virtualMic(s.virtualMic, streaming: s.virtualMicStreaming, l10n: s.l10n))
            if s.virtualMic == .missing {
                Text(Wording.virtualMicGuide(l10n: s.l10n))
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            loginSwitch(s)
            Text(s.l10n.string("agent.controlled_remotely")).font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Summary, Advanced, Footer

    private var summary: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Text(model.snapshot.qualityLine)
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func advanced(_ s: PanelSnapshot) -> some View {
        DisclosureGroup(s.l10n.string("advanced.title"), isExpanded: $advancedOpen) {
            VStack(alignment: .leading, spacing: 10) {
                if s.role == .controller {
                    LabeledContent(s.l10n.string("advanced.buffer")) {
                        Picker(s.l10n.string("advanced.buffer"),
                               selection: Binding(get: { s.bufferPreset }, set: model.setBufferPreset)) {
                            ForEach(BufferPreset.allCases, id: \.self) {
                                Text(Wording.bufferName($0, l10n: s.l10n)).tag($0)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu).fixedSize()
                    }
                    switchRow(s.l10n.string("advanced.sample_rate_sync"),
                              isOn: Binding(get: { s.sampleRateSync }, set: model.setSampleRateSync))
                    Button(s.l10n.string("advanced.sync_now")) { model.syncNow() }
                        .controlSize(.small).disabled(!s.connected)
                }
                LabeledContent(s.l10n.string("advanced.role")) {
                    Picker(s.l10n.string("advanced.role"), selection: Binding(get: { s.roleOverride }, set: model.setRole)) {
                        Text(s.l10n.string("role.auto")).tag(NodeRole?.none)
                        Text(s.l10n.string("role.controller")).tag(NodeRole?.some(.controller))
                        Text(s.l10n.string("role.agent")).tag(NodeRole?.some(.agent))
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                }
                LabeledContent(s.l10n.string("advanced.language")) {
                    Picker(s.l10n.string("advanced.language"),
                           selection: Binding(get: { s.languageOverride }, set: model.setLanguage)) {
                        Text(s.l10n.string("advanced.language_system")).tag(String?.none)
                        ForEach(AppLanguage.supported) { language in
                            Text(language.nativeName).tag(String?.some(language.code))
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                }
                row(s.l10n.string("advanced.bridge_label"), s.bridgeSummary ?? s.l10n.string("advanced.bridge_none"))
                HStack(spacing: 6) {
                    Text(s.l10n.string("advanced.manual_ip")).foregroundStyle(.secondary)
                    Spacer()
                    TextField(s.l10n.string("advanced.manual_ip_placeholder"), text: $manualHostDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 155)
                        .onSubmit { model.setManualPeerHost(manualHostDraft) }
                    Button(s.l10n.string("advanced.manual_ip_apply")) {
                        model.setManualPeerHost(manualHostDraft)
                    }
                    .controlSize(.small)
                }
                .font(.callout)
                if s.role == .controller { loginSwitch(s) }
                HStack(spacing: 8) {
                    Button(s.l10n.string("advanced.reconnect")) { model.reconnect() }.controlSize(.small)
                    Button(s.l10n.string("setup.open_button")) { model.openSetupGuide() }.controlSize(.small)
                }
            }
            .font(.callout)
            .padding(.top, 6)
        }
    }

    private func footer(_ s: PanelSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = s.lastError {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button(role: .destructive) { model.quit() } label: {
                Text(s.l10n.string("footer.quit")).frame(maxWidth: .infinity)
            }
            .keyboardShortcut("q")
        }
    }

    // MARK: Components

    private func card<Content: View>(_ title: String, isOn: Binding<Bool>, dimmed: Bool,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Toggle(title, isOn: isOn).toggleStyle(.switch).labelsHidden()
            }
            VStack(alignment: .leading, spacing: 10, content: content)
                .disabled(!isOn.wrappedValue).opacity(isOn.wrappedValue ? 1 : 0.45)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .opacity(dimmed ? 0.7 : 1)
    }

    private func devicePicker(_ title: String, devices: [DeviceChoice], selected: String?, allowsDefault: Bool = false,
                              emptyText: String? = nil, l10n: L10n, onSelect: @escaping (String?) -> Void) -> some View {
        LabeledContent(title) {
            if devices.isEmpty && !allowsDefault {
                Text(emptyText ?? l10n.string("card.no_devices")).foregroundStyle(.secondary)
            } else {
                Picker(title, selection: Binding(get: { selected ?? "" }, set: { onSelect($0.isEmpty ? nil : $0) })) {
                    if allowsDefault { Text(l10n.string("card.system_default_device")).tag("") }
                    if let selected, !devices.contains(where: { $0.uid == selected }) {
                        Text(l10n.string("card.disconnected_device")).tag(selected)
                    }
                    ForEach(devices) { Text($0.name).tag($0.uid) }
                }
                .labelsHidden().pickerStyle(.menu).frame(maxWidth: 190)
            }
        }
        .font(.callout)
    }

    private func switchRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: isOn).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
        .font(.callout)
    }

    private func loginSwitch(_ s: PanelSnapshot) -> some View {
        switchRow(s.l10n.string("advanced.launch_at_login"),
                  isOn: Binding(get: { s.launchAtLogin }, set: model.setLaunchAtLogin))
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text).font(.caption.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).lineLimit(1).truncationMode(.middle)
        }.font(.callout)
    }
}
