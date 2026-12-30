import CoreAudio
import XCTest
@testable import NDBusCore

/// Windowed-sinc ASRC·PI 드리프트 추종·비트-트랜스페어런트 패스스루·2ms 코사인 페이드·볼륨.
final class ASRCTests: XCTestCase {
    // MARK: 리샘플러

    private func resample(_ input: [Float], channels: Int, step: Double, block: Int = 480) -> (output: [Float], resampler: WindowedSincResampler) {
        let ring = SPSCRingBuffer(capacityFrames: input.count / channels + 16, channels: channels)
        input.withUnsafeBufferPointer { _ = ring.view.write($0.baseAddress!, frames: input.count / channels) }
        let kernel = SincKernel(cutoff: SincKernel.cutoff(forStep: step))
        let capacity = Int(Double(block) * step) + 4 * kernel.halfTaps + 16
        let work = UnsafeMutablePointer<Float>.allocate(capacity: capacity * channels)
        defer { work.deallocate() }
        var resampler = WindowedSincResampler(work: work, capacityFrames: capacity, channels: channels, kernel: kernel)
        var out = [Float](repeating: 0, count: block * channels)
        var result: [Float] = []
        while out.withUnsafeMutableBufferPointer({ resampler.process(from: ring.view, into: $0.baseAddress!, frames: block, step: step) }) {
            result += out
        }
        return (result, resampler)
    }

    func testUnityStepIsBitExactAcrossOddBlockSizes() {
        let channels = 2
        let ring = SPSCRingBuffer(capacityFrames: 65_536, channels: channels)
        var generator = SplitMix64(seed: 7)
        let input = (0..<(40_000 * channels)).map { _ in generator.nextAudioSample() } + [-0.0, -0.0]
        input.withUnsafeBufferPointer { _ = ring.view.write($0.baseAddress!, frames: input.count / channels) }
        let kernel = SincKernel(cutoff: 1)
        let work = UnsafeMutablePointer<Float>.allocate(capacity: 8_192 * channels)
        defer { work.deallocate() }
        var resampler = WindowedSincResampler(work: work, capacityFrames: 8_192, channels: channels, kernel: kernel)
        var output: [Float] = []
        var block = [Float](repeating: 0, count: 4_096 * channels)
        for size in [1, 7, 64, 333, 512, 4_096, 127, 1_000] + Array(repeating: 2_048, count: 15) {
            guard block.withUnsafeMutableBufferPointer({ resampler.process(from: ring.view, into: $0.baseAddress!, frames: size, step: 1) }) else { break }
            output += block.prefix(size * channels)
        }
        XCTAssertGreaterThan(output.count, 30_000 * channels)
        XCTAssertTrue(output.elementsEqual(input.prefix(output.count), by: { $0.bitPattern == $1.bitPattern }), "step 1.0 = 원본과 비트 일치")
        XCTAssertEqual(resampler.interpolatedFrames, 0)
    }

    /// 1kHz 사인을 여러 레이트 조합으로 변환했을 때 이상값과의 오차가 -60dB(1e-3) 아래인지.
    func testSincConversionTracksSineAccurately() {
        for (source, target) in [(44_100.0, 48_000.0), (48_000.0, 44_100.0), (96_000.0, 192_000.0), (192_000.0, 48_000.0)] {
            let step = source / target
            let frames = Int(source * 0.2)
            let sine = (0..<frames).map { Float(sin(2 * .pi * 1_000 * Double($0) / source)) }
            let (out, resampler) = resample(sine, channels: 1, step: step)
            var maxError: Float = 0
            let skip = Double(resampler.halfTaps + 2)
            for (k, value) in out.enumerated() {
                let x = Double(k) * step // 출력 k = 입력 위치 k·step(중심 프레임 기준, 지연 0)
                guard x >= skip else { continue }
                maxError = max(maxError, abs(value - Float(sin(2 * .pi * 1_000 * x / source))))
            }
            XCTAssertGreaterThan(out.count, Int(target * 0.15))
            XCTAssertLessThan(maxError, 1e-3, "\(source)→\(target) max error \(maxError)")
        }
    }

    /// 192k→48k에서 30kHz(출력 나이퀴스트 24kHz 위)는 접혀 들어오지 않고, 18kHz는 그대로 통과해야 합니다.
    func testDownsamplingBlocksAliasingAndKeepsPassband() {
        func peak(_ frequency: Double) -> Float {
            let source = 192_000.0
            let tone = (0..<Int(source * 0.1)).map { Float(sin(2 * .pi * frequency * Double($0) / source)) }
            let (out, resampler) = resample(tone, channels: 1, step: 4)
            return out.dropFirst(resampler.halfTaps).dropLast(resampler.halfTaps).map(abs).max() ?? 0
        }
        let aliased = peak(30_000)
        let passband = peak(18_000)
        print("[sinc] 192k→48k: 30kHz peak \(aliased) (\(20 * log10(Double(aliased))) dB), 18kHz peak \(passband)")
        XCTAssertLessThan(aliased, 1e-3, "30kHz가 18kHz로 접히지 않음(-60dB 아래)")
        XCTAssertEqual(passband, 1, accuracy: 0.02, "18kHz 통과대역 유지")
    }

    // MARK: PI 드리프트 추종

    /// PI 제어기만 떼어 300초 모델(128프레임 패킷 양자화 포함)로 +50/-80ppm 추종을 봅니다.
    func testPIControllerTracksClockDriftWithoutAudiblePitchChange() {
        for drift in [50e-6, -80e-6] {
            var controller = DriftController()
            let rate = 48_000.0, block = 512.0
            var fill = 900.0, owed = 0.0, consumed = 0.0
            var tail: [Double] = []
            var maxFillError = 0.0, maxAbs = 0.0
            let blocks = Int(300 * rate / block)
            for i in 0..<blocks {
                owed += block * (1 + drift)
                while owed >= 128 { fill += 128; owed -= 128 }
                consumed = block * (1 + controller.correction)
                fill -= consumed
                XCTAssertGreaterThan(fill, 0, "언더런 없음")
                controller.update(fillFrames: fill, sampleRate: rate, elapsed: block / rate)
                maxAbs = max(maxAbs, abs(controller.correction))
                if i > blocks - Int(120 * rate / block) {
                    tail.append(controller.correction)
                    maxFillError = max(maxFillError, abs(fill - (controller.setpointFrames ?? fill)) / rate)
                }
            }
            let mean = tail.reduce(0, +) / Double(tail.count)
            let deviation = tail.map { abs($0 - drift) }.max() ?? 0
            print("[drift] \(drift * 1e6)ppm → mean \(mean * 1e6)ppm, ±\(deviation * 1e6)ppm, fill ±\(maxFillError * 1000)ms")
            XCTAssertEqual(mean, drift, accuracy: 10e-6, "평균 보정 = 실제 드리프트")
            XCTAssertLessThan(deviation, 50e-6, "보정 흔들림 < 50ppm(0.09 cent)")
            XCTAssertLessThanOrEqual(maxAbs, 1e-4, "±0.01% 제한")
            XCTAssertLessThan(maxFillError, 0.005, "버퍼 채움이 기준점 ±5ms 안")
        }
    }

    /// 실제 렌더러(windowed-sinc 보간 포함)에서 +100ppm 드리프트: 언더런 없이 보정이 켜지고 범위를 지킵니다.
    func testRendererEngagesDriftCorrectionWithoutUnderruns() {
        let renderer = OutputRenderer(sourceFormat: .stereo48k, outputSampleRate: 48_000, preset: .lowLatency, expectedBlockFrames: 512)
        var output = [Float](repeating: 0, count: 512 * 2)
        var packet = [Float](repeating: 0, count: 128 * 2)
        var owed = Double(renderer.primeFrames + 128), phase = 0.0
        var maxCorrection = 0.0
        for _ in 0..<Int(30 * 48_000 / 512) {
            owed += 512 * (1 + 100e-6)
            while owed >= 128 {
                var f = 0
                while f < 128 { let v = Float(sin(phase)) * 0.5; packet[2 * f] = v; packet[2 * f + 1] = v; phase += 2 * .pi * 440 / 48_000; f += 1 }
                renderer.producer.write(&packet, frames: 128)
                owed -= 128
            }
            renderer.render(into: &output, frames: 512)
            maxCorrection = max(maxCorrection, abs(renderer.currentCorrection))
        }
        XCTAssertEqual(renderer.underrunCount, 0)
        XCTAssertGreaterThan(renderer.currentCorrection, 0, "생산자가 빠르면 양의 보정")
        XCTAssertLessThanOrEqual(maxCorrection, 1e-4)
        XCTAssertGreaterThan(renderer.statePointer.pointee.resampler.interpolatedFrames, 0, "보정 중에는 sinc 보간")
    }

    // MARK: 비트-트랜스페어런트 출력

    /// 같은 샘플레이트·같은 클록·볼륨 1.0: 시작 2ms 페이드 뒤 출력이 받은 샘플과 비트 단위로 같아야 합니다.
    func testOutputPathIsBitTransparentAtUnityVolume() {
        for rate in HiResSampleRate.supported {
            let renderer = OutputRenderer(sourceFormat: PCMFormat(sampleRate: rate, channels: 2), outputSampleRate: rate,
                                          preset: .lowLatency, expectedBlockFrames: 256)
            var generator = SplitMix64(seed: UInt64(rate) + 1)
            var sent: [Float] = []
            var rendered: [Float] = []
            var packet = [Float](repeating: 0, count: 256 * 2)
            var out = [Float](repeating: 0, count: 256 * 2)
            for _ in 0..<2_000 {
                for i in packet.indices { packet[i] = generator.nextAudioSample() }
                sent += packet
                renderer.producer.write(&packet, frames: 256)
                renderer.render(into: &out, frames: 256)
                rendered += out
            }
            guard let start = rendered.firstIndex(where: { $0 != 0 }) else { return XCTFail("no audio at \(rate)") }
            XCTAssertEqual(start % (256 * 2), 0, "프라이밍 무음은 블록 단위")
            let body = Array(rendered[start...])
            let fade = renderer.statePointer.pointee.fadeFrames
            for k in 0..<(fade * 2) {
                XCTAssertEqual(body[k], sent[k] * Float(0.5 * (1 - cos(Double.pi * Double(k / 2 + 1) / Double(fade)))), accuracy: 1e-6)
            }
            let steady = body.dropFirst(fade * 2)
            XCTAssertTrue(steady.elementsEqual(sent.dropFirst(fade * 2).prefix(steady.count), by: { $0.bitPattern == $1.bitPattern }),
                          "\(rate)Hz 정상 구간 비트 일치")
            XCTAssertEqual(renderer.underrunCount, 0)
            XCTAssertEqual(renderer.currentCorrection, 0, "드리프트가 없으면 보정도 없음")
            XCTAssertEqual(renderer.statePointer.pointee.resampler.interpolatedFrames, 0)
            let fadedBlocks = (fade + 255) / 256
            XCTAssertEqual(Int(renderer.passthroughFrames), body.count / 2 - fadedBlocks * 256,
                           "페이드인 블록을 뺀 모든 프레임이 보간·곱셈 없이 원본 복사")
        }
    }

    func testVolumeBelowUnityScalesExactlyAndLeavesPassthroughCounter() {
        let renderer = OutputRenderer(sourceFormat: .stereo48k, outputSampleRate: 48_000, preset: .lowLatency, expectedBlockFrames: 256)
        renderer.volume = 0.5
        var packet = [Float](repeating: 0.75, count: 256 * 2)
        var out = [Float](repeating: 0, count: 256 * 2)
        var rendered: [Float] = []
        for _ in 0..<50 {
            renderer.producer.write(&packet, frames: 256)
            renderer.render(into: &out, frames: 256)
            rendered += out
        }
        XCTAssertEqual(rendered.last, 0.375)
        XCTAssertEqual(renderer.passthroughFrames, 0)
    }

    // MARK: 언더런·볼륨·크로스페이드

    private func renderLeft(_ renderer: OutputRenderer, blocks: Int, feed: Float?, into left: inout [Float]) {
        var dc = [Float](repeating: feed ?? 0, count: 64 * 2)
        var out = [Float](repeating: 0, count: 64 * 2)
        for _ in 0..<blocks {
            if feed != nil { renderer.producer.write(&dc, frames: 64) }
            renderer.render(into: &out, frames: 64)
            left += stride(from: 0, to: out.count, by: 2).map { out[$0] }
        }
    }

    /// 스트림이 끊기면 마지막 샘플에서 2ms 동안 코사인으로 0까지, 다시 오면 0에서 2ms 동안 올라가야 합니다(계단 없음).
    func testUnderrunUsesTwoMillisecondCosineFadeOutAndFadeIn() {
        let renderer = OutputRenderer(sourceFormat: .stereo48k, outputSampleRate: 48_000, preset: .lowLatency, expectedBlockFrames: 64)
        XCTAssertEqual(renderer.statePointer.pointee.fadeFrames, 96, "48kHz에서 2ms = 96프레임")
        var left: [Float] = []
        renderLeft(renderer, blocks: 40, feed: 0.8, into: &left)
        XCTAssertEqual(left.last, 0.8)
        renderLeft(renderer, blocks: 20, feed: nil, into: &left)
        XCTAssertEqual(renderer.underrunCount, 1)
        XCTAssertEqual(left.last, 0)
        renderLeft(renderer, blocks: 40, feed: 0.8, into: &left)
        XCTAssertEqual(left.last, 0.8)
        let maxJump = zip(left.dropFirst(), left).map { abs($0 - $1) }.max() ?? 0
        // 0.8을 96프레임 코사인으로 내리면 최대 기울기 = 0.8·π/(2·96) ≈ 0.0131.
        XCTAssertLessThan(maxJump, 0.0135, "팝/클릭 없는 부드러운 전환")
        XCTAssertGreaterThan(maxJump, 0.01, "실제로 페이드가 일어남")
    }

    /// 볼륨 0(음소거)이면 언더런 꼬리를 포함해 출력이 끝까지 정확히 0이어야 합니다(리뷰 재현: 0.79978585가 나오던 경우).
    func testMutedOutputStaysSilentThroughUnderrun() {
        let renderer = OutputRenderer(sourceFormat: .stereo48k, outputSampleRate: 48_000, preset: .lowLatency, expectedBlockFrames: 64)
        var left: [Float] = []
        renderLeft(renderer, blocks: 40, feed: 0.8, into: &left)
        renderer.volume = 0
        renderLeft(renderer, blocks: 1, feed: 0.8, into: &left)
        renderLeft(renderer, blocks: 20, feed: nil, into: &left) // 언더런
        renderLeft(renderer, blocks: 40, feed: 0.8, into: &left)
        XCTAssertGreaterThanOrEqual(renderer.underrunCount, 1)
        XCTAssertEqual(left.suffix(61 * 64).map(abs).max(), 0, "음소거 뒤 출력 전부 0")
    }

    /// 언더런이 나는 바로 그 블록에서 볼륨을 바꿔도 꼬리는 직전 실제 출력값에서 이어져야 합니다(새 볼륨을 곱해 튀지 않음).
    func testUnderrunTailContinuesFromActualOutputAfterVolumeChange() {
        func makeFedRenderer() -> OutputRenderer {
            let renderer = OutputRenderer(sourceFormat: .stereo48k, outputSampleRate: 48_000, preset: .lowLatency, expectedBlockFrames: 64)
            var left: [Float] = []
            renderLeft(renderer, blocks: 40, feed: 0.8, into: &left)
            return renderer
        }
        // 같은 입력의 렌더러로 언더런이 나는 블록 번호를 먼저 찾습니다.
        let probe = makeFedRenderer()
        var scratch: [Float] = []
        var underrunBlock = 0
        while probe.underrunCount == 0 { renderLeft(probe, blocks: 1, feed: nil, into: &scratch); underrunBlock += 1 }
        let renderer = makeFedRenderer()
        var left: [Float] = []
        renderLeft(renderer, blocks: underrunBlock - 1, feed: nil, into: &left)
        let lastOutput = left.last!
        renderer.volume = 0.25 // 언더런 블록 직전에 볼륨 변경
        renderLeft(renderer, blocks: 1, feed: nil, into: &left)
        XCTAssertEqual(renderer.underrunCount, 1)
        let firstTail = left[left.count - 64]
        XCTAssertEqual(lastOutput, 0.8)
        XCTAssertLessThan(abs(firstTail - lastOutput), 0.01, "꼬리 첫 샘플 \(firstTail)이 직전 출력 \(lastOutput)에서 이어짐")
        renderLeft(renderer, blocks: 1, feed: nil, into: &left) // 2ms(96프레임) 꼬리는 다음 블록에서 끝남
        XCTAssertEqual(left.last, 0, "꼬리 끝은 0")
    }

    /// 192kHz·10ms(1920프레임) 출력 블록, 512프레임 묶음으로 들쭉날쭉 오는 생산자: 프라이밍 여유로 언더런 0.
    func testLargeBlockAt192kHasEnoughPrimingMargin() {
        let rate = 192_000.0
        let renderer = OutputRenderer(sourceFormat: PCMFormat(sampleRate: rate, channels: 2), outputSampleRate: rate,
                                      preset: .hifiStable, expectedBlockFrames: 1_920)
        var burst = [Float](repeating: 0.1, count: 512 * 2)
        var out = [Float](repeating: 0, count: 1_920 * 2)
        var generator = SplitMix64(seed: 3)
        var produced = 0.0, owedFrames = Double(renderer.primeFrames)
        for _ in 0..<Int(30 * rate / 1_920) {
            owedFrames += 1_920
            // 지터: 다섯 번 중 한 번은 묶음 두 개(1024프레임, 5.3ms)가 다음 블록으로 늦게 옵니다.
            var budget = generator.next() % 5 == 0 ? owedFrames - 1_024 : owedFrames
            while budget >= 512 { renderer.producer.write(&burst, frames: 512); budget -= 512; owedFrames -= 512; produced += 512 }
            renderer.render(into: &out, frames: 1_920)
        }
        XCTAssertGreaterThan(produced, rate * 25)
        XCTAssertEqual(renderer.underrunCount, 0, "192kHz 대형 블록 언더런")
    }

    // MARK: AudioBufferList 경계

    /// mData가 없는 버퍼가 끼어도 채널 위치는 전진하고, 짧은 버퍼는 자기 길이까지만 씁니다(넘침 없음).
    func testRenderToBufferListHandlesMissingAndShortBuffers() {
        let renderer = OutputRenderer(sourceFormat: .stereo48k, outputSampleRate: 48_000, preset: .lowLatency, expectedBlockFrames: 64)
        var frames = [Float](repeating: 0, count: 64 * 2)
        for f in 0..<64 { frames[2 * f] = 0.25; frames[2 * f + 1] = -0.5 }
        for _ in 0..<20 { renderer.producer.write(&frames, frames: 64) }
        var warm = [Float](repeating: 0, count: 64 * 2)
        for _ in 0..<4 { renderer.render(into: &warm, frames: 64) } // 프라이밍·페이드인 지나기
        let right = UnsafeMutablePointer<Float>.allocate(capacity: 64 + 8)
        let third = UnsafeMutablePointer<Float>.allocate(capacity: 32 + 8)
        right.initialize(repeating: 9, count: 64 + 8)
        third.initialize(repeating: 9, count: 32 + 8)
        let list = AudioBufferList.allocate(maximumBuffers: 3)
        defer { right.deallocate(); third.deallocate(); free(list.unsafeMutablePointer) }
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(64 * 4), mData: nil) // 비활성 채널 0
        list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(64 * 4), mData: right)
        list[2] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(32 * 4), mData: third) // 짧은 버퍼
        renderer.statePointer.pointee.render(bufferList: list)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: right, count: 64)), [Float](repeating: -0.5, count: 64), "채널 1 = 오른쪽")
        XCTAssertEqual(Array(UnsafeBufferPointer(start: third, count: 32)), [Float](repeating: 0, count: 32), "남는 채널은 0")
        XCTAssertEqual(Array(UnsafeBufferPointer(start: right + 64, count: 8)), [Float](repeating: 9, count: 8), "버퍼 밖은 그대로")
        XCTAssertEqual(Array(UnsafeBufferPointer(start: third + 32, count: 8)), [Float](repeating: 9, count: 8), "짧은 버퍼 밖은 그대로")
    }

    // MARK: 16 kHz / 비-Hi-Res 마이크 자동 변환

    func testVirtualMicRatePreservesHiResAndMapsLegacyMicRates() {
        for rate in HiResSampleRate.supported {
            XCTAssertEqual(HiResSampleRate.virtualMicRate(for: rate), rate)
        }
        XCTAssertEqual(HiResSampleRate.virtualMicRate(for: 16_000), 48_000)
        XCTAssertEqual(HiResSampleRate.virtualMicRate(for: 24_000), 48_000)
        XCTAssertEqual(HiResSampleRate.virtualMicRate(for: 32_000), 48_000)
        XCTAssertEqual(HiResSampleRate.virtualMicRate(for: 8_000), 48_000)
        XCTAssertEqual(HiResSampleRate.virtualMicRate(for: 11_025), 44_100)
        XCTAssertEqual(HiResSampleRate.virtualMicRate(for: 22_050), 44_100)
        XCTAssertEqual(HiResSampleRate.virtualMicRate(for: 384_000), 192_000)
    }

    func testStreamingResamplerConverts16kHzStereoSineTo48kHz() {
        let inRate = 16_000.0
        let outRate = 48_000.0
        let channels = 2
        let inFrames = 3_200 // 0.2s @ 16 kHz
        var input = [Float](repeating: 0, count: inFrames * channels)
        for f in 0..<inFrames {
            let s = Float(sin(2.0 * .pi * 1_000.0 * Double(f) / inRate))
            input[2 * f] = s
            input[2 * f + 1] = -s
        }

        let converter = StreamingResampler(inputSampleRate: inRate, outputSampleRate: outRate, channels: channels)
        var output: [Float] = []
        let chunk = 160
        var offset = 0
        while offset < inFrames {
            let count = min(chunk, inFrames - offset)
            input.withUnsafeBufferPointer { buf in
                _ = converter.push(buf.baseAddress! + offset * channels, frames: count) { converted, outCount in
                    output.append(contentsOf: UnsafeBufferPointer(start: converted, count: outCount * channels))
                    return outCount
                }
            }
            offset += count
        }

        let outFrames = output.count / channels
        // 3x ratio minus filter warm-up tail
        XCTAssertGreaterThan(outFrames, Int(Double(inFrames) * 2.8))
        XCTAssertLessThanOrEqual(outFrames, inFrames * 3)
        XCTAssertTrue(output.allSatisfy { $0.isFinite })

        let step = inRate / outRate
        var maxError: Float = 0
        let skip = 128
        for f in skip..<outFrames {
            let expectedL = Float(sin(2.0 * .pi * 1_000.0 * Double(f) * step / inRate))
            let actualL = output[2 * f]
            let actualR = output[2 * f + 1]
            maxError = max(maxError, abs(actualL - expectedL))
            maxError = max(maxError, abs(actualR + expectedL))
        }
        XCTAssertLessThan(maxError, 5e-3, "16kHz→48kHz 1kHz sine max error \(maxError)")
    }
}
