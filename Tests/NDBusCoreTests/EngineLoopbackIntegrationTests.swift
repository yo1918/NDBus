import XCTest
@testable import NDBusCore

/// 맥스튜디오 역할 엔진과 맥미니 역할 엔진을 한 맥의 127.0.0.1로 붙인 통합 테스트.
/// 실제 TCP 제어 채널·UDP PCM·ASRC 렌더러를 그대로 쓰고, 캡처·재생 장치만 실시간 속도로 도는 가짜로 바꿉니다
/// (실제 Process Tap·마이크는 권한 창이 뜨기 때문).
@MainActor
final class EngineLoopbackIntegrationTests: XCTestCase {
    func testStudioControlsMiniAndBothRoutesStreamBitExact() async throws {
        let base = UInt16.random(in: 30_000...45_000) // macOS 임시 포트(49152~)와 겹치지 않게
        let ports = NDBusEngineDependencies.Ports(control: base, pcmRemoteOutputToLocal: base + 1,
                                                         pcmLocalMicToRemote: base + 2, discovery: base + 3)
        let miniRate = Shared(48_000.0)
        let dacRate = Shared(48_000.0)
        let sink = RecordingVirtualMicSink()
        let miniStore = temporaryStore()
        let studioStore = temporaryStore()
        defer {
            try? FileManager.default.removeItem(at: miniStore.fileURL)
            try? FileManager.default.removeItem(at: studioStore.fileURL)
        }
        let miniProbe = EngineProbe()
        let studioProbe = EngineProbe()
        let mini = try makeEngine(.agent, ports: ports, store: miniStore, sink: sink, miniRate: miniRate, dacRate: dacRate, probe: miniProbe)
        let studio = try makeEngine(.controller, ports: ports, store: studioStore, sink: NullVirtualMicSink(),
                                    miniRate: miniRate, dacRate: dacRate, probe: studioProbe)
        XCTAssertEqual(mini.role, .agent)
        XCTAssertEqual(studio.role, .controller)
        mini.start()
        studio.start()
        defer { studio.stop(); mini.stop() }

        // 1) 제어 연결·하트비트 RTT
        try await waitOnMain("connected") { studio.connectionState == .connected && mini.connectionState == .connected ? true : nil }
        XCTAssertEqual(studio.peerHost, "127.0.0.1")
        XCTAssertEqual(mini.peerHost, "127.0.0.1")
        let rtt = try await waitOnMain("rtt", timeout: 3) { studio.rttMilliseconds }
        XCTAssertLessThan(rtt, 50)
        try await waitOnMain("hello") { mini.peerHello?.role == .controller ? true : nil }

        // 2) 맥스튜디오에서 마스터 ON → 맥미니 탭 캡처 → 맥스튜디오 DAC(48k) 비트 일치
        studio.setMasterEnabled(true)
        try await waitOnMain("mini master on") { mini.config.masterEnabled && mini.activeRoutes.contains(.remoteOutputToLocal) ? true : nil }
        XCTAssertEqual(miniProbe.systemCaptures.last?.muteLocalSpeaker, false, "기본 unmuted")
        let at48k = try await collectPlayback(studioProbe, seconds: 0.8)
        let run48 = longestExactRun(at48k, sampleRate: 48_000, skipFade: true)
        XCTAssertGreaterThan(run48, 48_000 / 2, "48kHz 맥미니→맥스튜디오 연속 비트 일치 프레임 \(run48)")
        XCTAssertEqual(studio.streamFormats[.remoteOutputToLocal], PCMFormat(sampleRate: 48_000, channels: 2))
        XCTAssertGreaterThan(studio.statistics.passthroughFrames, 10_000, "보간·곱셈 없는 패스스루")
        XCTAssertEqual(studio.statistics.driftCorrectionPPM, 0)
        XCTAssertTrue(miniStore.load().masterEnabled, "맥미니가 원격 명령을 저장")

        // 3) 맥미니 스피커 음소거 원격 토글 → 탭이 mutedWhenTapped로 다시 열림
        studio.setMuteRemoteSpeaker(true)
        try await waitOnMain("mute") { mini.config.muteRemoteSpeaker && miniProbe.systemCaptures.last?.muteLocalSpeaker == true ? true : nil }

        // 4) 맥스튜디오 마이크 → 맥미니 가상 마이크(VirtualMicSink) 순수 AUHAL 비트 일치
        studio.setRoute(.localMicToRemote, enabled: true)
        try await waitOnMain("mic route") { mini.activeRoutes.contains(.localMicToRemote) && sink.frameCount > 24_000 ? true : nil }
        XCTAssertEqual(studioProbe.microphoneCaptures.last, .init(deviceUID: "usb-dac", preset: .hifiStable))
        let micRun = longestExactRun(sink.samples, sampleRate: 48_000, skipFade: false)
        XCTAssertGreaterThan(micRun, 20_000, "마이크 경로 연속 비트 일치 프레임 \(micRun)")
        XCTAssertEqual(sink.formats.first, PCMFormat(sampleRate: 48_000, channels: 2))

        // 5) 원격 장치 목록·가상 마이크 상태 조회
        let remoteDevices = try await studio.refreshRemoteDevices()
        XCTAssertEqual(remoteDevices.map(\.uid), ["remote-out"])
        let virtualMic = try await studio.refreshRemoteVirtualMic()
        XCTAssertEqual(virtualMic.backend, "test")
        XCTAssertTrue(virtualMic.isStreaming)

        // 6) DAC를 192kHz로 바꾼 뒤 샘플레이트 동기화 → 맥미니 출력이 192k로 바뀌고 리샘플링 없이 비트 일치
        dacRate.value = 192_000
        let plan = try await studio.syncSampleRates()
        XCTAssertEqual(plan, .setSource(192_000))
        XCTAssertEqual(miniRate.value, 192_000)
        try await waitOnMain("192k stream", timeout: 4) { studio.streamFormats[.remoteOutputToLocal]?.sampleRate == 192_000 ? true : nil }
        let at192k = try await collectPlayback(studioProbe, seconds: 0.8)
        let run192 = longestExactRun(at192k, sampleRate: 192_000, skipFade: true)
        XCTAssertGreaterThan(run192, 192_000 / 2, "192kHz 연속 비트 일치 프레임 \(run192)")
        XCTAssertEqual(studioProbe.playbackRates.last, 192_000)
        print("[engine] run48=\(run48) micRun=\(micRun) run192=\(run192) stats=\(studio.statistics)")

        // 7) 마스터 OFF → 양쪽 경로 정지
        studio.setMasterEnabled(false)
        try await waitOnMain("all routes off") { mini.activeRoutes.isEmpty && studio.activeRoutes.isEmpty ? true : nil }

        // 8) 맥미니 재시작(절전 복귀와 같은 상황): 설정 복원 + 맥스튜디오 자동 재연결 + 원하는 상태 다시 적용
        mini.stop()
        try await waitOnMain("studio sees disconnect", timeout: 4) { studio.connectionState == .connected ? nil : true }
        XCTAssertNil(studio.peerHost, "끊기면 피어 정보 정리")
        XCTAssertTrue(studio.activeRoutes.isEmpty, "끊기면 경로 정지")
        studio.setMasterEnabled(true)
        let revived = try makeEngine(.agent, ports: ports, store: miniStore, sink: sink, miniRate: miniRate, dacRate: dacRate,
                                     probe: miniProbe, resetConfig: false)
        XCTAssertTrue(revived.config.muteRemoteSpeaker, "재실행 뒤 설정 복원")
        XCTAssertTrue(revived.config.localMicToRemote)
        XCTAssertFalse(revived.config.masterEnabled, "마지막으로 받은 OFF 상태 복원")
        revived.start()
        defer { revived.stop() }
        try await waitOnMain("reconnected", timeout: 5) { studio.connectionState == .connected ? true : nil }
        try await waitOnMain("desired state re-applied", timeout: 3) { revived.config.masterEnabled ? true : nil }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(studio.config.masterEnabled, "재연결 뒤에도 맥스튜디오 설정 유지(뒤바뀜 없음)")
        XCTAssertTrue(revived.config.masterEnabled)
        XCTAssertEqual(revived.config.muteRemoteSpeaker, studio.config.muteRemoteSpeaker)
        XCTAssertEqual(revived.config.localMicToRemote, studio.config.localMicToRemote)
        XCTAssertEqual(studio.remoteState?.masterEnabled, true)
    }

    /// 리뷰 재현: Studio OFF / mini ON(끊긴 동안 맥미니에서 켬) 상태로 다시 붙으면, 둘 다 Studio 설정(OFF)으로 맞고
    /// 맥미니의 예전 설정으로 탭이 잠깐이라도 열리지 않아야 합니다.
    func testReconnectUsesStudioSettingsAndNeverOpensStaleMiniRoutes() async throws {
        let ports = randomPorts()
        let rate = Shared(48_000.0)
        let miniStore = temporaryStore(), studioStore = temporaryStore()
        defer { remove(miniStore, studioStore) }
        let miniProbe = EngineProbe()
        let mini = try makeEngine(.agent, ports: ports, store: miniStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate, probe: miniProbe)
        mini.setMasterEnabled(true) // 끊긴 동안 맥미니에서 켜 둔 상태
        mini.setMuteRemoteSpeaker(true)
        let studio = try makeEngine(.controller, ports: ports, store: studioStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate, probe: EngineProbe())
        XCTAssertFalse(studio.config.masterEnabled)
        mini.start()
        studio.start()
        defer { studio.stop(); mini.stop() }
        try await waitOnMain("mini applied studio settings") { mini.isPeerValidated && !mini.config.masterEnabled ? true : nil }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(studio.config.masterEnabled, "Studio가 맥미니 예전 값으로 뒤집히지 않음")
        XCTAssertFalse(mini.config.masterEnabled)
        XCTAssertFalse(mini.config.muteRemoteSpeaker)
        XCTAssertTrue(miniProbe.systemCaptures.isEmpty, "예전 설정(ON·음소거)으로 탭이 잠깐도 열리지 않음")
    }

    /// 연결이 끊기면 맥미니 탭(특히 mutedWhenTapped)을 바로 닫아 맥미니 스피커 음소거가 풀려야 합니다.
    func testDisconnectStopsMiniTapAndClearsPeer() async throws {
        let ports = randomPorts()
        let rate = Shared(48_000.0)
        let miniStore = temporaryStore(), studioStore = temporaryStore()
        defer { remove(miniStore, studioStore) }
        let miniProbe = EngineProbe()
        let mini = try makeEngine(.agent, ports: ports, store: miniStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate, probe: miniProbe)
        let studio = try makeEngine(.controller, ports: ports, store: studioStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate, probe: EngineProbe())
        mini.start()
        studio.start()
        defer { mini.stop() }
        try await waitOnMain("connected") { studio.isPeerValidated ? true : nil }
        studio.setMuteRemoteSpeaker(true)
        studio.setMasterEnabled(true)
        try await waitOnMain("tap running") { mini.activeRoutes.contains(.remoteOutputToLocal) ? true : nil }
        let capture = try XCTUnwrap(miniProbe.captures.last)
        XCTAssertEqual(miniProbe.systemCaptures.last?.muteLocalSpeaker, true)
        studio.stop()
        try await waitOnMain("tap closed after disconnect", timeout: 4) { mini.activeRoutes.isEmpty ? true : nil }
        XCTAssertTrue(capture.isStopped, "탭이 닫혀 음소거가 풀림")
        XCTAssertNil(mini.peerHost)
        XCTAssertTrue(mini.config.masterEnabled, "설정은 그대로 두고 경로만 닫음")
    }

    /// 재생 장치 시작(device.start)이 한 번 실패해도 1초 뒤 같은 형식 패킷에서 다시 시도해 복구되고,
    /// 실패 동안은 경로가 활성으로 보이지 않아야 합니다(리뷰 재현: 실패 뒤 50패킷에도 재요청 1회).
    func testPlaybackRecoversAfterStartFailure() async throws {
        let ports = randomPorts()
        let rate = Shared(48_000.0)
        let miniStore = temporaryStore(), studioStore = temporaryStore()
        defer { remove(miniStore, studioStore) }
        let studioProbe = EngineProbe()
        studioProbe.failPlaybackStarts = 1
        let mini = try makeEngine(.agent, ports: ports, store: miniStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate, probe: EngineProbe())
        let studio = try makeEngine(.controller, ports: ports, store: studioStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate, probe: studioProbe)
        mini.start()
        studio.start()
        defer { studio.stop(); mini.stop() }
        try await waitOnMain("connected") { studio.isPeerValidated ? true : nil }
        studio.setMasterEnabled(true)
        try await waitOnMain("first attempt failed") { studio.routeErrors[.remoteOutputToLocal] }
        XCTAssertFalse(studio.activeRoutes.contains(.remoteOutputToLocal), "실패 중에는 활성 아님")
        try await waitOnMain("recovered", timeout: 4) { studio.activeRoutes.contains(.remoteOutputToLocal) ? true : nil }
        XCTAssertNil(studio.routeErrors[.remoteOutputToLocal])
        XCTAssertEqual(studioProbe.playbackAttempts, 2)
        let audio = try await collectPlayback(studioProbe, seconds: 0.4)
        XCTAssertGreaterThan(longestExactRun(audio, sampleRate: 48_000, skipFade: true), 9_000)
    }

    /// 샘플레이트 자동 맞춤: 마스터 ON 때, 그리고 DAC 레이트를 밖에서 바꿨을 때 맥미니 출력이 DAC를 따라갑니다.
    func testAutomaticSampleRateMatchOnMasterOnAndExternalDacChange() async throws {
        let ports = randomPorts()
        let miniRate = Shared(48_000.0), dacRate = Shared(96_000.0)
        let miniStore = temporaryStore(), studioStore = temporaryStore()
        defer { remove(miniStore, studioStore) }
        let studioProbe = EngineProbe()
        let mini = try makeEngine(.agent, ports: ports, store: miniStore, sink: NullVirtualMicSink(), miniRate: miniRate, dacRate: dacRate, probe: EngineProbe())
        let studio = try makeEngine(.controller, ports: ports, store: studioStore, sink: NullVirtualMicSink(),
                                    miniRate: miniRate, dacRate: dacRate, probe: studioProbe, sampleRateSync: true)
        mini.start()
        studio.start()
        defer { studio.stop(); mini.stop() }
        do {
            try await waitOnMain("connected") { studio.isPeerValidated ? true : nil }
        } catch {
            XCTFail("not connected: \(describe(studio, mini)) ports=\(ports)")
            throw error
        }
        studio.setMasterEnabled(true)
        try await waitOnMain("matched 96k", timeout: 4) { miniRate.value == 96_000 && studio.streamFormats[.remoteOutputToLocal]?.sampleRate == 96_000 ? true : nil }
        // 맥미니 레이트가 96k로 바뀐 것이 setSource 실행의 증거. 스트림이 96k로 바뀐 뒤 맞춤이 한 번 더 돌면 matched가 됨.
        XCTAssertTrue([.setSource(96_000), .matched(96_000)].contains(studio.lastSampleRatePlan))
        dacRate.value = 192_000 // User changes external DAC sample rate (HAL rate change notification)
        studio.handleDeviceChange()
        try await waitOnMain("matched 192k", timeout: 4) { miniRate.value == 192_000 && studio.streamFormats[.remoteOutputToLocal]?.sampleRate == 192_000 ? true : nil }
        XCTAssertEqual(studioProbe.playbackRates.last, 192_000, "DAC 새 레이트로 재생 경로 재구성")
    }

    /// 맥미니 출력 레이트를 밖에서 바꾸면(예: 44.1k) 맥스튜디오가 자동 맞춤을 다시 따져 DAC 레이트로 되돌립니다.
    func testStudioReevaluatesSyncWhenMiniRateChangesExternally() async throws {
        let ports = randomPorts()
        let miniRate = Shared(96_000.0), dacRate = Shared(96_000.0)
        let miniStore = temporaryStore(), studioStore = temporaryStore()
        defer { remove(miniStore, studioStore) }
        let mini = try makeEngine(.agent, ports: ports, store: miniStore, sink: NullVirtualMicSink(), miniRate: miniRate, dacRate: dacRate, probe: EngineProbe())
        let studio = try makeEngine(.controller, ports: ports, store: studioStore, sink: NullVirtualMicSink(),
                                    miniRate: miniRate, dacRate: dacRate, probe: EngineProbe(), sampleRateSync: true)
        mini.start()
        studio.start()
        defer { studio.stop(); mini.stop() }
        try await waitOnMain("connected") { studio.isPeerValidated ? true : nil }
        studio.setMasterEnabled(true)
        try await waitOnMain("streaming 96k", timeout: 4) { studio.streamFormats[.remoteOutputToLocal]?.sampleRate == 96_000 ? true : nil }
        miniRate.value = 44_100 // 맥미니에서 사용자가 출력 레이트를 바꿈(HAL 알림)
        mini.handleDeviceChange()
        do {
            try await waitOnMain("studio re-matched mini to DAC", timeout: 5) {
                miniRate.value == 96_000 && [.setSource(96_000), .matched(96_000)].contains(studio.lastSampleRatePlan)
                    && studio.streamFormats[.remoteOutputToLocal]?.sampleRate == 96_000 ? true : nil
            }
        } catch {
            XCTFail("miniRate=\(miniRate.value) plan=\(String(describing: studio.lastSampleRatePlan)) studioFmt=\(String(describing: studio.streamFormats)) miniFmt=\(String(describing: mini.streamFormats)) \(describe(studio, mini))")
            throw error
        }
    }

    /// 네트워크 경로가 바뀌어 bridge0 로컬 주소가 달라지면, 예전 주소에 묶인 제어 채널을 버리고 새 주소로 다시 만들어 붙습니다.
    func testControlChannelIsRebuiltWhenBindAddressChanges() async throws {
        let ports = randomPorts()
        let rate = Shared(48_000.0)
        let miniStore = temporaryStore(), studioStore = temporaryStore()
        defer { remove(miniStore, studioStore) }
        let loopback = ThunderboltBridgeInfo(interfaceName: "lo0", localAddress: "127.0.0.1", broadcastAddress: nil,
                                             candidatePeerAddress: nil, inferredRole: nil)
        let bridge = Shared<ThunderboltBridgeInfo?>(loopback)
        let mini = try makeEngine(.agent, ports: ports, store: miniStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate,
                                  probe: EngineProbe(), bridge: bridge)
        let studio = try makeEngine(.controller, ports: ports, store: studioStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate, probe: EngineProbe())
        mini.start()
        studio.start()
        defer { studio.stop(); mini.stop() }
        try await waitOnMain("connected") { mini.isPeerValidated ? true : nil }
        XCTAssertEqual(mini.controlBindHost, "127.0.0.1")
        bridge.value = nil // 브릿지 주소가 사라짐(경로 변경) → 모든 주소로 다시 열기
        mini.connectivityChanged(.pathChanged)
        XCTAssertNil(mini.controlBindHost, "새 바인딩 주소로 제어 채널 재생성")
        try await waitOnMain("reconnected on new binding", timeout: 5) { mini.isPeerValidated && studio.isPeerValidated ? true : nil }
    }

    /// 리뷰 재현: bridge0 이름·상태는 그대로이고 IPv4 주소만 바뀌어도 ConnectivityMonitor가 실제 감지 경로(주소 비교)로
    /// 알아채고, 엔진이 제어 채널을 새 주소로 다시 묶어 다시 붙어야 합니다.
    func testAddressChangeOnSameInterfaceRebindsControlChannelThroughMonitor() async throws {
        let ports = randomPorts()
        let rate = Shared(48_000.0)
        let miniStore = temporaryStore(), studioStore = temporaryStore()
        defer { remove(miniStore, studioStore) }
        let loopback = ThunderboltBridgeInfo(interfaceName: "bridge0", localAddress: "127.0.0.1", broadcastAddress: nil,
                                             candidatePeerAddress: nil, inferredRole: nil)
        let bridge = Shared<ThunderboltBridgeInfo?>(loopback)
        let interfaceAddress = Shared("127.0.0.1")
        let mini = try makeEngine(.agent, ports: ports, store: miniStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate,
                                  probe: EngineProbe(), bridge: bridge, addresses: interfaceAddress)
        let studio = try makeEngine(.controller, ports: ports, store: studioStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate, probe: EngineProbe())
        mini.start()
        studio.start()
        defer { studio.stop(); mini.stop() }
        try await waitOnMain("connected") { mini.isPeerValidated ? true : nil }
        XCTAssertEqual(mini.controlBindHost, "127.0.0.1")
        try await Task.sleep(nanoseconds: 400_000_000) // 모니터가 기준값을 잡을 시간
        // 같은 bridge0 이름, 주소만 바뀜. 엔진에 직접 알리지 않고 모니터의 주소 비교만으로 감지되어야 합니다.
        bridge.value = ThunderboltBridgeInfo(interfaceName: "bridge0", localAddress: "0.0.0.0", broadcastAddress: nil,
                                             candidatePeerAddress: nil, inferredRole: nil)
        interfaceAddress.value = "0.0.0.0"
        try await waitOnMain("rebound by monitor", timeout: 3) { mini.controlBindHost == "0.0.0.0" ? true : nil }
        try await waitOnMain("reconnected on new binding", timeout: 5) { mini.isPeerValidated && studio.isPeerValidated ? true : nil }
    }

    /// hello의 역할이 맞지 않는 상대는 검증되지 않고, 그 연결의 명령은 무시됩니다.
    func testHelloWithWrongRoleIsRejected() async throws {
        let ports = randomPorts()
        let rate = Shared(48_000.0)
        let miniStore = temporaryStore()
        defer { remove(miniStore) }
        let mini = try makeEngine(.agent, ports: ports, store: miniStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate, probe: EngineProbe())
        mini.start()
        defer { mini.stop() }
        let impostor = ControlChannel(mode: .connect(host: "127.0.0.1", port: ports.control), callbackQueue: DispatchQueue(label: "imp"))
        impostor.start()
        defer { impostor.stop() }
        try await waitOnMain("impostor connected") { impostor.state == .connected ? true : nil }
        impostor.send(.hello(HelloInfo(nodeID: UUID(), role: .agent, hostName: "fake", bridgeAddress: nil)))
        impostor.send(.applyState(RemoteNodeState(role: .controller, masterEnabled: true, remoteOutputToLocal: true,
                                                  muteRemoteSpeaker: true, localMicToRemote: true, sampleRate: nil,
                                                  outputDeviceUID: nil, inputDeviceUID: nil)))
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertFalse(mini.isPeerValidated)
        XCTAssertFalse(mini.config.masterEnabled, "Ignores commands from unvalidated peer")
        XCTAssertEqual(mini.conflictingPeer?.hostName, "fake", "Detects same-role conflict for user guidance")
        XCTAssertNotNil(mini.lastError)
    }

    /// Verifies controller without static candidate IP connects cleanly once manualPeerHost or discovery supplies a target.
    func testControllerConnectsWithoutStaticBridgeAddress() async throws {
        let ports = randomPorts()
        let agentStore = temporaryStore(), controllerStore = temporaryStore()
        defer { remove(agentStore, controllerStore) }

        let linkLocalBridge = ThunderboltBridgeInfo(interfaceName: "lo0", localAddress: "127.0.0.1", netmask: "255.0.0.0",
                                                    broadcastAddress: nil, candidatePeerAddress: nil, inferredRole: nil)

        func makeAutoEngine(_ role: NodeRole, store: NDBusConfigStore) throws -> NDBusEngine {
            var config = NDBusConfig()
            config.roleOverride = role
            try store.save(config)
            var deps = NDBusEngineDependencies(configStore: store)
            deps.ports = ports
            deps.enableDiscovery = true
            deps.enableBonjour = false
            deps.fixedPeerHost = nil
            deps.bindHost = "127.0.0.1"
            deps.bridgeProvider = { linkLocalBridge }
            deps.observeSystem = false
            deps.hostName = role == .agent ? "Remote MacBook" : "Main MacBook"
            deps.listDevices = { [] }
            return NDBusEngine(dependencies: deps)
        }

        let agent = try makeAutoEngine(.agent, store: agentStore)
        let controller = try makeAutoEngine(.controller, store: controllerStore)
        agent.start()
        controller.start()
        defer { controller.stop(); agent.stop() }
        XCTAssertNil(linkLocalBridge.candidatePeerAddress)
        controller.setManualPeerHost("127.0.0.1")
        try await waitOnMain("connected via manual peer host", timeout: 4) { controller.isPeerValidated && agent.isPeerValidated ? true : nil }
        XCTAssertEqual(controller.peerHello?.hostName, "Remote MacBook")
        XCTAssertEqual(agent.peerHello?.hostName, "Main MacBook")
        XCTAssertNil(controller.conflictingPeer)
    }

    func testMiniLocalToggleIsReportedToStudio() async throws {
        let base = UInt16.random(in: 30_000...45_000) // macOS 임시 포트(49152~)와 겹치지 않게
        let ports = NDBusEngineDependencies.Ports(control: base, pcmRemoteOutputToLocal: base + 1,
                                                         pcmLocalMicToRemote: base + 2, discovery: base + 3)
        let rate = Shared(48_000.0)
        let miniStore = temporaryStore(), studioStore = temporaryStore()
        defer {
            try? FileManager.default.removeItem(at: miniStore.fileURL)
            try? FileManager.default.removeItem(at: studioStore.fileURL)
        }
        let mini = try makeEngine(.agent, ports: ports, store: miniStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate, probe: EngineProbe())
        let studio = try makeEngine(.controller, ports: ports, store: studioStore, sink: NullVirtualMicSink(), miniRate: rate, dacRate: rate, probe: EngineProbe())
        mini.start()
        studio.start()
        defer { studio.stop(); mini.stop() }
        try await waitOnMain("connected") { studio.connectionState == .connected ? true : nil }
        studio.setMasterEnabled(true)
        try await waitOnMain("mini on") { mini.config.masterEnabled ? true : nil }
        // 맥미니 메뉴바에서 직접 OFF → 맥스튜디오 상태·설정에도 반영
        mini.setMasterEnabled(false)
        try await waitOnMain("studio adopts") { !studio.config.masterEnabled && studio.remoteState?.masterEnabled == false ? true : nil }
        XCTAssertFalse(studioStore.load().masterEnabled)
    }

    // MARK: 도구

    /// 엔드투엔드 CRC32 비트 일치 검증, Signal Path 등급 전환(bitExact → processed), L/R 출력 피크 미터 검증.
    func testLoopbackSignalPathCRCVerificationVolumeGradeAndPeakLevels() async throws {
        let ports = randomPorts()
        let rate = Shared(96_000.0)
        let miniStore = temporaryStore(), studioStore = temporaryStore()
        defer { remove(miniStore, studioStore) }
        let mini = try makeEngine(.agent, ports: ports, store: miniStore, sink: NullVirtualMicSink(),
                                  miniRate: rate, dacRate: rate, probe: EngineProbe())
        let studio = try makeEngine(.controller, ports: ports, store: studioStore, sink: NullVirtualMicSink(),
                                    miniRate: rate, dacRate: rate, probe: EngineProbe(), sampleRateSync: true)
        mini.start()
        studio.start()
        defer { studio.stop(); mini.stop() }

        try await waitOnMain("connected") { studio.isPeerValidated && mini.isPeerValidated ? true : nil }
        XCTAssertEqual(studio.currentSignalPath(passthroughActive: false).grade, .idle)

        // 설정 옵션 반영 확인
        studio.setShowSampleRateInMenuBar(false)
        studio.setHUDMode(.pinned)
        XCTAssertFalse(studioStore.load().showSampleRateInMenuBar)
        XCTAssertEqual(studioStore.load().hudMode, .pinned)

        studio.setMasterEnabled(true)
        try await waitOnMain("verified CRC32 and passthrough", timeout: 5) {
            let stats = studio.statistics
            return (stats.verifiedChecksumWindows > 0 && stats.passthroughFrames > 4_096 && studio.activeRoutes.contains(.remoteOutputToLocal))
                ? true : nil
        }

        let bitExactPath = studio.currentSignalPath(passthroughActive: true)
        XCTAssertGreaterThan(studio.statistics.verifiedChecksumWindows, 0)
        XCTAssertEqual(studio.statistics.mismatchedChecksumWindows, 0)
        XCTAssertNotNil(studio.statistics.lastVerifiedCRC32)
        XCTAssertTrue(bitExactPath.peerSupportsChecksum)
        XCTAssertTrue(bitExactPath.isCRCVerified)
        XCTAssertTrue(bitExactPath.isSampleRateMatched)
        XCTAssertTrue(bitExactPath.isVolumeBypassed)
        XCTAssertEqual(bitExactPath.grade, .bitExact)
        XCTAssertEqual(bitExactPath.sourceSampleRate, 96_000)
        XCTAssertEqual(bitExactPath.outputSampleRate, 96_000)
        XCTAssertEqual(bitExactPath.outputDeviceName, "usb-dac")
        XCTAssertEqual(bitExactPath.bitrateMbps ?? 0, 6.144, accuracy: 1e-4)

        // 렌더링 중인 신호에서 비제로 좌/우 피크가 잡히는지 확인
        let peaks = try await waitOnMain("non-zero output peaks", timeout: 2) { () -> StereoPeakLevels? in
            let levels = studio.consumeOutputPeakLevels()
            return (levels.left > 0 && levels.right > 0) ? levels : nil
        }
        XCTAssertGreaterThan(peaks.left, 0)
        XCTAssertGreaterThan(peaks.right, 0)

        // 볼륨을 0.8로 내리면 즉시 .processed 등급으로 전환됨
        studio.setVolume(0.8)
        let processedPath = studio.currentSignalPath(passthroughActive: false)
        XCTAssertFalse(processedPath.isVolumeBypassed)
        XCTAssertEqual(processedPath.volume, 0.8, accuracy: 1e-5)
        XCTAssertEqual(processedPath.grade, .processed)
        XCTAssertTrue(processedPath.isCRCVerified, "볼륨 변경은 UDP 전송 무결성(CRC32)에는 영향을 주지 않음")
    }

    private func randomPorts() -> NDBusEngineDependencies.Ports {
        let base = UInt16.random(in: 30_000...45_000) // macOS 임시 포트(49152~)와 겹치지 않게
        return .init(control: base, pcmRemoteOutputToLocal: base + 1, pcmLocalMicToRemote: base + 2, discovery: base + 3)
    }

    private func remove(_ stores: NDBusConfigStore...) {
        for store in stores { try? FileManager.default.removeItem(at: store.fileURL) }
    }

    private func temporaryStore() -> NDBusConfigStore {
        NDBusConfigStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("ndbus-engine-\(UUID()).json"))
    }

    func testSixteenKilohertzMicResamplesTo48kHzAcrossLoopback() async throws {
        let ports = randomPorts()
        let rate = Shared(48_000.0)
        let micRate = Shared(16_000.0)
        let sink = RecordingVirtualMicSink()
        let miniStore = temporaryStore()
        let studioStore = temporaryStore()
        defer { remove(miniStore, studioStore) }
        let miniProbe = EngineProbe()
        let studioProbe = EngineProbe()
        let mini = try makeEngine(.agent, ports: ports, store: miniStore, sink: sink,
                                  miniRate: rate, dacRate: rate, probe: miniProbe)
        let studio = try makeEngine(.controller, ports: ports, store: studioStore, sink: NullVirtualMicSink(),
                                    miniRate: rate, dacRate: rate, probe: studioProbe, micRate: micRate)
        mini.start()
        studio.start()
        defer { studio.stop(); mini.stop() }

        try await waitOnMain("connected") { studio.connectionState == .connected && mini.connectionState == .connected ? true : nil }
        studio.setMasterEnabled(true)
        studio.setRoute(.remoteOutputToLocal, enabled: false)
        studio.setRoute(.localMicToRemote, enabled: true)

        try await waitOnMain("16k mic resampled to 48k", timeout: 4) {
            mini.activeRoutes.contains(.localMicToRemote) && sink.frameCount > 8_000 ? true : nil
        }
        XCTAssertEqual(studio.streamFormats[.localMicToRemote], PCMFormat(sampleRate: 48_000, channels: 2))
        XCTAssertEqual(sink.formats.first, PCMFormat(sampleRate: 48_000, channels: 2))
        XCTAssertNil(mini.routeErrors[.localMicToRemote])
        XCTAssertNil(studio.routeErrors[.localMicToRemote])
        let samples = sink.samples
        XCTAssertTrue(samples.allSatisfy { $0.isFinite })
        let peak = samples.map(abs).max() ?? 0
        XCTAssertGreaterThan(peak, 0.001, "expected non-zero resampled mic audio")
    }

    private func makeEngine(_ role: NodeRole, ports: NDBusEngineDependencies.Ports, store: NDBusConfigStore,
                            sink: any VirtualMicSink, miniRate: Shared<Double>, dacRate: Shared<Double>,
                            probe: EngineProbe, resetConfig: Bool = true, sampleRateSync: Bool = false,
                            bridge: Shared<ThunderboltBridgeInfo?>? = nil, addresses: Shared<String>? = nil,
                            micRate: Shared<Double> = Shared(48_000)) throws -> NDBusEngine {
        if resetConfig {
            var config = NDBusConfig()
            config.roleOverride = role
            config.sampleRateSync = sampleRateSync
            try store.save(config)
        }
        var deps = NDBusEngineDependencies(configStore: store, virtualMicSink: sink)
        deps.ports = ports
        deps.enableDiscovery = false
        deps.fixedPeerHost = "127.0.0.1"
        if let bridge {
            deps.bindHost = nil // 바인딩 주소를 브릿지 감지 결과에서 가져옴
            deps.bridgeProvider = { bridge.value }
        } else {
            deps.bindHost = "127.0.0.1"
            deps.bridgeProvider = { nil }
        }
        deps.observeSystem = false
        if let addresses {
            deps.connectivityAddressProvider = {
                [NetworkInterfaceAddress(name: "bridge0", address: addresses.value, netmask: "255.255.255.0", broadcast: nil, isUp: true)]
            }
            deps.connectivityPollInterval = 0.1
        }
        deps.hostName = role.rawValue
        deps.driftTuning.deadbandSeconds = 0.05 // 같은 맥·같은 클록: 스레드 지터로 PI가 켜지지 않게(PI 자체는 ASRCTests에서 검증)
        deps.makeSystemCapture = { settings in
            probe.systemCaptures.append(settings)
            let capture = FakeClockedCapture(rate: miniRate)
            probe.captures.append(capture)
            return capture
        }
        deps.makeMicrophoneCapture = { configuration in
            probe.microphoneCaptures.append(configuration)
            return FakeClockedCapture(rate: micRate)
        }
        deps.makePlayback = { _, _ in
            probe.playbackAttempts += 1
            let device = FakePlaybackDevice(sampleRate: dacRate.value)
            if probe.failPlaybackStarts > 0 { // 실제 호출 순서대로 device.start가 던지게 함
                probe.failPlaybackStarts -= 1
                device.failStart = true
            }
            probe.playback = device
            probe.playbackRates.append(dacRate.value)
            return device
        }
        let deviceRate = role == .agent ? miniRate : dacRate
        let uid = role == .agent ? "remote-out" : "usb-dac"
        deps.listDevices = {
            [AudioDeviceInfo(id: 1, uid: uid, name: uid, manufacturer: "test", nominalSampleRate: deviceRate.value,
                             availableSampleRates: HiResSampleRate.supported, inputChannels: role == .controller ? 1 : 0,
                             outputChannels: 2, isDefaultInput: role == .controller, isDefaultOutput: true, transportType: 0)]
        }
        deps.setOutputSampleRate = { _, rate in deviceRate.value = rate }
        return NDBusEngine(dependencies: deps)
    }

    private func collectPlayback(_ probe: EngineProbe, seconds: Double) async throws -> [Float] {
        let device = try await waitOnMain("playback device") { probe.playback }
        device.reset()
        try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
        return device.samples
    }
}

// MARK: 가짜 장치

/// 프레임 번호를 샘플 값에 새겨 실시간 속도로 링에 쓰는 가짜 캡처(왼쪽 = n/2^20, 오른쪽 = -왼쪽).
final class FakeClockedCapture: AudioCaptureSource, @unchecked Sendable {
    private let rate: Shared<Double>
    private let running = AtomicSlotBlock(count: 1)
    private let finished = DispatchSemaphore(value: 0)
    private var started = false

    init(rate: Shared<Double>) { self.rate = rate }

    func start(writingTo ring: SPSCRingView) throws -> PCMFormat {
        let sampleRate = rate.value
        running.u32(0).store(1)
        started = true
        let flag = running.u32(0)
        let done = finished
        Thread {
            let chunk = 128
            var frame = 0
            var buffer = [Float](repeating: 0, count: chunk * 2)
            let start = DispatchTime.now().uptimeNanoseconds
            while flag.load() != 0 {
                for f in 0..<chunk {
                    let value = encodeFrame(frame + f)
                    buffer[2 * f] = value
                    buffer[2 * f + 1] = -value
                }
                ring.write(buffer, frames: chunk)
                frame += chunk
                let due = start + UInt64(Double(frame) / sampleRate * 1e9)
                let now = DispatchTime.now().uptimeNanoseconds
                if due > now { usleep(useconds_t((due - now) / 1_000)) }
            }
            done.signal()
        }.start()
        return PCMFormat(sampleRate: sampleRate, channels: 2)
    }

    func stop() {
        guard started else { return }
        started = false
        running.u32(0).store(0)
        finished.wait()
    }

    var isStopped: Bool { running.u32(0).load() == 0 }
}

/// 실시간 속도로 렌더러를 당겨 결과를 모으는 가짜 DAC.
final class FakePlaybackDevice: AudioPlaybackDevice, @unchecked Sendable {
    let sampleRate: Double
    let bufferFrames: Int
    private let lock = NSLock()
    private var collected: [Float] = []
    private let running = AtomicSlotBlock(count: 1)
    private let finished = DispatchSemaphore(value: 0)
    private var started = false

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        bufferFrames = Int(sampleRate * 0.01)
    }

    var samples: [Float] { lock.withLock { collected } }
    func reset() { lock.withLock { collected.removeAll() } }

    var failStart = false

    func start(_ renderer: OutputRenderer) throws {
        if failStart { throw NDBusError("simulated AudioDeviceStart failure") }
        running.u32(0).store(1)
        started = true
        let flag = running.u32(0)
        let frames = bufferFrames
        let rate = sampleRate
        let done = finished
        Thread { [self] in
            var out = [Float](repeating: 0, count: frames * 2)
            var rendered = 0
            let start = DispatchTime.now().uptimeNanoseconds
            while flag.load() != 0 {
                out.withUnsafeMutableBufferPointer { renderer.render(into: $0.baseAddress!, frames: frames) }
                lock.withLock { collected.append(contentsOf: out) }
                rendered += frames
                let due = start + UInt64(Double(rendered) / rate * 1e9)
                let now = DispatchTime.now().uptimeNanoseconds
                if due > now { usleep(useconds_t((due - now) / 1_000)) }
            }
            done.signal()
        }.start()
    }

    func stop() {
        guard started else { return }
        started = false
        running.u32(0).store(0)
        finished.wait()
    }
}

final class RecordingVirtualMicSink: VirtualMicSink, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Float] = []
    private var seen: [PCMFormat] = []
    private var current: PCMFormat?

    var state: VirtualMicSinkState {
        lock.withLock { VirtualMicSinkState(backend: "test", isReady: true, isStreaming: current != nil, format: current, detail: "recording") }
    }
    /// 받아들일 최대 프레임 수(가득 찬 백엔드 링 흉내). nil이면 제한 없음.
    var acceptLimit: Int? {
        get { lock.withLock { limit } }
        set { lock.withLock { limit = newValue } }
    }
    private var limit: Int?
    private var boundaries = 0
    var discontinuities: Int { lock.withLock { boundaries } }

    func start(format: PCMFormat) throws { lock.withLock { current = format; seen.append(format) } }
    func write(_ samples: UnsafePointer<Float>, frames: Int) -> Int {
        lock.withLock {
            let n = min(frames, limit ?? frames)
            stored.append(contentsOf: UnsafeBufferPointer(start: samples, count: n * (current?.channels ?? 2)))
            return n
        }
    }
    func markDiscontinuity() { lock.withLock { boundaries += 1 } }
    func stop() { lock.withLock { current = nil } }
    var samples: [Float] { lock.withLock { stored } }
    var formats: [PCMFormat] { lock.withLock { seen } }
    var frameCount: Int { lock.withLock { stored.count / 2 } }
}

@MainActor
final class EngineProbe {
    var systemCaptures: [SystemCaptureSettings] = []
    var microphoneCaptures: [MicrophoneCapture.Configuration] = []
    var playback: FakePlaybackDevice?
    var playbackRates: [Double] = []
    var captures: [FakeClockedCapture] = []
    var playbackAttempts = 0
    var failPlaybackStarts = 0
}

final class Shared<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

func encodeFrame(_ index: Int) -> Float { Float(index & 0xF_FFFF) / 1_048_576 }

/// 새긴 프레임 번호가 끊김 없이 이어지고 비트까지 같은 가장 긴 구간(프레임 수).
/// `skipFade`면 소리가 시작된 뒤 2ms 페이드인 구간을 건너뜁니다.
func longestExactRun(_ samples: [Float], sampleRate: Double, skipFade: Bool) -> Int {
    let frames = samples.count / 2
    guard var f = (0..<frames).first(where: { samples[2 * $0] != 0 }) else { return 0 }
    if skipFade { f += Int(0.002 * sampleRate) + 1 }
    var best = 0
    while f < frames {
        let index = Int((samples[2 * f] * 1_048_576).rounded())
        var run = 0
        while f + run < frames {
            let expected = encodeFrame(index + run)
            let left = samples[2 * (f + run)], right = samples[2 * (f + run) + 1]
            guard left.bitPattern == expected.bitPattern, right.bitPattern == (-expected).bitPattern else { break }
            run += 1
        }
        best = max(best, run)
        f += max(run, 1)
    }
    return best
}

/// 실패했을 때 두 엔진 상태를 남겨 원인을 볼 수 있게 합니다.
@MainActor
func describe(_ engines: NDBusEngine...) -> String {
    engines.map { "\($0.role.rawValue): state=\($0.connectionState) peer=\($0.peerHost ?? "-") validated=\($0.isPeerValidated) err=\($0.lastError ?? "-")" }
        .joined(separator: " | ")
}

@MainActor
@discardableResult
func waitOnMain<T>(_ what: String, timeout: TimeInterval = 3, _ probe: () -> T?) async throws -> T {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if let value = probe() { return value }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    if let value = probe() { return value }
    throw NDBusError("timed out waiting for \(what)")
}
