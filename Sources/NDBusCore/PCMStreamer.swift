import Foundation

/// 수신 스트림 연속성. 수신 측 `StreamSplicer`가 이 값으로 프레임 위치를 맞추고 크로스페이드합니다.
public enum PCMContinuity: Sendable, Equatable {
    /// 앞 패킷 바로 뒤.
    case continuous
    /// 중간 `lostFrames`개가 빠짐(패킷 손실 또는 송신 측 백로그 버림).
    case gap(lostFrames: UInt64)
    /// 새 스트림(송신 재시작·streamID 변경·불연속 플래그). 이전 위치와 이어지지 않습니다.
    case restart
}

/// 전용 스레드 하나를 시작·정지하는 도구. 실행마다 새 종료 신호를 써서 정지 후 재시작이 꼬이지 않습니다.
final class WorkerThread: @unchecked Sendable {
    private let lock = NSLock()
    private var flag: AtomicSlotBlock?
    private var done: DispatchSemaphore?

    var isRunning: Bool { lock.withLock { flag != nil } }

    /// `body`는 `keepRunning()`이 false가 되면 돌아와야 합니다.
    func start(name: String, qos: QualityOfService, _ body: @escaping @Sendable (_ keepRunning: @Sendable () -> Bool) -> Void) {
        lock.withLock {
            guard flag == nil else { return }
            let flag = AtomicSlotBlock(count: 1)
            flag.u32(0).store(1)
            let done = DispatchSemaphore(value: 0)
            self.flag = flag
            self.done = done
            let thread = Thread {
                body { flag.u32(0).load() != 0 }
                done.signal()
            }
            thread.name = name
            thread.qualityOfService = qos
            thread.start()
        }
    }

    /// 루프가 끝날 때까지 기다립니다(루프는 0.1~0.2초 안에 깨어나므로 보통 바로 끝남).
    func stop() {
        let (flag, done) = lock.withLock { () -> (AtomicSlotBlock?, DispatchSemaphore?) in
            defer { self.flag = nil; self.done = nil }
            return (self.flag, self.done)
        }
        guard let flag, let done else { return }
        flag.u32(0).store(0)
        done.wait()
    }
}

/// 캡처 콜백이 채운 SPSC 링에서 프레임을 꺼내 무압축 Float32 UDP 패킷으로 보냅니다.
///
/// 실시간 캡처 IOProc은 `producer.write(...)`만 부릅니다(할당·락·소켓 호출 없음).
/// 소켓 송신은 이 클래스의 전용 스레드가 맡습니다. 시작할 때마다 새 streamID를 뽑고 첫 패킷에 불연속 플래그를 답니다.
public final class PCMStreamSender: @unchecked Sendable {
    public let route: AudioRoute
    public let channels: Int
    public let framesPerPacket: Int
    private let maxBacklogSeconds: Double
    private let ring: SPSCRingBuffer
    private let socket: UDPSocket
    private let packet: UnsafeMutableRawPointer
    private let lock = NSLock()
    private var destination: sockaddr_in
    private var resampler: StreamingResampler?
    private var _onChecksum: (@Sendable (StreamChecksum) -> Void)?
    // 0 streamID, 1 packetsSent, 2 sendErrors, 3 droppedFrames, 4 sampleRate bits, 5 maxBacklogFrames
    private let flags = AtomicSlotBlock(count: 6)
    private let worker = WorkerThread()

    /// Optional callback invoked from the non-RT send thread whenever a CRC32 window completes.
    public var onChecksum: (@Sendable (StreamChecksum) -> Void)? {
        get { lock.withLock { _onChecksum } }
        set { lock.withLock { _onChecksum = newValue } }
    }

    /// 캡처 콜백이 쓰는 생산자 뷰.
    public var producer: SPSCRingView { ring.view }

    /// 캡처를 시작해야 실제 샘플레이트를 아는 경우(Process Tap)에는 `setSampleRate`로 나중에 맞춥니다.
    public init(route: AudioRoute, format: PCMFormat, host: String, port: UInt16,
                framesPerPacket: Int = 128, maxBacklogSeconds: Double = 0.05,
                onChecksum: (@Sendable (StreamChecksum) -> Void)? = nil) throws {
        guard let address = UDPSocket.makeAddress(host: host, port: port) else {
            throw NDBusError("invalid destination \(host)")
        }
        guard framesPerPacket > 0, framesPerPacket <= PCMPacket.maxFrames(channels: format.channels) else {
            throw NDBusError("framesPerPacket \(framesPerPacket) exceeds MTU for \(format.channels) channels")
        }
        self.route = route
        channels = format.channels
        self.framesPerPacket = framesPerPacket
        self.maxBacklogSeconds = maxBacklogSeconds
        destination = address
        _onChecksum = onChecksum
        ring = SPSCRingBuffer(capacityFrames: max(16_384, Int(maxBacklogSeconds * 192_000) * 2), channels: format.channels)
        socket = try UDPSocket(port: 0)
        packet = .allocate(byteCount: PCMPacket.maxDatagramBytes, alignment: 16)
        setSampleRate(format.sampleRate)
    }

    deinit {
        stop()
        packet.deallocate()
    }

    public var format: PCMFormat { PCMFormat(sampleRate: Double(bitPattern: flags.u64(4).load()), channels: channels) }

    public func setSampleRate(_ rate: Double) {
        lock.withLock { resampler = nil }
        flags.u64(4).store(rate.bitPattern)
        flags.u64(5).store(UInt64(max(framesPerPacket * 4, Int(maxBacklogSeconds * rate))))
    }

    /// Enables non-realtime sample-rate conversion before sending UDP packets (e.g. 16 kHz mic → 48 kHz).
    public func setResampling(inputSampleRate: Double, outputSampleRate: Double) {
        if inputSampleRate == outputSampleRate {
            setSampleRate(outputSampleRate)
            return
        }
        let converter = StreamingResampler(inputSampleRate: inputSampleRate,
                                           outputSampleRate: outputSampleRate,
                                           channels: channels,
                                           maxOutputBlockFrames: framesPerPacket)
        let effectiveBacklogSeconds = inputSampleRate < 44_100 ? max(maxBacklogSeconds, 0.10) : maxBacklogSeconds
        let minBacklog = Int(ceil(Double(framesPerPacket) * converter.step)) * 4
            + converter.inputFramesNeeded(outputFrames: framesPerPacket)
        let maxBacklog = max(minBacklog, Int(effectiveBacklogSeconds * inputSampleRate))
        lock.withLock { resampler = converter }
        flags.u64(4).store(outputSampleRate.bitPattern)
        flags.u64(5).store(UInt64(maxBacklog))
    }

    public func updateDestination(host: String, port: UInt16) throws {
        guard let address = UDPSocket.makeAddress(host: host, port: port) else {
            throw NDBusError("invalid destination \(host)")
        }
        lock.withLock { destination = address }
    }

    public var packetsSent: UInt64 { flags.u64(1).load() }
    public var sendErrors: UInt64 { flags.u64(2).load() }
    public var droppedFrames: UInt64 { flags.u64(3).load() }
    public var streamID: UInt16 { UInt16(truncatingIfNeeded: flags.u32(0).load()) }
    public var isRunning: Bool { worker.isRunning }

    public func start() {
        guard !worker.isRunning else { return }
        flags.u32(0).store(UInt32(UInt16.random(in: 1...UInt16.max)))
        worker.start(name: "NDBus.PCMSender.\(route.rawValue)", qos: .userInteractive) { [self] keepRunning in
            sendLoop(keepRunning)
        }
    }

    public func stop() { worker.stop() }

    private func sendLoop(_ keepRunning: @Sendable () -> Bool) {
        let view = ring.view
        let payload = (packet + PCMPacket.headerBytes).bindMemory(to: Float.self, capacity: framesPerPacket * channels)
        let streamID = self.streamID
        var streamFrame: UInt64 = 0
        var nextFlags = PCMPacket.flagDiscontinuity
        let checksumAccumulator = StreamChecksumAccumulator(route: route)
        let converter = lock.withLock { resampler }
        while keepRunning() {
            let rate = Double(bitPattern: flags.u64(4).load())
            let maxBacklogFrames = Int(flags.u64(5).load())
            let available = view.availableToRead
            let frames: Int
            if let converter {
                let pull = converter.inputFramesNeeded(outputFrames: framesPerPacket)
                if available > maxBacklogFrames {
                    let keep = max(pull, Int(ceil(Double(framesPerPacket) * converter.step)) * 2)
                    let dropped = view.discard(frames: max(0, available - keep))
                    converter.reset()
                    streamFrame &+= UInt64((Double(dropped) / converter.step).rounded())
                    flags.u64(3).add(UInt64(dropped))
                    nextFlags = PCMPacket.flagDiscontinuity
                    continue
                }
                guard available >= pull else {
                    let missing = max(1, pull - available)
                    usleep(useconds_t(min(5_000.0, max(200.0, Double(missing) / converter.inputSampleRate * 500_000.0))))
                    continue
                }
                guard converter.process(from: view, into: payload, outputFrames: framesPerPacket) else {
                    usleep(500)
                    continue
                }
                frames = framesPerPacket
            } else {
                if available > maxBacklogFrames {
                    // 네트워크가 막혔다 풀리면 오래된 오디오를 보내지 않고 지연을 다시 짧게 맞춥니다.
                    // 버린 만큼 streamFrame을 건너뛰어 수신 측이 빈 구간(gap)으로 정확히 알게 합니다.
                    let dropped = view.discard(frames: available - framesPerPacket * 2)
                    streamFrame &+= UInt64(dropped)
                    flags.u64(3).add(UInt64(dropped))
                    continue
                }
                guard available >= framesPerPacket else {
                    usleep(useconds_t(max(200, Double(framesPerPacket) / rate * 250_000)))
                    continue
                }
                frames = view.read(into: payload, frames: framesPerPacket)
            }
            let header = PCMPacket.Header(route: route, channels: channels, flags: nextFlags, sampleRate: rate,
                                          frameCount: frames, streamID: streamID, streamFrame: streamFrame)
            PCMPacket.writeHeader(header, to: packet)
            let (target, checksumHandler) = lock.withLock { (destination, _onChecksum) }
            if socket.send(packet, count: header.datagramBytes, to: target) {
                flags.u64(1).add(1)
                if let checksumHandler,
                   let checksum = checksumAccumulator.process(
                       streamID: streamID,
                       isDiscontinuity: nextFlags != 0,
                       streamFrame: streamFrame,
                       samples: payload,
                       frameCount: frames,
                       channels: channels
                   ) {
                    checksumHandler(checksum)
                }
            } else {
                flags.u64(2).add(1)
            }
            streamFrame &+= UInt64(frames)
            nextFlags = 0
        }
    }
}

/// 무압축 Float32 UDP 패킷을 받아 검증한 뒤 핸들러로 넘깁니다(전용 스레드, 실시간 아님).
///
/// 연속성 판정: streamID가 바뀌거나 불연속 플래그면 `.restart`, streamFrame을 모듈러(2^64)로 비교해
/// 앞이면 `.gap`, 뒤(늦게 온·중복 패킷)면 버립니다. 바뀌기 전 스트림의 늦은 패킷도 2초 동안 버립니다.
public final class PCMStreamReceiver: @unchecked Sendable {
    /// 패킷마다 수신 스레드에서 불립니다. `samples`는 콜백 동안만 유효합니다.
    public typealias Handler = @Sendable (_ header: PCMPacket.Header, _ samples: UnsafePointer<Float>, _ continuity: PCMContinuity) -> Void

    public let route: AudioRoute
    public let expectedChannels: Int
    private let socket: UDPSocket
    private let handler: Handler
    private let buffer: UnsafeMutableRawPointer
    private let lock = NSLock()
    private var allowedSource: in_addr_t?
    private let flags = AtomicSlotBlock(count: 4) // 1 packetsReceived, 2 framesLost, 3 packetsRejected
    private let worker = WorkerThread()

    /// - Parameters:
    ///   - bindAddress: 받을 로컬 주소(썬더볼트 브릿지 IP로 묶으면 다른 인터페이스 패킷은 아예 안 옴).
    ///   - expectedChannels: 이 채널 수가 아닌 패킷은 거부(계약: 스테레오).
    public init(route: AudioRoute, port: UInt16, bindAddress: String = "0.0.0.0", expectedChannels: Int = 2,
                allowedSourceHost: String? = nil, handler: @escaping Handler) throws {
        self.route = route
        self.expectedChannels = expectedChannels
        self.handler = handler
        socket = try UDPSocket(bindAddress: bindAddress, port: port)
        socket.setReceiveTimeout(0.1)
        buffer = .allocate(byteCount: 65_536, alignment: 16)
        try setAllowedSource(host: allowedSourceHost)
    }

    deinit {
        stop()
        buffer.deallocate()
    }

    public var localPort: UInt16 { socket.localPort }
    public var packetsReceived: UInt64 { flags.u64(1).load() }
    public var framesLost: UInt64 { flags.u64(2).load() }
    public var packetsRejected: UInt64 { flags.u64(3).load() }
    public var isRunning: Bool { worker.isRunning }

    /// 이 주소에서 온 패킷만 받습니다(nil이면 모두). 같은 네트워크의 다른 기기가 오디오를 끼워 넣지 못하게 합니다.
    public func setAllowedSource(host: String?) throws {
        guard let host else {
            lock.withLock { allowedSource = nil }
            return
        }
        guard let address = UDPSocket.makeAddress(host: host, port: 0) else {
            throw NDBusError("invalid source \(host)")
        }
        lock.withLock { allowedSource = address.sin_addr.s_addr }
    }

    public func start() {
        worker.start(name: "NDBus.PCMReceiver.\(route.rawValue)", qos: .userInteractive) { [self] keepRunning in
            receiveLoop(keepRunning)
        }
    }

    public func stop() { worker.stop() }

    private func receiveLoop(_ keepRunning: @Sendable () -> Bool) {
        var expected: UInt64?
        var currentStream: UInt16?
        var retired: [(id: UInt16, atMs: UInt64)] = [] // 끝난 스트림: 2초 동안 늦은 패킷을 버림
        var source = sockaddr_in()
        while keepRunning() {
            let length = socket.receive(into: buffer, capacity: 65_536, from: &source)
            guard length > 0 else { continue }
            let allowed = lock.withLock { allowedSource }
            guard allowed == nil || allowed == source.sin_addr.s_addr,
                  let header = PCMPacket.parseHeader(buffer, length: length),
                  header.route == route, header.channels == expectedChannels else {
                flags.u64(3).add(1)
                continue
            }
            let now = monotonicMilliseconds()
            retired.removeAll { now &- $0.atMs > 2_000 }
            if header.streamID != currentStream && retired.contains(where: { $0.id == header.streamID }) {
                flags.u64(3).add(1) // 이미 바뀐 이전 스트림의 늦은 패킷
                continue
            }
            let continuity: PCMContinuity
            if let next = expected, header.streamID == currentStream, !header.isDiscontinuity {
                let delta = Int64(bitPattern: header.streamFrame &- next)
                if delta < 0 {
                    flags.u64(3).add(1) // 늦게 왔거나 중복된 패킷
                    continue
                }
                if delta > 0 {
                    flags.u64(2).add(UInt64(delta))
                    continuity = .gap(lostFrames: UInt64(delta))
                } else {
                    continuity = .continuous
                }
            } else {
                continuity = .restart
            }
            if let old = currentStream, old != header.streamID { retired.append((old, now)) }
            currentStream = header.streamID
            expected = header.streamFrame &+ UInt64(header.frameCount)
            flags.u64(1).add(1)
            let samples = (buffer + PCMPacket.headerBytes).assumingMemoryBound(to: Float.self)
            handler(header, samples, continuity)
        }
    }
}

/// 수신 스트림의 불연속(손실·재시작·링 오버런)을 프레임 위치와 크로스페이드로 정리해 소비자(렌더러 링·가상 마이크)로 넘깁니다.
/// 수신 스레드(실시간 아님)에서만 씁니다.
///
/// - 2ms만큼 늦게 내보냅니다(홀드백). 불연속이 오면 붙잡고 있던 앞 구간 꼬리를 2ms 코사인으로 내리고,
///   짧은 빈 구간(`gap`, 20ms 이하)은 같은 길이의 무음으로 메워 프레임 위치를 유지하고, 새 구간 첫 2ms를 코사인으로 올립니다.
/// - 20ms보다 긴 공백(절전·송신 재시작 등)이나 소비자 링 오버런 뒤에는 무음을 넣지 않고 `onBoundary`로 경계를 알립니다.
///   렌더러·가상 마이크는 그 경계에서 옛 오디오를 버리고 목표 지연만큼 다시 채운 뒤(프라이밍) 재생합니다.
/// - 연속 구간은 샘플을 건드리지 않습니다(비트 그대로).
public final class StreamSplicer {
    public let channels: Int
    public private(set) var sampleRate: Double = 0
    public private(set) var fadeFrames = 0
    public static let maxConcealSeconds = 0.02
    private var hold: [Float] = []
    private var holdFrames = 0
    private var fadeInPosition = 0
    private var started = false
    private var forceRestart = false
    private var scratch: [Float] = []
    private let emit: (UnsafePointer<Float>, Int) -> Int
    private let onBoundary: () -> Void
    private let counters = AtomicSlotBlock(count: 2) // 0 droppedFrames(소비자 링 오버런), 1 boundaries

    /// - Parameters:
    ///   - emit: 쓴 프레임 수를 돌려줍니다. 요청보다 적으면(링 오버런) 버린 수를 세고 다음 패킷을 새 구간으로 처리합니다.
    ///   - onBoundary: 긴 공백(>20ms)·재시작·오버런 뒤 새 구간을 쓰기 직전에 불립니다. 소비자는 여기서 경계를 표시해
    ///     옛 오디오를 버리고 새 구간을 다시 채운 뒤(프라이밍) 재생합니다.
    public init(channels: Int, emit: @escaping (UnsafePointer<Float>, Int) -> Int, onBoundary: @escaping () -> Void = {}) {
        self.channels = channels
        self.emit = emit
        self.onBoundary = onBoundary
    }

    /// 소비자 링이 가득 차 버려진 프레임 수.
    public var droppedFrames: UInt64 { counters.u64(0).load() }
    /// 보낸 경계 신호 수.
    public var boundaries: UInt64 { counters.u64(1).load() }

    /// 형식이 바뀌면 상태를 비웁니다.
    public func reset(sampleRate: Double) {
        self.sampleRate = sampleRate
        fadeFrames = max(1, Int((0.002 * sampleRate).rounded()))
        hold = [Float](repeating: 0, count: fadeFrames * channels)
        holdFrames = 0
        fadeInPosition = fadeFrames
        started = false
        forceRestart = false
    }

    public func push(_ samples: UnsafePointer<Float>, frames: Int, continuity: PCMContinuity) {
        precondition(fadeFrames > 0, "call reset(sampleRate:) first")
        let ch = channels
        var splice = forceRestart || !started
        var lost: UInt64 = 0
        switch continuity {
        case .continuous: break
        case .gap(let frames): splice = true; lost = frames
        case .restart: splice = true
        }
        if splice {
            if started && holdFrames > 0 {
                fadeHoldOut()
                flush(hold, frames: holdFrames)
            }
            holdFrames = 0
            let concealLimit = UInt64(StreamSplicer.maxConcealSeconds * sampleRate)
            let shortGap = lost > 0 && lost <= concealLimit && continuity != .restart && !forceRestart
            if started && shortGap {
                scratch = [Float](repeating: 0, count: Int(lost) * ch)
                flush(scratch, frames: Int(lost))
            } else if started {
                counters.u64(1).add(1)
                onBoundary() // 긴 공백·재시작·오버런: 소비자가 새 경계에서 다시 프라이밍
            }
            fadeInPosition = 0
            started = true
            forceRestart = false
        }
        // 홀드 + 새 프레임을 이어 붙여 마지막 fadeFrames만 남기고 내보냅니다.
        let total = holdFrames + frames
        if scratch.count < total * ch { scratch = [Float](repeating: 0, count: total * ch) }
        scratch.withUnsafeMutableBufferPointer { out in
            hold.withUnsafeBufferPointer { h in
                if holdFrames > 0 { out.baseAddress!.update(from: h.baseAddress!, count: holdFrames * ch) }
            }
            (out.baseAddress! + holdFrames * ch).update(from: samples, count: frames * ch)
            var f = holdFrames
            while f < total && fadeInPosition < fadeFrames {
                let gain = Float(0.5 * (1 - cos(Double.pi * Double(fadeInPosition + 1) / Double(fadeFrames))))
                var c = 0
                while c < ch { out[f * ch + c] *= gain; c += 1 }
                fadeInPosition += 1
                f += 1
            }
        }
        let keep = min(fadeFrames, total)
        let send = total - keep
        if send > 0 { flush(scratch, frames: send) }
        hold.withUnsafeMutableBufferPointer { h in
            scratch.withUnsafeBufferPointer { s in h.baseAddress!.update(from: s.baseAddress! + send * ch, count: keep * ch) }
        }
        holdFrames = keep
    }

    private func fadeHoldOut() {
        let ch = channels
        var f = 0
        while f < holdFrames {
            let gain = Float(0.5 * (1 + cos(Double.pi * Double(f + 1) / Double(holdFrames))))
            var c = 0
            while c < ch { hold[f * ch + c] *= gain; c += 1 }
            f += 1
        }
    }

    private func flush(_ data: [Float], frames: Int) {
        let written = data.withUnsafeBufferPointer { emit($0.baseAddress!, frames) }
        if written < frames { // 소비자 링 오버런: 버린 수를 세고, 다음 구간은 경계로 처리
            counters.u64(0).add(UInt64(frames - max(0, written)))
            forceRestart = true
        }
    }
}
