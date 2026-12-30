import CoreAudio
import Foundation
import Observation

/// System audio capture settings (CoreAudio Process Tap).
public struct SystemCaptureSettings: Sendable, Equatable {
    public var muteLocalSpeaker: Bool
    /// Output device UID to tap (the engine resolves and passes a concrete device UID).
    public var outputDeviceUID: String?
    public var preset: BufferPreset
}

/// External dependencies injected into `NDBusEngine` (defaults use live macOS APIs; tests override them).
public struct NDBusEngineDependencies {
    public struct Ports: Sendable, Equatable {
        public var control: UInt16
        public var pcmRemoteOutputToLocal: UInt16
        public var pcmLocalMicToRemote: UInt16
        public var discovery: UInt16
        public init(control: UInt16, pcmRemoteOutputToLocal: UInt16, pcmLocalMicToRemote: UInt16, discovery: UInt16) {
            self.control = control
            self.pcmRemoteOutputToLocal = pcmRemoteOutputToLocal
            self.pcmLocalMicToRemote = pcmLocalMicToRemote
            self.discovery = discovery
        }
        public static let standard = Ports(control: NDBusNetwork.controlPort,
                                           pcmRemoteOutputToLocal: NDBusNetwork.pcmPortRemoteOutputToLocal,
                                           pcmLocalMicToRemote: NDBusNetwork.pcmPortLocalMicToRemote,
                                           discovery: NDBusNetwork.discoveryPort)
    }

    public var configStore: NDBusConfigStore
    public var virtualMicSink: any VirtualMicSink
    public var ports: Ports = .standard
    /// Enables UDP beacon and Bonjour discovery.
    public var enableDiscovery = true
    public var enableBonjour = true
    /// Fixed peer host override used by tests or programmatic callers.
    public var fixedPeerHost: String?
    /// Local bind address for control listener and PCM receivers (`nil` = detected bridge IP, or any address if absent).
    public var bindHost: String?
    public var bridgeProvider: @Sendable () -> ThunderboltBridgeInfo? = { ThunderboltBridgeLocator.locate() }
    public var hostName = Host.current().localizedName ?? "Mac"
    public var driftTuning = DriftController.Tuning()
    /// Observes audio device hot-plug, sample-rate changes, system wake, and network changes.
    public var observeSystem = true
    /// Optional IPv4 provider for connectivity monitoring tests.
    public var connectivityAddressProvider: (@Sendable () -> [NetworkInterfaceAddress])?
    public var connectivityPollInterval: TimeInterval = 2
    public var makeSystemCapture: @MainActor (SystemCaptureSettings) -> any AudioCaptureSource = { settings in
        if #available(macOS 14.2, *) {
            return SystemAudioTapCapture(configuration: .init(muteLocalSpeaker: settings.muteLocalSpeaker,
                                                              outputDeviceUID: settings.outputDeviceUID,
                                                              preset: settings.preset))
        }
        return UnavailableCaptureSource(reason: "Process Tap requires macOS 14.2 or later")
    }
    public var makeMicrophoneCapture: @MainActor (MicrophoneCapture.Configuration) -> any AudioCaptureSource = {
        MicrophoneCapture(configuration: $0)
    }
    public var makePlayback: @MainActor (_ outputDeviceUID: String?, _ preset: BufferPreset) throws -> any AudioPlaybackDevice = {
        try HALPlaybackDevice(uid: $0, preset: $1)
    }
    public var listDevices: @Sendable () -> [AudioDeviceInfo] = { (try? AudioDeviceManager.devices()) ?? [] }
    public var setOutputSampleRate: @Sendable (_ outputDeviceUID: String?, _ rate: Double) throws -> Void = { uid, rate in
        guard let id = AudioDeviceManager.deviceID(uid: uid, scope: .output) else { throw NDBusError("output device not found") }
        try AudioDeviceManager.setNominalSampleRate(rate, device: id)
    }

    public init(configStore: NDBusConfigStore = NDBusConfigStore(),
                virtualMicSink: any VirtualMicSink = NullVirtualMicSink()) {
        self.configStore = configStore
        self.virtualMicSink = virtualMicSink
    }
}

/// Real-time streaming statistics (polled by UI on demand).
public struct NDBusStatistics: Sendable, Equatable {
    public var packetsSent: UInt64 = 0
    public var packetsReceived: UInt64 = 0
    public var framesLost: UInt64 = 0
    public var underruns: UInt64 = 0
    public var driftCorrectionPPM: Double = 0
    public var passthroughFrames: UInt64 = 0
    public var consumerDroppedFrames: UInt64 = 0
    public var reprimes: UInt64 = 0
    public var verifiedChecksumWindows: UInt64 = 0
    public var mismatchedChecksumWindows: UInt64 = 0
    public var lastVerifiedCRC32: UInt32? = nil
}

/// Core Thunderbolt Bridge Hi-Fi audio engine managing discovery, remote control, and bidirectional PCM pipelines.
///
/// - `.controller` (Main Mac): receives Remote Mac audio → plays to DAC/speakers, sends mic → Remote Mac, controls settings.
/// - `.agent` (Remote Mac): captures system audio via Process Tap → sends to Main Mac, receives mic → `VirtualMicSink`.
@MainActor
@Observable
public final class NDBusEngine {
    public private(set) var role: NodeRole
    public private(set) var config: NDBusConfig
    public private(set) var isRunning = false
    public private(set) var connectionState: ControlChannel.State = .idle
    public private(set) var peerHost: String?
    public private(set) var peerHello: HelloInfo?
    public var isPeerValidated: Bool { peerHello != nil && peerHost != nil }
    public private(set) var discoveredPeers: [DiscoveredPeer] = []
    /// Non-nil when another NDBus Mac is discovered on the bridge with the exact same role.
    public private(set) var conflictingPeer: DiscoveredPeer?
    public private(set) var bridge: ThunderboltBridgeInfo?
    public private(set) var rttMilliseconds: Double?
    public private(set) var remoteState: RemoteNodeState?
    public private(set) var remoteDevices: [AudioDeviceInfo] = []
    public private(set) var remoteVirtualMic: VirtualMicSinkState?
    public private(set) var localDevices: [AudioDeviceInfo] = []
    public private(set) var activeRoutes: Set<AudioRoute> = []
    public private(set) var routeErrors: [AudioRoute: String] = [:]
    public private(set) var streamFormats: [AudioRoute: PCMFormat] = [:]
    public private(set) var lastSampleRatePlan: SampleRatePlan?
    public private(set) var lastError: String?

    @ObservationIgnored private let deps: NDBusEngineDependencies
    @ObservationIgnored private var control: ControlChannel?
    @ObservationIgnored private var discovery: PeerDiscovery?
    @ObservationIgnored private var connectivity: ConnectivityMonitor?
    @ObservationIgnored private let deviceManager = AudioDeviceManager()
    @ObservationIgnored private var outbound: OutboundRoute?
    @ObservationIgnored private var playbackInbound: PlaybackInbound?
    @ObservationIgnored private var playbackDevice: (any AudioPlaybackDevice)?
    public nonisolated static let transportIssueWindowMs: UInt64 = 10_000

    @ObservationIgnored private var micInbound: VirtualMicInbound?
    @ObservationIgnored private let checksumVerifier = StreamChecksumVerifier()
    @ObservationIgnored private var transportIssueTracker = TransportIssueTracker(windowMs: NDBusEngine.transportIssueWindowMs)
    @ObservationIgnored private var restartEpoch = 0
    @ObservationIgnored private var syncInFlight = false
    @ObservationIgnored private var initialSyncDone = false

    public init(dependencies: NDBusEngineDependencies = NDBusEngineDependencies()) {
        deps = dependencies
        let config = dependencies.configStore.load()
        self.config = config
        let bridge = dependencies.bridgeProvider()
        self.bridge = bridge
        role = NodeRoleResolver.resolve(override: config.roleOverride, bridge: bridge, hostName: dependencies.hostName)
    }

    private var effectiveManualPeerHost: String? {
        if let fixed = deps.fixedPeerHost?.trimmingCharacters(in: .whitespacesAndNewlines), !fixed.isEmpty { return fixed }
        if let manual = config.manualPeerHost?.trimmingCharacters(in: .whitespacesAndNewlines), !manual.isEmpty { return manual }
        return nil
    }

    private var bindHost: String? { deps.bindHost ?? bridge?.localAddress }

    // MARK: Lifecycle

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        lastError = nil
        bridge = deps.bridgeProvider()
        role = NodeRoleResolver.resolve(override: config.roleOverride, bridge: bridge, hostName: deps.hostName)
        if config.nodeID != deps.configStore.load().nodeID { persist() }

        makeControlChannel()

        if deps.enableDiscovery && deps.fixedPeerHost == nil {
            let manualHost = config.manualPeerHost?.trimmingCharacters(in: .whitespacesAndNewlines)
            let extraTargets = (manualHost?.isEmpty == false)
                ? [PeerDiscovery.Target(host: manualHost!, port: deps.ports.discovery)]
                : []
            let discovery = PeerDiscovery(
                localBeacon: DiscoveryBeacon(nodeID: config.nodeID, role: role, hostName: deps.hostName, controlPort: deps.ports.control),
                listenPort: deps.ports.discovery, extraTargets: extraTargets, enableBonjour: deps.enableBonjour,
                bridgeProvider: deps.bridgeProvider,
                acceptsAddress: { host, activeBridge in
                    NDBusNetwork.isTrustedPeerAddress(host, bridge: activeBridge, allowedManualHost: manualHost)
                })
            discovery.onPeersChanged = { [weak self] peers in MainActor.assumeIsolated { self?.peersChanged(peers) } }
            do {
                try discovery.start()
                self.discovery = discovery
            } catch {
                lastError = "discovery: \(error)"
            }
        }
        if deps.observeSystem || deps.connectivityAddressProvider != nil {
            let monitor = ConnectivityMonitor(addressProvider: deps.connectivityAddressProvider ?? { NetworkInterfaces.ipv4() },
                                              pollInterval: deps.connectivityPollInterval) { [weak self] reason in
                MainActor.assumeIsolated { self?.connectivityChanged(reason) }
            }
            monitor.start()
            connectivity = monitor
        }
        if deps.observeSystem {
            deviceManager.startObserving { [weak self] in MainActor.assumeIsolated { self?.handleDeviceChange() } }
        }
        localDevices = deps.listDevices()
        reconcile()
    }

    /// Creates or rebuilds the TCP control channel for the current bind address and peer target.
    private func makeControlChannel() {
        control?.stop()
        control = nil
        controlBindHost = bindHost
        let capturedBridge = bridge
        let capturedManual = effectiveManualPeerHost
        let channel: ControlChannel
        switch role {
        case .agent:
            channel = ControlChannel(mode: .listen(port: deps.ports.control, bindHost: controlBindHost),
                                     acceptsRemote: { host in
                                         guard let host else { return false }
                                         return NDBusNetwork.isTrustedPeerAddress(host, bridge: capturedBridge,
                                                                                         allowedManualHost: capturedManual)
                                     })
        case .controller:
            let discoveredAgent = discoveredPeers.first(where: { $0.role == .agent })
            let targetHost = capturedManual ?? discoveredAgent?.address ?? bridge?.candidatePeerAddress
            let targetPort = (capturedManual == nil ? discoveredAgent?.controlPort : nil) ?? deps.ports.control
            guard let targetHost else {
                // Wait for UDP/Bonjour discovery to find the Remote Mac on the Thunderbolt Bridge.
                connectionState = .disconnected
                return
            }
            channel = ControlChannel(mode: .connect(host: targetHost, port: targetPort, localHost: controlBindHost))
        }
        channel.onStateChange = { [weak self, weak channel] state in
            MainActor.assumeIsolated {
                guard let self, let channel, channel === self.control else { return }
                self.controlStateChanged(state)
            }
        }
        channel.onMessage = { [weak self, weak channel] envelope in
            MainActor.assumeIsolated {
                guard let self, let channel, channel === self.control else { return }
                self.handle(envelope)
            }
        }
        channel.onRTT = { [weak self] rtt in MainActor.assumeIsolated { self?.rttMilliseconds = rtt } }
        control = channel
        channel.start()
    }

    public private(set) var controlBindHost: String?

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        stopPipelines()
        control?.stop()
        control = nil
        discovery?.stop()
        discovery = nil
        connectivity?.stop()
        connectivity = nil
        deviceManager.stopObserving()
        deviceManager.observeDevices([], onChange: {})
        connectionState = .idle
        discoveredPeers = []
        helloConflictPeer = nil
        conflictingPeer = nil
        clearPeer()
        activeRoutes = []
    }

    // MARK: User Actions

    public func setMasterEnabled(_ enabled: Bool) { change { $0.masterEnabled = enabled } }

    public func setRoute(_ route: AudioRoute, enabled: Bool) {
        change {
            switch route {
            case .remoteOutputToLocal: $0.remoteOutputToLocal = enabled
            case .localMicToRemote: $0.localMicToRemote = enabled
            }
        }
    }

    public func setMuteRemoteSpeaker(_ muted: Bool) { change { $0.muteRemoteSpeaker = muted } }

    /// Output volume `0...1`. Exactly `1.0` bypasses sample scaling.
    public func setVolume(_ volume: Float) {
        change(push: false) { $0.volume = min(1, max(0, volume)) }
        playbackInbound?.currentRenderer?.volume = config.volume
    }

    public func setOutputDevice(uid: String?) { change(push: false) { $0.outputDeviceUID = uid } }
    public func setInputDevice(uid: String?) { change(push: false) { $0.inputDeviceUID = uid } }
    public func setBufferPreset(_ preset: BufferPreset) { change(push: false) { $0.bufferPreset = preset } }
    public func setSampleRateSync(_ enabled: Bool) { change(push: false) { $0.sampleRateSync = enabled } }

    public func setLanguageOverride(_ code: String?) {
        let trimmed = code?.trimmingCharacters(in: .whitespacesAndNewlines)
        change(push: false) { $0.languageOverride = (trimmed?.isEmpty == false) ? trimmed : nil }
    }

    public func setHasCompletedSetup(_ completed: Bool) {
        change(push: false) { $0.hasCompletedSetup = completed }
    }

    public func setShowSampleRateInMenuBar(_ enabled: Bool) {
        change(push: false) { $0.showSampleRateInMenuBar = enabled }
    }

    public func setHUDMode(_ mode: HUDDisplayMode) {
        change(push: false) { $0.hudMode = mode }
    }

    /// Refreshes local audio devices and active routes (e.g. immediately after installing the virtual mic driver).
    public func refreshLocalDevices() {
        localDevices = deps.listDevices()
        if isRunning {
            reconcile()
        }
    }

    /// Sets an optional manual peer IP (`nil` or empty restores automatic Thunderbolt Bridge discovery).
    public func setManualPeerHost(_ host: String?) {
        let trimmed = host?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        guard config.manualPeerHost != normalized else { return }
        let wasRunning = isRunning
        stop()
        config.manualPeerHost = normalized
        persist()
        if wasRunning { start() }
    }

    /// Explicit role override (`nil` = automatic). Restarts the engine to switch listener/connector mode.
    public func setRoleOverride(_ role: NodeRole?) {
        let wasRunning = isRunning
        stop()
        config.roleOverride = role
        persist()
        self.role = NodeRoleResolver.resolve(override: role, bridge: bridge, hostName: deps.hostName)
        if wasRunning { start() }
    }

    public func setRemoteOutputDevice(uid: String) async throws {
        let reply = try await requireControl().request(.setDevice(scope: .output, uid: uid))
        if case .state(let state) = reply { remoteState = state }
        scheduleAutoSync()
    }

    @discardableResult
    public func refreshRemoteDevices() async throws -> [AudioDeviceInfo] {
        let reply = try await requireControl().request(.listDevices)
        guard case .devices(let devices) = reply else { throw NDBusError("unexpected reply \(reply)") }
        remoteDevices = devices
        return devices
    }

    @discardableResult
    public func refreshRemoteVirtualMic() async throws -> VirtualMicSinkState {
        let reply = try await requireControl().request(.getVirtualMicStatus)
        guard case .virtualMicStatus(let state) = reply else { throw NDBusError("unexpected reply \(reply)") }
        remoteVirtualMic = state
        return state
    }

    @discardableResult
    public func refreshRemoteState() async throws -> RemoteNodeState {
        let reply = try await requireControl().request(.getState)
        guard case .state(let state) = reply else { throw NDBusError("unexpected reply \(reply)") }
        remoteState = state
        return state
    }

    /// Matches the Remote Mac's output sample rate to the Main Mac DAC (or vice versa) to avoid resampling.
    @discardableResult
    public func syncSampleRates() async throws -> SampleRatePlan {
        guard role == .controller else { throw NDBusError("sample rate sync runs on the controller") }
        let devices = try await refreshRemoteDevices()
        let state = try await refreshRemoteState()
        localDevices = deps.listDevices()
        guard let source = devices.first(where: { $0.uid == state.outputDeviceUID }) ?? devices.first(where: \.isDefaultOutput),
              let sink = resolvedDevice(config.outputDeviceUID, scope: .output) else {
            throw NDBusError("output devices unknown")
        }
        let plan = SampleRatePolicy.plan(sourceRate: source.nominalSampleRate, sourceSupported: source.availableSampleRates,
                                         sinkRate: sink.nominalSampleRate, sinkSupported: sink.availableSampleRates)
        switch plan {
        case .setSource(let rate):
            let reply = try await requireControl().request(.syncSampleRate(hz: rate))
            if case .error(_, let message) = reply { throw NDBusError(message) }
            if case .state(let updated) = reply { remoteState = updated }
        case .setSink(let rate):
            try deps.setOutputSampleRate(config.outputDeviceUID, rate)
            localDevices = deps.listDevices()
            reconcile()
        case .matched, .resample:
            break
        }
        lastSampleRatePlan = plan
        return plan
    }

    public var statistics: NDBusStatistics {
        var stats = NDBusStatistics()
        if let sender = outbound?.sender { stats.packetsSent = sender.packetsSent }
        if let receiver = playbackInbound?.receiver ?? micInbound?.receiver {
            stats.packetsReceived = receiver.packetsReceived
            stats.framesLost = receiver.framesLost
        }
        if let renderer = playbackInbound?.currentRenderer {
            stats.underruns = renderer.underrunCount
            stats.driftCorrectionPPM = renderer.currentCorrection * 1e6
            stats.passthroughFrames = renderer.passthroughFrames
            stats.reprimes = UInt64(renderer.reprimeCount)
        }
        stats.consumerDroppedFrames = (playbackInbound?.droppedFrames ?? 0) + (micInbound?.droppedFrames ?? 0)
        let integrity = checksumVerifier.status
        stats.verifiedChecksumWindows = integrity.verifiedWindows
        stats.mismatchedChecksumWindows = integrity.mismatchedWindows
        stats.lastVerifiedCRC32 = integrity.lastVerifiedCRC32
        return stats
    }

    /// Consumes and resets peak L/R output levels since the previous poll.
    public func consumeOutputPeakLevels() -> StereoPeakLevels {
        playbackInbound?.currentRenderer?.consumePeakLevels() ?? .zero
    }

    /// Builds a unified telemetry snapshot of the active audio signal path.
    public func currentSignalPath(passthroughActive: Bool, nowMs: UInt64 = monotonicMilliseconds()) -> AudioSignalPath {
        let stats = statistics
        let integrity = checksumVerifier.status
        let activeFormat = streamFormats[.remoteOutputToLocal]
        let isRouteActive = activeRoutes.contains(.remoteOutputToLocal)
        let peerSupportsChecksum = peerHello?.capabilities?.contains("checksum-v1") ?? false
        let isCRCVerified = integrity.isRecentlyVerified(nowMs: nowMs) && !integrity.hasRecentMismatch(nowMs: nowMs)

        let sourceDeviceName: String?
        let outputDeviceName: String?
        let outputSampleRate: Double?
        if role == .controller {
            let remoteDevice = remoteState?.outputDeviceUID.flatMap { uid in
                remoteDevices.first(where: { $0.uid == uid })
            } ?? remoteDevices.first(where: \.isDefaultOutput)
            sourceDeviceName = remoteDevice?.name ?? peerHello?.hostName
            let localOutput = resolvedDevice(config.outputDeviceUID, scope: .output)
            outputDeviceName = localOutput?.name
            outputSampleRate = playbackDevice?.sampleRate ?? localOutput?.nominalSampleRate
        } else {
            let localTapped = resolvedDevice(config.remoteOutputDeviceUID, scope: .output)
            sourceDeviceName = localTapped?.name ?? deps.hostName
            let remoteDevice = remoteState?.outputDeviceUID.flatMap { uid in
                remoteDevices.first(where: { $0.uid == uid })
            } ?? remoteDevices.first(where: \.isDefaultOutput)
            outputDeviceName = remoteDevice?.name ?? peerHello?.hostName
            outputSampleRate = remoteState?.sampleRate ?? remoteDevice?.nominalSampleRate
        }

        let sourceSampleRate = activeFormat?.sampleRate
        let sourceChannels = activeFormat?.channels ?? 2
        let bitDepth = 32
        let bitrateMbps = activeFormat.map { AudioSignalPath.bitrateMbps(sampleRate: $0.sampleRate, channels: $0.channels, bitDepth: bitDepth) }
        let volume = playbackInbound?.currentRenderer?.volume ?? config.volume
        let isVolumeBypassed = volume == 1.0
        let isSampleRateMatched: Bool
        if let src = sourceSampleRate, let out = outputSampleRate {
            isSampleRateMatched = abs(src - out) < 0.5
        } else {
            isSampleRateMatched = false
        }

        let hasRecentTransportIssue = transportIssueTracker.observe(
            framesLost: stats.framesLost,
            underruns: stats.underruns,
            nowMs: nowMs
        )

        let grade = AudioSignalPath.evaluateGrade(
            isActive: isRouteActive,
            hasActiveStreamFormat: activeFormat != nil,
            isVolumeBypassed: isVolumeBypassed,
            isSampleRateMatched: isSampleRateMatched,
            isPassthroughActive: passthroughActive,
            driftCorrectionPPM: stats.driftCorrectionPPM,
            framesLost: stats.framesLost,
            underruns: stats.underruns,
            integrity: integrity,
            nowMs: nowMs,
            hasRecentTransportIssue: hasRecentTransportIssue
        )

        return AudioSignalPath(
            grade: grade,
            sourceDeviceName: sourceDeviceName,
            sourceSampleRate: sourceSampleRate,
            sourceChannels: sourceChannels,
            bitDepth: bitDepth,
            bitrateMbps: bitrateMbps,
            rttMilliseconds: rttMilliseconds,
            framesLost: stats.framesLost,
            underruns: stats.underruns,
            volume: volume,
            isVolumeBypassed: isVolumeBypassed,
            isPassthroughActive: passthroughActive,
            driftCorrectionPPM: stats.driftCorrectionPPM,
            isSampleRateMatched: isSampleRateMatched,
            outputDeviceName: outputDeviceName,
            outputSampleRate: outputSampleRate,
            integrity: integrity,
            isCRCVerified: isCRCVerified,
            peerSupportsChecksum: peerSupportsChecksum,
            hasRecentTransportIssue: hasRecentTransportIssue
        )
    }

    public var localState: RemoteNodeState {
        let output = resolvedDevice(role == .agent ? config.remoteOutputDeviceUID : config.outputDeviceUID, scope: .output)
        return RemoteNodeState(
            role: role, masterEnabled: config.masterEnabled, remoteOutputToLocal: config.remoteOutputToLocal,
            muteRemoteSpeaker: config.muteRemoteSpeaker, localMicToRemote: config.localMicToRemote,
            sampleRate: role == .agent ? streamFormats[.remoteOutputToLocal]?.sampleRate ?? output?.nominalSampleRate
                                       : playbackDevice?.sampleRate ?? output?.nominalSampleRate,
            outputDeviceUID: output?.uid, inputDeviceUID: resolvedDevice(config.inputDeviceUID, scope: .input)?.uid)
    }

    func handleDeviceChange() {
        guard isRunning else { return }
        localDevices = deps.listDevices()
        reconcile()
        scheduleAutoSync()
        if role == .agent, initialSyncDone, isPeerValidated { control?.send(.state(localState)) }
    }

    // MARK: Config

    private func change(push: Bool = true, _ mutate: (inout NDBusConfig) -> Void) {
        mutate(&config)
        persist()
        reconcile()
        scheduleAutoSync()
        guard push, let control, isPeerValidated else { return }
        switch role {
        case .controller: pushDesiredState(to: control)
        case .agent where initialSyncDone: control.send(.localChange(localState))
        case .agent: break
        }
    }

    private func persist() {
        do { try deps.configStore.save(config) } catch { lastError = "config save: \(error)" }
    }

    private func pushDesiredState(to control: ControlChannel) {
        control.send(.applyState(localState))
    }

    private func requireControl() throws -> ControlChannel {
        guard let control, connectionState == .connected, isPeerValidated else { throw NDBusError("peer not connected") }
        return control
    }

    private func scheduleAutoSync() {
        guard role == .controller, config.sampleRateSync, config.masterEnabled, config.remoteOutputToLocal,
              isPeerValidated, !syncInFlight else { return }
        syncInFlight = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.syncInFlight = false }
            do { try await self.syncSampleRates() } catch { self.lastError = "sample rate sync: \(error)" }
        }
    }

    // MARK: Control Channel

    private var helloConflictPeer: DiscoveredPeer?

    private func clearPeer() {
        peerHost = nil
        peerHello = nil
        initialSyncDone = false
        rttMilliseconds = nil
        remoteState = nil
        checksumVerifier.reset()
        transportIssueTracker.reset()
    }

    private func controlStateChanged(_ state: ControlChannel.State) {
        connectionState = state
        guard state == .connected, let control else {
            clearPeer()
            updateConflictingPeer()
            reconcile()
            return
        }
        clearPeer()
        peerHost = control.remoteHost
        control.send(.hello(HelloInfo(nodeID: config.nodeID, role: role, hostName: deps.hostName, bridgeAddress: bridge?.localAddress)))
    }

    private func peerValidated(_ info: HelloInfo) {
        guard let control else { return }
        guard info.role == role.peer, info.protocolVersion == NDBusNetwork.protocolVersion, info.nodeID != config.nodeID else {
            if info.role == role && info.nodeID != config.nodeID, let host = peerHost {
                let conflict = DiscoveredPeer(nodeID: info.nodeID, role: info.role, hostName: info.hostName,
                                              address: host, controlPort: deps.ports.control, source: .beacon,
                                              lastSeenMs: monotonicMilliseconds())
                helloConflictPeer = conflict
                conflictingPeer = conflict
            }
            lastError = "peer rejected: role \(info.role.rawValue), protocol \(info.protocolVersion)"
            control.disconnectCurrent(reason: "hello rejected")
            return
        }
        peerHello = info
        helloConflictPeer = nil
        conflictingPeer = nil
        if let host = peerHost {
            playbackInbound.map { try? $0.receiver.setAllowedSource(host: host) }
            micInbound.map { try? $0.receiver.setAllowedSource(host: host) }
        }
        if role == .controller {
            pushDesiredState(to: control)
            scheduleAutoSync()
        }
        reconcile()
    }

    private func handle(_ envelope: ControlEnvelope) {
        guard let control else { return }
        if case .hello(let info) = envelope.message { return peerValidated(info) }
        guard isPeerValidated else { return }
        let reply = { (message: ControlMessage) -> Void in _ = control.send(message, replyTo: envelope.id) }
        switch envelope.message {
        case .hello:
            break
        case .state(let state):
            remoteState = state
            if role == .controller && envelope.replyTo == nil { scheduleAutoSync() }
        case .localChange(let state):
            remoteState = state
            if role == .controller { adoptRemoteChanges(state) }
        case .error(_, let message):
            lastError = "peer: \(message)"
        case .applyState(let desired):
            guard role == .agent, desired.role == .controller else { return reply(.error(code: "role", message: "applyState is controller -> agent")) }
            initialSyncDone = true
            applyRemote(reply) {
                $0.masterEnabled = desired.masterEnabled
                $0.remoteOutputToLocal = desired.remoteOutputToLocal
                $0.muteRemoteSpeaker = desired.muteRemoteSpeaker
                $0.localMicToRemote = desired.localMicToRemote
            }
        case .setMaster(let enabled):
            applyRemote(reply) { $0.masterEnabled = enabled }
        case .setRoute(let route, let enabled):
            applyRemote(reply) {
                switch route {
                case .remoteOutputToLocal: $0.remoteOutputToLocal = enabled
                case .localMicToRemote: $0.localMicToRemote = enabled
                }
            }
        case .setMuteRemoteSpeaker(let muted):
            applyRemote(reply) { $0.muteRemoteSpeaker = muted }
        case .setDevice(let scope, let uid):
            applyRemote(reply) {
                switch (self.role, scope) {
                case (.agent, .output): $0.remoteOutputDeviceUID = uid
                case (_, .input): $0.inputDeviceUID = uid
                case (.controller, .output): $0.outputDeviceUID = uid
                }
            }
        case .syncSampleRate(let hz):
            do {
                try deps.setOutputSampleRate(role == .agent ? config.remoteOutputDeviceUID : config.outputDeviceUID, hz)
                localDevices = deps.listDevices()
                reconcile()
                reply(.state(localState))
            } catch {
                reply(.error(code: "sampleRate", message: "\(error)"))
            }
        case .listDevices:
            localDevices = deps.listDevices()
            reply(.devices(localDevices))
        case .devices(let devices):
            remoteDevices = devices
        case .getVirtualMicStatus:
            reply(.virtualMicStatus(deps.virtualMicSink.state))
        case .virtualMicStatus(let state):
            remoteVirtualMic = state
        case .getState:
            reply(.state(localState))
        case .streamChecksum(let checksum):
            checksumVerifier.recordRemote(checksum)
        case .ping, .pong, .ack:
            break
        }
    }

    private func applyRemote(_ reply: (ControlMessage) -> Void, _ mutate: (inout NDBusConfig) -> Void) {
        mutate(&config)
        persist()
        reconcile()
        reply(.state(localState))
    }

    private func adoptRemoteChanges(_ state: RemoteNodeState) {
        guard state.role == .agent else { return }
        var updated = config
        updated.masterEnabled = state.masterEnabled
        updated.remoteOutputToLocal = state.remoteOutputToLocal
        updated.muteRemoteSpeaker = state.muteRemoteSpeaker
        updated.localMicToRemote = state.localMicToRemote
        guard updated != config else { return }
        config = updated
        persist()
        reconcile()
    }

    // MARK: Discovery & Connectivity

    private func updateConflictingPeer() {
        guard !isPeerValidated else {
            helloConflictPeer = nil
            conflictingPeer = nil
            return
        }
        if discoveredPeers.contains(where: { $0.role == role.peer }) {
            helloConflictPeer = nil
            conflictingPeer = nil
        } else {
            conflictingPeer = discoveredPeers.first(where: { $0.role == role }) ?? helloConflictPeer
        }
    }

    private func peersChanged(_ peers: [DiscoveredPeer]) {
        discoveredPeers = peers
        updateConflictingPeer()
        guard role == .controller, effectiveManualPeerHost == nil,
              let agent = peers.first(where: { $0.role == .agent }) else { return }
        if let control {
            control.updateTarget(host: agent.address, port: agent.controlPort)
        } else {
            makeControlChannel()
        }
    }

    func connectivityChanged(_ reason: ConnectivityMonitor.Reason) {
        guard isRunning else { return }
        bridge = deps.bridgeProvider()
        try? discovery?.restart()
        if bindHost != controlBindHost || control == nil {
            clearPeer()
            connectionState = .idle
            makeControlChannel()
            reconcile()
        } else {
            control?.reconnectNow()
        }
        if reason == .didWake {
            restartEpoch += 1
            handleDeviceChange()
        }
    }

    // MARK: Pipelines

    private func resolvedDevice(_ uid: String?, scope: DeviceScope) -> AudioDeviceInfo? {
        if let uid, let device = localDevices.first(where: { $0.uid == uid }) { return device }
        return localDevices.first(where: { scope == .output ? $0.isDefaultOutput : $0.isDefaultInput })
    }

    private func signature(of device: AudioDeviceInfo?) -> String {
        device.map { "\($0.uid)@\($0.nominalSampleRate)" } ?? "none"
    }

    private func reconcile() {
        guard isRunning else { return }
        let master = config.masterEnabled && isPeerValidated && (role == .controller || initialSyncDone)
        let preset = config.bufferPreset
        let peer = peerHost ?? ""
        switch role {
        case .controller:
            let output = resolvedDevice(config.outputDeviceUID, scope: .output)
            ensurePlaybackInbound(signature: master && config.remoteOutputToLocal
                ? "\(peer)|bind=\(bindHost ?? "*")|out=\(signature(of: output))|\(preset)|\(restartEpoch)" : nil, outputUID: output?.uid)
            let input = resolvedDevice(config.inputDeviceUID, scope: .input)
            ensureOutbound(route: .localMicToRemote, signature: master && config.localMicToRemote
                ? "\(peer)|in=\(signature(of: input))|\(preset)|\(restartEpoch)" : nil) {
                deps.makeMicrophoneCapture(.init(deviceUID: input?.uid, preset: preset))
            }
        case .agent:
            ensureMicInbound(signature: master && config.localMicToRemote ? "\(peer)|bind=\(bindHost ?? "*")|mic" : nil)
            let tapped = resolvedDevice(config.remoteOutputDeviceUID, scope: .output)
            ensureOutbound(route: .remoteOutputToLocal, signature: master && config.remoteOutputToLocal && tapped != nil
                ? "\(peer)|mute=\(config.muteRemoteSpeaker)|out=\(signature(of: tapped))|\(preset)|\(restartEpoch)" : nil) {
                deps.makeSystemCapture(SystemCaptureSettings(muteLocalSpeaker: config.muteRemoteSpeaker,
                                                             outputDeviceUID: tapped?.uid, preset: preset))
            }
        }
        refreshActiveRoutes()
        observeInUseDevices()
    }

    private func refreshActiveRoutes() {
        var active = Set<AudioRoute>()
        if let outbound { active.insert(outbound.route) }
        if playbackInbound != nil && playbackDevice != nil { active.insert(.remoteOutputToLocal) }
        if micInbound != nil { active.insert(.localMicToRemote) }
        activeRoutes = active
    }

    private func observeInUseDevices() {
        guard deps.observeSystem else { return }
        let devices: [AudioDeviceInfo?] = role == .controller
            ? [resolvedDevice(config.outputDeviceUID, scope: .output), resolvedDevice(config.inputDeviceUID, scope: .input)]
            : [resolvedDevice(config.remoteOutputDeviceUID, scope: .output)]
        deviceManager.observeDevices(Set(devices.compactMap { $0?.id })) { [weak self] in
            MainActor.assumeIsolated { self?.handleDeviceChange() }
        }
    }

    private func ensureOutbound(route: AudioRoute, signature: String?, makeCapture: () -> any AudioCaptureSource) {
        guard outbound?.signature != signature else { return }
        outbound?.stop()
        outbound = nil
        streamFormats[route] = nil
        guard let signature, let host = peerHost else { return }
        let port = route == .remoteOutputToLocal ? deps.ports.pcmRemoteOutputToLocal : deps.ports.pcmLocalMicToRemote
        let onChecksum: (@Sendable (StreamChecksum) -> Void)?
        if route == .remoteOutputToLocal {
            onChecksum = { [weak self] checksum in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self,
                              self.peerHello?.capabilities?.contains("checksum-v1") == true else { return }
                        self.control?.send(.streamChecksum(checksum))
                    }
                }
            }
        } else {
            onChecksum = nil
        }
        do {
            let pipeline = try OutboundRoute(route: route, signature: signature, capture: makeCapture(),
                                             host: host, port: port, onChecksum: onChecksum)
            outbound = pipeline
            streamFormats[route] = pipeline.format
            routeErrors[route] = nil
        } catch {
            routeErrors[route] = "\(error)"
            lastError = "\(route.rawValue): \(error)"
        }
    }

    private func ensurePlaybackInbound(signature: String?, outputUID: String?) {
        guard playbackInbound?.signature != signature else { return }
        playbackInbound?.stop()
        playbackInbound = nil
        playbackDevice?.stop()
        playbackDevice = nil
        streamFormats[.remoteOutputToLocal] = nil
        checksumVerifier.reset()
        transportIssueTracker.reset()
        guard let signature else { return }
        do {
            playbackInbound = try PlaybackInbound(signature: signature, port: deps.ports.pcmRemoteOutputToLocal,
                                                  bindAddress: bindHost ?? "0.0.0.0", allowedSource: peerHost,
                                                  checksumVerifier: checksumVerifier) { [weak self] format in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.rebuildPlayback(for: format, signature: signature, outputUID: outputUID) }
                }
            }
        } catch {
            routeErrors[.remoteOutputToLocal] = "\(error)"
            lastError = "receive \(AudioRoute.remoteOutputToLocal.rawValue): \(error)"
        }
    }

    private func rebuildPlayback(for format: PCMFormat, signature: String, outputUID: String?) {
        guard let inbound = playbackInbound, inbound.signature == signature else { return }
        playbackDevice?.stop()
        playbackDevice = nil
        checksumVerifier.reset()
        transportIssueTracker.reset()
        do {
            let device = try deps.makePlayback(outputUID, config.bufferPreset)
            guard PCMPacket.sampleRateRange.contains(format.sampleRate), PCMPacket.sampleRateRange.contains(device.sampleRate) else {
                throw NDBusError("sample rate outside \(PCMPacket.sampleRateRange): stream \(format.sampleRate), device \(device.sampleRate)")
            }
            let renderer = OutputRenderer(sourceFormat: format, outputSampleRate: device.sampleRate, preset: config.bufferPreset,
                                          expectedBlockFrames: max(1, device.bufferFrames), tuning: deps.driftTuning)
            renderer.volume = config.volume
            try device.start(renderer)
            inbound.install(renderer)
            playbackDevice = device
            streamFormats[.remoteOutputToLocal] = format
            routeErrors[.remoteOutputToLocal] = nil
            scheduleAutoSync()
        } catch {
            inbound.playbackFailed()
            routeErrors[.remoteOutputToLocal] = "playback: \(error)"
            lastError = "playback: \(error)"
        }
        refreshActiveRoutes()
    }

    private func ensureMicInbound(signature: String?) {
        guard micInbound?.signature != signature else { return }
        micInbound?.stop()
        micInbound = nil
        guard let signature else { return }
        do {
            micInbound = try VirtualMicInbound(signature: signature, port: deps.ports.pcmLocalMicToRemote,
                                               bindAddress: bindHost ?? "0.0.0.0", allowedSource: peerHost,
                                               sink: deps.virtualMicSink) { [weak self] message in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.micInbound?.signature == signature else { return }
                        self.routeErrors[.localMicToRemote] = message
                        if let message {
                            self.lastError = "virtual mic: \(message)"
                        }
                    }
                }
            }
            routeErrors[.localMicToRemote] = nil
        } catch {
            routeErrors[.localMicToRemote] = "\(error)"
            lastError = "receive \(AudioRoute.localMicToRemote.rawValue): \(error)"
        }
    }

    private func stopPipelines() {
        outbound?.stop()
        outbound = nil
        playbackInbound?.stop()
        playbackInbound = nil
        playbackDevice?.stop()
        playbackDevice = nil
        micInbound?.stop()
        micInbound = nil
        streamFormats = [:]
        checksumVerifier.reset()
        transportIssueTracker.reset()
    }
}
