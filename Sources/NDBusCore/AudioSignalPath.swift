import Foundation

/// End-to-end audio signal path fidelity classification.
public enum SignalPathGrade: String, Codable, Sendable, Equatable {
    case idle
    case bitExact
    case processed
    case degraded
}

/// Unified snapshot of the active audio signal path from source capture through transport to output DAC.
public struct AudioSignalPath: Sendable, Equatable {
    public var grade: SignalPathGrade
    public var sourceDeviceName: String?
    public var sourceSampleRate: Double?
    public var sourceChannels: Int
    public var bitDepth: Int
    public var bitrateMbps: Double?
    public var rttMilliseconds: Double?
    public var framesLost: UInt64
    public var underruns: UInt64
    public var volume: Float
    public var isVolumeBypassed: Bool
    public var isPassthroughActive: Bool
    public var driftCorrectionPPM: Double
    public var isSampleRateMatched: Bool
    public var outputDeviceName: String?
    public var outputSampleRate: Double?
    public var integrity: StreamIntegrityStatus
    public var isCRCVerified: Bool
    public var peerSupportsChecksum: Bool
    public var hasRecentTransportIssue: Bool

    public init(
        grade: SignalPathGrade = .idle,
        sourceDeviceName: String? = nil,
        sourceSampleRate: Double? = nil,
        sourceChannels: Int = 2,
        bitDepth: Int = 32,
        bitrateMbps: Double? = nil,
        rttMilliseconds: Double? = nil,
        framesLost: UInt64 = 0,
        underruns: UInt64 = 0,
        volume: Float = 1.0,
        isVolumeBypassed: Bool = true,
        isPassthroughActive: Bool = false,
        driftCorrectionPPM: Double = 0,
        isSampleRateMatched: Bool = false,
        outputDeviceName: String? = nil,
        outputSampleRate: Double? = nil,
        integrity: StreamIntegrityStatus = StreamIntegrityStatus(),
        isCRCVerified: Bool = false,
        peerSupportsChecksum: Bool = false,
        hasRecentTransportIssue: Bool = false
    ) {
        self.grade = grade
        self.sourceDeviceName = sourceDeviceName
        self.sourceSampleRate = sourceSampleRate
        self.sourceChannels = sourceChannels
        self.bitDepth = bitDepth
        self.bitrateMbps = bitrateMbps
        self.rttMilliseconds = rttMilliseconds
        self.framesLost = framesLost
        self.underruns = underruns
        self.volume = volume
        self.isVolumeBypassed = isVolumeBypassed
        self.isPassthroughActive = isPassthroughActive
        self.driftCorrectionPPM = driftCorrectionPPM
        self.isSampleRateMatched = isSampleRateMatched
        self.outputDeviceName = outputDeviceName
        self.outputSampleRate = outputSampleRate
        self.integrity = integrity
        self.isCRCVerified = isCRCVerified
        self.peerSupportsChecksum = peerSupportsChecksum
        self.hasRecentTransportIssue = hasRecentTransportIssue
    }

    public static let idle = AudioSignalPath()

    /// Uncompressed Linear PCM bitrate in Mbps (e.g. 96 kHz stereo 32-bit Float = `6.144` Mbps).
    public static func bitrateMbps(sampleRate: Double, channels: Int, bitDepth: Int = 32) -> Double {
        (sampleRate * Double(channels) * Double(bitDepth)) / 1_000_000.0
    }

    /// Evaluates the signal-path fidelity grade from live telemetry.
    public static func evaluateGrade(
        isActive: Bool,
        hasActiveStreamFormat: Bool,
        isVolumeBypassed: Bool,
        isSampleRateMatched: Bool,
        isPassthroughActive: Bool,
        driftCorrectionPPM: Double,
        framesLost: UInt64,
        underruns: UInt64,
        integrity: StreamIntegrityStatus,
        nowMs: UInt64,
        hasRecentTransportIssue: Bool? = nil
    ) -> SignalPathGrade {
        guard isActive, hasActiveStreamFormat else { return .idle }
        let recentMismatch = integrity.hasRecentMismatch(nowMs: nowMs)
        let transportIssue = hasRecentTransportIssue ?? (underruns > 0 || framesLost > 0)
        if recentMismatch || transportIssue {
            return .degraded
        }
        if isVolumeBypassed && isSampleRateMatched && isPassthroughActive
            && abs(driftCorrectionPPM) < 0.5 && !recentMismatch {
            return .bitExact
        }
        return .processed
    }
}

/// Tracks deltas in cumulative transport loss/underrun counters so transient startup glitches auto-heal after `windowMs`.
public struct TransportIssueTracker: Sendable, Equatable {
    public static let defaultWindowMs: UInt64 = 10_000
    public let windowMs: UInt64
    public private(set) var lastObservedFramesLost: UInt64 = 0
    public private(set) var lastObservedUnderruns: UInt64 = 0
    public private(set) var lastTransportIssueAtMs: UInt64? = nil

    public init(windowMs: UInt64 = TransportIssueTracker.defaultWindowMs) {
        self.windowMs = windowMs
    }

    public mutating func reset() {
        lastObservedFramesLost = 0
        lastObservedUnderruns = 0
        lastTransportIssueAtMs = nil
    }

    /// Updates cumulative baselines and returns whether any new frame loss or underrun occurred within `windowMs`.
    @discardableResult
    public mutating func observe(framesLost: UInt64, underruns: UInt64, nowMs: UInt64) -> Bool {
        if framesLost < lastObservedFramesLost || underruns < lastObservedUnderruns {
            // Pipeline rebuilt and counters reset: sync baselines without raising a spurious warning.
            lastObservedFramesLost = framesLost
            lastObservedUnderruns = underruns
        } else if framesLost > lastObservedFramesLost || underruns > lastObservedUnderruns {
            lastObservedFramesLost = framesLost
            lastObservedUnderruns = underruns
            lastTransportIssueAtMs = nowMs
        }
        return hasRecentIssue(nowMs: nowMs)
    }

    public func hasRecentIssue(nowMs: UInt64) -> Bool {
        guard let at = lastTransportIssueAtMs, nowMs >= at else { return false }
        return nowMs - at <= windowMs
    }
}
