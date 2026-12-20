import AppKit
import SwiftUI
import NDBusCore

/// First-run (and re-openable) 4-step Setup Guide window localized in all 10 languages.
struct SetupGuideView: View {
    let model: AppModel
    let onDone: () -> Void

    var body: some View {
        let s = model.snapshot
        let l10n = s.l10n
        VStack(alignment: .leading, spacing: 14) {
            header(l10n)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    roleStep(s, l10n: l10n)
                    bridgeStep(s, l10n: l10n)
                    permissionsStep(s, l10n: l10n)
                    virtualMicStep(s, l10n: l10n)
                }
                .padding(.vertical, 2)
            }
            Divider()
            footer(s, l10n: l10n)
        }
        .padding(20)
        .frame(width: 520, height: 660)
    }

    // MARK: Header

    private func header(_ l10n: L10n) -> some View {
        HStack(spacing: 12) {
            if let icon = AppIcon.loadMasterImage() {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 44, height: 44)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 11)
                        .fill(LinearGradient(
                            colors: [Color(red: 0.10, green: 0.16, blue: 0.40), Color(red: 0.30, green: 0.45, blue: 0.98)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .frame(width: 42, height: 42)
                    Image(systemName: "waveform")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(l10n.string("setup.window_title")).font(.title3.weight(.semibold))
                Text(l10n.string("setup.subtitle"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    // MARK: Step 1 — Role

    private func roleStep(_ s: PanelSnapshot, l10n: L10n) -> some View {
        stepCard(l10n.string("setup.step1_title")) {
            HStack(spacing: 10) {
                roleOption(
                    role: .controller,
                    selected: s.role == .controller,
                    symbol: "speaker.wave.2.fill",
                    title: l10n.string("role.controller"),
                    detail: l10n.string("setup.role_controller_desc")
                )
                roleOption(
                    role: .agent,
                    selected: s.role == .agent,
                    symbol: "macmini.fill",
                    title: l10n.string("role.agent"),
                    detail: l10n.string("setup.role_agent_desc")
                )
            }
        }
    }

    private func roleOption(role: NodeRole, selected: Bool, symbol: String, title: String, detail: String) -> some View {
        Button {
            model.setRole(role)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: symbol)
                        .font(.title3)
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .background(selected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.03),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: Step 2 — Thunderbolt Bridge

    private func bridgeStep(_ s: PanelSnapshot, l10n: L10n) -> some View {
        stepCard(l10n.string("setup.step2_title")) {
            if let summary = s.bridgeSummary {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(l10n.format("setup.bridge_ready", summary))
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "cable.connector")
                            .font(.callout)
                            .frame(width: 16, height: 16)
                            .foregroundStyle(.orange)
                        Text(l10n.string("setup.bridge_waiting"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button(l10n.string("setup.open_network_settings")) {
                        openSystemSettings(.network)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: Step 3 — Permissions

    private func permissionsStep(_ s: PanelSnapshot, l10n: L10n) -> some View {
        stepCard(l10n.string("setup.step3_title")) {
            Text(l10n.string(s.role == .controller ? "setup.perm_controller_desc" : "setup.perm_agent_desc"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(l10n.string("setup.open_local_network")) {
                    openSystemSettings(.privacyLocalNetwork)
                }
                .controlSize(.small)
                if s.role == .controller {
                    Button(l10n.string("setup.open_microphone")) {
                        openSystemSettings(.privacyMicrophone)
                    }
                    .controlSize(.small)
                } else {
                    Button(l10n.string("setup.open_audio_recording")) {
                        openSystemSettings(.privacyAudioCapture)
                    }
                    .controlSize(.small)
                }
                Spacer()
            }
        }
    }

    // MARK: Step 4 — Virtual Microphone

    private func virtualMicStep(_ s: PanelSnapshot, l10n: L10n) -> some View {
        stepCard(l10n.string("setup.step4_title")) {
            if s.role == .controller {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(l10n.string("setup.vmic_not_needed"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if s.virtualMic == .ndbusMic || s.virtualMic == .blackHole {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(Wording.virtualMic(s.virtualMic, streaming: s.virtualMicStreaming, l10n: l10n))
                            .font(.callout.weight(.medium))
                    }
                    Text(l10n.string("setup.vmic_ready_desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(l10n.string("setup.open_sound_settings")) {
                        openSystemSettings(.soundInput)
                    }
                    .controlSize(.small)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(l10n.string("setup.vmic_install_desc"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button {
                            model.installVirtualMicDriver()
                        } label: {
                            HStack(spacing: 6) {
                                if s.isInstallingDriver {
                                    ProgressView().controlSize(.small)
                                    Text(l10n.string("setup.vmic_installing"))
                                } else {
                                    Image(systemName: "mic.badge.plus")
                                    Text(l10n.string("setup.vmic_install_button"))
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(s.isInstallingDriver)
                        Spacer()
                    }
                    if let message = s.driverInstallMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(s.driverInstallFailed ? Color.red : Color.green)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(l10n.string("setup.vmic_blackhole_note"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: Footer

    private func footer(_ s: PanelSnapshot, l10n: L10n) -> some View {
        HStack(spacing: 12) {
            Toggle(l10n.string("advanced.launch_at_login"),
                   isOn: Binding(get: { s.launchAtLogin }, set: model.setLaunchAtLogin))
                .toggleStyle(.checkbox)
                .font(.callout)
            Picker(l10n.string("advanced.language"),
                   selection: Binding(get: { s.languageOverride }, set: model.setLanguage)) {
                Text(l10n.string("advanced.language_system")).tag(String?.none)
                ForEach(AppLanguage.supported) { language in
                    Text(language.nativeName).tag(String?.some(language.code))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            Spacer()
            Button(l10n.string("setup.done_button")) {
                model.markSetupCompleted(true)
                onDone()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func stepCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Manages a single centered Setup Guide window for an `LSUIElement` accessory menu bar app.
@MainActor
final class SetupWindowController: NSObject, NSWindowDelegate {
    static let shared = SetupWindowController()
    private var window: NSWindow?

    func show(model: AppModel) {
        if let window {
            window.title = model.snapshot.l10n.string("setup.window_title")
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let view = SetupGuideView(model: model) { [weak self] in
            self?.window?.close()
        }
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = model.snapshot.l10n.string("setup.window_title")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}
