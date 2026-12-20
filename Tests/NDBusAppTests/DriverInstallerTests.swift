import Foundation
import XCTest
@testable import NDBusApp

private final class CallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ value: String) { lock.withLock { items.append(value) } }
    var values: [String] { lock.withLock { items } }
}

final class DriverInstallerTests: XCTestCase {
    private static let fakeDriver = URL(fileURLWithPath: "/Applications/NDBus Audio's \"App\".app/Contents/Resources/NDBusMic.driver")
    private static let fakeScript = URL(fileURLWithPath: "/Applications/NDBus Audio's \"App\".app/Contents/Resources/install-driver.sh")

    func testShellAndAppleScriptEscaping() {
        XCTAssertEqual(DriverInstaller.shellQuote("/tmp/a'b"), "'/tmp/a'\\''b'")
        XCTAssertEqual(DriverInstaller.appleScriptString("a\\b\"c"), "\"a\\\\b\\\"c\"")

        let script = DriverInstaller.privilegedInstallAppleScript(
            driverPath: Self.fakeDriver.path,
            scriptPath: Self.fakeScript.path,
            languageCode: "ko"
        )
        XCTAssertTrue(script.hasPrefix("do shell script \""))
        XCTAssertTrue(script.hasSuffix("\" with administrator privileges"))
        XCTAssertTrue(script.contains("NDBUS_LANG='ko'"))
        XCTAssertTrue(script.contains("\\\"App\\\""))
        XCTAssertTrue(script.contains("'\\\\''s"), script)
    }

    func testReturnsMissingBundleWhenDriverOrScriptAbsent() {
        let driver = Self.fakeDriver
        let script = Self.fakeScript
        let missingDriver = DriverInstaller(
            runCommand: { _, _ in (0, "") },
            driverURLProvider: { nil },
            scriptURLProvider: { script }
        )
        XCTAssertFalse(missingDriver.canInstall)
        XCTAssertEqual(missingDriver.install(languageCode: "en"), .missingBundle)

        let missingScript = DriverInstaller(
            runCommand: { _, _ in (0, "") },
            driverURLProvider: { driver },
            scriptURLProvider: { nil }
        )
        XCTAssertFalse(missingScript.canInstall)
        XCTAssertEqual(missingScript.install(languageCode: "en"), .missingBundle)
    }

    func testRejectsInvalidSignatureWithoutRunningOsascript() {
        let driver = Self.fakeDriver
        let script = Self.fakeScript
        let recorder = CallRecorder()
        let installer = DriverInstaller(
            runCommand: { exe, _ in
                recorder.append(exe)
                return (1, "code has no resources but signature indicates they must be present")
            },
            driverURLProvider: { driver },
            scriptURLProvider: { script }
        )
        XCTAssertEqual(installer.install(languageCode: "en"), .invalidSignature)
        XCTAssertEqual(recorder.values, ["/usr/bin/codesign"])
    }

    func testInstallOutcomesForSuccessCancelAndFailure() {
        let driver = Self.fakeDriver
        let script = Self.fakeScript
        let ok = DriverInstaller(
            runCommand: { exe, _ in
                exe == "/usr/bin/codesign" ? (0, "") : (0, "ok")
            },
            driverURLProvider: { driver },
            scriptURLProvider: { script }
        )
        XCTAssertEqual(ok.install(languageCode: "en"), .installed)

        let cancelled = DriverInstaller(
            runCommand: { exe, _ in
                exe == "/usr/bin/codesign" ? (0, "") : (1, "execution error: User canceled. (-128)")
            },
            driverURLProvider: { driver },
            scriptURLProvider: { script }
        )
        XCTAssertEqual(cancelled.install(languageCode: "en"), .cancelled)

        let failed = DriverInstaller(
            runCommand: { exe, _ in
                exe == "/usr/bin/codesign" ? (0, "") : (1, "permission denied")
            },
            driverURLProvider: { driver },
            scriptURLProvider: { script }
        )
        XCTAssertEqual(failed.install(languageCode: "en"), .failed("permission denied"))
    }
}
