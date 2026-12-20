import Foundation
import XCTest
@testable import NDBusCore

final class StreamChecksumTests: XCTestCase {
    func testIEEECRC32MatchesStandardVector() {
        let input = Array("123456789".utf8)
        let crc = input.withUnsafeBytes { IEEECRC32.checksum(bytes: $0) }
        XCTAssertEqual(crc, 0xCBF4_3926)

        // Incremental update must match single-shot checksum.
        var running = IEEECRC32.initial
        input[0..<4].withUnsafeBytes { running = IEEECRC32.update(running, bytes: $0) }
        input[4..<9].withUnsafeBytes { running = IEEECRC32.update(running, bytes: $0) }
        XCTAssertEqual(IEEECRC32.finalize(running), 0xCBF4_3926)
    }

    func testAccumulatorEmitsFirstWindowImmediatelyAndNextWindowAtStride() {
        let acc = StreamChecksumAccumulator(route: .remoteOutputToLocal, windowFrames: 4_096, windowStride: 32_768)
        let totalFrames = 40_000
        let channels = 2
        let samples = makeDeterministicSamples(frames: totalFrames, channels: channels)

        var emitted: [StreamChecksum] = []
        let packetSize = 128
        var frame = 0
        samples.withUnsafeBufferPointer { buf in
            while frame < totalFrames {
                let count = min(packetSize, totalFrames - frame)
                if let checksum = acc.process(
                    streamID: 7,
                    isDiscontinuity: frame == 0,
                    streamFrame: UInt64(frame),
                    samples: buf.baseAddress! + frame * channels,
                    frameCount: count,
                    channels: channels
                ) {
                    emitted.append(checksum)
                }
                frame += count
            }
        }

        XCTAssertEqual(emitted.count, 2)
        XCTAssertEqual(emitted[0].startFrame, 0)
        XCTAssertEqual(emitted[0].frameCount, 4_096)
        XCTAssertEqual(emitted[0].streamID, 7)
        XCTAssertEqual(emitted[0].route, .remoteOutputToLocal)

        XCTAssertEqual(emitted[1].startFrame, 32_768)
        XCTAssertEqual(emitted[1].frameCount, 4_096)

        // Verify exact CRC32 against direct contiguous slice computation.
        let expected0 = sliceCRC32(samples, startFrame: 0, frameCount: 4_096, channels: channels)
        let expected1 = sliceCRC32(samples, startFrame: 32_768, frameCount: 4_096, channels: channels)
        XCTAssertEqual(emitted[0].crc32, expected0)
        XCTAssertEqual(emitted[1].crc32, expected1)
    }

    func testAccumulatorMatchesContiguousCRC32WhenPacketsSplitAcrossWindowBoundaries() {
        let acc = StreamChecksumAccumulator(route: .remoteOutputToLocal, windowFrames: 4_096, windowStride: 32_768)
        let totalFrames = 40_000
        let channels = 2
        let samples = makeDeterministicSamples(frames: totalFrames, channels: channels)

        // Odd prime packet sizes intentionally cross both start (32768) and end (4096, 36864) boundaries.
        let packetSizes = [131, 97, 173, 53, 181]
        var emitted: [StreamChecksum] = []
        var frame = 0
        var step = 0
        samples.withUnsafeBufferPointer { buf in
            while frame < totalFrames {
                let count = min(packetSizes[step % packetSizes.count], totalFrames - frame)
                step += 1
                if let checksum = acc.process(
                    streamID: 19,
                    isDiscontinuity: frame == 0,
                    streamFrame: UInt64(frame),
                    samples: buf.baseAddress! + frame * channels,
                    frameCount: count,
                    channels: channels
                ) {
                    emitted.append(checksum)
                }
                frame += count
            }
        }

        XCTAssertEqual(emitted.count, 2)
        XCTAssertEqual(emitted[0].startFrame, 0)
        XCTAssertEqual(emitted[0].crc32, sliceCRC32(samples, startFrame: 0, frameCount: 4_096, channels: channels))
        XCTAssertEqual(emitted[1].startFrame, 32_768)
        XCTAssertEqual(emitted[1].crc32, sliceCRC32(samples, startFrame: 32_768, frameCount: 4_096, channels: channels))
    }

    func testAccumulatorDiscardsPartialWindowOnGapStreamIDChangeOrDiscontinuityAndResyncs() {
        let acc = StreamChecksumAccumulator(route: .remoteOutputToLocal, windowFrames: 4_096, windowStride: 32_768)
        let totalFrames = 75_000
        let channels = 2
        let samples = makeDeterministicSamples(frames: totalFrames, channels: channels)

        var emitted: [StreamChecksum] = []
        samples.withUnsafeBufferPointer { buf in
            // 1) Feed partial window [0, 2048), then introduce a gap skipping [2048, 2560).
            for start in stride(from: 0, to: 2_048, by: 128) {
                if let c = acc.process(streamID: 1, isDiscontinuity: start == 0, streamFrame: UInt64(start),
                                       samples: buf.baseAddress! + start * channels, frameCount: 128, channels: channels) {
                    emitted.append(c)
                }
            }
            XCTAssertTrue(emitted.isEmpty)

            // Resume after gap at 2560 through 40_000 → partial [0, 4096) discarded, resyncs cleanly at 32768!
            for start in stride(from: 2_560, to: 40_000, by: 128) {
                if let c = acc.process(streamID: 1, isDiscontinuity: false, streamFrame: UInt64(start),
                                       samples: buf.baseAddress! + start * channels, frameCount: 128, channels: channels) {
                    emitted.append(c)
                }
            }
            XCTAssertEqual(emitted.count, 1)
            XCTAssertEqual(emitted[0].startFrame, 32_768)
            XCTAssertEqual(emitted[0].crc32, sliceCRC32(samples, startFrame: 32_768, frameCount: 4_096, channels: channels))

            // 2) Start window [65536, 65536 + 1024), then hit discontinuity flag → discarded.
            for start in stride(from: 65_536, to: 66_560, by: 128) {
                _ = acc.process(streamID: 1, isDiscontinuity: false, streamFrame: UInt64(start),
                                samples: buf.baseAddress! + start * channels, frameCount: 128, channels: channels)
            }
            for start in stride(from: 66_560, to: 70_000, by: 128) {
                if let c = acc.process(streamID: 1, isDiscontinuity: start == 66_560, streamFrame: UInt64(start),
                                       samples: buf.baseAddress! + start * channels, frameCount: 128, channels: channels) {
                    emitted.append(c)
                }
            }
            XCTAssertEqual(emitted.count, 1, "partial window broken by discontinuity must not emit")

            // 3) Switch streamID to 2 starting at frame 0 → immediately accumulates and emits [0, 4096) for streamID 2.
            for start in stride(from: 0, to: 4_096, by: 128) {
                if let c = acc.process(streamID: 2, isDiscontinuity: start == 0, streamFrame: UInt64(start),
                                       samples: buf.baseAddress! + start * channels, frameCount: 128, channels: channels) {
                    emitted.append(c)
                }
            }
        }

        XCTAssertEqual(emitted.count, 2)
        XCTAssertEqual(emitted[1].streamID, 2)
        XCTAssertEqual(emitted[1].startFrame, 0)
        XCTAssertEqual(emitted[1].crc32, sliceCRC32(samples, startFrame: 0, frameCount: 4_096, channels: channels))
    }

    func testVerifierMatchesOutOfOrderDetectsSingleBitFlipAndEnforcesEvictionCap() {
        let verifier = StreamChecksumVerifier(maxPending: 16)
        let channels = 2
        var samples = makeDeterministicSamples(frames: 4_096, channels: channels)
        let cleanCRC = sliceCRC32(samples, startFrame: 0, frameCount: 4_096, channels: channels)

        // 1) Local arrives before remote
        let w0 = StreamChecksum(route: .remoteOutputToLocal, streamID: 1, startFrame: 0, frameCount: 4_096, crc32: cleanCRC)
        verifier.recordLocal(w0, nowMs: 1_000)
        XCTAssertEqual(verifier.status.verifiedWindows, 0)
        verifier.recordRemote(w0, nowMs: 1_050)
        XCTAssertEqual(verifier.status.verifiedWindows, 1)
        XCTAssertEqual(verifier.status.mismatchedWindows, 0)
        XCTAssertEqual(verifier.status.lastVerifiedCRC32, cleanCRC)
        XCTAssertEqual(verifier.status.lastVerifiedAtMs, 1_050)
        XCTAssertTrue(verifier.status.isRecentlyVerified(nowMs: 5_000))
        XCTAssertFalse(verifier.status.isRecentlyVerified(nowMs: 6_051))
        // Unsigned underflow guard: nowMs < lastVerifiedAtMs returns false safely
        XCTAssertFalse(verifier.status.isRecentlyVerified(nowMs: 500))

        // 2) Remote arrives before local
        let w1 = StreamChecksum(route: .remoteOutputToLocal, streamID: 1, startFrame: 32_768, frameCount: 4_096, crc32: cleanCRC)
        verifier.recordRemote(w1, nowMs: 2_000)
        verifier.recordLocal(w1, nowMs: 2_010)
        XCTAssertEqual(verifier.status.verifiedWindows, 2)

        // 3) Single-bit flip in 1 sample produces a different CRC32 and is detected as a mismatch
        let flippedBits = samples[1_234].bitPattern ^ 1
        samples[1_234] = Float(bitPattern: flippedBits)
        let corruptedCRC = sliceCRC32(samples, startFrame: 0, frameCount: 4_096, channels: channels)
        XCTAssertNotEqual(cleanCRC, corruptedCRC)

        let remoteW2 = StreamChecksum(route: .remoteOutputToLocal, streamID: 1, startFrame: 65_536, frameCount: 4_096, crc32: cleanCRC)
        let localW2 = StreamChecksum(route: .remoteOutputToLocal, streamID: 1, startFrame: 65_536, frameCount: 4_096, crc32: corruptedCRC)
        verifier.recordRemote(remoteW2, nowMs: 3_000)
        verifier.recordLocal(localW2, nowMs: 3_020)
        XCTAssertEqual(verifier.status.verifiedWindows, 2)
        XCTAssertEqual(verifier.status.mismatchedWindows, 1)
        XCTAssertEqual(verifier.status.lastMismatchAtMs, 3_020)
        XCTAssertTrue(verifier.status.hasRecentMismatch(nowMs: 4_000))
        XCTAssertFalse(verifier.status.hasRecentMismatch(nowMs: 9_000))
        XCTAssertFalse(verifier.status.hasRecentMismatch(nowMs: 1_000))

        // 4) Eviction cap: push 20 unmatched remote windows; oldest 4 are evicted, count stays <= 16.
        for i in 0..<20 {
            let entry = StreamChecksum(route: .remoteOutputToLocal, streamID: 9, startFrame: UInt64(i) * 32_768, frameCount: 4_096, crc32: UInt32(i + 1))
            verifier.recordRemote(entry, nowMs: 4_000 + UInt64(i))
        }
        XCTAssertEqual(verifier.pendingRemoteCount, 16)

        // Entry 0 was evicted so recording local for entry 0 does not verify; entry 19 is still present and verifies.
        let evicted = StreamChecksum(route: .remoteOutputToLocal, streamID: 9, startFrame: 0, frameCount: 4_096, crc32: 1)
        verifier.recordLocal(evicted, nowMs: 4_100)
        XCTAssertEqual(verifier.status.verifiedWindows, 2)

        let retained = StreamChecksum(route: .remoteOutputToLocal, streamID: 9, startFrame: 19 * 32_768, frameCount: 4_096, crc32: 20)
        verifier.recordLocal(retained, nowMs: 4_110)
        XCTAssertEqual(verifier.status.verifiedWindows, 3)

        // 5) Reset clears everything
        verifier.reset()
        XCTAssertEqual(verifier.status, StreamIntegrityStatus())
        XCTAssertEqual(verifier.pendingRemoteCount, 0)
        XCTAssertEqual(verifier.pendingLocalCount, 0)
    }

    func testLegacyHelloInfoJSONWithoutCapabilitiesDecodesWithNil() throws {
        let id = UUID()
        let json = """
        {
            "nodeID": "\(id.uuidString)",
            "role": "agent",
            "hostName": "LegacyMac",
            "protocolVersion": 1,
            "bridgeAddress": "169.254.1.2"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(HelloInfo.self, from: json)
        XCTAssertEqual(decoded.nodeID, id)
        XCTAssertEqual(decoded.role, .agent)
        XCTAssertEqual(decoded.hostName, "LegacyMac")
        XCTAssertEqual(decoded.protocolVersion, 1)
        XCTAssertEqual(decoded.bridgeAddress, "169.254.1.2")
        XCTAssertNil(decoded.capabilities)

        // Default init advertises checksum-v1
        let modern = HelloInfo(nodeID: id, role: .controller, hostName: "MainMac", bridgeAddress: nil)
        XCTAssertEqual(modern.capabilities, ["checksum-v1"])
    }

    func testLegacyNDBusConfigJSONWithoutNewKeysDecodesWithDefaults() throws {
        let json = """
        {
            "masterEnabled": true,
            "remoteOutputToLocal": true,
            "muteRemoteSpeaker": false,
            "localMicToRemote": false,
            "volume": 1.0,
            "bufferPreset": "hifiStable",
            "sampleRateSync": true
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(NDBusConfig.self, from: json)
        XCTAssertTrue(decoded.showSampleRateInMenuBar)
        XCTAssertEqual(decoded.hudMode, .autoToast)
        XCTAssertTrue(decoded.masterEnabled)
    }

    func testSignalPathBitrateAndGradeRules() {
        XCTAssertEqual(AudioSignalPath.bitrateMbps(sampleRate: 96_000, channels: 2), 6.144, accuracy: 1e-6)
        XCTAssertEqual(AudioSignalPath.bitrateMbps(sampleRate: 48_000, channels: 2), 3.072, accuracy: 1e-6)

        let clean = StreamIntegrityStatus(verifiedWindows: 3, mismatchedWindows: 0, lastVerifiedCRC32: 0x1234, lastVerifiedAtMs: 1_000)
        let mismatched = StreamIntegrityStatus(verifiedWindows: 3, mismatchedWindows: 1, lastVerifiedCRC32: 0x1234, lastVerifiedAtMs: 1_000, lastMismatchAtMs: 1_100)

        XCTAssertEqual(AudioSignalPath.evaluateGrade(
            isActive: false, hasActiveStreamFormat: true, isVolumeBypassed: true, isSampleRateMatched: true,
            isPassthroughActive: true, driftCorrectionPPM: 0, framesLost: 0, underruns: 0, integrity: clean, nowMs: 1_200
        ), .idle)

        XCTAssertEqual(AudioSignalPath.evaluateGrade(
            isActive: true, hasActiveStreamFormat: true, isVolumeBypassed: true, isSampleRateMatched: true,
            isPassthroughActive: true, driftCorrectionPPM: 0, framesLost: 0, underruns: 0, integrity: clean, nowMs: 1_200
        ), .bitExact)

        XCTAssertEqual(AudioSignalPath.evaluateGrade(
            isActive: true, hasActiveStreamFormat: true, isVolumeBypassed: false, isSampleRateMatched: true,
            isPassthroughActive: false, driftCorrectionPPM: 0, framesLost: 0, underruns: 0, integrity: clean, nowMs: 1_200
        ), .processed)

        XCTAssertEqual(AudioSignalPath.evaluateGrade(
            isActive: true, hasActiveStreamFormat: true, isVolumeBypassed: true, isSampleRateMatched: true,
            isPassthroughActive: true, driftCorrectionPPM: 0, framesLost: 0, underruns: 0, integrity: mismatched, nowMs: 1_200
        ), .degraded)

        XCTAssertEqual(AudioSignalPath.evaluateGrade(
            isActive: true, hasActiveStreamFormat: true, isVolumeBypassed: true, isSampleRateMatched: true,
            isPassthroughActive: true, driftCorrectionPPM: 0, framesLost: 0, underruns: 1, integrity: clean, nowMs: 1_200
        ), .degraded)

        // Cumulative startup losses/underruns stay degraded only while hasRecentTransportIssue is true,
        // and auto-heal back to .bitExact once the recency window expires.
        XCTAssertEqual(AudioSignalPath.evaluateGrade(
            isActive: true, hasActiveStreamFormat: true, isVolumeBypassed: true, isSampleRateMatched: true,
            isPassthroughActive: true, driftCorrectionPPM: 0, framesLost: 7_808, underruns: 4,
            integrity: clean, nowMs: 1_200, hasRecentTransportIssue: true
        ), .degraded)

        XCTAssertEqual(AudioSignalPath.evaluateGrade(
            isActive: true, hasActiveStreamFormat: true, isVolumeBypassed: true, isSampleRateMatched: true,
            isPassthroughActive: true, driftCorrectionPPM: 0, framesLost: 7_808, underruns: 4,
            integrity: clean, nowMs: 1_200, hasRecentTransportIssue: false
        ), .bitExact)
    }

    func testTransportIssueTrackerAutoHealsAfterWindowAndHandlesCounterReset() {
        var tracker = TransportIssueTracker(windowMs: NDBusEngine.transportIssueWindowMs)
        let clean = StreamIntegrityStatus(verifiedWindows: 85, mismatchedWindows: 0, lastVerifiedCRC32: 0x022B_B8C5, lastVerifiedAtMs: 10_000)

        // Issue occurs at t = 1_000
        let recentAt1000 = tracker.observe(framesLost: 7_808, underruns: 4, nowMs: 1_000)
        XCTAssertTrue(recentAt1000)
        XCTAssertEqual(AudioSignalPath.evaluateGrade(
            isActive: true, hasActiveStreamFormat: true, isVolumeBypassed: true, isSampleRateMatched: true,
            isPassthroughActive: true, driftCorrectionPPM: 0, framesLost: 7_808, underruns: 4,
            integrity: clean, nowMs: 1_000, hasRecentTransportIssue: recentAt1000
        ), .degraded)

        // Still inside 10s window at t = 10_999 → .degraded
        let recentAt10999 = tracker.observe(framesLost: 7_808, underruns: 4, nowMs: 10_999)
        XCTAssertTrue(recentAt10999)
        XCTAssertEqual(AudioSignalPath.evaluateGrade(
            isActive: true, hasActiveStreamFormat: true, isVolumeBypassed: true, isSampleRateMatched: true,
            isPassthroughActive: true, driftCorrectionPPM: 0, framesLost: 7_808, underruns: 4,
            integrity: clean, nowMs: 10_999, hasRecentTransportIssue: recentAt10999
        ), .degraded)

        // Past 10s window at t = 11_001 → auto-heals to .bitExact while cumulative counters remain intact
        let recentAt11001 = tracker.observe(framesLost: 7_808, underruns: 4, nowMs: 11_001)
        XCTAssertFalse(recentAt11001)
        XCTAssertEqual(AudioSignalPath.evaluateGrade(
            isActive: true, hasActiveStreamFormat: true, isVolumeBypassed: true, isSampleRateMatched: true,
            isPassthroughActive: true, driftCorrectionPPM: 0, framesLost: 7_808, underruns: 4,
            integrity: clean, nowMs: 11_001, hasRecentTransportIssue: recentAt11001
        ), .bitExact)

        // Unsigned underflow safety when nowMs < lastTransportIssueAtMs
        XCTAssertFalse(tracker.hasRecentIssue(nowMs: 500))

        // Counter drop (pipeline rebuild) syncs baseline without triggering a fresh warning
        let afterRebuild = tracker.observe(framesLost: 0, underruns: 0, nowMs: 12_000)
        XCTAssertFalse(afterRebuild)
        XCTAssertEqual(tracker.lastObservedFramesLost, 0)
        XCTAssertEqual(tracker.lastObservedUnderruns, 0)

        // A new underrun after rebuild re-triggers the 10s window
        let newUnderrun = tracker.observe(framesLost: 0, underruns: 1, nowMs: 13_000)
        XCTAssertTrue(newUnderrun)
        XCTAssertEqual(tracker.lastTransportIssueAtMs, 13_000)
    }

    // MARK: Helpers

    private func makeDeterministicSamples(frames: Int, channels: Int) -> [Float] {
        var data = [Float](repeating: 0, count: frames * channels)
        for f in 0..<frames {
            for c in 0..<channels {
                let phase = Double(f) * 0.037 + Double(c) * 1.1
                data[f * channels + c] = Float(sin(phase) * 0.75)
            }
        }
        return data
    }

    private func sliceCRC32(_ samples: [Float], startFrame: Int, frameCount: Int, channels: Int) -> UInt32 {
        let startIdx = startFrame * channels
        let endIdx = (startFrame + frameCount) * channels
        return Array(samples[startIdx..<endIdx]).withUnsafeBytes { IEEECRC32.checksum(bytes: $0) }
    }
}
