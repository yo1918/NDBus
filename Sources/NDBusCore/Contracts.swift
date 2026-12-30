import Foundation

/// Uncompressed Linear PCM stream format. Samples are always interleaved 32-bit Float.
public struct PCMFormat: Codable, Sendable, Hashable {
    public var sampleRate: Double
    public var channels: Int

    public init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = channels
    }

    public static let stereo48k = PCMFormat(sampleRate: 48_000, channels: 2)
    public var bytesPerFrame: Int { channels * MemoryLayout<Float>.size }
}

/// Supported native Hi-Res sample rates for bit-transparent matching.
public enum HiResSampleRate {
    public static let supported: [Double] = [44_100, 48_000, 88_200, 96_000, 192_000]
    public static func isSupported(_ rate: Double) -> Bool { supported.contains(rate) }

    /// Returns a supported virtual-microphone sample rate for `sourceRate`.
    /// Native Hi-Res rates (`44.1 / 48 / 88.2 / 96 / 192 kHz`) pass through unchanged.
    public static func virtualMicRate(for sourceRate: Double) -> Double {
        if isSupported(sourceRate) { return sourceRate }
        if sourceRate > 192_000 { return 192_000 }
        if sourceRate == 11_025 || sourceRate == 22_050 { return 44_100 }
        return 48_000
    }
}

/// Bidirectional audio routes between Main Mac (controller) and Remote Mac (agent).
public enum AudioRoute: String, Codable, Sendable, CaseIterable {
    /// Remote Mac system output (Process Tap) → Main Mac output device.
    case remoteOutputToLocal
    /// Main Mac microphone → Remote Mac virtual microphone (`VirtualMicSink`).
    case localMicToRemote

    /// Route byte encoded in UDP PCM packet headers.
    public var wireValue: UInt8 { self == .remoteOutputToLocal ? 0 : 1 }

    public init?(wireValue: UInt8) {
        switch wireValue {
        case 0: self = .remoteOutputToLocal
        case 1: self = .localMicToRemote
        default: return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case Self.remoteOutputToLocal.rawValue, "macMiniOutputToStudio":
            self = .remoteOutputToLocal
        case Self.localMicToRemote.rawValue, "studioMicToMacMini":
            self = .localMicToRemote
        default:
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown AudioRoute: \(raw)")
        }
    }
}

/// Node role: `controller` (Main Mac) plays remote audio, sends its mic, and controls settings;
/// `agent` (Remote Mac) captures system audio and receives mic audio into a virtual mic.
public enum NodeRole: String, Codable, Sendable, CaseIterable {
    case controller
    case agent

    public var peer: NodeRole { self == .controller ? .agent : .controller }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case Self.controller.rawValue, "studioController":
            self = .controller
        case Self.agent.rawValue, "miniAgent":
            self = .agent
        default:
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown NodeRole: \(raw)")
        }
    }
}

/// Receiver jitter-buffer target latency presets.
public enum BufferPreset: String, Codable, Sendable, CaseIterable {
    case lowLatency
    case hifiStable

    public var targetLatencySeconds: Double {
        switch self {
        case .lowLatency: 0.004
        case .hifiStable: 0.008
        }
    }

    /// CoreAudio IO buffer frame size scaled proportionally from 48 kHz.
    public func ioBufferFrames(sampleRate: Double) -> UInt32 {
        let base: Double = self == .lowLatency ? 64 : 128
        return UInt32(max(32, (base * sampleRate / 48_000).rounded()))
    }

    public func targetFrames(sampleRate: Double) -> Int {
        Int((targetLatencySeconds * sampleRate).rounded())
    }
}

/// IPv4 address and subnet helpers for Thunderbolt Bridge auto-discovery and trust checks.
public enum IPv4Subnet {
    /// Parses dotted IPv4 text into a host-byte-order `UInt32`.
    public static func parse(_ string: String) -> UInt32? {
        var addr = in_addr()
        guard inet_pton(AF_INET, string, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    /// Formats a host-byte-order `UInt32` as dotted IPv4 text.
    public static func format(_ value: UInt32) -> String {
        var addr = in_addr(s_addr: value.bigEndian)
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN))
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Computes the directed broadcast address `(ip & mask) | ~mask` for a valid non-host subnet mask.
    public static func broadcast(address: String, netmask: String) -> String? {
        guard let ip = parse(address), let mask = parse(netmask), mask != 0, mask != UInt32.max else { return nil }
        return format((ip & mask) | ~mask)
    }

    /// Returns true if `lhs` and `rhs` belong to the same IPv4 subnet under `netmask`.
    public static func sameSubnet(_ lhs: String, _ rhs: String, netmask: String) -> Bool {
        guard let a = parse(lhs), let b = parse(rhs), let mask = parse(netmask), mask != 0 else { return false }
        return (a & mask) == (b & mask)
    }
}

/// Shared network constants and trust-boundary checks.
public enum NDBusNetwork {
    public static let controlPort: UInt16 = 47_810
    public static let pcmPortRemoteOutputToLocal: UInt16 = 47_811
    public static let pcmPortLocalMicToRemote: UInt16 = 47_812
    public static let discoveryPort: UInt16 = 47_813
    public static let bonjourServiceType = "_ndbus._udp"
    public static let bridgeInterfaceName = "bridge0"
    public static let bridgeInterfacePrefix = "bridge"
    public static let linkLocalPrefix = "169.254."
    /// Optional legacy static-IP convention (`10.10.10.1` controller ↔ `10.10.10.2` agent).
    public static let legacyControllerBridgeAddress = "10.10.10.1"
    public static let legacyAgentBridgeAddress = "10.10.10.2"
    public static let legacyBridgeSubnetPrefix = "10.10.10."
    public static let heartbeatInterval: TimeInterval = 0.5
    /// Disconnect after missing 4 heartbeats.
    public static let heartbeatTimeout: TimeInterval = 2.0
    public static let protocolVersion = 1

    /// Returns whether `host` is allowed to connect or send discovery beacons.
    ///
    /// Security boundary: only loopback, an explicitly configured manual peer host, or peers on the active
    /// Thunderbolt Bridge subnet are accepted. Devices on Wi-Fi or general LANs are rejected.
    public static func isTrustedPeerAddress(_ host: String, bridge: ThunderboltBridgeInfo? = nil,
                                            allowedManualHost: String? = nil) -> Bool {
        if host == "127.0.0.1" || host == "::1" || host == "localhost" { return true }
        if let manual = allowedManualHost?.trimmingCharacters(in: .whitespacesAndNewlines), !manual.isEmpty, host == manual {
            return true
        }
        if let bridge {
            return bridge.contains(host: host)
        }
        return host.hasPrefix(linkLocalPrefix) || host.hasPrefix(legacyBridgeSubnetPrefix)
    }

    public static func pcmPort(for route: AudioRoute) -> UInt16 {
        route == .remoteOutputToLocal ? pcmPortRemoteOutputToLocal : pcmPortLocalMicToRemote
    }
}

/// Monotonic uptime clock in milliseconds (shared by heartbeats, RTT, and shared memory `heartbeatMs`).
@inline(__always)
public func monotonicMilliseconds() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000_000
}

@inline(__always)
func monotonicSeconds() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9
}

public struct NDBusError: Error, CustomStringConvertible, Sendable, Equatable {
    public let message: String
    public let status: Int32
    public init(_ message: String, status: Int32 = 0) {
        self.message = message
        self.status = status
    }
    public var description: String { status == 0 ? message : "\(message) (status \(status))" }
}
