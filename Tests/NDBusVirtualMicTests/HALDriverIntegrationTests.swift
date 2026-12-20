import Darwin
import Foundation
import XCTest
import NDBusCore

private struct DriverHarness {
    let handle: UnsafeMutableRawPointer

    func symbol<T>(_ name: String, as type: T.Type) throws -> T {
        let address = try XCTUnwrap(dlsym(handle, "ndb_test_" + name), "missing test symbol: \(name)")
        return unsafeBitCast(address, to: type)
    }
}

final class HALDriverIntegrationTests: XCTestCase {
    func testSignedDriverReadsABI2AndAppliesRateBeforeConsuming() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let harnessPath = environment["NDBUS_DRIVER_HARNESS"],
              let driverPath = environment["NDBUS_DRIVER_EXECUTABLE"] else {
            throw XCTSkip("Run Drivers/NDBusMic/test-driver.sh to load the signed driver.")
        }

        let library = dlopen(harnessPath, RTLD_NOW | RTLD_LOCAL)
        let handle = try XCTUnwrap(library, library == nil ? String(cString: dlerror()) : harnessPath)
        defer { dlclose(handle) }
        let harness = DriverHarness(handle: handle)
        typealias Status = @convention(c) () -> Int32
        let reserve = try harness.symbol("reserve", as: Status.self)
        let open = try harness.symbol("open", as: (@convention(c) (UnsafePointer<CChar>) -> Int32).self)
        let close = try harness.symbol("close", as: (@convention(c) () -> Void).self)
        let getProperties = try harness.symbol("properties", as: (@convention(c) (UnsafeMutablePointer<Double>) -> Int32).self)
        let getRate = try harness.symbol("rate", as: (@convention(c) () -> Double).self)
        let setRate = try harness.symbol("set_rate", as: (@convention(c) (Double) -> Int32).self)
        let pendingRate = try harness.symbol("pending_rate", as: (@convention(c) () -> UInt32).self)
        let applyRate = try harness.symbol("apply_rate", as: Status.self)
        let start = try harness.symbol("start", as: Status.self)
        let stop = try harness.symbol("stop", as: Status.self)
        let stamp = try harness.symbol("stamp", as: (@convention(c) (
            UnsafeMutablePointer<Double>, UnsafeMutablePointer<UInt64>, UnsafeMutablePointer<UInt64>
        ) -> Int32).self)
        let read = try harness.symbol("read", as: (@convention(c) (UnsafeMutablePointer<Float>, UInt32) -> Int32).self)
        let beginFormatUpdate = try harness.symbol("begin_format_update", as: Status.self)
        let setVersion = try harness.symbol("set_version", as: (@convention(c) (UInt32) -> Int32).self)

        let installed = try AudioDeviceManager.devices().contains {
            $0.uid == "com.ndbus.mic.device" || $0.name == "NDBus Mic"
        }
        guard !installed else { throw XCTSkip("Run the driver harness on a host without NDBus Mic loaded.") }
        guard reserve() == 0 else {
            XCTFail("Cannot reserve the production SHM name exclusively. No existing region was modified.")
            return
        }
        var ownsName = true
        defer { if ownsName { SharedMemoryRingBuffer.unlink() } }
        defer { close() }
        guard driverPath.withCString(open) == 0 else {
            XCTFail("Driver factory or initialization failed.")
            return
        }
        let expectedRates: [Double] = [44_100, 48_000, 88_200, 96_000, 192_000]
        var publishedRates = Array(repeating: 0.0, count: expectedRates.count)
        XCTAssertEqual(getProperties(&publishedRates), 0)
        XCTAssertEqual(publishedRates, expectedRates)
        XCTAssertEqual(getRate(), 48_000)
        XCTAssertNotEqual(setRate(32_000), 0)
        XCTAssertEqual(setRate(96_000), 0)
        try waitUntil("manual rate request") { pendingRate() == 96_000 }
        XCTAssertEqual(getRate(), 48_000)
        XCTAssertEqual(applyRate(), 0)
        XCTAssertEqual(getRate(), 96_000)

        var producer = try SharedMemoryRingBuffer.createProducer(sampleRate: 44_100)
        let frames = 512
        var output = [Float](repeating: 0, count: frames * 2)
        func render() {
            output.withUnsafeMutableBufferPointer { buffer in
                buffer.initialize(repeating: -99)
                XCTAssertEqual(read(buffer.baseAddress!, UInt32(frames)), 0)
            }
        }
        func samples(_ value: Float) -> [Float] {
            (0..<(frames * 4)).map { $0.isMultiple(of: 2) ? value : -value }
        }
        func assertSilent(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(output.allSatisfy { $0.bitPattern == 0 }, file: file, line: line)
        }

        let poison = samples(0.93)
        XCTAssertEqual(setVersion(1), 0)
        XCTAssertEqual(poison.withUnsafeBufferPointer { producer.write($0.baseAddress!, frames: frames) }, frames)
        XCTAssertEqual(start(), 0)
        defer { XCTAssertEqual(stop(), 0) }
        usleep(80_000)
        render()
        assertSilent()
        XCTAssertEqual(pendingRate(), 0)
        XCTAssertEqual(producer.ring.readIndex.load(), 0)
        try replaceSharedRegion()
        producer = try SharedMemoryRingBuffer.createProducer(sampleRate: 44_100)

        var previousRate = 96_000.0
        var previousAmplitude: Float = 0
        var lastSampleTime = 0.0
        var lastHostTime: UInt64 = 0
        var lastSeed: UInt64 = 0
        XCTAssertEqual(stamp(&lastSampleTime, &lastHostTime, &lastSeed), 0)
        for (index, rate) in expectedRates.enumerated() {
            XCTAssertEqual(poison.withUnsafeBufferPointer { producer.write($0.baseAddress!, frames: frames) }, frames)
            producer.updateSampleRate(rate)
            let input = samples(Float(index + 1) / 8)
            XCTAssertEqual(input.withUnsafeBufferPointer { producer.write($0.baseAddress!, frames: frames * 2) }, frames * 2)

            if index > 0 {
                // 직전 레이트로 재생하던 마지막 샘플에서 2ms 코사인으로 감쇠한 뒤 무음이 된다.
                render()
                let length = (Int(previousRate) + 250) / 500
                for frame in 0..<frames {
                    let gain = frame < length ? Float(0.5 + 0.5 * cos(.pi * Double(frame + 1) / Double(length))) : 0
                    XCTAssertEqual(output[frame * 2], previousAmplitude * gain, accuracy: 0.000_001)
                    XCTAssertEqual(output[frame * 2 + 1], -output[frame * 2])
                }
            }
            try waitUntil("producer rate request for \(rate)") {
                producer.touchHeartbeat()
                render()
                assertSilent()
                return pendingRate() == UInt32(rate)
            }
            XCTAssertEqual(getRate(), previousRate)
            let boundary = producer.formatStartFrame
            XCTAssertEqual(producer.ring.readIndex.load(), boundary)
            for _ in 0..<3 {
                render()
                assertSilent()
                XCTAssertEqual(producer.ring.readIndex.load(), boundary)
            }

            XCTAssertEqual(applyRate(), 0)
            XCTAssertEqual(getRate(), rate)
            previousRate = rate
            var sampleTime = 0.0
            var hostTime: UInt64 = 0
            var seed: UInt64 = 0
            XCTAssertEqual(stamp(&sampleTime, &hostTime, &seed), 0)
            XCTAssertGreaterThan(seed, lastSeed)
            XCTAssertGreaterThanOrEqual(hostTime, lastHostTime)
            lastSeed = seed
            lastHostTime = hostTime
            XCTAssertEqual(sampleTime.truncatingRemainder(dividingBy: 512), 0)

            render()
            assertSilent()
            XCTAssertEqual(producer.ring.readIndex.load(), boundary)
            render()
            let amplitude = input[0]
            let fadeFrames = Int((rate * 0.002).rounded())
            XCTAssertGreaterThan(output[0], 0)
            XCTAssertLessThan(output[0], amplitude)
            for frame in 0..<frames {
                let expectedGain = frame < fadeFrames
                    ? Float(0.5 - 0.5 * cos(.pi * Double(frame + 1) / Double(fadeFrames))) : 1
                XCTAssertEqual(output[frame * 2], amplitude * expectedGain, accuracy: 0.000_001)
                XCTAssertEqual(output[frame * 2 + 1], -output[frame * 2])
            }
            render()
            XCTAssertEqual(output.map(\.bitPattern), input.suffix(frames * 2).map(\.bitPattern))
            previousAmplitude = amplitude
        }

        // 빈 링에서도 직전 샘플에서 코사인으로 감쇠하고 2ms가 지나면 나머지는 0이다.
        render()
        XCTAssertGreaterThan(output[0], 0)
        XCTAssertLessThan(output[0], 0.625)
        XCTAssertTrue(output.dropFirst(384 * 2).allSatisfy { $0 == 0 })

        XCTAssertEqual(poison.withUnsafeBufferPointer { producer.write($0.baseAddress!, frames: frames) }, frames)
        let unread = producer.ring.readIndex.load()
        XCTAssertEqual(beginFormatUpdate(), 0)
        XCTAssertFalse(producer.isFormatStable)
        render()
        assertSilent()
        XCTAssertEqual(producer.ring.readIndex.load(), unread)
        producer.updateSampleRate(192_000)
        producer.isActive = false
        render()
        assertSilent()
        XCTAssertEqual(producer.ring.readIndex.load(), unread)
        producer.isActive = true
        usleep(550_000)
        XCTAssertTrue(producer.isStale())
        render()
        assertSilent()
        XCTAssertEqual(producer.ring.readIndex.load(), unread)

        // 기존 mmap이 살아 있는 동안 이름을 새 객체로 바꿔, 1초 뒤 새 생산자에게 붙는지 확인한다.
        try replaceSharedRegion()
        producer = try SharedMemoryRingBuffer.createProducer(sampleRate: 192_000)
        let replacement = samples(0.125)
        XCTAssertEqual(replacement.withUnsafeBufferPointer { producer.write($0.baseAddress!, frames: frames * 2) }, frames * 2)
        try waitUntil("driver remap") {
            producer.touchHeartbeat()
            render()
            return output[0] > 0
        }
        render()
        XCTAssertEqual(output.map(\.bitPattern), replacement.suffix(frames * 2).map(\.bitPattern))

        func replaceSharedRegion() throws {
            SharedMemoryRingBuffer.unlink()
            ownsName = reserve() == 0
            guard ownsName else { throw NDBusError("Cannot reserve a replacement SHM region.") }
        }
    }

    // MARK: - 회귀 테스트 (S1, O1, m1, m4)

    /// 드라이버를 열고 공유 메모리 이름을 확보한 상태로 body를 실행한다. 끝나면 드라이버·이름·하네스를 순서대로 정리한다.
    private func withDriver(_ body: (DriverHarness) throws -> Void) throws {
        let environment = ProcessInfo.processInfo.environment
        guard let harnessPath = environment["NDBUS_DRIVER_HARNESS"],
              let driverPath = environment["NDBUS_DRIVER_EXECUTABLE"] else {
            throw XCTSkip("Run Drivers/NDBusMic/test-driver.sh to load the signed driver.")
        }
        let library = dlopen(harnessPath, RTLD_NOW | RTLD_LOCAL)
        let handle = try XCTUnwrap(library, library == nil ? String(cString: dlerror()) : harnessPath)
        defer { dlclose(handle) }
        let harness = DriverHarness(handle: handle)
        let installed = try AudioDeviceManager.devices().contains {
            $0.uid == "com.ndbus.mic.device" || $0.name == "NDBus Mic"
        }
        guard !installed else { throw XCTSkip("Run the driver harness on a host without NDBus Mic loaded.") }
        let reserve = try harness.symbol("reserve", as: (@convention(c) () -> Int32).self)
        guard reserve() == 0 else {
            XCTFail("Cannot reserve the production SHM name exclusively. No existing region was modified.")
            return
        }
        defer { SharedMemoryRingBuffer.unlink() }
        let open = try harness.symbol("open", as: (@convention(c) (UnsafePointer<CChar>) -> Int32).self)
        let close = try harness.symbol("close", as: (@convention(c) () -> Void).self)
        guard driverPath.withCString(open) == 0 else {
            XCTFail("Driver factory or initialization failed.")
            return
        }
        defer { close() }
        try body(harness)
    }

    /// 앞뒤에 카나리아 영역을 둔 출력 버퍼. 드라이버가 요청한 프레임 밖에 쓰면 카나리아가 깨진다.
    private final class GuardedBuffer {
        static let guardFloats = 4096
        static let canary = Float(bitPattern: 0xA5A5_A5A5)
        let base: UnsafeMutablePointer<Float>
        let count: Int
        var pcm: UnsafeMutablePointer<Float> { base + Self.guardFloats }

        init(frames: Int) {
            count = frames * 2
            base = .allocate(capacity: count + 2 * Self.guardFloats)
            base.initialize(repeating: Self.canary, count: count + 2 * Self.guardFloats)
        }

        deinit { base.deallocate() }

        func prepare() { pcm.update(repeating: -99, count: count) }

        var guardsIntact: Bool {
            (0..<Self.guardFloats).allSatisfy {
                base[$0].bitPattern == Self.canary.bitPattern &&
                    pcm[count + $0].bitPattern == Self.canary.bitPattern
            }
        }

        var samples: [Float] { Array(UnsafeBufferPointer(start: pcm, count: count)) }
    }

    private func pattern(_ value: Float, frames: Int) -> [Float] {
        (0..<(frames * 2)).map { $0.isMultiple(of: 2) ? value : -value }
    }

    func testDriverIgnoresHeaderChannelAndCapacityTamperingAfterMapping() throws {
        try withDriver { harness in
            let start = try harness.symbol("start", as: (@convention(c) () -> Int32).self)
            let stop = try harness.symbol("stop", as: (@convention(c) () -> Int32).self)
            let read = try harness.symbol("read", as: (@convention(c) (UnsafeMutablePointer<Float>, UInt32) -> Int32).self)
            let fuzzStart = try harness.symbol("fuzz_start", as: (@convention(c) () -> Int32).self)
            let fuzzStop = try harness.symbol("fuzz_stop", as: (@convention(c) () -> Int64).self)

            let frames = 512
            let producer = try SharedMemoryRingBuffer.createProducer(sampleRate: 48_000)
            let input = pattern(0.25, frames: frames)
            let buffer = GuardedBuffer(frames: frames)
            func cycle() -> Int32 {
                _ = input.withUnsafeBufferPointer { producer.write($0.baseAddress!, frames: frames) }
                buffer.prepare()
                return read(buffer.pcm, UInt32(frames))
            }
            XCTAssertEqual(start(), 0)
            defer { XCTAssertEqual(stop(), 0) }
            try waitUntil("driver mapping") {
                _ = cycle()
                return buffer.samples.last == -0.25
            }

            XCTAssertEqual(fuzzStart(), 0)
            var failures = 0
            for _ in 0..<60_000 {
                if cycle() != 0 || !buffer.guardsIntact ||
                    !buffer.samples.allSatisfy({ $0.isFinite && abs($0) <= 0.25 }) { failures += 1 }
            }
            let flips = fuzzStop()
            XCTAssertEqual(failures, 0)
            XCTAssertGreaterThan(flips, 1_000)

            // 헤더가 돌아와도, 바뀌어 있는 동안에도 같은 PCM 흐름이 이어졌어야 한다.
            XCTAssertEqual(cycle(), 0)
            XCTAssertEqual(buffer.samples.map(\.bitPattern), input.map(\.bitPattern))
            XCTAssertTrue(buffer.guardsIntact)
        }
    }

    func testStateChangesFadeOutFromLastSampleOverTwoMilliseconds() throws {
        try withDriver { harness in
            let start = try harness.symbol("start", as: (@convention(c) () -> Int32).self)
            let stop = try harness.symbol("stop", as: (@convention(c) () -> Int32).self)
            let read = try harness.symbol("read", as: (@convention(c) (UnsafeMutablePointer<Float>, UInt32) -> Int32).self)
            let beginFormatUpdate = try harness.symbol("begin_format_update", as: (@convention(c) () -> Int32).self)

            let frames = 512
            let fadeFrames = (48_000 + 250) / 500
            let amplitude: Float = 0.25
            let producer = try SharedMemoryRingBuffer.createProducer(sampleRate: 48_000)
            let input = pattern(amplitude, frames: frames)
            let buffer = GuardedBuffer(frames: frames)
            func render() {
                buffer.prepare()
                XCTAssertEqual(read(buffer.pcm, UInt32(frames)), 0)
            }
            func settle() throws {
                try waitUntil("steady playback") {
                    producer.touchHeartbeat()
                    _ = input.withUnsafeBufferPointer { producer.write($0.baseAddress!, frames: frames) }
                    render()
                    return buffer.samples.map(\.bitPattern) == input.map(\.bitPattern)
                }
            }
            func assertCosineFadeOut(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
                render()
                let output = buffer.samples
                // 첫 샘플이 직전 값에서 거의 안 벌어져야 클릭이 없다.
                XCTAssertEqual(output[0], amplitude, accuracy: 0.001, name, file: file, line: line)
                for frame in 0..<frames {
                    let gain = frame < fadeFrames ? Float(0.5 + 0.5 * cos(.pi * Double(frame + 1) / Double(fadeFrames))) : 0
                    XCTAssertEqual(output[frame * 2], amplitude * gain, accuracy: 0.000_001, "\(name) frame \(frame)",
                                   file: file, line: line)
                    XCTAssertEqual(output[frame * 2 + 1], -output[frame * 2], file: file, line: line)
                }
                render()
                XCTAssertTrue(buffer.samples.allSatisfy { $0.bitPattern == 0 }, "\(name) stays silent", file: file, line: line)
            }

            XCTAssertEqual(start(), 0)
            defer { XCTAssertEqual(stop(), 0) }
            try settle()

            // 새 세대(스트림 경계)
            producer.markDiscontinuity()
            assertCosineFadeOut("format changed")
            try settle()

            // 생산자가 형식을 갱신하는 중(홀수 세대)
            XCTAssertEqual(beginFormatUpdate(), 0)
            assertCosineFadeOut("updating")
            producer.markDiscontinuity()
            try settle()

            // 생산자 비활성
            producer.isActive = false
            assertCosineFadeOut("inactive")
            producer.isActive = true
            try settle()

            // heartbeat 만료
            usleep(550_000)
            XCTAssertTrue(producer.isStale())
            assertCosineFadeOut("stale heartbeat")
            producer.touchHeartbeat()
            try settle()

            // 입력 세션이 끝났다가 다시 시작돼도 이전 세션의 마지막 샘플이 새어 나오지 않는다.
            XCTAssertEqual(stop(), 0)
            XCTAssertEqual(start(), 0)
            render()
            XCTAssertTrue(buffer.samples.allSatisfy { $0.bitPattern == 0 })
            XCTAssertTrue(buffer.guardsIntact)
        }
    }

    func testUnansweredConfigurationRequestTimesOutAndIsRequestedAgain() throws {
        try withDriver { harness in
            let setRate = try harness.symbol("set_rate", as: (@convention(c) (Double) -> Int32).self)
            let getRate = try harness.symbol("rate", as: (@convention(c) () -> Double).self)
            let pendingAction = try harness.symbol("pending_action", as: (@convention(c) () -> UInt64).self)
            let perform = try harness.symbol("perform", as: (@convention(c) (UInt64) -> Int32).self)

            XCTAssertEqual(setRate(96_000), 0)
            try waitUntil("manual rate request") { pendingAction() != 0 }
            let first = pendingAction()
            let requestedAt = ProcessInfo.processInfo.systemUptime
            // 호스트가 Perform/Abort를 부르지 않으면 1~2초 안에 요청을 지우고 같은 레이트를 다시 요청한다.
            try waitUntil("timeout re-request", seconds: 3) { pendingAction() != first }
            let elapsed = ProcessInfo.processInfo.systemUptime - requestedAt
            XCTAssertGreaterThan(elapsed, 1.0)
            XCTAssertLessThan(elapsed, 2.0)
            let second = pendingAction()
            XCTAssertEqual(UInt32(truncatingIfNeeded: second), 96_000)
            XCTAssertNotEqual(perform(first), 0, "the timed-out action must be rejected")
            XCTAssertEqual(getRate(), 48_000)
            XCTAssertEqual(perform(second), 0)
            XCTAssertEqual(getRate(), 96_000)
        }
    }

    func testInitializeRepeatAndExtraReleaseKeepComLifecycleBalanced() throws {
        try withDriver { harness in
            let lifecycle = try harness.symbol("lifecycle", as: (@convention(c) () -> Int32).self)
            XCTAssertEqual(lifecycle(), 0, "negative value is the failing step")
        }
    }

    private func waitUntil(_ description: String, seconds: Double = 2, _ condition: () -> Bool) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw NDBusError("timed out waiting for \(description)")
            }
            usleep(5_000)
        }
    }
}
