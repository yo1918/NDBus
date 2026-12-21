import AppKit
import CoreGraphics
import ImageIO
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

    func testMenuBarToggleStateMachineHandlesClickMonitorsAndResignActiveDebounce() {
        var sm = MenuBarToggleStateMachine()
        let buttonRect = NSRect(x: 1800, y: 1410, width: 76, height: 24)
        let onButton = NSPoint(x: 1838, y: 1422)
        let outside = NSPoint(x: 900, y: 700)

        // 1. Closed -> click opens; Open -> click closes
        XCTAssertEqual(sm.handleStatusItemClick(now: 10.0, isCurrentlyOpen: false, buttonRect: buttonRect, pointer: onButton), .open)
        XCTAssertEqual(sm.handleStatusItemClick(now: 10.2, isCurrentlyOpen: true, buttonRect: buttonRect, pointer: onButton), .close)

        // 2. Open -> globalMouseDown inside status button is ignored, then click cleanly closes
        XCTAssertFalse(sm.handleGlobalMouseDown(now: 11.0, buttonRect: buttonRect, pointer: onButton))
        XCTAssertEqual(sm.handleStatusItemClick(now: 11.05, isCurrentlyOpen: true, buttonRect: buttonRect, pointer: onButton), .close)

        // 3. Open -> resignActive while pointer on button -> closes, click 40ms later ignored, subsequent click opens
        XCTAssertTrue(sm.handleResignActive(now: 12.0, buttonRect: buttonRect, pointer: onButton))
        XCTAssertEqual(sm.handleStatusItemClick(now: 12.04, isCurrentlyOpen: false, buttonRect: buttonRect, pointer: onButton), .ignore)
        XCTAssertEqual(sm.handleStatusItemClick(now: 12.08, isCurrentlyOpen: false, buttonRect: buttonRect, pointer: onButton), .open)

        // 4. Open -> globalMouseDown outside closes; click 80ms later still opens (no false suppression)
        XCTAssertTrue(sm.handleGlobalMouseDown(now: 13.0, buttonRect: buttonRect, pointer: outside))
        XCTAssertEqual(sm.handleStatusItemClick(now: 13.08, isCurrentlyOpen: false, buttonRect: buttonRect, pointer: onButton), .open)

        // 5. Open -> localMouseDown on panel / popup menu / status window is ignored; other app window closes
        XCTAssertFalse(sm.handleLocalMouseDown(isPanel: true, isStatusWindow: false, isPopupMenu: false, buttonRect: buttonRect, pointer: outside))
        XCTAssertFalse(sm.handleLocalMouseDown(isPanel: false, isStatusWindow: false, isPopupMenu: true, buttonRect: buttonRect, pointer: outside))
        XCTAssertFalse(sm.handleLocalMouseDown(isPanel: false, isStatusWindow: true, isPopupMenu: false, buttonRect: buttonRect, pointer: onButton))
        XCTAssertTrue(sm.handleLocalMouseDown(isPanel: false, isStatusWindow: false, isPopupMenu: false, buttonRect: buttonRect, pointer: outside))
    }

    @MainActor
    func testMenuBarPanelControllerRealToggleLifecycleAndResignDebounce() {
        _ = NSApplication.shared
        let model = AppModel.preview(PreviewScene.controllerOn.snapshot(languageOverride: "ko"))
        let controller = MenuBarPanelController()
        defer { controller.detach() }

        controller.attach(model: model)
        XCTAssertFalse(controller.isOpen)

        let buttonRect = controller.statusButtonScreenRectForTesting
        let onButton = NSPoint(x: buttonRect.midX, y: buttonRect.midY)

        // First click opens with hidesOnDeactivate == false and non-collapsed Pass-0 height
        controller.toggleFromStatusItem(now: 100.0, pointer: onButton)
        XCTAssertTrue(controller.isOpen)
        XCTAssertEqual(controller.panelHidesOnDeactivate, false)
        XCTAssertGreaterThanOrEqual(controller.panelFrameHeight, 500)
        XCTAssertTrue(controller.isVirtualMicRefreshActive)

        // Re-click closes cleanly and cancels 2s virtual mic refresh loop
        controller.toggleFromStatusItem(now: 100.5, pointer: onButton)
        XCTAssertFalse(controller.isOpen)
        XCTAssertFalse(controller.isVirtualMicRefreshActive)

        // Re-click opens again
        controller.toggleFromStatusItem(now: 101.0, pointer: onButton)
        XCTAssertTrue(controller.isOpen)

        // Simulated resignActive while pointer is over the status button + click 30ms later must stay closed
        controller.handleResignActiveForTesting(now: 102.0, pointer: onButton)
        XCTAssertFalse(controller.isOpen)
        controller.toggleFromStatusItem(now: 102.03, pointer: onButton)
        XCTAssertFalse(controller.isOpen)

        // Subsequent click opens cleanly, and close() tears down cleanly
        controller.toggleFromStatusItem(now: 102.5, pointer: onButton)
        XCTAssertTrue(controller.isOpen)
        controller.close()
        XCTAssertFalse(controller.isOpen)
        XCTAssertFalse(controller.isVirtualMicRefreshActive)
    }

    func testLaunchAudioSimulatorProducesPeriodicFramesInValidDBFSRange() {
        let count = 60
        let fps = 20.0
        let frames = LaunchAudioSimulator.generateFrames(count: count, fps: fps)
        XCTAssertEqual(frames.count, count)

        for (index, frame) in frames.enumerated() {
            XCTAssertGreaterThanOrEqual(frame.peakMeter.leftDB, -48.0)
            XCTAssertLessThanOrEqual(frame.peakMeter.leftDB, 0.0)
            XCTAssertGreaterThanOrEqual(frame.peakMeter.rightDB, -48.0)
            XCTAssertLessThanOrEqual(frame.peakMeter.rightDB, 0.0)
            XCTAssertGreaterThanOrEqual(frame.peakMeter.leftHoldDB, frame.peakMeter.leftDB - 0.01)
            XCTAssertLessThanOrEqual(frame.peakMeter.leftHoldDB, 0.0)
            XCTAssertGreaterThanOrEqual(frame.peakMeter.rightHoldDB, frame.peakMeter.rightDB - 0.01)
            XCTAssertLessThanOrEqual(frame.peakMeter.rightHoldDB, 0.0)

            let expectedPhase = 2.0 * Double.pi * Double(index) / Double(count)
            XCTAssertEqual(frame.waveformPhase, expectedPhase, accuracy: 1e-9)
            XCTAssertTrue(LaunchAudioSimulator.sampleCRCs.contains(frame.crc32))
        }

        // Verify all sample CRCs appear over a full loop and audio has dynamic variation.
        let uniqueCRCs = Set(frames.map(\.crc32))
        XCTAssertEqual(uniqueCRCs, Set(LaunchAudioSimulator.sampleCRCs))
        let minL = frames.map(\.peakMeter.leftDB).min() ?? 0
        let maxL = frames.map(\.peakMeter.leftDB).max() ?? -48
        XCTAssertGreaterThan(maxL - minL, 4.0, "Simulated audio should exhibit clear dynamic movement")

        // Verify seamless wrap: peak hold at frame 0 matches continuous decay from the final frame.
        let first = frames[0]
        let last = frames[count - 1]
        XCTAssertLessThan(abs(first.peakMeter.leftHoldDB - last.peakMeter.leftHoldDB), 8.0)
        XCTAssertLessThan(abs(first.peakMeter.rightHoldDB - last.peakMeter.rightHoldDB), 8.0)
    }

    func testAnimatedGIFWriterCreatesReadableMultiFrameLoopingGIF() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ndbus-gif-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var frames: [CGImage] = []
        for i in 0..<4 {
            let ctx = try XCTUnwrap(
                CGContext(
                    data: nil,
                    width: 24,
                    height: 16,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            ctx.setFillColor(red: CGFloat(i) * 0.25, green: 0.9, blue: 0.5, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 16))
            frames.append(try XCTUnwrap(ctx.makeImage()))
        }

        let gifURL = dir.appendingPathComponent("test.gif")
        try AnimatedGIFWriter.write(frames: frames, frameDelay: 0.05, to: gifURL)

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(gifURL as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 4)

        let props = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let gifDict = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        XCTAssertEqual(gifDict?[kCGImagePropertyGIFLoopCount] as? Int, 0)

        let checksDir = dir.appendingPathComponent("checks")
        try AnimatedGIFWriter.extractCheckFrames(from: gifURL, indices: [0, 3], prefix: "sample", to: checksDir)
        let f0 = try NSBitmapImageRep(data: Data(contentsOf: checksDir.appendingPathComponent("sample-frame-00.png")))
        let f3 = try NSBitmapImageRep(data: Data(contentsOf: checksDir.appendingPathComponent("sample-frame-03.png")))
        XCTAssertEqual(f0?.pixelsWide, 24)
        XCTAssertEqual(f0?.pixelsHigh, 16)
        XCTAssertEqual(f3?.pixelsWide, 24)
        XCTAssertEqual(f3?.pixelsHigh, 16)
    }
}
