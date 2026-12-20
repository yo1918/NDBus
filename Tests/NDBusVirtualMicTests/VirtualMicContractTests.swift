import Foundation
import XCTest
import NDBusCore
@testable import NDBusVirtualMic

private final class PlaybackProbe: BlackHolePlayback, @unchecked Sendable {
    var device: AudioDeviceInfo?
    var renderer: OutputRenderer?
    var starts = 0
    var stops = 0
    var startError: NDBusError?

    func make(device: AudioDeviceInfo, renderer: OutputRenderer) -> any BlackHolePlayback {
        self.device = device
        self.renderer = renderer
        return self
    }

    func start(bufferFrames: UInt32?) throws {
        XCTAssertNil(bufferFrames)
        starts += 1
        if let startError { throw startError }
    }

    func stop() { stops += 1 }
}

final class VirtualMicContractTests: XCTestCase {
    private let hal = AudioDeviceInfo(
        id: 0, uid: "com.ndbus.mic.device", name: "Changed name", manufacturer: "NDBus",
        nominalSampleRate: 48_000, availableSampleRates: HiResSampleRate.supported,
        inputChannels: 2, outputChannels: 0, isDefaultInput: false, isDefaultOutput: false, transportType: 0
    )
    private let blackHole = AudioDeviceInfo(
        id: 0, uid: "BlackHole2ch_UID", name: "BlackHole 2ch", manufacturer: "Existential Audio",
        nominalSampleRate: 48_000, availableSampleRates: HiResSampleRate.supported,
        inputChannels: 2, outputChannels: 2, isDefaultInput: false, isDefaultOutput: false, transportType: 0
    )

    func testFactoryPriorityNameFallbackAndUnavailableStatus() {
        XCTAssertEqual(VirtualMicBackendFactory.detectStatus(devices: [blackHole, hal]).kind, .halDriver)
        var renamed = hal
        renamed.uid = "other-uid"
        renamed.name = "NDBus Mic"
        XCTAssertTrue(VirtualMicBackendFactory.detectStatus(devices: [renamed]).isReady)
        XCTAssertEqual(VirtualMicBackendFactory.detectStatus(devices: [blackHole]).kind, .blackHole)
        var outputOnly = blackHole
        outputOnly.name = "BlackHole"
        outputOnly.inputChannels = 0
        XCTAssertEqual(VirtualMicBackendFactory.detectStatus(devices: [outputOnly]).kind, .blackHole)
        outputOnly.outputChannels = 0
        let missing = VirtualMicBackendFactory.detectStatus(devices: [outputOnly])
        XCTAssertEqual(missing.kind, .none)
        XCTAssertFalse(missing.isInstalled)
        XCTAssertFalse(missing.isReady)
        XCTAssertTrue(missing.message.contains("brew install blackhole-2ch"))
        XCTAssertTrue(VirtualMicBackendFactory.make(kind: .halDriver) is HALSharedMemoryVirtualMicSink)
        XCTAssertTrue(VirtualMicBackendFactory.make(kind: .blackHole) is BlackHoleVirtualMicSink)
        XCTAssertEqual(VirtualMicBackendFactory.make(kind: .none).state.backend, "none")
    }

    func testHALSinkWritesActualFramesAndPublishesRestartBoundaries() throws {
        let devices = [hal]
        let name = "/ta-mic-" + UUID().uuidString.prefix(16)
        defer { SharedMemoryRingBuffer.unlink(name: name) }
        let sink = HALSharedMemoryVirtualMicSink(devices: { devices }, createProducer: { rate in
            try SharedMemoryRingBuffer.createProducer(name: name, sampleRate: rate, capacityFrames: 8)
        })
        XCTAssertTrue(sink.state.isReady)
        XCTAssertFalse(sink.state.isStreaming)
        XCTAssertThrowsError(try sink.start(format: .init(sampleRate: 48_000, channels: 1)))
        try sink.start(format: .stereo48k)
        let consumer = try SharedMemoryRingBuffer.openConsumer(name: name)
        XCTAssertTrue(sink.state.isStreaming)
        XCTAssertEqual(sink.state.format, .stereo48k)
        XCTAssertTrue(consumer.isActive)
        let generation = consumer.formatGeneration

        let first = [Float](repeating: 0.25, count: 20)
        XCTAssertEqual(first.withUnsafeBufferPointer { sink.write($0.baseAddress!, frames: 10) }, 8)
        XCTAssertEqual(first.withUnsafeBufferPointer { sink.write($0.baseAddress!, frames: 1) }, 0)
        XCTAssertFalse(consumer.isStale())
        sink.markDiscontinuity()
        XCTAssertNotEqual(consumer.formatGeneration, generation)
        XCTAssertEqual(consumer.formatStartFrame, 8)
        var output = [Float](repeating: -1, count: 16)
        XCTAssertEqual(consumer.consumerRead(into: &output, frames: 8, activeGeneration: generation),
                       .formatChanged(sampleRate: 48_000, generation: consumer.formatGeneration))
        XCTAssertTrue(output.allSatisfy { $0 == 0 })

        let newFormat = PCMFormat(sampleRate: 96_000, channels: 2)
        try sink.start(format: newFormat)
        XCTAssertEqual(consumer.sampleRate, 96_000)
        XCTAssertEqual(sink.state.format, newFormat)
        XCTAssertEqual(first.withUnsafeBufferPointer { sink.write($0.baseAddress!, frames: 8) }, 8)
        sink.stop()
        XCTAssertFalse(consumer.isActive)
        XCTAssertFalse(sink.state.isStreaming)
        XCTAssertNil(sink.state.format)
        XCTAssertEqual(first.withUnsafeBufferPointer { sink.write($0.baseAddress!, frames: 1) }, 0)
        try sink.start(format: newFormat)
        XCTAssertEqual(consumer.formatStartFrame, 16)
        sink.stop()
    }

    func testHALSinkReportsConsumerThatNeverAdvancesReadIndex() throws {
        let devices = [hal]
        let name = "/ta-mic-" + UUID().uuidString.prefix(16)
        defer { SharedMemoryRingBuffer.unlink(name: name) }
        // 용량 8프레임이면 미응답 한도도 8프레임이다.
        let sink = VirtualMicBackendFactory.makeDefault(devices: { devices }, createProducer: { rate in
            try SharedMemoryRingBuffer.createProducer(name: name, sampleRate: rate, capacityFrames: 8)
        })
        try sink.start(format: .stereo48k)
        let consumer = try SharedMemoryRingBuffer.openConsumer(name: name)
        let samples = [Float](repeating: 0.25, count: 16)
        func write(_ frames: Int) { _ = samples.withUnsafeBufferPointer { sink.write($0.baseAddress!, frames: frames) } }

        write(7)
        XCTAssertTrue(sink.state.isStreaming)
        XCTAssertEqual(sink.state.detail, "Changed name")
        write(1)
        XCTAssertFalse(sink.state.isStreaming)
        XCTAssertTrue(sink.state.isReady)
        XCTAssertTrue(sink.state.detail.contains("not being read"), sink.state.detail)

        // 소비자가 한 프레임이라도 읽으면 정상으로 돌아온다.
        var output = [Float](repeating: 0, count: 16)
        XCTAssertEqual(consumer.consumerRead(into: &output, frames: 4, activeGeneration: consumer.formatGeneration),
                       .frames(4))
        XCTAssertTrue(sink.state.isStreaming)
        XCTAssertEqual(sink.state.detail, "Changed name")

        // 링이 가득 차 쓰기가 버려져도 미응답 프레임으로 센다.
        write(4)
        XCTAssertTrue(sink.state.isStreaming)
        write(4)
        XCTAssertFalse(sink.state.isStreaming)
        sink.stop()
        XCTAssertFalse(sink.state.isStreaming)
    }

    func testHALSinkStallLimitIsTwoHundredMillisecondsOfFrames() throws {
        let name = "/ta-mic-" + UUID().uuidString.prefix(16)
        defer { SharedMemoryRingBuffer.unlink(name: name) }
        let devices = [hal]
        let sink = HALSharedMemoryVirtualMicSink(devices: { devices }, createProducer: { rate in
            try SharedMemoryRingBuffer.createProducer(name: name, sampleRate: rate)
        })
        try sink.start(format: .stereo48k)
        let samples = [Float](repeating: 0, count: 2 * 9_600)
        func write(_ frames: Int) { _ = samples.withUnsafeBufferPointer { sink.write($0.baseAddress!, frames: frames) } }
        write(9_599)
        XCTAssertTrue(sink.state.isStreaming)
        write(1)
        XCTAssertFalse(sink.state.isStreaming)
        sink.stop()
    }

    func testAutomaticBlackHoleFeedsRealRendererAndReprimes() throws {
        let devices = [blackHole]
        let probe = PlaybackProbe()
        let sink = VirtualMicBackendFactory.makeDefault(devices: { devices }, makePlayer: probe.make)
        XCTAssertEqual(sink.state.backend, "blackHole")
        let source = PCMFormat(sampleRate: 44_100, channels: 2)
        try sink.start(format: source)
        XCTAssertEqual(probe.device, blackHole)
        XCTAssertEqual(probe.starts, 1)
        XCTAssertEqual(sink.state.format, source)
        let renderer = try XCTUnwrap(probe.renderer)
        XCTAssertEqual(renderer.outputSampleRate, 48_000)
        XCTAssertEqual(renderer.preset, .lowLatency)

        let first = (0..<8_192).map { $0.isMultiple(of: 2) ? Float(0.25) : -0.25 }
        XCTAssertEqual(first.withUnsafeBufferPointer { sink.write($0.baseAddress!, frames: 4_096) }, 4_096)
        var output = [Float](repeating: -99, count: 512)
        renderer.render(into: &output, frames: 256)
        XCTAssertTrue(output.allSatisfy { $0 == 0 })
        renderer.render(into: &output, frames: 256)
        XCTAssertEqual(output[510], 0.25, accuracy: 0.001)
        XCTAssertEqual(output[511], -0.25, accuracy: 0.001)

        let boundary = renderer.producer.writeIndex.load()
        let previousReprimes = renderer.reprimeCount
        sink.markDiscontinuity()
        XCTAssertEqual(renderer.reprimeCount, previousReprimes + 1)
        let second = first.map { -2 * $0 }
        XCTAssertEqual(second.withUnsafeBufferPointer { sink.write($0.baseAddress!, frames: 4_096) }, 4_096)
        renderer.render(into: &output, frames: 256)
        XCTAssertEqual(renderer.producer.readIndex.load(), boundary)
        XCTAssertTrue(output.dropFirst(96 * 2).allSatisfy { $0 == 0 })
        renderer.render(into: &output, frames: 256)
        XCTAssertEqual(output[510], -0.5, accuracy: 0.001)
        XCTAssertEqual(output[511], 0.5, accuracy: 0.001)

        let space = renderer.producer.availableToWrite
        let tooMuch = [Float](repeating: 0, count: (space + 10) * 2)
        XCTAssertEqual(tooMuch.withUnsafeBufferPointer { sink.write($0.baseAddress!, frames: space + 10) }, space)
        sink.stop()
        XCTAssertEqual(probe.stops, 1)
        XCTAssertFalse(sink.state.isStreaming)
        XCTAssertNil(sink.state.format)
    }

    func testAutomaticFallsBackWhenHALSharedMemoryCannotOpen() throws {
        let devices = [hal, blackHole]
        let probe = PlaybackProbe()
        let sink = VirtualMicBackendFactory.makeDefault(
            devices: { devices },
            createProducer: { _ in throw NDBusError("test shared memory unavailable") },
            makePlayer: probe.make
        )
        XCTAssertEqual(sink.state.backend, "halDriver")
        try sink.start(format: .stereo48k)
        XCTAssertEqual(sink.state.backend, "blackHole")
        XCTAssertTrue(sink.state.isStreaming)
        XCTAssertEqual(probe.starts, 1)
        sink.stop()
    }

    func testBlackHoleStartFailureReleasesPlaybackAndReportsError() {
        let devices = [blackHole]
        let probe = PlaybackProbe()
        probe.startError = NDBusError("test output failed")
        let sink = BlackHoleVirtualMicSink(devices: { devices }, makePlayer: probe.make)
        XCTAssertThrowsError(try sink.start(format: .stereo48k))
        XCTAssertEqual(probe.starts, 1)
        XCTAssertEqual(probe.stops, 1)
        XCTAssertFalse(sink.state.isStreaming)
        XCTAssertFalse(sink.state.isReady)
        XCTAssertTrue(sink.state.detail.contains("test output failed"))
    }

    func testDefaultFactoryAndInstallerStatusUseActualDeviceLookup() throws {
        let devices = try AudioDeviceManager.devices()
        let actual = VirtualMicBackendFactory.detectStatus()
        XCTAssertEqual(actual, VirtualMicBackendFactory.detectStatus(devices: devices))
        XCTAssertEqual(VirtualMicBackendFactory.makeDefault().state, actual.sinkState)

        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Scripts/install-driver.sh")
        let process = Process()
        let output = Pipe()
        process.executableURL = script
        process.arguments = ["status"]
        process.standardOutput = output
        try process.run()
        let response = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let lines = response.split(separator: "\n")
        guard lines.count == 2 else { return XCTFail(response) }
        let hasHAL = devices.contains { $0.inputChannels >= 2 &&
            ($0.uid == "com.ndbus.mic.device" || $0.name == "NDBus Mic") }
        let hasBlackHole = devices.contains { $0.outputChannels >= 2 &&
            ($0.name == "BlackHole" || ($0.name == "BlackHole 2ch" && $0.inputChannels >= 2)) }
        XCTAssertTrue(lines[0].hasSuffix("CoreAudio=\(hasHAL ? "yes" : "no")"), response)
        XCTAssertTrue(lines[1].hasSuffix("CoreAudio=\(hasBlackHole ? "yes" : "no")"), response)
    }
}
