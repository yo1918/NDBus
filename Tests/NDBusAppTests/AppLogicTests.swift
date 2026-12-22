import XCTest
import NDBusCore
@testable import NDBusApp

final class AppLogicTests: XCTestCase {
    private let en = L10n(languageOverride: "en")
    private let ko = L10n(languageOverride: "ko")

    func testMenuBarShowsOnOffAndWaiting() {
        XCTAssertEqual(MenuBarStatus.make(masterEnabled: true, peerConnected: true, l10n: en),
                       MenuBarStatus(symbol: "waveform.circle.fill", text: "ON"))
        XCTAssertEqual(MenuBarStatus.make(masterEnabled: true, peerConnected: false, l10n: en),
                       MenuBarStatus(symbol: "waveform.badge.exclamationmark", text: "Wait"))
        XCTAssertEqual(MenuBarStatus.make(masterEnabled: true, peerConnected: false, l10n: ko),
                       MenuBarStatus(symbol: "waveform.badge.exclamationmark", text: "대기"))
        XCTAssertEqual(MenuBarStatus.make(masterEnabled: false, peerConnected: true, l10n: en),
                       MenuBarStatus(symbol: "waveform.slash", text: "OFF"))
        XCTAssertEqual(MenuBarStatus.make(masterEnabled: false, peerConnected: false, l10n: en).text, "OFF")
    }

    func testMenuBarShowsLiveSampleRateWhenEnabledAndConnected() {
        XCTAssertEqual(
            MenuBarStatus.make(masterEnabled: true, peerConnected: true, sampleRateHz: 96_000, showSampleRate: true, l10n: en),
            MenuBarStatus(symbol: "waveform.circle.fill", text: "96 kHz")
        )
        XCTAssertEqual(
            MenuBarStatus.make(masterEnabled: true, peerConnected: true, sampleRateHz: 44_100, showSampleRate: true, l10n: ko),
            MenuBarStatus(symbol: "waveform.circle.fill", text: "44.1 kHz")
        )
        XCTAssertEqual(
            MenuBarStatus.make(masterEnabled: true, peerConnected: true, sampleRateHz: 96_000, showSampleRate: false, l10n: en).text,
            "ON"
        )
        XCTAssertEqual(
            MenuBarStatus.make(masterEnabled: true, peerConnected: true, sampleRateHz: nil, showSampleRate: true, l10n: en).text,
            "ON"
        )
        XCTAssertEqual(
            MenuBarStatus.make(masterEnabled: true, peerConnected: false, sampleRateHz: 96_000, showSampleRate: true, l10n: en).text,
            "Wait"
        )
        XCTAssertEqual(
            MenuBarStatus.make(masterEnabled: false, peerConnected: true, sampleRateHz: 96_000, showSampleRate: true, l10n: en).text,
            "OFF"
        )
    }

    func testPeakMeterStateMappingAndFormatting() {
        XCTAssertEqual(PeakMeterState.normalized(-48), 0, accuracy: 1e-6)
        XCTAssertEqual(PeakMeterState.normalized(-90), 0, accuracy: 1e-6)
        XCTAssertEqual(PeakMeterState.normalized(-24), 0.5, accuracy: 1e-6)
        XCTAssertEqual(PeakMeterState.normalized(-12), 0.75, accuracy: 1e-6)
        XCTAssertEqual(PeakMeterState.normalized(0), 1, accuracy: 1e-6)
        XCTAssertEqual(PeakMeterState.formattedDB(-48), "−∞")
        XCTAssertEqual(PeakMeterState.formattedDB(-8.2), "-8.2")
        XCTAssertEqual(PeakMeterState.formattedDB(0), "0.0")
    }

    func testPeakMeterTrackerAttackHoldAndDecay() {
        var tracker = PeakMeterTracker(floorDB: -48, fallRateDBPerSecond: 20, holdDuration: 1.0, holdDecayDBPerSecond: 10)
        // Instant attack to -6.02 dBFS (linear 0.5) on left, -12.04 dBFS (0.25) on right
        let s1 = tracker.update(levels: StereoPeakLevels(left: 0.5, right: 0.25), now: 10.0)
        XCTAssertEqual(s1.leftDB, -6.02, accuracy: 0.1)
        XCTAssertEqual(s1.leftHoldDB, s1.leftDB, accuracy: 0.01)
        XCTAssertEqual(s1.rightDB, -12.04, accuracy: 0.1)

        // 0.5s later with silence: bar falls ~10 dB, hold stays pinned at -6.02 dB
        let s2 = tracker.update(levels: .zero, now: 10.5)
        XCTAssertEqual(s2.leftDB, -16.02, accuracy: 0.15)
        XCTAssertEqual(s2.leftHoldDB, s1.leftDB, accuracy: 0.01)

        // After hold expires (11.0s) and another 0.5s elapses (11.5s): hold decays ~5 dB
        _ = tracker.update(levels: .zero, now: 11.0)
        let s3 = tracker.update(levels: .zero, now: 11.5)
        XCTAssertLessThan(s3.leftHoldDB, s1.leftDB - 4.0)
        XCTAssertGreaterThan(s3.leftHoldDB, s3.leftDB)

        tracker.reset()
        XCTAssertEqual(tracker.state, .zero)
    }

    func testSignalPathWordingAndHUDModes() {
        XCTAssertEqual(Wording.formatCRC32Hex(0x00AB_12EF), "00AB12EF")
        XCTAssertEqual(Wording.formatCRC32Hex(0x62D4_13C4), "62D413C4")
        XCTAssertEqual(Wording.sampleRateNumber(96_000), "96")
        XCTAssertEqual(Wording.sampleRateNumber(44_100), "44.1")
        XCTAssertEqual(Wording.signalGrade(.bitExact, short: false, l10n: en), "Bit-Exact")
        XCTAssertEqual(Wording.signalGrade(.bitExact, short: true, l10n: en), "Bit-Exact")
        XCTAssertEqual(Wording.signalGrade(.bitExact, short: false, l10n: ko), "Bit-Exact")
        XCTAssertEqual(Wording.signalGrade(.processed, l10n: en), "Hi-Res")
        XCTAssertEqual(Wording.signalGrade(.processed, l10n: ko), "Hi-Res")
        XCTAssertEqual(Wording.signalGrade(.degraded, l10n: en), "Alert")
        XCTAssertEqual(Wording.signalGrade(.degraded, l10n: ko), "경고")
        XCTAssertEqual(Wording.signalGrade(.idle, l10n: ko), "대기")
        XCTAssertEqual(Wording.hudModeName(.off, l10n: en), "Off")
        XCTAssertEqual(Wording.hudModeName(.autoToast, l10n: en), "Auto Toast")
        XCTAssertEqual(Wording.hudModeName(.pinned, l10n: ko), "항상 표시")
    }

    func testPanelScrollLayoutClampsOverflowAndKeepsNaturalHeightWhenFitting() {
        let header: CGFloat = 56
        let footer: CGFloat = 76
        let collapsedBody: CGFloat = 698 - header - footer  // 566pt
        let expandedAdvancedBody: CGFloat = 1040 - header - footer // 908pt
        let ultraExpandedBody: CGFloat = 1350 - header - footer    // 1218pt

        // 1. Collapsed panel (~698pt) fits naturally without scrolling on 850 / 1080 / 1440pt screens
        for screenHeight: CGFloat in [850, 1080, 1440] {
            let maxPanel = PanelScrollLayout.maxPanelHeight(screenVisibleHeight: screenHeight)
            let maxBody = PanelScrollLayout.maxBodyHeight(maxPanelHeight: maxPanel, headerHeight: header, footerHeight: footer)
            let resolved = PanelScrollLayout.resolvedBodyHeight(contentHeight: collapsedBody, maxBodyHeight: maxBody)
            XCTAssertFalse(resolved.isOverflowing, "collapsed panel should fit on \(screenHeight)pt screen")
            XCTAssertEqual(resolved.height, collapsedBody)
            XCTAssertGreaterThanOrEqual(maxBody, 220)
        }

        // 2. Expanded Advanced (~1040pt) overflows safely on 850 / 900 / 1000pt laptop screens
        for screenHeight: CGFloat in [850, 900, 1000] {
            let maxPanel = PanelScrollLayout.maxPanelHeight(screenVisibleHeight: screenHeight)
            let maxBody = PanelScrollLayout.maxBodyHeight(maxPanelHeight: maxPanel, headerHeight: header, footerHeight: footer)
            let resolved = PanelScrollLayout.resolvedBodyHeight(contentHeight: expandedAdvancedBody, maxBodyHeight: maxBody)
            XCTAssertTrue(resolved.isOverflowing, "expanded advanced should scroll on \(screenHeight)pt screen")
            XCTAssertEqual(resolved.height, maxBody)
            XCTAssertLessThanOrEqual(resolved.height + header + footer, maxPanel)
            XCTAssertGreaterThanOrEqual(maxBody, 220)
        }

        // 3. Large 1440pt display: 1040pt fits without scrolling, 1350pt clamps and scrolls
        let largeMaxPanel = PanelScrollLayout.maxPanelHeight(screenVisibleHeight: 1440)
        let largeMaxBody = PanelScrollLayout.maxBodyHeight(maxPanelHeight: largeMaxPanel, headerHeight: header, footerHeight: footer)
        let largeExpanded = PanelScrollLayout.resolvedBodyHeight(contentHeight: expandedAdvancedBody, maxBodyHeight: largeMaxBody)
        XCTAssertFalse(largeExpanded.isOverflowing)
        XCTAssertEqual(largeExpanded.height, expandedAdvancedBody)

        let largeUltra = PanelScrollLayout.resolvedBodyHeight(contentHeight: ultraExpandedBody, maxBodyHeight: largeMaxBody)
        XCTAssertTrue(largeUltra.isOverflowing)
        XCTAssertEqual(largeUltra.height, largeMaxBody)

        // 4. Tiny screen guard floors
        let tinyMaxPanel = PanelScrollLayout.maxPanelHeight(screenVisibleHeight: 300)
        XCTAssertEqual(tinyMaxPanel, 440)
        let tinyMaxBody = PanelScrollLayout.maxBodyHeight(maxPanelHeight: 300, headerHeight: 120, footerHeight: 120)
        XCTAssertEqual(tinyMaxBody, 220)
    }

    func testCrystalWaveformMotionDetectionAmplitudesAndSmoothing() {
        // Silent / idle gating
        XCTAssertFalse(CrystalWaveformMotion.isPlayingAudio(isActive: false, peakMeter: PeakMeterState(leftDB: -6, rightDB: -6, leftHoldDB: -6, rightHoldDB: -6)))
        XCTAssertFalse(CrystalWaveformMotion.isPlayingAudio(isActive: true, peakMeter: .zero))
        XCTAssertFalse(CrystalWaveformMotion.isPlayingAudio(isActive: true, peakMeter: PeakMeterState(leftDB: -47.8, rightDB: -48, leftHoldDB: -47.8, rightHoldDB: -48)))
        XCTAssertTrue(CrystalWaveformMotion.isPlayingAudio(isActive: true, peakMeter: PeakMeterState(leftDB: -24, rightDB: -48, leftHoldDB: -24, rightHoldDB: -48)))

        let silentTargets = CrystalWaveformMotion.targetAmplitudes(isActive: true, peakMeter: .zero)
        XCTAssertEqual(silentTargets.primary, 0)
        XCTAssertEqual(silentTargets.secondary, 0)
        XCTAssertEqual(silentTargets.energy, 0)

        // Monotonic increase with audio level
        let quiet = CrystalWaveformMotion.targetAmplitudes(isActive: true, peakMeter: PeakMeterState(leftDB: -36, rightDB: -36, leftHoldDB: -36, rightHoldDB: -36))
        let mid = CrystalWaveformMotion.targetAmplitudes(isActive: true, peakMeter: PeakMeterState(leftDB: -18, rightDB: -18, leftHoldDB: -18, rightHoldDB: -18))
        let loud = CrystalWaveformMotion.targetAmplitudes(isActive: true, peakMeter: PeakMeterState(leftDB: -3, rightDB: -3, leftHoldDB: -3, rightHoldDB: -3))
        XCTAssertLessThan(quiet.energy, mid.energy)
        XCTAssertLessThan(mid.energy, loud.energy)
        XCTAssertLessThan(quiet.primary, mid.primary)
        XCTAssertLessThan(mid.primary, loud.primary)
        XCTAssertLessThan(quiet.secondary, mid.secondary)
        XCTAssertLessThan(mid.secondary, loud.secondary)

        // Fast attack vs slower release + dt clamping
        let attack = CrystalWaveformMotion.smoothStep(current: 0.0, target: 1.0, dt: 0.05)
        let release = CrystalWaveformMotion.smoothStep(current: 1.0, target: 0.0, dt: 0.05)
        XCTAssertGreaterThan(attack, 0.5)            // fast attack (tau=0.045s -> ~0.67)
        XCTAssertGreaterThan(release, 0.75)          // gentle glass release (tau=0.24s -> ~0.81)
        XCTAssertEqual(CrystalWaveformMotion.smoothStep(current: 0.4, target: 1.0, dt: 0.0), 0.4)
        XCTAssertEqual(CrystalWaveformMotion.smoothStep(current: 0.4, target: 1.0, dt: -1.0), 0.4)
        // Clamped dt at 0.1s produces identical step for dt=0.1 and dt=5.0
        XCTAssertEqual(
            CrystalWaveformMotion.smoothStep(current: 0.0, target: 1.0, dt: 0.1),
            CrystalWaveformMotion.smoothStep(current: 0.0, target: 1.0, dt: 5.0),
            accuracy: 1e-9
        )
    }

    func testConnectionWording() {
        XCTAssertEqual(Wording.connection(role: .controller, masterEnabled: true, connected: true, rtt: 0.6, peerName: "Mac mini", l10n: en),
                       "Connected to Mac mini · Link 0.6 ms")
        XCTAssertEqual(Wording.connection(role: .controller, masterEnabled: true, connected: true, rtt: 0.4, peerName: "Mac mini", l10n: ko),
                       "Mac mini 연결됨 · 전송 0.4 ms")
        XCTAssertEqual(Wording.connection(role: .controller, masterEnabled: true, connected: false, rtt: nil, l10n: en),
                       "Looking for Remote Mac...")
        XCTAssertEqual(Wording.connection(role: .controller, masterEnabled: false, connected: true, rtt: 0.6, l10n: en),
                       "Paused (OFF)")
        XCTAssertEqual(Wording.connection(role: .agent, masterEnabled: true, connected: true, rtt: nil, l10n: ko),
                       "메인 맥 연결됨")
    }

    func testQualityLine() {
        let hi = PCMFormat(sampleRate: 96_000, channels: 2)
        XCTAssertEqual(Wording.quality(masterEnabled: true, format: hi, rtt: 0.6, underruns: 0, passthrough: true, l10n: en),
                       "96 kHz · 2ch · 32-bit Float PCM · Bit-Transparent · RTT 0.6 ms · Underruns 0")
        XCTAssertEqual(Wording.quality(masterEnabled: true, format: PCMFormat(sampleRate: 44_100, channels: 2), rtt: nil, underruns: 3, passthrough: false, l10n: en),
                       "44.1 kHz · 2ch · 32-bit Float PCM · Underruns 3")
        XCTAssertEqual(Wording.quality(masterEnabled: true, format: hi, rtt: nil, underruns: nil, passthrough: false, l10n: en),
                       "96 kHz · 2ch · 32-bit Float PCM")
        XCTAssertTrue(Wording.quality(masterEnabled: false, format: hi, rtt: 0.6, underruns: 0, passthrough: true, l10n: en).contains("Paused"))
        XCTAssertEqual(Wording.quality(masterEnabled: true, format: nil, rtt: nil, underruns: 0, passthrough: false, l10n: en),
                       "Waiting for connection")
    }

    func testVirtualMicBadge() {
        XCTAssertEqual(VirtualMicBadge.make(backend: "halDriver", isReady: true), .ndbusMic)
        XCTAssertEqual(VirtualMicBadge.make(backend: "unknownBackend", isReady: true), .missing)
        XCTAssertEqual(VirtualMicBadge.make(backend: "none", isReady: false), .missing)
        XCTAssertEqual(VirtualMicBadge.make(backend: "halDriver", isReady: false), .missing)
        XCTAssertEqual(Wording.virtualMic(.ndbusMic, l10n: en), "NDBus Mic Ready")
        XCTAssertEqual(Wording.virtualMic(.ndbusMic, streaming: true, l10n: en), "NDBus Mic Ready · Receiving")
        XCTAssertEqual(Wording.virtualMic(.missing, streaming: true, l10n: ko), "가상 마이크 미설치")
        let guide = Wording.virtualMicGuide(l10n: en)
        XCTAssertTrue(guide.contains("NDBus Mic"))
        XCTAssertFalse(guide.lowercased().contains("blackhole"))
    }

    func testOriginalSoundOnlyAtExactlyOneHundredPercent() {
        var snap = PanelSnapshot()
        snap.volume = 1
        XCTAssertTrue(snap.isOriginalSound)
        snap.volume = 0.9995
        XCTAssertFalse(snap.isOriginalSound)
    }

    func testBufferNames() {
        XCTAssertEqual(Wording.bufferName(.lowLatency, l10n: en), "Low Latency (~4 ms)")
        XCTAssertEqual(Wording.bufferName(.hifiStable, l10n: en), "Hi-Fi Stable (~8 ms)")
        XCTAssertEqual(Wording.bufferName(.lowLatency, l10n: ko), "초저지연 (~4 ms)")
        XCTAssertEqual(Wording.bufferName(.hifiStable, l10n: ko), "안정 Hi-Fi (~8 ms)")
    }

    func testRoleConflictWording() {
        let msg = Wording.roleConflictMessage(peerName: "Alex's MacBook", currentRole: .controller, l10n: en)
        XCTAssertTrue(msg.contains("Alex's MacBook"))
        XCTAssertTrue(msg.contains("Main Mac"))
        XCTAssertTrue(msg.contains("Remote Mac"))
        XCTAssertEqual(Wording.roleConflictSwitchButton(targetRole: .agent, l10n: en), "Switch to Remote Mac")
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ndbus-agent-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testLaunchAgentPlistRunsAtLoadWithoutKeepAlive() throws {
        let dir = try tempDir()
        let agent = FileLaunchAgent(plistURL: dir.appendingPathComponent("LaunchAgents/com.ndbus.app.plist"),
                                    appPath: "/Applications/NDBus.app")
        XCTAssertFalse(agent.isEnabled)
        try agent.disable()

        try agent.enable()
        try agent.enable()
        XCTAssertTrue(agent.isEnabled)
        let data = try Data(contentsOf: agent.plistURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, "com.ndbus.app")
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["KeepAlive"] as? Bool, false)
        XCTAssertEqual(plist["ProgramArguments"] as? [String], ["/usr/bin/open", "-a", "/Applications/NDBus.app"])

        try agent.disable()
        XCTAssertFalse(agent.isEnabled)
    }

    func testLaunchAgentIsOnlyEnabledWhenPlistIsValid() throws {
        let dir = try tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("a.plist")
        let agent = FileLaunchAgent(plistURL: url, appPath: "/Applications/NDBus.app")
        func write(_ dict: [String: Any]) throws {
            try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: url)
        }
        let good: [String: Any] = ["Label": "com.ndbus.app", "ProgramArguments": ["/usr/bin/open"], "RunAtLoad": true, "KeepAlive": false]
        try write(good)
        XCTAssertTrue(agent.isEnabled)

        try Data("not a plist".utf8).write(to: url)
        XCTAssertFalse(agent.isEnabled)
        try write(good.merging(["KeepAlive": true]) { $1 })
        XCTAssertFalse(agent.isEnabled)
        try write(good.merging(["KeepAlive": ["SuccessfulExit": false]]) { $1 })
        XCTAssertFalse(agent.isEnabled)
        try write(good.merging(["RunAtLoad": false]) { $1 })
        XCTAssertFalse(agent.isEnabled)
        try write(good.merging(["Label": "other"]) { $1 })
        XCTAssertFalse(agent.isEnabled)
        try write(good.merging(["ProgramArguments": [String]()]) { $1 })
        XCTAssertFalse(agent.isEnabled)
    }

    func testLaunchAgentTalksToLaunchctlThroughInjectedRunner() throws {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [[String]] = []
            func add(_ call: [String]) { lock.withLock { items.append(call) } }
            var calls: [[String]] { lock.withLock { items } }
        }
        let recorder = Recorder()
        let dir = try tempDir()
        let url = dir.appendingPathComponent("a.plist")
        let agent = FileLaunchAgent(plistURL: url, appPath: "/Applications/NDBus.app") { exe, args in
            recorder.add([exe] + args)
            return 0
        }
        try agent.enable()
        let verbs = recorder.calls.map { $0[1] }
        XCTAssertEqual(verbs, ["bootout", "bootstrap"])
        XCTAssertEqual(recorder.calls[1].last, url.path)
        XCTAssertTrue(recorder.calls[1][2].hasPrefix("gui/"))
        try agent.disable()
        XCTAssertEqual(recorder.calls.last?[1], "bootout")
        XCTAssertFalse(agent.isEnabled)
    }

    func testSandboxPathsFollowEnvironmentOnlyWhenSet() {
        if ProcessInfo.processInfo.environment["NDBUS_HOME"] == nil {
            XCTAssertEqual(AppPaths.launchAgentURL, FileLaunchAgent.defaultPlistURL)
            XCTAssertEqual(AppPaths.configURL, NDBusConfigStore.defaultFileURL)
        }
    }
}
