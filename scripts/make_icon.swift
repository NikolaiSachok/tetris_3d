// Builds Resources/AppIcon.icns from the square artwork in Resources/IconArtwork.png: the artwork is clipped to the
// macOS icon tile (824 px rounded square centred in 1024, with its drop shadow) and rendered at every iconset size.
// Usage: swift scripts/make_icon.swift
import AppKit
import SwiftUI

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let resources = root.appending(path: "Resources")
guard let artwork = NSImage(contentsOf: resources.appending(path: "IconArtwork.png")) else {
    fatalError("Missing Resources/IconArtwork.png")
}

/// The system icon shape: a rounded square with continuous (squircle) corners.
func squircle(_ rect: CGRect, radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

/// The icon at `pixels` × `pixels`, drawn directly at that size so small sizes stay crisp.
func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let ctx = context.cgContext
    let scale = CGFloat(pixels) / 1024
    ctx.scaleBy(x: scale, y: scale)

    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = squircle(tile, radius: 185)
    ctx.saveGState()
    // Shadow offset and blur are in device pixels; the CTM does not scale them.
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 30 * scale,
                  color: NSColor.black.withAlphaComponent(0.5).cgColor)
    ctx.addPath(tilePath)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    artwork.draw(in: tile, from: .zero, operation: .sourceOver, fraction: 1)
    ctx.restoreGState()

    // A faint light rim, as on the system icons, separates the dark tile from dark backgrounds.
    ctx.addPath(squircle(tile.insetBy(dx: 1.5, dy: 1.5), radius: 183.5))
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
    ctx.setLineWidth(3)
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let iconset = FileManager.default.temporaryDirectory.appending(path: "AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }
for points in [16, 32, 128, 256, 512] {
    try render(pixels: points).write(to: iconset.appending(path: "icon_\(points)x\(points).png"))
    try render(pixels: points * 2).write(to: iconset.appending(path: "icon_\(points)x\(points)@2x.png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appending(path: "AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote Resources/AppIcon.icns")
