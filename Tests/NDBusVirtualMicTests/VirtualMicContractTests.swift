import Foundation
import XCTest
import NDBusCore
@testable import NDBusVirtualMic

final class VirtualMicContractTests: XCTestCase {
    private let hal = AudioDeviceInfo(
        id: 0, uid: "com.ndbus.mic.device", name: "Changed name", manufacturer: "NDBus",
        nominalSampleRate: 48_000, availableSampleRates: HiResSampleRate.supported,
        inputChannels: 2, outputChannels: 0, isDefaultInput: false, isDefaultOutput: false, transportType: 0
    )
    private let unrelatedDuplex = AudioDeviceInfo(
        id: 1, uid: "com.example.other.device", name: "Other Loopback 2ch", manufacturer: "Example",
        nominalSampleRate: 48_000, availableSampleRates: HiResSampleRate.supported,
        inputChannels: 2, outputChannels: 2, isDefaultInput: false, isDefaultOutput: false, transportType: 0
    )

    func testFactoryDetectionNameFallbackAndUnavailableStatus() {
        XCTAssertEqual(VirtualMicBackendFactory.detectStatus(devices: [unrelatedDuplex, hal]).kind, .halDriver)
        var renamed = hal
        renamed.uid = "other-uid"
        renamed.name = "NDBus Mic"
        XCTAssertTrue(VirtualMicBackendFactory.detectStatus(devices: [renamed]).isReady)
        let missing = VirtualMicBackendFactory.detectStatus(devices: [unrelatedDuplex])
        XCTAssertEqual(missing.kind, .none)
        XCTAssertFalse(missing.isInstalled)
        XCTAssertFalse(missing.isReady)
        XCTAssertTrue(missing.message.contains("NDBus Mic"))
        XCTAssertTrue(VirtualMicBackendFactory.make(kind: .halDriver) is HALSharedMemoryVirtualMicSink)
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

    func testAutomaticPropagatesErrorWhenHALSharedMemoryCannotOpen() throws {
        let devices = [hal, unrelatedDuplex]
        let sink = VirtualMicBackendFactory.makeDefault(
            devices: { devices },
            createProducer: { _ in throw NDBusError("test shared memory unavailable") }
        )
        XCTAssertEqual(sink.state.backend, "halDriver")
        XCTAssertThrowsError(try sink.start(format: .stereo48k))
        XCTAssertFalse(sink.state.isStreaming)
        XCTAssertFalse(sink.state.isReady)
        XCTAssertTrue(sink.state.detail.contains("test shared memory unavailable"))
        sink.stop()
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
        guard lines.count == 1 else { return XCTFail(response) }
        let hasHAL = devices.contains { $0.inputChannels >= 2 &&
            ($0.uid == "com.ndbus.mic.device" || $0.name == "NDBus Mic") }
        XCTAssertTrue(lines[0].hasPrefix("NDBus Mic | "), response)
        XCTAssertTrue(lines[0].hasSuffix("CoreAudio=\(hasHAL ? "yes" : "no")"), response)
    }

    func testHALSinkResamples16kHzInputTo48kHzSharedMemory() throws {
        let devices = [hal]
        let name = "/ta-mic-" + UUID().uuidString.prefix(16)
        defer { SharedMemoryRingBuffer.unlink(name: name) }
        let sink = HALSharedMemoryVirtualMicSink(devices: { devices }, createProducer: { rate in
            try SharedMemoryRingBuffer.createProducer(name: name, sampleRate: rate, capacityFrames: 4_096)
        })
        try sink.start(format: PCMFormat(sampleRate: 16_000, channels: 2))
        let consumer = try SharedMemoryRingBuffer.openConsumer(name: name)
        XCTAssertEqual(consumer.sampleRate, 48_000)
        XCTAssertEqual(sink.state.format, PCMFormat(sampleRate: 48_000, channels: 2))
        XCTAssertTrue(sink.state.isReady)
        XCTAssertTrue(sink.state.isStreaming)

        let inFrames = 640
        var input = [Float](repeating: 0, count: inFrames * 2)
        for f in 0..<inFrames {
            let v = Float(sin(2.0 * .pi * 1_000.0 * Double(f) / 16_000.0)) * 0.5
            input[2 * f] = v
            input[2 * f + 1] = -v
        }
        let accepted = input.withUnsafeBufferPointer { sink.write($0.baseAddress!, frames: inFrames) }
        XCTAssertEqual(accepted, inFrames)

        var output = [Float](repeating: 0, count: 1_024 * 2)
        let read = consumer.consumerRead(into: &output, frames: 1_024, activeGeneration: consumer.formatGeneration)
        guard case .frames(let count) = read else {
            return XCTFail("expected resampled frames, got \(read)")
        }
        XCTAssertGreaterThan(count, 500)
        let peak = output.prefix(count * 2).map(abs).max() ?? 0
        XCTAssertEqual(peak, 0.5, accuracy: 0.05)
        sink.stop()
    }

    func testHALSinkInvalidFormatThrowsAndSurfacesErrorInState() {
        let devices = [hal]
        let sink = HALSharedMemoryVirtualMicSink(devices: { devices })
        XCTAssertThrowsError(try sink.start(format: PCMFormat(sampleRate: 48_000, channels: 1)))
        XCTAssertFalse(sink.state.isReady)
        XCTAssertFalse(sink.state.isStreaming)
        XCTAssertTrue(sink.state.detail.contains("stereo PCM"), sink.state.detail)
    }
}
