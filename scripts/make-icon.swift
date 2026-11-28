// Draws the app icon: a sheet (a narrow row-number column, two wide columns, five rows) filled with living
// water almost to the brim, its surface one wave.
// Full (filled to the brim) and Alive (the water moves), in one simple shape.
// Usage: swift scripts/make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)  // the macOS icon grid's body

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}

// Five rows, the top one the title row; a narrow row-number column, then two wide columns.
let rowH = tile.height / 5
let columnLines = [tile.minX + 190, tile.minX + 190 + 317]
let rowLines = (1..<5).map { tile.minY + CGFloat($0) * rowH }
let line: CGFloat = 12

// The water's surface: one wave, kept inside the second row so it never touches a grid line.
let titleLine = rowLines.last!
let level = titleLine - rowH * 0.5, amp = rowH * 0.34
func surface(_ x: CGFloat) -> CGFloat { level + amp * sin((x - tile.minX) / tile.width * 2 * .pi + 0.6) }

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

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    // The sheet, warm as bread, a touch lighter at the top.
    NSGradient(starting: rgb(1.0, 0.985, 0.955), ending: rgb(0.985, 0.95, 0.89))!.draw(in: tile, angle: -90)

    let water = NSBezierPath()
    water.move(to: NSPoint(x: tile.minX - 10, y: tile.minY - 10))
    var x = tile.minX - 10
    while x <= tile.maxX + 10 {
        water.line(to: NSPoint(x: x, y: surface(x)))
        x += 4
    }
    water.line(to: NSPoint(x: tile.maxX + 10, y: tile.minY - 10))
    water.close()

    // Grid lines on the sheet: a soft crust colour, so the title row reads as part of the sheet.
    rgb(0.80, 0.62, 0.42, 0.55).setFill()
    for cx in columnLines { NSRect(x: cx - line / 2, y: tile.minY, width: line, height: tile.height).fill() }
    for ry in rowLines { NSRect(x: tile.minX, y: ry - line / 2, width: tile.width, height: line).fill() }

    // Living water, deepening as it goes down.
    NSGradient(colors: [rgb(0.30, 0.70, 1.0), rgb(0.10, 0.50, 0.97), rgb(0.03, 0.36, 0.88)],
               atLocations: [0, 0.5, 1], colorSpace: .sRGB)!.draw(in: water, angle: -90)

    // Grid lines through the water: white, but quieter than the water itself.
    NSGraphicsContext.saveGraphicsState()
    water.addClip()
    NSColor.white.withAlphaComponent(0.5).setFill()
    for cx in columnLines { NSRect(x: cx - line / 2, y: tile.minY, width: line, height: tile.height).fill() }
    for ry in rowLines { NSRect(x: tile.minX, y: ry - line / 2, width: tile.width, height: line).fill() }
    NSGraphicsContext.restoreGraphicsState()

    // Light on the surface.
    let crest = NSBezierPath()
    x = tile.minX - 10
    crest.move(to: NSPoint(x: x, y: surface(x)))
    while x <= tile.maxX + 10 {
        crest.line(to: NSPoint(x: x, y: surface(x)))
        x += 4
    }
    NSColor.white.withAlphaComponent(0.9).setStroke()
    crest.lineWidth = 10
    crest.stroke()
    NSGraphicsContext.restoreGraphicsState()

    // A fine edge, as macOS icons have.
    NSColor(white: 0, alpha: 0.10).setStroke()
    shape.lineWidth = 3
    shape.stroke()
    return true
}

let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8, samplesPerPixel: 4,
                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
NSGraphicsContext.restoreGraphicsState()
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
