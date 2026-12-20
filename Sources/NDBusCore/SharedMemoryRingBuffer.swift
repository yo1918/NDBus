import CNDBusAtomics
import Darwin

/// 원격 맥 가상 마이크용 POSIX 공유 메모리 링버퍼(ABI v2, 이름 `/ndbus.mic.v1`). 레이아웃은 `SharedMemoryABI.md`와
/// C 헤더 `Sources/CNDBusAtomics/include/ndbus_atomics.h`(`NDBusShmHeader`)가 기준입니다.
///
/// ```
/// offset  size  field             비고
///      0     4  magic             UInt32 atomic 0x4E444253 ("NDBS"), 생산자가 마지막에 release
///      4     4  version           UInt32 2 (형식 seqlock 필수)
///      8     8  sampleRate        Float64 비트 패턴(UInt64 atomic), seqlock 안에서만 바뀜
///     16     4  channels          UInt32 (2)
///     20     4  capacityFrames    UInt32 (2의 거듭제곱, 기본 16384)
///     24     4  formatGeneration  UInt32 atomic seqlock(홀수 = 갱신 중, 전환마다 +2)
///     32     8  formatStartFrame  UInt64 atomic, 현재 형식의 첫 프레임 위치(이전 프레임은 버림)
///    128     8  writeFrameIndex   UInt64 atomic (생산자만, 128B 줄 단독)
///    256     8  readFrameIndex    UInt64 atomic (소비자만, 128B 줄 단독)
///    384     4  isActive          UInt32 atomic (생산자, 1=스트림 중)
///    392     8  heartbeatMs       UInt64 atomic (생산자, CLOCK_UPTIME_RAW ms)
///    512     -  pcm               Float32 interleaved [capacityFrames * channels]
/// ```
public final class SharedMemoryRingBuffer: @unchecked Sendable {
    public enum Layout {
        public static let name = "/ndbus.mic.v1"
        public static let magic: UInt32 = 0x4E44_4253 // "NDBS"
        public static let version: UInt32 = 2
        public static let defaultChannels = 2
        public static let defaultCapacityFrames = 16_384
        public static let maxChannels = 8
        public static let maxCapacityFrames = 1 << 22

        public static let magicOffset = 0
        public static let versionOffset = 4
        public static let sampleRateOffset = 8
        public static let channelsOffset = 16
        public static let capacityFramesOffset = 20
        public static let formatGenerationOffset = 24
        public static let formatStartFrameOffset = 32
        public static let writeFrameIndexOffset = 128
        public static let readFrameIndexOffset = 256
        public static let isActiveOffset = 384
        public static let heartbeatMsOffset = 392
        public static let headerBytes = 512

        /// 전체 크기. 범위를 벗어나거나 곱셈이 넘치면 nil.
        public static func totalBytes(capacityFrames: Int, channels: Int) -> Int? {
            guard (1...maxChannels).contains(channels), capacityFrames > 0, capacityFrames <= maxCapacityFrames,
                  capacityFrames & (capacityFrames - 1) == 0 else { return nil }
            let (samples, o1) = capacityFrames.multipliedReportingOverflow(by: channels)
            let (pcm, o2) = samples.multipliedReportingOverflow(by: MemoryLayout<Float>.size)
            let (total, o3) = pcm.addingReportingOverflow(headerBytes)
            return o1 || o2 || o3 ? nil : total
        }
    }

    public let name: String
    public let isProducer: Bool
    public let mappedBytes: Int
    public let ring: SPSCRingView
    private let base: UnsafeMutableRawPointer
    private let fd: Int32
    private let magicSlot: AtomicU32Slot
    private let generationSlot: AtomicU32Slot
    private let formatStartSlot: AtomicU64Slot
    private let isActiveSlot: AtomicU32Slot
    private let heartbeatSlot: AtomicU64Slot

    private init(name: String, isProducer: Bool, fd: Int32, base: UnsafeMutableRawPointer, mappedBytes: Int) {
        self.name = name
        self.isProducer = isProducer
        self.fd = fd
        self.base = base
        self.mappedBytes = mappedBytes
        let channels = Int(base.load(fromByteOffset: Layout.channelsOffset, as: UInt32.self))
        let capacity = Int(base.load(fromByteOffset: Layout.capacityFramesOffset, as: UInt32.self))
        ring = SPSCRingView(
            samples: (base + Layout.headerBytes).bindMemory(to: Float.self, capacity: capacity * channels),
            capacityFrames: capacity, channels: channels,
            writeIndex: AtomicU64Slot(base + Layout.writeFrameIndexOffset),
            readIndex: AtomicU64Slot(base + Layout.readFrameIndexOffset))
        magicSlot = AtomicU32Slot(base + Layout.magicOffset)
        generationSlot = AtomicU32Slot(base + Layout.formatGenerationOffset)
        formatStartSlot = AtomicU64Slot(base + Layout.formatStartFrameOffset)
        isActiveSlot = AtomicU32Slot(base + Layout.isActiveOffset)
        heartbeatSlot = AtomicU64Slot(base + Layout.heartbeatMsOffset)
    }

    deinit {
        if isProducer { isActiveSlot.store(0) }
        munmap(base, mappedBytes)
        close(fd)
    }

    // MARK: 생산자(NDBusCore, 원격 맥 사용자 프로세스)

    /// 공유 메모리를 만들거나 같은 형식의 기존 영역을 이어 씁니다. 권한은 0666입니다
    /// (소비자인 HAL 드라이버가 다른 사용자(_coreaudiod)로 돌기 때문). 만든 뒤 fstat으로 권한을 다시 확인합니다.
    public static func createProducer(name: String = Layout.name, sampleRate: Double,
                                      channels: Int = Layout.defaultChannels,
                                      capacityFrames: Int = Layout.defaultCapacityFrames) throws -> SharedMemoryRingBuffer {
        guard let bytes = Layout.totalBytes(capacityFrames: capacityFrames, channels: channels) else {
            throw NDBusError("invalid shared memory size: \(capacityFrames) frames × \(channels) ch")
        }
        guard sampleRate > 0, sampleRate.isFinite else { throw NDBusError("invalid sample rate \(sampleRate)") }
        var fd = try openShared(name: name, create: true)
        var st = stat()
        fstat(fd, &st)
        let reusable = st.st_size != 0 && Int(st.st_size) >= bytes && st.st_mode & 0o666 == 0o666
            && headerMatches(fd: fd, channels: channels, capacityFrames: capacityFrames)
        if st.st_size != 0 && !reusable {
            // 크기·형식·권한이 다른 옛 영역: macOS는 공유 메모리 크기를 한 번만 정할 수 있어 지우고 다시 만듭니다.
            close(fd)
            shm_unlink(name)
            fd = try openShared(name: name, create: true)
            fstat(fd, &st)
        }
        guard st.st_mode & 0o777 == 0o666 else {
            close(fd)
            throw NDBusError("shared memory \(name) mode is \(String(st.st_mode & 0o777, radix: 8)), expected 666")
        }
        let fresh = st.st_size == 0
        if fresh && ftruncate(fd, off_t(bytes)) != 0 {
            let e = errno
            close(fd)
            throw NDBusError("ftruncate \(name) failed", status: e)
        }
        guard let mapped = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), mapped != MAP_FAILED else {
            let e = errno
            close(fd)
            throw NDBusError("mmap \(name) failed", status: e)
        }
        if fresh || AtomicU32Slot(mapped + Layout.magicOffset).load() != Layout.magic {
            mapped.initializeMemory(as: UInt8.self, repeating: 0, count: Layout.headerBytes)
            mapped.storeBytes(of: Layout.version, toByteOffset: Layout.versionOffset, as: UInt32.self)
            mapped.storeBytes(of: UInt32(channels), toByteOffset: Layout.channelsOffset, as: UInt32.self)
            mapped.storeBytes(of: UInt32(capacityFrames), toByteOffset: Layout.capacityFramesOffset, as: UInt32.self)
            ndb_shm_publish_format(mapped, sampleRate, 0)
            (mapped + Layout.headerBytes).initializeMemory(as: Float.self, repeating: 0, count: capacityFrames * channels)
            // magic은 마지막에 release로 써서, 소비자가 magic을 보면 나머지 헤더도 다 보이게 합니다.
            AtomicU32Slot(mapped + Layout.magicOffset).store(Layout.magic)
        }
        let buffer = SharedMemoryRingBuffer(name: name, isProducer: true, fd: fd, base: mapped, mappedBytes: bytes)
        // 이전 생산자가 형식 갱신 도중(세대 홀수) 죽었거나 레이트가 다르면 지금 바로 다시 공개해 짝수 세대로 복구합니다.
        if !buffer.isFormatStable || buffer.sampleRate != sampleRate { buffer.updateSampleRate(sampleRate) }
        buffer.touchHeartbeat()
        buffer.isActive = true
        return buffer
    }

    /// 생산자: 샘플레이트를 바꿉니다. 이 순간의 writeFrameIndex를 새 형식의 시작으로 삼아 seqlock으로
    /// (레이트, 시작 위치, 세대)를 한 묶음으로 공개합니다. 소비자는 세대가 바뀐 것을 보면 readFrameIndex를
    /// 그 경계까지(앞으로만) 옮겨 이전 레이트 PCM을 하나도 새 레이트로 재생하지 않습니다.
    public func updateSampleRate(_ rate: Double) {
        precondition(isProducer)
        isActive = false
        ndb_shm_publish_format(base, rate, ring.writeIndex.load())
        isActive = true
    }

    /// 생산자: 같은 레이트로 새 세대를 공개해 스트림 경계(긴 공백·송신 재시작)를 알립니다.
    /// 소비자는 레이트 전환과 똑같이 경계까지 건너뛰고 다시 채운 뒤(프라이밍) 읽습니다.
    public func markDiscontinuity() {
        updateSampleRate(sampleRate)
    }

    /// 생산자: PCM을 쓰고 heartbeat를 갱신합니다. 가득 차면 새 프레임을 버립니다.
    @discardableResult
    public func write(_ samples: UnsafePointer<Float>, frames: Int) -> Int {
        let written = ring.write(samples, frames: frames)
        heartbeatSlot.store(monotonicMilliseconds())
        return written
    }

    public func touchHeartbeat() { heartbeatSlot.store(monotonicMilliseconds()) }

    public static func unlink(name: String = Layout.name) { shm_unlink(name) }

    // MARK: 소비자(가상 마이크 백엔드)

    /// 기존 공유 메모리를 엽니다. magic·version·크기를 검증합니다.
    public static func openConsumer(name: String = Layout.name) throws -> SharedMemoryRingBuffer {
        let fd = try openShared(name: name, create: false)
        var st = stat()
        fstat(fd, &st)
        let size = Int(st.st_size)
        guard size >= Layout.headerBytes,
              let mapped = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), mapped != MAP_FAILED else {
            close(fd)
            throw NDBusError("shared memory \(name) is too small or unmappable", status: errno)
        }
        let magic = AtomicU32Slot(mapped + Layout.magicOffset).load()
        let version = mapped.load(fromByteOffset: Layout.versionOffset, as: UInt32.self)
        let channels = Int(mapped.load(fromByteOffset: Layout.channelsOffset, as: UInt32.self))
        let capacity = Int(mapped.load(fromByteOffset: Layout.capacityFramesOffset, as: UInt32.self))
        guard magic == Layout.magic, version == Layout.version,
              let needed = Layout.totalBytes(capacityFrames: capacity, channels: channels), size >= needed else {
            munmap(mapped, size)
            close(fd)
            throw NDBusError("shared memory \(name) header invalid (magic \(magic), version \(version))")
        }
        return SharedMemoryRingBuffer(name: name, isProducer: false, fd: fd, base: mapped, mappedBytes: size)
    }

    /// 소비자 한 IO 주기 읽기 결과.
    public enum ConsumerRead: Equatable, Sendable {
        /// 읽은 프레임 수(모자란 뒤쪽은 0으로 채움).
        case frames(Int)
        /// 생산자가 형식을 갱신 중: 이번 주기는 무음.
        case updating
        /// 세대가 바뀜(레이트 전환 또는 스트림 경계): 무음. 장치를 `sampleRate`로 맞춘 뒤 `generation`을 넘겨 다시 부르세요.
        case formatChanged(sampleRate: Double, generation: UInt32)
    }

    /// 소비자: 매 IO 주기에 부릅니다. C 헤더의 `ndb_shm_consumer_read`와 같은 코드입니다(드라이버도 그 함수를 씀).
    /// 복사 전후로 seqlock 세대를 확인해, 복사 도중 형식이 바뀌면 그 블록을 무음으로 냅니다. 실시간 안전.
    public func consumerRead(into destination: UnsafeMutablePointer<Float>, frames: Int, activeGeneration: UInt32) -> ConsumerRead {
        var rate = 0.0
        var generation: UInt32 = 0
        let result = ndb_shm_consumer_read(base, destination, UInt32(frames), activeGeneration, &rate, &generation)
        switch result {
        case Int32(NDB_SHM_READ_UPDATING): return .updating
        case Int32(NDB_SHM_READ_FORMAT_CHANGED): return .formatChanged(sampleRate: rate, generation: generation)
        default: return .frames(Int(result))
        }
    }

    @discardableResult
    public func read(into destination: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        ring.read(into: destination, frames: frames)
    }

    // MARK: 헤더 값

    public var magic: UInt32 { magicSlot.load() }
    public var version: UInt32 { base.load(fromByteOffset: Layout.versionOffset, as: UInt32.self) }
    /// 현재 샘플레이트(원자 비트 한 번 읽기, 반복 대기 없음). 경계·세대와 묶어 읽으려면 `consumerRead`를 쓰세요.
    public var sampleRate: Double {
        Double(bitPattern: AtomicU64Slot(base + Layout.sampleRateOffset).load())
    }
    public var channels: Int { ring.channels }
    public var capacityFrames: Int { ring.capacityFrames }
    public var formatGeneration: UInt32 { generationSlot.load() }
    public var formatStartFrame: UInt64 { formatStartSlot.load() }
    /// 모든 프레임 위치를 이 형식으로 읽어도 되는지(세대가 짝수 = 안정).
    public var isFormatStable: Bool { formatGeneration & 1 == 0 }
    public var heartbeatMs: UInt64 { heartbeatSlot.load() }
    public var isActive: Bool {
        get { isActiveSlot.load() != 0 }
        set { isActiveSlot.store(newValue ? 1 : 0) }
    }

    /// 생산자 heartbeat가 `timeoutMs`보다 오래됐는지(소비자가 무음 처리할 기준).
    /// heartbeat를 먼저 읽어, 읽는 사이 생산자가 갱신해도 뺄셈이 음수로 감기지 않게 합니다.
    public func isStale(timeoutMs: UInt64 = 500) -> Bool {
        let beat = heartbeatSlot.load()
        let now = monotonicMilliseconds()
        return now > beat && now - beat > timeoutMs
    }

    // MARK: shm_open

    private static func headerMatches(fd: Int32, channels: Int, capacityFrames: Int) -> Bool {
        guard let header = mmap(nil, Layout.headerBytes, PROT_READ, MAP_SHARED, fd, 0), header != MAP_FAILED else { return false }
        defer { munmap(header, Layout.headerBytes) }
        return AtomicU32Slot(header + Layout.magicOffset).load() == Layout.magic
            && header.load(fromByteOffset: Layout.versionOffset, as: UInt32.self) == Layout.version
            && header.load(fromByteOffset: Layout.channelsOffset, as: UInt32.self) == UInt32(channels)
            && header.load(fromByteOffset: Layout.capacityFramesOffset, as: UInt32.self) == UInt32(capacityFrames)
    }

    /// macOS POSIX 공유 메모리는 fchmod가 EINVAL로 실패해(실측) 생성 권한은 shm_open의 mode로만 정할 수 있습니다.
    /// 그 mode를 umask가 깎지 않도록 생성 호출 동안만 umask를 0으로 둡니다.
    // shortcut: umask는 프로세스 전역이라 그 짧은 순간 다른 스레드가 만드는 파일도 0 umask를 받습니다. 앱 시작 때 한 번만 부르는 경로라 받아들였고, 생성 뒤 fstat으로 0666인지 확인합니다.
    private static func openShared(name: String, create: Bool) throws -> Int32 {
        let fd: Int32
        if create {
            let previousMask = umask(0)
            fd = name.withCString { shmOpen($0, O_CREAT | O_RDWR, 0o666) }
            umask(previousMask)
        } else {
            fd = name.withCString { shmOpen($0, O_RDWR, 0) }
        }
        guard fd >= 0 else { throw NDBusError("shm_open \(name) failed", status: errno) }
        return fd
    }
}

// shm_open은 C 가변 인자 함수라 Swift가 직접 부르지 못합니다. dlsym으로 받은 공개 심볼을 플랫폼 호출 규약대로 부릅니다.
#if arch(arm64)
// Apple arm64: 가변 인자는 스택으로 갑니다. x2...x7을 채우고 mode를 9번째(첫 스택) 인자로 넘깁니다.
private typealias ShmOpenFunction = @convention(c) (UnsafePointer<CChar>, Int32, Int, Int, Int, Int, Int, Int, Int) -> Int32
private let shmOpenFunction = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open"), to: ShmOpenFunction.self)
private func shmOpen(_ name: UnsafePointer<CChar>, _ flags: Int32, _ mode: mode_t) -> Int32 {
    shmOpenFunction(name, flags, 0, 0, 0, 0, 0, 0, Int(mode))
}
#else
// x86_64 System V: 가변 정수 인자도 일반 인자와 같은 레지스터로 갑니다.
private typealias ShmOpenFunction = @convention(c) (UnsafePointer<CChar>, Int32, Int) -> Int32
private let shmOpenFunction = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open"), to: ShmOpenFunction.self)
private func shmOpen(_ name: UnsafePointer<CChar>, _ flags: Int32, _ mode: mode_t) -> Int32 {
    shmOpenFunction(name, flags, Int(mode))
}
#endif
