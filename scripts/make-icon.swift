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
    // Tile: macOS icon grid (824 px squircle on a 1024 canvas) with a soft shadow. Geometry follows docs/brand/mocal-icon.svg (100-unit viewBox).
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let u = tile.width / 100
    func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: tile.minX + x * u, y: tile.minY + y * u) }  // y up (SVG waveform is already flipped)
    let path = NSBezierPath(roundedRect: tile, xRadius: 27 * u, yRadius: 27 * u)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor.black.setFill(); path.fill()
    ctx.restoreGState()
    // Gradient edge (blue to violet), then the near-black surface inset by 3.7 units.
    ctx.saveGState(); path.addClip()
    NSGradient(colorsAndLocations: (NSColor(srgbRed: 0.322, green: 0.549, blue: 0.922, alpha: 1), 0),
               (NSColor(srgbRed: 0.549, green: 0.380, blue: 0.906, alpha: 1), 0.68),
               (NSColor(srgbRed: 0.549, green: 0.380, blue: 0.906, alpha: 1), 1))!
        .draw(from: pt(0, 0), to: pt(64, 100), options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
    ctx.restoreGState()
    let inner = NSRect(x: tile.minX + 3.7 * u, y: tile.minY + 3.7 * u, width: 92.6 * u, height: 92.6 * u)
    NSColor(srgbRed: 0.078, green: 0.075, blue: 0.110, alpha: 1).setFill()
    NSBezierPath(roundedRect: inner, xRadius: 23.3 * u, yRadius: 23.3 * u).fill()
    // Waveform: SVG transform translate(6 100) scale(.8 -1) applied to the path (SVG y is down, so the net result is y-up here).
    func w(_ x: CGFloat, _ y: CGFloat) -> NSPoint { pt(6 + 0.8 * x, y) }
    let m = NSBezierPath()
    m.lineWidth = 7.2 * u * 0.9; m.lineCapStyle = .round; m.lineJoinStyle = .round
    m.move(to: w(19, 37))
    m.curve(to: w(30.5, 44), controlPoint1: w(25, 37), controlPoint2: w(28, 37))
    m.curve(to: w(41, 65), controlPoint1: w(34, 55), controlPoint2: w(34.5, 65))
    m.curve(to: w(52, 45), controlPoint1: w(47.5, 65), controlPoint2: w(48, 53))
    m.curve(to: w(63, 45), controlPoint1: w(55, 39), controlPoint2: w(60, 39))
    m.curve(to: w(74, 65), controlPoint1: w(67, 54), controlPoint2: w(67.5, 65))
    m.curve(to: w(84, 45), controlPoint1: w(81, 65), controlPoint2: w(81, 53))
    m.curve(to: w(91, 39), controlPoint1: w(86, 40), controlPoint2: w(89, 39))
    NSColor(srgbRed: 0.969, green: 0.969, blue: 0.980, alpha: 1).setStroke(); m.stroke()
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
