import AudioToolbox
import CoreAudio
import Foundation

/// 캡처 IOProc의 입력 AudioBufferList를 interleaved SPSC 링으로 옮기는 POD 도우미. 할당·락 없음(반복은 while).
///
/// - interleaved·non-interleaved·모노(모든 출력 채널로 복제)·다채널(앞 채널 사용)을 받습니다.
/// - `skipChannels`: 앞쪽 입력 채널을 건너뜁니다(탭 집계 장치에서 겸용 하위 장치의 입력 채널).
/// - 버퍼마다 자기 길이·채널 수를 따로 봅니다. mData가 없거나 짧은 버퍼의 채널은 그 자리를 무음으로 채웁니다.
public struct CaptureRingWriter {
    public let ring: SPSCRingView
    public let skipChannels: Int
    let scratch: UnsafeMutablePointer<Float>
    let maxFrames: Int

    public static func make(ring: SPSCRingView, maxFrames: Int = 8_192, skipChannels: Int = 0) -> CaptureRingWriter {
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: maxFrames * ring.channels)
        scratch.initialize(repeating: 0, count: maxFrames * ring.channels)
        return CaptureRingWriter(ring: ring, skipChannels: skipChannels, scratch: scratch, maxFrames: maxFrames)
    }

    public func deallocate() { scratch.deallocate() }

    @discardableResult
    public func write(_ list: UnsafePointer<AudioBufferList>) -> Int {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        var frames = 0
        var totalChannels = 0
        var b = 0
        while b < buffers.count {
            let buffer = buffers[b]
            b += 1
            totalChannels += Int(buffer.mNumberChannels)
            if buffer.mNumberChannels > 0 { // IOProc 프레임 수: 비활성(nil) 버퍼도 크기는 알려 줌
                frames = max(frames, Int(buffer.mDataByteSize) / (Int(buffer.mNumberChannels) * MemoryLayout<Float>.size))
            }
        }
        let usable = totalChannels - skipChannels
        guard frames > 0, usable > 0 else { return 0 }
        let outChannels = ring.channels
        if skipChannels == 0, buffers.count == 1, Int(buffers[0].mNumberChannels) == outChannels, let data = buffers[0].mData {
            return ring.write(data.assumingMemoryBound(to: Float.self), frames: frames)
        }
        var written = 0
        var done = 0
        while done < frames {
            let n = min(maxFrames, frames - done)
            var c = 0
            while c < outChannels {
                // 모노 입력은 모든 출력 채널로 복제, 채널이 모자라면 무음.
                let wanted = usable == 1 ? skipChannels : (c < usable ? skipChannels + c : -1)
                var filled = 0
                var base = 0
                var k = 0
                while wanted >= 0 && k < buffers.count {
                    let buffer = buffers[k]
                    k += 1
                    let stride = Int(buffer.mNumberChannels)
                    defer { base += stride }
                    guard wanted >= base && wanted < base + stride else { continue }
                    if stride > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) {
                        let capacity = Int(buffer.mDataByteSize) / (stride * MemoryLayout<Float>.size)
                        let offset = wanted - base
                        let count = min(n, max(0, capacity - done))
                        while filled < count {
                            scratch[filled * outChannels + c] = data[(done + filled) * stride + offset]
                            filled += 1
                        }
                    }
                    break
                }
                while filled < n { scratch[filled * outChannels + c] = 0; filled += 1 }
                c += 1
            }
            written += ring.write(scratch, frames: n)
            done += n
        }
        return written
    }
}

// MARK: - Process Tap 시스템 사운드 캡처 (원격 맥)

/// `AudioHardwareCreateProcessTap` + `CATapDescription`으로 원격 맥 시스템 출력을 캡처합니다.
///
/// - 기본은 `.unmuted`: 원격 맥 스피커에서도 계속 소리가 나고, 같은 소리가 메인 맥으로도 갑니다.
/// - `muteLocalSpeaker = true`면 `.mutedWhenTapped`: 탭이 도는 동안만 원격 맥 스피커를 끕니다.
/// - 자기 프로세스(`ProcessInfo.processInfo.processIdentifier`)는 `excludeProcesses`로 빼서 되먹임(하울링)을 막습니다.
/// - 탭은 언제나 한 출력 장치의 0번 스트림만 잡습니다(`initExcludingProcesses:andDeviceUID:withStream:`).
///   `outputDeviceUID`가 nil이면 시작 순간의 시스템 기본 출력 UID를 찾아 그 장치로 지정하므로,
///   다른 장치(예: 모니터 스피커)의 소리가 섞이거나 음소거되지 않습니다. 기본 출력이 바뀌면 엔진이 탭을 다시 엽니다.
/// - 탭 형식이 그 스트림의 실제 가상 포맷(샘플레이트·채널)과 같은지 확인합니다.
/// - 사용하려면 앱에 오디오 캡처 권한(`NSAudioCaptureUsageDescription`)이 필요합니다.
@available(macOS 14.2, *)
public final class SystemAudioTapCapture: @unchecked Sendable {
    public struct Configuration: Sendable, Equatable {
        public var muteLocalSpeaker = false
        /// 탭할 출력 장치(nil = 시작 순간의 시스템 기본 출력).
        public var outputDeviceUID: String?
        public var preset: BufferPreset = .hifiStable
        public init(muteLocalSpeaker: Bool = false, outputDeviceUID: String? = nil, preset: BufferPreset = .hifiStable) {
            self.muteLocalSpeaker = muteLocalSpeaker
            self.outputDeviceUID = outputDeviceUID
            self.preset = preset
        }
    }

    public let configuration: Configuration
    public private(set) var format: PCMFormat?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var writer: UnsafeMutablePointer<CaptureRingWriter>?

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    deinit { stop() }

    /// 이 프로세스의 CoreAudio 프로세스 객체 ID. 먼저 HAL에 연결(기본 출력 장치 조회)해 객체가 생기게 합니다.
    public static func ownProcessObjectID() -> AudioObjectID? {
        _ = AudioDeviceManager.defaultDeviceID(.output)
        return processObjectID(pid: ProcessInfo.processInfo.processIdentifier)
    }

    public static func processObjectID(pid: pid_t) -> AudioObjectID? {
        var pid = pid
        var address = HAL.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    /// `deviceUID` 장치 0번 스트림으로 가는 모든 프로세스 출력 중 `excludedProcesses`만 뺀 탭.
    public static func makeTapDescription(muteLocalSpeaker: Bool, excludedProcesses: [AudioObjectID],
                                          deviceUID: String) -> CATapDescription {
        let description = CATapDescription(excludingProcesses: excludedProcesses, deviceUID: deviceUID, stream: 0)
        description.name = "NDBus System Tap"
        description.isPrivate = true
        description.muteBehavior = muteLocalSpeaker ? .mutedWhenTapped : .unmuted
        return description
    }

    /// 탭 → 비공개 집계 장치 → IOProc → `ring`. 탭 형식(샘플레이트 = 탭 대상 장치 레이트)을 돌려줍니다.
    /// 중간에 실패하면 만든 탭·집계 장치·IOProc을 모두 정리한 뒤 오류를 던집니다.
    @discardableResult
    public func start(writingTo ring: SPSCRingView) throws -> PCMFormat {
        stop()
        do {
            return try open(ring: ring)
        } catch {
            stop()
            throw error
        }
    }

    private func open(ring: SPSCRingView) throws -> PCMFormat {
        guard let own = Self.ownProcessObjectID() else {
            throw NDBusError("cannot resolve own CoreAudio process object (needed to exclude self)")
        }
        let requested = configuration.outputDeviceUID
        guard let outputID = AudioDeviceManager.deviceID(uid: requested, scope: .output),
              let outputUID = AudioDeviceManager.uid(of: outputID) else {
            throw NDBusError("output device to tap not found: \(requested ?? "default")")
        }
        let description = Self.makeTapDescription(muteLocalSpeaker: configuration.muteLocalSpeaker,
                                                  excludedProcesses: [own], deviceUID: outputUID)
        var tap = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else { throw NDBusError("AudioHardwareCreateProcessTap failed (audio capture permission?)", status: status) }
        tapID = tap
        let streamFormat = try HAL.value(tap, HAL.address(kAudioTapPropertyFormat), initial: AudioStreamBasicDescription())
        guard streamFormat.isFloat32LinearPCM, streamFormat.mChannelsPerFrame > 0, streamFormat.mSampleRate > 0 else {
            throw NDBusError("tap format is not 32-bit float PCM")
        }
        guard let streamZero = AudioDeviceManager.streamVirtualFormats(outputID, scope: .output).first,
              streamZero.mSampleRate == streamFormat.mSampleRate,
              streamZero.mChannelsPerFrame == streamFormat.mChannelsPerFrame else {
            throw NDBusError("tap format \(streamFormat.mSampleRate)Hz/\(streamFormat.mChannelsPerFrame)ch does not match output stream 0")
        }
        // Apple 문서 구성: 시계 = 탭 대상 출력 장치(하위 장치 1개) + 탭 목록.
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "\(AudioDeviceManager.privateDevicePrefix) \(getpid())",
            kAudioAggregateDeviceUIDKey: "com.ndbus.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        var aggregateDevice = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateDevice)
        guard status == noErr else { throw NDBusError("AudioHardwareCreateAggregateDevice failed", status: status) }
        aggregateID = aggregateDevice
        AudioDeviceManager.setBufferFrameSize(configuration.preset.ioBufferFrames(sampleRate: streamFormat.mSampleRate),
                                              device: aggregateDevice)
        // 입출력 겸용 하위 장치(USB 인터페이스 등)는 자기 입력 채널을 집계 입력 앞쪽에 둡니다. 그만큼 건너뛰고,
        // 채널 합이 맞지 않으면 엉뚱한 채널(마이크)을 캡처하지 않도록 시작을 거부합니다.
        // shortcut: 하위 장치 입력 뒤에 탭 스트림이 온다는 순서는 실기 TCC 실행으로 확인하지 못했습니다. 겸용 장치에서 첫 실기 테스트 때 확인하세요.
        let subInputs = HAL.channelCount(outputID, scope: kAudioObjectPropertyScopeInput)
        let aggregateInputs = HAL.channelCount(aggregateDevice, scope: kAudioObjectPropertyScopeInput)
        let tapChannels = Int(streamFormat.mChannelsPerFrame)
        guard aggregateInputs == subInputs + tapChannels else {
            throw NDBusError("unexpected tap aggregate layout: \(aggregateInputs) inputs, sub-device \(subInputs), tap \(tapChannels)")
        }
        guard AudioDeviceManager.streamsAreFloat32(aggregateDevice, scope: .input) else {
            throw NDBusError("tap aggregate input is not 32-bit float")
        }
        let writer = UnsafeMutablePointer<CaptureRingWriter>.allocate(capacity: 1)
        writer.initialize(to: .make(ring: ring, skipChannels: subInputs))
        self.writer = writer
        var proc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcID(aggregateDevice, captureIOProc, writer, &proc)
        guard status == noErr, let proc else { throw NDBusError("AudioDeviceCreateIOProcID failed", status: status) }
        procID = proc
        status = AudioDeviceStart(aggregateDevice, proc)
        guard status == noErr else { throw NDBusError("AudioDeviceStart(tap aggregate) failed", status: status) }
        let format = PCMFormat(sampleRate: streamFormat.mSampleRate, channels: ring.channels)
        self.format = format
        return format
    }

    public func stop() {
        if aggregateID != kAudioObjectUnknown, let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
        if let writer {
            writer.pointee.deallocate()
            writer.deinitialize(count: 1)
            writer.deallocate()
        }
        writer = nil
        format = nil
    }
}

/// 실시간 IOProc: 입력 버퍼를 링으로 복사만 합니다.
private let captureIOProc: AudioDeviceIOProc = { _, _, inputData, _, _, _, clientData in
    guard let clientData else { return noErr }
    clientData.assumingMemoryBound(to: CaptureRingWriter.self).pointee.write(inputData)
    return noErr
}

// MARK: - 마이크 캡처 (메인 맥)

/// 메인 맥 마이크 공유 캡처(독점 hog 모드 없음 → 다른 앱도 같은 마이크를 동시에 씀).
///
/// - `voiceProcessing == false`(기본): `kAudioUnitSubType_HALOutput` 원음 그대로.
/// - `voiceProcessing == true`: Apple `kAudioUnitSubType_VoiceProcessingIO`(AEC·노이즈 억제).
/// - 고른 장치가 실제로 적용됐는지 다시 읽어 확인하고, 하드웨어 입력 포맷에 맞춘 클라이언트 포맷을
///   초기화 뒤 다시 읽어 그 값으로 스트림 형식을 정합니다. 어느 단계든 실패하면 오류를 던집니다.
/// - 사용하려면 앱에 마이크 권한(`NSMicrophoneUsageDescription`)이 필요합니다.
public final class MicrophoneCapture: @unchecked Sendable {
    public struct Configuration: Sendable, Equatable {
        public var deviceUID: String?
        public var voiceProcessing = false
        public var preset: BufferPreset = .hifiStable
        public init(deviceUID: String? = nil, voiceProcessing: Bool = false, preset: BufferPreset = .hifiStable) {
            self.deviceUID = deviceUID
            self.voiceProcessing = voiceProcessing
            self.preset = preset
        }
    }

    struct RenderContext {
        var unit: AudioUnit
        var list: UnsafeMutablePointer<AudioBufferList>
        var buffer: UnsafeMutablePointer<Float>
        var maxFrames: Int
        var channels: Int
        var writer: CaptureRingWriter
    }

    public let configuration: Configuration
    public private(set) var format: PCMFormat?
    private var unit: AudioUnit?
    private var context: UnsafeMutablePointer<RenderContext>?

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    deinit { stop() }

    /// 토글에 따른 AudioUnit 서브타입.
    public static func audioUnitSubType(voiceProcessing: Bool) -> OSType {
        voiceProcessing ? kAudioUnitSubType_VoiceProcessingIO : kAudioUnitSubType_HALOutput
    }

    /// 이 맥에 해당 AudioUnit이 있는지(권한 없이 확인 가능).
    public static func isAudioUnitAvailable(voiceProcessing: Bool) -> Bool {
        var description = componentDescription(voiceProcessing: voiceProcessing)
        return AudioComponentFindNext(nil, &description) != nil
    }

    static func componentDescription(voiceProcessing: Bool) -> AudioComponentDescription {
        AudioComponentDescription(componentType: kAudioUnitType_Output,
                                  componentSubType: audioUnitSubType(voiceProcessing: voiceProcessing),
                                  componentManufacturer: kAudioUnitManufacturer_Apple,
                                  componentFlags: 0, componentFlagsMask: 0)
    }

    @discardableResult
    public func start(writingTo ring: SPSCRingView) throws -> PCMFormat {
        stop()
        do {
            return try open(ring: ring)
        } catch {
            stop()
            throw error
        }
    }

    private func check(_ status: OSStatus, _ what: String) throws {
        guard status == noErr else { throw NDBusError(what, status: status) }
    }

    private func open(ring: SPSCRingView) throws -> PCMFormat {
        guard let deviceID = AudioDeviceManager.deviceID(uid: configuration.deviceUID, scope: .input) else {
            throw NDBusError("input device not found: \(configuration.deviceUID ?? "default")")
        }
        var description = Self.componentDescription(voiceProcessing: configuration.voiceProcessing)
        guard let component = AudioComponentFindNext(nil, &description) else { throw NDBusError("audio unit not found") }
        var newUnit: AudioUnit?
        try check(AudioComponentInstanceNew(component, &newUnit), "AudioComponentInstanceNew failed")
        guard let unit = newUnit else { throw NDBusError("AudioComponentInstanceNew returned nil") }
        self.unit = unit

        var on: UInt32 = 1
        var off: UInt32 = 0
        let u32 = UInt32(MemoryLayout<UInt32>.size)
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, u32),
                  "enable mic input failed")
        let outputOff = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &off, u32)
        // VPIO는 반향 기준 신호 때문에 출력 버스를 끄지 못할 수 있습니다. 그때는 렌더 콜백을 달지 않아 무음 출력입니다.
        if !configuration.voiceProcessing { try check(outputOff, "disable AUHAL output failed") }

        var device = deviceID
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &device, UInt32(MemoryLayout<AudioObjectID>.size)), "select mic device failed")
        var applied = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try check(AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &applied, &size),
                  "read mic device failed")
        guard applied == deviceID else { throw NDBusError("mic device not applied (wanted \(deviceID), got \(applied))") }

        var hardware = AudioStreamBasicDescription()
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hardware, &size),
                  "read mic hardware format failed")
        let rate = hardware.mSampleRate > 0 ? hardware.mSampleRate : (AudioDeviceManager.nominalSampleRate(deviceID) ?? 0)
        guard rate > 0, hardware.mChannelsPerFrame > 0 else { throw NDBusError("mic hardware format invalid") }

        AudioDeviceManager.setBufferFrameSize(configuration.preset.ioBufferFrames(sampleRate: rate), device: deviceID)
        let deviceBuffer = Int(AudioDeviceManager.bufferFrameSize(deviceID) ?? 512)
        var maxFrames = UInt32(max(4_096, deviceBuffer * 2))
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, u32),
                  "set mic max frames failed")
        size = u32
        try check(AudioUnitGetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, &size),
                  "read mic max frames failed")

        let wantedChannels = UInt32(min(2, Int(hardware.mChannelsPerFrame)))
        var client = AudioStreamBasicDescription.float32Interleaved(sampleRate: rate, channels: wantedChannels)
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1,
                                       &client, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)), "set mic client format failed")
        try check(AudioUnitInitialize(unit), "AudioUnitInitialize failed")
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &client, &size),
                  "read mic client format failed")
        guard client.isFloat32LinearPCM, client.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              client.mChannelsPerFrame >= 1, client.mSampleRate > 0 else {
            throw NDBusError("mic client format is not interleaved 32-bit float")
        }
        let channels = Int(client.mChannelsPerFrame)

        let list = AudioBufferList.allocate(maximumBuffers: 1).unsafeMutablePointer
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: Int(maxFrames) * channels)
        buffer.initialize(repeating: 0, count: Int(maxFrames) * channels)
        let context = UnsafeMutablePointer<RenderContext>.allocate(capacity: 1)
        context.initialize(to: RenderContext(unit: unit, list: list, buffer: buffer, maxFrames: Int(maxFrames),
                                             channels: channels, writer: .make(ring: ring)))
        self.context = context
        var callback = AURenderCallbackStruct(inputProc: microphoneInputProc, inputProcRefCon: context)
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                                       &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "set mic input callback failed")
        try check(AudioOutputUnitStart(unit), "AudioOutputUnitStart failed (microphone permission?)")
        let format = PCMFormat(sampleRate: client.mSampleRate, channels: ring.channels)
        self.format = format
        return format
    }

    public func stop() {
        if let unit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        unit = nil
        if let context {
            context.pointee.writer.deallocate()
            context.pointee.buffer.deallocate()
            free(context.pointee.list)
            context.deinitialize(count: 1)
            context.deallocate()
        }
        context = nil
        format = nil
    }
}

/// 실시간 입력 콜백: 미리 할당한 버퍼로 AudioUnitRender 후 링에 복사.
private let microphoneInputProc: AURenderCallback = { refCon, flags, timeStamp, bus, frames, _ in
    let context = refCon.assumingMemoryBound(to: MicrophoneCapture.RenderContext.self)
    guard Int(frames) <= context.pointee.maxFrames else { return kAudioUnitErr_TooManyFramesToProcess }
    let list = context.pointee.list
    list.pointee.mNumberBuffers = 1
    list.pointee.mBuffers.mNumberChannels = UInt32(context.pointee.channels)
    list.pointee.mBuffers.mDataByteSize = frames * UInt32(context.pointee.channels * MemoryLayout<Float>.size)
    list.pointee.mBuffers.mData = UnsafeMutableRawPointer(context.pointee.buffer)
    let status = AudioUnitRender(context.pointee.unit, flags, timeStamp, bus, frames, list)
    guard status == noErr else { return status }
    context.pointee.writer.write(list)
    return noErr
}

extension AudioStreamBasicDescription {
    var isFloat32LinearPCM: Bool {
        mFormatID == kAudioFormatLinearPCM && mFormatFlags & kAudioFormatFlagIsFloat != 0 && mBitsPerChannel == 32
    }

    static func float32Interleaved(sampleRate: Double, channels: UInt32) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4 * channels, mFramesPerPacket: 1, mBytesPerFrame: 4 * channels,
            mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
    }
}

// MARK: - 출력 재생기 (메인 맥)

/// 출력 장치에 HAL IOProc을 직접 붙여 `OutputRenderer`를 재생합니다(AUHAL 변환기·믹서를 거치지 않음).
/// 출력 스트림 가상 포맷(kAudioStreamPropertyVirtualFormat)이 32-bit float이 아니면 시작하지 않습니다.
public final class AudioOutputPlayer: @unchecked Sendable {
    public let deviceID: AudioObjectID
    public let renderer: OutputRenderer
    private var procID: AudioDeviceIOProcID?

    public init(deviceID: AudioObjectID, renderer: OutputRenderer) {
        self.deviceID = deviceID
        self.renderer = renderer
    }

    deinit { stop() }

    public var isRunning: Bool { procID != nil }

    public func start(bufferFrames: UInt32? = nil) throws {
        guard procID == nil else { return }
        guard AudioDeviceManager.streamsAreFloat32(deviceID, scope: .output) else {
            throw NDBusError("output device virtual format is not 32-bit float (hog/integer mode?)")
        }
        if let bufferFrames { AudioDeviceManager.setBufferFrameSize(bufferFrames, device: deviceID) }
        var proc: AudioDeviceIOProcID?
        var status = AudioDeviceCreateIOProcID(deviceID, outputIOProc, renderer.statePointer, &proc)
        guard status == noErr, let proc else { throw NDBusError("AudioDeviceCreateIOProcID(output) failed", status: status) }
        status = AudioDeviceStart(deviceID, proc)
        guard status == noErr else {
            AudioDeviceDestroyIOProcID(deviceID, proc)
            throw NDBusError("AudioDeviceStart(output) failed", status: status)
        }
        procID = proc
    }

    public func stop() {
        guard let procID else { return }
        AudioDeviceStop(deviceID, procID)
        AudioDeviceDestroyIOProcID(deviceID, procID)
        self.procID = nil
    }
}

/// 실시간 출력 IOProc: POD 렌더 상태만 만집니다.
private let outputIOProc: AudioDeviceIOProc = { _, _, _, _, outputData, _, clientData in
    guard let clientData else { return noErr }
    clientData.assumingMemoryBound(to: OutputRenderState.self).pointee
        .render(bufferList: UnsafeMutableAudioBufferListPointer(outputData))
    return noErr
}

// MARK: - 샘플레이트 매칭

/// 원격 맥(소스) 출력 장치와 메인 맥(싱크) 출력 장치의 샘플레이트를 맞추는 계획.
public enum SampleRatePlan: Sendable, Equatable {
    /// 이미 같음: 리샘플링 없음.
    case matched(Double)
    /// 원격 맥 출력 장치를 싱크(DAC) 레이트로 바꿈(DAC 현재 설정을 존중).
    case setSource(Double)
    /// 메인 맥 출력 장치를 소스 레이트로 바꿈.
    case setSink(Double)
    /// 둘 다 불가: ASRC가 소스→싱크 변환.
    case resample(source: Double, sink: Double)

    public var avoidsResampling: Bool {
        if case .resample = self { return false }
        return true
    }
}

public enum SampleRatePolicy {
    public static func plan(sourceRate: Double, sourceSupported: [Double], sinkRate: Double, sinkSupported: [Double]) -> SampleRatePlan {
        if sourceRate == sinkRate { return .matched(sinkRate) }
        if sourceSupported.contains(sinkRate) { return .setSource(sinkRate) }
        if sinkSupported.contains(sourceRate) { return .setSink(sourceRate) }
        return .resample(source: sourceRate, sink: sinkRate)
    }
}
