import XCTest
import NDBusCore
import NDBusVirtualMic
@testable import NDBusApp

@MainActor
final class AppModelTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ndbus-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private var configURL: URL { dir.appendingPathComponent("config.json") }

    private func device(_ name: String, input: Int = 0, output: Int = 2, defaultIn: Bool = false, defaultOut: Bool = false) -> AudioDeviceInfo {
        AudioDeviceInfo(id: UInt32(abs(name.hashValue % 10_000)), uid: "uid-\(name)", name: name, manufacturer: "", nominalSampleRate: 48_000,
                        availableSampleRates: [48_000], inputChannels: input, outputChannels: output,
                        isDefaultInput: defaultIn, isDefaultOutput: defaultOut, transportType: 0)
    }

    private let noMic = VirtualMicSinkState(backend: "none", isReady: false, isStreaming: false, format: nil, detail: "")

    private func makeModel(role: NodeRole = .controller, language: String = "en", devices: [AudioDeviceInfo] = [],
                           mic: VirtualMicSinkState? = nil, agentURL: URL? = nil) -> (AppModel, FileLaunchAgent) {
        let store = NDBusConfigStore(fileURL: configURL)
        _ = try? store.update {
            $0.roleOverride = role
            $0.languageOverride = language
        }
        var deps = NDBusEngineDependencies(configStore: store)
        deps.enableDiscovery = false
        deps.observeSystem = false
        deps.bridgeProvider = { nil }
        deps.listDevices = { devices }
        deps.ports = .init(control: 48_910, pcmRemoteOutputToLocal: 48_911, pcmLocalMicToRemote: 48_912, discovery: 48_913)
        let agent = FileLaunchAgent(plistURL: agentURL ?? dir.appendingPathComponent("LaunchAgents/a.plist"), appPath: "/Applications/NDBus.app")
        let micState = mic ?? noMic
        let model = AppModel(engine: NDBusEngine(dependencies: deps), launchAgent: agent, configStore: store, virtualMicState: { micState })
        return (model, agent)
    }

    func testDefaultsAreOriginalSound() {
        let (model, _) = makeModel()
        let s = model.snapshot
        XCTAssertTrue(s.sampleRateSync)
        XCTAssertEqual(s.bufferPreset, .hifiStable)
        XCTAssertTrue(s.isOriginalSound)
        XCTAssertEqual(s.volume, 1)
        XCTAssertFalse(s.muteRemoteSpeaker)
        XCTAssertFalse(s.masterEnabled)
        XCTAssertEqual(s.menuBar.text, "OFF")
    }

    func testMasterToggleSwitchesMenuBarAndPersists() throws {
        let (model, _) = makeModel(language: "en")
        model.setMaster(true)
        XCTAssertEqual(model.snapshot.menuBar.text, "Wait")
        XCTAssertTrue(NDBusConfigStore(fileURL: configURL).load().masterEnabled)
        model.setMaster(false)
        XCTAssertEqual(model.snapshot.menuBar, MenuBarStatus(symbol: "waveform.slash", text: "OFF"))
        XCTAssertFalse(NDBusConfigStore(fileURL: configURL).load().masterEnabled)
    }

    func testLastStateIsRestoredOnNextLaunch() throws {
        let (first, _) = makeModel()
        first.setMaster(true)
        first.setVolume(0.5)
        first.setBufferPreset(.lowLatency)
        first.setLanguage("ja")
        let (second, _) = makeModel(language: "ja")
        let s = second.snapshot
        XCTAssertTrue(s.masterEnabled)
        XCTAssertEqual(s.volume, 0.5)
        XCTAssertEqual(s.bufferPreset, .lowLatency)
        XCTAssertEqual(s.l10n.languageCode, "ja")
    }

    func testVolumeBadgeAndOneClickRestore() {
        let (model, _) = makeModel()
        model.setVolume(0.8)
        XCTAssertFalse(model.snapshot.isOriginalSound)
        model.setVolume(1)
        XCTAssertTrue(model.snapshot.isOriginalSound)
    }

    func testRoutesAndOptionsReachEngineConfig() {
        let (model, _) = makeModel()
        model.setListen(false)
        model.setMic(true)
        model.setMuteRemoteSpeaker(true)
        model.setSampleRateSync(false)
        let s = model.snapshot
        XCTAssertFalse(s.listenRoute)
        XCTAssertTrue(s.micRoute)
        XCTAssertTrue(s.muteRemoteSpeaker)
        XCTAssertFalse(s.sampleRateSync)
    }

    func testLaunchAtLoginSwitchWritesAndRemovesPlist() {
        let (model, agent) = makeModel()
        XCTAssertFalse(model.snapshot.launchAtLogin)
        model.setLaunchAtLogin(true)
        XCTAssertTrue(agent.isEnabled)
        XCTAssertTrue(model.snapshot.launchAtLogin)
        model.setLaunchAtLogin(false)
        XCTAssertFalse(agent.isEnabled)
        XCTAssertFalse(model.snapshot.launchAtLogin)
    }

    func testDeviceListsAndDefaultSelectionAfterStart() {
        let devices = [device("USB Hi-Fi DAC", defaultOut: true), device("Mac Speakers"), device("Studio Mic", input: 1, output: 0, defaultIn: true)]
        let (model, _) = makeModel(devices: devices)
        model.start()
        defer { model.engine?.stop() }
        let s = model.snapshot
        XCTAssertEqual(s.outputDevices.map(\.name), ["USB Hi-Fi DAC", "Mac Speakers"])
        XCTAssertEqual(s.inputDevices.map(\.name), ["Studio Mic"])
        XCTAssertNil(s.selectedOutputUID)
        XCTAssertNil(s.selectedInputUID)
        model.setOutputDevice("uid-Mac Speakers")
        XCTAssertEqual(model.snapshot.selectedOutputUID, "uid-Mac Speakers")
    }

    func testAgentRoleUsesLocalVirtualMicStatus() {
        let (model, _) = makeModel(role: .agent, language: "en")
        let s = model.snapshot
        XCTAssertEqual(s.role, .agent)
        XCTAssertEqual(s.virtualMic, .missing)
        XCTAssertEqual(s.connectionText, "Paused (OFF)")
    }

    func testPreviewModelIgnoresActions() {
        var snap = PanelSnapshot()
        snap.l10n = L10n(languageOverride: "en")
        snap.masterEnabled = false
        let model = AppModel.preview(snap)
        model.setMaster(true)
        XCTAssertFalse(model.snapshot.masterEnabled)
        XCTAssertEqual(model.snapshot.menuBar.text, "OFF")
    }

    func testDeviceSelectionKeepsSystemDefaultAndMissingDevice() {
        let devices = [device("USB Hi-Fi DAC", defaultOut: true)]
        let (model, _) = makeModel(devices: devices)
        model.start()
        defer { model.engine?.stop() }
        XCTAssertNil(model.snapshot.selectedOutputUID)
        model.setOutputDevice("uid-removed-device")
        XCTAssertEqual(model.snapshot.selectedOutputUID, "uid-removed-device")
        XCTAssertFalse(model.snapshot.outputDevices.contains { $0.uid == "uid-removed-device" })
        model.setOutputDevice(nil)
        XCTAssertNil(model.snapshot.selectedOutputUID)
    }

    func testRemoteValuesAreClearedWhenNotConnected() {
        let (model, _) = makeModel()
        model.start()
        defer { model.engine?.stop() }
        let s = model.snapshot
        XCTAssertFalse(s.connected)
        XCTAssertTrue(s.captureDevices.isEmpty)
        XCTAssertEqual(s.virtualMic, .unknown)
        XCTAssertFalse(s.virtualMicStreaming)
    }

    func testAgentShowsInjectedSinkStateAndMicOnlyFormat() {
        let state = VirtualMicSinkState(backend: "halDriver", isReady: true, isStreaming: true,
                                        format: PCMFormat(sampleRate: 96_000, channels: 2), detail: "")
        let (model, _) = makeModel(role: .agent, language: "en", mic: state)
        model.setMaster(true)
        let s = model.snapshot
        XCTAssertEqual(s.virtualMic, .ndbusMic)
        XCTAssertTrue(s.virtualMicStreaming)
        XCTAssertEqual(s.qualityLine, "96 kHz · 2ch · 32-bit Float PCM")
    }

    func testVolumeIsRoundedToWholePercent() {
        let (model, _) = makeModel()
        model.setVolume(0.994)
        XCTAssertEqual(model.snapshot.volume, 0.99, accuracy: 1e-6)
        XCTAssertFalse(model.snapshot.isOriginalSound)
        model.setVolume(2)
        XCTAssertTrue(model.snapshot.isOriginalSound)
    }

    func testNonExactVolumeInConfigIsNotOriginalSound() throws {
        _ = try NDBusConfigStore(fileURL: configURL).update { $0.volume = 0.9995 }
        let (model, _) = makeModel()
        XCTAssertFalse(model.snapshot.isOriginalSound)
        XCTAssertEqual(Int((model.snapshot.volume * 100).rounded(.down)), 99)
    }

    func testLaunchAgentFailureShowsErrorThenClears() throws {
        let blocker = dir.appendingPathComponent("file")
        try Data().write(to: blocker)
        let (model, _) = makeModel(agentURL: blocker.appendingPathComponent("sub/a.plist"))
        model.setLaunchAtLogin(true)
        XCTAssertNotNil(model.snapshot.lastError)
        XCTAssertFalse(model.snapshot.launchAtLogin)
        let (ok, _) = makeModel()
        ok.setLaunchAtLogin(true)
        XCTAssertNil(ok.snapshot.lastError)
    }

    func testLaunchAtLoginIgnoresInvalidPlist() throws {
        let url = dir.appendingPathComponent("LaunchAgents/a.plist")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: url)
        let (model, _) = makeModel(agentURL: url)
        XCTAssertFalse(model.snapshot.launchAtLogin)
    }

    func testSaveFailureIsShownAndClearsWhenSavingWorksAgain() throws {
        let (model, _) = makeModel(language: "en")
        model.setMaster(true)
        XCTAssertNil(model.snapshot.lastError)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        model.setMaster(false)
        XCTAssertFalse(model.snapshot.masterEnabled)
        let shown = try XCTUnwrap(model.snapshot.lastError)
        XCTAssertTrue(shown.contains("Could not save settings"), shown)
        XCTAssertTrue(NDBusConfigStore(fileURL: configURL).load().masterEnabled)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        model.setMaster(false)
        XCTAssertNil(model.snapshot.lastError)
    }

    func testLaunchctlFailureIsReportedButPlistStaysForNextLogin() throws {
        let url = dir.appendingPathComponent("LaunchAgents/a.plist")
        let agent = FileLaunchAgent(plistURL: url, appPath: "/Applications/NDBus.app") { _, args in args.first == "bootstrap" ? 5 : 0 }
        var snap = PanelSnapshot()
        snap.l10n = L10n(languageOverride: "en")
        let model = AppModel(engine: nil, launchAgent: agent)
        model.setLaunchAtLogin(true)
        XCTAssertTrue(agent.isEnabled)
        XCTAssertNotNil(model.actionError)
    }

    func testQualityLineShowsBothStreamsWhenBothRun() {
        let hi = PCMFormat(sampleRate: 96_000, channels: 2)
        let line = Wording.quality(masterEnabled: true, format: hi, rtt: nil, underruns: 0, passthrough: false,
                                   micFormat: PCMFormat(sampleRate: 48_000, channels: 1), l10n: L10n(languageOverride: "en"))
        XCTAssertTrue(line.hasSuffix("Underruns 0 · Mic 48 kHz 1ch"), line)
    }

    func testSaveFailureFromChangeNotMadeInThisWindowIsAlsoShown() throws {
        let (model, _) = makeModel(language: "en")
        let engine = try XCTUnwrap(model.engine)
        engine.setMasterEnabled(true)
        XCTAssertNil(model.snapshot.lastError)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        engine.setMasterEnabled(false)
        XCTAssertTrue(model.snapshot.lastError?.contains("Could not save settings") == true)
    }

    func testFreshInstallWithoutConfigFileShowsNoSaveError() throws {
        let store = NDBusConfigStore(fileURL: dir.appendingPathComponent("none/config.json"))
        let model = AppModel(engine: NDBusEngine(dependencies: NDBusEngineDependencies(configStore: store)),
                             launchAgent: FileLaunchAgent(plistURL: dir.appendingPathComponent("a.plist"), appPath: "/x"),
                             configStore: store)
        XCTAssertNil(model.snapshot.lastError)
    }

    func testAgentOffThatControllerCannotSaveShowsWarningAndClearsAfterRecovery() async throws {
        let base = UInt16.random(in: 30_000...45_000)
        let ports = NDBusEngineDependencies.Ports(control: base, pcmRemoteOutputToLocal: base + 1,
                                                         pcmLocalMicToRemote: base + 2, discovery: base + 3)
        let controllerDir = dir.appendingPathComponent("controller"), agentDir = dir.appendingPathComponent("agent")
        let controllerStore = NDBusConfigStore(fileURL: controllerDir.appendingPathComponent("config.json"))
        let agentStore = NDBusConfigStore(fileURL: agentDir.appendingPathComponent("config.json"))
        _ = try controllerStore.update {
            $0.roleOverride = .controller; $0.masterEnabled = true; $0.languageOverride = "en"
            $0.remoteOutputToLocal = false; $0.localMicToRemote = false
        }
        _ = try agentStore.update {
            $0.roleOverride = .agent; $0.remoteOutputToLocal = false; $0.localMicToRemote = false
        }

        func engine(_ store: NDBusConfigStore, controller: Bool) -> NDBusEngine {
            var deps = NDBusEngineDependencies(configStore: store)
            deps.enableDiscovery = false
            deps.observeSystem = false
            deps.bridgeProvider = { nil }
            deps.listDevices = { [] }
            deps.ports = ports
            if controller { deps.fixedPeerHost = "127.0.0.1" }
            return NDBusEngine(dependencies: deps)
        }
        let agent = engine(agentStore, controller: false), controller = engine(controllerStore, controller: true)
        let controllerModel = AppModel(engine: controller, launchAgent: FileLaunchAgent(plistURL: dir.appendingPathComponent("a.plist"), appPath: "/x"),
                                       configStore: controllerStore, virtualMicState: { self.noMic })
        agent.start()
        controller.start()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: controllerDir.path)
            controller.stop(); agent.stop()
        }
        func wait(_ what: String, _ condition: () -> Bool) async throws {
            for _ in 0..<150 where !condition() { try await Task.sleep(for: .milliseconds(40)) }
            XCTAssertTrue(condition(), "Timed out waiting for \(what)")
        }
        try await wait("connection and initial sync") { controller.isPeerValidated && agent.isPeerValidated && agent.config.masterEnabled }
        XCTAssertNil(controllerModel.snapshot.lastError)

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: controllerDir.path)
        agent.setMasterEnabled(false)
        try await wait("controller adopts OFF") { !controller.config.masterEnabled }
        let shown = try XCTUnwrap(controllerModel.snapshot.lastError)
        XCTAssertTrue(shown.contains("Could not save settings"), shown)
        XCTAssertTrue(controllerStore.load().masterEnabled)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: controllerDir.path)
        controller.setMasterEnabled(false)
        XCTAssertNil(controllerModel.snapshot.lastError)
        XCTAssertFalse(controllerStore.load().masterEnabled)
    }

    func testMenuBarSampleRateAndHUDModePersistAndToggle() {
        let (model, _) = makeModel()
        XCTAssertTrue(model.snapshot.showSampleRateInMenuBar)
        XCTAssertEqual(model.snapshot.hudMode, .autoToast)

        model.setShowSampleRateInMenuBar(false)
        model.setHUDMode(.pinned)
        XCTAssertFalse(model.snapshot.showSampleRateInMenuBar)
        XCTAssertEqual(model.snapshot.hudMode, .pinned)

        let saved = NDBusConfigStore(fileURL: configURL).load()
        XCTAssertFalse(saved.showSampleRateInMenuBar)
        XCTAssertEqual(saved.hudMode, .pinned)

        model.togglePinnedHUD()
        XCTAssertEqual(model.snapshot.hudMode, .autoToast)
        model.togglePinnedHUD()
        XCTAssertEqual(model.snapshot.hudMode, .pinned)
    }

    func testSignalPathDefaultsIdleAndMeterPollingIsVisibilityGated() {
        let (model, _) = makeModel()
        XCTAssertEqual(model.snapshot.signalPath.grade, .idle)
        XCTAssertFalse(model.isMeterPollingActive)

        model.setPopoverVisible(true)
        XCTAssertTrue(model.isMeterPollingActive)

        model.setHUDVisible(true)
        model.setPopoverVisible(false)
        XCTAssertTrue(model.isMeterPollingActive)

        model.setHUDVisible(false)
        XCTAssertFalse(model.isMeterPollingActive)
        XCTAssertEqual(model.snapshot.peakMeter, .zero)
    }

    func testPreviewModelPreservesSignalPathAndNeverPolls() {
        let snap = PreviewScene.signalPath.snapshot(languageOverride: "en")
        let model = AppModel.preview(snap)
        XCTAssertEqual(model.snapshot.signalPath.grade, .bitExact)
        XCTAssertEqual(model.snapshot.menuBar.text, "96 kHz")
        XCTAssertEqual(model.snapshot.peakMeter.leftDB, -8.2, accuracy: 0.01)

        model.setPopoverVisible(true)
        model.setHUDVisible(true)
        model.setHUDMode(.off)
        model.setShowSampleRateInMenuBar(false)
        XCTAssertFalse(model.isMeterPollingActive)
        XCTAssertEqual(model.snapshot.hudMode, .pinned)
        XCTAssertTrue(model.snapshot.showSampleRateInMenuBar)
    }

    func testControllerVirtualMicStreamingClearsImmediatelyWhenMicRouteOrMasterOff() async throws {
        final class StreamingStubSink: VirtualMicSink, @unchecked Sendable {
            var state: VirtualMicSinkState {
                VirtualMicSinkState(backend: "halDriver", isReady: true, isStreaming: true,
                                    format: PCMFormat(sampleRate: 48_000, channels: 1), detail: "")
            }
            func start(format: PCMFormat) throws {}
            @discardableResult func write(_ samples: UnsafePointer<Float>, frames: Int) -> Int { frames }
            func stop() {}
        }

        let base = UInt16.random(in: 30_000...45_000)
        let ports = NDBusEngineDependencies.Ports(control: base, pcmRemoteOutputToLocal: base + 1,
                                                  pcmLocalMicToRemote: base + 2, discovery: base + 3)
        let controllerDir = dir.appendingPathComponent("ctrl-vmic")
        let agentDir = dir.appendingPathComponent("agent-vmic")
        let controllerStore = NDBusConfigStore(fileURL: controllerDir.appendingPathComponent("config.json"))
        let agentStore = NDBusConfigStore(fileURL: agentDir.appendingPathComponent("config.json"))
        _ = try controllerStore.update {
            $0.roleOverride = .controller
            $0.masterEnabled = true
            $0.remoteOutputToLocal = false
            $0.localMicToRemote = true
            $0.languageOverride = "en"
        }
        _ = try agentStore.update {
            $0.roleOverride = .agent
            $0.remoteOutputToLocal = false
            $0.localMicToRemote = false
        }

        var agentDeps = NDBusEngineDependencies(configStore: agentStore, virtualMicSink: StreamingStubSink())
        agentDeps.enableDiscovery = false
        agentDeps.observeSystem = false
        agentDeps.bridgeProvider = { nil }
        agentDeps.listDevices = { [] }
        agentDeps.ports = ports

        var controllerDeps = NDBusEngineDependencies(configStore: controllerStore)
        controllerDeps.enableDiscovery = false
        controllerDeps.observeSystem = false
        controllerDeps.bridgeProvider = { nil }
        controllerDeps.listDevices = { [] }
        controllerDeps.ports = ports
        controllerDeps.fixedPeerHost = "127.0.0.1"

        let agent = NDBusEngine(dependencies: agentDeps)
        let controller = NDBusEngine(dependencies: controllerDeps)
        let model = AppModel(
            engine: controller,
            launchAgent: FileLaunchAgent(plistURL: dir.appendingPathComponent("a.plist"), appPath: "/x"),
            configStore: controllerStore,
            virtualMicState: { self.noMic }
        )
        agent.start()
        controller.start()
        defer { controller.stop(); agent.stop() }

        for _ in 0..<150 where !(controller.isPeerValidated && agent.isPeerValidated) {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertTrue(controller.isPeerValidated)

        _ = try await controller.refreshRemoteVirtualMic()
        XCTAssertEqual(controller.remoteVirtualMic?.isStreaming, true)
        XCTAssertTrue(model.snapshot.virtualMicStreaming)

        // Turning off localMicToRemote must clear virtualMicStreaming immediately even while remoteVirtualMic.isStreaming is still true
        model.setMic(false)
        XCTAssertEqual(controller.remoteVirtualMic?.isStreaming, true)
        XCTAssertFalse(model.snapshot.virtualMicStreaming)

        // Turning it back on restores streaming; turning master OFF clears it immediately too
        model.setMic(true)
        XCTAssertTrue(model.snapshot.virtualMicStreaming)
        model.setMaster(false)
        XCTAssertFalse(model.snapshot.virtualMicStreaming)
    }

    func testPermissionRefreshAndRequestsUseInjectedCheckerAndKeepPreviewSafe() async throws {
        final class MockPermissionChecker: PermissionChecking, @unchecked Sendable {
            private let lock = NSLock()
            var micStatus: PermissionStatus = .notDetermined
            var localStatus: PermissionStatus = .denied
            var tapStatus: PermissionStatus = .notDetermined
            var micRequestResult: PermissionStatus = .granted
            var localRequestResult: PermissionStatus = .granted
            var tapRequestResult: PermissionStatus = .needsVerification

            func checkMicrophone() -> PermissionStatus { lock.withLock { micStatus } }
            func requestMicrophone() async -> PermissionStatus {
                lock.withLock { micStatus = micRequestResult; return micStatus }
            }
            func checkLocalNetwork(hasActivePeer: Bool) async -> PermissionStatus {
                hasActivePeer ? .granted : lock.withLock { localStatus }
            }
            func requestLocalNetwork(hasActivePeer: Bool) async -> PermissionStatus {
                lock.withLock { localStatus = localRequestResult; return localStatus }
            }
            func checkSystemAudioCapture(hasActiveTapStream: Bool, hasTapError: Bool) -> PermissionStatus {
                if hasActiveTapStream { return .granted }
                if hasTapError { return .denied }
                return lock.withLock { tapStatus }
            }
            func requestSystemAudioCapture(hasActiveTapStream: Bool) async -> PermissionStatus {
                lock.withLock { tapStatus = tapRequestResult; return tapStatus }
            }
        }

        let mock = MockPermissionChecker()
        let store = NDBusConfigStore(fileURL: configURL)
        var deps = NDBusEngineDependencies(configStore: store)
        deps.enableDiscovery = false
        deps.observeSystem = false
        deps.bridgeProvider = { nil }
        deps.listDevices = { [] }
        let model = AppModel(
            engine: NDBusEngine(dependencies: deps),
            launchAgent: FileLaunchAgent(plistURL: dir.appendingPathComponent("a.plist"), appPath: "/x"),
            configStore: store,
            permissionChecker: mock,
            virtualMicState: { self.noMic }
        )

        model.refreshPermissions()
        XCTAssertEqual(model.snapshot.permissions.microphone, .notDetermined)
        XCTAssertEqual(model.snapshot.permissions.systemAudioCapture, .notDetermined)
        for _ in 0..<50 where model.snapshot.permissions.localNetwork == .checking {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.snapshot.permissions.localNetwork, .denied)

        model.requestLocalNetworkPermission()
        model.requestMicrophonePermission()
        model.requestSystemAudioCapturePermission()
        for _ in 0..<50 where model.snapshot.permissions.localNetwork == .checking
            || model.snapshot.permissions.microphone == .checking
            || model.snapshot.permissions.systemAudioCapture == .checking {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.snapshot.permissions.localNetwork, .granted)
        XCTAssertEqual(model.snapshot.permissions.microphone, .granted)
        XCTAssertEqual(model.snapshot.permissions.systemAudioCapture, .needsVerification)

        // Preview model never mutates permissions on refresh/request
        let previewSnap = PreviewScene.setupMain.snapshot(languageOverride: "en")
        let preview = AppModel.preview(previewSnap)
        preview.refreshPermissions()
        preview.requestMicrophonePermission()
        XCTAssertEqual(preview.snapshot.permissions.localNetwork, .granted)
        XCTAssertEqual(preview.snapshot.permissions.microphone, .denied)
    }

    func testIsPassingThroughHandlesCounterResetImmediately() {
        let (model, _) = makeModel()
        let t0 = Date(timeIntervalSince1970: 1_000)
        // Initial ramp up
        XCTAssertTrue(model.isPassingThrough(1_000, now: t0))
        // Within 1 second window, counter increases normally -> stays active
        XCTAssertTrue(model.isPassingThrough(1_500, now: t0.addingTimeInterval(0.2)))
        // Renderer rebuilt after sample-rate change: counter drops to 128 -> immediately active without waiting 1s
        XCTAssertTrue(model.isPassingThrough(128, now: t0.addingTimeInterval(0.4)))
        // Counter drops to 0 (stopped/priming) -> immediately false without waiting 1s
        XCTAssertFalse(model.isPassingThrough(0, now: t0.addingTimeInterval(0.6)))
    }
}
