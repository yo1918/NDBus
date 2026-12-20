import CoreAudio
import Foundation

/// CoreAudio HAL 속성 읽기·쓰기 도우미(실시간 스레드에서 쓰지 않음).
enum HAL {
    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func has(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        return AudioObjectHasProperty(object, &address)
    }

    static func value<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, initial: T) throws -> T {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        guard status == noErr else { throw NDBusError("HAL get '\(fourCC(address.mSelector))'", status: status) }
        return value
    }

    static func set<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) throws {
        var address = address
        var value = value
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), $0)
        }
        guard status == noErr else { throw NDBusError("HAL set '\(fourCC(address.mSelector))'", status: status) }
    }

    static func array<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, element: T) throws -> [T] {
        var address = address
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size)
        guard status == noErr else { throw NDBusError("HAL size '\(fourCC(address.mSelector))'", status: status) }
        var values = [T](repeating: element, count: Int(size) / MemoryLayout<T>.stride)
        status = values.withUnsafeMutableBytes { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!) }
        guard status == noErr else { throw NDBusError("HAL get '\(fourCC(address.mSelector))'", status: status) }
        return Array(values.prefix(Int(size) / MemoryLayout<T>.stride))
    }

    static func string(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) throws -> String {
        var address = address
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        guard status == noErr, let value else { throw NDBusError("HAL string '\(fourCC(address.mSelector))'", status: status) }
        return value.takeRetainedValue() as String
    }

    static func channelCount(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func fourCC(_ value: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// CoreAudio HAL 실제 입·출력 장치 열거와 핫플러그 알림.
public final class AudioDeviceManager: @unchecked Sendable {
    /// 우리가 만드는 Process Tap 집계 장치 이름 접두사(목록에서 뺌).
    static let privateDevicePrefix = "NDBus Tap"
    /// Apple VoiceProcessingIO가 내부적으로 생성하는 임시 집계 장치 접두사(목록에서 뺌).
    static let voiceProcessingAggregatePrefix = "VPAUAggregateAudioDevice"

    /// Apple VoiceProcessingIO 내부 임시 집계 장치인지 판별합니다.
    public static func isInternalVoiceProcessingAggregate(uid: String, name: String) -> Bool {
        uid.hasPrefix(voiceProcessingAggregatePrefix) || name.hasPrefix(voiceProcessingAggregatePrefix)
    }

    private let queue = DispatchQueue(label: "NDBus.AudioDeviceManager")
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var deviceListeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    public private(set) var observedDevices: Set<AudioObjectID> = []

    public init() {}

    deinit {
        stopObserving()
        observeDevices([], onChange: {})
    }

    /// 모든 장치(입력 또는 출력 채널이 있는 것).
    public static func devices() throws -> [AudioDeviceInfo] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let ids = try HAL.array(system, HAL.address(kAudioHardwarePropertyDevices), element: AudioObjectID(0))
        let defaultInput = defaultDeviceID(.input)
        let defaultOutput = defaultDeviceID(.output)
        return ids.compactMap { id in
            guard let uid = try? HAL.string(id, HAL.address(kAudioDevicePropertyDeviceUID)) else { return nil }
            let name = (try? HAL.string(id, HAL.address(kAudioObjectPropertyName))) ?? uid
            guard !name.hasPrefix(privateDevicePrefix),
                  !isInternalVoiceProcessingAggregate(uid: uid, name: name) else { return nil }
            let inputs = HAL.channelCount(id, scope: kAudioObjectPropertyScopeInput)
            let outputs = HAL.channelCount(id, scope: kAudioObjectPropertyScopeOutput)
            guard inputs + outputs > 0 else { return nil }
            return AudioDeviceInfo(
                id: id, uid: uid, name: name,
                manufacturer: (try? HAL.string(id, HAL.address(kAudioObjectPropertyManufacturer))) ?? "",
                nominalSampleRate: nominalSampleRate(id) ?? 0,
                availableSampleRates: availableSampleRates(id),
                inputChannels: inputs, outputChannels: outputs,
                isDefaultInput: id == defaultInput, isDefaultOutput: id == defaultOutput,
                transportType: (try? HAL.value(id, HAL.address(kAudioDevicePropertyTransportType), initial: UInt32(0))) ?? 0)
        }
    }

    public static func defaultDeviceID(_ scope: DeviceScope) -> AudioObjectID? {
        let selector = scope == .input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        let id = try? HAL.value(AudioObjectID(kAudioObjectSystemObject), HAL.address(selector), initial: AudioObjectID(0))
        return id == nil || id == kAudioObjectUnknown ? nil : id
    }

    /// UID로 장치를 찾습니다. nil이면 해당 범위의 기본 장치.
    public static func deviceID(uid: String?, scope: DeviceScope) -> AudioObjectID? {
        guard let uid else { return defaultDeviceID(scope) }
        var cfUID = uid as CFString
        var address = HAL.address(kAudioHardwarePropertyTranslateUIDToDevice)
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), uidPointer, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    public static func uid(of device: AudioObjectID) -> String? {
        try? HAL.string(device, HAL.address(kAudioDevicePropertyDeviceUID))
    }

    public static func nominalSampleRate(_ device: AudioObjectID) -> Double? {
        try? HAL.value(device, HAL.address(kAudioDevicePropertyNominalSampleRate), initial: Float64(0))
    }

    /// 장치가 고를 수 있는 샘플레이트. 연속 범위는 Hi-Res 표준 값으로 펼칩니다.
    public static func availableSampleRates(_ device: AudioObjectID) -> [Double] {
        guard let ranges = try? HAL.array(device, HAL.address(kAudioDevicePropertyAvailableNominalSampleRates),
                                          element: AudioValueRange()) else { return [] }
        var rates = Set<Double>()
        for range in ranges {
            if range.mMinimum == range.mMaximum {
                rates.insert(range.mMinimum)
            } else {
                HiResSampleRate.supported.filter { $0 >= range.mMinimum && $0 <= range.mMaximum }.forEach { rates.insert($0) }
            }
        }
        return rates.sorted()
    }

    /// 공칭 샘플레이트를 바꾸고 실제로 바뀔 때까지(최대 `timeout`) 기다립니다.
    public static func setNominalSampleRate(_ rate: Double, device: AudioObjectID, timeout: TimeInterval = 1.5) throws {
        if nominalSampleRate(device) == rate { return }
        try HAL.set(device, HAL.address(kAudioDevicePropertyNominalSampleRate), Float64(rate))
        let deadline = Date().addingTimeInterval(timeout)
        while nominalSampleRate(device) != rate {
            guard Date() < deadline else { throw NDBusError("sample rate did not change to \(rate)") }
            usleep(10_000)
        }
    }

    /// 장치 IO 버퍼 크기(프레임) 요청. 장치가 범위를 벗어나면 가장 가까운 값으로 맞춥니다.
    public static func setBufferFrameSize(_ frames: UInt32, device: AudioObjectID) {
        var frames = frames
        if let range = try? HAL.value(device, HAL.address(kAudioDevicePropertyBufferFrameSizeRange), initial: AudioValueRange()) {
            frames = UInt32(min(max(Double(frames), range.mMinimum), range.mMaximum))
        }
        try? HAL.set(device, HAL.address(kAudioDevicePropertyBufferFrameSize), frames)
    }

    /// 장치의 모든 스트림 가상 포맷(IOProc이 받는 포맷)이 32-bit float linear PCM인지.
    /// 독점(hog)·정수 모드 등으로 다른 포맷이면 false.
    public static func streamsAreFloat32(_ device: AudioObjectID, scope: DeviceScope) -> Bool {
        let formats = streamVirtualFormats(device, scope: scope)
        return !formats.isEmpty && formats.allSatisfy(\.isFloat32LinearPCM)
    }

    /// 장치 스트림 순서대로 가상 포맷. 읽지 못한 스트림이 있으면 빈 배열.
    public static func streamVirtualFormats(_ device: AudioObjectID, scope: DeviceScope) -> [AudioStreamBasicDescription] {
        let haScope = scope == .input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
        guard let streams = try? HAL.array(device, HAL.address(kAudioDevicePropertyStreams, haScope), element: AudioObjectID(0)) else { return [] }
        let formats = streams.compactMap {
            try? HAL.value($0, HAL.address(kAudioStreamPropertyVirtualFormat), initial: AudioStreamBasicDescription())
        }
        return formats.count == streams.count ? formats : []
    }

    public static func bufferFrameSize(_ device: AudioObjectID) -> UInt32? {
        try? HAL.value(device, HAL.address(kAudioDevicePropertyBufferFrameSize), initial: UInt32(0))
    }

    /// 장치 추가·제거, 기본 입출력 변경 시 `onChange`를 부릅니다(`callbackQueue`에서).
    public func startObserving(callbackQueue: DispatchQueue = .main, onChange: @escaping @Sendable () -> Void) {
        stopObserving()
        let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
                         kAudioHardwarePropertyDefaultOutputDevice]
        for selector in selectors {
            var address = HAL.address(selector)
            let block: AudioObjectPropertyListenerBlock = { _, _ in callbackQueue.async(execute: onChange) }
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block) == noErr {
                listeners.append((address, block))
            }
        }
    }

    /// 사용 중인 장치의 샘플레이트·생존·스트림 구성 변화를 감시합니다(외부에서 DAC 레이트를 바꾼 경우 등).
    /// 이전에 감시하던 장치 목록은 이 목록으로 바뀝니다.
    public func observeDevices(_ devices: Set<AudioObjectID>, callbackQueue: DispatchQueue = .main,
                               onChange: @escaping @Sendable () -> Void) {
        guard devices != observedDevices || devices.isEmpty else { return }
        for (device, address, block) in deviceListeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(device, &address, queue, block)
        }
        deviceListeners.removeAll()
        observedDevices = devices
        let selectors = [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyDeviceIsAlive,
                         kAudioDevicePropertyStreamConfiguration]
        for device in devices {
            for selector in selectors {
                var address = HAL.address(selector)
                let block: AudioObjectPropertyListenerBlock = { _, _ in callbackQueue.async(execute: onChange) }
                if AudioObjectAddPropertyListenerBlock(device, &address, queue, block) == noErr {
                    deviceListeners.append((device, address, block))
                }
            }
        }
    }

    public func stopObserving() {
        for (address, block) in listeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        }
        listeners.removeAll()
    }
}
