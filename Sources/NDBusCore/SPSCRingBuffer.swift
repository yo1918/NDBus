import Darwin

/// Lock-free SPSC(생산자 1·소비자 1) Interleaved Float32 링버퍼 뷰.
///
/// - 인덱스는 단조 증가하는 UInt64 프레임 카운터이고, 버퍼 위치는 `index & (capacity - 1)`입니다.
/// - 생산자만 `writeIndex`를, 소비자만 `readIndex`를 씁니다(release 저장, 상대 인덱스는 acquire 읽기).
/// - POD 구조체라 CoreAudio IOProc 안에서 써도 할당·락·ARC·ObjC 메시지가 없습니다.
/// - 힙(`SPSCRingBuffer`)과 POSIX 공유 메모리(`SharedMemoryRingBuffer`)가 같은 구현을 씁니다.
public struct SPSCRingView: @unchecked Sendable {
    public let samples: UnsafeMutablePointer<Float>
    public let capacityFrames: Int
    public let channels: Int
    public let writeIndex: AtomicU64Slot
    public let readIndex: AtomicU64Slot

    public init(samples: UnsafeMutablePointer<Float>, capacityFrames: Int, channels: Int,
                writeIndex: AtomicU64Slot, readIndex: AtomicU64Slot) {
        precondition(capacityFrames > 0 && capacityFrames & (capacityFrames - 1) == 0,
                     "capacityFrames must be a power of two")
        precondition(channels > 0)
        self.samples = samples
        self.capacityFrames = capacityFrames
        self.channels = channels
        self.writeIndex = writeIndex
        self.readIndex = readIndex
    }

    @inline(__always) var mask: UInt64 { UInt64(capacityFrames - 1) }

    /// 소비자가 읽을 수 있는 프레임 수.
    @inline(__always)
    public var availableToRead: Int {
        let w = writeIndex.load()
        let r = readIndex.load()
        return Int(truncatingIfNeeded: w &- r)
    }

    /// 생산자가 쓸 수 있는 프레임 수.
    @inline(__always)
    public var availableToWrite: Int { capacityFrames - availableToRead }

    /// 생산자: 최대 `frames`를 씁니다. 가득 차면 넘치는 새 프레임을 버리고 실제로 쓴 수를 돌려줍니다.
    @discardableResult
    public func write(_ source: UnsafePointer<Float>, frames: Int) -> Int {
        let w = writeIndex.load()
        let r = readIndex.load()
        let free = capacityFrames - Int(truncatingIfNeeded: w &- r)
        let n = min(frames, free)
        guard n > 0 else { return 0 }
        let start = Int(w & mask)
        let first = min(n, capacityFrames - start)
        (samples + start * channels).update(from: source, count: first * channels)
        if n > first {
            samples.update(from: source + first * channels, count: (n - first) * channels)
        }
        writeIndex.store(w &+ UInt64(n))
        return n
    }

    /// 생산자: 무음 프레임을 씁니다.
    @discardableResult
    public func writeSilence(frames: Int) -> Int {
        let w = writeIndex.load()
        let r = readIndex.load()
        let n = min(frames, capacityFrames - Int(truncatingIfNeeded: w &- r))
        guard n > 0 else { return 0 }
        let start = Int(w & mask)
        let first = min(n, capacityFrames - start)
        (samples + start * channels).update(repeating: 0, count: first * channels)
        if n > first { samples.update(repeating: 0, count: (n - first) * channels) }
        writeIndex.store(w &+ UInt64(n))
        return n
    }

    /// 소비자: 최대 `frames`를 읽고 실제로 읽은 수를 돌려줍니다.
    @discardableResult
    public func read(into destination: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        let r = readIndex.load()
        let w = writeIndex.load()
        let n = min(frames, Int(truncatingIfNeeded: w &- r))
        guard n > 0 else { return 0 }
        let start = Int(r & mask)
        let first = min(n, capacityFrames - start)
        destination.update(from: samples + start * channels, count: first * channels)
        if n > first {
            (destination + first * channels).update(from: samples, count: (n - first) * channels)
        }
        readIndex.store(r &+ UInt64(n))
        return n
    }

    /// 소비자: 읽지 않고 버립니다.
    @discardableResult
    public func discard(frames: Int) -> Int {
        let r = readIndex.load()
        let w = writeIndex.load()
        let n = min(frames, Int(truncatingIfNeeded: w &- r))
        guard n > 0 else { return 0 }
        readIndex.store(r &+ UInt64(n))
        return n
    }

    /// 소비자: 가장 최근 `frames`만 남기고 오래된 프레임을 버립니다(재시작 시 지연 누적 방지).
    public func resync(keepingNewest frames: Int) {
        let available = availableToRead
        if available > frames { discard(frames: available - frames) }
    }
}

/// 힙에 할당된 SPSC 링버퍼. 할당은 생성 시 한 번뿐입니다.
public final class SPSCRingBuffer: @unchecked Sendable {
    public let view: SPSCRingView
    private let storage: UnsafeMutablePointer<Float>
    private let indices: AtomicSlotBlock

    /// `capacityFrames`는 2의 거듭제곱으로 올림합니다.
    public init(capacityFrames: Int, channels: Int) {
        let capacity = Self.powerOfTwo(atLeast: capacityFrames)
        storage = .allocate(capacity: capacity * channels)
        storage.initialize(repeating: 0, count: capacity * channels)
        indices = AtomicSlotBlock(count: 2)
        view = SPSCRingView(samples: storage, capacityFrames: capacity, channels: channels,
                            writeIndex: indices.u64(0), readIndex: indices.u64(1))
    }

    public static func powerOfTwo(atLeast value: Int) -> Int {
        var n = 1
        while n < value { n <<= 1 }
        return n
    }

    deinit { storage.deallocate() }
}
