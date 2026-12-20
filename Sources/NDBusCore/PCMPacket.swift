import Foundation

/// 무압축 32-bit Float PCM UDP 패킷(손실 코덱·압축 없음).
///
/// ```
/// offset size field
///      0    4 magic        UInt32 LE 0x4E444250 ("NDBP")
///      4    1 version      1
///      5    1 route        AudioRoute.wireValue
///      6    1 channels
///      7    1 flags        bit0 = 스트림 시작(불연속)
///      8    4 sampleRate   UInt32 LE (Hz)
///     12    2 frameCount   UInt16 LE
///     14    2 streamID     UInt16 LE (송신 시작마다 새로 뽑는 스트림 세대, 0 아님)
///     16    8 streamFrame  UInt64 LE (이 패킷 첫 프레임의 스트림 위치, 모듈러 비교)
///     24    - payload      Float32 LE interleaved [frameCount * channels]
/// ```
public enum PCMPacket {
    public static let magic: UInt32 = 0x4E44_4250
    public static let version: UInt8 = 1
    public static let headerBytes = 24
    /// 이더넷 MTU 1500 - IPv4 20 - UDP 8. IP 조각화를 피합니다.
    public static let maxDatagramBytes = 1472
    public static let flagDiscontinuity: UInt8 = 1
    /// 스트림·출력 장치 샘플레이트 계약. 맞춤 대상은 Hi-Res 44.1~192kHz이고, 장치가 그 밖(예: 768kHz USB DAC)이어도
    /// 이 범위 안이면 ASRC가 변환합니다. 범위 밖 패킷은 수신에서, 범위 밖 장치는 재생 시작에서 거부합니다.
    public static let sampleRateRange: ClosedRange<Double> = 8_000...768_000

    public struct Header: Sendable, Equatable {
        public var route: AudioRoute
        public var channels: Int
        public var flags: UInt8
        public var sampleRate: Double
        public var frameCount: Int
        public var streamID: UInt16
        public var streamFrame: UInt64

        public init(route: AudioRoute, channels: Int, flags: UInt8, sampleRate: Double, frameCount: Int,
                    streamID: UInt16 = 1, streamFrame: UInt64) {
            self.route = route
            self.channels = channels
            self.flags = flags
            self.sampleRate = sampleRate
            self.frameCount = frameCount
            self.streamID = streamID
            self.streamFrame = streamFrame
        }

        public var format: PCMFormat { PCMFormat(sampleRate: sampleRate, channels: channels) }
        public var isDiscontinuity: Bool { flags & PCMPacket.flagDiscontinuity != 0 }
        public var datagramBytes: Int { PCMPacket.headerBytes + frameCount * channels * MemoryLayout<Float>.size }
    }

    /// MTU 안에 들어가는 최대 프레임 수(스테레오 181).
    public static func maxFrames(channels: Int) -> Int {
        (maxDatagramBytes - headerBytes) / (channels * MemoryLayout<Float>.size)
    }

    public static func writeHeader(_ header: Header, to raw: UnsafeMutableRawPointer) {
        raw.storeBytes(of: magic.littleEndian, toByteOffset: 0, as: UInt32.self)
        raw.storeBytes(of: version, toByteOffset: 4, as: UInt8.self)
        raw.storeBytes(of: header.route.wireValue, toByteOffset: 5, as: UInt8.self)
        raw.storeBytes(of: UInt8(header.channels), toByteOffset: 6, as: UInt8.self)
        raw.storeBytes(of: header.flags, toByteOffset: 7, as: UInt8.self)
        raw.storeBytes(of: UInt32(header.sampleRate).littleEndian, toByteOffset: 8, as: UInt32.self)
        raw.storeBytes(of: UInt16(header.frameCount).littleEndian, toByteOffset: 12, as: UInt16.self)
        raw.storeBytes(of: header.streamID.littleEndian, toByteOffset: 14, as: UInt16.self)
        raw.storeBytes(of: header.streamFrame.littleEndian, toByteOffset: 16, as: UInt64.self)
    }

    /// 신뢰 경계: 네트워크에서 온 바이트를 검증합니다. 송신과 같은 계약(1472바이트 이하, 1~8채널,
    /// MTU 안 프레임 수, 정확한 길이, 0 아닌 streamID)이 하나라도 어긋나면 nil.
    public static func parseHeader(_ raw: UnsafeRawPointer, length: Int) -> Header? {
        guard length >= headerBytes, length <= maxDatagramBytes,
              UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)) == magic,
              raw.load(fromByteOffset: 4, as: UInt8.self) == version,
              let route = AudioRoute(wireValue: raw.load(fromByteOffset: 5, as: UInt8.self)) else { return nil }
        let channels = Int(raw.load(fromByteOffset: 6, as: UInt8.self))
        let rate = Double(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        let frames = Int(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: 12, as: UInt16.self)))
        let streamID = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: 14, as: UInt16.self))
        guard (1...8).contains(channels), sampleRateRange.contains(rate), frames > 0,
              frames <= maxFrames(channels: channels), streamID != 0 else { return nil }
        let header = Header(route: route, channels: channels, flags: raw.load(fromByteOffset: 7, as: UInt8.self),
                            sampleRate: rate, frameCount: frames, streamID: streamID,
                            streamFrame: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 16, as: UInt64.self)))
        guard header.datagramBytes == length else { return nil }
        return header
    }
}

#if _endian(big)
#error("PCMPacket payload is sent as native little-endian Float32")
#endif
