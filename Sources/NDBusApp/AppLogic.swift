import Foundation
import NDBusCore
import NDBusVirtualMic

/// App identifiers and metadata constants.
enum NDBusAppInfo {
    static let name = "NDBus"
    static let bundleIdentifier = "com.ndbus.app"
    static let launchAgentFileName = "\(bundleIdentifier).plist"
    static let githubURL = URL(string: "https://github.com/yo1918/NDBus")!
    static let githubDisplayPath = "github.com/yo1918/NDBus"
    /// Optional Ko-fi donation URL shown subtly in the About window (app is free; donations are optional).
    static let donationURL: URL? = URL(string: "https://ko-fi.com/dongdongdev")

    static var shortVersion: String {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return "1.0.0"
    }

    static func formattedVersion(_ version: String = shortVersion) -> String {
        "v\(version)"
    }
}

// MARK: - Menu Bar Label

/// Menu bar icon + localized status text (ON / OFF / Wait / live sample rate like "96 kHz").
struct MenuBarStatus: Equatable {
    var symbol: String
    var text: String

    static func make(
        masterEnabled: Bool,
        peerConnected: Bool,
        sampleRateHz: Double? = nil,
        showSampleRate: Bool = false,
        l10n: L10n = L10n(languageOverride: "en")
    ) -> MenuBarStatus {
        switch (masterEnabled, peerConnected) {
        case (false, _):
            return MenuBarStatus(symbol: "waveform.slash", text: l10n.string("menubar.off"))
        case (true, false):
            return MenuBarStatus(symbol: "waveform.badge.exclamationmark", text: l10n.string("menubar.waiting"))
        case (true, true):
            if showSampleRate, let sampleRateHz, sampleRateHz.isFinite, sampleRateHz > 0 {
                return MenuBarStatus(symbol: "waveform.circle.fill", text: Wording.kilohertz(sampleRateHz))
            }
            return MenuBarStatus(symbol: "waveform.circle.fill", text: l10n.string("menubar.on"))
        }
    }
}

// MARK: - Studio Peak Meter

/// Calibrated stereo L/R peak meter readout (dBFS on a -48 dB .. 0 dB display scale) with peak-hold markers.
struct PeakMeterState: Equatable, Sendable {
    static let floorDB: Float = -48
    static let zero = PeakMeterState(leftDB: floorDB, rightDB: floorDB, leftHoldDB: floorDB, rightHoldDB: floorDB)

    var leftDB: Float
    var rightDB: Float
    var leftHoldDB: Float
    var rightHoldDB: Float

    /// Maps a dBFS value in `[floor, 0]` to a normalized `0...1` meter fraction.
    static func normalized(_ db: Float, floor: Float = floorDB) -> Double {
        guard db.isFinite else { return 0 }
        if db <= floor { return 0 }
        if db >= 0 { return 1 }
        return Double((db - floor) / (0 - floor))
    }

    /// Formats dBFS for studio instrumentation (`"-8.2"`, `"0.0"`, or `"−∞"` at or below floor).
    static func formattedDB(_ db: Float, floor: Float = floorDB) -> String {
        guard db.isFinite, db > floor + 0.05 else { return "−∞" }
        if db >= -0.05 { return "0.0" }
        return String(format: "%.1f", db)
    }
}

/// Deterministic ballistic peak-meter and peak-hold tracker updated at ~15 Hz while UI is visible.
struct PeakMeterTracker: Sendable {
    var floorDB: Float = PeakMeterState.floorDB
    var fallRateDBPerSecond: Float = 26
    var holdDuration: TimeInterval = 1.1
    var holdDecayDBPerSecond: Float = 18

    private var leftDB: Float
    private var rightDB: Float
    private var leftHoldDB: Float
    private var rightHoldDB: Float
    private var leftHoldUntil: TimeInterval = 0
    private var rightHoldUntil: TimeInterval = 0
    private var lastUpdate: TimeInterval?

    init(
        floorDB: Float = PeakMeterState.floorDB,
        fallRateDBPerSecond: Float = 26,
        holdDuration: TimeInterval = 1.1,
        holdDecayDBPerSecond: Float = 18
    ) {
        self.floorDB = floorDB
        self.fallRateDBPerSecond = fallRateDBPerSecond
        self.holdDuration = holdDuration
        self.holdDecayDBPerSecond = holdDecayDBPerSecond
        self.leftDB = floorDB
        self.rightDB = floorDB
        self.leftHoldDB = floorDB
        self.rightHoldDB = floorDB
    }

    var state: PeakMeterState {
        PeakMeterState(leftDB: leftDB, rightDB: rightDB, leftHoldDB: leftHoldDB, rightHoldDB: rightHoldDB)
    }

    mutating func reset() {
        leftDB = floorDB
        rightDB = floorDB
        leftHoldDB = floorDB
        rightHoldDB = floorDB
        leftHoldUntil = 0
        rightHoldUntil = 0
        lastUpdate = nil
    }

    @discardableResult
    mutating func update(levels: StereoPeakLevels, now: TimeInterval) -> PeakMeterState {
        let dt = lastUpdate.map { max(0, min(0.5, now - $0)) } ?? 0
        lastUpdate = now

        let targetLeft = StereoPeakLevels.linearToDBFS(levels.left, floor: floorDB)
        let targetRight = StereoPeakLevels.linearToDBFS(levels.right, floor: floorDB)

        updateChannel(target: targetLeft, current: &leftDB, hold: &leftHoldDB, holdUntil: &leftHoldUntil, now: now, dt: dt)
        updateChannel(target: targetRight, current: &rightDB, hold: &rightHoldDB, holdUntil: &rightHoldUntil, now: now, dt: dt)
        return state
    }

    private func updateChannel(
        target: Float,
        current: inout Float,
        hold: inout Float,
        holdUntil: inout TimeInterval,
        now: TimeInterval,
        dt: TimeInterval
    ) {
        if target >= current {
            current = target
        } else {
            let fall = Float(dt) * fallRateDBPerSecond
            current = max(target, max(floorDB, current - fall))
        }

        if target >= hold {
            hold = target
            holdUntil = now + holdDuration
        } else if now >= holdUntil {
            let decay = Float(dt) * holdDecayDBPerSecond
            hold = max(current, max(floorDB, hold - decay))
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

    static func sampleRateNumber(_ rate: Double) -> String { String(format: "%g", rate / 1000) }

    static func formatCRC32Hex(_ crc: UInt32) -> String { String(format: "%08X", crc) }

    static func signalGrade(_ grade: SignalPathGrade, short: Bool = false, l10n: L10n = L10n(languageOverride: "en")) -> String {
        switch grade {
        case .idle: l10n.string("signal.grade_idle")
        case .bitExact: l10n.string(short ? "signal.grade_bit_exact_short" : "signal.grade_bit_exact")
        case .processed: l10n.string("signal.grade_processed")
        case .degraded: l10n.string("signal.grade_degraded")
        }
    }

    static func hudModeName(_ mode: HUDDisplayMode, l10n: L10n = L10n(languageOverride: "en")) -> String {
        switch mode {
        case .off: l10n.string("hud.mode_off")
        case .autoToast: l10n.string("hud.mode_auto_toast")
        case .pinned: l10n.string("hud.mode_pinned")
        }
    }

    static func permissionStatus(_ status: PermissionStatus, l10n: L10n = L10n(languageOverride: "en")) -> String {
        switch status {
        case .granted: l10n.string("setup.perm_status_granted")
        case .denied: l10n.string("setup.perm_status_denied")
        case .notDetermined: l10n.string("setup.perm_status_required")
        case .needsVerification: l10n.string("setup.perm_status_verify")
        case .checking: l10n.string("setup.perm_status_checking")
        }
    }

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
    var virtualMic: VirtualMicBadge = .unknown
    var virtualMicStreaming = false
    var qualityLine = ""
    var bufferPreset: BufferPreset = .hifiStable
    var sampleRateSync = true
    var showSampleRateInMenuBar = true
    var hudMode: HUDDisplayMode = .autoToast
    var signalPath: AudioSignalPath = .idle
    var peakMeter: PeakMeterState = .zero
    var activeStreamSampleRateHz: Double?
    var launchAtLogin = true
    var hasCompletedSetup = false
    var canInstallEmbeddedDriver = false
    var isInstallingDriver = false
    var driverInstallMessage: String?
    var driverInstallFailed = false
    var permissions = SetupPermissionsSnapshot()
    var lastError: String?

    var menuBar: MenuBarStatus {
        let liveRate = signalPath.sourceSampleRate ?? activeStreamSampleRateHz
        return .make(
            masterEnabled: masterEnabled,
            peerConnected: connected,
            sampleRateHz: liveRate,
            showSampleRate: showSampleRateInMenuBar,
            l10n: l10n
        )
    }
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
