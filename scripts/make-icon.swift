// Draws the app icon: a sheet (a narrow row-number column, two wide columns, five rows) filled with living
// water almost to the brim, its surface one wave.
// Full (filled to the brim) and Alive (the water moves), in one simple shape.
// Usage: swift scripts/make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }

let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    rgb(1.0, 0.97, 0.91).setFill()  // the sheet, warm as bread
    shape.fill()

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()

    // Living water, nearly to the brim, its surface one wave.
    let water = NSBezierPath()
    water.move(to: NSPoint(x: tile.minX, y: tile.minY))
    var x = tile.minX
    while x <= tile.maxX + 8 {
        water.line(to: NSPoint(x: x, y: 700 + 56 * sin((x - tile.minX) / tile.width * 2 * .pi + 0.6)))
        x += 6
    }
    water.line(to: NSPoint(x: tile.maxX, y: tile.minY))
    water.close()
    NSGradient(starting: rgb(0.22, 0.64, 1.0), ending: rgb(0.04, 0.40, 0.92))!.draw(in: water, angle: -90)

    // The grid, in white: a narrow row-number column, then two wide columns; five rows.
    NSColor.white.setFill()
    for x in [tile.minX + 190, tile.minX + 190 + 317] { NSRect(x: x - 8, y: tile.minY, width: 16, height: tile.height).fill() }
    for i in 1..<5 { NSRect(x: tile.minX, y: tile.minY + CGFloat(i) * tile.height / 5 - 8, width: tile.width, height: 16).fill() }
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
