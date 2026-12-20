import Foundation

/// Out-of-band CRC32 checksum over a contiguous window of raw little-endian Float32 PCM frames.
public struct StreamChecksum: Codable, Sendable, Hashable {
    public var route: AudioRoute
    public var streamID: UInt16
    public var startFrame: UInt64
    public var frameCount: UInt32
    public var crc32: UInt32

    public init(route: AudioRoute, streamID: UInt16, startFrame: UInt64, frameCount: UInt32, crc32: UInt32) {
        self.route = route
        self.streamID = streamID
        self.startFrame = startFrame
        self.frameCount = frameCount
        self.crc32 = crc32
    }
}

/// Cumulative and recency-aware CRC32 verification status for an audio stream.
public struct StreamIntegrityStatus: Sendable, Equatable {
    public var verifiedWindows: UInt64 = 0
    public var mismatchedWindows: UInt64 = 0
    public var lastVerifiedCRC32: UInt32? = nil
    public var lastVerifiedAtMs: UInt64? = nil
    public var lastMismatchAtMs: UInt64? = nil

    public init(
        verifiedWindows: UInt64 = 0,
        mismatchedWindows: UInt64 = 0,
        lastVerifiedCRC32: UInt32? = nil,
        lastVerifiedAtMs: UInt64? = nil,
        lastMismatchAtMs: UInt64? = nil
    ) {
        self.verifiedWindows = verifiedWindows
        self.mismatchedWindows = mismatchedWindows
        self.lastVerifiedCRC32 = lastVerifiedCRC32
        self.lastVerifiedAtMs = lastVerifiedAtMs
        self.lastMismatchAtMs = lastMismatchAtMs
    }

    public func isRecentlyVerified(nowMs: UInt64, maxAgeMs: UInt64 = 5_000) -> Bool {
        guard let at = lastVerifiedAtMs, nowMs >= at else { return false }
        return nowMs - at <= maxAgeMs
    }

    public func hasRecentMismatch(nowMs: UInt64, maxAgeMs: UInt64 = 5_000) -> Bool {
        guard let at = lastMismatchAtMs, nowMs >= at else { return false }
        return nowMs - at <= maxAgeMs
    }
}

/// Pure Swift IEEE 802.3 CRC32 (reflected polynomial `0xEDB88320`, table-driven, zero external dependencies).
public enum IEEECRC32 {
    public static let initial: UInt32 = 0xFFFF_FFFF

    private static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var c = UInt32(index)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    public static func update(_ crc: UInt32, bytes: UnsafeRawBufferPointer) -> UInt32 {
        var c = crc
        table.withUnsafeBufferPointer { tbl in
            for byte in bytes {
                c = tbl[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8)
            }
        }
        return c
    }

    public static func finalize(_ crc: UInt32) -> UInt32 {
        crc ^ 0xFFFF_FFFF
    }

    public static func checksum(bytes: UnsafeRawBufferPointer) -> UInt32 {
        finalize(update(initial, bytes: bytes))
    }
}

/// Non-RT per-thread accumulator computing IEEE CRC32 over periodic aligned windows `[k * stride, k * stride + windowFrames)`.
///
/// The initial window `[0, windowFrames)` starts immediately at stream start so integrity verification completes quickly.
/// Any streamID change, discontinuity flag, or frame gap discards in-progress partial windows and resyncs at the next aligned boundary.
public final class StreamChecksumAccumulator: @unchecked Sendable {
    public let route: AudioRoute
    public let windowFrames: UInt32
    public let windowStride: UInt64

    private var currentStreamID: UInt16?
    private var expectedNextFrame: UInt64?
    private var activeWindowStart: UInt64?
    private var activeCollectedFrames: UInt32 = 0
    private var runningCRC: UInt32 = IEEECRC32.initial

    public init(route: AudioRoute, windowFrames: UInt32 = 4_096, windowStride: UInt64 = 32_768) {
        precondition(windowFrames > 0, "windowFrames must be > 0")
        precondition(windowStride >= UInt64(windowFrames), "windowStride must be >= windowFrames")
        self.route = route
        self.windowFrames = windowFrames
        self.windowStride = windowStride
    }

    public func reset() {
        currentStreamID = nil
        expectedNextFrame = nil
        activeWindowStart = nil
        activeCollectedFrames = 0
        runningCRC = IEEECRC32.initial
    }

    public func process(
        streamID: UInt16,
        isDiscontinuity: Bool,
        streamFrame: UInt64,
        samples: UnsafePointer<Float>,
        frameCount: Int,
        channels: Int
    ) -> StreamChecksum? {
        guard frameCount > 0, channels > 0 else { return nil }

        let hasGap: Bool
        if let currentStreamID, let expectedNextFrame, currentStreamID == streamID, !isDiscontinuity {
            hasGap = (streamFrame != expectedNextFrame)
        } else {
            hasGap = true
        }
        if hasGap {
            activeWindowStart = nil
            activeCollectedFrames = 0
            runningCRC = IEEECRC32.initial
        }

        currentStreamID = streamID
        expectedNextFrame = streamFrame &+ UInt64(frameCount)

        var offset = 0
        var completed: StreamChecksum?
        while offset < frameCount {
            if let windowStart = activeWindowStart {
                let needed = Int(windowFrames - activeCollectedFrames)
                let take = min(frameCount - offset, needed)
                let rawBase = UnsafeRawPointer(samples + offset * channels)
                let byteCount = take * channels * MemoryLayout<Float>.size
                runningCRC = IEEECRC32.update(runningCRC, bytes: UnsafeRawBufferPointer(start: rawBase, count: byteCount))
                activeCollectedFrames += UInt32(take)
                offset += take
                if activeCollectedFrames == windowFrames {
                    completed = StreamChecksum(
                        route: route,
                        streamID: streamID,
                        startFrame: windowStart,
                        frameCount: windowFrames,
                        crc32: IEEECRC32.finalize(runningCRC)
                    )
                    activeWindowStart = nil
                    activeCollectedFrames = 0
                    runningCRC = IEEECRC32.initial
                }
            } else {
                let cursorFrame = streamFrame &+ UInt64(offset)
                let remainder = cursorFrame % windowStride
                let skip = remainder == 0 ? 0 : (windowStride - remainder)
                let remainingInPacket = UInt64(frameCount - offset)
                if skip >= remainingInPacket {
                    break
                }
                offset += Int(skip)
                activeWindowStart = cursorFrame &+ skip
                activeCollectedFrames = 0
                runningCRC = IEEECRC32.initial
            }
        }
        return completed
    }
}

/// Thread-safe verifier matching sender (remote) and receiver (local) checksums independently of arrival order.
public final class StreamChecksumVerifier: @unchecked Sendable {
    private struct WindowKey: Hashable {
        let route: AudioRoute
        let streamID: UInt16
        let startFrame: UInt64
        let frameCount: UInt32
    }

    private struct PendingEntry {
        let crc32: UInt32
        let order: UInt64
    }

    private let lock = NSLock()
    private let maxPending: Int
    private var pendingRemote: [WindowKey: PendingEntry] = [:]
    private var pendingLocal: [WindowKey: PendingEntry] = [:]
    private var nextOrder: UInt64 = 0
    private var _status = StreamIntegrityStatus()

    public init(maxPending: Int = 16) {
        precondition(maxPending > 0, "maxPending must be > 0")
        self.maxPending = maxPending
    }

    public var status: StreamIntegrityStatus {
        lock.withLock { _status }
    }

    internal var pendingRemoteCount: Int {
        lock.withLock { pendingRemote.count }
    }

    internal var pendingLocalCount: Int {
        lock.withLock { pendingLocal.count }
    }

    public func recordRemote(_ checksum: StreamChecksum, nowMs: UInt64 = monotonicMilliseconds()) {
        let key = WindowKey(route: checksum.route, streamID: checksum.streamID,
                            startFrame: checksum.startFrame, frameCount: checksum.frameCount)
        lock.withLock {
            if let local = pendingLocal.removeValue(forKey: key) {
                compare(expected: checksum.crc32, actual: local.crc32, nowMs: nowMs)
            } else {
                nextOrder &+= 1
                pendingRemote[key] = PendingEntry(crc32: checksum.crc32, order: nextOrder)
                evictIfNeeded(&pendingRemote)
            }
        }
    }

    public func recordLocal(_ checksum: StreamChecksum, nowMs: UInt64 = monotonicMilliseconds()) {
        let key = WindowKey(route: checksum.route, streamID: checksum.streamID,
                            startFrame: checksum.startFrame, frameCount: checksum.frameCount)
        lock.withLock {
            if let remote = pendingRemote.removeValue(forKey: key) {
                compare(expected: remote.crc32, actual: checksum.crc32, nowMs: nowMs)
            } else {
                nextOrder &+= 1
                pendingLocal[key] = PendingEntry(crc32: checksum.crc32, order: nextOrder)
                evictIfNeeded(&pendingLocal)
            }
        }
    }

    public func reset() {
        lock.withLock {
            pendingRemote.removeAll(keepingCapacity: false)
            pendingLocal.removeAll(keepingCapacity: false)
            nextOrder = 0
            _status = StreamIntegrityStatus()
        }
    }

    private func compare(expected: UInt32, actual: UInt32, nowMs: UInt64) {
        if expected == actual {
            _status.verifiedWindows += 1
            _status.lastVerifiedCRC32 = actual
            _status.lastVerifiedAtMs = nowMs
        } else {
            _status.mismatchedWindows += 1
            _status.lastMismatchAtMs = nowMs
        }
    }

    private func evictIfNeeded(_ dict: inout [WindowKey: PendingEntry]) {
        while dict.count > maxPending {
            guard let oldest = dict.min(by: { $0.value.order < $1.value.order })?.key else { break }
            dict.removeValue(forKey: oldest)
        }
    }
}
