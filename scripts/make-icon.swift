// Draws the app icon: nine spreadsheet cells (a narrow row-number column and two wide columns) on a warm tile.
// The left column and bottom row are living-water blue and read as an L, for Lean; the four cells they hold
// are warm as bread. Every cell is full.
// Usage: swift scripts/make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)  // the macOS icon grid's body

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
let water = rgb(0.10, 0.50, 0.97)
let bread = rgb(0.99, 0.71, 0.27)

let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

    // The standard macOS icon shadow, so it sits on the Dock like its neighbours.
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.28)
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.shadowBlurRadius = 24
    shadow.set()
    rgb(1.0, 0.975, 0.93).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    // The tile: a sheet, warm and a touch lighter at the top, with a fine edge.
    NSGradient(starting: rgb(1.0, 0.985, 0.955), ending: rgb(0.98, 0.94, 0.88))!.draw(in: shape, angle: -90)
    NSColor(white: 0, alpha: 0.10).setStroke()
    shape.lineWidth = 3
    shape.stroke()

    // Nine cells, centred: a narrow row-number column, then two wide columns; three rows.
    let widths: [CGFloat] = [104, 196, 196]
    let rows = 3, rowH: CGFloat = 124, gap: CGFloat = 28, radius: CGFloat = 32
    let gridW = widths.reduce(0, +) + gap * CGFloat(widths.count - 1)
    let gridH = CGFloat(rows) * rowH + gap * CGFloat(rows - 1)
    for r in 0..<rows {
        var x = tile.midX - gridW / 2
        for (c, w) in widths.enumerated() {
            let cell = NSRect(x: x, y: tile.midY + gridH / 2 - CGFloat(r + 1) * rowH - CGFloat(r) * gap, width: w, height: rowH)
            // The left column and the bottom row make the L; the rest is bread.
            (c == 0 || r == rows - 1 ? water : bread).setFill()
            NSBezierPath(roundedRect: cell, xRadius: radius, yRadius: radius).fill()
            x += w + gap
        }
    }
    return true
}

let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8, samplesPerPixel: 4,
                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
NSGraphicsContext.restoreGraphicsState()
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
