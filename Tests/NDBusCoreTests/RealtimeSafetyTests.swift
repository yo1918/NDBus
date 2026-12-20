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
}

// MARK: malloc_logger 훅

private typealias MallocLogger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
nonisolated(unsafe) private var probeThread: pthread_t?
nonisolated(unsafe) private var probeCount = 0

private let probeLogger: MallocLogger = { type, _, _, _, _, _ in
    // MALLOC_LOG_TYPE_ALLOCATE = 2. 이 테스트 스레드의 할당만 셉니다.
    guard type & 2 != 0, let thread = probeThread, pthread_equal(pthread_self(), thread) != 0 else { return }
    probeCount += 1
}

enum AllocationProbe {
    static func countAllocations(_ body: () -> Void) -> Int {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return -1 }
        let slot = symbol.assumingMemoryBound(to: Optional<MallocLogger>.self)
        probeCount = 0
        probeThread = pthread_self()
        slot.pointee = probeLogger
        body()
        slot.pointee = nil
        probeThread = nil
        return probeCount
    }
}
