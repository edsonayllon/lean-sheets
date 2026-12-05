import AppKit
import SheetCore

/// x positions of columns, with custom widths and zoom.
final class ColumnLayout {
    var widths: [Int: CGFloat] = [:] { didSet { offsets = [0] } }
    var defaultWidth: CGFloat = Theme.defaultColumnWidth { didSet { offsets = [0] } }
    var zoom: CGFloat = 1 { didSet { offsets = [0] } }
    private var offsets: [CGFloat] = [0]

    func width(_ c: Int) -> CGFloat { (widths[c] ?? defaultWidth) * zoom }

    func x(_ c: Int) -> CGFloat {
        ensure(c)
        return offsets[c]
    }

    private func ensure(_ c: Int) {
        while offsets.count <= c {
            let i = offsets.count - 1
            offsets.append(offsets[i] + width(i))
        }
    }

    func column(at x: CGFloat) -> Int {
        if x <= 0 { return 0 }
        while offsets.last! <= x && offsets.count < 16_385 { ensure(offsets.count) }
        var lo = 0, hi = offsets.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if offsets[mid] <= x { lo = mid } else { hi = mid - 1 }
        }
        return min(lo, 16_383)
    }
}

protocol GridViewDelegate: AnyObject {
    func gridSelectionDidChange(_ grid: GridView)
    /// These three return false if the edit was refused: it would have changed part of an array formula.
    @discardableResult
    func grid(_ grid: GridView, commit changes: [CellAddress: String], actionName: String) -> Bool
    /// Paste and Fill: copies put in cells, some of them array formulas (by the cell each lands in).
    func grid(_ grid: GridView, paste changes: [CellAddress: String], arrays: [CellAddress: Workbook.ArrayCopy], actionName: String) -> Bool
    /// Cut cells pasted in the same workbook: move them, and the formulas that point at them.
    func grid(_ grid: GridView, moveCells cells: [[String]], arrays: [Workbook.ArrayCopy], from block: CellRange, sheet: Int, to: CellAddress) -> Bool
    /// Typing was about to start in a cell that can't take it: part of the array formula in `range`.
    func grid(_ grid: GridView, refused range: CellRange)
    func grid(_ grid: GridView, editingTextDidChange text: String?)
    func gridContextMenu(_ grid: GridView) -> NSMenu?
    func gridDidChangeGeometry(_ grid: GridView)
}

/// The sheet itself: draws only the cells on screen, so a 100,000-row CSV scrolls like a 10-row one.
final class GridView: NSView, NSTextFieldDelegate, NSUserInterfaceValidations {
    enum Mode { case cells, columns, rows, all }

    weak var delegate: GridViewDelegate?
    var workbook = Workbook.blank()
    var sheet = 0
    let columns = ColumnLayout()
    var zoom: CGFloat = 1 {
        didSet {
            columns.zoom = zoom
            reloadData()
        }
    }
    var rowHeight: CGFloat { (Theme.rowHeight * zoom).rounded() }

    private(set) var active = CellAddress(row: 0, col: 0)
    private(set) var extent = CellAddress(row: 0, col: 0)
    private(set) var mode = Mode.cells
    private(set) var virtualRows = 200
    private(set) var virtualCols = 26
    var headerRow = false { didSet { if headerRow != oldValue { needsDisplay = true } } }

    // MARK: Fonts

    private var fontCache: [CellFont: NSFont] = [:]
    private var fontCacheZoom: CGFloat = 0

    /// The cell's font from the workbook (nil for CSV, which has none).
    func cellFont(_ a: CellAddress) -> CellFont? { workbook.font(sheet: sheet, a) }

    /// The screen font for a cell: the app's font, with the cell's weight, slant, typeface and size layered on.
    /// Sizes scale from the workbook's default, so an 11 pt Calibri cell draws at the app's usual size.
    func screenFont(_ f: CellFont?, bold header: Bool) -> NSFont {
        guard var f else { return Theme.cellFont(zoom, bold: header) }
        if header { f.bold = true }
        if fontCacheZoom != zoom { fontCache = [:]; fontCacheZoom = zoom }
        if let cached = fontCache[f] { return cached }
        let base = workbook.defaultFont
        let baseSize = base.size ?? 11
        let size = 13 * zoom * CGFloat((f.size ?? baseSize) / baseSize)
        var font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: f.bold ? .semibold : .regular)
        let fm = NSFontManager.shared
        if let name = f.name, name != base.name,
           let custom = fm.font(withFamily: name, traits: f.bold ? .boldFontMask : [], weight: 5, size: size) {
            font = custom
        }
        if f.italic { font = fm.convert(font, toHaveTrait: .italicFontMask) }
        fontCache[f] = font
        return font
    }

    /// Underline, strikethrough and colour for a cell's text.
    func textAttributes(_ f: CellFont?) -> [NSAttributedString.Key: Any] {
        guard let f else { return [:] }
        var out: [NSAttributedString.Key: Any] = [:]
        if f.underline { out[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if f.strike { out[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let hex = f.color, hex.count == 8, let v = UInt32(hex, radix: 16), hex.uppercased() != "FF000000" {
            out[.foregroundColor] = NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                                            blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return out
    }
    var matches = Set<CellAddress>() { didSet { needsDisplay = true } }
    /// The cells the assistant's last answer changed. They stay lit until the next change, so what it did can
    /// be read off the sheet after the flash has gone.
    var lit = Set<CellAddress>() { didSet { if lit != oldValue { needsDisplay = true } } }
    private(set) var hovered: CellAddress?

    private let rangeLayer = CALayer()
    private let cursorLayer = CALayer()
    private var editor: CellEditor?
    private var editByTyping = false
    private var dragging = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        for l in [rangeLayer, cursorLayer] {
            l.zPosition = 10
            l.actions = nil
            layer?.addSublayer(l)
        }
        rangeLayer.borderWidth = 1
        cursorLayer.borderWidth = 2
        cursorLayer.cornerRadius = 2
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Geometry

    var selection: CellRange {
        switch mode {
        case .cells: return CellRange(active, extent)
        case .columns: return CellRange(CellAddress(row: 0, col: active.col), CellAddress(row: virtualRows - 1, col: extent.col))
        case .rows: return CellRange(CellAddress(row: active.row, col: 0), CellAddress(row: extent.row, col: virtualCols - 1))
        case .all: return CellRange(CellAddress(row: 0, col: 0), CellAddress(row: virtualRows - 1, col: virtualCols - 1))
        }
    }

    /// The selection clipped to cells that hold something (what copy, clear and sort work on).
    var usedSelection: CellRange {
        let s = selection
        guard mode != .cells else { return s }
        let used = workbook.usedSize(sheet: sheet)
        let end = CellAddress(row: min(s.end.row, max(used.rows - 1, s.start.row)), col: min(s.end.col, max(used.cols - 1, s.start.col)))
        return CellRange(s.start, end)
    }

    var selectionMode: Mode { mode }

    func rect(for a: CellAddress) -> NSRect {
        NSRect(x: columns.x(a.col), y: CGFloat(a.row) * rowHeight, width: columns.width(a.col), height: rowHeight)
    }

    func rect(for r: CellRange) -> NSRect {
        let x0 = columns.x(r.start.col), x1 = columns.x(r.end.col + 1)
        return NSRect(x: x0, y: CGFloat(r.start.row) * rowHeight, width: x1 - x0, height: CGFloat(r.rowCount) * rowHeight)
    }

    func cell(at p: NSPoint) -> CellAddress {
        CellAddress(row: max(0, min(1_048_575, Int(p.y / rowHeight))), col: columns.column(at: p.x))
    }

    func row(at y: CGFloat) -> Int { max(0, Int(y / rowHeight)) }

    // MARK: Data

    /// Widths fitted to each column's content when the sheet opens, for columns the file gives no width.
    private var autoWidths: [Int: CGFloat] = [:]

    func fitColumnsToContent() {
        autoWidths = [:]
        let used = workbook.usedSize(sheet: sheet)
        let explicit = workbook.sheets[sheet].columnWidths
        let font = Theme.cellFont(1), bold = Theme.cellFont(1, bold: true)
        for c in 0..<min(used.cols, 256) where explicit[c] == nil {
            var widest: CGFloat = 0
            for r in 0..<min(used.rows, 400) {
                let text = workbook.display(sheet: sheet, CellAddress(row: r, col: c)).text
                if text.isEmpty { continue }
                let line = text.prefix { $0 != "\n" && $0 != "\r" }
                let attrs: [NSAttributedString.Key: Any] = [.font: headerRow && r == 0 ? bold : font]
                widest = max(widest, (String(line) as NSString).size(withAttributes: attrs).width)
            }
            guard widest > 0 else { continue }
            autoWidths[c] = min(320, max(64, ceil(widest + Theme.cellPadding * 2 + 6)))
        }
    }

    func reloadData(keepSize: Bool = false) {
        let widths = workbook.sheets[sheet].columnWidths
        columns.widths = autoWidths.merging(widths.mapValues { CGFloat($0) }) { _, explicit in explicit }
        updateVirtualSize(shrink: !keepSize)
        needsDisplay = true
        updateSelectionLayers(animated: false)
    }

    /// The grid always reaches past the data and past the window, so there's always room to keep typing.
    func updateVirtualSize(shrink: Bool = false) {
        let used = workbook.usedSize(sheet: sheet)
        let visible = enclosingScrollView?.contentView.bounds ?? bounds
        let needRows = max(used.rows + 60, row(at: visible.maxY) + 40, 100)
        let needCols = max(used.cols + 6, columns.column(at: visible.maxX) + 4, 26)
        let rows = shrink ? needRows : max(virtualRows, needRows)
        let cols = min(16_384, shrink ? needCols : max(virtualCols, needCols))
        guard rows != virtualRows || cols != virtualCols || frame.width != columns.x(cols) else { return }
        virtualRows = rows
        virtualCols = cols
        setFrameSize(NSSize(width: max(columns.x(cols), visible.width), height: max(CGFloat(rows) * rowHeight, visible.height)))
        delegate?.gridDidChangeGeometry(self)
    }

    // MARK: Drawing

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
        needsDisplay = true
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            rangeLayer.backgroundColor = Theme.selectionFill.cgColor
            rangeLayer.borderColor = Theme.selectionBorder.cgColor
            cursorLayer.borderColor = Theme.accent.cgColor
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let area = visibleRect.union(dirtyRect).intersection(bounds)
        Theme.canvas.setFill()
        area.fill()
        let firstRow = row(at: area.minY), lastRow = min(virtualRows - 1, row(at: area.maxY))
        paint(area: area, firstRow: firstRow, lastRow: lastRow, sticky: false)
    }

    /// Draws grid lines and cell text for rows in `area` (grid coordinates). The sticky header row reuses this.
    func paint(area: NSRect, firstRow: Int, lastRow: Int, sticky: Bool) {
        let firstCol = columns.column(at: area.minX), lastCol = min(virtualCols - 1, columns.column(at: area.maxX))
        guard firstRow <= lastRow, firstCol <= lastCol else { return }
        let hovered = sticky ? nil : self.hovered
        let matches = sticky ? [] : self.matches
        let lit = sticky ? [] : self.lit

        // Hover and find highlights under everything.
        if let h = hovered, mode == .cells, editor == nil {
            Theme.hover.setFill()
            NSRect(x: area.minX, y: CGFloat(h.row) * rowHeight, width: area.width, height: rowHeight).fill()
        }
        if !matches.isEmpty {
            Theme.findHighlight.setFill()
            for m in matches where m.row >= firstRow && m.row <= lastRow && m.col >= firstCol && m.col <= lastCol {
                rect(for: m).fill()
            }
        }
        if !lit.isEmpty {
            Theme.selectionStrong.setFill()
            for c in lit where c.row >= firstRow && c.row <= lastRow && c.col >= firstCol && c.col <= lastCol {
                rect(for: c).fill()
            }
        }

        // Grid lines.
        let path = NSBezierPath()
        path.lineWidth = 1
        for r in firstRow...(lastRow + 1) {
            let y = (CGFloat(r) * rowHeight).rounded() - 0.5
            path.move(to: NSPoint(x: area.minX, y: y))
            path.line(to: NSPoint(x: area.maxX, y: y))
        }
        for c in firstCol...(lastCol + 1) {
            let x = columns.x(c).rounded() - 0.5
            path.move(to: NSPoint(x: x, y: area.minY))
            path.line(to: NSPoint(x: x, y: area.maxY))
        }
        Theme.gridLine.setStroke()
        path.stroke()

        // Cell text. Text that doesn't fit spills into empty neighbours, as in any spreadsheet.
        let font = Theme.cellFont(zoom)
        let bold = Theme.cellFont(zoom, bold: true)
        let pad = Theme.cellPadding * zoom
        let lineHeight = ceil(font.ascender - font.descender)
        let rightEdge = columns.x(lastCol + 1)
        for r in firstRow...lastRow {
            let y = CGFloat(r) * rowHeight
            let rowFont = headerRow && r == 0 ? bold : font
            for c in firstCol...lastCol {
                let a = CellAddress(row: r, col: c)
                // Nothing typed and nothing a formula fills it with: nothing to draw.
                if workbook.input(sheet: sheet, a).isEmpty && workbook.spilledValue(sheet: sheet, a) == nil { continue }
                if !sticky && editor != nil && a == active { continue }
                let d = workbook.display(sheet: sheet, a)
                guard !d.text.isEmpty else { continue }
                var text = d.text
                if let nl = text.firstIndex(where: { $0 == "\n" || $0 == "\r" }) { text = String(text[..<nl]) + " …" }

                let color: NSColor = d.kind == .error ? Theme.errorText : Theme.text
                var attrs: [NSAttributedString.Key: Any] = [.font: rowFont, .foregroundColor: color]
                if workbook.supportsFonts {
                    let f = cellFont(a)
                    attrs[.font] = screenFont(f, bold: headerRow && r == 0)
                    if d.kind != .error { attrs.merge(textAttributes(f)) { _, new in new } }
                }
                let size = (text as NSString).size(withAttributes: attrs)
                let x0 = columns.x(c), w = columns.width(c)
                var cellRect = NSRect(x: x0, y: y, width: w, height: rowHeight)
                let drawn = attrs[.font] as? NSFont ?? rowFont
                let textY = y + (rowHeight - (drawn === rowFont ? lineHeight : ceil(drawn.ascender - drawn.descender))) / 2

                switch d.kind {
                case .number:
                    let clip = cellRect.insetBy(dx: pad / 2, dy: 0)
                    var shown = text
                    if size.width > clip.width { shown = String(repeating: "#", count: max(1, Int(clip.width / max(1, (("#" as NSString).size(withAttributes: attrs).width))))) }
                    let sw = (shown as NSString).size(withAttributes: attrs).width
                    NSGraphicsContext.saveGraphicsState()
                    NSBezierPath(rect: clip).addClip()
                    (shown as NSString).draw(at: NSPoint(x: x0 + w - pad - sw + pad / 2, y: textY), withAttributes: attrs)
                    NSGraphicsContext.restoreGraphicsState()
                case .bool, .error:
                    NSGraphicsContext.saveGraphicsState()
                    NSBezierPath(rect: cellRect).addClip()
                    (text as NSString).draw(at: NSPoint(x: x0 + (w - size.width) / 2, y: textY), withAttributes: attrs)
                    NSGraphicsContext.restoreGraphicsState()
                default:
                    if size.width + pad * 2 > w {
                        var k = c + 1
                        while cellRect.width < size.width + pad * 2 && cellRect.maxX < rightEdge + 400 &&
                            workbook.input(sheet: sheet, CellAddress(row: r, col: k)).isEmpty
                            && workbook.spilledValue(sheet: sheet, CellAddress(row: r, col: k)) == nil
                            && !(editor != nil && CellAddress(row: r, col: k) == active) {
                            cellRect.size.width += columns.width(k)
                            k += 1
                        }
                        if cellRect.width > w {
                            // Cover the grid lines the text runs over.
                            Theme.canvas.setFill()
                            NSRect(x: x0 + w - 1, y: y + 0.5, width: cellRect.width - w, height: rowHeight - 1.5).fill()
                            if let h = hovered, h.row == r, mode == .cells, editor == nil {
                                Theme.hover.setFill()
                                NSRect(x: x0 + w - 1, y: y + 0.5, width: cellRect.width - w, height: rowHeight - 1.5).fill()
                            }
                        }
                    }
                    NSGraphicsContext.saveGraphicsState()
                    NSBezierPath(rect: cellRect.insetBy(dx: 2, dy: 0)).addClip()
                    (text as NSString).draw(at: NSPoint(x: x0 + pad, y: textY), withAttributes: attrs)
                    NSGraphicsContext.restoreGraphicsState()
                }
            }
        }
    }

    // MARK: Selection

    func select(_ a: CellAddress, extend: Bool = false, mode newMode: Mode = .cells, animated: Bool = true, scroll: Bool = true) {
        let a = CellAddress(row: max(0, min(1_048_575, a.row)), col: max(0, min(16_383, a.col)))
        if extend {
            extent = a
        } else {
            active = a
            extent = a
            mode = newMode
        }
        if a.row >= virtualRows - 20 || a.col >= virtualCols - 3 {
            virtualRows = max(virtualRows, a.row + 60)
            virtualCols = min(16_384, max(virtualCols, a.col + 6))
            setFrameSize(NSSize(width: max(columns.x(virtualCols), frame.width), height: max(CGFloat(virtualRows) * rowHeight, frame.height)))
            delegate?.gridDidChangeGeometry(self)
        }
        if scroll { scrollToCell(extend ? extent : active) }
        updateSelectionLayers(animated: animated)
        delegate?.gridSelectionDidChange(self)
    }

    func selectColumns(_ from: Int, _ to: Int) {
        active = CellAddress(row: 0, col: from)
        extent = CellAddress(row: 0, col: to)
        mode = .columns
        updateSelectionLayers(animated: true)
        delegate?.gridSelectionDidChange(self)
    }

    func selectRows(_ from: Int, _ to: Int) {
        active = CellAddress(row: from, col: 0)
        extent = CellAddress(row: to, col: 0)
        mode = .rows
        updateSelectionLayers(animated: true)
        delegate?.gridSelectionDidChange(self)
    }

    override func selectAll(_ sender: Any?) {
        if editor != nil { return }
        active = CellAddress(row: 0, col: 0)
        extent = active
        mode = .all
        updateSelectionLayers(animated: true)
        delegate?.gridSelectionDidChange(self)
    }

    func scrollToCell(_ a: CellAddress) {
        var r = rect(for: a)
        // Keep a little air around the cell, and stay clear of the sticky header row.
        r = r.insetBy(dx: -8, dy: -(rowHeight * (headerRow ? 1.5 : 0.5)))
        // Near the top, go all the way up. Stopping half a row short would leave the title row cut in half under
        // the column letters, at the one offset where it isn't pinned yet.
        if headerRow, r.minY > 0, r.minY <= rowHeight * 0.5 {
            r.size.height += r.minY
            r.origin.y = 0
        }
        scrollToVisible(r)
    }

    func updateSelectionLayers(animated: Bool) {
        let range = rect(for: selection)
        let cursor = rect(for: active)
        CATransaction.begin()
        if animated {
            // Glide between nearby cells; jump across long distances.
            let distance = abs(cursorLayer.frame.midY - cursor.midY) + abs(cursorLayer.frame.midX - cursor.midX)
            CATransaction.setAnimationDuration(distance > 1200 ? 0 : Theme.fast)
            CATransaction.setAnimationTimingFunction(Theme.ease)
        } else {
            CATransaction.setDisableActions(true)
        }
        let actions: [String: CAAction]? = animated ? nil : ["position": NSNull(), "bounds": NSNull()]
        rangeLayer.actions = actions
        cursorLayer.actions = actions
        if animated {
            for l in [rangeLayer, cursorLayer] { l.actions = nil }
            animateFrame(rangeLayer, to: range.insetBy(dx: -0.5, dy: -0.5))
            animateFrame(cursorLayer, to: cursor.insetBy(dx: -1, dy: -1))
        } else {
            rangeLayer.frame = range.insetBy(dx: -0.5, dy: -0.5)
            cursorLayer.frame = cursor.insetBy(dx: -1, dy: -1)
        }
        rangeLayer.isHidden = selection.isSingle
        CATransaction.commit()
    }

    private func animateFrame(_ layer: CALayer, to frame: NSRect) {
        let fromPosition = layer.presentation()?.position ?? layer.position
        let fromBounds = layer.presentation()?.bounds ?? layer.bounds
        layer.frame = frame
        let duration = CATransaction.animationDuration()
        guard duration > 0 else { return }
        let p = CABasicAnimation(keyPath: "position")
        p.fromValue = NSValue(point: fromPosition)
        p.duration = duration
        p.timingFunction = Theme.ease
        let b = CABasicAnimation(keyPath: "bounds")
        b.fromValue = NSValue(rect: fromBounds)
        b.duration = duration
        b.timingFunction = Theme.ease
        layer.add(p, forKey: "position")
        layer.add(b, forKey: "bounds")
    }

    /// A soft flash on cells that just changed, so an edit is felt as well as seen.
    func pulse(_ cells: [CellAddress]) {
        guard !cells.isEmpty, cells.count <= 400, let root = layer else { return }
        let rects = cells.map { rect(for: $0) }.filter { $0.intersects(visibleRect) }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for r in rects {
                let glow = CALayer()
                glow.frame = r.insetBy(dx: 1, dy: 1)
                glow.backgroundColor = Theme.selectionStrong.cgColor
                glow.cornerRadius = 2
                glow.zPosition = 5
                glow.opacity = 0
                root.addSublayer(glow)
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1
                fade.toValue = 0
                fade.duration = Theme.slow
                fade.timingFunction = Theme.ease
                CATransaction.begin()
                CATransaction.setCompletionBlock { glow.removeFromSuperlayer() }
                glow.add(fade, forKey: "fade")
                CATransaction.commit()
            }
        }
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        setHovered(cell(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) { setHovered(nil) }

    func setHovered(_ a: CellAddress?) {
        guard a?.row != hovered?.row || a?.col != hovered?.col else { return }
        let old = hovered
        hovered = a
        for h in [old, a].compactMap({ $0 }) {
            setNeedsDisplay(NSRect(x: visibleRect.minX, y: CGFloat(h.row) * rowHeight - 1, width: visibleRect.width, height: rowHeight + 2))
        }
        (superview?.superview?.superview as? SheetContentView)?.hoverChanged()
    }

    override func mouseDown(with event: NSEvent) {
        let a = cell(at: convert(event.locationInWindow, from: nil))
        if editor != nil {
            commitEditing()
        }
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            select(a, animated: false)
            beginEditing(initial: nil)
            return
        }
        select(a, extend: event.modifierFlags.contains(.shift), animated: !event.modifierFlags.contains(.shift))
        dragging = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        autoscroll(with: event)
        let a = cell(at: convert(event.locationInWindow, from: nil))
        if a != extent { select(a, extend: true, scroll: false) }
    }

    override func mouseUp(with event: NSEvent) { dragging = false }

    override func menu(for event: NSEvent) -> NSMenu? {
        let a = cell(at: convert(event.locationInWindow, from: nil))
        if !selection.contains(a) { select(a, animated: false) }
        return delegate?.gridContextMenu(self)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 120 { beginEditing(initial: nil); return }  // F2
        interpretKeyEvents([event])
    }

    private func move(_ dr: Int, _ dc: Int, extend: Bool = false) {
        let from = extend ? extent : active
        var to = CellAddress(row: max(0, from.row + dr), col: max(0, from.col + dc))
        if !extend && mode != .cells { to = CellAddress(row: max(0, active.row + dr), col: max(0, active.col + dc)) }
        if extend && mode != .cells { mode = .cells }
        select(to, extend: extend)
    }

    /// Moving inside a multi-cell selection with Return/Tab wraps within it, as in other spreadsheets.
    private func advance(_ dr: Int, _ dc: Int) {
        let s = selection
        guard !s.isSingle, mode == .cells else { move(dr, dc); return }
        var r = active.row, c = active.col
        if dc != 0 {
            c += dc
            if c > s.end.col { c = s.start.col; r += 1 } else if c < s.start.col { c = s.end.col; r -= 1 }
            if r > s.end.row { r = s.start.row } else if r < s.start.row { r = s.end.row }
        } else {
            r += dr
            if r > s.end.row { r = s.start.row; c += 1 } else if r < s.start.row { r = s.end.row; c -= 1 }
            if c > s.end.col { c = s.start.col } else if c < s.start.col { c = s.end.col }
        }
        active = CellAddress(row: r, col: c)
        scrollToCell(active)
        updateSelectionLayers(animated: true)
        delegate?.gridSelectionDidChange(self)
    }

    private func edge(_ dr: Int, _ dc: Int, extend: Bool) {
        let used = workbook.usedSize(sheet: sheet)
        let from = extend ? extent : active
        var to = from
        if dr > 0 { to.row = max(used.rows - 1, 0) }
        if dr < 0 { to.row = 0 }
        if dc > 0 { to.col = max(used.cols - 1, 0) }
        if dc < 0 { to.col = 0 }
        if to == from {
            if dr > 0 { to.row = from.row + 1 } else if dc > 0 { to.col = from.col + 1 }
        }
        select(to, extend: extend)
    }

    private var pageRows: Int { max(1, Int(visibleRect.height / rowHeight) - 2) }

    override func moveUp(_ sender: Any?) { move(-1, 0) }
    override func moveDown(_ sender: Any?) { move(1, 0) }
    override func moveLeft(_ sender: Any?) { move(0, -1) }
    override func moveRight(_ sender: Any?) { move(0, 1) }
    override func moveUpAndModifySelection(_ sender: Any?) { move(-1, 0, extend: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { move(1, 0, extend: true) }
    override func moveLeftAndModifySelection(_ sender: Any?) { move(0, -1, extend: true) }
    override func moveRightAndModifySelection(_ sender: Any?) { move(0, 1, extend: true) }
    override func moveToBeginningOfDocument(_ sender: Any?) { edge(-1, 0, extend: false) }
    override func moveToEndOfDocument(_ sender: Any?) { edge(1, 0, extend: false) }
    override func moveToBeginningOfLine(_ sender: Any?) { edge(0, -1, extend: false) }
    override func moveToEndOfLine(_ sender: Any?) { edge(0, 1, extend: false) }
    override func moveToLeftEndOfLine(_ sender: Any?) { edge(0, -1, extend: false) }
    override func moveToRightEndOfLine(_ sender: Any?) { edge(0, 1, extend: false) }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { edge(-1, 0, extend: true) }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { edge(1, 0, extend: true) }
    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) { edge(0, -1, extend: true) }
    override func moveToEndOfLineAndModifySelection(_ sender: Any?) { edge(0, 1, extend: true) }
    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) { edge(0, -1, extend: true) }
    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) { edge(0, 1, extend: true) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { select(CellAddress(row: 0, col: 0)) }
    override func scrollToEndOfDocument(_ sender: Any?) { edge(1, 0, extend: false) }
    override func pageDown(_ sender: Any?) { move(pageRows, 0) }
    override func pageUp(_ sender: Any?) { move(-pageRows, 0) }
    override func scrollPageDown(_ sender: Any?) { move(pageRows, 0) }
    override func scrollPageUp(_ sender: Any?) { move(-pageRows, 0) }
    override func pageDownAndModifySelection(_ sender: Any?) { move(pageRows, 0, extend: true) }
    override func pageUpAndModifySelection(_ sender: Any?) { move(-pageRows, 0, extend: true) }
    override func insertNewline(_ sender: Any?) {
        advance(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1, 0)
    }
    override func insertTab(_ sender: Any?) { advance(0, 1) }
    override func insertBacktab(_ sender: Any?) { advance(0, -1) }
    override func deleteBackward(_ sender: Any?) { clearSelection() }
    override func deleteForward(_ sender: Any?) { clearSelection() }
    override func cancelOperation(_ sender: Any?) {
        if !selection.isSingle { select(active, animated: true) }
        delegate?.grid(self, editingTextDidChange: nil)
    }

    override func insertText(_ insertString: Any) {
        let s = (insertString as? String) ?? (insertString as? NSAttributedString)?.string ?? ""
        guard !s.isEmpty, s.unicodeScalars.allSatisfy({ $0.value >= 32 }) else { return }
        beginEditing(initial: s, byTyping: true)
    }

    override func doCommand(by selector: Selector) {
        if responds(to: selector) { perform(selector, with: nil) }
    }

    @objc func delete(_ sender: Any?) { clearSelection() }

    /// False if the cells couldn't be cleared: part of an array formula can't be.
    @discardableResult
    func clearSelection() -> Bool {
        let s = usedSelection
        var changes: [CellAddress: String] = [:]
        for r in s.rows {
            for c in s.cols {
                let a = CellAddress(row: r, col: c)
                if !workbook.input(sheet: sheet, a).isEmpty { changes[a] = "" }
            }
        }
        return changes.isEmpty || delegate?.grid(self, commit: changes, actionName: "Clear") == true
    }

    // MARK: Editing

    var isEditing: Bool { editor != nil }

    func beginEditing(initial: String?, byTyping: Bool = false) {
        guard editor == nil else { return }
        // Only the first cell of an array formula's range can be typed in. Said before the typing, not after
        // it, when what was typed would be lost.
        if let range = workbook.arrayFormulaRange(sheet: sheet, active), range.start != active {
            delegate?.grid(self, refused: range)
            return
        }
        if mode != .cells { mode = .cells; extent = active; updateSelectionLayers(animated: false) }
        scrollToCell(active)
        let field = CellEditor(frame: .zero)
        field.font = workbook.supportsFonts ? screenFont(cellFont(active), bold: headerRow && active.row == 0)
            : Theme.cellFont(zoom, bold: headerRow && active.row == 0)
        field.delegate = self
        field.stringValue = initial ?? workbook.shownInput(sheet: sheet, active)
        field.zPosition = 20
        editor = field
        editByTyping = byTyping
        addSubview(field)
        layoutEditor()
        window?.makeFirstResponder(field)
        if let text = field.currentEditor() {
            text.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
        cursorLayer.isHidden = true
        setNeedsDisplay(rect(for: active).insetBy(dx: -2, dy: -2))
        delegate?.grid(self, editingTextDidChange: field.stringValue)
    }

    private func layoutEditor() {
        guard let field = editor else { return }
        let cell = rect(for: active)
        let attrs: [NSAttributedString.Key: Any] = [.font: field.font as Any]
        let textWidth = (field.stringValue as NSString).size(withAttributes: attrs).width + Theme.cellPadding * zoom * 2 + 8
        let maxWidth = max(cell.width, visibleRect.maxX - cell.minX - 4)
        let width = min(max(cell.width, textWidth), maxWidth)
        field.frame = NSRect(x: cell.minX - 1, y: cell.minY - 1, width: width + 2, height: cell.height + 2)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = editor else { return }
        layoutEditor()
        delegate?.grid(self, editingTextDidChange: field.stringValue)
    }

    /// Clicking somewhere else (the formula bar, another window) keeps what was typed.
    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = editor, obj.object as AnyObject === field else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.editor === field else { return }
            self.commitEditing()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        switch selector {
        case #selector(insertNewline(_:)):
            commitEditing()
            advance(shift ? -1 : 1, 0)
            return true
        case #selector(insertTab(_:)):
            commitEditing()
            advance(0, 1)
            return true
        case #selector(insertBacktab(_:)):
            commitEditing()
            advance(0, -1)
            return true
        case #selector(cancelOperation(_:)):
            cancelEditing()
            return true
        case #selector(insertNewlineIgnoringFieldEditor(_:)):
            textView.insertText("\n", replacementRange: textView.selectedRange())
            return true
        case #selector(moveUp(_:)) where editByTyping:
            commitEditing(); move(-1, 0); return true
        case #selector(moveDown(_:)) where editByTyping:
            commitEditing(); move(1, 0); return true
        case #selector(moveLeft(_:)) where editByTyping:
            commitEditing(); move(0, -1); return true
        case #selector(moveRight(_:)) where editByTyping:
            commitEditing(); move(0, 1); return true
        default:
            return false
        }
    }

    func commitEditing() {
        guard let field = editor else { return }
        let text = field.stringValue
        finishEditing()
        if text != workbook.shownInput(sheet: sheet, active) {
            delegate?.grid(self, commit: [active: text], actionName: "Typing")
        }
    }

    func cancelEditing() {
        guard editor != nil else { return }
        finishEditing()
        delegate?.grid(self, editingTextDidChange: nil)
    }

    private func finishEditing() {
        guard let field = editor else { return }
        let hadFocus = window?.firstResponder === field.currentEditor() || window?.firstResponder === field
        editor = nil
        field.delegate = nil
        field.removeFromSuperview()
        cursorLayer.isHidden = false
        if hadFocus || window?.firstResponder === window { window?.makeFirstResponder(self) }
        setNeedsDisplay(visibleRect)
    }

    // MARK: Clipboard

    static let cellsType = NSPasteboard.PasteboardType("org.leansheets.cells")
    /// Where Copy, Cut and Paste keep cells: the system's pasteboard. (The app's tests give each grid its own,
    /// so running them doesn't wipe what someone has copied.)
    var pasteboard = NSPasteboard.general

    @objc func copy(_ sender: Any?) { writeClipboard(clipboard(cut: false)) }

    /// Puts the selection on the pasteboard. A cut is marked with the workbook, sheet and edit count, so pasting
    /// it back into the same, unchanged workbook moves the cells as Excel does (formulas that point at them
    /// follow). A copy shifts relative references instead. Array formulas are listed, so they stay array
    /// formulas where they're pasted.
    private func clipboard(cut: Bool) -> (text: String, payload: [String: Any]) {
        let s = usedSelection
        let copied = workbook.copiedCells(sheet: sheet, s, cut: cut)
        var shown: [String] = []
        for r in s.rows {
            let rowShown = s.cols.map { workbook.display(sheet: sheet, CellAddress(row: r, col: $0)).text }
            shown.append(rowShown.map { $0.contains("\t") || $0.contains("\n") ? "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" : $0 }.joined(separator: "\t"))
        }
        let payload: [String: Any] = ["row": s.start.row, "col": s.start.col, "cells": copied.cells,
                                      "arrays": copied.arrays.map(\.plist), "cut": cut,
                                      "prefixes": workbook.functionPrefixes,
                                      "doc": workbook.identifier, "sheet": sheet, "edits": workbook.editCount]
        return (shown.joined(separator: "\n"), payload)
    }

    private func writeClipboard(_ copied: (text: String, payload: [String: Any])) {
        let pb = pasteboard
        pb.clearContents()
        pb.setString(copied.text, forType: .string)
        setClipboardPayload(copied.payload)
    }

    private func setClipboardPayload(_ payload: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            pasteboard.setData(data, forType: GridView.cellsType)
        }
    }

    @objc func cut(_ sender: Any?) {
        // Taken before the cells are cleared, and put on the pasteboard only if they are. A cut that was
        // refused would otherwise be pasted as a move of cells that are still where they were.
        var copied = clipboard(cut: true)
        guard clearSelection() else { return }
        copied.payload["edits"] = workbook.editCount  // after the clear, so any later change makes the cut stale
        writeClipboard(copied)
    }

    @objc func paste(_ sender: Any?) {
        let pb = pasteboard
        var block: [[String]] = []
        var copies: [Workbook.ArrayCopy] = []
        var origin: CellAddress?
        var isCut = false
        var fromSheet: Int?
        if let data = pb.data(forType: GridView.cellsType),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cells = obj["cells"] as? [[String]], let r = obj["row"] as? Int, let c = obj["col"] as? Int {
            block = cells
            copies = (obj["arrays"] as? [Any] ?? []).compactMap { Workbook.ArrayCopy(plist: $0) }
            if obj["doc"] as? String != workbook.identifier {
                // Its array formulas read this workbook's cells now, so they're worked out here.
                copies = copies.map(\.inAnotherWorkbook)
                // Its formulas may use functions this workbook has never seen: they keep the prefixes they had.
                workbook.rememberFunctionPrefixes(obj["prefixes"] as? [String: String] ?? [:])
            }
            origin = CellAddress(row: r, col: c)
            isCut = obj["cut"] as? Bool == true
            fromSheet = obj["sheet"] as? Int
            // A cut from this workbook with nothing changed since: move the cells, like Excel.
            if isCut, obj["doc"] as? String == workbook.identifier, obj["edits"] as? Int == workbook.editCount,
               let from = obj["sheet"] as? Int, from < workbook.sheets.count, !cells.isEmpty {
                let width = max(1, cells.map(\.count).max() ?? 1)
                let moved = CellRange(CellAddress(row: r, col: c), CellAddress(row: r + cells.count - 1, col: c + width - 1))
                let to = selection.start
                // Refused, the cut cells are still on the pasteboard, to be pasted somewhere else.
                guard delegate?.grid(self, moveCells: cells, arrays: copies, from: moved, sheet: from, to: to) == true else { return }
                // Pasting again copies from the new place: the cells as they are there now, since the move
                // rewrote the references between them.
                let landed = workbook.copiedCells(sheet: sheet, CellRange(to, CellAddress(row: to.row + cells.count - 1, col: to.col + width - 1)))
                var payload = obj
                payload["cells"] = landed.cells
                payload["arrays"] = landed.arrays.map(\.plist)
                payload["cut"] = false
                payload["row"] = to.row
                payload["col"] = to.col
                payload["sheet"] = sheet
                setClipboardPayload(payload)
                select(to, animated: false, scroll: false)
                select(CellAddress(row: to.row + cells.count - 1, col: to.col + width - 1), extend: true, animated: true, scroll: false)
                return
            }
        } else if let text = pb.string(forType: .string) {
            block = CSV.pastedBlock(text)
        }
        guard !block.isEmpty else { return }
        let s = selection
        var changes: [CellAddress: String] = [:]
        // A cut that can't be moved, pasted on another sheet: its array formulas read this sheet's cells now.
        if isCut, fromSheet != sheet { copies = copies.map(\.onAnotherSheet) }
        // Where a cut that can't be moved (it's stale, or from another window) came from.
        let cutBlock = isCut ? origin.map { o in
            CellRange(o, CellAddress(row: o.row + block.count - 1, col: o.col + max(1, block.map(\.count).max() ?? 1) - 1))
        } : nil
        // One copied cell fills the whole selection; a block repeats to fill a larger selection.
        let fill = mode == .cells && (s.rowCount % block.count == 0) && (s.colCount % max(1, block[0].count) == 0)
        let rows = fill ? s.rowCount : block.count
        let cols = fill ? s.colCount : (block.map(\.count).max() ?? 1)
        // Each copy of the block has its array formulas in the same places.
        var arrays: [CellAddress: Workbook.ArrayCopy] = [:]
        for copy in copies {
            for dr in stride(from: 0, to: rows, by: block.count) {
                for dc in stride(from: 0, to: cols, by: max(1, block[0].count)) {
                    arrays[CellAddress(row: s.start.row + dr + copy.row, col: s.start.col + dc + copy.col)] = copy
                }
            }
        }
        for dr in 0..<rows {
            for dc in 0..<cols {
                let src = block[dr % block.count]
                let value = dc % max(1, src.count) < src.count ? src[dc % max(1, src.count)] : ""
                let to = CellAddress(row: s.start.row + dr, col: s.start.col + dc)
                if let origin, let moved = cutBlock {
                    changes[to] = Workbook.movedInput(value, block: moved, rows: s.start.row - origin.row, cols: s.start.col - origin.col)
                } else if let origin {
                    let from = CellAddress(row: origin.row + dr % block.count, col: origin.col + dc % max(1, src.count))
                    changes[to] = Workbook.copiedInput(value, from: from, to: to)
                } else {
                    changes[to] = value
                }
            }
        }
        guard delegate?.grid(self, paste: changes, arrays: arrays, actionName: "Paste") == true else { return }
        select(s.start, animated: false, scroll: false)
        select(CellAddress(row: s.start.row + rows - 1, col: s.start.col + cols - 1), extend: true, animated: true, scroll: false)
    }

    @objc func fillDown(_ sender: Any?) { fill(down: true) }
    @objc func fillRight(_ sender: Any?) { fill(down: false) }

    private func fill(down: Bool) {
        let s = usedSelection
        var changes: [CellAddress: String] = [:]
        var arrays: [CellAddress: Workbook.ArrayCopy] = [:]
        // Each cell is a copy of the first one in its column or row; a copy of an array formula is one too.
        func copy(_ src: CellAddress, to cells: [CellAddress]) {
            let copied = workbook.copiedCells(sheet: sheet, CellRange(src, src))
            for to in cells {
                changes[to] = Workbook.copiedInput(copied.cells[0][0], from: src, to: to)
                arrays[to] = copied.arrays.first
            }
        }
        if down {
            guard s.rowCount > 1 else { return }
            for c in s.cols {
                copy(CellAddress(row: s.start.row, col: c), to: ((s.start.row + 1)...s.end.row).map { CellAddress(row: $0, col: c) })
            }
        } else {
            guard s.colCount > 1 else { return }
            for r in s.rows {
                copy(CellAddress(row: r, col: s.start.col), to: ((s.start.col + 1)...s.end.col).map { CellAddress(row: r, col: $0) })
            }
        }
        if !changes.isEmpty { _ = delegate?.grid(self, paste: changes, arrays: arrays, actionName: down ? "Fill Down" : "Fill Right") }
    }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(paste(_:)):
            return pasteboard.availableType(from: [GridView.cellsType, .string]) != nil
        case #selector(fillDown(_:)): return usedSelection.rowCount > 1
        case #selector(fillRight(_:)): return usedSelection.colCount > 1
        default: return true
        }
    }
}

/// Keeps the editor's text on the same baseline and inset as the text drawn in the grid.
final class CenteredTextFieldCell: NSTextFieldCell {
    var inset: CGFloat = Theme.cellPadding - 2

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var r = super.drawingRect(forBounds: rect)
        let h = cellSize(forBounds: rect).height
        if h < r.height {
            r.origin.y += ((r.height - h) / 2).rounded()
            r.size.height = h
        }
        r.origin.x += inset
        r.size.width -= inset
        return r
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

/// The text field laid over a cell while it's being edited.
final class CellEditor: NSTextField {
    var zPosition: CGFloat = 20

    override class var cellClass: AnyClass? {
        get { CenteredTextFieldCell.self }
        set {}
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        isBezeled = false
        drawsBackground = true
        backgroundColor = Theme.canvas
        focusRingType = .none
        usesSingleLineMode = false
        cell?.wraps = false
        cell?.isScrollable = true
        wantsLayer = true
        layer?.borderWidth = 2
        layer?.cornerRadius = 2
        layer?.zPosition = zPosition
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 6
        layer?.shadowOffset = NSSize(width: 0, height: -2)
        layer?.masksToBounds = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = Theme.accent.cgColor
            layer?.backgroundColor = Theme.canvas.cgColor
        }
    }
}
