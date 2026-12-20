import AppKit
import Network

/// 절전 복귀(`NSWorkspace.didWakeNotification`)와 네트워크 경로 변경을 알려 자동 재연결을 일으킵니다.
///
/// 경로 변경은 엔진이 실제로 묶는 썬더볼트 브릿지 IPv4(`ThunderboltBridgeLocator`: bridge0, 없으면 10.10.10.x)만 비교합니다.
/// bridge0 이름이 그대로여도 주소가 바뀌거나 브릿지가 사라지면 한 번 알리고, 와이파이·VPN 등 다른 인터페이스만 바뀌면
/// 알리지 않습니다(재생이 끊기지 않게). `NWPathMonitor` 알림은 다시 비교하는 계기로만 쓰고, 알림이 없어도 2초마다 비교합니다.
public final class ConnectivityMonitor: @unchecked Sendable {
    public enum Reason: String, Sendable {
        case didWake
        case pathChanged
    }

    private let onChange: @Sendable (Reason) -> Void
    private let callbackQueue: DispatchQueue
    private let addressProvider: @Sendable () -> [NetworkInterfaceAddress]
    private let pollInterval: TimeInterval
    private let queue = DispatchQueue(label: "NDBus.ConnectivityMonitor")
    private var pathMonitor: NWPathMonitor?
    private var pollTimer: DispatchSourceTimer?
    private var wakeObserver: NSObjectProtocol?
    private var pathKnown = false // 첫 NWPath 알림 전에는 비교하지 않음(시작 직후 가짜 변경 알림 방지)
    private var lastKey: String?

    /// - Parameters:
    ///   - addressProvider: 지금 IPv4 주소 목록(기본 getifaddrs). 테스트에서 주소 변경을 흉내 낼 때 바꿉니다.
    ///   - pollInterval: 주소를 다시 비교하는 주기.
    public init(callbackQueue: DispatchQueue = .main,
                addressProvider: @escaping @Sendable () -> [NetworkInterfaceAddress] = { NetworkInterfaces.ipv4() },
                pollInterval: TimeInterval = 2,
                onChange: @escaping @Sendable (Reason) -> Void) {
        self.callbackQueue = callbackQueue
        self.addressProvider = addressProvider
        self.pollInterval = pollInterval
        self.onChange = onChange
    }

    deinit { stop() }

    public func start() {
        guard pathMonitor == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
                self?.notify(.didWake)
            }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in // 경로 알림은 다시 비교하는 계기로만 씀
            guard let self else { return }
            self.pathKnown = true
            self.compare()
        }
        monitor.start(queue: queue)
        pathMonitor = monitor
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + pollInterval, repeating: pollInterval, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.compare() }
        timer.resume()
        pollTimer = timer
    }

    /// 브릿지 인터페이스 이름·IPv4만 비교합니다. 첫 값은 기준값이라 알리지 않습니다.
    private func compare() {
        guard pathKnown else { return }
        let key = Self.bridgeKey(addressProvider())
        defer { lastKey = key }
        if let last = lastKey, last != key { notify(.pathChanged) }
    }

    /// 엔진이 바인딩에 쓰는 것과 같은 규칙으로 고른 브릿지 주소("bridge0=10.10.10.2", 없으면 "none").
    static func bridgeKey(_ interfaces: [NetworkInterfaceAddress]) -> String {
        ThunderboltBridgeLocator.locate(in: interfaces).map { "\($0.interfaceName)=\($0.localAddress)" } ?? "none"
    }

    public func stop() {
        pathMonitor?.cancel()
        pathMonitor = nil
        pollTimer?.cancel()
        pollTimer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    /// 테스트·수동 재연결용.
    public func simulate(_ reason: Reason) { notify(reason) }

    private func notify(_ reason: Reason) {
        callbackQueue.async { [onChange] in onChange(reason) }
    }
}
