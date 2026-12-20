import Foundation
import NDBusCore

typealias MicDeviceList = @Sendable () throws -> [AudioDeviceInfo]
typealias SharedMicProducer = @Sendable (Double) throws -> SharedMemoryRingBuffer
typealias BlackHolePlayerFactory = @Sendable (AudioDeviceInfo, OutputRenderer) -> any BlackHolePlayback

private func validate(_ format: PCMFormat) throws {
    guard format.channels == 2, HiResSampleRate.isSupported(format.sampleRate) else {
        throw NDBusError("Virtual mic supports stereo PCM at 44.1/48/88.2/96/192 kHz.")
    }
}

public final class HALSharedMemoryVirtualMicSink: VirtualMicSink, @unchecked Sendable {
    private let lock = NSLock()
    private let devices: MicDeviceList
    private let createProducer: SharedMicProducer
    private var status: VirtualMicStatus
    private var producer: SharedMemoryRingBuffer?
    private var lastReadIndex: UInt64 = 0
    private var framesWithoutRead = 0
    private var stalledFrameLimit = 0

    public convenience init() {
        self.init(devices: AudioDeviceManager.devices)
    }

    init(devices: @escaping MicDeviceList,
         createProducer: @escaping SharedMicProducer = { try SharedMemoryRingBuffer.createProducer(sampleRate: $0) }) {
        self.devices = devices
        self.createProducer = createProducer
        status = VirtualMicBackendFactory.status(
            for: .halDriver, device: VirtualMicBackendFactory.device(for: .halDriver, in: (try? devices()) ?? [])
        )
    }

    public var state: VirtualMicSinkState {
        lock.withLock {
            var state = status.sinkState
            if let producer {
                checkReadProgress(producer)
                if framesWithoutRead >= stalledFrameLimit {
                    state.isStreaming = false
                    state.detail = "NDBus Mic is not being read by any app. Check the microphone input in your target app."
                }
            }
            return state
        }
    }

    public func start(format: PCMFormat) throws {
        try validate(format)
        try lock.withLock {
            let device = VirtualMicBackendFactory.device(for: .halDriver, in: try devices())
            status = VirtualMicBackendFactory.status(for: .halDriver, device: device)
            guard let device else {
                producer = nil
                throw NDBusError(status.message)
            }
            do {
                let buffer = try producer ?? createProducer(format.sampleRate)
                // 같은 샘플레이트로 재시작해도 이전 스트림에 남은 PCM은 버립니다.
                buffer.updateSampleRate(format.sampleRate)
                buffer.touchHeartbeat()
                producer = buffer
                lastReadIndex = buffer.ring.readIndex.load()
                framesWithoutRead = 0
                stalledFrameLimit = min(buffer.capacityFrames, Int(format.sampleRate / 5))
                status.isStreaming = true
                status.format = format
            } catch {
                status = VirtualMicBackendFactory.status(for: .halDriver, device: device, error: String(describing: error))
                throw error
            }
        }
    }

    @discardableResult
    public func write(_ samples: UnsafePointer<Float>, frames: Int) -> Int {
        lock.withLock {
            guard let producer, frames > 0 else { return 0 }
            checkReadProgress(producer)
            let written = producer.write(samples, frames: frames)
            // 이미 링이 가득 차 있으면, 읽기 없이 버린 프레임도 대기량에 포함한다.
            framesWithoutRead += min(frames, stalledFrameLimit - framesWithoutRead)
            return written
        }
    }

    private func checkReadProgress(_ producer: SharedMemoryRingBuffer) {
        let current = producer.ring.readIndex.load()
        if current != lastReadIndex {
            lastReadIndex = current
            framesWithoutRead = 0
        }
    }

    public func markDiscontinuity() {
        lock.withLock {
            producer?.markDiscontinuity()
            producer?.touchHeartbeat()
        }
    }

    public func stop() {
        lock.withLock {
            producer?.isActive = false
            producer = nil
            status.isStreaming = false
            status.format = nil
        }
    }
}

protocol BlackHolePlayback: AnyObject {
    func start(bufferFrames: UInt32?) throws
    func stop()
}

extension AudioOutputPlayer: BlackHolePlayback {}

public final class BlackHoleVirtualMicSink: VirtualMicSink, @unchecked Sendable {
    private let lock = NSLock()
    private let devices: MicDeviceList
    private let makePlayer: BlackHolePlayerFactory
    private var status: VirtualMicStatus
    private var playback: (renderer: OutputRenderer, player: any BlackHolePlayback)?

    public convenience init() {
        self.init(devices: AudioDeviceManager.devices)
    }

    init(devices: @escaping MicDeviceList, makePlayer: @escaping BlackHolePlayerFactory = {
        AudioOutputPlayer(deviceID: $0.id, renderer: $1)
    }) {
        self.devices = devices
        self.makePlayer = makePlayer
        status = VirtualMicBackendFactory.status(
            for: .blackHole, device: VirtualMicBackendFactory.device(for: .blackHole, in: (try? devices()) ?? [])
        )
    }

    deinit { stop() }

    public var state: VirtualMicSinkState { lock.withLock { status.sinkState } }

    public func start(format: PCMFormat) throws {
        try validate(format)
        try lock.withLock {
            stopPlayback()
            let device = VirtualMicBackendFactory.device(for: .blackHole, in: try devices())
            status = VirtualMicBackendFactory.status(for: .blackHole, device: device)
            guard let device else { throw NDBusError(status.message) }
            guard PCMPacket.sampleRateRange.contains(device.nominalSampleRate) else {
                status = VirtualMicBackendFactory.status(for: .blackHole, device: device,
                                                         error: "Unable to read BlackHole sample rate.")
                throw NDBusError(status.message)
            }

            // BlackHole의 공칭 레이트와 버퍼 크기는 다른 앱에서도 쓰므로 현재 설정을 사용합니다.
            let frames = AudioDeviceManager.bufferFrameSize(device.id) ?? 512
            let renderer = OutputRenderer(sourceFormat: format, outputSampleRate: device.nominalSampleRate,
                                          preset: .lowLatency, expectedBlockFrames: Int(frames))
            let player = makePlayer(device, renderer)
            do {
                try player.start(bufferFrames: nil)
            } catch {
                player.stop()
                status = VirtualMicBackendFactory.status(for: .blackHole, device: device, error: String(describing: error))
                throw error
            }
            playback = (renderer, player)
            status.isStreaming = true
            status.format = format
        }
    }

    @discardableResult
    public func write(_ samples: UnsafePointer<Float>, frames: Int) -> Int {
        lock.withLock { playback?.renderer.producer.write(samples, frames: frames) ?? 0 }
    }

    public func markDiscontinuity() {
        lock.withLock { playback?.renderer.markDiscontinuity() }
    }

    public func stop() {
        lock.withLock { stopPlayback() }
    }

    private func stopPlayback() {
        playback?.player.stop()
        playback = nil
        status.isStreaming = false
        status.format = nil
    }
}

final class UnavailableVirtualMicSink: VirtualMicSink {
    let state = VirtualMicBackendFactory.status(for: .none, device: nil).sinkState
    func start(format: PCMFormat) throws {}
    func write(_ samples: UnsafePointer<Float>, frames: Int) -> Int { frames }
    func stop() {}
}
