import Foundation

/// Audio device scope (input or output).
public enum DeviceScope: String, Codable, Sendable {
    case input
    case output
}

/// CoreAudio HAL device metadata (also sent over the control channel for remote device selection).
public struct AudioDeviceInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: UInt32
    public var uid: String
    public var name: String
    public var manufacturer: String
    public var nominalSampleRate: Double
    public var availableSampleRates: [Double]
    public var inputChannels: Int
    public var outputChannels: Int
    public var isDefaultInput: Bool
    public var isDefaultOutput: Bool
    public var transportType: UInt32

    public init(id: UInt32, uid: String, name: String, manufacturer: String, nominalSampleRate: Double,
                availableSampleRates: [Double], inputChannels: Int, outputChannels: Int,
                isDefaultInput: Bool, isDefaultOutput: Bool, transportType: UInt32) {
        self.id = id
        self.uid = uid
        self.name = name
        self.manufacturer = manufacturer
        self.nominalSampleRate = nominalSampleRate
        self.availableSampleRates = availableSampleRates
        self.inputChannels = inputChannels
        self.outputChannels = outputChannels
        self.isDefaultInput = isDefaultInput
        self.isDefaultOutput = isDefaultOutput
        self.transportType = transportType
    }

    public func supports(sampleRate: Double) -> Bool {
        availableSampleRates.contains(sampleRate) || nominalSampleRate == sampleRate
    }
}

/// Remotely controllable node state. The controller is authoritative; the agent applies and reports back.
public struct RemoteNodeState: Codable, Sendable, Hashable {
    public var role: NodeRole
    public var masterEnabled: Bool
    public var remoteOutputToLocal: Bool
    public var muteRemoteSpeaker: Bool
    public var localMicToRemote: Bool
    /// Active stream or capture sample rate.
    public var sampleRate: Double?
    public var outputDeviceUID: String?
    public var inputDeviceUID: String?

    public init(role: NodeRole, masterEnabled: Bool, remoteOutputToLocal: Bool, muteRemoteSpeaker: Bool,
                localMicToRemote: Bool, sampleRate: Double?, outputDeviceUID: String?, inputDeviceUID: String?) {
        self.role = role
        self.masterEnabled = masterEnabled
        self.remoteOutputToLocal = remoteOutputToLocal
        self.muteRemoteSpeaker = muteRemoteSpeaker
        self.localMicToRemote = localMicToRemote
        self.sampleRate = sampleRate
        self.outputDeviceUID = outputDeviceUID
        self.inputDeviceUID = inputDeviceUID
    }
}

/// Handshake exchanged immediately after TCP connection establishment.
public struct HelloInfo: Codable, Sendable, Hashable {
    public var nodeID: UUID
    public var role: NodeRole
    public var hostName: String
    public var protocolVersion: Int
    public var bridgeAddress: String?
    public var capabilities: [String]?

    public init(nodeID: UUID, role: NodeRole, hostName: String,
                protocolVersion: Int = NDBusNetwork.protocolVersion, bridgeAddress: String?,
                capabilities: [String]? = ["checksum-v1"]) {
        self.nodeID = nodeID
        self.role = role
        self.hostName = hostName
        self.protocolVersion = protocolVersion
        self.bridgeAddress = bridgeAddress
        self.capabilities = capabilities
    }

    private enum CodingKeys: String, CodingKey {
        case nodeID, role, hostName, protocolVersion, bridgeAddress, capabilities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nodeID = try c.decode(UUID.self, forKey: .nodeID)
        role = try c.decode(NodeRole.self, forKey: .role)
        hostName = try c.decode(String.self, forKey: .hostName)
        protocolVersion = try c.decode(Int.self, forKey: .protocolVersion)
        bridgeAddress = try c.decodeIfPresent(String.self, forKey: .bridgeAddress)
        capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities)
    }
}

/// Bidirectional newline-delimited JSON control messages sent over TCP.
public enum ControlMessage: Codable, Sendable, Hashable {
    case hello(HelloInfo)
    case ping(sentAtMs: UInt64)
    case pong(sentAtMs: UInt64)
    /// Applies the controller's full desired state atomically on the agent.
    /// The agent keeps audio routes closed until this initial sync arrives.
    case applyState(RemoteNodeState)
    case setMaster(enabled: Bool)
    case setRoute(route: AudioRoute, enabled: Bool)
    /// Toggles Process Tap `.mutedWhenTapped` on the Remote Mac.
    case setMuteRemoteSpeaker(muted: Bool)
    /// Requests the peer to switch its output device sample rate to match the DAC.
    case syncSampleRate(hz: Double)
    case listDevices
    case devices([AudioDeviceInfo])
    case setDevice(scope: DeviceScope, uid: String)
    case getVirtualMicStatus
    case virtualMicStatus(VirtualMicSinkState)
    case getState
    /// Informational response or external state notification (does not override controller config).
    case state(RemoteNodeState)
    /// Explicit local user toggle on the agent; adopted by the controller.
    case localChange(RemoteNodeState)
    /// Out-of-band periodic CRC32 checksum of raw transmitted PCM frames for bit-exact verification.
    case streamChecksum(StreamChecksum)
    case ack
    case error(code: String, message: String)
}

/// Request/response envelope paired via `id` and `replyTo`.
public struct ControlEnvelope: Codable, Sendable, Hashable {
    public var id: UInt32
    public var replyTo: UInt32?
    public var message: ControlMessage

    public init(id: UInt32, replyTo: UInt32? = nil, message: ControlMessage) {
        self.id = id
        self.replyTo = replyTo
        self.message = message
    }
}

/// Newline-delimited JSON framing codec. Lines exceeding `maxLineBytes` are dropped before parsing.
public struct ControlLineCodec: Sendable {
    public static let maxLineBytes = 1 << 20
    private var pending = Data()
    private var discarding = false

    public init() {}

    public static func encode(_ envelope: ControlEnvelope) throws -> Data {
        var data = try JSONEncoder().encode(envelope)
        data.append(0x0A)
        return data
    }

    public mutating func feed(_ chunk: Data) -> (envelopes: [ControlEnvelope], errors: [Error]) {
        var envelopes: [ControlEnvelope] = []
        var errors: [Error] = []
        var start = chunk.startIndex
        while let newline = chunk[start...].firstIndex(of: 0x0A) {
            let segment = chunk[start..<newline]
            start = chunk.index(after: newline)
            if discarding {
                discarding = false
                continue
            }
            guard pending.count + segment.count <= Self.maxLineBytes else {
                pending.removeAll()
                errors.append(NDBusError("control line exceeded \(Self.maxLineBytes) bytes"))
                continue
            }
            pending.append(segment)
            defer { pending.removeAll(keepingCapacity: true) }
            guard !pending.isEmpty else { continue }
            do {
                envelopes.append(try JSONDecoder().decode(ControlEnvelope.self, from: pending))
            } catch {
                errors.append(error)
            }
        }
        let rest = chunk[start...]
        if !discarding && !rest.isEmpty {
            if pending.count + rest.count > Self.maxLineBytes {
                pending.removeAll()
                discarding = true
                errors.append(NDBusError("control line exceeded \(Self.maxLineBytes) bytes"))
            } else {
                pending.append(rest)
            }
        }
        return (envelopes, errors)
    }
}
