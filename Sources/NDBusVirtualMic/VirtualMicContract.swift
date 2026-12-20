import NDBusCore

/// 가상 마이크 백엔드 종류.
public enum VirtualMicBackendKind: String, Codable, Sendable, CaseIterable {
    /// `Drivers/NDBusMic` HAL 드라이버 + 공유 메모리(`/ndbus.mic.v1`).
    case halDriver
    /// BlackHole 2ch 장치로 재생해 가상 마이크로 씀.
    case blackHole
    /// 사용 가능한 백엔드 없음.
    case none
}

/// 가상 마이크 설치·동작 상태.
public struct VirtualMicStatus: Codable, Sendable, Hashable {
    public var kind: VirtualMicBackendKind
    public var isInstalled: Bool
    public var isReady: Bool
    public var isStreaming: Bool
    public var format: PCMFormat?
    public var message: String

    public init(kind: VirtualMicBackendKind, isInstalled: Bool, isReady: Bool, isStreaming: Bool,
                format: PCMFormat?, message: String) {
        self.kind = kind
        self.isInstalled = isInstalled
        self.isReady = isReady
        self.isStreaming = isStreaming
        self.format = format
        self.message = message
    }

    /// 원격 제어(`ControlMessage.virtualMicStatus`)로 보내는 형태.
    public var sinkState: VirtualMicSinkState {
        VirtualMicSinkState(backend: kind.rawValue, isReady: isReady, isStreaming: isStreaming,
                            format: format, detail: message)
    }
}

/// 백엔드 선택 창구.
public enum VirtualMicBackendFactory {
    /// CoreAudio가 현재 인식한 장치를 기준으로 선택합니다.
    public static func detectStatus() -> VirtualMicStatus {
        do { return detectStatus(devices: try AudioDeviceManager.devices()) }
        catch { return status(for: .none, device: nil, error: "Unable to query CoreAudio devices: \(error)") }
    }

    /// 이미 조회한 장치 목록에도 같은 선택 규칙을 적용합니다.
    public static func detectStatus(devices: [AudioDeviceInfo]) -> VirtualMicStatus {
        if let device = device(for: .halDriver, in: devices) { return status(for: .halDriver, device: device) }
        if let device = device(for: .blackHole, in: devices) { return status(for: .blackHole, device: device) }
        return status(for: .none, device: nil)
    }

    /// 지금 쓸 수 있는 가상 마이크를 선택하고, 새 스트림을 열 때 다시 확인합니다.
    public static func makeDefault() -> any VirtualMicSink {
        makeDefault(devices: AudioDeviceManager.devices)
    }

    /// 지정한 백엔드의 싱크를 만듭니다.
    public static func make(kind: VirtualMicBackendKind) -> any VirtualMicSink {
        switch kind {
        case .halDriver: HALSharedMemoryVirtualMicSink()
        case .blackHole: BlackHoleVirtualMicSink()
        case .none: UnavailableVirtualMicSink()
        }
    }

    static func device(for kind: VirtualMicBackendKind, in devices: [AudioDeviceInfo]) -> AudioDeviceInfo? {
        switch kind {
        case .halDriver:
            return devices.first { $0.uid == "com.ndbus.mic.device" && $0.inputChannels >= 2 }
                ?? devices.first { $0.name == "NDBus Mic" && $0.inputChannels >= 2 }
        case .blackHole:
            return devices.first { $0.name == "BlackHole 2ch" && $0.inputChannels >= 2 && $0.outputChannels >= 2 }
                ?? devices.first { $0.name == "BlackHole" && $0.outputChannels >= 2 }
        case .none: return nil
        }
    }

    static func status(for kind: VirtualMicBackendKind, device: AudioDeviceInfo?, error: String? = nil) -> VirtualMicStatus {
        let message: String
        switch kind {
        case .halDriver: message = device?.name ?? "Please install the NDBus Mic driver."
        case .blackHole: message = device?.name ?? "Please install BlackHole 2ch: brew install blackhole-2ch"
        case .none: message = "Please install NDBus Mic or BlackHole 2ch: brew install blackhole-2ch"
        }
        return VirtualMicStatus(kind: kind, isInstalled: device != nil, isReady: device != nil && error == nil,
                                isStreaming: false, format: nil, message: error ?? message)
    }
}
