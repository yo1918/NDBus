import AppKit
import SwiftUI
import NDBusCore

/// Menu bar app entry point (runs as an accessory app with no Dock icon).
struct NDBusMenuBarApp: App {
    @State private var model: AppModel

    init() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let model = AppModel.live()
        model.onOpenSetupGuide = { [weak model] in
            guard let model else { return }
            SetupWindowController.shared.show(model: model)
        }
        model.start()
        _model = State(initialValue: model)
        DispatchQueue.main.async {
            MiniHUDWindowController.shared.attach(model: model)
            if model.shouldAutoShowSetupGuide {
                SetupWindowController.shared.show(model: model)
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            MenuBarLabel(status: model.snapshot.menuBar)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Optional CLI utility modes (no flags launches the menu bar app):
///   --preview <scene> --out <png> [--lang <code>]   Render offscreen UI preview PNG
///   --write-iconset <dir>                           Generate .iconset PNGs for iconutil
///   --write-dmg-bg <dir>                            Generate Retina DMG installer background PNGs
///   --print-devices                                 Print local CoreAudio devices
@MainActor
func runCommandLine(_ args: [String]) -> Bool {
    func value(after flag: String) -> String? {
        args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }
    do {
        if let name = value(after: "--preview") {
            guard let scene = PreviewScene(cliName: name), let out = value(after: "--out") else {
                FileHandle.standardError.write(Data("usage: --preview <\(PreviewScene.allCases.map(\.rawValue).joined(separator: "|"))> --out <png> [--lang <code>]\n".utf8))
                exit(2)
            }
            let lang = value(after: "--lang") ?? "en"
            try PreviewRenderer.render(scene, languageOverride: lang == "system" ? nil : lang, to: URL(fileURLWithPath: out))
            print("wrote \(out)")
            return true
        }
        if let dir = value(after: "--write-iconset") {
            _ = NSApplication.shared
            try AppIcon.writeIconset(to: URL(fileURLWithPath: dir))
            print("wrote \(dir)")
            return true
        }
        if let dir = value(after: "--write-dmg-bg") {
            _ = NSApplication.shared
            try DMGBackground.write(to: URL(fileURLWithPath: dir))
            print("wrote \(dir)")
            return true
        }
        if args.contains("--print-devices") {
            for d in try AudioDeviceManager.devices() {
                print("\(d.name)\tin=\(d.inputChannels) out=\(d.outputChannels)\t\(d.nominalSampleRate) Hz\tdefaultOut=\(d.isDefaultOutput)")
            }
            return true
        }
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }
    return false
}

if !runCommandLine(Array(CommandLine.arguments.dropFirst())) {
    NDBusMenuBarApp.main()
}
