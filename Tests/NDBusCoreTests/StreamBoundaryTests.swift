import XCTest
@testable import NDBusCore

/// 긴 공백·재시작 경계 신호(렌더러·가상 마이크), 가상 마이크 링 초과 감지, 경계 샘플레이트.
final class StreamBoundaryTests: XCTestCase {
    /// 리뷰 재현: 링에 데이터가 남아 있는 48kHz에서 2,400프레임(50ms) 공백이 오면, 렌더러는 언더런을 기다리지 않고
    /// 경계에서 옛 오디오를 버리고 다시 프라이밍한 뒤 새 구간을 페이드인해야 합니다.
    func testFiftyMillisecondGapReprimesRendererAtBoundary() {
        let renderer = OutputRenderer(sourceFormat: .stereo48k, outputSampleRate: 48_000, preset: .hifiStable, expectedBlockFrames: 256)
        let producer = renderer.producer
        let splicer = StreamSplicer(channels: 2, emit: { producer.write($0, frames: $1) }, onBoundary: { renderer.markDiscontinuity() })
        splicer.reset(sampleRate: 48_000)
        var packet = [Float](repeating: 0.3, count: 128 * 2)
        var out = [Float](repeating: 0, count: 256 * 2)
        var left: [Float] = []
        func push(_ value: Float, _ continuity: PCMContinuity) {
            for i in packet.indices { packet[i] = value }
            splicer.push(&packet, frames: 128, continuity: continuity)
        }
        func render() {
            renderer.render(into: &out, frames: 256)
            left += stride(from: 0, to: out.count, by: 2).map { out[$0] }
        }
        push(0.3, .restart)
        for _ in 0..<60 { push(0.3, .continuous); push(0.3, .continuous); render() } // 링에 여유를 두고 재생
        XCTAssertEqual(renderer.statePointer.pointee.phase, .running)
        XCTAssertGreaterThan(producer.availableToRead, 128, "링에 데이터가 남아 있는 상태")
        let mark = left.count
        push(0.7, .gap(lostFrames: 2_400)) // 50ms 공백 뒤 새 구간
        render()
        XCTAssertEqual(renderer.reprimeCount, 1, "경계 신호 전달")
        XCTAssertEqual(renderer.statePointer.pointee.phase, .priming, "언더런 없이도 경계에서 다시 프라이밍")
        XCTAssertEqual(renderer.underrunCount, 0)
        for _ in 0..<40 { push(0.7, .continuous); push(0.7, .continuous); render() }
        let after = Array(left[mark...])
        let firstNew = try? XCTUnwrap(after.firstIndex { $0 > 0.31 })
        XCTAssertNotNil(firstNew)
        if let firstNew {
            XCTAssertFalse(after[firstNew...].contains { abs($0 - 0.3) < 1e-6 }, "경계 앞 옛 오디오(0.3)는 새 구간 뒤에 나오지 않음")
        }
        XCTAssertEqual(left.last, 0.7)
        let maxJump = zip(after.dropFirst(), after).map { abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(maxJump, 0.02, "페이드아웃 → 무음 프라이밍 → 페이드인, 계단 없음")
    }

    /// 리뷰 재현: 경계 뒤 새 데이터가 이미 충분해도 2ms 페이드아웃이 끝날 때까지 기다린 뒤 페이드인해야 합니다
    /// (48kHz 32/64프레임 블록에서 꼬리 도중 0.6→0.2 급변이 나던 경우).
    func testReprimeFinishesFadeOutBeforeFadeInWithSmallBlocks() {
        for block in [32, 64] {
            let renderer = OutputRenderer(sourceFormat: .stereo48k, outputSampleRate: 48_000, preset: .lowLatency, expectedBlockFrames: block)
            var dc = [Float](repeating: 0.8, count: 2_048 * 2)
            var out = [Float](repeating: 0, count: block * 2)
            var left: [Float] = []
            func render(_ count: Int) {
                for _ in 0..<count {
                    renderer.render(into: &out, frames: block)
                    left += stride(from: 0, to: out.count, by: 2).map { out[$0] }
                }
            }
            renderer.producer.write(&dc, frames: 1_024)
            render(640 / block) // 링을 비우지 않을 만큼(640 < 1024프레임)
            XCTAssertEqual(left.last, 0.8)
            XCTAssertEqual(renderer.underrunCount, 0)
            // 경계 + 이미 충분한 새 데이터(1024프레임 선도착, 0.4)
            renderer.markDiscontinuity()
            for i in dc.indices { dc[i] = 0.4 }
            renderer.producer.write(&dc, frames: 1_024)
            render(768 / block)
            XCTAssertEqual(renderer.underrunCount, 0)
            XCTAssertEqual(renderer.reprimeCount, 1)
            XCTAssertEqual(left.last, 0.4)
            let maxJump = zip(left.dropFirst(), left).map { abs($0 - $1) }.max() ?? 1
            // 0.8을 96프레임 코사인으로 내리는 최대 기울기 ≈ 0.0131
            XCTAssertLessThan(maxJump, 0.0135, "블록 \(block): 페이드아웃이 끝난 뒤 페이드인(계단 없음)")
        }
    }

    /// 가상 마이크 경로: 긴 공백·재시작에 경계 신호를 보내고, 백엔드가 실제로 받은 프레임 수로 링 초과를 셉니다.
    func testVirtualMicReceivesBoundaryAndOverrunIsCounted() {
        let sink = RecordingVirtualMicSink()
        let state = VirtualMicInbound.SinkState(sink: sink)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: PCMPacket.maxDatagramBytes, alignment: 16)
        defer { raw.deallocate() }
        let samples = (raw + PCMPacket.headerBytes).bindMemory(to: Float.self, capacity: 128 * 2)
        samples.initialize(repeating: 0.5, count: 128 * 2)
        func deliver(_ frame: UInt64, _ continuity: PCMContinuity) {
            let header = PCMPacket.Header(route: .localMicToRemote, channels: 2, flags: 0, sampleRate: 48_000,
                                          frameCount: 128, streamID: 3, streamFrame: frame)
            state.deliver(header: header, samples: samples, continuity: continuity)
        }
        deliver(0, .restart)
        deliver(128, .continuous)
        XCTAssertEqual(sink.discontinuities, 0)
        deliver(128 + 2_400, .gap(lostFrames: 2_400)) // 50ms 공백
        XCTAssertEqual(sink.discontinuities, 1, "긴 공백 → markDiscontinuity")
        deliver(2_656, .gap(lostFrames: 128)) // 짧은 손실(2.7ms)은 무음으로 메움
        XCTAssertEqual(sink.discontinuities, 1)
        XCTAssertEqual(state.droppedFrames, 0)
        sink.acceptLimit = 10 // 백엔드 링이 거의 가득 참
        deliver(2_784, .continuous)
        XCTAssertGreaterThan(state.droppedFrames, 0, "실제로 쓴 프레임 수로 링 초과 감지")
        sink.acceptLimit = nil
        deliver(2_912, .continuous)
        XCTAssertEqual(sink.discontinuities, 2, "링 초과 뒤 새 구간도 경계로 알림")
    }

    /// Verifies boundary sample rate combinations (such as a 768 kHz USB DAC) never stall or crash the renderer.
    func testBoundarySampleRatesDoNotCrashRenderer() {
        let cases: [(Double, Double)] = [(8_000, 768_000), (44_100, 768_000), (768_000, 44_100), (192_000, 768_000), (768_000, 768_000)]
        for (source, output) in cases {
            let renderer = OutputRenderer(sourceFormat: PCMFormat(sampleRate: source, channels: 2), outputSampleRate: output,
                                          preset: .hifiStable, expectedBlockFrames: 512)
            var input = [Float](repeating: 0.25, count: 1_024 * 2)
            var out = [Float](repeating: 0, count: 512 * 2)
            var sawAudio = false
            for _ in 0..<60 {
                renderer.producer.write(&input, frames: Int(max(1, 512 * source / output)) + 64)
                renderer.render(into: &out, frames: 512)
                if out.contains(where: { $0 > 0.2 }) { sawAudio = true }
            }
            XCTAssertTrue(sawAudio, "\(source)→\(output)")
        }
        XCTAssertTrue(PCMPacket.sampleRateRange.contains(768_000))
        let raw = UnsafeMutableRawPointer.allocate(byteCount: PCMPacket.maxDatagramBytes, alignment: 16)
        defer { raw.deallocate() }
        for rate in [4_000.0, 1_000_000.0] {
            let header = PCMPacket.Header(route: .remoteOutputToLocal, channels: 2, flags: 0, sampleRate: rate,
                                          frameCount: 128, streamID: 1, streamFrame: 0)
            PCMPacket.writeHeader(header, to: raw)
            XCTAssertNil(PCMPacket.parseHeader(raw, length: header.datagramBytes), "계약 밖 레이트 \(rate) 거부")
        }
    }
}
