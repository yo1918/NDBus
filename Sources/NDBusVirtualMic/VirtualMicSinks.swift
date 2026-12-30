import Foundation
import NDBusCore

typealias MicDeviceList = @Sendable () throws -> [AudioDeviceInfo]
typealias SharedMicProducer = @Sendable (Double) throws -> SharedMemoryRingBuffer

private func validate(_ format: PCMFormat) throws {
    guard format.channels == 2, PCMPacket.sampleRateRange.contains(format.sampleRate) else {
        throw NDBusError("Virtual mic supports stereo PCM within \(Int(PCMPacket.sampleRateRange.lowerBound))–\(Int(PCMPacket.sampleRateRange.upperBound)) Hz.")
    }
}

public final class HALSharedMemoryVirtualMicSink: VirtualMicSink, @unchecked Sendable {
    private let lock = NSLock()
    private let devices: MicDeviceList
    private let createProducer: SharedMicProducer
    private var status: VirtualMicStatus
    private var producer: SharedMemoryRingBuffer?
    private var resampler: StreamingResampler?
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
        try lock.withLock {
            let device = VirtualMicBackendFactory.device(for: .halDriver, in: try devices())
            status = VirtualMicBackendFactory.status(for: .halDriver, device: device)
            do {
                try validate(format)
            } catch {
                producer = nil
                resampler = nil
                status = VirtualMicBackendFactory.status(for: .halDriver, device: device, error: String(describing: error))
                throw error
            }
            guard let device else {
                producer = nil
                resampler = nil
                throw NDBusError(status.message)
            }
            let targetRate = HiResSampleRate.virtualMicRate(for: format.sampleRate)
            do {
                let buffer = try producer ?? createProducer(targetRate)
                // 같은 샘플레이트로 재시작해도 이전 스트림에 남은 PCM은 버립니다.
                buffer.updateSampleRate(targetRate)
                buffer.touchHeartbeat()
                producer = buffer
                resampler = targetRate == format.sampleRate
                    ? nil
                    : StreamingResampler(inputSampleRate: format.sampleRate,
                                         outputSampleRate: targetRate,
                                         channels: format.channels)
                lastReadIndex = buffer.ring.readIndex.load()
                framesWithoutRead = 0
                stalledFrameLimit = min(buffer.capacityFrames, Int(targetRate / 5))
                status.isStreaming = true
                status.format = PCMFormat(sampleRate: targetRate, channels: format.channels)
            } catch {
                resampler = nil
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
            if let resampler {
                var overflowed = false
                let accepted = resampler.push(samples, frames: frames) { converted, count in
                    let written = producer.write(converted, frames: count)
                    framesWithoutRead += min(count, stalledFrameLimit - framesWithoutRead)
                    if written < count { overflowed = true }
                    return written
                }
                return overflowed ? 0 : accepted
            }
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
            resampler?.reset()
            producer?.markDiscontinuity()
            producer?.touchHeartbeat()
        }
    }

    public func stop() {
        lock.withLock {
            resampler = nil
            producer?.isActive = false
            producer = nil
            status.isStreaming = false
            status.format = nil
        }
    }
}

final class UnavailableVirtualMicSink: VirtualMicSink {
    let state = VirtualMicBackendFactory.status(for: .none, device: nil).sinkState
    func start(format: PCMFormat) throws {}
    func write(_ samples: UnsafePointer<Float>, frames: Int) -> Int { frames }
    func stop() {}
}
