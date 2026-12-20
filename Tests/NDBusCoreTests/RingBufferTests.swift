import CNDBusAtomics
import XCTest
@testable import NDBusCore

final class RingBufferTests: XCTestCase {
    func testWrapAroundFullAndEmpty() {
        let ring = SPSCRingBuffer(capacityFrames: 6, channels: 2) // 8로 올림
        let view = ring.view
        XCTAssertEqual(view.capacityFrames, 8)
        var input: [Float] = (0..<20).map(Float.init)
        XCTAssertEqual(view.write(&input, frames: 10), 8, "가득 차면 넘치는 새 프레임을 버림")
        XCTAssertEqual(view.availableToWrite, 0)
        var out = [Float](repeating: -1, count: 20)
        XCTAssertEqual(view.read(into: &out, frames: 5), 5)
        XCTAssertEqual(Array(out.prefix(10)), Array(input.prefix(10)))
        var more: [Float] = (100..<110).map(Float.init)
        XCTAssertEqual(view.write(&more, frames: 5), 5) // 끝을 넘어 감싸 씀
        XCTAssertEqual(view.availableToRead, 8)
        XCTAssertEqual(view.read(into: &out, frames: 8), 8)
        XCTAssertEqual(Array(out.prefix(16)), Array(input[10..<16]) + more)
        XCTAssertEqual(view.read(into: &out, frames: 1), 0, "비면 0")
        view.writeSilence(frames: 3)
        view.resync(keepingNewest: 1)
        XCTAssertEqual(view.availableToRead, 1)
    }

    /// 생산자·소비자 스레드를 실제로 동시에 돌려 1,000,000 프레임 순서가 하나도 어긋나지 않는지 봅니다.
    func testConcurrentProducerConsumerPreservesEveryFrame() {
        let ring = SPSCRingBuffer(capacityFrames: 1_024, channels: 2)
        let view = ring.view
        let total = 1_000_000
        let done = expectation(description: "consumer")
        let errors = ErrorCounter()
        Thread {
            var next = 0
            var chunk = [Float](repeating: 0, count: 2 * 97)
            while next < total {
                let n = min(97, total - next)
                for f in 0..<n { chunk[2 * f] = Float(next + f); chunk[2 * f + 1] = -Float(next + f) }
                var written = 0
                while written < n {
                    written += chunk.withUnsafeBufferPointer { view.write($0.baseAddress! + written * 2, frames: n - written) }
                }
                next += n
            }
        }.start()
        Thread {
            var expected = 0
            var buffer = [Float](repeating: 0, count: 2 * 61)
            while expected < total {
                let n = buffer.withUnsafeMutableBufferPointer { view.read(into: $0.baseAddress!, frames: 61) }
                for f in 0..<n where buffer[2 * f] != Float(expected + f) || buffer[2 * f + 1] != -Float(expected + f) {
                    errors.increment()
                }
                expected += n
            }
            done.fulfill()
        }.start()
        wait(for: [done], timeout: 20)
        XCTAssertEqual(errors.value, 0)
    }
}

final class SharedMemoryRingBufferTests: XCTestCase {
    private let shmName = "/ndbus_test_\(getpid())"

    override func tearDown() {
        SharedMemoryRingBuffer.unlink(name: shmName)
    }

    func testABIConstantsMatchContract() {
        typealias L = SharedMemoryRingBuffer.Layout
        XCTAssertEqual(L.name, "/ndbus.mic.v1")
        XCTAssertEqual(L.magic, 0x4E44_4253)
        XCTAssertEqual(String(decoding: withUnsafeBytes(of: L.magic.bigEndian) { Array($0) }, as: UTF8.self), "NDBS")
        XCTAssertEqual(L.version, 2, "v2: 형식 seqlock 필수(v1 소비자는 열지 못함)")
        XCTAssertEqual(L.version, UInt32(NDB_SHM_VERSION))
        XCTAssertEqual(L.magic, UInt32(NDB_SHM_MAGIC))
        XCTAssertEqual(L.headerBytes, Int(NDB_SHM_HEADER_BYTES))
        // Swift 오프셋 상수 = C 헤더(드라이버가 include) offsetof
        let pairs: [(Int, Int32)] = [(L.magicOffset, Int32(NDB_SHM_FIELD_MAGIC)), (L.versionOffset, Int32(NDB_SHM_FIELD_VERSION)),
                                     (L.sampleRateOffset, Int32(NDB_SHM_FIELD_SAMPLE_RATE)), (L.channelsOffset, Int32(NDB_SHM_FIELD_CHANNELS)),
                                     (L.capacityFramesOffset, Int32(NDB_SHM_FIELD_CAPACITY)),
                                     (L.formatGenerationOffset, Int32(NDB_SHM_FIELD_FORMAT_GENERATION)),
                                     (L.formatStartFrameOffset, Int32(NDB_SHM_FIELD_FORMAT_START_FRAME)),
                                     (L.writeFrameIndexOffset, Int32(NDB_SHM_FIELD_WRITE_INDEX)),
                                     (L.readFrameIndexOffset, Int32(NDB_SHM_FIELD_READ_INDEX)),
                                     (L.isActiveOffset, Int32(NDB_SHM_FIELD_IS_ACTIVE)),
                                     (L.heartbeatMsOffset, Int32(NDB_SHM_FIELD_HEARTBEAT)), (L.headerBytes, Int32(NDB_SHM_FIELD_PCM))]
        for (swift, field) in pairs { XCTAssertEqual(swift, Int(ndb_shm_offset_of(field)), "field \(field)") }
        XCTAssertNil(L.totalBytes(capacityFrames: 1 << 23, channels: 2), "용량 상한")
        XCTAssertNil(L.totalBytes(capacityFrames: 1_000, channels: 2), "2의 거듭제곱 아님")
        XCTAssertNil(L.totalBytes(capacityFrames: 1_024, channels: 9), "채널 상한")
        XCTAssertEqual(L.defaultChannels, 2)
        XCTAssertEqual(L.defaultCapacityFrames, 16_384)
        for offset in [L.writeFrameIndexOffset, L.readFrameIndexOffset, L.isActiveOffset, L.headerBytes] {
            XCTAssertEqual(offset % 64, 0, "64바이트 캐시라인 정렬")
        }
        XCTAssertGreaterThanOrEqual(L.readFrameIndexOffset - L.writeFrameIndexOffset, 128, "Apple Silicon 128B 줄 분리")
        XCTAssertEqual(L.heartbeatMsOffset % 8, 0)
        XCTAssertEqual(L.totalBytes(capacityFrames: 16_384, channels: 2), 512 + 16_384 * 2 * 4)
    }

    func testProducerConsumerRoundTripThroughRealPOSIXSharedMemory() throws {
        let producer = try SharedMemoryRingBuffer.createProducer(name: shmName, sampleRate: 96_000, channels: 2, capacityFrames: 1_024)
        let consumer = try SharedMemoryRingBuffer.openConsumer(name: shmName)
        XCTAssertEqual(consumer.magic, SharedMemoryRingBuffer.Layout.magic)
        XCTAssertEqual(consumer.version, 2)
        XCTAssertEqual(consumer.sampleRate, 96_000)
        XCTAssertEqual(consumer.channels, 2)
        XCTAssertEqual(consumer.capacityFrames, 1_024)
        XCTAssertTrue(consumer.isActive)
        XCTAssertFalse(consumer.isStale())

        // 원시 바이트 오프셋이 문서(SharedMemoryABI.md)와 같은지 별도 매핑으로 직접 읽어 봅니다.
        var st = stat()
        let raw = try mapRaw(&st)
        defer { munmap(raw, Int(st.st_size)) }
        XCTAssertEqual(st.st_mode & 0o777, 0o666, "coreaudiod(_coreaudiod)가 열 수 있게 0666")
        XCTAssertEqual(raw.load(fromByteOffset: 0, as: UInt32.self), 0x4E44_4253)
        XCTAssertEqual(raw.load(fromByteOffset: 4, as: UInt32.self), 2)
        XCTAssertEqual(raw.load(fromByteOffset: 8, as: Float64.self), 96_000)
        XCTAssertEqual(raw.load(fromByteOffset: 16, as: UInt32.self), 2)
        XCTAssertEqual(raw.load(fromByteOffset: 20, as: UInt32.self), 1_024)
        XCTAssertEqual(raw.load(fromByteOffset: 384, as: UInt32.self), 1)

        var samples: [Float] = (0..<(2 * 1_000)).map { Float($0) * 0.001 }
        XCTAssertEqual(producer.write(&samples, frames: 700), 700)
        XCTAssertEqual(raw.load(fromByteOffset: 128, as: UInt64.self), 700, "writeFrameIndex @128")
        XCTAssertEqual(raw.load(fromByteOffset: 512, as: Float.self), samples[0], "PCM @512")
        XCTAssertEqual(raw.load(fromByteOffset: 512 + 4 * 5, as: Float.self), samples[5])
        var out = [Float](repeating: 0, count: 2 * 1_000)
        XCTAssertEqual(consumer.read(into: &out, frames: 700), 700)
        XCTAssertEqual(raw.load(fromByteOffset: 256, as: UInt64.self), 700, "readFrameIndex @256")
        XCTAssertEqual(Array(out.prefix(1_400)), Array(samples.prefix(1_400)))

        // wrap-around: 1024 용량에 700 + 600.
        XCTAssertEqual(producer.write(&samples, frames: 600), 600)
        XCTAssertEqual(consumer.read(into: &out, frames: 600), 600)
        XCTAssertEqual(Array(out.prefix(1_200)), Array(samples.prefix(1_200)))
        XCTAssertGreaterThan(raw.load(fromByteOffset: 392, as: UInt64.self), 0, "heartbeatMs @392")

        producer.updateSampleRate(48_000)
        XCTAssertEqual(consumer.sampleRate, 48_000)
        producer.isActive = false
        XCTAssertFalse(consumer.isActive)
    }

    /// 리뷰 재현: 48kHz PCM 64프레임이 남은 채 96kHz로 바꾸면, 소비자는 경계까지 버리고, 장치를 새 레이트로 맞췄다고
    /// 확인(activeGeneration)한 뒤에만 새 레이트 PCM을 읽어야 합니다.
    func testRateSwitchDiscardsOldRatePCMAndWaitsForAcknowledgement() throws {
        let producer = try SharedMemoryRingBuffer.createProducer(name: shmName, sampleRate: 48_000, channels: 2, capacityFrames: 1_024)
        let consumer = try SharedMemoryRingBuffer.openConsumer(name: shmName)
        var out = [Float](repeating: 9, count: 128 * 2)
        guard case .formatChanged(48_000, let g48) = consumer.consumerRead(into: &out, frames: 128, activeGeneration: 0) else {
            return XCTFail("처음 열면 현재 형식을 알려 줌")
        }
        XCTAssertEqual(Set(out), [0], "형식 알림 블록은 무음")
        var old = [Float](repeating: 0.48, count: 64 * 2)
        producer.write(&old, frames: 64)
        producer.updateSampleRate(96_000)
        var fresh = [Float](repeating: 0.96, count: 32 * 2)
        producer.write(&fresh, frames: 32)
        XCTAssertEqual(consumer.formatStartFrame, 64, "전환 경계 = 그때의 writeFrameIndex")
        guard case .formatChanged(96_000, let g96) = consumer.consumerRead(into: &out, frames: 128, activeGeneration: g48) else {
            return XCTFail("세대 변경 알림")
        }
        XCTAssertEqual(Set(out), [0])
        XCTAssertEqual(consumer.ring.readIndex.load(), 64, "이전 레이트 64프레임은 버려짐")
        // 장치를 바꾸기 전(옛 세대로 다시 부름)에는 새 세대 PCM을 읽지 않음
        if case .frames = consumer.consumerRead(into: &out, frames: 128, activeGeneration: g48) { XCTFail("확인 전에는 읽으면 안 됨") }
        XCTAssertEqual(consumer.ring.readIndex.load(), 64)
        XCTAssertEqual(consumer.consumerRead(into: &out, frames: 128, activeGeneration: g96), .frames(32))
        XCTAssertEqual(Set(out.prefix(64)), [0.96], "새 레이트 PCM만")
        XCTAssertEqual(Set(out.dropFirst(64)), [0], "모자란 뒤쪽은 0")
        // 같은 레이트의 스트림 경계(긴 공백·재시작)도 같은 방식으로 알려짐
        producer.write(&fresh, frames: 32)
        producer.markDiscontinuity()
        guard case .formatChanged(96_000, _) = consumer.consumerRead(into: &out, frames: 128, activeGeneration: g96) else {
            return XCTFail("스트림 경계 알림")
        }
        XCTAssertEqual(consumer.ring.availableToRead, 0, "경계 앞 옛 오디오는 버림")
    }

    /// 다른 스레드가 48k/96k 전환과 쓰기를 반복하는 동안 소비자가 받은 모든 블록은 지금 장치 레이트의 샘플만 담아야 합니다.
    func testConcurrentRateSwitchNeverMixesRatesInOneBlock() throws {
        let producer = try SharedMemoryRingBuffer.createProducer(name: shmName, sampleRate: 48_000, channels: 2, capacityFrames: 4_096)
        let consumer = try SharedMemoryRingBuffer.openConsumer(name: shmName)
        let done = expectation(description: "producer")
        Thread {
            var chunk = [Float](repeating: 0, count: 64 * 2)
            for i in 0..<4_000 {
                let rate: Double = i % 2 == 0 ? 48_000 : 96_000
                producer.updateSampleRate(rate)
                for k in chunk.indices { chunk[k] = rate == 48_000 ? 0.48 : 0.96 }
                for _ in 0..<3 { producer.write(&chunk, frames: 64) }
            }
            done.fulfill()
        }.start()
        var out = [Float](repeating: 0, count: 96 * 2)
        var active: UInt32 = 0
        var deviceRate = 0.0
        var blocks = 0, mixed = 0, wrongRate = 0, changes = 0
        let until = Date().addingTimeInterval(1.5)
        while Date() < until {
            switch consumer.consumerRead(into: &out, frames: 96, activeGeneration: active) {
            case .formatChanged(let rate, let generation):
                deviceRate = rate // 장치를 새 레이트로 맞춘 뒤 그 세대를 확인
                active = generation
                changes += 1
            case .frames(let n) where n > 0:
                blocks += 1
                let tags = Set(out.prefix(n * 2))
                if tags.count != 1 { mixed += 1 }
                if let tag = tags.first, tag != (deviceRate == 48_000 ? 0.48 : 0.96) { wrongRate += 1 }
            default:
                break
            }
        }
        wait(for: [done], timeout: 10)
        print("[shm] blocks=\(blocks) formatChanges=\(changes) mixed=\(mixed) wrongRate=\(wrongRate)")
        XCTAssertGreaterThan(blocks, 100)
        XCTAssertGreaterThan(changes, 10)
        XCTAssertEqual(mixed, 0, "한 블록에 두 레이트 샘플 혼합")
        XCTAssertEqual(wrongRate, 0, "장치 레이트와 다른 레이트의 샘플")
    }

    /// 생산자가 형식 갱신 도중(세대 홀수) 죽은 상황: 소비자는 멈추지 않고 무음, 다음 생산자는 유한 시간에 복구합니다.
    func testProducerCrashMidUpdateIsRecoveredWithoutHanging() throws {
        do {
            let crashed = try SharedMemoryRingBuffer.createProducer(name: shmName, sampleRate: 48_000, capacityFrames: 512)
            var frame = [Float](repeating: 0.5, count: 8)
            crashed.write(&frame, frames: 4)
        }
        let raw = try mapRawWritable()
        defer { munmap(raw, 4_096) }
        let generation = AtomicU32Slot(raw + SharedMemoryRingBuffer.Layout.formatGenerationOffset)
        generation.store(generation.load() | 1) // 홀수로 남김 = 갱신 도중 종료
        let consumer = try SharedMemoryRingBuffer.openConsumer(name: shmName)
        var out = [Float](repeating: 9, count: 16)
        XCTAssertEqual(consumer.consumerRead(into: &out, frames: 8, activeGeneration: 0), .updating, "반복 대기 없이 무음")
        XCTAssertEqual(Set(out), [0])
        XCTAssertEqual(consumer.sampleRate, 48_000, "레이트 읽기도 멈추지 않음")
        let started = Date()
        let revived = try SharedMemoryRingBuffer.createProducer(name: shmName, sampleRate: 48_000, capacityFrames: 512)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
        XCTAssertTrue(revived.isFormatStable, "다시 열 때 짝수 세대로 복구")
        guard case .formatChanged(48_000, let g) = consumer.consumerRead(into: &out, frames: 8, activeGeneration: 0) else {
            return XCTFail("복구 뒤 형식 알림")
        }
        var fresh = [Float](repeating: 0.25, count: 8)
        revived.write(&fresh, frames: 4)
        XCTAssertEqual(consumer.consumerRead(into: &out, frames: 8, activeGeneration: g), .frames(4))
        XCTAssertEqual(Set(out.prefix(8)), [0.25])
    }

    func testStaleCheckDoesNotUnderflowWhenHeartbeatIsNewer() throws {
        let producer = try SharedMemoryRingBuffer.createProducer(name: shmName, sampleRate: 48_000, capacityFrames: 512)
        let consumer = try SharedMemoryRingBuffer.openConsumer(name: shmName)
        let raw = try mapRawWritable()
        defer { munmap(raw, 4_096) }
        let heartbeat = AtomicU64Slot(raw + SharedMemoryRingBuffer.Layout.heartbeatMsOffset)
        heartbeat.store(monotonicMilliseconds() + 50) // 읽는 사이 생산자가 막 갱신한 경우(now < heartbeat)
        XCTAssertFalse(consumer.isStale(), "음수로 감겨 거짓 정지가 되면 안 됨")
        heartbeat.store(monotonicMilliseconds() - 2_000)
        XCTAssertTrue(consumer.isStale())
        producer.touchHeartbeat()
        XCTAssertFalse(consumer.isStale())
    }

    private func mapRawWritable() throws -> UnsafeMutableRawPointer {
        typealias Fn = @convention(c) (UnsafePointer<CChar>, Int32, Int, Int, Int, Int, Int, Int, Int) -> Int32
        let fn = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open"), to: Fn.self)
        let fd = shmName.withCString { fn($0, O_RDWR, 0, 0, 0, 0, 0, 0, 0) }
        guard fd >= 0 else { throw NDBusError("shm_open failed", status: errno) }
        defer { close(fd) }
        guard let raw = mmap(nil, 4_096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), raw != MAP_FAILED else {
            throw NDBusError("mmap failed", status: errno)
        }
        return raw
    }

    func testReopenKeepsIndicesAndRejectsGarbage() throws {
        do {
            let first = try SharedMemoryRingBuffer.createProducer(name: shmName, sampleRate: 48_000, capacityFrames: 512)
            var frame: [Float] = [1, 2, 3, 4]
            first.write(&frame, frames: 2)
        }
        let again = try SharedMemoryRingBuffer.createProducer(name: shmName, sampleRate: 48_000, capacityFrames: 512)
        XCTAssertEqual(again.ring.availableToRead, 2, "같은 형식이면 이어 씀(소비자 매핑 유지)")
        let resized = try SharedMemoryRingBuffer.createProducer(name: shmName, sampleRate: 48_000, capacityFrames: 2_048)
        XCTAssertEqual(resized.capacityFrames, 2_048)
        XCTAssertThrowsError(try SharedMemoryRingBuffer.openConsumer(name: "/ndbus_missing_\(getpid())"))
    }

    private func mapRaw(_ st: inout stat) throws -> UnsafeMutableRawPointer {
        // 별도 fd로 열어 바이트를 직접 봅니다(O_CREAT가 없어 mode 인자는 쓰이지 않음).
        let fd = try openRaw()
        defer { close(fd) }
        fstat(fd, &st)
        guard let raw = mmap(nil, Int(st.st_size), PROT_READ, MAP_SHARED, fd, 0), raw != MAP_FAILED else {
            throw NDBusError("mmap failed", status: errno)
        }
        return raw
    }

    private func openRaw() throws -> Int32 {
        typealias Fn = @convention(c) (UnsafePointer<CChar>, Int32, Int, Int, Int, Int, Int, Int, Int) -> Int32
        let fn = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open"), to: Fn.self)
        let fd = shmName.withCString { fn($0, O_RDONLY, 0, 0, 0, 0, 0, 0, 0) }
        guard fd >= 0 else { throw NDBusError("shm_open failed", status: errno) }
        return fd
    }
}

final class ErrorCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
