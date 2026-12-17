// Draws the Mocal app icon and writes an .icns: swift scripts/make-icon.swift app/Resources/AppIcon.icns
import AppKit

func draw(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: s, y: s)
    // Tile: macOS icon grid (824 px squircle on a 1024 canvas) with a soft shadow.
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let path = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor.black.setFill(); path.fill()
    ctx.restoreGState()
    path.addClip()
    NSGradient(colors: [NSColor(red: 0.36, green: 0.30, blue: 0.95, alpha: 1), NSColor(red: 0.10, green: 0.72, blue: 0.80, alpha: 1)])!
        .draw(in: tile, angle: -50)
    // Light sheen on the upper half.
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: 100, y: 512, width: 824, height: 412), angle: -90)
    // Chat bubble with a tail.
    let bubble = NSBezierPath(roundedRect: NSRect(x: 214, y: 340, width: 596, height: 420), xRadius: 150, yRadius: 150)
    let tail = NSBezierPath()
    tail.move(to: NSPoint(x: 330, y: 360)); tail.line(to: NSPoint(x: 300, y: 235)); tail.line(to: NSPoint(x: 460, y: 345)); tail.close()
    bubble.append(tail)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    NSColor.white.setFill(); bubble.fill()
    ctx.restoreGState()
    // "M" inside the bubble.
    let m = NSBezierPath()
    m.lineWidth = 62; m.lineCapStyle = .round; m.lineJoinStyle = .round
    m.move(to: NSPoint(x: 344, y: 442)); m.line(to: NSPoint(x: 344, y: 660)); m.line(to: NSPoint(x: 512, y: 500))
    m.line(to: NSPoint(x: 680, y: 660)); m.line(to: NSPoint(x: 680, y: 442))
    NSColor(red: 0.30, green: 0.27, blue: 0.85, alpha: 1).setStroke(); m.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = CommandLine.arguments[1]
let dir = NSTemporaryDirectory() + "mocal.iconset"
try? FileManager.default.removeItem(atPath: dir)
try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/icon_\(name).png"))
}
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", dir, "-o", out]; try! p.run(); p.waitUntilExit()
exit(p.terminationStatus)
