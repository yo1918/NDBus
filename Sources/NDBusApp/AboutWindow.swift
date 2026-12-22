import AppKit
import SwiftUI

/// Minimal Obsidian Velvet Black Glass About view displaying current version and GitHub link (plus optional support slot when configured).
struct AboutView: View {
    let l10n: L10n
    var version: String = NDBusAppInfo.shortVersion
    var donationURL: URL? = NDBusAppInfo.donationURL
    var onOpenGitHub: () -> Void = { NSWorkspace.shared.open(NDBusAppInfo.githubURL) }
    var onOpenDonation: (URL) -> Void = { NSWorkspace.shared.open($0) }

    static func contentSize(hasDonationURL: Bool) -> CGSize {
        CGSize(width: 310, height: hasDonationURL ? 304 : 248)
    }

    var body: some View {
        let size = Self.contentSize(hasDonationURL: donationURL != nil)
        VStack(spacing: 14) {
            Spacer(minLength: 4)

            if let icon = AppIcon.loadMasterImage() {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 56, height: 56)
                    .shadow(color: .black.opacity(0.65), radius: 10, y: 4)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(ObsidianPalette.controlFill)
                        .frame(width: 56, height: 56)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.9)
                        )
                    Image(systemName: "waveform")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(ObsidianPalette.textPrimary)
                }
            }

            VStack(spacing: 4) {
                Text(NDBusAppInfo.name)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .tracking(0.3)
                    .foregroundStyle(ObsidianPalette.textPrimary)

                Text(l10n.format("about.version_format", version))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(ObsidianPalette.textSecondary)

                Text("MIT License")
                    .font(.system(size: 10.5, weight: .medium))
                    .tracking(0.25)
                    .foregroundStyle(ObsidianPalette.textMuted)
                    .padding(.top, 2)
            }

            Spacer(minLength: 2)

            Button(action: onOpenGitHub) {
                VStack(spacing: 2) {
                    HStack(spacing: 5) {
                        Text(l10n.string("about.open_github"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ObsidianPalette.textPrimary)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(ObsidianPalette.mintPlatinum)
                    }
                    Text(NDBusAppInfo.githubDisplayPath)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(ObsidianPalette.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3)
            }
            .buttonStyle(ObsidianButtonStyle(variant: .standard, fullWidth: true))
            .background(ObsidianCardSurface(cornerRadius: 9))

            if let donationURL {
                VStack(spacing: 5) {
                    Button {
                        onOpenDonation(donationURL)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "heart")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(ObsidianPalette.textSecondary)
                            Text(l10n.string("about.support_button"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(ObsidianPalette.textPrimary.opacity(0.90))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(ObsidianPalette.textMuted)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(ObsidianButtonStyle(variant: .compact, fullWidth: true))

                    Text(l10n.string("about.support_note"))
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(ObsidianPalette.textMuted)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .padding(.bottom, 20)
        .frame(width: size.width, height: size.height)
        .background(
            ZStack(alignment: .top) {
                LinearGradient(
                    colors: [ObsidianPalette.shellTop, ObsidianPalette.shellMid, ObsidianPalette.shellBottom],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                CrystalWaveformWatermark(opacityScale: 0.72)
                    .frame(height: 110)
                    .padding(.top, 10)
            }
        )
        .preferredColorScheme(.dark)
    }
}

/// Manages a single centered About window for the menu bar accessory app.
@MainActor
final class AboutWindowController: NSObject, NSWindowDelegate {
    static let shared = AboutWindowController()
    private var window: NSWindow?
    private var hostingController: NSHostingController<AboutView>?

    func show(l10n: L10n) {
        let size = AboutView.contentSize(hasDonationURL: NDBusAppInfo.donationURL != nil)
        if let window {
            window.title = l10n.string("about.window_title")
            hostingController?.rootView = AboutView(l10n: l10n)
            window.setContentSize(size)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: AboutView(l10n: l10n))
        let window = NSWindow(contentViewController: hosting)
        window.title = l10n.string("about.window_title")
        window.styleMask = [.titled, .closable]
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.03, green: 0.035, blue: 0.048, alpha: 1)
        window.setContentSize(size)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        self.hostingController = hosting
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        hostingController = nil
    }
}
