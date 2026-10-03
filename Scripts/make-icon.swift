// Draw Tick's app icon and pack it into Resources/AppIcon.icns.
//
// The icon is code rather than a hand-exported image, so it can be redrawn at any size
// and changed by editing this file. It follows the macOS icon grid: an 824 pt rounded
// square centred on a 1024 pt canvas, with room around it for the system's shadow.
//
// Usage: swift Scripts/make-icon.swift   (from the repository root)

import AppKit
import CoreGraphics
import Foundation

let canvas: CGFloat = 1024
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tileRadius: CGFloat = 185

func drawIcon(in context: CGContext, scale: CGFloat) {
    // A soft shadow under the tile, as every macOS app icon has. Shadow offset and blur are
    // in device pixels and ignore the context's scale, so scale them by hand.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 28 * scale, color: CGColor(gray: 0, alpha: 0.28))
    let tilePath = CGPath(roundedRect: tile, cornerWidth: tileRadius, cornerHeight: tileRadius, transform: nil)
    context.addPath(tilePath)
    context.setFillColor(CGColor(red: 0.04, green: 0.39, blue: 0.88, alpha: 1))
    context.fillPath()
    context.restoreGState()

    // The tile itself: the accent blue, lighter at the top.
    context.saveGState()
    context.addPath(tilePath)
    context.clip()
    let colors = [
        CGColor(red: 0.24, green: 0.61, blue: 1.00, alpha: 1),
        CGColor(red: 0.04, green: 0.39, blue: 0.88, alpha: 1),
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) {
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: canvas / 2, y: tile.maxY),
            end: CGPoint(x: canvas / 2, y: tile.minY),
            options: []
        )
    }
    context.restoreGState()

    // A ticked checkbox: the same circle-and-check the list draws for a finished task.
    let center = CGPoint(x: canvas / 2, y: canvas / 2)
    context.setStrokeColor(CGColor(gray: 1, alpha: 0.96))
    context.setLineCap(.round)
    context.setLineJoin(.round)

    context.setLineWidth(46)
    context.addEllipse(in: CGRect(x: center.x - 236, y: center.y - 236, width: 472, height: 472))
    context.strokePath()

    context.setLineWidth(58)
    context.move(to: CGPoint(x: center.x - 118, y: center.y + 4))
    context.addLine(to: CGPoint(x: center.x - 38, y: center.y - 76))
    context.addLine(to: CGPoint(x: center.x + 132, y: center.y + 104))
    context.strokePath()
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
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
    )!
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    let context = graphics.cgContext
    let scale = CGFloat(pixels) / canvas
    context.scaleBy(x: scale, y: scale)
    context.interpolationQuality = .high
    drawIcon(in: context, scale: scale)
    graphics.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent(".build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

for points in [16, 32, 128, 256, 512] {
    try png(pixels: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try png(pixels: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}

let output = root.appendingPathComponent("Resources/AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    FileHandle.standardError.write("iconutil failed\n".data(using: .utf8)!)
    exit(1)
}
print("wrote \(output.path)")
