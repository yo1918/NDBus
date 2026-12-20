import AudioToolbox
import CoreAudio
import XCTest
@testable import NDBusCore

/// 실기 CoreAudio 장치 열거, Process Tap 설정(기본 unmuted·자기 앱 제외), 순수 AUHAL 마이크 캡처.
final class CaptureAndDeviceTests: XCTestCase {
    func testLiveDeviceEnumerationOnThisMac() throws {
        let devices = try AudioDeviceManager.devices()
        XCTAssertFalse(devices.isEmpty, "실제 HAL 장치가 하나 이상 있어야 함")
        for device in devices {
            print("[device] id=\(device.id) \(device.name) uid=\(device.uid) in=\(device.inputChannels) out=\(device.outputChannels) rate=\(device.nominalSampleRate) rates=\(device.availableSampleRates.map { Int($0) }) defaultIn=\(device.isDefaultInput) defaultOut=\(device.isDefaultOutput)")
            XCTAssertFalse(device.uid.isEmpty)
            XCTAssertFalse(device.name.isEmpty)
            XCTAssertGreaterThan(device.inputChannels + device.outputChannels, 0)
            XCTAssertGreaterThan(device.nominalSampleRate, 0)
            XCTAssertEqual(AudioDeviceManager.deviceID(uid: device.uid, scope: .output), device.id, "UID → DeviceID 역변환")
        }
        let output = try XCTUnwrap(devices.first(where: \.isDefaultOutput), "기본 출력 장치")
        XCTAssertGreaterThan(output.outputChannels, 0)
        XCTAssertFalse(output.availableSampleRates.isEmpty)
        XCTAssertEqual(AudioDeviceManager.defaultDeviceID(.output), output.id)
        XCTAssertEqual(devices.filter(\.isDefaultOutput).count, 1)
        if let input = devices.first(where: \.isDefaultInput) { XCTAssertGreaterThan(input.inputChannels, 0) }
        XCTAssertFalse(devices.contains { $0.name.hasPrefix(AudioDeviceManager.privateDevicePrefix) }, "우리 탭 집계 장치는 목록에서 뺌")
        XCTAssertFalse(devices.contains { AudioDeviceManager.isInternalVoiceProcessingAggregate(uid: $0.uid, name: $0.name) },
                       "Apple VPIO 내부 임시 집계 장치는 목록에서 뺌")
    }

    func testInternalVoiceProcessingAggregateFilter() {
        XCTAssertTrue(AudioDeviceManager.isInternalVoiceProcessingAggregate(
            uid: "VPAUAggregateAudioDevice-0x12345678", name: "VPAUAggregateAudioDevice-0x12345678"))
        XCTAssertTrue(AudioDeviceManager.isInternalVoiceProcessingAggregate(
            uid: "VPAUAggregateAudioDevice-0xdeadbeef", name: "Aggregate"))
        XCTAssertTrue(AudioDeviceManager.isInternalVoiceProcessingAggregate(
            uid: "custom-uid", name: "VPAUAggregateAudioDevice-0x1"))
        XCTAssertFalse(AudioDeviceManager.isInternalVoiceProcessingAggregate(
            uid: "AppleUSBAudioEngine:Generic:USB Hi-Fi DAC:00000001:1", name: "USB Hi-Fi DAC"))
        XCTAssertFalse(AudioDeviceManager.isInternalVoiceProcessingAggregate(
            uid: "AppleUSBAudioEngine:Generic:USB Condenser Mic:00000002:1", name: "USB Condenser Mic"))
    }

    func testHotPlugObserverRegistersAndUnregisters() {
        let manager = AudioDeviceManager()
        manager.startObserving(callbackQueue: DispatchQueue(label: "hp")) {}
        manager.stopObserving()
    }

    @available(macOS 14.2, *)
    func testProcessTapDescriptionTargetsConcreteDeviceUnmutedAndExcludesOwnProcess() throws {
        let own = try XCTUnwrap(SystemAudioTapCapture.ownProcessObjectID(), "자기 PID → CoreAudio 프로세스 객체(HAL 연결 후)")
        let defaultOutput = try XCTUnwrap(AudioDeviceManager.defaultDeviceID(.output))
        let uid = try XCTUnwrap(AudioDeviceManager.uid(of: defaultOutput))
        print("[tap] own pid=\(ProcessInfo.processInfo.processIdentifier) processObject=\(own) default output=\(uid)")
        XCTAssertEqual(SystemAudioTapCapture.Configuration().muteLocalSpeaker, false, "기본 = 맥미니에서도 소리 남")
        XCTAssertNil(SystemAudioTapCapture.Configuration().outputDeviceUID, "nil = 시작 순간의 기본 출력 UID로 해석")

        let unmuted = SystemAudioTapCapture.makeTapDescription(muteLocalSpeaker: false, excludedProcesses: [own], deviceUID: uid)
        XCTAssertEqual(unmuted.muteBehavior, CATapMuteBehavior.unmuted)
        XCTAssertEqual(unmuted.deviceUID, uid, "탭 자체에 장치 지정: 다른 장치 소리가 섞이거나 음소거되지 않음")
        XCTAssertEqual(unmuted.stream, 0, "그 장치의 0번 스트림")
        XCTAssertTrue(unmuted.isExclusive, "exclusive = processes 목록을 '제외' 목록으로 씀")
        XCTAssertEqual(unmuted.processes, [own], "자기 프로세스 제외 → 하울링 차단")
        XCTAssertTrue(unmuted.isPrivate)

        let muted = SystemAudioTapCapture.makeTapDescription(muteLocalSpeaker: true, excludedProcesses: [own], deviceUID: uid)
        XCTAssertEqual(muted.muteBehavior, CATapMuteBehavior.mutedWhenTapped, "muteLocalSpeaker → 탭 중 그 장치만 음소거")

        // 탭 형식이 맞춰질 0번 스트림의 실제 가상 포맷(레이트·채널, 32-bit float)
        let streamZero = try XCTUnwrap(AudioDeviceManager.streamVirtualFormats(defaultOutput, scope: .output).first)
        print("[tap] stream0 \(streamZero.mSampleRate)Hz \(streamZero.mChannelsPerFrame)ch float32=\(streamZero.isFloat32LinearPCM)")
        XCTAssertTrue(AudioDeviceManager.streamsAreFloat32(defaultOutput, scope: .output), "IOProc 가상 포맷 = 32-bit float")
        XCTAssertGreaterThan(streamZero.mChannelsPerFrame, 0)
    }

    func testCaptureWriterHandlesInactiveShortAndDuplexBuffers() {
        let ring = SPSCRingBuffer(capacityFrames: 1_024, channels: 2)
        let a = UnsafeMutablePointer<Float>.allocate(capacity: 64), b = UnsafeMutablePointer<Float>.allocate(capacity: 32)
        defer { a.deallocate(); b.deallocate() }
        for i in 0..<64 { a[i] = Float(i) }
        for i in 0..<32 { b[i] = -Float(i) }
        // [겸용 장치 입력 2ch(비활성 nil)] [탭 L] [탭 R(짧음)]
        let list = AudioBufferList.allocate(maximumBuffers: 3)
        defer { free(list.unsafeMutablePointer) }
        list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(64 * 8), mData: nil)
        list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(64 * 4), mData: a)
        list[2] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(32 * 4), mData: b)
        let writer = CaptureRingWriter.make(ring: ring.view, skipChannels: 2)
        defer { writer.deallocate() }
        XCTAssertEqual(writer.write(UnsafePointer(list.unsafePointer)), 64)
        var out = [Float](repeating: 9, count: 128)
        ring.view.read(into: &out, frames: 64)
        XCTAssertEqual(stride(from: 0, to: 128, by: 2).map { out[$0] }, (0..<64).map(Float.init), "앞 2채널을 건너뛰고 탭 L")
        XCTAssertEqual(stride(from: 1, to: 64, by: 2).map { out[$0] }, (0..<32).map { -Float($0) }, "탭 R")
        XCTAssertEqual(stride(from: 65, to: 128, by: 2).map { out[$0] }, [Float](repeating: 0, count: 32), "짧은 버퍼 뒤는 무음")

        // 비활성 버퍼가 원하는 채널 자리면 다음 버퍼를 음수 오프셋으로 읽지 않고 그 채널을 무음으로 둡니다.
        list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(64 * 4), mData: nil)
        let plain = CaptureRingWriter.make(ring: ring.view, skipChannels: 2)
        defer { plain.deallocate() }
        XCTAssertEqual(plain.write(UnsafePointer(list.unsafePointer)), 64)
        ring.view.read(into: &out, frames: 64)
        XCTAssertEqual(stride(from: 0, to: 128, by: 2).map { out[$0] }, [Float](repeating: 0, count: 64))
        XCTAssertEqual(stride(from: 1, to: 64, by: 2).map { out[$0] }, (0..<32).map { -Float($0) })
        XCTAssertEqual(stride(from: 65, to: 128, by: 2).map { out[$0] }, [Float](repeating: 0, count: 32))
    }

    /// 실제 탭 생성은 오디오 캡처 권한(TCC) 창을 띄울 수 있어 NDBUS_LIVE_TAP=1 일 때만 돌립니다.
    @available(macOS 14.2, *)
    func testLiveProcessTapCapture() throws {
        guard ProcessInfo.processInfo.environment["NDBUS_LIVE_TAP"] == "1" else {
            throw XCTSkip("NDBUS_LIVE_TAP=1 일 때만 실행(오디오 캡처 권한 필요)")
        }
        let ring = SPSCRingBuffer(capacityFrames: 65_536, channels: 2)
        let capture = SystemAudioTapCapture()
        let format = try capture.start(writingTo: ring.view)
        defer { capture.stop() }
        print("[tap] live format \(format)")
        XCTAssertTrue(HiResSampleRate.isSupported(format.sampleRate) || format.sampleRate > 0)
        usleep(500_000)
        XCTAssertGreaterThan(ring.view.availableToRead, 0, "IOProc이 링에 프레임을 씀(무음이어도 프레임은 옴)")
    }

    func testMicrophoneCaptureUsesPureAUHAL() {
        XCTAssertEqual(MicrophoneCapture.Configuration(), MicrophoneCapture.Configuration(deviceUID: nil, preset: .hifiStable))
        XCTAssertEqual(MicrophoneCapture.audioUnitSubType, kAudioUnitSubType_HALOutput)
        XCTAssertTrue(MicrophoneCapture.isAudioUnitAvailable(), "AUHAL 존재")
    }

    /// 실제 마이크 캡처는 마이크 권한 창을 띄울 수 있어 NDBUS_LIVE_MIC=1 일 때만 돌립니다.
    func testLiveMicrophoneCaptureSharedMode() throws {
        guard ProcessInfo.processInfo.environment["NDBUS_LIVE_MIC"] == "1" else {
            throw XCTSkip("NDBUS_LIVE_MIC=1 일 때만 실행(마이크 권한 필요)")
        }
        let ring = SPSCRingBuffer(capacityFrames: 65_536, channels: 2)
        let capture = MicrophoneCapture()
        let format = try capture.start(writingTo: ring.view)
        usleep(500_000)
        capture.stop()
        print("[mic] format=\(format) frames=\(ring.view.availableToRead)")
        XCTAssertGreaterThan(ring.view.availableToRead, 0)
    }

    func testSampleRatePolicyAvoidsResamplingWheneverPossible() {
        let all = HiResSampleRate.supported
        XCTAssertEqual(SampleRatePolicy.plan(sourceRate: 96_000, sourceSupported: all, sinkRate: 96_000, sinkSupported: all), .matched(96_000))
        XCTAssertEqual(SampleRatePolicy.plan(sourceRate: 48_000, sourceSupported: all, sinkRate: 192_000, sinkSupported: all), .setSource(192_000),
                       "DAC 현재 레이트를 존중해 맥미니를 맞춤")
        XCTAssertEqual(SampleRatePolicy.plan(sourceRate: 48_000, sourceSupported: [44_100, 48_000], sinkRate: 88_200, sinkSupported: all), .setSink(48_000))
        let plan = SampleRatePolicy.plan(sourceRate: 48_000, sourceSupported: [48_000], sinkRate: 44_100, sinkSupported: [44_100])
        XCTAssertEqual(plan, .resample(source: 48_000, sink: 44_100))
        XCTAssertFalse(plan.avoidsResampling)
    }

    func testConfigStorePersistsAndRestores() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ndbus-config-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = NDBusConfigStore(fileURL: url)
        let defaults = store.load()
        XCTAssertFalse(defaults.masterEnabled, "파일 없으면 기본값")
        XCTAssertEqual(defaults.volume, 1)
        XCTAssertFalse(defaults.muteRemoteSpeaker)
        var config = NDBusConfig()
        config.masterEnabled = true
        config.volume = 0.42
        config.outputDeviceUID = "USB-DAC-UID"
        config.bufferPreset = .lowLatency
        config.localMicToRemote = true
        config.manualPeerHost = "169.254.10.20"
        config.languageOverride = "ja"
        config.hasCompletedSetup = true
        try store.save(config)
        XCTAssertEqual(NDBusConfigStore(fileURL: url).load(), config, "Restores saved configuration cleanly")

        // Backward compatibility with legacy config keys and role names
        let legacyJSON = """
        {
          "masterEnabled": true,
          "macMiniOutputToStudio": false,
          "muteMacMiniSpeaker": true,
          "studioMicToMacMini": true,
          "macMiniOutputDeviceUID": "remote-dac",
          "roleOverride": "studioController"
        }
        """
        try Data(legacyJSON.utf8).write(to: url)
        let migrated = store.load()
        XCTAssertTrue(migrated.masterEnabled)
        XCTAssertFalse(migrated.remoteOutputToLocal)
        XCTAssertTrue(migrated.muteRemoteSpeaker)
        XCTAssertTrue(migrated.localMicToRemote)
        XCTAssertEqual(migrated.remoteOutputDeviceUID, "remote-dac")
        XCTAssertEqual(migrated.roleOverride, .controller)
        XCTAssertTrue(migrated.hasCompletedSetup, "Legacy active config skips first-run onboarding")

        // Empty JSON object defaults to showing setup guide
        try Data("{}".utf8).write(to: url)
        XCTAssertFalse(store.load().hasCompletedSetup)

        // Partial and corrupt config handling
        try Data(#"{"masterEnabled":true}"#.utf8).write(to: url)
        XCTAssertTrue(store.load().masterEnabled)
        XCTAssertTrue(store.load().hasCompletedSetup)
        XCTAssertEqual(store.load().bufferPreset, .hifiStable)
        try Data("not json".utf8).write(to: url)
        XCTAssertFalse(store.load().masterEnabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("corrupt").path))
        try? FileManager.default.removeItem(at: url.appendingPathExtension("corrupt"))
    }

    func testLegacyConfigJSONWithRemovedVoiceProcessingKeyDecodesCleanly() throws {
        let json = """
        {
            "masterEnabled": true,
            "remoteOutputToLocal": true,
            "localMicToRemote": true,
            "voiceProcessingEnabled": true,
            "volume": 0.9,
            "bufferPreset": "lowLatency"
        }
        """
        let decoded = try JSONDecoder().decode(NDBusConfig.self, from: Data(json.utf8))
        XCTAssertTrue(decoded.masterEnabled)
        XCTAssertTrue(decoded.remoteOutputToLocal)
        XCTAssertTrue(decoded.localMicToRemote)
        XCTAssertEqual(decoded.volume, 0.9, accuracy: 1e-6)
        XCTAssertEqual(decoded.bufferPreset, .lowLatency)
    }
}
