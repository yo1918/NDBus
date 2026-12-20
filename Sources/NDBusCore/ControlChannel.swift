import Foundation
import Network

/// 신뢰성 있는 양방향 JSON 원격 제어 채널(TCP, 줄바꿈 구분 JSON).
///
/// - 원격 맥은 `.listen`, 메인 맥은 `.connect`로 씁니다. 연결 뒤에는 양쪽 모두 요청·응답·알림을 보낼 수 있습니다.
/// - 500ms마다 양쪽이 ping을 보내고 pong으로 실측 RTT(ms)를 잽니다. 2초 동안 올바른 메시지를 하나도 못 받으면
///   끊고(쓰레기 바이트는 활동으로 치지 않음), `.connect` 쪽은 0.5초 뒤 다시 붙습니다.
///   `reconnectNow()`는 절전 복귀·경로 변경 때 즉시 다시 붙습니다.
/// - 연결마다 세션 번호를 매겨, 끝난 세션의 메시지가 늦게 도착해도 콜백으로 넘기지 않습니다.
/// - `.listen`은 신뢰 주소(기본: 썬더볼트 서브넷·루프백)만 받고, 세션이 살아 있는 동안에는 같은 주소의 재접속만 받습니다.
/// - 콜백은 `callbackQueue`(기본 main)에서 불립니다.
public final class ControlChannel: @unchecked Sendable {
    public enum Mode: Sendable, Equatable {
        /// `bindHost`를 주면 그 로컬 주소(예: bridge0의 10.10.10.2)에만 리스너를 엽니다.
        case listen(port: UInt16, bindHost: String? = nil)
        /// `localHost`를 주면 그 로컬 주소에서 나가는 연결만 씁니다.
        case connect(host: String, port: UInt16, localHost: String? = nil)
    }

    public enum State: Sendable, Equatable {
        case idle
        case connecting
        case connected
        case disconnected
    }

    public var onStateChange: (@Sendable (State) -> Void)?
    public var onMessage: (@Sendable (ControlEnvelope) -> Void)?
    public var onRTT: (@Sendable (Double) -> Void)?

    private let queue = DispatchQueue(label: "NDBus.ControlChannel")
    private let callbackQueue: DispatchQueue
    private let acceptsRemote: @Sendable (String?) -> Bool
    private var mode: Mode
    private var listener: NWListener?
    private var connection: NWConnection?
    private var codec = ControlLineCodec()
    private var pending: [UInt32: CheckedContinuation<ControlMessage, Error>] = [:]
    private var heartbeat: DispatchSourceTimer?
    private var lastReceivedMs: UInt64 = 0
    private var reconnectWork: DispatchWorkItem?
    private var stopped = true
    private var stateValue: State = .idle
    private var portValue: UInt16?
    private var rttValue: Double?
    private var remoteHostValue: String?
    private var sessionValue: UInt64 = 0
    private var connectionStartedMs: UInt64 = 0
    /// 연결이 이 시간 안에 ready가 되지 않으면 버리고 다시 시도합니다.
    static let connectTimeoutMs: UInt64 = 3_000
    private let idLock = NSLock()
    private var nextID: UInt32 = 1

    /// - Parameter acceptsRemote: Filter for incoming `.listen` connections (defaults to Thunderbolt Bridge / loopback).
    public init(mode: Mode, callbackQueue: DispatchQueue = .main,
                acceptsRemote: @escaping @Sendable (String?) -> Bool = { $0.map { NDBusNetwork.isTrustedPeerAddress($0) } ?? false }) {
        self.mode = mode
        self.callbackQueue = callbackQueue
        self.acceptsRemote = acceptsRemote
    }

    deinit {
        listener?.cancel()
        connection?.cancel()
        heartbeat?.cancel()
    }

    public var state: State { queue.sync { stateValue } }
    /// `.listen`의 실제 포트(port 0으로 열면 커널이 고른 포트). 준비되기 전에는 nil.
    public var listeningPort: UInt16? { queue.sync { portValue } }
    public var lastRTTMilliseconds: Double? { queue.sync { rttValue } }
    /// 연결된 상대의 IP(원격 맥이 메인 맥으로 PCM을 보낼 주소).
    public var remoteHost: String? { queue.sync { remoteHostValue } }
    /// 지금 세션 번호(연결마다 1씩 늘어남).
    public var session: UInt64 { queue.sync { sessionValue } }

    public func start() {
        queue.async { [self] in
            guard stopped else { return }
            stopped = false
            startHeartbeat()
            switch mode {
            case .listen(let port, let bindHost): startListener(port: port, bindHost: bindHost)
            case .connect: connectNow()
            }
        }
    }

    public func stop() {
        queue.sync {
            stopped = true
            heartbeat?.cancel()
            heartbeat = nil
            reconnectWork?.cancel()
            listener?.cancel()
            listener = nil
            dropConnection(reason: "stopped")
            setState(.idle)
        }
    }

    /// 접속 대상 변경(탐색으로 원격 맥 주소를 새로 찾았을 때).
    public func updateTarget(host: String, port: UInt16) {
        queue.async { [self] in
            guard case .connect(let oldHost, let oldPort, let localHost) = mode, oldHost != host || oldPort != port else { return }
            mode = .connect(host: host, port: port, localHost: localHost)
            if !stopped { dropConnection(reason: "target changed"); connectNow() }
        }
    }

    /// 절전 복귀·네트워크 경로 변경: 기존 연결을 버리고 바로 다시 붙습니다(listen 쪽은 리스너를 다시 엽니다).
    public func reconnectNow() {
        queue.async { [self] in
            guard !stopped else { return }
            switch mode {
            case .connect:
                dropConnection(reason: "reconnect requested")
                connectNow()
            case .listen(let port, let bindHost):
                if connection == nil {
                    listener?.cancel()
                    listener = nil
                    startListener(port: portValue ?? port, bindHost: bindHost)
                }
            }
        }
    }

    /// 지금 연결을 끊습니다(상대 hello 검증 실패 등). `.connect`는 0.5초 뒤 다시 시도합니다.
    public func disconnectCurrent(reason: String) {
        queue.async { [self] in
            dropConnection(reason: reason)
            scheduleReconnect()
        }
    }

    /// 알림·응답을 보냅니다. 연결이 없으면 버립니다. 보낸 봉투 id를 돌려줍니다.
    @discardableResult
    public func send(_ message: ControlMessage, replyTo: UInt32? = nil) -> UInt32 {
        let id = makeID()
        queue.async { [self] in sendEnvelope(ControlEnvelope(id: id, replyTo: replyTo, message: message)) }
        return id
    }

    /// 요청을 보내고 `replyTo`가 같은 응답을 기다립니다.
    public func request(_ message: ControlMessage, timeout: TimeInterval = 2) async throws -> ControlMessage {
        let id = makeID()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard connection != nil, stateValue == .connected else {
                    continuation.resume(throwing: NDBusError("control channel not connected"))
                    return
                }
                pending[id] = continuation
                sendEnvelope(ControlEnvelope(id: id, message: message))
                queue.asyncAfter(deadline: .now() + timeout) { [self] in
                    pending.removeValue(forKey: id)?.resume(throwing: NDBusError("control request timed out"))
                }
            }
        }
    }

    // MARK: 내부(queue 위에서만)

    private func makeID() -> UInt32 {
        idLock.withLock {
            defer { nextID &+= 1 }
            return nextID
        }
    }

    private static func parameters(localHost: String?, port: NWEndpoint.Port = .any) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        parameters.serviceClass = .interactiveVoice
        if let localHost { parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(localHost), port: port) }
        return parameters
    }

    private func startListener(port: UInt16, bindHost: String?) {
        do {
            let nwPort = port == 0 ? NWEndpoint.Port.any : NWEndpoint.Port(rawValue: port)!
            let listener = bindHost == nil
                ? try NWListener(using: Self.parameters(localHost: nil), on: nwPort)
                : try NWListener(using: Self.parameters(localHost: bindHost, port: nwPort))
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return connection.cancel() }
                let host = Self.host(of: connection)
                // 신뢰 주소만 받습니다. 연결된(ready) 세션이 있으면 같은 상대의 재접속만 받고,
                // 아직 ready가 아닌 반쯤 열린 연결은 새 연결로 바꿉니다(그대로 두면 재접속이 막힘).
                let existingHost = self.connection.flatMap(Self.host(of:))
                guard self.acceptsRemote(host),
                      self.connection == nil || self.stateValue != .connected || host == existingHost else {
                    return connection.cancel()
                }
                self.dropConnection(reason: "replaced by reconnect")
                self.adopt(connection)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener, listener === self.listener else { return }
                switch state {
                case .ready:
                    self.portValue = listener.port?.rawValue
                    if self.connection == nil { self.setState(.disconnected) }
                case .failed, .waiting: // 포트 사용 중(EADDRINUSE) 등: 닫고 0.5초 뒤 다시 엽니다.
                    listener.cancel()
                    self.listener = nil
                    self.retryListener(port: port, bindHost: bindHost)
                default: break
                }
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            retryListener(port: port, bindHost: bindHost)
        }
    }

    private func retryListener(port: UInt16, bindHost: String?) {
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.stopped, self.listener == nil else { return }
            self.startListener(port: port, bindHost: bindHost)
        }
    }

    private func connectNow() {
        guard !stopped, connection == nil, case .connect(let host, let port, let localHost) = mode,
              let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        reconnectWork?.cancel()
        setState(.connecting)
        adopt(NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: Self.parameters(localHost: localHost)))
    }

    private func scheduleReconnect() {
        guard !stopped, case .connect = mode else { return }
        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.connectNow() }
        reconnectWork = work
        queue.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func adopt(_ connection: NWConnection) {
        self.connection = connection
        connectionStartedMs = monotonicMilliseconds()
        sessionValue &+= 1
        codec = ControlLineCodec()
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, connection === self.connection else { return }
            switch state {
            case .ready:
                self.lastReceivedMs = monotonicMilliseconds()
                self.remoteHostValue = Self.host(of: connection)
                self.setState(.connected)
                self.sendEnvelope(ControlEnvelope(id: self.makeID(), message: .ping(sentAtMs: monotonicMilliseconds())))
            case .failed, .waiting:
                self.dropConnection(reason: "\(state)")
                self.scheduleReconnect()
            default:
                break
            }
        }
        receive(on: connection)
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, connection === self.connection else { return }
            if let data, !data.isEmpty {
                let decoded = self.codec.feed(data)
                if !decoded.envelopes.isEmpty { self.lastReceivedMs = monotonicMilliseconds() } // 올바른 메시지만 활동으로 침
                for envelope in decoded.envelopes { self.handle(envelope) }
            }
            if isComplete || error != nil {
                self.dropConnection(reason: "closed")
                self.scheduleReconnect()
            } else {
                self.receive(on: connection)
            }
        }
    }

    private func handle(_ envelope: ControlEnvelope) {
        switch envelope.message {
        case .ping(let sentAt):
            sendEnvelope(ControlEnvelope(id: makeID(), replyTo: envelope.id, message: .pong(sentAtMs: sentAt)))
        case .pong(let sentAt):
            let rtt = Double(monotonicMilliseconds() &- sentAt)
            rttValue = rtt
            if let onRTT { callbackQueue.async { onRTT(rtt) } }
        default:
            if let replyTo = envelope.replyTo, let continuation = pending.removeValue(forKey: replyTo) {
                continuation.resume(returning: envelope.message)
            } else if let onMessage {
                let session = sessionValue
                callbackQueue.async { [weak self] in
                    guard let self, self.queue.sync(execute: { self.sessionValue == session && self.connection != nil }) else { return }
                    onMessage(envelope) // 끝난 세션의 늦은 메시지는 버림
                }
            }
        }
    }

    private func sendEnvelope(_ envelope: ControlEnvelope) {
        guard let connection, let data = try? ControlLineCodec.encode(envelope) else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private static func host(of connection: NWConnection) -> String? {
        guard case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint ?? connection.endpoint else { return nil }
        switch host {
        case .ipv4(let address): return "\(address)"
        case .ipv6(let address): return address.asIPv4.map { "\($0)" } ?? "\(address)"
        case .name(let name, _): return name
        @unknown default: return nil
        }
    }

    private func dropConnection(reason: String) {
        guard let connection else { return }
        self.connection = nil
        remoteHostValue = nil
        connection.cancel()
        for (_, continuation) in pending {
            continuation.resume(throwing: NDBusError("control channel disconnected: \(reason)"))
        }
        pending.removeAll()
        if !stopped { setState(.disconnected) }
    }

    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + NDBusNetwork.heartbeatInterval,
                       repeating: NDBusNetwork.heartbeatInterval, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            guard let self, self.connection != nil else { return }
            let now = monotonicMilliseconds()
            guard self.stateValue == .connected else {
                if now &- self.connectionStartedMs > Self.connectTimeoutMs { // ready가 안 되는 반쯤 열린 연결
                    self.dropConnection(reason: "connect timeout")
                    self.scheduleReconnect()
                }
                return
            }
            if now &- self.lastReceivedMs > UInt64(NDBusNetwork.heartbeatTimeout * 1000) {
                self.dropConnection(reason: "heartbeat timeout")
                self.scheduleReconnect()
                return
            }
            self.sendEnvelope(ControlEnvelope(id: self.makeID(), message: .ping(sentAtMs: now)))
        }
        heartbeat = timer
        timer.resume()
    }

    private func setState(_ state: State) {
        guard stateValue != state else { return }
        stateValue = state
        if let onStateChange { callbackQueue.async { onStateChange(state) } }
    }
}
