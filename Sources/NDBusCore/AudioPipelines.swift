import CoreAudio
import Foundation

/// 캡처 장치 계약(Process Tap·마이크, 테스트에서는 가짜 소스). `ring`에는 실시간 콜백이 직접 씁니다.
public protocol AudioCaptureSource: AnyObject {
    @discardableResult
    func start(writingTo ring: SPSCRingView) throws -> PCMFormat
    func stop()
}

extension MicrophoneCapture: AudioCaptureSource {}

@available(macOS 14.2, *)
extension SystemAudioTapCapture: AudioCaptureSource {}

/// 출력 장치 계약(메인 맥 DAC, 테스트에서는 가짜 장치).
public protocol AudioPlaybackDevice: AnyObject {
    /// 장치 현재 샘플레이트(ASRC 출력 레이트).
    var sampleRate: Double { get }
    /// 장치 IO 버퍼 크기(프레임).
    var bufferFrames: Int { get }
    func start(_ renderer: OutputRenderer) throws
    func stop()
}

/// 실제 CoreAudio 출력 장치.
public final class HALPlaybackDevice: AudioPlaybackDevice {
    public let deviceID: AudioObjectID
    public let sampleRate: Double
    public let bufferFrames: Int
    private var player: AudioOutputPlayer?

    public init(uid: String?, preset: BufferPreset) throws {
        guard let id = AudioDeviceManager.deviceID(uid: uid, scope: .output) else {
            throw NDBusError("output device not found: \(uid ?? "default")")
        }
        deviceID = id
        sampleRate = AudioDeviceManager.nominalSampleRate(id) ?? 48_000
        AudioDeviceManager.setBufferFrameSize(preset.ioBufferFrames(sampleRate: sampleRate), device: id)
        bufferFrames = Int(AudioDeviceManager.bufferFrameSize(id) ?? 512)
    }

    public func start(_ renderer: OutputRenderer) throws {
        let player = AudioOutputPlayer(deviceID: deviceID, renderer: renderer)
        try player.start()
        self.player = player
    }

    public func stop() {
        player?.stop()
        player = nil
    }
}

/// macOS 14.2 미만 등 캡처를 쓸 수 없을 때.
final class UnavailableCaptureSource: AudioCaptureSource {
    let reason: String
    init(reason: String) { self.reason = reason }
    func start(writingTo ring: SPSCRingView) throws -> PCMFormat { throw NDBusError(reason) }
    func stop() {}
}

/// 캡처 → PCMStreamSender(UDP).
final class OutboundRoute {
    let route: AudioRoute
    let signature: String
    let capture: any AudioCaptureSource
    let sender: PCMStreamSender
    let format: PCMFormat

    init(route: AudioRoute, signature: String, capture: any AudioCaptureSource, host: String, port: UInt16,
         onChecksum: (@Sendable (StreamChecksum) -> Void)? = nil) throws {
        self.route = route
        self.signature = signature
        self.capture = capture
        sender = try PCMStreamSender(route: route, format: .stereo48k, host: host, port: port, onChecksum: onChecksum)
        let capturedFormat = try capture.start(writingTo: sender.producer)
        if route == .localMicToRemote {
            guard PCMPacket.sampleRateRange.contains(capturedFormat.sampleRate) else {
                capture.stop()
                throw NDBusError("mic sample rate outside \(PCMPacket.sampleRateRange): \(capturedFormat.sampleRate) Hz")
            }
            let targetRate = HiResSampleRate.virtualMicRate(for: capturedFormat.sampleRate)
            if targetRate != capturedFormat.sampleRate {
                sender.setResampling(inputSampleRate: capturedFormat.sampleRate, outputSampleRate: targetRate)
                format = PCMFormat(sampleRate: targetRate, channels: capturedFormat.channels)
            } else {
                sender.setSampleRate(capturedFormat.sampleRate)
                format = capturedFormat
            }
        } else {
            sender.setSampleRate(capturedFormat.sampleRate)
            format = capturedFormat
        }
        sender.start()
    }

    func stop() {
        capture.stop()
        sender.stop()
    }
}

/// UDP 수신 → StreamSplicer → OutputRenderer → 출력 장치(메인 맥).
/// 형식이 바뀌거나 재생 시작에 실패하면 메인에서 렌더러를 다시 만듭니다(실패는 1초 간격 최대 5회 재시도).
final class PlaybackInbound: @unchecked Sendable {
    let signature: String
    let receiver: PCMStreamReceiver
    private let box: RendererBox

    init(signature: String, port: UInt16, bindAddress: String, allowedSource: String?,
         checksumVerifier: StreamChecksumVerifier? = nil,
         onFormat: @escaping @Sendable (PCMFormat) -> Void) throws {
        self.signature = signature
        let box = RendererBox(onFormat: onFormat)
        let checksumAccumulator = StreamChecksumAccumulator(route: .remoteOutputToLocal)
        receiver = try PCMStreamReceiver(route: .remoteOutputToLocal, port: port, bindAddress: bindAddress,
                                         allowedSourceHost: allowedSource) { header, samples, continuity in
            if let checksumVerifier {
                let isDiscontinuity: Bool
                switch continuity {
                case .continuous: isDiscontinuity = header.isDiscontinuity
                case .gap, .restart: isDiscontinuity = true
                }
                if let checksum = checksumAccumulator.process(
                    streamID: header.streamID,
                    isDiscontinuity: isDiscontinuity,
                    streamFrame: header.streamFrame,
                    samples: samples,
                    frameCount: header.frameCount,
                    channels: header.channels
                ) {
                    checksumVerifier.recordLocal(checksum)
                }
            }
            box.deliver(header: header, samples: samples, continuity: continuity)
        }
        self.box = box
        receiver.start()
    }

    var currentRenderer: OutputRenderer? { box.current }
    var droppedFrames: UInt64 { box.droppedFrames }

    func install(_ renderer: OutputRenderer) { box.install(renderer) }
    func playbackFailed() { box.reportFailure() }

    func stop() {
        receiver.stop()
        box.clear()
    }

    final class RendererBox: @unchecked Sendable {
        static let maxAttempts = 5
        static let retryIntervalMs: UInt64 = 1_000
        private let lock = NSLock()
        private let onFormat: @Sendable (PCMFormat) -> Void
        private var renderer: OutputRenderer?
        private var splicer: StreamSplicer?
        private var requested: PCMFormat?
        private var failures = 0
        private var retryAtMs: UInt64 = 0

        init(onFormat: @escaping @Sendable (PCMFormat) -> Void) { self.onFormat = onFormat }

        var current: OutputRenderer? { lock.withLock { renderer } }
        var droppedFrames: UInt64 { lock.withLock { splicer?.droppedFrames ?? 0 } }

        func install(_ renderer: OutputRenderer) {
            lock.withLock {
                self.renderer = renderer
                requested = renderer.sourceFormat
                failures = 0
                let producer = renderer.producer
                let splicer = StreamSplicer(channels: renderer.sourceFormat.channels,
                                            emit: { producer.write($0, frames: $1) },
                                            onBoundary: { renderer.markDiscontinuity() })
                splicer.reset(sampleRate: renderer.sourceFormat.sampleRate)
                self.splicer = splicer
            }
        }

        /// 재생 시작 실패: 렌더러를 비워 다음 같은 형식 패킷이 재시도 분기(1초 뒤, 최대 5회)로 가게 합니다.
        func reportFailure() {
            lock.withLock {
                renderer = nil
                splicer = nil
                failures += 1
                retryAtMs = monotonicMilliseconds() + Self.retryIntervalMs
            }
        }

        func clear() {
            lock.withLock {
                renderer = nil
                splicer = nil
                requested = nil
            }
        }

        func deliver(header: PCMPacket.Header, samples: UnsafePointer<Float>, continuity: PCMContinuity) {
            let format = header.format
            lock.withLock {
                if let renderer, renderer.sourceFormat == format, let splicer {
                    splicer.push(samples, frames: header.frameCount, continuity: continuity)
                    return
                }
                let retry = requested == format && renderer == nil && failures > 0
                    && failures < Self.maxAttempts && monotonicMilliseconds() >= retryAtMs
                if requested != format || retry {
                    if requested != format { failures = 0 }
                    requested = format
                    renderer = nil
                    splicer = nil
                    retryAtMs = UInt64.max // 결과(install/reportFailure)가 올 때까지 다시 요청하지 않음
                    onFormat(format)
                }
            }
        }
    }
}

/// UDP 수신 → StreamSplicer → VirtualMicSink(원격 맥).
final class VirtualMicInbound: @unchecked Sendable {
    let signature: String
    let receiver: PCMStreamReceiver
    private let state: SinkState

    init(signature: String, port: UInt16, bindAddress: String, allowedSource: String?, sink: any VirtualMicSink,
         onError: (@Sendable (String?) -> Void)? = nil) throws {
        self.signature = signature
        let state = SinkState(sink: sink, onError: onError)
        self.state = state
        receiver = try PCMStreamReceiver(route: .localMicToRemote, port: port, bindAddress: bindAddress,
                                         allowedSourceHost: allowedSource) { header, samples, continuity in
            state.deliver(header: header, samples: samples, continuity: continuity)
        }
        receiver.start()
    }

    var format: PCMFormat? { state.format }
    var droppedFrames: UInt64 { state.droppedFrames }

    func stop() {
        receiver.stop()
        state.stop()
    }

    final class SinkState: @unchecked Sendable {
        static let retryIntervalMs: UInt64 = 1_000
        let sink: any VirtualMicSink
        private let onError: (@Sendable (String?) -> Void)?
        private let lock = NSLock()
        private var current: PCMFormat?
        private var splicer: StreamSplicer?
        private var failedFormat: PCMFormat?
        private var retryAtMs: UInt64 = 0
        init(sink: any VirtualMicSink, onError: (@Sendable (String?) -> Void)? = nil) {
            self.sink = sink
            self.onError = onError
        }

        var format: PCMFormat? { lock.withLock { current } }
        /// 가상 마이크 쪽 링이 가득 차 버려진 프레임 수(형식이 바뀌어도 누적).
        var droppedFrames: UInt64 { lock.withLock { droppedBefore + (splicer?.droppedFrames ?? 0) } }
        private var droppedBefore: UInt64 = 0

        func deliver(header: PCMPacket.Header, samples: UnsafePointer<Float>, continuity: PCMContinuity) {
            let format = header.format
            var errorUpdate: String??
            lock.withLock {
                if current != format {
                    let now = monotonicMilliseconds()
                    if failedFormat == format && now < retryAtMs {
                        return
                    }
                    if current != nil { sink.stop() }
                    current = nil
                    droppedBefore += splicer?.droppedFrames ?? 0
                    splicer = nil
                    do {
                        try sink.start(format: format)
                    } catch {
                        failedFormat = format
                        retryAtMs = now + Self.retryIntervalMs
                        errorUpdate = .some(String(describing: error))
                        return
                    }
                    failedFormat = nil
                    retryAtMs = 0
                    current = format
                    let sink = self.sink
                    let splicer = StreamSplicer(channels: format.channels,
                                                emit: { sink.write($0, frames: $1) }, // 실제로 쓴 수: 링 초과 감지
                                                onBoundary: { sink.markDiscontinuity() })
                    splicer.reset(sampleRate: format.sampleRate)
                    self.splicer = splicer
                    errorUpdate = .some(nil)
                }
                splicer?.push(samples, frames: header.frameCount, continuity: continuity)
            }
            if let errorUpdate {
                onError?(errorUpdate)
            }
        }

        func stop() {
            lock.withLock {
                if current != nil { sink.stop() }
                current = nil
                splicer = nil
                failedFormat = nil
                retryAtMs = 0
            }
        }
    }
}
