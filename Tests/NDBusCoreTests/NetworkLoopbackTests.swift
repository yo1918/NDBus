import XCTest
@testable import NDBusCore

/// 127.0.0.1 루프백으로 PCM 스트리밍·제어 채널·탐색 비컨을 실제 소켓으로 검증합니다.
final class NetworkLoopbackTests: XCTestCase {
    // MARK: PCM 패킷

    func testPCMPacketHeaderRoundTripAndRejectsTamperedInput() {
        let raw = UnsafeMutableRawPointer.allocate(byteCount: PCMPacket.maxDatagramBytes, alignment: 16)
        defer { raw.deallocate() }
        let header = PCMPacket.Header(route: .localMicToRemote, channels: 2, flags: PCMPacket.flagDiscontinuity,
                                      sampleRate: 192_000, frameCount: 128, streamFrame: 0x1_0000_0001)
        PCMPacket.writeHeader(header, to: raw)
        XCTAssertEqual(PCMPacket.magic, 0x4E44_4250)
        XCTAssertEqual(String(decoding: withUnsafeBytes(of: PCMPacket.magic.bigEndian) { Array($0) }, as: UTF8.self), "NDBP")
        XCTAssertEqual(PCMPacket.parseHeader(raw, length: header.datagramBytes), header)
        XCTAssertEqual(header.datagramBytes, 24 + 128 * 2 * 4, "무압축 Float32: 프레임당 채널×4바이트")
        XCTAssertEqual(PCMPacket.maxFrames(channels: 2), 181)
        XCTAssertNil(PCMPacket.parseHeader(raw, length: header.datagramBytes - 4), "길이가 다르면 거부")
        raw.storeBytes(of: UInt8(9), toByteOffset: 4, as: UInt8.self)
        XCTAssertNil(PCMPacket.parseHeader(raw, length: header.datagramBytes), "버전이 다르면 거부")
    }

    /// 44.1/48/88.2/96/192kHz 모두 송신 샘플과 수신 샘플의 비트 패턴이 완전히 같아야 합니다.
    func testLoopbackStreamingIsBitExactAtEveryHiResRate() throws {
        for rate in HiResSampleRate.supported {
            try assertBitExactStream(sampleRate: rate, channels: 2, seconds: 0.25)
        }
    }

    private func assertBitExactStream(sampleRate: Double, channels: Int, seconds: Double) throws {
        let totalFrames = Int(sampleRate * seconds)
        var sent = [Float](repeating: 0, count: totalFrames * channels)
        var generator = SplitMix64(seed: UInt64(sampleRate))
        for i in sent.indices { sent[i] = generator.nextAudioSample() }

        let collector = SampleCollector()
        let receiver = try PCMStreamReceiver(route: .remoteOutputToLocal, port: 0, bindAddress: "127.0.0.1",
                                             allowedSourceHost: "127.0.0.1") { header, samples, _ in
            collector.append(header: header, samples: samples)
        }
        receiver.start()
        defer { receiver.stop() }
        let format = PCMFormat(sampleRate: sampleRate, channels: channels)
        let sender = try PCMStreamSender(route: .remoteOutputToLocal, format: format, host: "127.0.0.1", port: receiver.localPort)
        sender.start()
        defer { sender.stop() }

        // 캡처 IOProc처럼 512프레임씩, 실시간보다 빠르지만 송신 백로그 한도 안에서 밀어 넣습니다.
        try sent.withUnsafeBufferPointer { buffer in
            var offset = 0
            while offset < totalFrames {
                let chunk = min(512, totalFrames - offset)
                let deadline = Date().addingTimeInterval(2)
                while sender.producer.availableToWrite < chunk || sender.producer.availableToRead > 1_024 {
                    guard Date() < deadline else { throw NDBusError("sender stalled") }
                    usleep(200)
                }
                XCTAssertEqual(sender.producer.write(buffer.baseAddress! + offset * channels, frames: chunk), chunk)
                offset += chunk
            }
        }
        let complete = totalFrames / sender.framesPerPacket * sender.framesPerPacket
        let deadline = Date().addingTimeInterval(3)
        while collector.frameCount(channels: channels) < complete, Date() < deadline { usleep(1_000) }

        let received = collector.samples
        XCTAssertEqual(received.count, complete * channels, "\(sampleRate)Hz 수신 프레임 수")
        XCTAssertTrue(received.elementsEqual(sent.prefix(received.count), by: { $0.bitPattern == $1.bitPattern }),
                      "\(sampleRate)Hz 32-bit Float 비트 일치")
        XCTAssertEqual(receiver.framesLost, 0)
        XCTAssertEqual(collector.formats, [format], "패킷 헤더 샘플레이트·채널 = 원본")
        XCTAssertTrue(collector.allPacketsUncompressed)
        XCTAssertEqual(sender.droppedFrames, 0)
    }

    func testReceiverRejectsPacketsFromUnexpectedSource() throws {
        let collector = SampleCollector()
        let receiver = try PCMStreamReceiver(route: .remoteOutputToLocal, port: 0, bindAddress: "127.0.0.1",
                                             allowedSourceHost: "10.10.10.2") { header, samples, _ in
            collector.append(header: header, samples: samples)
        }
        receiver.start()
        defer { receiver.stop() }
        let sender = try PCMStreamSender(route: .remoteOutputToLocal, format: .stereo48k, host: "127.0.0.1", port: receiver.localPort)
        sender.start()
        defer { sender.stop() }
        var frames = [Float](repeating: 0.25, count: 1_024 * 2)
        sender.producer.write(&frames, frames: 1_024)
        let deadline = Date().addingTimeInterval(1)
        while receiver.packetsRejected < 8, Date() < deadline { usleep(1_000) }
        XCTAssertEqual(collector.samples.count, 0)
        XCTAssertGreaterThanOrEqual(receiver.packetsRejected, 8)
    }

    /// 손실(gap)·새 스트림(restart)·바뀐 뒤 늦게 온 이전 스트림 패킷·2^64 랩어라운드를 직접 만든 패킷으로 확인합니다.
    func testReceiverClassifiesContinuityAndDropsLateOldStreamPackets() throws {
        let events = ContinuityLog()
        let receiver = try PCMStreamReceiver(route: .remoteOutputToLocal, port: 0, bindAddress: "127.0.0.1") { header, _, continuity in
            events.append(header.streamID, header.streamFrame, continuity)
        }
        receiver.start()
        defer { receiver.stop() }
        let socket = try UDPSocket(port: 0)
        let target = UDPSocket.makeAddress(host: "127.0.0.1", port: receiver.localPort)!
        let packet = UnsafeMutableRawPointer.allocate(byteCount: PCMPacket.maxDatagramBytes, alignment: 16)
        defer { packet.deallocate() }
        func send(_ stream: UInt16, _ frame: UInt64, flags: UInt8 = 0, channels: Int = 2, frames: Int = 128) {
            let header = PCMPacket.Header(route: .remoteOutputToLocal, channels: channels, flags: flags, sampleRate: 48_000,
                                          frameCount: frames, streamID: stream, streamFrame: frame)
            PCMPacket.writeHeader(header, to: packet)
            socket.send(packet, count: header.datagramBytes, to: target)
            usleep(3_000)
        }
        send(7, 0, flags: PCMPacket.flagDiscontinuity)
        send(7, 128)
        send(7, 384)              // 128프레임 손실
        send(7, 256)              // 늦게 온 패킷 → 버림
        send(9, 0)                // 새 스트림
        send(7, 512)              // 바뀐 뒤 늦게 온 이전 스트림 → 버림
        send(9, 128)
        send(11, UInt64.max - 127, flags: PCMPacket.flagDiscontinuity)
        send(11, 0)               // 2^64 랩어라운드도 연속
        send(11, 128, channels: 1) // 채널 계약 위반 → 버림
        let deadline = Date().addingTimeInterval(2)
        while events.count < 7, Date() < deadline { usleep(5_000) }
        XCTAssertEqual(events.items.map(\.continuity), [.restart, .continuous, .gap(lostFrames: 128), .restart, .continuous,
                                                         .restart, .continuous])
        XCTAssertEqual(events.items.map(\.stream), [7, 7, 7, 9, 9, 11, 11])
        XCTAssertEqual(receiver.framesLost, 128)
        XCTAssertGreaterThanOrEqual(receiver.packetsRejected, 3)
    }

    func testPacketParserEnforcesSenderContract() {
        let raw = UnsafeMutableRawPointer.allocate(byteCount: 4_096, alignment: 16)
        defer { raw.deallocate() }
        let oversize = PCMPacket.Header(route: .remoteOutputToLocal, channels: 1, flags: 0, sampleRate: 48_000,
                                        frameCount: 400, streamID: 1, streamFrame: 0)
        PCMPacket.writeHeader(oversize, to: raw)
        XCTAssertGreaterThan(oversize.datagramBytes, PCMPacket.maxDatagramBytes)
        XCTAssertNil(PCMPacket.parseHeader(raw, length: oversize.datagramBytes), "1472바이트 초과 거부")
        let zeroStream = PCMPacket.Header(route: .remoteOutputToLocal, channels: 2, flags: 0, sampleRate: 48_000,
                                          frameCount: 128, streamID: 0, streamFrame: 0)
        PCMPacket.writeHeader(zeroStream, to: raw)
        XCTAssertNil(PCMPacket.parseHeader(raw, length: zeroStream.datagramBytes), "streamID 0 거부")
    }

    // MARK: 스트림 이음(크로스페이드·프레임 위치)

    func testStreamSplicerKeepsContinuousAudioBitExactAndCrossfadesDiscontinuities() {
        var emitted: [Float] = []
        let splicer = StreamSplicer(channels: 1) { pointer, frames in
            emitted.append(contentsOf: UnsafeBufferPointer(start: pointer, count: frames))
            return frames
        }
        splicer.reset(sampleRate: 48_000)
        let fade = splicer.fadeFrames
        XCTAssertEqual(fade, 96)
        var generator = SplitMix64(seed: 5)
        var sent: [Float] = []
        func push(_ frames: Int, _ continuity: PCMContinuity, value: Float? = nil) {
            let chunk = (0..<frames).map { _ in value ?? generator.nextAudioSample() }
            sent += chunk
            chunk.withUnsafeBufferPointer { splicer.push($0.baseAddress!, frames: frames, continuity: continuity) }
        }
        push(128, .restart)
        for _ in 0..<20 { push(128, .continuous) }
        // 시작 페이드인 뒤로는 2ms 늦게(홀드백) 원본 그대로
        XCTAssertEqual(emitted.count, 21 * 128 - fade)
        XCTAssertTrue(emitted.dropFirst(fade).elementsEqual(sent.dropFirst(fade).prefix(emitted.count - fade),
                                                             by: { $0.bitPattern == $1.bitPattern }), "연속 구간 비트 그대로")

        // 짧은 손실(10ms = 480프레임): 같은 길이 무음으로 위치 유지 + 앞 꼬리 페이드아웃 + 새 구간 페이드인
        emitted.removeAll()
        push(128, .gap(lostFrames: 480), value: 0.5)
        XCTAssertEqual(emitted.count, fade + 480 + 128 - fade, "꼬리 + 무음 480 + 새 구간(홀드백 제외)")
        XCTAssertEqual(emitted[fade..<(fade + 480)].map(abs).max(), 0)
        XCTAssertLessThan(abs(emitted[fade - 1]), 0.05, "꼬리는 0 가까이 내려감")
        XCTAssertLessThan(abs(emitted[fade + 480]), 0.01, "새 구간은 0 가까이에서 시작")

        // 긴 공백(1초): 무음을 넣지 않고 새 구간으로(렌더러가 다시 프라이밍)
        emitted.removeAll()
        push(128, .gap(lostFrames: 48_000), value: 0.5)
        XCTAssertEqual(emitted.count, fade + 128 - fade, "1초 무음은 넣지 않음")
    }

    /// 소비자 링이 넘쳐(오버런) 일부가 버려지면, 다음 구간은 불연속으로 보고 0에서 페이드인합니다.
    func testStreamSplicerTreatsConsumerOverrunAsDiscontinuity() {
        var emitted: [Float] = []
        var accept = Int.max
        let splicer = StreamSplicer(channels: 1) { pointer, frames in
            let n = min(frames, accept)
            emitted.append(contentsOf: UnsafeBufferPointer(start: pointer, count: n))
            return n
        }
        splicer.reset(sampleRate: 48_000)
        let ones = [Float](repeating: 1, count: 256)
        for _ in 0..<4 { ones.withUnsafeBufferPointer { splicer.push($0.baseAddress!, frames: 256, continuity: .continuous) } }
        accept = 10 // 링이 거의 가득 참
        ones.withUnsafeBufferPointer { splicer.push($0.baseAddress!, frames: 256, continuity: .continuous) }
        accept = .max
        emitted.removeAll()
        ones.withUnsafeBufferPointer { splicer.push($0.baseAddress!, frames: 256, continuity: .continuous) }
        let fade = splicer.fadeFrames
        XCTAssertGreaterThan(emitted.count, fade + 1)
        XCTAssertLessThan(abs(emitted[fade - 1]), 0.05, "붙잡고 있던 꼬리는 0까지 페이드아웃")
        XCTAssertLessThan(abs(emitted[fade]), 0.05, "오버런 뒤 새 구간은 0 가까이에서 페이드인")
        XCTAssertLessThan(zip(emitted.dropFirst(), emitted).map { abs($0 - $1) }.max() ?? 1, 0.03, "그 뒤로는 계단 없음")
    }

    // MARK: 제어 채널

    func testControlLineCodecDropsOverlongLineBeforeParsing() throws {
        var codec = ControlLineCodec()
        let big = Data(repeating: UInt8(ascii: "x"), count: ControlLineCodec.maxLineBytes / 2 + 10)
        XCTAssertTrue(codec.feed(big).errors.isEmpty)
        let overflow = codec.feed(big)
        XCTAssertEqual(overflow.errors.count, 1, "1MiB를 넘는 순간 버림")
        XCTAssertTrue(codec.feed(big + Data([0x0A])).envelopes.isEmpty, "그 줄의 나머지도 파싱하지 않음")
        let valid = ControlEnvelope(id: 1, message: .getState)
        let decoded = codec.feed(try ControlLineCodec.encode(valid))
        XCTAssertEqual(decoded.envelopes, [valid], "다음 줄은 정상")
    }

    func testControlChannelRequestsHeartbeatRTTAndAutoReconnect() async throws {
        let callbacks = DispatchQueue(label: "test.callbacks")
        let server = ControlChannel(mode: .listen(port: 0), callbackQueue: callbacks)
        let commands = MessageLog()
        server.onMessage = { [weak server] envelope in
            commands.append(envelope.message)
            switch envelope.message {
            case .listDevices:
                server?.send(.devices([Self.sampleDevice]), replyTo: envelope.id)
            case .getVirtualMicStatus:
                server?.send(.virtualMicStatus(.unavailable), replyTo: envelope.id)
            default:
                server?.send(.ack, replyTo: envelope.id)
            }
        }
        server.start()
        let port = try await waitFor("listening port") { server.listeningPort }

        let client = ControlChannel(mode: .connect(host: "127.0.0.1", port: port), callbackQueue: callbacks)
        let rtts = MessageLog()
        client.onRTT = { rtts.append(.pong(sentAtMs: UInt64($0))) }
        client.start()
        defer { client.stop() }
        _ = try await waitFor("connected") { client.state == .connected ? true : nil }

        // 원격 장치 목록·가상 마이크 상태·명령.
        let devices = try await client.request(.listDevices)
        XCTAssertEqual(devices, .devices([Self.sampleDevice]))
        let micStatus = try await client.request(.getVirtualMicStatus)
        XCTAssertEqual(micStatus, .virtualMicStatus(.unavailable))
        for command: ControlMessage in [.setMaster(enabled: true), .setRoute(route: .remoteOutputToLocal, enabled: true),
                                        .setMuteRemoteSpeaker(muted: true), .setRoute(route: .localMicToRemote, enabled: true),
                                        .syncSampleRate(hz: 96_000), .setDevice(scope: .output, uid: "usb-dac")] {
            let reply = try await client.request(command)
            XCTAssertEqual(reply, .ack)
        }
        XCTAssertTrue(commands.contains(.setMuteRemoteSpeaker(muted: true)))
        XCTAssertTrue(commands.contains(.syncSampleRate(hz: 96_000)))

        // 500ms 하트비트로 실측 RTT.
        let rtt = try await waitFor("rtt", timeout: 2) { client.lastRTTMilliseconds }
        XCTAssertLessThan(rtt, 50)

        // 상대가 사라졌다 같은 포트로 돌아오면(절전 복귀 상황) 자동으로 다시 붙습니다.
        server.stop()
        _ = try await waitFor("disconnected", timeout: 3) { client.state == .connected ? nil : true }
        let revived = ControlChannel(mode: .listen(port: port), callbackQueue: callbacks)
        revived.onMessage = { [weak revived] envelope in revived?.send(.ack, replyTo: envelope.id) }
        revived.start()
        defer { revived.stop() }
        _ = try await waitFor("reconnected", timeout: 5) { client.state == .connected ? true : nil }
        let afterRestart = try await client.request(.getState)
        XCTAssertEqual(afterRestart, .ack)

        // 절전 복귀 신호 → 즉시 재연결.
        client.reconnectNow()
        _ = try await waitFor("reconnected after wake", timeout: 3) { client.state == .connected ? true : nil }
        let afterWake = try await client.request(.getState)
        XCTAssertEqual(afterWake, .ack)
    }

    func testControlListenerRejectsUntrustedPeers() async throws {
        let server = ControlChannel(mode: .listen(port: 0), callbackQueue: DispatchQueue(label: "r"), acceptsRemote: { _ in false })
        server.start()
        defer { server.stop() }
        let port = try await waitFor("listening port") { server.listeningPort }
        let client = ControlChannel(mode: .connect(host: "127.0.0.1", port: port), callbackQueue: DispatchQueue(label: "c"))
        client.start()
        defer { client.stop() }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertNotEqual(server.state, .connected, "신뢰하지 않는 주소의 연결은 끊음")
        XCTAssertNil(client.lastRTTMilliseconds, "하트비트 응답도 없음")
    }

    func testHeartbeatIgnoresGarbageBytes() async throws {
        // 상대가 쓰레기 줄만 계속 보내면 활동으로 치지 않고 2초 뒤 끊어야 합니다.
        let noisy = try SilentTCPServer(garbageEvery: 0.2)
        defer { noisy.close() }
        let client = ControlChannel(mode: .connect(host: "127.0.0.1", port: noisy.port), callbackQueue: DispatchQueue(label: "g"))
        client.start()
        defer { client.stop() }
        try await waitFor("connected") { client.state == .connected ? true : nil }
        try await waitFor("garbage does not keep alive", timeout: 4) { client.state == .connected ? nil : true }
    }

    func testHeartbeatTimeoutDropsSilentPeer() async throws {
        // TCP는 열려 있지만 아무 응답도 없는 상대: 2초 뒤 끊고 재연결을 시도해야 합니다.
        let silent = try SilentTCPServer()
        defer { silent.close() }
        let client = ControlChannel(mode: .connect(host: "127.0.0.1", port: silent.port), callbackQueue: DispatchQueue(label: "t"))
        client.start()
        defer { client.stop() }
        _ = try await waitFor("connected") { client.state == .connected ? true : nil }
        let started = Date()
        _ = try await waitFor("heartbeat timeout", timeout: 4) { client.state == .connected ? nil : true }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 1.0)
    }

    // MARK: 탐색

    func testBridgeLocatorInfersRolesFromThunderboltSubnet() {
        let controllerIfs = [NetworkInterfaceAddress(name: "en0", address: "192.168.0.5", netmask: "255.255.255.0", broadcast: "192.168.0.255", isUp: true),
                             NetworkInterfaceAddress(name: "bridge0", address: "10.10.10.1", netmask: "255.255.255.0", broadcast: "10.10.10.255", isUp: true)]
        let info = ThunderboltBridgeLocator.locate(in: controllerIfs)
        XCTAssertEqual(info?.interfaceName, "bridge0")
        XCTAssertEqual(info?.candidatePeerAddress, "10.10.10.2")
        XCTAssertEqual(info?.inferredRole, .controller)
        XCTAssertEqual(info?.broadcastAddress, "10.10.10.255")

        let agentIfs = [NetworkInterfaceAddress(name: "bridge0", address: "10.10.10.2", netmask: "255.255.255.0", broadcast: "10.10.10.255", isUp: true)]
        XCTAssertEqual(ThunderboltBridgeLocator.locate(in: agentIfs)?.inferredRole, .agent)
        XCTAssertEqual(ThunderboltBridgeLocator.locate(in: agentIfs)?.candidatePeerAddress, "10.10.10.1")

        // Automatic macOS Thunderbolt Bridge link-local IP (169.254.x.x / 255.255.0.0) without manual IP setup
        let linkLocalIfs = [NetworkInterfaceAddress(name: "en0", address: "192.168.1.40", netmask: "255.255.255.0", broadcast: "192.168.1.255", isUp: true),
                            NetworkInterfaceAddress(name: "bridge0", address: "169.254.42.10", netmask: "255.255.0.0", broadcast: nil, isUp: true)]
        let linkLocal = ThunderboltBridgeLocator.locate(in: linkLocalIfs)
        XCTAssertEqual(linkLocal?.interfaceName, "bridge0")
        XCTAssertEqual(linkLocal?.localAddress, "169.254.42.10")
        XCTAssertEqual(linkLocal?.effectiveBroadcastAddress, "169.254.255.255")
        XCTAssertNil(linkLocal?.candidatePeerAddress)
        XCTAssertNil(linkLocal?.inferredRole)
        XCTAssertTrue(NDBusNetwork.isTrustedPeerAddress("169.254.99.20", bridge: linkLocal))
        XCTAssertFalse(NDBusNetwork.isTrustedPeerAddress("192.168.1.50", bridge: linkLocal))
        XCTAssertFalse(NDBusNetwork.isTrustedPeerAddress("10.10.10.2", bridge: linkLocal))

        // Secondary bridge interface (bridge1) with custom private subnet
        let customBridge = ThunderboltBridgeLocator.locate(in: [
            NetworkInterfaceAddress(name: "bridge1", address: "172.30.5.1", netmask: "255.255.255.0", broadcast: nil, isUp: true),
        ])
        XCTAssertEqual(customBridge?.interfaceName, "bridge1")
        XCTAssertEqual(customBridge?.effectiveBroadcastAddress, "172.30.5.255")
        XCTAssertTrue(NDBusNetwork.isTrustedPeerAddress("172.30.5.99", bridge: customBridge))
        XCTAssertFalse(NDBusNetwork.isTrustedPeerAddress("172.30.6.1", bridge: customBridge))

        // Explicit manual peer override is trusted even on a different subnet
        XCTAssertTrue(NDBusNetwork.isTrustedPeerAddress("192.168.1.50", bridge: linkLocal, allowedManualHost: "192.168.1.50"))

        let renamed = [NetworkInterfaceAddress(name: "en7", address: "10.10.10.2", netmask: "255.255.255.0", broadcast: nil, isUp: true)]
        XCTAssertEqual(ThunderboltBridgeLocator.locate(in: renamed)?.inferredRole, .agent, "Legacy subnet fallback works even if renamed")
        XCTAssertNil(ThunderboltBridgeLocator.locate(in: [controllerIfs[0]]))
        let down = [NetworkInterfaceAddress(name: "bridge0", address: "10.10.10.1", netmask: "", broadcast: nil, isUp: false)]
        XCTAssertNil(ThunderboltBridgeLocator.locate(in: down))

        XCTAssertTrue(NDBusNetwork.isTrustedPeerAddress("10.10.10.2", bridge: info))
        XCTAssertTrue(NDBusNetwork.isTrustedPeerAddress("169.254.10.20"))
        XCTAssertTrue(NDBusNetwork.isTrustedPeerAddress("127.0.0.1"))
        XCTAssertFalse(NDBusNetwork.isTrustedPeerAddress("192.168.0.20"), "Rejects unrelated Wi-Fi/LAN hosts")
        XCTAssertFalse(NDBusNetwork.isTrustedPeerAddress("10.10.100.2", bridge: info))

        XCTAssertEqual(NodeRoleResolver.resolve(override: .agent, bridge: info), .agent, "Manual override takes precedence")
        XCTAssertEqual(NodeRoleResolver.resolve(override: nil, bridge: info), .controller)
        XCTAssertEqual(NodeRoleResolver.resolve(override: nil, bridge: nil, hostName: "Studio Mac mini"), .agent)
        XCTAssertEqual(NodeRoleResolver.resolve(override: nil, bridge: nil, hostName: "MacBook Pro"), .controller)
    }

    /// Reads the live bridge0 interface on this Mac when present; skips otherwise.
    func testLiveBridgeInterfaceOnThisMac() throws {
        guard let info = ThunderboltBridgeLocator.locate() else {
            throw XCTSkip("No active Thunderbolt Bridge interface on this Mac")
        }
        print("[live] bridge: \(info.interfaceName) \(info.localAddress)/\(info.netmask) broadcast=\(info.effectiveBroadcastAddress ?? "-") peer=\(info.candidatePeerAddress ?? "-") role=\(info.inferredRole?.rawValue ?? "-")")
        XCTAssertFalse(info.localAddress.isEmpty)
        if info.localAddress == NDBusNetwork.legacyControllerBridgeAddress {
            XCTAssertEqual(info.inferredRole, .controller)
            XCTAssertEqual(info.candidatePeerAddress, NDBusNetwork.legacyAgentBridgeAddress)
        }
    }

    func testDiscoveryBeaconsFindEachOtherAndExpire() async throws {
        let studioID = UUID(), miniID = UUID()
        let studioPort: UInt16 = 47_923, miniPort: UInt16 = 47_924
        let found = MessageLog()
        let studio = PeerDiscovery(localBeacon: DiscoveryBeacon(nodeID: studioID, role: .controller, hostName: "studio"),
                                   listenPort: studioPort, extraTargets: [.init(host: "127.0.0.1", port: miniPort)],
                                   enableBonjour: false, bridgeProvider: { nil }, callbackQueue: DispatchQueue(label: "d1"))
        let mini = PeerDiscovery(localBeacon: DiscoveryBeacon(nodeID: miniID, role: .agent, hostName: "mini", controlPort: 50_000),
                                 listenPort: miniPort, extraTargets: [.init(host: "127.0.0.1", port: studioPort)],
                                 enableBonjour: false, bridgeProvider: { nil }, callbackQueue: DispatchQueue(label: "d2"))
        studio.onPeersChanged = { peers in if let peer = peers.first { found.append(.hello(HelloInfo(nodeID: peer.nodeID, role: peer.role, hostName: peer.hostName, bridgeAddress: peer.address))) } }
        try studio.start()
        try mini.start()
        defer { studio.stop() }
        let peer = try await waitFor("peer found", timeout: 3) { studio.peers.first }
        XCTAssertEqual(peer.nodeID, miniID)
        XCTAssertEqual(peer.role, .agent)
        XCTAssertEqual(peer.address, "127.0.0.1")
        XCTAssertEqual(peer.controlPort, 50_000)
        XCTAssertEqual(peer.source, .beacon)
        XCTAssertFalse(found.isEmpty)
        XCTAssertTrue(mini.peers.contains { $0.nodeID == studioID })

        // 상대가 사라지면 2초(하트비트 4회) 뒤 목록에서 빠집니다.
        mini.stop()
        _ = try await waitFor("peer expired", timeout: 4) { studio.peers.isEmpty ? true : nil }
        // 다시 켜면(절전 복귀) 다시 찾습니다.
        try mini.restart()
        defer { mini.stop() }
        _ = try await waitFor("peer found again", timeout: 3) { studio.peers.first }
    }

    /// Bonjour `_ndbus._udp` 광고·검색. mDNS가 로컬 네트워크 권한 창을 띄울 수 있어 기본으로는 건너뜁니다.
    func testBonjourAdvertiseAndBrowse() async throws {
        guard ProcessInfo.processInfo.environment["NDBUS_LIVE_BONJOUR"] == "1" else {
            throw XCTSkip("NDBUS_LIVE_BONJOUR=1 일 때만 실행")
        }
        let bridge = ThunderboltBridgeInfo(interfaceName: "lo0", localAddress: "127.0.0.1", broadcastAddress: nil,
                                           candidatePeerAddress: nil, inferredRole: nil)
        let a = PeerDiscovery(localBeacon: DiscoveryBeacon(nodeID: UUID(), role: .controller, hostName: "a"),
                              listenPort: 0, bridgeProvider: { bridge }, callbackQueue: DispatchQueue(label: "b1"))
        let b = PeerDiscovery(localBeacon: DiscoveryBeacon(nodeID: UUID(), role: .agent, hostName: "b"),
                              listenPort: 0, bridgeProvider: { bridge }, callbackQueue: DispatchQueue(label: "b2"))
        try a.start()
        try b.start()
        defer { a.stop(); b.stop() }
        let peer = try await waitFor("bonjour peer", timeout: 10) { a.peers.first { $0.source == .bonjour } }
        XCTAssertEqual(peer.role, .agent)
    }

    /// 리뷰 재현: 같은 bridge0에서 IPv4만 바뀌면 경로 변경을 정확히 한 번 알리고,
    /// 와이파이(en0)·VPN(utun) 주소만 바뀌면 주기 점검이 알리지 않아야 합니다(재생이 끊기지 않게).
    func testConnectivityMonitorWatchesOnlyBridgeAddress() {
        let bridgeAddress = Shared("10.10.10.1")
        let wifiAddress = Shared("192.168.0.5")
        let count = ErrorCounter() // 알림 수
        let monitor = ConnectivityMonitor(callbackQueue: DispatchQueue(label: "c"),
                                          addressProvider: {
                                              [NetworkInterfaceAddress(name: "en0", address: wifiAddress.value, netmask: "255.255.255.0", broadcast: nil, isUp: true),
                                               NetworkInterfaceAddress(name: "utun3", address: "100.64.\(wifiAddress.value.count).1", netmask: "", broadcast: nil, isUp: true),
                                               NetworkInterfaceAddress(name: "bridge0", address: bridgeAddress.value, netmask: "255.255.255.0", broadcast: nil, isUp: true)]
                                          },
                                          pollInterval: 0.05) { reason in
            if reason == .pathChanged { count.increment() }
        }
        monitor.start()
        defer { monitor.stop() }
        usleep(400_000) // 첫 NWPath 알림으로 기준값
        XCTAssertEqual(count.value, 0, "시작 직후 가짜 알림 없음")
        wifiAddress.value = "192.168.0.77" // 와이파이·VPN 주소만 바뀜
        usleep(400_000)
        XCTAssertEqual(count.value, 0, "다른 인터페이스 변화는 알리지 않음")
        bridgeAddress.value = "10.10.10.5" // 같은 bridge0, 주소만 바뀜
        usleep(400_000)
        XCTAssertEqual(count.value, 1, "브릿지 주소 변경은 정확히 한 번")
        XCTAssertEqual(ConnectivityMonitor.bridgeKey([]), "none")
    }

    func testConnectivityMonitorForwardsWakeSignal() {
        let expectation = expectation(description: "wake")
        let monitor = ConnectivityMonitor(callbackQueue: DispatchQueue(label: "m")) { reason in
            if reason == .didWake { expectation.fulfill() }
        }
        monitor.start()
        defer { monitor.stop() }
        monitor.simulate(.didWake)
        wait(for: [expectation], timeout: 1)
    }

    static let sampleDevice = AudioDeviceInfo(id: 42, uid: "USB-DAC-UID", name: "USB Hi-Fi DAC", manufacturer: "Generic Audio",
                                              nominalSampleRate: 96_000, availableSampleRates: HiResSampleRate.supported,
                                              inputChannels: 0, outputChannels: 2, isDefaultInput: false,
                                              isDefaultOutput: true, transportType: kAudioDeviceTransportTypeUSBValue)
}

// MARK: 테스트 도구

import CoreAudio

private let kAudioDeviceTransportTypeUSBValue: UInt32 = kAudioDeviceTransportTypeUSB

final class SampleCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Float] = []
    private var seenFormats: [PCMFormat] = []
    private var uncompressed = true

    func append(header: PCMPacket.Header, samples: UnsafePointer<Float>) {
        lock.withLock {
            storage.append(contentsOf: UnsafeBufferPointer(start: samples, count: header.frameCount * header.channels))
            if seenFormats.last != header.format { seenFormats.append(header.format) }
            if header.datagramBytes != PCMPacket.headerBytes + header.frameCount * header.channels * 4 { uncompressed = false }
        }
    }

    var samples: [Float] { lock.withLock { storage } }
    var formats: [PCMFormat] { lock.withLock { seenFormats } }
    var allPacketsUncompressed: Bool { lock.withLock { uncompressed } }
    func frameCount(channels: Int) -> Int { lock.withLock { storage.count / channels } }
}

final class ContinuityLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(stream: UInt16, frame: UInt64, continuity: PCMContinuity)] = []
    func append(_ stream: UInt16, _ frame: UInt64, _ continuity: PCMContinuity) { lock.withLock { stored.append((stream, frame, continuity)) } }
    var items: [(stream: UInt16, frame: UInt64, continuity: PCMContinuity)] { lock.withLock { stored } }
    var count: Int { lock.withLock { stored.count } }
}

final class MessageLog: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [ControlMessage] = []
    func append(_ message: ControlMessage) { lock.withLock { messages.append(message) } }
    func contains(_ message: ControlMessage) -> Bool { lock.withLock { messages.contains(message) } }
    var isEmpty: Bool { lock.withLock { messages.isEmpty } }
}

/// 연결은 받지만 아무 바이트도 보내지 않는 TCP 서버(하트비트 타임아웃 시험용).
final class SilentTCPServer: @unchecked Sendable {
    let fd: Int32
    let port: UInt16
    private let accepted = AcceptedBox()

    init(garbageEvery: Double? = nil) throws {
        let listenFD = socket(AF_INET, SOCK_STREAM, 0)
        var address = UDPSocket.makeAddress(host: "127.0.0.1", port: 0)!
        _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(listenFD, 4)
        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listenFD, $0, &length) } }
        fd = listenFD
        port = UInt16(bigEndian: bound.sin_port)
        let box = accepted
        Thread {
            while true {
                let client = accept(listenFD, nil, nil)
                if client < 0 { return }
                box.add(client)
                if let garbageEvery {
                    Thread {
                        let line = Array("not json at all\n".utf8)
                        while write(client, line, line.count) > 0 { usleep(useconds_t(garbageEvery * 1_000_000)) }
                    }.start()
                }
            }
        }.start()
    }

    func close() {
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
        accepted.closeAll()
    }

    final class AcceptedBox: @unchecked Sendable {
        private let lock = NSLock()
        private var fds: [Int32] = []
        func add(_ fd: Int32) { lock.withLock { fds.append(fd) } }
        func closeAll() { lock.withLock { fds.forEach { Darwin.close($0) }; fds.removeAll() } }
    }
}

/// 재현 가능한 의사 난수(SplitMix64).
struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// -1...1 범위 Float(하위 비트까지 무작위라 비트 일치 검사가 의미 있음).
    mutating func nextAudioSample() -> Float {
        Float(Double(next() >> 11) / Double(1 << 53) * 2 - 1)
    }
}

/// 조건이 값이 될 때까지 기다립니다.
@discardableResult
func waitFor<T>(_ what: String, timeout: TimeInterval = 2, _ probe: @escaping () -> T?) async throws -> T {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if let value = probe() { return value }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    if let value = probe() { return value }
    throw NDBusError("timed out waiting for \(what)")
}
