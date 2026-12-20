import CoreAudio
import Foundation

/// Stereo L/R linear peak amplitude snapshot with dBFS conversion helpers.
public struct StereoPeakLevels: Sendable, Equatable {
    public var left: Float
    public var right: Float
    public static let zero = StereoPeakLevels(left: 0, right: 0)

    public init(left: Float, right: Float) {
        self.left = left
        self.right = right
    }

    public static func linearToDBFS(_ amplitude: Float, floor: Float = -60) -> Float {
        guard amplitude.isFinite, amplitude > 0 else { return floor }
        let db = 20 * log10f(amplitude)
        guard db.isFinite else { return floor }
        return min(0, max(floor, db))
    }

    public var leftDBFS: Float { Self.linearToDBFS(left) }
    public var rightDBFS: Float { Self.linearToDBFS(right) }
}

/// 출력 IOProc 안에서 도는 렌더 상태. 포인터·숫자만 담은 POD라 ARC·락·할당이 없습니다.
/// 반복은 모두 while입니다(-Onone 빌드의 for-in Range 반복자는 반복마다 힙 할당을 함).
///
/// 처리 순서(출력 경로에는 AI/EQ/AGC/리미터가 없습니다):
/// 1. 링에서 입력을 꺼내 windowed-sinc ASRC(step = 소스/출력 레이트 × (1 + PI 보정))
/// 2. 시작·언더런 뒤 재개 때 2ms 코사인 페이드인, 언더런 순간에는 마지막 샘플에서 2ms 코사인 페이드아웃
/// 3. 블록 시작에 한 번 읽은 볼륨을 적용. 1.0이면 곱셈 자체를 하지 않음(샘플을 건드리지 않음).
///    언더런 꼬리는 볼륨이 이미 곱해진 실제 마지막 출력에서 내려가고, 볼륨 0이면 즉시 0
public struct OutputRenderState {
    public enum Phase: UInt8 {
        case priming
        case running
    }

    public let ring: SPSCRingView
    public internal(set) var resampler: WindowedSincResampler
    public internal(set) var controller: DriftController
    public let channels: Int
    public let sourceSampleRate: Double
    public let outputSampleRate: Double
    public let nominalStep: Double
    public let primeFrames: Int
    public let fadeFrames: Int
    public let maxBlockFrames: Int
    public internal(set) var phase: Phase = .priming
    private var fadeInPosition: Int
    private var fadeOutPosition: Int
    private let fadeTable: UnsafeMutablePointer<Float>
    /// 볼륨까지 적용된 실제 마지막 출력 프레임. 언더런 페이드아웃은 이 값에서 시작합니다.
    private let lastFrame: UnsafeMutablePointer<Float>
    private let scratch: UnsafeMutablePointer<Float>
    let volume: AtomicU32Slot
    let underruns: AtomicU64Slot
    let renderedFrames: AtomicU64Slot
    let correctionBits: AtomicU64Slot
    let passthroughFrames: AtomicU64Slot
    /// 스트림 경계(긴 공백·송신 재시작·링 오버런) 신호: 생산자가 경계 위치를 쓰고 세대를 올립니다.
    let reprimeGeneration: AtomicU32Slot
    let reprimeBoundary: AtomicU64Slot
    let peakLeft: AtomicU32Slot
    let peakRight: AtomicU32Slot
    private var seenReprime: UInt32 = 0

    init(ring: SPSCRingView, resampler: WindowedSincResampler, controller: DriftController, sourceSampleRate: Double,
         outputSampleRate: Double, primeFrames: Int, fadeFrames: Int, maxBlockFrames: Int,
         fadeTable: UnsafeMutablePointer<Float>, lastFrame: UnsafeMutablePointer<Float>, scratch: UnsafeMutablePointer<Float>,
         counters: AtomicSlotBlock) {
        self.ring = ring
        self.resampler = resampler
        self.controller = controller
        channels = ring.channels
        self.sourceSampleRate = sourceSampleRate
        self.outputSampleRate = outputSampleRate
        nominalStep = sourceSampleRate / outputSampleRate
        self.primeFrames = primeFrames
        self.fadeFrames = fadeFrames
        self.maxBlockFrames = maxBlockFrames
        self.fadeTable = fadeTable
        self.lastFrame = lastFrame
        self.scratch = scratch
        fadeInPosition = fadeFrames
        fadeOutPosition = fadeFrames
        volume = counters.u32(0)
        underruns = counters.u64(1)
        renderedFrames = counters.u64(2)
        correctionBits = counters.u64(3)
        passthroughFrames = counters.u64(4)
        reprimeGeneration = counters.u32(5)
        reprimeBoundary = counters.u64(6)
        peakLeft = counters.u32(7)
        peakRight = counters.u32(8)
        seenReprime = reprimeGeneration.load()
    }

    /// Interleaved `channels`채널 출력. 실시간 안전.
    public mutating func render(into output: UnsafeMutablePointer<Float>, frames: Int) {
        var done = 0
        while done < frames {
            let n = min(maxBlockFrames, frames - done)
            renderBlock(into: output + done * channels, frames: n)
            done += n
        }
        renderedFrames.add(UInt64(frames))
        correctionBits.store(controller.correction.bitPattern)
    }

    /// HAL IOProc의 출력 AudioBufferList에 씁니다. 채널이 같은 interleaved 버퍼 1개면 바로 쓰고(복사 없음),
    /// 아니면 스크래치에 렌더한 뒤 채널별로 흩뿌립니다. 버퍼마다 자기 길이·채널 수만큼만 쓰고,
    /// mData가 없는 버퍼는 건너뛰되 채널 위치는 그만큼 전진합니다. 남는 채널은 0입니다.
    public mutating func render(bufferList: UnsafeMutableAudioBufferListPointer) {
        var frames = 0
        var b = 0
        while b < bufferList.count {
            let buffer = bufferList[b]
            b += 1
            if buffer.mNumberChannels > 0 { // IOProc 프레임 수: 비활성(nil) 버퍼도 크기는 알려 줌
                frames = max(frames, Int(buffer.mDataByteSize) / (Int(buffer.mNumberChannels) * MemoryLayout<Float>.size))
            }
        }
        guard frames > 0 else { return }
        if bufferList.count == 1, Int(bufferList[0].mNumberChannels) == channels, let data = bufferList[0].mData {
            render(into: data.assumingMemoryBound(to: Float.self), frames: frames)
            return
        }
        var done = 0
        while done < frames {
            let n = min(maxBlockFrames, frames - done)
            render(into: scratch, frames: n)
            var globalChannel = 0
            b = 0
            while b < bufferList.count {
                let buffer = bufferList[b]
                b += 1
                let stride = Int(buffer.mNumberChannels)
                defer { globalChannel += stride }
                guard stride > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let capacity = Int(buffer.mDataByteSize) / (stride * MemoryLayout<Float>.size)
                let count = min(n, capacity - done)
                guard count > 0 else { continue }
                var c = 0
                while c < stride {
                    let source = globalChannel + c
                    var f = 0
                    while f < count {
                        data[(done + f) * stride + c] = source < channels ? scratch[f * channels + source] : 0
                        f += 1
                    }
                    c += 1
                }
            }
            done += n
        }
    }

    private mutating func renderBlock(into output: UnsafeMutablePointer<Float>, frames n: Int) {
        let gain = volume.loadFloat() // 블록당 한 번만 읽어 모든 분기에 같은 값을 씁니다.
        let reprime = reprimeGeneration.load()
        if reprime != seenReprime {
            // 스트림 경계: 경계 앞의 옛 오디오는 버리고(읽기 인덱스는 앞으로만), 마지막 출력에서 2ms 페이드아웃한 뒤
            // 새 구간을 목표 지연만큼 다시 채워(프라이밍) 페이드인합니다.
            seenReprime = reprime
            let boundary = reprimeBoundary.load()
            if Int64(bitPattern: boundary &- ring.readIndex.load()) > 0 { ring.readIndex.store(boundary) }
            resampler.reset()
            if phase == .running {
                phase = .priming
                fadeOutPosition = 0
            }
        }
        switch phase {
        case .priming:
            writeFadeOutTail(into: output, frames: n, gain: gain)
            // 2ms 페이드아웃 꼬리가 끝난 뒤에만 다시 시작합니다. 새 데이터가 이미 충분해도 꼬리 도중 페이드인으로
            // 넘어가면 꼬리 값(예: 0.6)에서 0 근처로 계단이 생깁니다.
            if fadeOutPosition >= fadeFrames && ring.availableToRead >= primeFrames {
                phase = .running
                fadeInPosition = 0
                resampler.reset()
                controller.restart()
            }
        case .running:
            let step = nominalStep * (1 + controller.correction)
            let exactBefore = resampler.exactFrames
            if resampler.process(from: ring, into: output, frames: n, step: step) {
                var touched = false
                if fadeInPosition < fadeFrames {
                    touched = true
                    var f = 0
                    while f < n && fadeInPosition < fadeFrames {
                        let fade = fadeTable[fadeInPosition]
                        var c = 0
                        while c < channels { output[f * channels + c] *= fade; c += 1 }
                        fadeInPosition += 1
                        f += 1
                    }
                }
                if gain != 1 { // 1.0이면 곱셈 자체를 건너뜁니다.
                    var i = 0
                    while i < n * channels { output[i] *= gain; i += 1 }
                }
                lastFrame.update(from: output + (n - 1) * channels, count: channels)
                let buffered = Double(ring.availableToRead + resampler.bufferedFrames) - resampler.position
                controller.update(fillFrames: buffered, sampleRate: sourceSampleRate, elapsed: Double(n) / outputSampleRate)
                if !touched && gain == 1 && resampler.exactFrames &- exactBefore == UInt64(n) {
                    passthroughFrames.add(UInt64(n))
                }
            } else {
                // 언더런: 직전 실제 출력값에서 2ms 코사인 페이드아웃 후 무음, 다시 채워지면 페이드인.
                phase = .priming
                fadeOutPosition = 0
                underruns.add(1)
                writeFadeOutTail(into: output, frames: n, gain: gain)
            }
        }
        updatePeakLevels(from: output, frames: n)
    }

    private func updatePeakLevels(from output: UnsafeMutablePointer<Float>, frames n: Int) {
        guard n > 0, channels > 0 else { return }
        var maxL: Float = 0
        var maxR: Float = 0
        let ch = channels
        var f = 0
        if ch == 1 {
            while f < n {
                let s = output[f]
                if s.isFinite {
                    let a = s < 0 ? -s : s
                    if a > maxL { maxL = a }
                }
                f += 1
            }
            maxR = maxL
        } else {
            while f < n {
                let base = f * ch
                let sL = output[base]
                if sL.isFinite {
                    let aL = sL < 0 ? -sL : sL
                    if aL > maxL { maxL = aL }
                }
                let sR = output[base + 1]
                if sR.isFinite {
                    let aR = sR < 0 ? -sR : sR
                    if aR > maxR { maxR = aR }
                }
                f += 1
            }
        }
        let prevL = peakLeft.loadFloat()
        if maxL > prevL { peakLeft.storeFloat(maxL) }
        let prevR = peakRight.loadFloat()
        if maxR > prevR { peakRight.storeFloat(maxR) }
    }

    /// 언더런 꼬리: `lastFrame`은 이미 볼륨이 곱해진 실제 마지막 출력이라 볼륨이 바뀌어도 그 값에서 이어 내려갑니다.
    /// 지금 볼륨이 0이면(음소거) 꼬리 없이 바로 0입니다.
    private mutating func writeFadeOutTail(into output: UnsafeMutablePointer<Float>, frames n: Int, gain: Float) {
        if gain == 0 { fadeOutPosition = fadeFrames }
        var f = 0
        while f < n && fadeOutPosition < fadeFrames {
            let fade = 1 - fadeTable[fadeOutPosition]
            var c = 0
            while c < channels { output[f * channels + c] = lastFrame[c] * fade; c += 1 }
            fadeOutPosition += 1
            f += 1
        }
        if f < n { (output + f * channels).update(repeating: 0, count: (n - f) * channels) }
        if fadeOutPosition >= fadeFrames { lastFrame.update(repeating: 0, count: channels) }
    }
}

/// 수신 링 + ASRC + 페이드 + 볼륨 렌더러. 모든 버퍼를 생성 시 한 번 할당하고, IOProc에는 `statePointer`만 넘깁니다.
public final class OutputRenderer: @unchecked Sendable {
    public let sourceFormat: PCMFormat
    public let outputSampleRate: Double
    public let preset: BufferPreset
    public let statePointer: UnsafeMutablePointer<OutputRenderState>
    public let kernel: SincKernel
    private let ring: SPSCRingBuffer
    private let work: UnsafeMutablePointer<Float>
    private let fadeTable: UnsafeMutablePointer<Float>
    private let lastFrame: UnsafeMutablePointer<Float>
    private let scratch: UnsafeMutablePointer<Float>
    private let counters = AtomicSlotBlock(count: 9)

    /// - Parameters:
    ///   - expectedBlockFrames: 출력 장치 IO 버퍼 크기. 시작 기준(prime) = 목표 지연 + 이 블록 한 개 + 보간 앞보기.
    ///     블록 하나를 꺼낸 뒤에도 목표 지연만큼 여유가 남아 192kHz 대형 블록에서도 언더런이 나지 않습니다.
    /// 두 레이트는 `PCMPacket.sampleRateRange` 안이어야 합니다(엔진이 재생 시작 전에 검증).
    public init(sourceFormat: PCMFormat, outputSampleRate: Double, preset: BufferPreset,
                expectedBlockFrames: Int = 512, maxBlockFrames: Int = 4_096,
                tuning: DriftController.Tuning = DriftController.Tuning()) {
        precondition(PCMPacket.sampleRateRange.contains(sourceFormat.sampleRate) && PCMPacket.sampleRateRange.contains(outputSampleRate))
        self.sourceFormat = sourceFormat
        self.outputSampleRate = outputSampleRate
        self.preset = preset
        let channels = sourceFormat.channels
        let ratio = sourceFormat.sampleRate / outputSampleRate
        kernel = SincKernel(cutoff: SincKernel.cutoff(forStep: ratio))
        let lookahead = 2 * kernel.halfTaps
        let prime = preset.targetFrames(sampleRate: sourceFormat.sampleRate)
            + Int((Double(expectedBlockFrames) * ratio).rounded(.up)) + lookahead
        ring = SPSCRingBuffer(capacityFrames: max(16_384, prime * 8), channels: channels)
        // 레이트 비가 아주 작아도(예: 8kHz → 768kHz) 리샘플러 최소 요구치(4·halfTaps)를 밑돌지 않게 합니다.
        let workFrames = max(Int(Double(maxBlockFrames) * ratio * (1 + 1e-3)) + lookahead + 16, 4 * kernel.halfTaps + 16)
        work = .allocate(capacity: workFrames * channels)
        work.initialize(repeating: 0, count: workFrames * channels)
        let fadeFrames = max(1, Int((0.002 * outputSampleRate).rounded()))
        fadeTable = .allocate(capacity: fadeFrames)
        for k in 0..<fadeFrames {
            fadeTable[k] = Float(0.5 * (1 - cos(Double.pi * Double(k + 1) / Double(fadeFrames))))
        }
        lastFrame = .allocate(capacity: channels)
        lastFrame.initialize(repeating: 0, count: channels)
        scratch = .allocate(capacity: maxBlockFrames * channels)
        scratch.initialize(repeating: 0, count: maxBlockFrames * channels)
        var tuning = tuning
        tuning.deadbandSeconds = max(tuning.deadbandSeconds, preset.targetLatencySeconds * 0.25)
        counters.u32(0).storeFloat(1)
        statePointer = .allocate(capacity: 1)
        statePointer.initialize(to: OutputRenderState(
            ring: ring.view,
            resampler: WindowedSincResampler(work: work, capacityFrames: workFrames, channels: channels, kernel: kernel),
            controller: DriftController(tuning: tuning),
            sourceSampleRate: sourceFormat.sampleRate, outputSampleRate: outputSampleRate,
            primeFrames: prime, fadeFrames: fadeFrames, maxBlockFrames: maxBlockFrames,
            fadeTable: fadeTable, lastFrame: lastFrame, scratch: scratch, counters: counters))
    }

    deinit {
        statePointer.deinitialize(count: 1)
        statePointer.deallocate()
        work.deallocate()
        fadeTable.deallocate()
        lastFrame.deallocate()
        scratch.deallocate()
    }

    /// 네트워크 수신 스레드가 쓰는 생산자 뷰.
    public var producer: SPSCRingView { ring.view }

    /// 0...1. 1.0이면 출력 경로에서 곱셈을 하지 않습니다.
    public var volume: Float {
        get { counters.u32(0).loadFloat() }
        set { counters.u32(0).storeFloat(min(1, max(0, newValue))) }
    }

    public var underrunCount: UInt64 { counters.u64(1).load() }
    public var renderedFrames: UInt64 { counters.u64(2).load() }
    /// 현재 드리프트 보정(상대값, 예: 5e-5 = 50ppm).
    public var currentCorrection: Double { Double(bitPattern: counters.u64(3).load()) }
    /// 보간·페이드·볼륨 없이 원본 샘플 그대로 나간 프레임 수.
    public var passthroughFrames: UInt64 { counters.u64(4).load() }
    public var primeFrames: Int { statePointer.pointee.primeFrames }
    /// 지금까지 받은 스트림 경계 신호 수.
    public var reprimeCount: UInt32 { counters.u32(5).load() }

    /// 마지막 호출 이후 누적된 좌/우 출력 피크 진폭을 읽고 0으로 초기화합니다.
    public func consumePeakLevels() -> StereoPeakLevels {
        let left = counters.u32(7).loadFloat()
        counters.u32(7).storeFloat(0)
        let right = counters.u32(8).loadFloat()
        counters.u32(8).storeFloat(0)
        return StereoPeakLevels(left: left, right: right)
    }

    /// 생산자(수신 스레드): 지금 쓴 위치를 스트림 경계로 알립니다. 렌더러는 다음 블록에서 경계까지 버리고 다시 프라이밍합니다.
    public func markDiscontinuity() {
        counters.u64(6).store(ring.view.writeIndex.load())
        counters.u32(5).add(1) // release: 경계 위치가 먼저 보임
    }

    /// 테스트·오프라인 렌더용(실제 재생은 `AudioOutputPlayer`의 IOProc가 같은 상태를 씁니다).
    public func render(into output: UnsafeMutablePointer<Float>, frames: Int) {
        statePointer.pointee.render(into: output, frames: frames)
    }
}
