import AppKit
import SwiftUI
import NDBusCore

/// First-run (and re-openable) 4-step Setup Guide window in the unified NDBus Obsidian Velvet Black Glass aesthetic.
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
            .scrollIndicators(.hidden)
            ObsidianDivider()
            footer(s, l10n: l10n)
        }
        .padding(22)
        .frame(width: 548, height: 736)
        .background(
            ZStack(alignment: .top) {
                LinearGradient(
                    colors: [ObsidianPalette.shellTop, ObsidianPalette.shellMid, ObsidianPalette.shellBottom],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                CrystalWaveformWatermark(opacityScale: 0.75)
                    .frame(height: 92)
                    .padding(.top, 8)
            }
        )
        .preferredColorScheme(.dark)
        .onAppear {
            model.refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissions()
        }
    }

    // MARK: Header

    private func header(_ l10n: L10n) -> some View {
        HStack(spacing: 14) {
            if let icon = AppIcon.loadMasterImage() {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 46, height: 46)
                    .shadow(color: .black.opacity(0.60), radius: 8, y: 3)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(ObsidianPalette.controlFill)
                        .frame(width: 44, height: 44)
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                        )
                    Image(systemName: "waveform")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(ObsidianPalette.textPrimary)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(l10n.string("setup.window_title"))
                    .font(.system(size: 16.5, weight: .semibold))
                    .foregroundStyle(ObsidianPalette.textPrimary)
                Text(l10n.string("setup.subtitle"))
                    .font(.system(size: 12))
                    .foregroundStyle(ObsidianPalette.textSecondary)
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
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Image(systemName: symbol)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(selected ? ObsidianPalette.textPrimary : ObsidianPalette.textMuted)
                    Spacer()
                    if selected {
                        OpticalStatusDot(color: ObsidianPalette.mintPlatinum, size: 6.5, haloSize: 13, active: true)
                    } else {
                        Circle()
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                            .frame(width: 11, height: 11)
                    }
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(selected ? ObsidianPalette.textPrimary : ObsidianPalette.textSecondary)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(ObsidianPalette.textSecondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(11)
            .frame(maxWidth: .infinity, minHeight: 98, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(selected ? Color(red: 0.105, green: 0.118, blue: 0.152) : ObsidianPalette.troughFill.opacity(0.75))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: selected
                                ? [Color.white.opacity(0.32), ObsidianPalette.mintPlatinum.opacity(0.32)]
                                : [Color.white.opacity(0.10), Color.white.opacity(0.04)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: selected ? 1.1 : 0.75
                    )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: Step 2 — Thunderbolt Bridge

    private func bridgeStep(_ s: PanelSnapshot, l10n: L10n) -> some View {
        stepCard(l10n.string("setup.step2_title")) {
            if let summary = s.bridgeSummary {
                HStack(spacing: 8) {
                    OpticalStatusDot(color: ObsidianPalette.mintPlatinum, size: 6.5, haloSize: 13, active: true)
                    Text(l10n.format("setup.bridge_ready", summary))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ObsidianPalette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "cable.connector")
                            .font(.system(size: 12))
                            .frame(width: 16, height: 16)
                            .foregroundStyle(ObsidianPalette.warmAmber)
                        Text(l10n.string("setup.bridge_waiting"))
                            .font(.system(size: 12))
                            .foregroundStyle(ObsidianPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button(l10n.string("setup.open_network_settings")) {
                        openSystemSettings(.network)
                    }
                    .buttonStyle(ObsidianButtonStyle(variant: .compact))
                }
            }
        }
    }

    // MARK: Step 3 — Live macOS Permissions

    private func permissionsStep(_ s: PanelSnapshot, l10n: L10n) -> some View {
        let secondaryStatus = s.role == .controller ? s.permissions.microphone : s.permissions.systemAudioCapture
        let showTapNote = s.role == .agent && secondaryStatus == .needsVerification

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(l10n.string("setup.step3_title"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ObsidianPalette.textPrimary)
                Spacer()
                Button {
                    model.refreshPermissions()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(l10n.string("setup.perm_recheck"))
                    }
                }
                .buttonStyle(ObsidianButtonStyle(variant: .compact))
            }

            VStack(spacing: 7) {
                permissionRow(
                    title: l10n.string("setup.open_local_network"),
                    status: s.permissions.localNetwork,
                    l10n: l10n,
                    onRequest: { model.requestLocalNetworkPermission() },
                    onOpenSettings: { openSystemSettings(.privacyLocalNetwork) }
                )

                if s.role == .controller {
                    permissionRow(
                        title: l10n.string("setup.open_microphone"),
                        status: s.permissions.microphone,
                        l10n: l10n,
                        onRequest: { model.requestMicrophonePermission() },
                        onOpenSettings: { openSystemSettings(.privacyMicrophone) }
                    )
                } else {
                    permissionRow(
                        title: l10n.string("setup.open_audio_recording"),
                        status: s.permissions.systemAudioCapture,
                        l10n: l10n,
                        onRequest: { model.requestSystemAudioCapturePermission() },
                        onOpenSettings: { openSystemSettings(.privacyAudioCapture) }
                    )
                }
            }

            if showTapNote {
                Text(l10n.string("setup.perm_tap_verify_note"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(ObsidianPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ObsidianCardSurface(cornerRadius: 14))
    }

    private func permissionRow(
        title: String,
        status: PermissionStatus,
        l10n: L10n,
        onRequest: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        let dotColor: Color = {
            switch status {
            case .granted: ObsidianPalette.mintPlatinum
            case .denied: ObsidianPalette.roseClip
            case .notDetermined: ObsidianPalette.warmAmber
            case .needsVerification: ObsidianPalette.iceSapphire
            case .checking: ObsidianPalette.titaniumSlate
            }
        }()
        let pillTextColor: Color = {
            switch status {
            case .granted: ObsidianPalette.mintPlatinum
            case .denied: ObsidianPalette.roseClip
            case .notDetermined: ObsidianPalette.warmAmber
            case .needsVerification: ObsidianPalette.iceSapphire
            case .checking: ObsidianPalette.textSecondary
            }
        }()

        return HStack(spacing: 8) {
            OpticalStatusDot(color: dotColor, size: 6, haloSize: 12, active: status != .checking)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ObsidianPalette.textPrimary)
                .lineLimit(1)

            Text(Wording.permissionStatus(status, l10n: l10n))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(pillTextColor)
                .padding(.horizontal, 7.5)
                .padding(.vertical, 2.5)
                .background(Color(red: 0.082, green: 0.094, blue: 0.122), in: Capsule())
                .overlay(Capsule().strokeBorder(dotColor.opacity(0.28), lineWidth: 0.7))
                .lineLimit(1)
                .fixedSize()

            Spacer(minLength: 4)

            switch status {
            case .granted:
                EmptyView()
            case .checking:
                ProgressView()
                    .controlSize(.mini)
            case .notDetermined:
                Button(l10n.string("setup.perm_allow_button"), action: onRequest)
                    .buttonStyle(ObsidianButtonStyle(variant: .compactProminent))
                Button(l10n.string("setup.perm_open_settings"), action: onOpenSettings)
                    .buttonStyle(ObsidianButtonStyle(variant: .compact))
            case .denied, .needsVerification:
                Button(l10n.string("setup.perm_open_settings"), action: onOpenSettings)
                    .buttonStyle(ObsidianButtonStyle(variant: .compact))
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8.5)
        .background(ObsidianPalette.troughFill.opacity(0.78), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.7)
        )
    }

    // MARK: Step 4 — Virtual Microphone

    private func virtualMicStep(_ s: PanelSnapshot, l10n: L10n) -> some View {
        stepCard(l10n.string("setup.step4_title")) {
            if s.role == .controller {
                HStack(alignment: .top, spacing: 8) {
                    OpticalStatusDot(color: ObsidianPalette.mintPlatinum, size: 6.5, haloSize: 13, active: true)
                        .padding(.top, 1)
                    Text(l10n.string("setup.vmic_not_needed"))
                        .font(.system(size: 12))
                        .foregroundStyle(ObsidianPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if s.virtualMic == .ndbusMic || s.virtualMic == .blackHole {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        OpticalStatusDot(color: ObsidianPalette.mintPlatinum, size: 6.5, haloSize: 13, active: true)
                        Text(Wording.virtualMic(s.virtualMic, streaming: s.virtualMicStreaming, l10n: l10n))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ObsidianPalette.textPrimary)
                    }
                    Text(l10n.string("setup.vmic_ready_desc"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(ObsidianPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(l10n.string("setup.open_sound_settings")) {
                            openSystemSettings(.soundInput)
                        }
                        .buttonStyle(ObsidianButtonStyle(variant: .compact))

                        if s.virtualMic == .blackHole && s.canInstallEmbeddedDriver {
                            Button {
                                model.installVirtualMicDriver()
                            } label: {
                                HStack(spacing: 5) {
                                    if s.isInstallingDriver {
                                        ProgressView().controlSize(.mini)
                                        Text(l10n.string("setup.vmic_installing"))
                                    } else {
                                        Image(systemName: "mic.badge.plus")
                                        Text(l10n.string("setup.vmic_install_button"))
                                    }
                                }
                            }
                            .buttonStyle(ObsidianButtonStyle(variant: .compactProminent))
                            .disabled(s.isInstallingDriver)
                        }
                        Spacer()
                    }
                    if let message = s.driverInstallMessage {
                        Text(message)
                            .font(.system(size: 11.5))
                            .foregroundStyle(s.driverInstallFailed ? ObsidianPalette.roseClip : ObsidianPalette.mintPlatinum)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    Text(l10n.string("setup.vmic_install_desc"))
                        .font(.system(size: 12))
                        .foregroundStyle(ObsidianPalette.textSecondary)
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
                        .buttonStyle(ObsidianButtonStyle(variant: .prominent))
                        .disabled(s.isInstallingDriver)
                        Spacer()
                    }
                    if let message = s.driverInstallMessage {
                        Text(message)
                            .font(.system(size: 11.5))
                            .foregroundStyle(s.driverInstallFailed ? ObsidianPalette.roseClip : ObsidianPalette.mintPlatinum)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(l10n.string("setup.vmic_blackhole_note"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(ObsidianPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: Footer

    private func footer(_ s: PanelSnapshot, l10n: L10n) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Toggle(l10n.string("advanced.launch_at_login"),
                       isOn: Binding(get: { s.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    .toggleStyle(ObsidianToggleStyle(size: .small))
                    .labelsHidden()
                Text(l10n.string("advanced.launch_at_login"))
                    .font(.system(size: 12))
                    .foregroundStyle(ObsidianPalette.textSecondary)
            }

            ObsidianMenuPicker(
                selection: s.languageOverride,
                options: [ObsidianMenuOption(value: String?.none, label: l10n.string("advanced.language_system"))]
                    + AppLanguage.supported.map { ObsidianMenuOption(value: String?.some($0.code), label: $0.nativeName) },
                maxWidth: 148,
                onSelect: { model.setLanguage($0) }
            )

            Spacer()

            Button(l10n.string("setup.done_button")) {
                model.markSetupCompleted(true)
                onDone()
            }
            .buttonStyle(ObsidianButtonStyle(variant: .prominent))
            .keyboardShortcut(.defaultAction)
        }
    }

    private func stepCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(ObsidianPalette.textPrimary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ObsidianCardSurface(cornerRadius: 14))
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
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.03, green: 0.035, blue: 0.048, alpha: 1)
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
