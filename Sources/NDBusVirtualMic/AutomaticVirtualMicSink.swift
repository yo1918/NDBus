import Foundation
import NDBusCore

extension VirtualMicBackendFactory {
    static func makeDefault(
        devices: @escaping MicDeviceList,
        createProducer: @escaping SharedMicProducer = { try SharedMemoryRingBuffer.createProducer(sampleRate: $0) },
        makePlayer: @escaping BlackHolePlayerFactory = { AudioOutputPlayer(deviceID: $0.id, renderer: $1) }
    ) -> any VirtualMicSink {
        AutomaticVirtualMicSink(devices: devices, createProducer: createProducer, makePlayer: makePlayer)
    }
}

private final class AutomaticVirtualMicSink: VirtualMicSink, @unchecked Sendable {
    private let lock = NSLock()
    private let devices: MicDeviceList
    private let createProducer: SharedMicProducer
    private let makePlayer: BlackHolePlayerFactory
    private var selected: (any VirtualMicSink)?

    init(devices: @escaping MicDeviceList, createProducer: @escaping SharedMicProducer,
         makePlayer: @escaping BlackHolePlayerFactory) {
        self.devices = devices
        self.createProducer = createProducer
        self.makePlayer = makePlayer
    }

    var state: VirtualMicSinkState {
        lock.withLock {
            if let selected { return selected.state }
            return VirtualMicBackendFactory.detectStatus(devices: (try? devices()) ?? []).sinkState
        }
    }

    func start(format: PCMFormat) throws {
        try lock.withLock {
            selected?.stop()
            selected = nil
            let available = try devices()
            let snapshot: MicDeviceList = { available }
            switch VirtualMicBackendFactory.detectStatus(devices: available).kind {
            case .halDriver:
                let hal = HALSharedMemoryVirtualMicSink(devices: snapshot, createProducer: createProducer)
                selected = hal
                do {
                    try hal.start(format: format)
                    return
                } catch {
                    guard VirtualMicBackendFactory.device(for: .blackHole, in: available) != nil else { throw error }
                }
                fallthrough
            case .blackHole:
                let blackHole = BlackHoleVirtualMicSink(devices: snapshot, makePlayer: makePlayer)
                selected = blackHole
                try blackHole.start(format: format)
            case .none:
                selected = UnavailableVirtualMicSink()
            }
        }
    }

    func write(_ samples: UnsafePointer<Float>, frames: Int) -> Int {
        lock.withLock { selected?.write(samples, frames: frames) ?? 0 }
    }

    func markDiscontinuity() {
        lock.withLock { selected?.markDiscontinuity() }
    }

    func stop() {
        lock.withLock {
            selected?.stop()
            selected = nil
        }
    }
}
