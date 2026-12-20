import Darwin

/// BSD UDP 소켓 얇은 래퍼. PCM·탐색 비컨 전용 스레드에서만 씁니다(실시간 IOProc에서는 쓰지 않음).
final class UDPSocket: @unchecked Sendable {
    let fd: Int32

    /// - Parameter boundInterface: 이 인터페이스(예: "bridge0")로 오가는 패킷만 쓰도록 묶습니다(IP_BOUND_IF).
    ///   0.0.0.0에 묶은 채로도 브로드캐스트는 받으면서 다른 인터페이스(와이파이) 패킷은 막을 때 씁니다.
    init(bindAddress: String = "0.0.0.0", port: UInt16, reusePort: Bool = false, broadcast: Bool = false,
         boundInterface: String? = nil, bufferBytes: Int32 = 1 << 20) throws {
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw NDBusError("socket() failed", status: errno) }
        var one: Int32 = 1
        var size = bufferBytes
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        if reusePort { setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size)) }
        if broadcast { setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size)) }
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        if let boundInterface {
            var index = Int32(if_nametoindex(boundInterface))
            guard index != 0, setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                let e = errno
                Darwin.close(fd)
                throw NDBusError("bind to interface \(boundInterface) failed", status: e)
            }
        }
        var tos: Int32 = 0xB8 // DSCP EF(실시간 오디오)
        setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, socklen_t(MemoryLayout<Int32>.size))
        guard var address = Self.makeAddress(host: bindAddress, port: port) else {
            Darwin.close(fd)
            throw NDBusError("invalid bind address \(bindAddress)")
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            let e = errno
            Darwin.close(fd)
            throw NDBusError("bind \(bindAddress):\(port) failed", status: e)
        }
    }

    deinit { Darwin.close(fd) }

    var localPort: UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return UInt16(bigEndian: address.sin_port)
    }

    func setReceiveTimeout(_ seconds: Double) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - Double(Int(seconds))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    @discardableResult
    func send(_ bytes: UnsafeRawPointer, count: Int, to address: sockaddr_in) -> Bool {
        var target = address
        let sent = withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, bytes, count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return sent == count
    }

    /// 받은 바이트 수, 타임아웃·오류면 -1.
    func receive(into buffer: UnsafeMutableRawPointer, capacity: Int, from source: inout sockaddr_in) -> Int {
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        return withUnsafeMutablePointer(to: &source) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(fd, buffer, capacity, 0, $0, &length)
            }
        }
    }

    static func makeAddress(host: String, port: UInt16) -> sockaddr_in? {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return nil }
        return address
    }

    static func hostString(_ address: sockaddr_in) -> String {
        var addr = address.sin_addr
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN))
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
