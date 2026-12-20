import AppKit
import SwiftUI
import NDBusCore

/// Offscreen UI preview renderer for documentation screenshots and visual checks (`--preview <scene> --out <png> [--lang <code>]`).
enum PreviewScene: String, CaseIterable {
    case controllerOn = "controller-on"
    case controllerOffSettings = "controller-off-settings"
    case agent = "agent"
    case controllerOnDark = "controller-on-dark"
    case setupMain = "setup-main"
    case setupRemote = "setup-remote"

    init?(cliName: String) {
        switch cliName {
        case "controller-on", "studio-on": self = .controllerOn
        case "controller-off-settings", "studio-off-settings": self = .controllerOffSettings
        case "agent", "mini": self = .agent
        case "controller-on-dark", "studio-on-dark": self = .controllerOnDark
        case "setup-main": self = .setupMain
        case "setup-remote": self = .setupRemote
        default: return nil
        }
    }

    func snapshot(languageOverride: String? = "en") -> PanelSnapshot {
        let l10n = L10n(languageOverride: languageOverride)
        var s = PanelSnapshot()
        s.languageOverride = languageOverride
        s.l10n = l10n
        s.bridgeSummary = "bridge0 · 169.254.42.10"
        s.outputDevices = [
            DeviceChoice(uid: "usb-dac", name: "USB Hi-Fi DAC"),
            DeviceChoice(uid: "speakers", name: "Mac Speakers"),
        ]
        s.selectedOutputUID = "usb-dac"
        s.inputDevices = [
            DeviceChoice(uid: "studio-mic", name: "USB Condenser Mic"),
            DeviceChoice(uid: "builtin-mic", name: "Built-in Microphone"),
        ]
        s.selectedInputUID = "studio-mic"
        s.captureDevices = [
            DeviceChoice(uid: "remote-default", name: "Remote Mac Speakers"),
            DeviceChoice(uid: "remote-hdmi", name: "HDMI Output"),
        ]
        s.selectedCaptureUID = "remote-default"
        s.virtualMic = .ndbusMic
        s.virtualMicStreaming = true

        switch self {
        case .controllerOn, .controllerOnDark:
            s.role = .controller
            s.peerName = "Mac mini"
            s.micRoute = true
            s.qualityLine = Wording.quality(masterEnabled: true, format: PCMFormat(sampleRate: 96_000, channels: 2),
                                            rtt: 0.4, underruns: 0, passthrough: true, l10n: l10n)
        case .controllerOffSettings:
            s.role = .controller
            s.masterEnabled = false
            s.volume = 0.8
            s.qualityLine = Wording.quality(masterEnabled: false, format: nil, rtt: nil, underruns: 0, passthrough: false, l10n: l10n)
        case .agent:
            s.role = .agent
            s.peerName = "MacBook Pro"
            s.qualityLine = Wording.quality(masterEnabled: true, format: PCMFormat(sampleRate: 96_000, channels: 2),
                                            rtt: 0.4, underruns: nil, passthrough: false, l10n: l10n)
        case .setupMain:
            s.role = .controller
            s.connected = false
            s.bridgeSummary = "bridge0 · 169.254.42.10"
            s.virtualMic = .missing
            s.virtualMicStreaming = false
        case .setupRemote:
            s.role = .agent
            s.connected = false
            s.bridgeSummary = nil
            s.virtualMic = .missing
            s.virtualMicStreaming = false
            s.canInstallEmbeddedDriver = true
        }
        return s
    }

    var dark: Bool { self == .controllerOnDark }
    var advancedOpen: Bool { self == .controllerOffSettings }
}

private struct PreviewCanvas: View {
    let scene: PreviewScene
    let languageOverride: String?

    var body: some View {
        let snap = scene.snapshot(languageOverride: languageOverride)
        let model = AppModel.preview(snap)
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "applelogo")
                Text(NDBusAppInfo.name).fontWeight(.semibold)
                Spacer()
                MenuBarLabel(status: snap.menuBar)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 5))
                Image(systemName: "wifi")
                Text("9:41")
            }
            .font(.system(size: 13))
            .padding(.horizontal, 14).frame(height: 28)
            .background(.black.opacity(0.35))
            .foregroundStyle(.white)

            HStack {
                Spacer()
                PanelView(model: model, advancedOpen: scene.advancedOpen, optionsOpen: scene == .controllerOn)
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
                    .shadow(radius: 12, y: 4)
                    .padding(.trailing, 52).padding(.top, 8)
            }
            Spacer(minLength: 24)
        }
        .frame(width: 560)
        .environment(\.controlActiveState, .key)
        .background(LinearGradient(colors: [Color(red: 0.14, green: 0.20, blue: 0.42), Color(red: 0.36, green: 0.24, blue: 0.52)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

@MainActor
enum PreviewRenderer {
    static func render(_ scene: PreviewScene, languageOverride: String? = "en", to url: URL) throws {
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.accessory)
        let host: NSView
        if scene == .setupMain || scene == .setupRemote {
            let model = AppModel.preview(scene.snapshot(languageOverride: languageOverride))
            let view = SetupGuideView(model: model, onDone: {})
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.controlActiveState, .key)
            host = NSHostingView(rootView: view)
        } else {
            host = NSHostingView(rootView: PreviewCanvas(scene: scene, languageOverride: languageOverride))
        }
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scene.dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderBack(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        window.setContentSize(host.frame.size)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        let scale = 2
        let size = host.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw NDBusError("bitmap allocation failed")
        }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw NDBusError("png encode failed") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url, options: .atomic)
        window.close()
    }
}
