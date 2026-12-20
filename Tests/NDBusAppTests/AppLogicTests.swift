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

    func testConnectionWording() {
        XCTAssertEqual(Wording.connection(role: .controller, masterEnabled: true, connected: true, rtt: 0.6, peerName: "Mac mini", l10n: en),
                       "Connected to Mac mini · 0.6 ms")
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
        XCTAssertEqual(VirtualMicBadge.make(backend: "blackHole", isReady: true), .blackHole)
        XCTAssertEqual(VirtualMicBadge.make(backend: "none", isReady: false), .missing)
        XCTAssertEqual(VirtualMicBadge.make(backend: "halDriver", isReady: false), .missing)
        XCTAssertEqual(Wording.virtualMic(.ndbusMic, l10n: en), "NDBus Mic Ready")
        XCTAssertEqual(Wording.virtualMic(.blackHole, streaming: true, l10n: en), "BlackHole 2ch Ready · Receiving")
        XCTAssertEqual(Wording.virtualMic(.missing, streaming: true, l10n: ko), "가상 마이크 미설치")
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
