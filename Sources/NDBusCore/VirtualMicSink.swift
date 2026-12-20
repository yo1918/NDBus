import Foundation

/// 원격 제어로 주고받는 가상 마이크 상태 스냅샷(원격 맥 → 메인 맥).
public struct VirtualMicSinkState: Codable, Sendable, Hashable {
    /// 백엔드 이름(예: "halDriver", "blackHole", "none"). `NDBusVirtualMic.VirtualMicBackendKind.rawValue`.
    public var backend: String
    /// 백엔드가 설치돼 샘플을 받을 준비가 됐는지.
    public var isReady: Bool
    /// 지금 스트림을 받는 중인지.
    public var isStreaming: Bool
    public var format: PCMFormat?
    /// 사람이 읽는 상태 설명(설치 안 됨 등).
    public var detail: String

    public init(backend: String, isReady: Bool, isStreaming: Bool, format: PCMFormat?, detail: String) {
        self.backend = backend
        self.isReady = isReady
        self.isStreaming = isStreaming
        self.format = format
        self.detail = detail
    }

    public static let unavailable = VirtualMicSinkState(backend: "none", isReady: false, isStreaming: false,
                                                        format: nil, detail: "virtual mic backend not installed")
}

/// 원격 맥에서 받은 `localMicToRemote` 샘플을 가상 마이크로 넘기는 계약.
///
/// 구현(HAL 드라이버 공유 메모리, BlackHole 등)은 `NDBusVirtualMic` 타깃이 맡습니다.
///
/// 수명·동시성 규칙(엔진이 지킵니다):
/// - `start(format:)` → `write(_:frames:)` 여러 번 → `stop()` 순서입니다. 형식이 바뀌면 `stop()` 뒤 새 형식으로 다시 `start`합니다.
///   `start`가 던지면 그 형식의 `write`는 오지 않습니다.
/// - 세 메서드는 엔진 내부 락으로 직렬화되어 동시에 겹쳐 불리지 않습니다. `start`·`write`는 PCM 수신 스레드에서,
///   `stop`은 수신 스레드 또는 메인 스레드(경로 종료 때)에서 불립니다. 구현은 메인 액터에 기대면 안 됩니다.
///   실시간 IOProc은 아니지만 `write`는 패킷(128프레임)마다 오므로 1ms 넘게 막히면 안 됩니다.
/// - 샘플은 Interleaved Float32, 채널 수는 `start`의 format을 따릅니다. 포인터는 호출 동안만 유효합니다.
///   불연속(패킷 손실·재시작)은 엔진이 2ms 크로스페이드와 무음 채움으로 이미 정리해서 넘깁니다.
/// - `state`는 아무 스레드(원격 제어 응답은 메인)에서나 읽으므로 스레드 안전해야 합니다.
/// - 인스턴스는 엔진(`NDBusEngineDependencies.virtualMicSink`)이 앱 수명 동안 붙잡고 있습니다.
/// - `write`는 실제로 받아들인 프레임 수를 돌려줍니다. 요청보다 적으면(백엔드 링이 가득 참) 엔진이 버린 수를 세고
///   다음 구간을 새 경계로 처리합니다.
/// - `markDiscontinuity()`: 긴 공백(>20ms)·송신 재시작·링 초과 뒤 새 구간을 쓰기 직전에 불립니다. 백엔드는 여기서
///   소비자에게 경계를 알려(공유 메모리는 `SharedMemoryRingBuffer.markDiscontinuity()`) 옛 오디오를 버리고 다시 채우게 합니다.
public protocol VirtualMicSink: AnyObject, Sendable {
    var state: VirtualMicSinkState { get }
    func start(format: PCMFormat) throws
    @discardableResult
    func write(_ samples: UnsafePointer<Float>, frames: Int) -> Int
    func markDiscontinuity()
    func stop()
}

public extension VirtualMicSink {
    func markDiscontinuity() {}
}

/// 받은 샘플을 버리는 기본 싱크(백엔드가 없을 때).
public final class NullVirtualMicSink: VirtualMicSink, @unchecked Sendable {
    public init() {}
    public var state: VirtualMicSinkState { .unavailable }
    public func start(format: PCMFormat) throws {}
    @discardableResult
    public func write(_ samples: UnsafePointer<Float>, frames: Int) -> Int { frames }
    public func stop() {}
}
