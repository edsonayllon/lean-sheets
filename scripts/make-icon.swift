// Draws the app icon: a sheet full of figures, with one live cell where living water springs up and ripples
// out across the grid. Full (every cell holds something, warm as bread) and Alive (the sheet answers).
// Usage: swift scripts/make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}
let crust = rgb(0.80, 0.52, 0.22)  // the title row: bread crust
let ink = rgb(0.36, 0.31, 0.26)  // figures
let water = rgb(0.10, 0.52, 0.98)  // living water, the one accent
let line = rgb(0.55, 0.47, 0.38, 0.28)

let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    NSGradient(starting: rgb(1.0, 0.985, 0.95), ending: rgb(0.97, 0.935, 0.87))!.draw(in: shape, angle: -90)

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()

    let cols = 4, rows = 6
    let colW: CGFloat = 824 / 4, rowH: CGFloat = 824 / 6
    func cell(_ r: Int, _ c: Int) -> NSRect {
        NSRect(x: 100 + CGFloat(c) * colW, y: 924 - CGFloat(r + 1) * rowH, width: colW, height: rowH)
    }

    // The title row, warm as bread crust.
    crust.withAlphaComponent(0.16).setFill()
    NSRect(x: 0, y: 924 - rowH, width: size, height: rowH).fill()

    // Grid lines.
    line.setFill()
    for r in 1..<rows { NSRect(x: 0, y: 924 - CGFloat(r) * rowH - 2.5, width: size, height: 5).fill() }
    for c in 1..<cols { NSRect(x: 100 + CGFloat(c) * colW - 2.5, y: 0, width: 5, height: size).fill() }

    // Every cell holds something: words in the title row, figures below, right-aligned like the app.
    let words: [CGFloat] = [0.62, 0.46, 0.56, 0.50]
    for c in 0..<cols {
        let rect = cell(0, c)
        let w = (rect.width - 72) * words[c]
        crust.setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.minX + 36, y: rect.midY - 17, width: w, height: 34), xRadius: 17, yRadius: 17).fill()
    }
    let figures = [["128", "4.2", "36", "905"], ["72", "164", "518", "47"], ["339", "640", "8.5", "812"],
                   ["61", "740", "215", "93"], ["408", "57", "132", "26"]]
    let font = NSFont.monospacedDigitSystemFont(ofSize: 54, weight: .semibold)
    func drawFigures(_ color: NSColor) {
        for r in 1..<rows {
            for c in 0..<cols {
                let text = figures[r - 1][c]
                if text == "—" { continue }
                let rect = cell(r, c)
                let str = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
                let sz = str.size()
                let pad: CGFloat = r == rows - 1 && c == cols - 1 ? 64 : 30  // clear of the rounded corner
                str.draw(at: NSPoint(x: rect.maxX - pad - sz.width, y: rect.midY - sz.height / 2))
            }
        }
    }
    drawFigures(ink.withAlphaComponent(0.72))

    // Living water fills the sheet from below, its surface a wave rolling across it. The live cell is the
    // grid cell the crest lifts.
    let live = cell(2, 1)
    let waves: CGFloat = 1.1
    func surface(_ level: CGFloat, _ amp: CGFloat, crestAt cx: CGFloat) -> (CGFloat) -> CGFloat {
        let x0 = cx - size / (4 * waves)
        return { x in level + amp * sin((x - x0) / size * 2 * .pi * waves) }
    }
    func body(_ y: (CGFloat) -> CGFloat) -> (fill: NSBezierPath, edge: NSBezierPath) {
        let fill = NSBezierPath(), edge = NSBezierPath()
        fill.move(to: NSPoint(x: 0, y: 0))
        edge.move(to: NSPoint(x: 0, y: y(0)))
        var x: CGFloat = 0
        while x <= size { fill.line(to: NSPoint(x: x, y: y(x))); edge.line(to: NSPoint(x: x, y: y(x))); x += 8 }
        fill.line(to: NSPoint(x: size, y: 0))
        fill.close()
        return (fill, edge)
    }
    // A fainter wave behind, a beat ahead, so the water reads as moving.
    let back = body(surface(live.minY + 10, 56, crestAt: live.midX + 330))
    NSGradient(starting: rgb(0.55, 0.84, 1.0, 0.55), ending: rgb(0.40, 0.75, 1.0, 0.45))!.draw(in: back.fill, angle: -90)
    let front = body(surface(live.minY - 52, 74, crestAt: live.midX))
    NSGradient(colors: [rgb(0.36, 0.74, 1.0, 0.62), rgb(0.12, 0.52, 0.98, 0.82), rgb(0.05, 0.36, 0.86, 0.92)],
               atLocations: [0, 0.45, 1], colorSpace: .sRGB)!.draw(in: front.fill, angle: -90)
    // Under the water the figures are still there, lit through it: nothing is lost.
    NSGraphicsContext.saveGraphicsState()
    front.fill.addClip()
    drawFigures(NSColor.white.withAlphaComponent(0.62))
    NSGraphicsContext.restoreGraphicsState()
    NSColor.white.withAlphaComponent(0.9).setStroke()
    front.edge.lineWidth = 10
    front.edge.stroke()

    // The live cell, lifted on the crest and glowing.
    let lit = live.insetBy(dx: 8, dy: 8)
    let glow = NSShadow()
    glow.shadowColor = water.withAlphaComponent(0.9)
    glow.shadowBlurRadius = 56
    NSGraphicsContext.saveGraphicsState()
    glow.set()
    let litPath = NSBezierPath(roundedRect: lit, xRadius: 28, yRadius: 28)
    NSGradient(starting: rgb(0.34, 0.72, 1.0), ending: water)!.draw(in: litPath, angle: -90)
    NSGraphicsContext.restoreGraphicsState()
    let liveText = NSAttributedString(string: "=Σ", attributes: [.font: NSFont.systemFont(ofSize: 70, weight: .bold), .foregroundColor: NSColor.white])
    let ls = liveText.size()
    liveText.draw(at: NSPoint(x: lit.midX - ls.width / 2, y: lit.midY - ls.height / 2))

    NSGraphicsContext.restoreGraphicsState()
    NSColor(white: 0, alpha: 0.08).setStroke()
    shape.lineWidth = 4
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
