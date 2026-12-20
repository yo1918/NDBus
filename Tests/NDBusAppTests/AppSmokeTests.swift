import AppKit
import XCTest
@testable import NDBusApp

final class AppSmokeTests: XCTestCase {
    func testAppTargetLinks() {
        XCTAssertEqual(NDBusAppInfo.name, "NDBus")
        XCTAssertEqual(NDBusAppInfo.bundleIdentifier, "com.ndbus.app")
    }

    @MainActor
    func testOfficialAppIconLoadsAndGeneratesAllIconsetSizes() throws {
        let master = try XCTUnwrap(AppIcon.loadMasterImage(), "AppIcon.png must load from bundle resources")
        XCTAssertGreaterThanOrEqual(master.size.width, 512)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ndbus-icon-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try AppIcon.writeIconset(to: dir)

        let expected: [(String, Int)] = [
            ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
        ]
        for (fileName, pixels) in expected {
            let fileURL = dir.appendingPathComponent(fileName)
            let data = try Data(contentsOf: fileURL)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: data), "Invalid PNG for \(fileName)")
            XCTAssertEqual(rep.pixelsWide, pixels, fileName)
            XCTAssertEqual(rep.pixelsHigh, pixels, fileName)
            XCTAssertTrue(rep.hasAlpha, "\(fileName) must preserve transparency")
        }
    }

    @MainActor
    func testDMGBackgroundGeneratesRetinaAndStandardPNGs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ndbus-dmg-bg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        try DMGBackground.write(to: dir)

        let stdData = try Data(contentsOf: dir.appendingPathComponent("dmg-bg.png"))
        let stdRep = try XCTUnwrap(NSBitmapImageRep(data: stdData))
        XCTAssertEqual(stdRep.pixelsWide, 660)
        XCTAssertEqual(stdRep.pixelsHigh, 420)
        XCTAssertEqual(stdRep.size.width, 660, accuracy: 0.5)
        XCTAssertEqual(stdRep.size.height, 420, accuracy: 0.5)

        let hiData = try Data(contentsOf: dir.appendingPathComponent("dmg-bg@2x.png"))
        let hiRep = try XCTUnwrap(NSBitmapImageRep(data: hiData))
        XCTAssertEqual(hiRep.pixelsWide, 1320)
        XCTAssertEqual(hiRep.pixelsHigh, 840)
        XCTAssertEqual(hiRep.size.width, 660, accuracy: 0.5)
        XCTAssertEqual(hiRep.size.height, 420, accuracy: 0.5)
    }
}
