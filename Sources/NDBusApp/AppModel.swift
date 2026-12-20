import AppKit
import Foundation
import Observation
import NDBusCore
import NDBusVirtualMic

/// Thin observable facade connecting `PanelView` to `NDBusEngine`.
@MainActor
@Observable
final class AppModel {
    @ObservationIgnored let engine: NDBusEngine?
    @ObservationIgnored private let launchAgent: any LaunchAgentManaging
    @ObservationIgnored private let virtualMicState: () -> VirtualMicSinkState
    @ObservationIgnored private let driverInstaller: DriverInstaller
    @ObservationIgnored private var previewSnapshot: PanelSnapshot?
    @ObservationIgnored private let configStore: NDBusConfigStore?
    @ObservationIgnored private var passthroughSample: (time: Date, frames: UInt64, active: Bool) = (.distantPast, 0, false)
    @ObservationIgnored nonisolated(unsafe) private var terminateObserver: (any NSObjectProtocol)?
    @ObservationIgnored var onOpenSetupGuide: (() -> Void)?

    private(set) var launchAtLogin: Bool
    private(set) var actionError: String?
    private(set) var isInstallingDriver = false
    private(set) var driverInstallMessage: String?
    private(set) var driverInstallFailed = false

    init(engine: NDBusEngine?, launchAgent: any LaunchAgentManaging,
         configStore: NDBusConfigStore? = nil,
         driverInstaller: DriverInstaller = DriverInstaller(),
         virtualMicState: @escaping () -> VirtualMicSinkState = { VirtualMicBackendFactory.detectStatus().sinkState }) {
        self.engine = engine
        self.configStore = configStore
        self.launchAgent = launchAgent
        self.driverInstaller = driverInstaller
        self.virtualMicState = virtualMicState
        launchAtLogin = launchAgent.isEnabled
    }

    deinit {
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
    }

    static func live() -> AppModel {
        let sink = VirtualMicBackendFactory.makeDefault()
        let store = NDBusConfigStore(fileURL: AppPaths.configURL)
        let deps = NDBusEngineDependencies(configStore: store, virtualMicSink: sink)
        let agent = FileLaunchAgent(plistURL: AppPaths.launchAgentURL, appPath: AppPaths.appPath,
                                    launchctl: AppPaths.sandboxRoot == nil ? SystemCommand.run : nil)
        let model = AppModel(engine: NDBusEngine(dependencies: deps), launchAgent: agent, configStore: store, virtualMicState: { sink.state })
        model.terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak model] _ in
            MainActor.assumeIsolated { model?.engine?.stop() }
        }
        return model
    }

    static func preview(_ snapshot: PanelSnapshot) -> AppModel {
        let model = AppModel(engine: nil, launchAgent: FileLaunchAgent(plistURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("ndbus-preview.plist"), appPath: AppPaths.appPath))
        model.previewSnapshot = snapshot
        return model
    }

    func start() { engine?.start() }

    private var currentL10n: L10n {
        if let previewSnapshot { return previewSnapshot.l10n }
        return L10n(languageOverride: engine?.config.languageOverride)
    }

    // MARK: Snapshot

    var snapshot: PanelSnapshot {
        if let previewSnapshot { return previewSnapshot }
        guard let engine else { return PanelSnapshot() }
        let config = engine.config
        let l10n = L10n(languageOverride: config.languageOverride)
        let connected = engine.connectionState == .connected && engine.isPeerValidated
        let stats = engine.statistics
        let isController = engine.role == .controller
        let sinkState = virtualMicState()

        var snap = PanelSnapshot()
        snap.role = engine.role
        snap.roleOverride = config.roleOverride
        snap.languageOverride = config.languageOverride
        snap.l10n = l10n
        snap.masterEnabled = config.masterEnabled
        snap.connected = connected
        snap.peerName = connected ? engine.peerHello?.hostName : nil
        snap.conflictingPeerName = connected ? nil : engine.conflictingPeer?.hostName
        snap.bridgeSummary = engine.bridge.map { "\($0.interfaceName) · \($0.localAddress)" }
        snap.manualPeerHost = config.manualPeerHost
        snap.rtt = engine.rttMilliseconds
        snap.listenRoute = config.remoteOutputToLocal
        snap.micRoute = config.localMicToRemote
        snap.volume = Double(config.volume)
        snap.outputDevices = engine.localDevices.filter { $0.outputChannels > 0 }.map { DeviceChoice(uid: $0.uid, name: $0.name) }
        snap.selectedOutputUID = config.outputDeviceUID
        snap.inputDevices = engine.localDevices.filter { $0.inputChannels > 0 }.map { DeviceChoice(uid: $0.uid, name: $0.name) }
        snap.selectedInputUID = config.inputDeviceUID
        if connected {
            snap.captureDevices = engine.remoteDevices.filter { $0.outputChannels > 0 }.map { DeviceChoice(uid: $0.uid, name: $0.name) }
            snap.selectedCaptureUID = engine.remoteState?.outputDeviceUID ?? engine.remoteDevices.first(where: \.isDefaultOutput)?.uid
        }
        snap.muteRemoteSpeaker = config.muteRemoteSpeaker
        snap.voiceProcessing = config.voiceProcessingEnabled
        snap.bufferPreset = config.bufferPreset
        snap.sampleRateSync = config.sampleRateSync
        snap.launchAtLogin = launchAtLogin
        snap.hasCompletedSetup = config.hasCompletedSetup
        snap.canInstallEmbeddedDriver = driverInstaller.canInstall
        snap.isInstallingDriver = isInstallingDriver
        snap.driverInstallMessage = driverInstallMessage
        snap.driverInstallFailed = driverInstallFailed

        let micState: VirtualMicSinkState? = isController ? (connected ? engine.remoteVirtualMic : nil) : sinkState
        if let micState {
            snap.virtualMic = .make(backend: micState.backend, isReady: micState.isReady)
            snap.virtualMicStreaming = micState.isStreaming && micState.isReady
        }

        let playbackFormat = isController ? engine.streamFormats[.remoteOutputToLocal] : nil
        let format: PCMFormat?
        if isController {
            format = playbackFormat ?? engine.streamFormats[.localMicToRemote]
        } else {
            format = engine.streamFormats[.remoteOutputToLocal] ?? (sinkState.isStreaming ? sinkState.format : nil)
        }
        let micFormat = isController && playbackFormat != nil ? engine.streamFormats[.localMicToRemote] : nil
        snap.qualityLine = Wording.quality(masterEnabled: config.masterEnabled, format: format, rtt: engine.rttMilliseconds,
                                           underruns: playbackFormat == nil ? nil : stats.underruns,
                                           passthrough: playbackFormat != nil && snap.isOriginalSound && isPassingThrough(stats.passthroughFrames),
                                           micFormat: micFormat, l10n: l10n)

        var errors: [String] = []
        if let saveError = saveFailureText(engine, l10n: l10n) { errors.append(saveError) }
        errors += engine.routeErrors.sorted { $0.key.rawValue < $1.key.rawValue }.map(\.value)
        if let actionError { errors.insert(actionError, at: 0) }
        if errors.isEmpty, !connected, engine.conflictingPeer == nil,
           let last = engine.lastError, !last.hasPrefix("config save") {
            errors.append(last)
        }
        snap.lastError = errors.isEmpty ? nil : errors.joined(separator: "\n")
        return snap
    }

    // MARK: Actions

    func setMaster(_ on: Bool) { engine?.setMasterEnabled(on) }
    func setListen(_ on: Bool) { engine?.setRoute(.remoteOutputToLocal, enabled: on) }
    func setMic(_ on: Bool) {
        engine?.setRoute(.localMicToRemote, enabled: on)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            self?.refreshVirtualMic()
        }
    }
    func setVolume(_ value: Double) { engine?.setVolume(Float((min(1, max(0, value)) * 100).rounded() / 100)) }
    func setOutputDevice(_ uid: String?) { engine?.setOutputDevice(uid: uid) }
    func setInputDevice(_ uid: String?) { engine?.setInputDevice(uid: uid) }
    func setMuteRemoteSpeaker(_ on: Bool) { engine?.setMuteRemoteSpeaker(on) }
    func setVoiceProcessing(_ on: Bool) { engine?.setVoiceProcessing(on) }
    func setBufferPreset(_ preset: BufferPreset) { engine?.setBufferPreset(preset) }
    func setSampleRateSync(_ on: Bool) { engine?.setSampleRateSync(on) }
    func setRole(_ role: NodeRole?) { engine?.setRoleOverride(role) }
    func setLanguage(_ code: String?) { engine?.setLanguageOverride(code) }
    func setManualPeerHost(_ host: String?) { engine?.setManualPeerHost(host) }

    var shouldAutoShowSetupGuide: Bool {
        !(engine?.config.hasCompletedSetup ?? true)
    }

    func markSetupCompleted(_ completed: Bool = true) {
        engine?.setHasCompletedSetup(completed)
    }

    func openSetupGuide() {
        if let onOpenSetupGuide {
            onOpenSetupGuide()
        } else {
            SetupWindowController.shared.show(model: self)
        }
    }

    func installVirtualMicDriver() {
        guard !isInstallingDriver else { return }
        let l10n = currentL10n
        let installer = driverInstaller
        isInstallingDriver = true
        driverInstallFailed = false
        driverInstallMessage = nil
        Task.detached(priority: .userInitiated) {
            let outcome = installer.install(languageCode: l10n.languageCode)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isInstallingDriver = false
                switch outcome {
                case .installed:
                    self.driverInstallFailed = false
                    self.driverInstallMessage = l10n.string("setup.driver_installed")
                    self.engine?.refreshLocalDevices()
                case .cancelled:
                    self.driverInstallFailed = false
                    self.driverInstallMessage = nil
                case .missingBundle:
                    self.driverInstallFailed = true
                    self.driverInstallMessage = l10n.string("setup.driver_missing_bundle")
                case .invalidSignature:
                    self.driverInstallFailed = true
                    self.driverInstallMessage = l10n.string("setup.driver_invalid_signature")
                case .failed(let detail):
                    self.driverInstallFailed = true
                    self.driverInstallMessage = l10n.format("setup.driver_install_failed", detail)
                }
            }
        }
    }

    func setCaptureDevice(_ uid: String?) {
        guard let uid else { return }
        run { try await $0.setRemoteOutputDevice(uid: uid) }
    }

    func syncNow() {
        run { _ = try await $0.syncSampleRates() }
    }

    func reconnect() {
        guard let engine else { return }
        engine.stop()
        engine.start()
    }

    func refresh() {
        launchAtLogin = launchAgent.isEnabled
        guard let engine, engine.role == .controller, engine.isPeerValidated else { return }
        run { engine in
            _ = try await engine.refreshRemoteDevices()
            _ = try await engine.refreshRemoteState()
            _ = try await engine.refreshRemoteVirtualMic()
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        let l10n = currentL10n
        do {
            if on { try launchAgent.enable() } else { try launchAgent.disable() }
            actionError = nil
        } catch is LaunchAgentDeferredError {
            actionError = l10n.string("error.launchd_deferred")
        } catch {
            let message = (error as? NDBusError)?.message ?? error.localizedDescription
            actionError = l10n.format("error.launch_at_login_failed", message)
        }
        launchAtLogin = launchAgent.isEnabled
    }

    func quit() {
        engine?.stop()
        NSApplication.shared.terminate(nil)
    }

    private func saveFailureText(_ engine: NDBusEngine, l10n: L10n) -> String? {
        guard let configStore else { return nil }
        var saved = configStore.load()
        saved.nodeID = engine.config.nodeID
        return saved == engine.config ? nil : l10n.string("error.config_save_failed")
    }

    private func isPassingThrough(_ frames: UInt64) -> Bool {
        let now = Date()
        if now.timeIntervalSince(passthroughSample.time) >= 1 {
            passthroughSample = (now, frames, frames > passthroughSample.frames)
        }
        return passthroughSample.active
    }

    func refreshVirtualMic() {
        guard let engine, engine.role == .controller, engine.isPeerValidated else { return }
        Task { @MainActor in _ = try? await engine.refreshRemoteVirtualMic() }
    }

    private func run(_ work: @escaping @MainActor (NDBusEngine) async throws -> Void) {
        guard let engine else { return }
        Task { @MainActor [weak self] in
            do { try await work(engine); self?.actionError = nil } catch { self?.actionError = "\(error)" }
        }
    }
}
