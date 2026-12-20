import AppKit
import NDBusCore

/// Loads the finalized 1024×1024 transparent-background official app icon and writes
/// the `.iconset` directory consumed by `iconutil -c icns` (called by `Scripts/build-app.sh`).
@MainActor
enum AppIcon {
    static func loadMasterImage() -> NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        if let url = Bundle.module.url(forResource: "AppIcon", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return nil
    }

    static func writeIconset(to dir: URL) throws {
        guard let master = loadMasterImage() else {
            throw NDBusError("Could not load master AppIcon.png from bundle resources")
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                try resample(master, pixels: points * scale).write(to: dir.appendingPathComponent(name), options: .atomic)
            }
        }
    }

    private static func resample(_ master: NSImage, pixels: Int) throws -> Data {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NDBusError("icon bitmap allocation failed (\(pixels)px)")
        }
        rep.size = NSSize(width: pixels, height: pixels)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            throw NDBusError("icon graphics context failed (\(pixels)px)")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }

        context.imageInterpolation = .high
        let rect = NSRect(x: 0, y: 0, width: pixels, height: pixels)
        NSColor.clear.setFill()
        rect.fill()
        master.draw(in: rect, from: .zero, operation: .copy, fraction: 1.0)

        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NDBusError("icon png encoding failed (\(pixels)px)")
        }
        return png
    }
}
