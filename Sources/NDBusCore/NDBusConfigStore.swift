import Foundation

/// Display mode for the floating audio quality / telemetry HUD overlay.
public enum HUDDisplayMode: String, Codable, Sendable, CaseIterable {
    case off
    case autoToast
    case pinned
}

/// Persisted user configuration restored across app launches.
public struct NDBusConfig: Codable, Sendable, Hashable {
    public var masterEnabled = false
    public var remoteOutputToLocal = true
    public var muteRemoteSpeaker = false
    public var localMicToRemote = false
    /// Output volume (0...1). Exactly `1.0` bypasses sample scaling (bit-transparent passthrough).
    public var volume: Float = 1.0
    /// Main Mac playback output device UID (`nil` = system default).
    public var outputDeviceUID: String?
    /// Main Mac microphone input device UID (`nil` = system default).
    public var inputDeviceUID: String?
    /// Remote Mac tapped output device UID (`nil` = system default).
    public var remoteOutputDeviceUID: String?
    public var bufferPreset: BufferPreset = .hifiStable
    /// Apple Voice Processing (AEC / noise suppression). Off by default for unprocessed audio.
    public var voiceProcessingEnabled = false
    /// Automatically match the Remote Mac's output sample rate to the Main Mac DAC.
    public var sampleRateSync = true
    /// Explicit node role override (`nil` = automatic).
    public var roleOverride: NodeRole?
    /// Optional manual peer IPv4 override (`nil` = automatic discovery over Thunderbolt Bridge).
    public var manualPeerHost: String?
    /// Optional UI language override (BCP-47 code like `"en"`, `"ko"`, `"ja"`; `nil` = system language).
    public var languageOverride: String?
    /// Whether the user has dismissed/completed the first-run Setup Guide on this Mac.
    public var hasCompletedSetup = false
    /// Whether the active sample rate badge is displayed next to the menu bar icon.
    public var showSampleRateInMenuBar: Bool = true
    /// Floating signal-path HUD behavior.
    public var hudMode: HUDDisplayMode = .autoToast
    /// Persistent unique node identifier used in discovery beacons and handshake.
    public var nodeID = UUID()

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case masterEnabled, remoteOutputToLocal, muteRemoteSpeaker, localMicToRemote, volume
        case outputDeviceUID, inputDeviceUID, remoteOutputDeviceUID, bufferPreset, voiceProcessingEnabled
        case sampleRateSync, roleOverride, manualPeerHost, languageOverride, hasCompletedSetup
        case showSampleRateInMenuBar, hudMode, nodeID
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case macMiniOutputToStudio, muteMacMiniSpeaker, studioMicToMacMini, macMiniOutputDeviceUID
    }

    /// Decodes current and legacy config keys safely, falling back to defaults for missing keys.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let d = NDBusConfig()
        masterEnabled = try c.decodeIfPresent(Bool.self, forKey: .masterEnabled) ?? d.masterEnabled
        remoteOutputToLocal = try c.decodeIfPresent(Bool.self, forKey: .remoteOutputToLocal)
            ?? (try legacy.decodeIfPresent(Bool.self, forKey: .macMiniOutputToStudio))
            ?? d.remoteOutputToLocal
        muteRemoteSpeaker = try c.decodeIfPresent(Bool.self, forKey: .muteRemoteSpeaker)
            ?? (try legacy.decodeIfPresent(Bool.self, forKey: .muteMacMiniSpeaker))
            ?? d.muteRemoteSpeaker
        localMicToRemote = try c.decodeIfPresent(Bool.self, forKey: .localMicToRemote)
            ?? (try legacy.decodeIfPresent(Bool.self, forKey: .studioMicToMacMini))
            ?? d.localMicToRemote
        volume = min(1, max(0, try c.decodeIfPresent(Float.self, forKey: .volume) ?? d.volume))
        outputDeviceUID = try c.decodeIfPresent(String.self, forKey: .outputDeviceUID)
        inputDeviceUID = try c.decodeIfPresent(String.self, forKey: .inputDeviceUID)
        remoteOutputDeviceUID = try c.decodeIfPresent(String.self, forKey: .remoteOutputDeviceUID)
            ?? (try legacy.decodeIfPresent(String.self, forKey: .macMiniOutputDeviceUID))
        bufferPreset = try c.decodeIfPresent(BufferPreset.self, forKey: .bufferPreset) ?? d.bufferPreset
        voiceProcessingEnabled = try c.decodeIfPresent(Bool.self, forKey: .voiceProcessingEnabled) ?? d.voiceProcessingEnabled
        sampleRateSync = try c.decodeIfPresent(Bool.self, forKey: .sampleRateSync) ?? d.sampleRateSync
        roleOverride = try c.decodeIfPresent(NodeRole.self, forKey: .roleOverride)
        let rawManual = try c.decodeIfPresent(String.self, forKey: .manualPeerHost)?.trimmingCharacters(in: .whitespacesAndNewlines)
        manualPeerHost = rawManual?.isEmpty == false ? rawManual : nil
        let rawLang = try c.decodeIfPresent(String.self, forKey: .languageOverride)?.trimmingCharacters(in: .whitespacesAndNewlines)
        languageOverride = rawLang?.isEmpty == false ? rawLang : nil
        if let completed = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedSetup) {
            hasCompletedSetup = completed
        } else {
            // Existing configs from earlier versions that already enabled sharing or chose a role skip first-run onboarding.
            hasCompletedSetup = masterEnabled || roleOverride != nil
        }
        showSampleRateInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showSampleRateInMenuBar) ?? d.showSampleRateInMenuBar
        hudMode = try c.decodeIfPresent(HUDDisplayMode.self, forKey: .hudMode) ?? d.hudMode
        nodeID = try c.decodeIfPresent(UUID.self, forKey: .nodeID) ?? d.nodeID
    }
}

/// Persists configuration as atomic JSON (default: `~/Library/Application Support/NDBus/config.json`).
public final class NDBusConfigStore: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("NDBus", isDirectory: true).appendingPathComponent("config.json")
    }

    public init(fileURL: URL = NDBusConfigStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    /// Loads saved config or returns defaults. Corrupt files are preserved as `.corrupt` backups.
    public func load() -> NDBusConfig {
        lock.withLock {
            guard let data = try? Data(contentsOf: fileURL) else { return NDBusConfig() }
            if let config = try? JSONDecoder().decode(NDBusConfig.self, from: data) { return config }
            let backup = fileURL.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: fileURL, to: backup)
            return NDBusConfig()
        }
    }

    public func save(_ config: NDBusConfig) throws {
        try lock.withLock {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(config).write(to: fileURL, options: .atomic)
        }
    }

    @discardableResult
    public func update(_ change: (inout NDBusConfig) -> Void) throws -> NDBusConfig {
        var config = load()
        change(&config)
        try save(config)
        return config
    }
}
