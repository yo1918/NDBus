import Foundation
import NDBusCore
import NDBusVirtualMic

/// App identifiers and metadata constants.
enum NDBusAppInfo {
    static let name = "NDBus"
    static let bundleIdentifier = "com.ndbus.app"
    static let launchAgentFileName = "\(bundleIdentifier).plist"
}

// MARK: - Menu Bar Label

/// Menu bar icon + localized status text (ON / OFF / Wait).
struct MenuBarStatus: Equatable {
    var symbol: String
    var text: String

    static func make(masterEnabled: Bool, peerConnected: Bool, l10n: L10n = L10n(languageOverride: "en")) -> MenuBarStatus {
        switch (masterEnabled, peerConnected) {
        case (false, _): MenuBarStatus(symbol: "waveform.slash", text: l10n.string("menubar.off"))
        case (true, true): MenuBarStatus(symbol: "waveform.circle.fill", text: l10n.string("menubar.on"))
        case (true, false): MenuBarStatus(symbol: "waveform.badge.exclamationmark", text: l10n.string("menubar.waiting"))
        }
    }
}

// MARK: - Localized Wording Helpers

enum Wording {
    static func roleName(_ role: NodeRole, l10n: L10n) -> String {
        role == .controller ? l10n.string("role.controller") : l10n.string("role.agent")
    }

    static func peerLabel(role: NodeRole, peerName: String?, l10n: L10n) -> String {
        if let peerName = peerName?.trimmingCharacters(in: .whitespacesAndNewlines), !peerName.isEmpty {
            return peerName
        }
        return roleName(role.peer, l10n: l10n)
    }

    static func connection(role: NodeRole, masterEnabled: Bool, connected: Bool, rtt: Double?,
                           peerName: String? = nil, l10n: L10n = L10n(languageOverride: "en")) -> String {
        guard masterEnabled else { return l10n.string("status.paused") }
        let peer = peerLabel(role: role, peerName: peerName, l10n: l10n)
        guard connected else {
            return role == .controller
                ? l10n.format("status.searching_peer", peer)
                : l10n.format("status.waiting_peer", peer)
        }
        if let rtt {
            return l10n.format("status.connected_rtt", peer, rtt)
        }
        return l10n.format("status.connected", peer)
    }

    static func listenTitle(peerName: String?, l10n: L10n) -> String {
        if let peerName = peerName?.trimmingCharacters(in: .whitespacesAndNewlines), !peerName.isEmpty {
            return l10n.format("card.listen_title", peerName)
        }
        return l10n.string("card.listen_title_generic")
    }

    static func micTitle(peerName: String?, l10n: L10n) -> String {
        if let peerName = peerName?.trimmingCharacters(in: .whitespacesAndNewlines), !peerName.isEmpty {
            return l10n.format("card.mic_title", peerName)
        }
        return l10n.string("card.mic_title_generic")
    }

    static func kilohertz(_ rate: Double) -> String { "\(String(format: "%g", rate / 1000)) kHz" }

    /// Stream format and link summary line. `underruns` is shown only on the playback side (`nil` hides it).
    static func quality(masterEnabled: Bool, format: PCMFormat?, rtt: Double?, underruns: UInt64?, passthrough: Bool,
                        micFormat: PCMFormat? = nil, l10n: L10n = L10n(languageOverride: "en")) -> String {
        guard masterEnabled else { return l10n.string("quality.paused") }
        guard let format else {
            return rtt.map { l10n.format("quality.waiting_audio", $0) } ?? l10n.string("quality.waiting_connection")
        }
        var parts = [kilohertz(format.sampleRate), "\(format.channels)ch", l10n.string("quality.uncompressed")]
        if passthrough { parts.append(l10n.string("quality.passthrough")) }
        if let rtt { parts.append(l10n.format("quality.rtt", rtt)) }
        if let underruns { parts.append(l10n.format("quality.underruns", underruns)) }
        if let micFormat {
            parts.append(l10n.format("quality.mic_format", kilohertz(micFormat.sampleRate), micFormat.channels))
        }
        return parts.joined(separator: " · ")
    }

    static func virtualMic(_ badge: VirtualMicBadge, streaming: Bool = false, l10n: L10n = L10n(languageOverride: "en")) -> String {
        switch (badge, streaming) {
        case (.ndbusMic, false): l10n.string("vmic.ndbus_ready")
        case (.ndbusMic, true): l10n.string("vmic.ndbus_streaming")
        case (.blackHole, false): l10n.string("vmic.blackhole_ready")
        case (.blackHole, true): l10n.string("vmic.blackhole_streaming")
        case (.missing, _): l10n.string("vmic.missing")
        case (.unknown, _): l10n.string("vmic.checking")
        }
    }

    static func virtualMicGuide(l10n: L10n = L10n(languageOverride: "en")) -> String {
        l10n.string("vmic.guide")
    }

    static func bufferName(_ preset: BufferPreset, l10n: L10n = L10n(languageOverride: "en")) -> String {
        switch preset {
        case .lowLatency: l10n.string("buffer.low_latency")
        case .hifiStable: l10n.string("buffer.hifi_stable")
        }
    }

    static func roleConflictMessage(peerName: String, currentRole: NodeRole, l10n: L10n) -> String {
        l10n.format("conflict.message", peerName, roleName(currentRole, l10n: l10n), roleName(currentRole.peer, l10n: l10n))
    }

    static func roleConflictSwitchButton(targetRole: NodeRole, l10n: L10n) -> String {
        l10n.format("conflict.switch_button", roleName(targetRole, l10n: l10n))
    }
}

enum VirtualMicBadge: Equatable {
    case ndbusMic, blackHole, missing, unknown

    static func make(backend: String, isReady: Bool) -> VirtualMicBadge {
        guard isReady else { return .missing }
        switch backend {
        case VirtualMicBackendKind.halDriver.rawValue: return .ndbusMic
        case VirtualMicBackendKind.blackHole.rawValue: return .blackHole
        default: return .missing
        }
    }
}

// MARK: - View Snapshot

struct DeviceChoice: Equatable, Identifiable {
    var uid: String
    var name: String
    var id: String { uid }
}

/// Complete immutable snapshot rendered by `PanelView` (also drives previews and unit tests).
struct PanelSnapshot: Equatable {
    var role: NodeRole = .controller
    var roleOverride: NodeRole?
    var languageOverride: String?
    var l10n: L10n = L10n()
    var masterEnabled = true
    var connected = true
    var peerName: String?
    var conflictingPeerName: String?
    var bridgeSummary: String?
    var manualPeerHost: String?
    var rtt: Double? = 0.6
    var listenRoute = true
    var micRoute = false
    var volume: Double = 1
    var outputDevices: [DeviceChoice] = []
    /// `nil` = system default output device.
    var selectedOutputUID: String?
    var inputDevices: [DeviceChoice] = []
    var selectedInputUID: String?
    var captureDevices: [DeviceChoice] = []
    var selectedCaptureUID: String?
    var muteRemoteSpeaker = false
    var voiceProcessing = false
    var virtualMic: VirtualMicBadge = .unknown
    var virtualMicStreaming = false
    var qualityLine = ""
    var bufferPreset: BufferPreset = .hifiStable
    var sampleRateSync = true
    var launchAtLogin = true
    var hasCompletedSetup = false
    var canInstallEmbeddedDriver = false
    var isInstallingDriver = false
    var driverInstallMessage: String?
    var driverInstallFailed = false
    var lastError: String?

    var menuBar: MenuBarStatus { .make(masterEnabled: masterEnabled, peerConnected: connected, l10n: l10n) }
    var connectionText: String {
        Wording.connection(role: role, masterEnabled: masterEnabled, connected: connected, rtt: rtt,
                           peerName: connected ? peerName : nil, l10n: l10n)
    }
    /// Bit-transparent passthrough is active only at exactly 100% volume (no sample multiplication).
    var isOriginalSound: Bool { volume == 1 }
}

// MARK: - Launch at Login (LaunchAgent)

protocol LaunchAgentManaging {
    var isEnabled: Bool { get }
    func enable() throws
    func disable() throws
}

typealias CommandRunner = @Sendable (_ executable: String, _ arguments: [String]) -> Int32

enum SystemCommand {
    static let run: CommandRunner = { executable, arguments in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

/// Manages `~/Library/LaunchAgents/com.ndbus.app.plist` with `RunAtLoad = true, KeepAlive = false`.
struct FileLaunchAgent: LaunchAgentManaging {
    var plistURL: URL
    var appPath: String
    var launchctl: CommandRunner?

    static var defaultPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(NDBusAppInfo.launchAgentFileName)")
    }

    private var serviceTarget: String { "gui/\(getuid())/\(NDBusAppInfo.bundleIdentifier)" }

    var isEnabled: Bool {
        guard let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              dict["Label"] as? String == NDBusAppInfo.bundleIdentifier,
              let arguments = dict["ProgramArguments"] as? [String], !arguments.isEmpty,
              dict["RunAtLoad"] as? Bool == true else { return false }
        let keepAlive = dict["KeepAlive"]
        return keepAlive == nil || keepAlive as? Bool == false
    }

    var plist: [String: Any] {
        [
            "Label": NDBusAppInfo.bundleIdentifier,
            "ProgramArguments": ["/usr/bin/open", "-a", appPath],
            "RunAtLoad": true,
            "KeepAlive": false,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
        ]
    }

    func enable() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: plistURL, options: .atomic)
        if let launchctl {
            _ = launchctl("/bin/launchctl", ["bootout", serviceTarget])
            if launchctl("/bin/launchctl", ["bootstrap", "gui/\(getuid())", plistURL.path]) != 0 {
                throw LaunchAgentDeferredError()
            }
        }
    }

    func disable() throws {
        _ = launchctl?("/bin/launchctl", ["bootout", serviceTarget])
        guard FileManager.default.fileExists(atPath: plistURL.path) else { return }
        try FileManager.default.removeItem(at: plistURL)
    }
}

struct LaunchAgentDeferredError: Error, Equatable {}

/// Supports isolated testing via `NDBUS_HOME`.
enum AppPaths {
    static var sandboxRoot: URL? {
        ProcessInfo.processInfo.environment["NDBUS_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static var configURL: URL {
        sandboxRoot?.appendingPathComponent("config.json") ?? NDBusConfigStore.defaultFileURL
    }

    static var launchAgentURL: URL {
        sandboxRoot?.appendingPathComponent("LaunchAgents/\(NDBusAppInfo.launchAgentFileName)") ?? FileLaunchAgent.defaultPlistURL
    }

    static var appPath: String {
        let bundle = Bundle.main.bundlePath
        return bundle.hasSuffix(".app") ? bundle : "/Applications/NDBus.app"
    }
}
