import AppKit
import Foundation

/// Outcome of attempting to install the embedded `NDBusMic.driver` HAL plug-in.
enum DriverInstallOutcome: Equatable, Sendable {
    case installed
    case cancelled
    case missingBundle
    case invalidSignature
    case failed(String)
}

/// Runs a subprocess and returns its exit status alongside combined stdout/stderr text.
typealias CommandOutputRunner = @Sendable (_ executable: String, _ arguments: [String]) -> (status: Int32, output: String)

extension SystemCommand {
    static let runWithOutput: CommandOutputRunner = { executable, arguments in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// Installs the embedded `NDBusMic.driver` HAL plug-in via macOS's standard administrator prompt.
struct DriverInstaller: Sendable {
    private let runCommand: CommandOutputRunner
    private let driverURLProvider: @Sendable () -> URL?
    private let scriptURLProvider: @Sendable () -> URL?

    init(
        runCommand: @escaping CommandOutputRunner = SystemCommand.runWithOutput,
        driverURLProvider: @escaping @Sendable () -> URL? = { DriverInstaller.locateEmbeddedDriver() },
        scriptURLProvider: @escaping @Sendable () -> URL? = { DriverInstaller.locateInstallScript() }
    ) {
        self.runCommand = runCommand
        self.driverURLProvider = driverURLProvider
        self.scriptURLProvider = scriptURLProvider
    }

    var canInstall: Bool {
        driverURLProvider() != nil && scriptURLProvider() != nil
    }

    /// Searches `Contents/Library/NDBus`, `Contents/Resources`, and the parent folder next to `.app`.
    static func locateEmbeddedDriver(in bundle: Bundle = .main) -> URL? {
        let fm = FileManager.default
        let candidates: [URL?] = [
            bundle.bundleURL.appendingPathComponent("Contents/Library/NDBus/NDBusMic.driver"),
            bundle.resourceURL?.appendingPathComponent("NDBusMic.driver"),
            bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("NDBusMic.driver"),
        ]
        return candidates.compactMap { $0 }.first { fm.fileExists(atPath: $0.path) }
    }

    /// Searches matching executable `install-driver.sh` in the same three locations.
    static func locateInstallScript(in bundle: Bundle = .main) -> URL? {
        let fm = FileManager.default
        let candidates: [URL?] = [
            bundle.bundleURL.appendingPathComponent("Contents/Library/NDBus/install-driver.sh"),
            bundle.resourceURL?.appendingPathComponent("install-driver.sh"),
            bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("install-driver.sh"),
        ]
        return candidates.compactMap { $0 }.first { fm.isExecutableFile(atPath: $0.path) }
    }

    /// POSIX single-quote escaping (`'` → `'\''`).
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Escapes a string literal for inclusion inside double quotes in AppleScript.
    static func appleScriptString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    static func privilegedInstallAppleScript(driverPath: String, scriptPath: String, languageCode: String) -> String {
        let shellCommand = "NDBUS_LANG=\(shellQuote(languageCode)) NDBUS_DRIVER_BUNDLE=\(shellQuote(driverPath)) \(shellQuote(scriptPath)) install"
        return "do shell script \(appleScriptString(shellCommand)) with administrator privileges"
    }

    func install(languageCode: String) -> DriverInstallOutcome {
        guard let driverURL = driverURLProvider(), let scriptURL = scriptURLProvider() else {
            return .missingBundle
        }
        let verify = runCommand("/usr/bin/codesign", ["--verify", "--strict", driverURL.path])
        guard verify.status == 0 else {
            return .invalidSignature
        }
        let script = Self.privilegedInstallAppleScript(
            driverPath: driverURL.path,
            scriptPath: scriptURL.path,
            languageCode: languageCode
        )
        let result = runCommand("/usr/bin/osascript", ["-e", script])
        if result.status == 0 {
            return .installed
        }
        let trimmed = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("User canceled") || trimmed.contains("-128") {
            return .cancelled
        }
        return .failed(trimmed.isEmpty ? "exit \(result.status)" : trimmed)
    }
}

/// Deep links to macOS System Settings panes used in the Setup Guide.
enum SystemSettingsPane {
    case network
    case privacyLocalNetwork
    case privacyMicrophone
    case privacyAudioCapture
    case soundInput

    var url: URL? {
        let raw: String
        switch self {
        case .network:
            raw = "x-apple.systempreferences:com.apple.Network-Settings.extension"
        case .privacyLocalNetwork:
            raw = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
        case .privacyMicrophone:
            raw = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .privacyAudioCapture:
            raw = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .soundInput:
            raw = "x-apple.systempreferences:com.apple.Sound-Settings.extension"
        }
        return URL(string: raw)
    }
}

@MainActor
func openSystemSettings(_ pane: SystemSettingsPane) {
    guard let url = pane.url else { return }
    NSWorkspace.shared.open(url)
}
