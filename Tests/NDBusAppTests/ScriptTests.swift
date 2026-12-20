import XCTest

/// Verifies app/driver build scripts, installer, uninstaller, and release script using temporary directories only.
final class ScriptTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var install: URL { root.appendingPathComponent("Scripts/Install.command") }
    private var uninstall: URL { root.appendingPathComponent("Scripts/Uninstall.command") }
    private var build: URL { root.appendingPathComponent("Scripts/build-app.sh") }
    private var release: URL { root.appendingPathComponent("Scripts/release.sh") }
    private var driverBuild: URL { root.appendingPathComponent("Drivers/NDBusMic/build-driver.sh") }
    private let safe = ["--no-quit-running", "--no-launchctl", "--no-open", "--driver", "no"]

    private func run(_ executable: String, _ args: [String], env: [String: String] = [:], cwd: URL? = nil) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        var mergedEnv = ProcessInfo.processInfo.environment.merging(["NDBUS_LANG": "en"]) { $1 }
        mergedEnv.merge(env) { $1 }
        process.environment = mergedEnv
        process.currentDirectoryURL = cwd
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ndbus-script-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func signedApp(in dir: URL, sign: Bool = true) throws -> URL {
        let app = dir.appendingPathComponent("src/NDBus.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let exe = macOS.appendingPathComponent("NDBus")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exe)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let info: [String: Any] = ["CFBundleIdentifier": "com.ndbus.test", "CFBundleExecutable": "NDBus",
                                   "CFBundleName": "NDBus", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        if sign {
            let result = try run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", app.path])
            XCTAssertEqual(result.status, 0, result.output)
        }
        return app
    }

    private func verify(_ app: URL) throws -> Bool {
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]).status == 0
    }

    private func args(app: URL, apps: URL, agents: URL, extra: [String] = []) -> [String] {
        ["--app", app.path, "--applications-dir", apps.path, "--launch-agents-dir", agents.path] + safe + extra
    }

    func testBuildAppEmbedsDriverAndValidatesSignature() throws {
        let dir = try tempDir()
        let scratch = dir.appendingPathComponent("scratch")
        let buildResult = try run(build.path, ["--configuration", "debug", "--arch", "native", "--scratch-path", scratch.path, "--output", dir.path])
        XCTAssertEqual(buildResult.status, 0, buildResult.output)
        let app = dir.appendingPathComponent("NDBus.app")
        let embeddedDriver = app.appendingPathComponent("Contents/Resources/NDBusMic.driver")
        let embeddedScript = app.appendingPathComponent("Contents/Resources/install-driver.sh")
        let embeddedIconPng = app.appendingPathComponent("Contents/Resources/AppIcon.png")
        let embeddedIcns = app.appendingPathComponent("Contents/Resources/NDBus.icns")
        XCTAssertTrue(FileManager.default.fileExists(atPath: embeddedDriver.path))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: embeddedScript.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: embeddedIconPng.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: embeddedIcns.path))
        let icnsSize = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: embeddedIcns.path)[.size] as? NSNumber)
        XCTAssertGreaterThan(icnsSize.intValue, 0, "NDBus.icns must be non-empty")
        XCTAssertEqual(try run("/usr/bin/codesign", ["--verify", "--strict", embeddedDriver.path]).status, 0)
        XCTAssertTrue(try verify(app))
    }

    func testScriptsAreExecutableAndParse() throws {
        for script in [install, uninstall, build, release, driverBuild] {
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: script.path), "\(script.lastPathComponent) must be executable")
            let result = try run("/bin/bash", ["-n", script.path])
            XCTAssertEqual(result.status, 0, result.output)
        }
    }

    func testInfoPlistHasRequiredKeysAndLocalizations() throws {
        let result = try run(build.path, ["--print-info-plist", "--version", "1.2.3", "--build-number", "42"])
        XCTAssertEqual(result.status, 0, result.output)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(result.output.utf8), format: nil) as? [String: Any])
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "com.ndbus.app")
        XCTAssertEqual(plist["CFBundleName"] as? String, "NDBus")
        XCTAssertEqual(plist["CFBundleDevelopmentRegion"] as? String, "en")
        XCTAssertEqual(plist["CFBundleShortVersionString"] as? String, "1.2.3")
        XCTAssertEqual(plist["CFBundleVersion"] as? String, "42")
        XCTAssertEqual(plist["LSUIElement"] as? Bool, true)
        XCTAssertEqual(plist["LSMinimumSystemVersion"] as? String, "14.2")
        XCTAssertEqual(plist["NSBonjourServices"] as? [String], ["_ndbus._udp"])
        let localizations = try XCTUnwrap(plist["CFBundleLocalizations"] as? [String])
        XCTAssertEqual(localizations.count, 10)
        XCTAssertTrue(localizations.contains("en"))
        XCTAssertTrue(localizations.contains("ko"))
        XCTAssertTrue(localizations.contains("ja"))
        for key in ["NSAudioCaptureUsageDescription", "NSMicrophoneUsageDescription", "NSLocalNetworkUsageDescription"] {
            XCTAssertFalse((plist[key] as? String ?? "").isEmpty, key)
        }
    }

    func testReleaseNotarizeGuardsAgainstAdHocSigning() throws {
        let result = try run(release.path, ["--notarize"])
        XCTAssertEqual(result.status, 2, result.output)
        XCTAssertTrue(result.output.contains("Developer ID"), result.output)
    }

    func testInstallerDryRunChangesNothing() throws {
        let dir = try tempDir()
        let app = try signedApp(in: dir)
        let apps = dir.appendingPathComponent("Applications"), agents = dir.appendingPathComponent("LaunchAgents")
        let result = try run(install.path, ["--dry-run", "--app", app.path, "--applications-dir", apps.path, "--launch-agents-dir", agents.path])
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("dry-run"), result.output)
        XCTAssertTrue(result.output.contains("RunAtLoad=true, KeepAlive=false"), result.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: apps.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: agents.path))
    }

    func testDryRunDoesNotClaimDriverWasInstalled() throws {
        let dir = try tempDir()
        let app = try signedApp(in: dir)
        let copy = dir.appendingPathComponent("Install.command")
        try FileManager.default.copyItem(at: install, to: copy)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("NDBusMic.driver"), withIntermediateDirectories: true)
        let result = try run(copy.path, ["--dry-run", "--driver", "yes", "--app", app.path,
                                         "--applications-dir", dir.appendingPathComponent("A").path,
                                         "--launch-agents-dir", dir.appendingPathComponent("L").path])
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertFalse(result.output.contains("Virtual microphone installed"), result.output)
        XCTAssertTrue(result.output.contains("not executed in dry-run"), result.output)
    }

    func testInstallerInstallsAndUninstallerRemovesCleanly() throws {
        let dir = try tempDir()
        let app = try signedApp(in: dir)
        let apps = dir.appendingPathComponent("Applications")
        let agents = dir.appendingPathComponent("LaunchAgents")
        let configDir = dir.appendingPathComponent("Config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: configDir.appendingPathComponent("config.json"))

        let result = try run(install.path, args(app: app, apps: apps, agents: agents))
        XCTAssertEqual(result.status, 0, result.output)
        let installed = apps.appendingPathComponent("NDBus.app")
        XCTAssertTrue(try verify(installed))

        let plistURL = agents.appendingPathComponent("com.ndbus.app.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["KeepAlive"] as? Bool, false)
        XCTAssertEqual(plist["ProgramArguments"] as? [String], ["/usr/bin/open", "-a", installed.path])

        let removed = try run(uninstall.path, [
            "--applications-dir", apps.path, "--launch-agents-dir", agents.path,
            "--config-dir", configDir.path, "--driver", "no", "--purge-config",
            "--no-quit-running", "--no-launchctl",
        ])
        XCTAssertEqual(removed.status, 0, removed.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: configDir.path))
    }

    func testReinstallReplacesStaleFilesAndKeepsSignatureValid() throws {
        let dir = try tempDir()
        let app = try signedApp(in: dir)
        let apps = dir.appendingPathComponent("Applications"), agents = dir.appendingPathComponent("LaunchAgents")
        XCTAssertEqual(try run(install.path, args(app: app, apps: apps, agents: agents)).status, 0)
        let installed = apps.appendingPathComponent("NDBus.app")
        let stale = installed.appendingPathComponent("Contents/Resources/old-version.txt")
        try FileManager.default.createDirectory(at: stale.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: stale)
        XCTAssertFalse(try verify(installed))

        let result = try run(install.path, args(app: app, apps: apps, agents: agents))
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(try verify(installed))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: apps.path).filter { $0.hasPrefix(".NDBus") }
        XCTAssertEqual(leftovers, [])
    }

    func testInstallerRejectsUnsignedSourceAndKeepsExistingApp() throws {
        let dir = try tempDir()
        let good = try signedApp(in: dir)
        let apps = dir.appendingPathComponent("Applications"), agents = dir.appendingPathComponent("LaunchAgents")
        XCTAssertEqual(try run(install.path, args(app: good, apps: apps, agents: agents)).status, 0)

        let unsignedDir = dir.appendingPathComponent("unsigned")
        try FileManager.default.createDirectory(at: unsignedDir, withIntermediateDirectories: true)
        let unsigned = try signedApp(in: unsignedDir, sign: false)
        let result = try run(install.path, args(app: unsigned, apps: apps, agents: agents))
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.output.contains("signature is invalid"), result.output)
        XCTAssertTrue(try verify(apps.appendingPathComponent("NDBus.app")))
    }

    func testLaunchAgentSurvivesSpecialCharactersInPath() throws {
        let dir = try tempDir()
        let app = try signedApp(in: dir)
        let apps = dir.appendingPathComponent("A&B <x> \"q\"")
        let agents = dir.appendingPathComponent("LaunchAgents")
        let result = try run(install.path, args(app: app, apps: apps, agents: agents))
        XCTAssertEqual(result.status, 0, result.output)
        let data = try Data(contentsOf: agents.appendingPathComponent("com.ndbus.app.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual((plist["ProgramArguments"] as? [String])?.last, apps.appendingPathComponent("NDBus.app").path)
        XCTAssertEqual(try run("/usr/bin/plutil", ["-lint", agents.appendingPathComponent("com.ndbus.app.plist").path]).status, 0)
    }

    func testOpenFailureIsReportedAndExitsNonZero() throws {
        let dir = try tempDir()
        let app = try signedApp(in: dir)
        let apps = dir.appendingPathComponent("Applications"), agents = dir.appendingPathComponent("LaunchAgents")
        let flags = ["--app", app.path, "--applications-dir", apps.path, "--launch-agents-dir", agents.path,
                     "--no-quit-running", "--no-launchctl", "--driver", "no"]
        let result = try run(install.path, flags, env: ["NDBUS_OPEN_CMD": "/usr/bin/false"])
        XCTAssertEqual(result.status, 1, result.output)
        XCTAssertTrue(result.output.contains("Could not open app"), result.output)
        XCTAssertFalse(result.output.contains("Installation complete"), result.output)
        let ok = try run(install.path, flags, env: ["NDBUS_OPEN_CMD": "/usr/bin/true"])
        XCTAssertEqual(ok.status, 0, ok.output)
    }

    func testReinstallRespectsLoginSettingTurnedOff() throws {
        let dir = try tempDir()
        let app = try signedApp(in: dir)
        let apps = dir.appendingPathComponent("Applications"), agents = dir.appendingPathComponent("LaunchAgents")
        let plist = agents.appendingPathComponent("com.ndbus.app.plist")
        XCTAssertEqual(try run(install.path, args(app: app, apps: apps, agents: agents)).status, 0)
        try FileManager.default.removeItem(at: plist)
        XCTAssertEqual(try run(install.path, args(app: app, apps: apps, agents: agents)).status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plist.path))
        XCTAssertEqual(try run(install.path, args(app: app, apps: apps, agents: agents, extra: ["--login", "yes"])).status, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plist.path))
    }

    func testOptionWithoutValueFailsInsteadOfLooping() throws {
        for option in ["--app", "--applications-dir", "--launch-agents-dir", "--driver", "--login"] {
            let result = try run(install.path, [option])
            XCTAssertEqual(result.status, 2, "\(option): \(result.output)")
            XCTAssertTrue(result.output.contains("requires a value"), result.output)
        }
    }

    func testRelativePathsAreWrittenAsAbsolute() throws {
        let dir = try tempDir()
        let app = try signedApp(in: dir)
        let result = try run(install.path, ["--app", app.path, "--applications-dir", "rel/Apps", "--launch-agents-dir", "rel/LA"] + safe, cwd: dir)
        XCTAssertEqual(result.status, 0, result.output)
        let data = try Data(contentsOf: dir.appendingPathComponent("rel/LA/com.ndbus.app.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let path = try XCTUnwrap((plist["ProgramArguments"] as? [String])?.last)
        XCTAssertTrue(path.hasPrefix("/") && path.hasSuffix("rel/Apps/NDBus.app"), path)
    }

    func testInstallerFailsClearlyWithoutApp() throws {
        let dir = try tempDir()
        let result = try run(install.path, ["--dry-run", "--app", dir.appendingPathComponent("none.app").path])
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.output.contains("Could not find NDBus.app"), result.output)
    }

    private func fakeLaunchctlEnv(in dir: URL) throws -> (env: [String: String], log: URL, agents: URL) {
        let home = dir.appendingPathComponent("home")
        let bin = dir.appendingPathComponent("bin")
        let agents = home.appendingPathComponent("Library/LaunchAgents")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".Trash"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let log = dir.appendingPathComponent("launchctl.log")
        let script = bin.appendingPathComponent("launchctl")
        try Data("#!/bin/sh\necho \"$@\" >> \"\(log.path)\"\nexit 0\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let path = bin.path + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")
        return (["HOME": home.path, "PATH": path], log, agents)
    }

    func testNoOpenWritesPlistButDoesNotBootstrapIt() throws {
        let dir = try tempDir()
        let app = try signedApp(in: dir)
        let fake = try fakeLaunchctlEnv(in: dir)
        let apps = dir.appendingPathComponent("Applications")
        let common = ["--app", app.path, "--applications-dir", apps.path, "--launch-agents-dir", fake.agents.path,
                      "--no-quit-running", "--driver", "no", "--login", "yes"]

        let noOpen = try run(install.path, common + ["--no-open"], env: fake.env)
        XCTAssertEqual(noOpen.status, 0, noOpen.output)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fake.agents.appendingPathComponent("com.ndbus.app.plist").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.log.path))

        let withOpen = try run(install.path, common, env: fake.env.merging(["NDBUS_OPEN_CMD": "/usr/bin/true"]) { $1 })
        XCTAssertEqual(withOpen.status, 0, withOpen.output)
        let log = try String(contentsOf: fake.log, encoding: .utf8)
        XCTAssertTrue(log.contains("bootstrap"), log)
    }
}
