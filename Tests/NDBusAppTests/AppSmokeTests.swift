import AppKit
import SwiftUI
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

    @MainActor
    func testPanelViewPassZeroFittingSizeNeverCollapsesWithoutRunLoopWait() {
        _ = NSApplication.shared

        // 1. controllerOn (default scrollable: true, no RunLoop.run!)
        let ctrlModel = AppModel.preview(PreviewScene.controllerOn.snapshot(languageOverride: "ko"))
        let ctrlHost = NSHostingView(rootView: PanelView(model: ctrlModel, scrollable: true, maxPanelHeightOverride: 1269))
        let ctrlSize = ctrlHost.fittingSize
        XCTAssertGreaterThanOrEqual(ctrlSize.width, 390, "controllerOn Pass-0 width: \(ctrlSize)")
        XCTAssertGreaterThanOrEqual(ctrlSize.height, 500, "controllerOn Pass-0 height collapsed: \(ctrlSize)")

        // 2. controllerOn with advancedOpen: true on 1410pt screen (maxPanelHeight = 1269)
        let advLargeHost = NSHostingView(
            rootView: PanelView(model: ctrlModel, advancedOpen: true, scrollable: true, maxPanelHeightOverride: 1269)
        )
        let advLargeSize = advLargeHost.fittingSize
        XCTAssertGreaterThanOrEqual(advLargeSize.height, 850, "advancedOpen (1269) Pass-0 height too small: \(advLargeSize)")
        XCTAssertLessThanOrEqual(advLargeSize.height, 1269, "advancedOpen (1269) Pass-0 height exceeded max: \(advLargeSize)")

        // 3. controllerOn with advancedOpen: true clamped to 760pt
        let advClampedHost = NSHostingView(
            rootView: PanelView(model: ctrlModel, advancedOpen: true, scrollable: true, maxPanelHeightOverride: 760)
        )
        let advClampedSize = advClampedHost.fittingSize
        XCTAssertGreaterThanOrEqual(advClampedSize.height, 700, "advancedOpen (760) Pass-0 height too small: \(advClampedSize)")
        XCTAssertLessThanOrEqual(advClampedSize.height, 765, "advancedOpen (760) Pass-0 height exceeded clamp: \(advClampedSize)")

        // 4. agent (default scrollable: true)
        let agentModel = AppModel.preview(PreviewScene.agent.snapshot(languageOverride: "ko"))
        let agentHost = NSHostingView(rootView: PanelView(model: agentModel, scrollable: true))
        let agentSize = agentHost.fittingSize
        XCTAssertGreaterThanOrEqual(agentSize.height, 260, "agent Pass-0 height collapsed: \(agentSize)")

        print("PASS0_MEASURED controllerOn=\(ctrlSize) adv1269=\(advLargeSize) adv760=\(advClampedSize) agent=\(agentSize)")
    }

    @MainActor
    func testMenuBarPanelFrameAnchorsTopClampsHorizontallyAndResizesDownward() {
        let screen = NSRect(x: 0, y: 0, width: 2560, height: 1410)

        // Centered button below menu bar: top edge anchored at buttonRect.minY - 6
        let midButton = NSRect(x: 1200, y: 1410, width: 80, height: 24)
        let midFrame = MenuBarPanelController.panelFrame(
            buttonRect: midButton,
            panelSize: CGSize(width: 392, height: 700),
            screenVisibleFrame: screen
        )
        XCTAssertEqual(midFrame.maxY, 1404, accuracy: 0.5)
        XCTAssertEqual(midFrame.midX, midButton.midX, accuracy: 1.0)
        XCTAssertEqual(midFrame.height, 700, accuracy: 0.5)

        // Right-edge status item near corner: horizontally clamped with 8pt trailing margin
        let rightButton = NSRect(x: 2490, y: 1410, width: 60, height: 24)
        let rightFrame = MenuBarPanelController.panelFrame(
            buttonRect: rightButton,
            panelSize: CGSize(width: 392, height: 700),
            screenVisibleFrame: screen
        )
        XCTAssertEqual(rightFrame.maxX, screen.maxX - 8, accuracy: 0.5)
        XCTAssertEqual(rightFrame.maxY, 1404, accuracy: 0.5)

        // Left-edge status item: horizontally clamped with 8pt leading margin
        let leftButton = NSRect(x: 10, y: 1410, width: 40, height: 24)
        let leftFrame = MenuBarPanelController.panelFrame(
            buttonRect: leftButton,
            panelSize: CGSize(width: 392, height: 700),
            screenVisibleFrame: screen
        )
        XCTAssertEqual(leftFrame.minX, screen.minX + 8, accuracy: 0.5)

        // Downward resize when opening Advanced: maxY stays pinned, originY moves down, capped at maxPanelHeight
        let expanded = MenuBarPanelController.resizedFrame(
            currentFrame: rightFrame,
            newSize: CGSize(width: 392, height: 1040),
            screenVisibleFrame: screen
        )
        XCTAssertEqual(expanded.maxY, rightFrame.maxY, accuracy: 0.5)
        XCTAssertEqual(expanded.height, 1040, accuracy: 0.5)
        XCTAssertEqual(expanded.origin.y, rightFrame.maxY - 1040, accuracy: 0.5)

        let overMax = MenuBarPanelController.resizedFrame(
            currentFrame: rightFrame,
            newSize: CGSize(width: 392, height: 1800),
            screenVisibleFrame: screen
        )
        let expectedCap = PanelScrollLayout.maxPanelHeight(screenVisibleHeight: screen.height)
        XCTAssertEqual(overMax.maxY, rightFrame.maxY, accuracy: 0.5)
        XCTAssertEqual(overMax.height, expectedCap, accuracy: 0.5)
    }
}
