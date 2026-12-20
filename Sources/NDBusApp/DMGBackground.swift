import AppKit
import CoreGraphics
import Foundation
import NDBusCore

/// Generates Retina-ready obsidian velvet black glass background PNGs (`dmg-bg.png` 660×420 @ 72 DPI
/// and `dmg-bg@2x.png` 1320×840 @ 144 DPI) for the macOS `.dmg` installer window.
@MainActor
enum DMGBackground {
    static let logicalSize = NSSize(width: 660, height: 420)

    static func write(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try renderPNG(scale: 1).write(to: dir.appendingPathComponent("dmg-bg.png"), options: .atomic)
        try renderPNG(scale: 2).write(to: dir.appendingPathComponent("dmg-bg@2x.png"), options: .atomic)
    }

    static func renderPNG(scale: Int) throws -> Data {
        let widthPt = logicalSize.width
        let heightPt = logicalSize.height
        let pixelsWide = Int(widthPt) * scale
        let pixelsHigh = Int(heightPt) * scale

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NDBusError("DMG background bitmap allocation failed (\(scale)x)")
        }
        // Logical point size preserves exact 72 / 144 DPI metadata required by `tiffutil -cathidpicheck`.
        rep.size = logicalSize

        guard let nsContext = NSGraphicsContext(bitmapImageRep: rep) else {
            throw NDBusError("DMG background graphics context failed (\(scale)x)")
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        defer { NSGraphicsContext.restoreGraphicsState() }

        let cg = nsContext.cgContext
        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)
        cg.setShouldSmoothFonts(true)

        drawArtwork(in: cg, size: logicalSize)

        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NDBusError("DMG background PNG encoding failed (\(scale)x)")
        }
        return png
    }

    // MARK: Sculptural Obsidian Glass Artwork

    private static func drawArtwork(in cg: CGContext, size: NSSize) {
        let w = size.width
        let h = size.height
        let bounds = CGRect(origin: .zero, size: size)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // 1. Deep obsidian velvet black base gradient
        if let baseGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(red: 0.044, green: 0.052, blue: 0.072, alpha: 1.0),
                CGColor(red: 0.024, green: 0.028, blue: 0.040, alpha: 1.0),
                CGColor(red: 0.032, green: 0.037, blue: 0.052, alpha: 1.0),
            ] as CFArray,
            locations: [0.0, 0.54, 1.0]
        ) {
            cg.drawLinearGradient(
                baseGrad,
                start: CGPoint(x: w * 0.5, y: h),
                end: CGPoint(x: w * 0.5, y: 0),
                options: []
            )
        }

        // Subtle studio radial illumination behind the centerpiece
        if let spotGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(red: 0.52, green: 0.60, blue: 0.74, alpha: 0.11),
                CGColor(red: 0.20, green: 0.25, blue: 0.36, alpha: 0.04),
                CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.0),
            ] as CFArray,
            locations: [0.0, 0.48, 1.0]
        ) {
            cg.drawRadialGradient(
                spotGrad,
                startCenter: CGPoint(x: w * 0.5, y: h * 0.58),
                startRadius: 0,
                endCenter: CGPoint(x: w * 0.5, y: h * 0.55),
                endRadius: 340,
                options: [.drawsBeforeStartLocation]
            )
        }

        // Whisper top glass reflection sheen
        if let sheenGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.055),
                CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.0),
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            cg.drawLinearGradient(
                sheenGrad,
                start: CGPoint(x: w * 0.5, y: h),
                end: CGPoint(x: w * 0.5, y: h * 0.74),
                options: []
            )
        }

        // Finder icon centers: left {180, 215} and right {480, 215} in top-down Finder coords
        // => AppKit bottom-up y = 420 - 215 = 205
        let iconCenterY: CGFloat = h - 215.0
        let leftCenter = CGPoint(x: 180.0, y: iconCenterY)
        let rightCenter = CGPoint(x: 480.0, y: iconCenterY)
        let midCenter = CGPoint(x: 330.0, y: iconCenterY)

        // 2. Refractive dual crystal waveform silhouette spanning across the center
        drawCrystalWaveform(in: cg, width: w, centerY: iconCenterY, colorSpace: colorSpace)

        // 3. Subtle dark-glass circular spotlight pedestals behind both Finder icons
        drawIconPedestal(in: cg, center: leftCenter, colorSpace: colorSpace)
        drawIconPedestal(in: cg, center: rightCenter, colorSpace: colorSpace)

        // 4. Center platinum drag-guide arrow (NDBus.app -> Applications)
        drawCenterArrow(in: cg, center: midCenter, colorSpace: colorSpace)

        // 5. Top brand wordmark + subtitle + hairline divider
        drawTopHeader(in: cg, width: w, height: h, colorSpace: colorSpace)

        // 6. Bottom install caption
        drawBottomCaption(width: w)

        // 7. Ultra-subtle outer obsidian inner rim
        cg.saveGState()
        cg.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.06))
        cg.setLineWidth(1.0)
        cg.stroke(bounds.insetBy(dx: 0.5, dy: 0.5))
        cg.restoreGState()
    }

    private static func drawCrystalWaveform(in cg: CGContext, width: CGFloat, centerY: CGFloat, colorSpace: CGColorSpace) {
        func makeWavePath(phase: Double, frequency: Double, amplitude: CGFloat) -> CGPath {
            let path = CGMutablePath()
            let steps = 220
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                let centered = (t - 0.5) * 2.0
                let envelope = exp(-centered * centered * 3.4)
                let wave = sin(centered * .pi * frequency + phase) * envelope
                let x = CGFloat(t) * width
                let y = centerY + CGFloat(wave) * amplitude
                if i == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
            return path
        }

        func strokeWave(_ path: CGPath, lineWidth: CGFloat, peakAlpha: CGFloat) {
            cg.saveGState()
            cg.addPath(path)
            cg.setLineWidth(lineWidth)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.replacePathWithStrokedPath()
            cg.clip()
            if let grad = CGGradient(
                colorsSpace: colorSpace,
                colors: [
                    CGColor(red: 0.85, green: 0.91, blue: 1.0, alpha: 0.0),
                    CGColor(red: 0.85, green: 0.91, blue: 1.0, alpha: peakAlpha * 0.55),
                    CGColor(red: 0.92, green: 0.96, blue: 1.0, alpha: peakAlpha),
                    CGColor(red: 0.85, green: 0.91, blue: 1.0, alpha: peakAlpha * 0.55),
                    CGColor(red: 0.85, green: 0.91, blue: 1.0, alpha: 0.0),
                ] as CFArray,
                locations: [0.0, 0.24, 0.50, 0.76, 1.0]
            ) {
                cg.drawLinearGradient(
                    grad,
                    start: CGPoint(x: 0, y: centerY),
                    end: CGPoint(x: width, y: centerY),
                    options: []
                )
            }
            cg.restoreGState()
        }

        let primary = makeWavePath(phase: 0.32, frequency: 2.75, amplitude: 64)
        let secondary = makeWavePath(phase: 0.72, frequency: 2.50, amplitude: 44)

        // Soft diffused crystal halo
        strokeWave(primary, lineWidth: 5.0, peakAlpha: 0.045)
        // Primary refractive crystal ribbon
        strokeWave(primary, lineWidth: 1.35, peakAlpha: 0.16)
        // Secondary phase-shifted harmonic filament
        strokeWave(secondary, lineWidth: 0.90, peakAlpha: 0.10)
    }

    private static func drawIconPedestal(in cg: CGContext, center: CGPoint, colorSpace: CGColorSpace) {
        // Soft ambient circular spotlight behind icon
        if let glow = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(red: 0.72, green: 0.80, blue: 0.94, alpha: 0.085),
                CGColor(red: 0.30, green: 0.36, blue: 0.48, alpha: 0.025),
                CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.0),
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            cg.drawRadialGradient(
                glow,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: 88,
                options: [.drawsBeforeStartLocation]
            )
        }

        // Recessed smoked obsidian circular plinth
        let radius: CGFloat = 62
        let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        cg.saveGState()
        cg.addEllipse(in: circleRect)
        cg.setFillColor(CGColor(red: 0.042, green: 0.049, blue: 0.068, alpha: 0.46))
        cg.fillPath()
        cg.restoreGState()

        // Delicate top-lit specular bezel ring
        cg.saveGState()
        cg.addEllipse(in: circleRect)
        cg.setLineWidth(0.9)
        cg.replacePathWithStrokedPath()
        cg.clip()
        if let ringGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.18),
                CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.04),
                CGColor(red: 0.75, green: 0.84, blue: 0.98, alpha: 0.08),
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            cg.drawLinearGradient(
                ringGrad,
                start: CGPoint(x: center.x, y: circleRect.maxY),
                end: CGPoint(x: center.x, y: circleRect.minY),
                options: []
            )
        }
        cg.restoreGState()
    }

    private static func drawCenterArrow(in cg: CGContext, center: CGPoint, colorSpace: CGColorSpace) {
        // Subtle circular smoked-glass medallion behind arrow
        let pillR: CGFloat = 22
        let pillRect = CGRect(x: center.x - pillR, y: center.y - pillR, width: pillR * 2, height: pillR * 2)
        cg.saveGState()
        cg.addEllipse(in: pillRect)
        cg.setFillColor(CGColor(red: 0.065, green: 0.075, blue: 0.102, alpha: 0.78))
        cg.fillPath()
        cg.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
        cg.setLineWidth(0.8)
        cg.addEllipse(in: pillRect)
        cg.strokePath()
        cg.restoreGState()

        // Crisp precision platinum arrow with subtle glow
        let shaftStart = CGPoint(x: center.x - 10.5, y: center.y)
        let shaftEnd = CGPoint(x: center.x + 9.5, y: center.y)
        let arrowPath = CGMutablePath()
        arrowPath.move(to: shaftStart)
        arrowPath.addLine(to: shaftEnd)
        arrowPath.move(to: CGPoint(x: shaftEnd.x - 5.5, y: shaftEnd.y + 5.5))
        arrowPath.addLine(to: shaftEnd)
        arrowPath.addLine(to: CGPoint(x: shaftEnd.x - 5.5, y: shaftEnd.y - 5.5))

        cg.saveGState()
        cg.setShadow(offset: .zero, blur: 6, color: CGColor(red: 0.88, green: 0.93, blue: 1.0, alpha: 0.42))
        cg.addPath(arrowPath)
        cg.setStrokeColor(CGColor(red: 0.92, green: 0.95, blue: 0.99, alpha: 0.88))
        cg.setLineWidth(1.6)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.strokePath()
        cg.restoreGState()

        // Subtle horizontal optical guide filament connecting the pedestals through the arrow
        cg.saveGState()
        let guideRect = CGRect(x: center.x - 74, y: center.y - 0.5, width: 148, height: 1)
        cg.clip(to: guideRect)
        if let guideGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.10),
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.10),
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
            ] as CFArray,
            locations: [0.0, 0.22, 0.50, 0.78, 1.0]
        ) {
            cg.drawLinearGradient(
                guideGrad,
                start: CGPoint(x: guideRect.minX, y: center.y),
                end: CGPoint(x: guideRect.maxX, y: center.y),
                options: []
            )
        }
        cg.restoreGState()
    }

    private static func drawTopHeader(in cg: CGContext, width: CGFloat, height: CGFloat, colorSpace: CGColorSpace) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 25, weight: .semibold),
            .foregroundColor: NSColor(calibratedRed: 0.955, green: 0.968, blue: 0.992, alpha: 0.98),
            .kern: 1.4,
            .paragraphStyle: paragraph,
        ]
        NSAttributedString(string: NDBusAppInfo.name, attributes: titleAttrs)
            .draw(in: CGRect(x: 0, y: height - 66, width: width, height: 34))

        let subtitleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor(calibratedRed: 0.59, green: 0.635, blue: 0.71, alpha: 0.92),
            .kern: 0.75,
            .paragraphStyle: paragraph,
        ]
        NSAttributedString(string: "Lossless Thunderbolt Audio Bus", attributes: subtitleAttrs)
            .draw(in: CGRect(x: 0, y: height - 88, width: width, height: 20))

        // Delicate centered hairline separator
        let lineY = height - 102
        let lineRect = CGRect(x: (width - 132) / 2, y: lineY, width: 132, height: 1)
        cg.saveGState()
        cg.clip(to: lineRect)
        if let lineGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.16),
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
            ] as CFArray,
            locations: [0.0, 0.5, 1.0]
        ) {
            cg.drawLinearGradient(
                lineGrad,
                start: CGPoint(x: lineRect.minX, y: lineY),
                end: CGPoint(x: lineRect.maxX, y: lineY),
                options: []
            )
        }
        cg.restoreGState()
    }

    private static func drawBottomCaption(width: CGFloat) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        let captionAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor(calibratedRed: 0.62, green: 0.665, blue: 0.74, alpha: 0.88),
            .kern: 0.35,
            .paragraphStyle: paragraph,
        ]
        NSAttributedString(string: "Drag NDBus into Applications to install", attributes: captionAttrs)
            .draw(in: CGRect(x: 0, y: 34, width: width, height: 20))
    }
}
