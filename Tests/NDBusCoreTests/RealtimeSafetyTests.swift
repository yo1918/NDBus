import CNDBusAllocProbe
import CoreAudio
import XCTest
@testable import NDBusCore

/// 실시간 오디오 콜백 경로에 메모리 할당·ARC가 없는지 실제로 잽니다.
///
/// libmalloc의 `malloc_logger` 훅(Instruments·leaks가 쓰는 공개 심볼)을 걸어 이 테스트 스레드에서 일어나는
/// 할당을 셉니다. 먼저 일부러 할당해 훅이 동작하는지 확인한 뒤, 렌더·캡처 경로를 수만 번 돌려 0건인지 봅니다.
/// 측정 구간의 반복도 while로 씁니다: 디버그(-Onone) 빌드에서는 `for i in 0..<n` 자체가 반복마다 64바이트를 할당합니다
/// (백트레이스로 확인: IndexingIterator.next → Range subscript 코루틴). 그래서 실시간 코드도 while만 씁니다.
final class RealtimeSafetyTests: XCTestCase {
    func testRealtimeStateTypesArePODSoNoARCOrLocksCanOccur() {
        // POD = 참조(클래스·클로저·배열) 필드가 없음 → retain/release·락·ObjC 메시지가 끼어들 수 없음.
        XCTAssertTrue(_isPOD(SPSCRingView.self))
        XCTAssertTrue(_isPOD(AtomicU64Slot.self))
        XCTAssertTrue(_isPOD(AtomicU32Slot.self))
        XCTAssertTrue(_isPOD(WindowedSincResampler.self))
        XCTAssertTrue(_isPOD(DriftController.self))
        XCTAssertTrue(_isPOD(OutputRenderState.self))
        XCTAssertTrue(_isPOD(CaptureRingWriter.self))
    }

    func testMallocProbeDetectsAllocations() {
        let count = AllocationProbe.countAllocations {
            let array = [Int](repeating: 1, count: Int.random(in: 100...200))
            XCTAssertFalse(array.isEmpty)
        }
        XCTAssertGreaterThan(count, 0, "훅이 할당을 실제로 잡는지 먼저 확인")
    }

    func testOutputRenderPathPerformsZeroAllocations() {
        let renderer = OutputRenderer(sourceFormat: PCMFormat(sampleRate: 96_000, channels: 2), outputSampleRate: 48_000,
                                      preset: .hifiStable, expectedBlockFrames: 512)
        let input = UnsafeMutablePointer<Float>.allocate(capacity: 1_024 * 2)
        input.initialize(repeating: 0.1, count: 1_024 * 2)
        let output = UnsafeMutablePointer<Float>.allocate(capacity: 512 * 2)
        // 4채널 non-interleaved 장치처럼 버퍼 4개짜리 AudioBufferList도 시험합니다.
        let list = AudioBufferList.allocate(maximumBuffers: 4)
        let planes = UnsafeMutablePointer<Float>.allocate(capacity: 512 * 4)
        for i in 0..<4 {
            list[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(512 * 4), mData: planes + i * 512)
        }
        defer {
            input.deallocate()
            output.deallocate()
            planes.deallocate()
            free(list.unsafeMutablePointer)
        }
        let state = renderer.statePointer
        let producer = renderer.producer
        renderer.volume = 0.7 // 곱셈 경로도 포함
        let allocations = AllocationProbe.countAllocations {
            var i = 0
            while i < 3_000 { // 96k→48k sinc(280탭) 보간 경로 포함
                producer.write(input, frames: 1_024) // 네트워크 수신 스레드의 링 쓰기
                state.pointee.render(into: output, frames: 512)
                if i % 3 == 0 { state.pointee.render(bufferList: list) }
                i += 1
            }
            // 언더런·페이드 경로
            i = 0
            while i < 200 { state.pointee.render(into: output, frames: 512); i += 1 }
        }
        XCTAssertEqual(allocations, 0, "렌더 콜백 경로 할당 수")
        XCTAssertGreaterThan(renderer.renderedFrames, 1_500_000)
        XCTAssertGreaterThan(state.pointee.resampler.interpolatedFrames, 1_000_000, "sinc 보간 경로를 실제로 탐")
        XCTAssertGreaterThan(renderer.underrunCount, 0, "언더런 경로도 실행됨")
        // 피크 측정은 .running / 언더런 페이드아웃 구간 모두에서 0 할당으로 동작하며, 소비 시 양수 피크를 반환하고 0으로 리셋됩니다.
        let peak = renderer.consumePeakLevels()
        XCTAssertGreaterThan(peak.left, 0)
        XCTAssertGreaterThan(peak.right, 0)
        XCTAssertEqual(renderer.consumePeakLevels(), .zero)
    }

    func testOutputPeakLevelsTrackExactLRAmplitudeDBFSAndReset() {
        let renderer = OutputRenderer(sourceFormat: PCMFormat(sampleRate: 48_000, channels: 2), outputSampleRate: 48_000,
                                      preset: .lowLatency, expectedBlockFrames: 128)
        let prime = renderer.primeFrames
        let totalFrames = prime + 1_024
        var input = [Float](repeating: 0, count: totalFrames * 2)
        // 프라이밍 및 2ms 페이드인(96프레임) 이후 구간에 정확한 L/R 진폭을 심습니다.
        let steadyStart = 256
        for f in steadyStart..<totalFrames {
            input[2 * f] = (f % 2 == 0) ? 0.5 : -0.5       // L peak = 0.5 (-6.0206 dBFS)
            input[2 * f + 1] = (f % 2 == 0) ? -0.25 : 0.1  // R peak = 0.25 (-12.0412 dBFS)
        }
        // NaN / Inf 샘플이 섞여도 피크가 오염되지 않는지 확인합니다.
        input[2 * (steadyStart + 10)] = .nan
        input[2 * (steadyStart + 11) + 1] = .infinity
        input.withUnsafeBufferPointer { _ = renderer.producer.write($0.baseAddress!, frames: totalFrames) }

        var out = [Float](repeating: 0, count: 512 * 2)
        out.withUnsafeMutableBufferPointer { ptr in
            // 1블록: priming → running 전환(무음 출력)
            renderer.render(into: ptr.baseAddress!, frames: 128)
            XCTAssertEqual(renderer.consumePeakLevels(), .zero)
            // 2블록: fade-in 통과
            renderer.render(into: ptr.baseAddress!, frames: 256)
            _ = renderer.consumePeakLevels()
            // 3블록: 정상 구간(L=0.5, R=0.25, NaN/Inf 포함)
            renderer.render(into: ptr.baseAddress!, frames: 512)
        }

        let levels = renderer.consumePeakLevels()
        XCTAssertEqual(levels.left, 0.5, accuracy: 1e-6)
        XCTAssertEqual(levels.right, 0.25, accuracy: 1e-6)
        XCTAssertEqual(levels.leftDBFS, 20 * log10f(0.5), accuracy: 1e-4)
        XCTAssertEqual(levels.rightDBFS, 20 * log10f(0.25), accuracy: 1e-4)
        // 재호출 시 0으로 초기화됨
        XCTAssertEqual(renderer.consumePeakLevels(), .zero)

        // 언더런 후 무음 구간에서는 피크가 0으로 수렴합니다.
        out.withUnsafeMutableBufferPointer { ptr in
            for _ in 0..<20 { renderer.render(into: ptr.baseAddress!, frames: 512) }
        }
        _ = renderer.consumePeakLevels() // 페이드아웃 꼬리 소진
        out.withUnsafeMutableBufferPointer { ptr in
            renderer.render(into: ptr.baseAddress!, frames: 512)
        }
        XCTAssertEqual(renderer.consumePeakLevels(), .zero)

        // 모노 출력은 좌/우 동일 값으로 미러링
        let monoRenderer = OutputRenderer(sourceFormat: PCMFormat(sampleRate: 48_000, channels: 1), outputSampleRate: 48_000,
                                          preset: .lowLatency, expectedBlockFrames: 128)
        let monoCount = monoRenderer.primeFrames + 512
        let monoIn = [Float](repeating: -0.75, count: monoCount)
        monoIn.withUnsafeBufferPointer { _ = monoRenderer.producer.write($0.baseAddress!, frames: monoCount) }
        var monoOut = [Float](repeating: 0, count: 512)
        monoOut.withUnsafeMutableBufferPointer { ptr in
            monoRenderer.render(into: ptr.baseAddress!, frames: 128)
            monoRenderer.render(into: ptr.baseAddress!, frames: 256)
            _ = monoRenderer.consumePeakLevels()
            monoRenderer.render(into: ptr.baseAddress!, frames: 256)
        }
        let monoLevels = monoRenderer.consumePeakLevels()
        XCTAssertEqual(monoLevels.left, 0.75, accuracy: 1e-6)
        XCTAssertEqual(monoLevels.right, 0.75, accuracy: 1e-6)

        // dBFS 경계값 검증
        XCTAssertEqual(StereoPeakLevels.linearToDBFS(0), -60)
        XCTAssertEqual(StereoPeakLevels.linearToDBFS(-0.5), -60)
        XCTAssertEqual(StereoPeakLevels.linearToDBFS(.nan), -60)
        XCTAssertEqual(StereoPeakLevels.linearToDBFS(.infinity), -60)
        XCTAssertEqual(StereoPeakLevels.linearToDBFS(1.0), 0, accuracy: 1e-5)
        XCTAssertEqual(StereoPeakLevels.linearToDBFS(2.0), 0, accuracy: 1e-5)
        XCTAssertEqual(StereoPeakLevels.linearToDBFS(1e-6), -60, accuracy: 1e-5)
    }

    func testCaptureWritePathPerformsZeroAllocations() {
        let ring = SPSCRingBuffer(capacityFrames: 8_192, channels: 2)
        let writer = CaptureRingWriter.make(ring: ring.view, maxFrames: 1_024)
        defer { writer.deallocate() }
        let interleaved = AudioBufferList.allocate(maximumBuffers: 1)
        let stereo = UnsafeMutablePointer<Float>.allocate(capacity: 512 * 2)
        stereo.initialize(repeating: 0.2, count: 512 * 2)
        interleaved[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(512 * 8), mData: stereo)
        let planar = AudioBufferList.allocate(maximumBuffers: 2)
        planar[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(512 * 4), mData: stereo)
        planar[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(512 * 4), mData: stereo + 512)
        let mono = AudioBufferList.allocate(maximumBuffers: 1)
        mono[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(512 * 4), mData: stereo)
        let sparse = AudioBufferList.allocate(maximumBuffers: 3) // 비활성(nil) 버퍼 + 겸용 장치 입력 건너뛰기
        sparse[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(512 * 8), mData: nil)
        sparse[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(512 * 4), mData: stereo)
        sparse[2] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(256 * 4), mData: stereo + 512)
        let skipping = CaptureRingWriter.make(ring: ring.view, maxFrames: 1_024, skipChannels: 2)
        defer { skipping.deallocate(); free(sparse.unsafeMutablePointer) }
        let sink = UnsafeMutablePointer<Float>.allocate(capacity: 8_192 * 2)
        defer {
            stereo.deallocate()
            sink.deallocate()
            free(interleaved.unsafeMutablePointer)
            free(planar.unsafeMutablePointer)
            free(mono.unsafeMutablePointer)
        }
        let view = ring.view
        let lists = (UnsafePointer(interleaved.unsafePointer), UnsafePointer(planar.unsafePointer), UnsafePointer(mono.unsafePointer),
                     UnsafePointer(sparse.unsafePointer))
        let allocations = AllocationProbe.countAllocations {
            var i = 0
            while i < 20_000 {
                writer.write(lists.0)
                writer.write(lists.1)
                writer.write(lists.2)
                skipping.write(lists.3)
                view.read(into: sink, frames: 8_192)
                i += 1
            }
        }
        XCTAssertEqual(allocations, 0, "캡처 IOProc 경로 할당 수")
    }

    func testMallocProbeIsThreadSafeUnderConcurrentBackgroundAllocations() {
        let slots = AtomicSlotBlock(count: 2)
        let keepRunning = slots.u32(0)
        let bgAllocBatches = slots.u64(1)
        keepRunning.store(1)

        let group = DispatchGroup()
        let workerCount = 4
        var w = 0
        while w < workerCount {
            let seed = UInt8(truncatingIfNeeded: w &+ 1)
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                while keepRunning.load() != 0 {
                    var bytes = [UInt8](repeating: seed, count: 256)
                    bytes.append(seed)
                    if bytes.count > 0 {
                        bgAllocBatches.add(1)
                    }
                }
            }
            w += 1
        }
        defer {
            keepRunning.store(0)
            group.wait()
        }

        // Wait briefly so background threads are actively hammering malloc() before probing starts.
        while bgAllocBatches.load() < 100 {
            usleep(100)
        }
        let batchesBefore = bgAllocBatches.load()

        var acc: UInt64 = 0
        let allocations = AllocationProbe.countAllocations {
            var i: UInt64 = 0
            while i < 500_000 {
                acc &+= (i ^ (i >> 3))
                i &+= 1
            }
        }

        let batchesAfter = bgAllocBatches.load()
        XCTAssertEqual(allocations, 0, "백그라운드 스레드 동시 할당 중에도 프로브 스레드 할당은 0이고 크래시 없어야 함")
        XCTAssertGreaterThan(batchesAfter, batchesBefore, "프로브 구간 동안 백그라운드 할당이 실제로 동시에 실행됨")
        XCTAssertNotEqual(acc, 0)
    }
}

// MARK: malloc_logger 훅 (C11 원자 구현, Swift 런타임 접근 없음)

enum AllocationProbe {
    static func countAllocations(_ body: () -> Void) -> Int {
        guard ndb_alloc_probe_start() != 0 else { return -1 }
        body()
        return Int(ndb_alloc_probe_stop())
    }
}
