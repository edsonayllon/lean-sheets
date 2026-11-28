// Draws the app icon: a sheet of light with a warm title row and one cell lit in living-water blue.
// Usage: swift scripts/make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
    // The tile, inset as macOS icons are.
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(srgbRed: 1.0, green: 0.995, blue: 0.975, alpha: 1),
               ending: NSColor(srgbRed: 0.95, green: 0.94, blue: 0.91, alpha: 1))!.draw(in: shape, angle: -90)
    NSColor(white: 0, alpha: 0.08).setStroke()
    shape.lineWidth = 4
    shape.stroke()

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    // The title row, the colour of bread crust.
    let rows = 5, cols = 4
    let top: CGFloat = 924, rowH: CGFloat = 824 / CGFloat(rows), colW: CGFloat = 824 / CGFloat(cols)
    NSColor(srgbRed: 0.87, green: 0.62, blue: 0.30, alpha: 1).setFill()
    NSRect(x: 100, y: top - rowH, width: 824, height: rowH).fill()

    // Grid lines.
    NSColor(srgbRed: 0.55, green: 0.50, blue: 0.43, alpha: 0.35).setFill()
    for r in 1..<rows { NSRect(x: 100, y: top - CGFloat(r) * rowH - 3, width: 824, height: 6).fill() }
    for c in 1..<cols { NSRect(x: 100 + CGFloat(c) * colW - 3, y: 100, width: 6, height: 824 - rowH).fill() }

    // One live cell, glowing.
    let cell = NSRect(x: 100 + colW, y: top - 3 * rowH, width: colW, height: rowH).insetBy(dx: 10, dy: 10)
    let glow = NSShadow()
    glow.shadowColor = NSColor(srgbRed: 0.16, green: 0.55, blue: 0.95, alpha: 0.7)
    glow.shadowBlurRadius = 48
    glow.set()
    let lit = NSBezierPath(roundedRect: cell, xRadius: 18, yRadius: 18)
    NSColor(srgbRed: 0.16, green: 0.55, blue: 0.95, alpha: 0.22).setFill()
    lit.fill()
    NSShadow().set()
    NSColor(srgbRed: 0.16, green: 0.55, blue: 0.95, alpha: 1).setStroke()
    lit.lineWidth = 16
    lit.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return true
}

let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8, samplesPerPixel: 4,
                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
NSGraphicsContext.restoreGraphicsState()
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
