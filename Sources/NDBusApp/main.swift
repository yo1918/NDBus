import AppKit
import NDBusCore

/// Native AppKit application delegate for NDBus (runs as an accessory menu bar app with no Dock icon).
@MainActor
final class NDBusAppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installStandardMainMenu()

        let model = AppModel.live()
        model.onOpenSetupGuide = { [weak model] in
            guard let model else { return }
            MenuBarPanelController.shared.close()
            SetupWindowController.shared.show(model: model)
        }
        model.onOpenAbout = { [weak model] in
            guard let model else { return }
            MenuBarPanelController.shared.close()
            AboutWindowController.shared.show(l10n: model.snapshot.l10n)
        }
        self.model = model
        model.start()

        MenuBarPanelController.shared.attach(model: model)
        MiniHUDWindowController.shared.attach(model: model)
        if model.shouldAutoShowSetupGuide {
            SetupWindowController.shared.show(model: model)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MenuBarPanelController.shared.detach()
        MiniHUDWindowController.shared.detach()
        model?.engine?.stop()
    }

    /// Installs standard App (`Cmd+Q`) and Edit (`Cmd+X/C/V/A`) menus so text fields (e.g. manual peer IP)
    /// support copy/paste and `Cmd+Q` quits cleanly in an accessory app without SwiftUI `MenuBarExtra`.
    private func installStandardMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: NDBusAppInfo.name)
        let aboutItem = NSMenuItem(
            title: "About \(NDBusAppInfo.name)",
            action: #selector(openAboutWindow),
            keyEquivalent: ""
        )
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit \(NDBusAppInfo.name)",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openAboutWindow() {
        if let model {
            model.openAbout()
        } else {
            AboutWindowController.shared.show(l10n: L10n())
        }
    }
}

/// Optional CLI utility modes (no flags launches the menu bar app):
///   --preview <scene> --out <png> [--lang <code>]   Render offscreen UI preview PNG
///   --write-iconset <dir>                           Generate .iconset PNGs for iconutil
///   --write-dmg-bg <dir>                            Generate Retina DMG installer background PNGs
///   --render-launch-kit <dir> [--lang <en|ko|both>] Render Studio PNGs & seamless loop GIFs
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
        if let dir = value(after: "--render-launch-kit") {
            let lang = value(after: "--lang") ?? "both"
            try LaunchKitRenderer.renderAll(to: URL(fileURLWithPath: dir), lang: lang)
            print("rendered launch kit to \(dir)")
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
    let app = NSApplication.shared
    let delegate = NDBusAppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
}
