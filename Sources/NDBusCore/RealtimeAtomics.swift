import CNDBusAtomics

// 실시간 스레드용 원자 슬롯. 힙이든 POSIX 공유 메모리든 "이미 있는 메모리"를 가리키는 POD 구조체라
// 렌더 콜백에서 써도 ARC·락·할당이 생기지 않습니다. 접근은 C11 atomic_load/store_explicit(acquire/release)이고,
// C HAL 드라이버도 같은 헤더(ndbus_atomics.h)의 같은 함수를 씁니다.

/// UInt64 acquire/release 슬롯.
public struct AtomicU64Slot: @unchecked Sendable {
    public let raw: UnsafeMutableRawPointer

    /// 기존 메모리(예: 공유 메모리 헤더)를 원자 슬롯으로 씁니다. 8바이트 정렬이어야 합니다.
    public init(_ raw: UnsafeMutableRawPointer, initialValue: UInt64? = nil) {
        precondition(Int(bitPattern: raw) % 8 == 0, "AtomicU64Slot needs 8-byte alignment")
        self.raw = raw
        if let initialValue { ndb_atomic_store_u64(raw, initialValue) }
    }

    @inline(__always) public func load() -> UInt64 { ndb_atomic_load_u64(raw) }
    @inline(__always) public func store(_ value: UInt64) { ndb_atomic_store_u64(raw, value) }
    /// 더한 뒤의 값을 돌려줍니다.
    @discardableResult @inline(__always) public func add(_ delta: UInt64) -> UInt64 { ndb_atomic_add_u64(raw, delta) }
}

/// UInt32 acquire/release 슬롯(플래그·Float 비트 패턴용).
public struct AtomicU32Slot: @unchecked Sendable {
    public let raw: UnsafeMutableRawPointer

    public init(_ raw: UnsafeMutableRawPointer, initialValue: UInt32? = nil) {
        precondition(Int(bitPattern: raw) % 4 == 0, "AtomicU32Slot needs 4-byte alignment")
        self.raw = raw
        if let initialValue { ndb_atomic_store_u32(raw, initialValue) }
    }

    @inline(__always) public func load() -> UInt32 { ndb_atomic_load_u32(raw) }
    @inline(__always) public func store(_ value: UInt32) { ndb_atomic_store_u32(raw, value) }
    @discardableResult @inline(__always) public func add(_ delta: UInt32) -> UInt32 { ndb_atomic_add_u32(raw, delta) }
    @inline(__always) public func loadFloat() -> Float { Float(bitPattern: load()) }
    @inline(__always) public func storeFloat(_ value: Float) { store(value.bitPattern) }
}

/// 원자 슬롯 여러 개를 128바이트(Apple Silicon 캐시라인) 간격으로 담는 힙 블록. 거짓 공유를 막습니다.
public final class AtomicSlotBlock: @unchecked Sendable {
    public static let stride = 128
    public let base: UnsafeMutableRawPointer
    public let count: Int

    public init(count: Int) {
        self.count = count
        base = UnsafeMutableRawPointer.allocate(byteCount: count * Self.stride, alignment: Self.stride)
        base.initializeMemory(as: UInt8.self, repeating: 0, count: count * Self.stride)
    }

    public func u64(_ index: Int) -> AtomicU64Slot {
        precondition(index < count)
        return AtomicU64Slot(base + index * Self.stride)
    }

    public func u32(_ index: Int) -> AtomicU32Slot {
        precondition(index < count)
        return AtomicU32Slot(base + index * Self.stride)
    }

    deinit { base.deallocate() }
}
