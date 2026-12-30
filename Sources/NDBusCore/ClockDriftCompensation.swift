import Foundation

/// Kaiser windowed-sinc 보간 커널 표(생성 시 한 번, 실시간 아님).
///
/// h(x) = fc · sinc(fc·x) · kaiser(x / T, β), |x| < T = ⌈Z / fc⌉ 입력 프레임.
/// - 같은 레이트·업샘플링(step ≤ 1): fc = 1(입력 나이퀴스트). 위상이 정수면 h = δ라 원본 복사와 같습니다.
/// - 다운샘플링(step > 1): fc = 0.918 / step. 저지대역이 출력 나이퀴스트에서 시작해
///   예: 192k→48k에서 통과대역 약 20kHz, 24kHz 위는 약 -90dB로 막혀 에일리어싱이 생기지 않습니다.
public final class SincKernel: @unchecked Sendable {
    public static let defaultZeroCrossings = 32
    public static let defaultBeta = 9.0
    public static let defaultPhases = 512

    public let cutoff: Double
    public let halfTaps: Int
    public let phases: Int
    public let table: UnsafeMutablePointer<Float>

    public static func cutoff(forStep step: Double) -> Double { step > 1 ? 0.918 / step : 1 }

    public init(cutoff: Double, zeroCrossings: Int = SincKernel.defaultZeroCrossings,
                beta: Double = SincKernel.defaultBeta, phases: Int = SincKernel.defaultPhases) {
        precondition(cutoff > 0 && cutoff <= 1)
        self.cutoff = cutoff
        halfTaps = Int((Double(zeroCrossings) / cutoff).rounded(.up))
        self.phases = phases
        let count = halfTaps * phases + 2
        table = .allocate(capacity: count)
        let t = Double(halfTaps)
        let i0Beta = Self.besselI0(beta)
        var k = 0
        while k < count {
            let x = Double(k) / Double(phases)
            if x >= t {
                table[k] = 0
            } else {
                let r = x / t
                let window = Self.besselI0(beta * (1 - r * r).squareRoot()) / i0Beta
                let arg = Double.pi * cutoff * x
                let sinc = x == 0 ? 1 : sin(arg) / arg
                table[k] = Float(cutoff * sinc * window)
            }
            k += 1
        }
    }

    deinit { table.deallocate() }

    static func besselI0(_ x: Double) -> Double {
        var sum = 1.0, term = 1.0, k = 1.0
        while term > 1e-12 * sum {
            term *= (x / (2 * k)) * (x / (2 * k))
            sum += term
            k += 1
        }
        return sum
    }
}

/// Windowed-sinc 스트리밍 리샘플러. 실시간 콜백용 POD 구조체입니다(커널 표·작업 버퍼는 소유자가 미리 할당).
///
/// - `work`에 입력 프레임을 이어 붙이고, `position`은 중심 프레임 `work[T-1]` 기준 소수 위치입니다.
///   출력 = Σ_{k=-(T-1)}^{T} h(k - t) · work[i + T - 1 + k], i = ⌊position⌋, t = position - i.
/// - cutoff가 1이고 위상이 정확히 정수(t == 0)인 프레임은 원본 샘플을 그대로 복사합니다.
///   그래서 같은 레이트·보정 0이면 출력이 입력과 비트 단위로 같습니다(비트-트랜스페어런트).
/// - 반복은 while만 씁니다: 디버그(-Onone) 빌드에서 `for i in 0..<n`은 반복마다 힙을 할당합니다.
public struct WindowedSincResampler {
    public let channels: Int
    public let workCapacityFrames: Int
    public let halfTaps: Int
    private let phases: Double
    private let table: UnsafeMutablePointer<Float>
    private let unityCutoff: Bool
    private let work: UnsafeMutablePointer<Float>
    public private(set) var bufferedFrames = 0
    public private(set) var position: Double = 0
    /// 보간 없이 원본을 복사한 출력 프레임 수(비트 일치 경로 증거).
    public private(set) var exactFrames: UInt64 = 0
    public private(set) var interpolatedFrames: UInt64 = 0

    public init(work: UnsafeMutablePointer<Float>, capacityFrames: Int, channels: Int, kernel: SincKernel) {
        precondition(capacityFrames >= 4 * kernel.halfTaps)
        self.work = work
        workCapacityFrames = capacityFrames
        self.channels = channels
        halfTaps = kernel.halfTaps
        phases = Double(kernel.phases)
        table = kernel.table
        unityCutoff = kernel.cutoff == 1
        reset()
    }

    /// 상태를 비웁니다. 첫 출력이 첫 입력 프레임과 정확히 같도록 중심 앞에 무음 T-1 프레임을 둡니다.
    public mutating func reset() {
        work.update(repeating: 0, count: (halfTaps - 1) * channels)
        bufferedFrames = halfTaps - 1
        position = 0
    }

    /// `frames`개를 만들려면 링에서 더 꺼내야 할 입력 프레임 수.
    @inline(__always)
    public func inputFramesNeeded(outputFrames frames: Int, step: Double) -> Int {
        let last = position + Double(frames - 1) * step
        let end = position + Double(frames) * step
        let needed = max(Int(last) + 2 * halfTaps, Int(end) + 2 * halfTaps - 1)
        return max(0, needed - bufferedFrames)
    }

    /// 링에서 필요한 만큼 꺼내 `frames`개를 출력합니다. 입력이 모자라면 아무것도 바꾸지 않고 false(언더런).
    public mutating func process(from ring: SPSCRingView, into output: UnsafeMutablePointer<Float>,
                                 frames: Int, step: Double) -> Bool {
        guard frames > 0 else { return true }
        let pull = inputFramesNeeded(outputFrames: frames, step: step)
        guard bufferedFrames + pull <= workCapacityFrames, ring.availableToRead >= pull else { return false }
        if pull > 0 { ring.read(into: work + bufferedFrames * channels, frames: pull) }
        bufferedFrames += pull

        let ch = channels
        let taps = halfTaps
        var j = 0
        while j < frames {
            let p = position + Double(j) * step
            let i = Int(p)
            let t = p - Double(i)
            let center = work + (i + taps - 1) * ch
            let out = output + j * ch
            if t == 0 && unityCutoff {
                out.update(from: center, count: ch)
                exactFrames &+= 1
            } else {
                var c = 0
                while c < ch { out[c] = 0; c += 1 }
                var k = 1 - taps
                while k <= taps {
                    let index = abs(Double(k) - t) * phases
                    let lower = Int(index)
                    let fraction = Float(index - Double(lower))
                    let weight = table[lower] + fraction * (table[lower + 1] - table[lower])
                    let source = center + k * ch
                    c = 0
                    while c < ch { out[c] += weight * source[c]; c += 1 }
                    k += 1
                }
                interpolatedFrames &+= 1
            }
            j += 1
        }
        let end = position + Double(frames) * step
        let consumed = Int(end)
        let keep = bufferedFrames - consumed
        work.update(from: work + consumed * ch, count: keep * ch) // memmove: 겹쳐도 안전
        bufferedFrames = keep
        position = end - Double(consumed)
        return true
    }
}

/// 초완만 PI 클록 드리프트 제어기. 수신 버퍼 채움 정도로 소스/싱크 클록 차이를 추정해 재생 속도를 ±0.01% 안에서 맞춥니다.
///
/// - 시작 후 `settleSeconds` 동안 평균 채움을 기준점으로 잡습니다.
/// - 오차가 데드밴드 안에 있는 동안은 보정 0(= step 그대로, 비트 일치 유지). 한 번 벗어나면 PI가 계속 추종합니다.
/// - 기본 이득: 자연 주파수 0.02 rad/s, 감쇠 0.5, 오차 평활 2초. 생산자가 128프레임 패킷 단위로 쓰기 때문에
///   측정 채움이 패킷 크기만큼 계단처럼 뛰는데, 이 이득에서 보정값 흔들림은 ±30ppm 안입니다
///   (ASRCTests 실측 27~28ppm). 100ppm 보정은 약 0.17 cent라 들리지 않습니다.
public struct DriftController {
    public struct Tuning: Sendable {
        public var proportionalGain = 0.02     // 1/s
        public var integralGain = 0.0004       // 1/s²
        public var maxCorrection = 1e-4        // ±0.01%
        public var smoothingSeconds = 2.0
        public var settleSeconds = 0.5
        public var deadbandSeconds = 0.001
        public init() {}
    }

    public var tuning: Tuning
    public private(set) var correction: Double = 0
    public private(set) var isEngaged = false
    public private(set) var setpointFrames: Double?
    public private(set) var smoothedErrorSeconds: Double = 0
    private var integral: Double = 0
    private var settleElapsed: Double = 0
    private var settleSum: Double = 0
    private var settleWeight: Double = 0

    public init(tuning: Tuning = Tuning()) {
        self.tuning = tuning
    }

    /// 재시작(언더런 뒤 등). 클록 차이 추정치(적분)는 남깁니다.
    public mutating func restart() {
        setpointFrames = nil
        settleElapsed = 0
        settleSum = 0
        settleWeight = 0
        smoothedErrorSeconds = 0
    }

    /// 렌더 블록마다 부릅니다. 돌려준 값으로 step = nominal × (1 + correction).
    @discardableResult
    public mutating func update(fillFrames: Double, sampleRate: Double, elapsed dt: Double) -> Double {
        guard let setpoint = setpointFrames else {
            settleElapsed += dt
            settleSum += fillFrames * dt
            settleWeight += dt
            if settleElapsed >= tuning.settleSeconds { setpointFrames = settleSum / settleWeight }
            return correction
        }
        let error = (fillFrames - setpoint) / sampleRate
        smoothedErrorSeconds += dt / (tuning.smoothingSeconds + dt) * (error - smoothedErrorSeconds)
        if !isEngaged {
            guard abs(smoothedErrorSeconds) > tuning.deadbandSeconds else { return correction }
            isEngaged = true
        }
        let limit = tuning.maxCorrection
        integral = min(limit, max(-limit, integral + tuning.integralGain * smoothedErrorSeconds * dt))
        correction = min(limit, max(-limit, tuning.proportionalGain * smoothedErrorSeconds + integral))
        return correction
    }
}

/// Non-realtime streaming sample-rate converter built on `SincKernel` and `WindowedSincResampler`.
/// Used only when a microphone operates outside `HiResSampleRate.supported` (e.g., 16/24/32 kHz headsets).
public final class StreamingResampler: @unchecked Sendable {
    public let inputSampleRate: Double
    public let outputSampleRate: Double
    public let channels: Int
    public let step: Double

    private let kernel: SincKernel
    private let work: UnsafeMutablePointer<Float>
    private let inputRing: SPSCRingBuffer
    private var resampler: WindowedSincResampler
    private var chunkBuffer: [Float]

    public init(inputSampleRate: Double, outputSampleRate: Double, channels: Int, maxOutputBlockFrames: Int = 2_048) {
        precondition(inputSampleRate > 0 && outputSampleRate > 0 && channels > 0 && maxOutputBlockFrames > 0)
        self.inputSampleRate = inputSampleRate
        self.outputSampleRate = outputSampleRate
        self.channels = channels
        self.step = inputSampleRate / outputSampleRate

        let cutoff = SincKernel.cutoff(forStep: step)
        let kernel = SincKernel(cutoff: cutoff)
        self.kernel = kernel

        let maxPull = Int((Double(maxOutputBlockFrames) * step).rounded(.up)) + 4 * kernel.halfTaps
        let workCapacityFrames = max(4 * kernel.halfTaps, maxPull + 4 * kernel.halfTaps)
        let work = UnsafeMutablePointer<Float>.allocate(capacity: workCapacityFrames * channels)
        work.initialize(repeating: 0, count: workCapacityFrames * channels)
        self.work = work

        self.inputRing = SPSCRingBuffer(capacityFrames: max(4_096, workCapacityFrames * 2), channels: channels)
        self.resampler = WindowedSincResampler(work: work, capacityFrames: workCapacityFrames,
                                               channels: channels, kernel: kernel)
        self.chunkBuffer = [Float](repeating: 0, count: max(64, min(maxOutputBlockFrames, 256)) * channels)
    }

    deinit {
        work.deallocate()
    }

    public func reset() {
        let queued = inputRing.view.availableToRead
        if queued > 0 {
            _ = inputRing.view.discard(frames: queued)
        }
        resampler.reset()
    }

    public func inputFramesNeeded(outputFrames: Int) -> Int {
        resampler.inputFramesNeeded(outputFrames: outputFrames, step: step)
    }

    public func process(from ring: SPSCRingView, into output: UnsafeMutablePointer<Float>, outputFrames: Int) -> Bool {
        resampler.process(from: ring, into: output, frames: outputFrames, step: step)
    }

    @discardableResult
    public func push(_ samples: UnsafePointer<Float>, frames: Int, chunkFrames: Int = 64,
                     emit: (UnsafePointer<Float>, Int) -> Int) -> Int {
        guard frames > 0, chunkFrames > 0 else { return 0 }
        let requiredSamples = chunkFrames * channels
        if chunkBuffer.count < requiredSamples {
            chunkBuffer = [Float](repeating: 0, count: requiredSamples)
        }
        let accepted = inputRing.view.write(samples, frames: frames)
        while inputRing.view.availableToRead >= resampler.inputFramesNeeded(outputFrames: chunkFrames, step: step) {
            var written = 0
            let ok = chunkBuffer.withUnsafeMutableBufferPointer { out -> Bool in
                guard let base = out.baseAddress else { return false }
                guard resampler.process(from: inputRing.view, into: base, frames: chunkFrames, step: step) else {
                    return false
                }
                written = emit(base, chunkFrames)
                return true
            }
            if !ok || written < chunkFrames {
                break
            }
        }
        return accepted
    }
}
