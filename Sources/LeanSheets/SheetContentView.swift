import AppKit
import SheetCore

protocol SheetContentDelegate: AnyObject {
    func content(_ view: SheetContentView, setWidth width: CGFloat?, forColumn column: Int)
    func content(_ view: SheetContentView, didSelectSheet index: Int)
}

/// Lays out the grid with its column and row headers, the sticky title row and the bar along the bottom.
/// The grid fills everything the window gives it, edge to edge.
final class SheetContentView: NSView {
    weak var delegate: SheetContentDelegate?
    let grid = GridView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    let scrollView = NSScrollView()
    let columnHeader = ColumnHeaderView()
    let rowHeader = RowHeaderView()
    let corner = CornerView()
    let sticky = StickyRowView()
    let bottomBar = BottomBar()
    /// The cell reference and the formula field, full width under the toolbar.
    let formulaBar = FormulaBar()
    /// Translucent ground behind the toolbar, formula bar and column letters. The sheet scrolls under it, and
    /// `topFade` turns it solid again towards the top.
    private let topSurface: NSView = SheetContentView.makeEdgeSurface()
    /// Fades the top glass back to solid chrome towards the window's top edge, so the sheet shows through the
    /// column letters and is gone by the toolbar.
    private let topFade = TopFadeView()
    /// The same ground behind the row numbers, which the sheet scrolls under sideways.
    private let sideSurface: NSView = SheetContentView.makeEdgeSurface()

    /// The assistant's panel, down the window's right edge when it's open. The sheet keeps everything to its left.
    var sidePanel: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let sidePanel { addSubview(sidePanel) }
            needsLayout = true
        }
    }
    /// How much of the window the panel has: its full width when open, and none when closed.
    var sidePanelWidth: CGFloat = 0 { didSet { needsLayout = true } }
    static let sidePanelFullWidth: CGFloat = 340

    private static func makeEdgeSurface() -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 0
            glass.contentView = NSView()
            return glass
        }
        #endif
        let v = NSVisualEffectView()
        v.material = .titlebar
        v.blendingMode = .withinWindow
        v.state = .followsWindowActiveState
        return v
    }
    /// The see-through surface the bottom bar floats on: Liquid Glass on macOS 26 and later, the translucent
    /// material before that. Only floating controls get glass; cells and headers stay solid so figures read crisply.
    private lazy var barSurface: NSView = SheetContentView.makeGlass(around: bottomBar, cornerRadius: Theme.bottomBarHeight / 2)

    static func makeGlass(around content: NSView, cornerRadius: CGFloat) -> NSView {
        #if compiler(>=6.2)  // Xcode 26 SDK or later
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            return glass
        }
        #endif
        let blur = NSVisualEffectView()
        blur.material = .headerView
        blur.blendingMode = .withinWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = cornerRadius
        blur.layer?.masksToBounds = true
        content.autoresizingMask = [.width, .height]
        blur.addSubview(content)
        return blur
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scrollView.documentView = grid
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.canvas
        scrollView.contentView.postsBoundsChangedNotifications = true
        for v in [scrollView, topSurface, topFade, sideSurface, formulaBar, columnHeader, rowHeader, corner, sticky, barSurface] as [NSView] { addSubview(v) }
        // The sheet runs under the floating bar; the last rows can still scroll clear of it.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: SheetContentView.barClearance, right: 0)
        for v in [columnHeader, rowHeader, corner, sticky] as [HeaderBase] { v.content = self }
        sticky.alphaValue = 0
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
    }

    required init?(coder: NSCoder) { fatalError() }

    var headerHeight: CGFloat { (Theme.headerHeight * grid.zoom).rounded() }
    var rowHeaderWidth: CGFloat {
        let digits = CGFloat(String(grid.virtualRows).count)
        return max(40, (digits * 7.5 + 20) * grid.zoom).rounded()
    }

    /// Space under the last row so it can scroll above the floating bar.
    static let barClearance: CGFloat = Theme.bottomBarHeight + 16

    override func layout() {
        super.layout()
        // The panel never takes more than half the window, so there's always a sheet to see beside it.
        let side = sidePanel == nil ? 0 : min(sidePanelWidth, (bounds.width / 2).rounded())
        let w = bounds.width - side, h = bounds.height
        sidePanel?.frame = NSRect(x: w, y: 0, width: max(side, min(SheetContentView.sidePanelFullWidth, (bounds.width / 2).rounded())), height: h)
        sidePanel?.isHidden = side == 0
        // The window's content runs under the toolbar; everything above the grid is see-through.
        let top = safeAreaInsets.top
        let fb = FormulaBar.height
        let hh = headerHeight, rw = rowHeaderWidth, bar = Theme.bottomBarHeight
        let gridTop = top + fb + hh
        topSurface.frame = NSRect(x: 0, y: 0, width: w, height: gridTop)
        // The column letters keep clear glass; the fade starts above them. It runs the window's whole width,
        // so the toolbar sits on one ground and the panel begins beneath it.
        topFade.frame = NSRect(x: 0, y: 0, width: bounds.width, height: gridTop - hh)
        formulaBar.frame = NSRect(x: 0, y: top, width: w, height: fb)
        corner.frame = NSRect(x: 0, y: top + fb, width: rw, height: hh)
        columnHeader.frame = NSRect(x: rw, y: top + fb, width: w - rw, height: hh)
        rowHeader.frame = NSRect(x: 0, y: gridTop, width: rw, height: h - gridTop)
        sideSurface.frame = rowHeader.frame
        // The sheet runs under the row numbers too, so they float on glass like the column letters.
        scrollView.frame = NSRect(x: 0, y: 0, width: w, height: h)
        if scrollView.contentInsets.top != gridTop || scrollView.contentInsets.left != rw {
            let wasAtTop = scrollOffset.y <= 0, wasAtLeft = scrollOffset.x <= 0
            let keep = scrollOffset
            scrollView.contentInsets = NSEdgeInsets(top: gridTop, left: rw, bottom: SheetContentView.barClearance, right: 0)
            scrollView.scrollerInsets = NSEdgeInsets(top: gridTop, left: 0, bottom: 0, right: 0)
            let x = wasAtLeft ? -rw : keep.x - rw, y = wasAtTop ? -gridTop : keep.y - gridTop
            scrollView.contentView.scroll(to: NSPoint(x: x, y: y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        // The horizontal scroller runs along the window's edge, under the floating bar.
        barSurface.frame = NSRect(x: 8, y: h - bar - 16, width: w - 16, height: bar)
        if !(barSurface is NSVisualEffectView) { bottomBar.frame = barSurface.bounds }
        layoutSticky()
        grid.updateVirtualSize()
    }

    private func layoutSticky() {
        let clipWidth = scrollView.contentView.bounds.width - rowHeaderWidth
        sticky.frame = NSRect(x: rowHeaderWidth, y: safeAreaInsets.top + FormulaBar.height + headerHeight, width: clipWidth, height: grid.rowHeight + 1)
    }

    /// Scroll position measured from the top of the sheet (the clip view's origin sits above it by the top inset).
    var scrollOffset: NSPoint {
        let o = scrollView.contentView.bounds.origin
        return NSPoint(x: o.x + scrollView.contentInsets.left, y: o.y + scrollView.contentInsets.top)
    }

    @objc private func scrolled() {
        grid.updateVirtualSize()
        columnHeader.needsDisplay = true
        rowHeader.needsDisplay = true
        updateSticky()
        window?.invalidateCursorRects(for: columnHeader)
        window?.invalidateCursorRects(for: rowHeader)
    }

    /// The title row slides into view once it has scrolled off the top.
    func updateSticky() {
        let show = grid.headerRow && scrollOffset.y > grid.rowHeight * 0.5
        sticky.needsDisplay = true
        if show != (sticky.alphaValue > 0.5) {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Theme.medium
                sticky.animator().alphaValue = show ? 1 : 0
            }
        }
    }

    func refreshHeaders() {
        needsLayout = true
        columnHeader.needsDisplay = true
        rowHeader.needsDisplay = true
        corner.needsDisplay = true
        updateSticky()
    }

    func hoverChanged() {
        columnHeader.needsDisplay = true
        rowHeader.needsDisplay = true
    }
}

// MARK: - Top fade

/// A wash of the window's own colour over the top glass: solid at the window's top edge, clear at its lower edge.
/// It eases in and out so no line shows where it starts or ends.
final class TopFadeView: NSView {
    /// Opacity from the top edge down to the lower edge, evenly spaced (a smoothstep curve).
    private static let alphas: [CGFloat] = [1, 0.9, 0.65, 0.35, 0.1, 0]

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Resolved here, in the view's current appearance. The clear end is the same colour at zero alpha, because
        // fading to transparent black would grey the middle of the ramp.
        let chrome = Theme.chrome.usingColorSpace(.sRGB) ?? Theme.chrome
        let colors = TopFadeView.alphas.map { chrome.withAlphaComponent($0) }
        var stops = (0..<colors.count).map { CGFloat($0) / CGFloat(colors.count - 1) }
        guard let gradient = NSGradient(colors: colors, atLocations: &stops, colorSpace: .sRGB) else { return }
        gradient.draw(from: NSPoint(x: 0, y: 0), to: NSPoint(x: 0, y: bounds.height), options: [])
    }
}

// MARK: - Headers

class HeaderBase: NSView {
    weak var content: SheetContentView?
    var grid: GridView { content!.grid }
    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class ColumnHeaderView: HeaderBase {
    private var resizing: (column: Int, startX: CGFloat, startWidth: CGFloat)?
    private var dragAnchor: Int?

    private func boundary(near x: CGFloat) -> Int? {
        let gx = x + (content?.scrollOffset.x ?? 0)
        let c = grid.columns.column(at: gx)
        if abs(grid.columns.x(c + 1) - gx) <= 4 { return c }
        if c > 0 && abs(grid.columns.x(c) - gx) <= 4 { return c - 1 }
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let content else { return }
        let ox = content.scrollOffset.x
        let first = grid.columns.column(at: ox), last = grid.columns.column(at: ox + bounds.width)
        let sel = grid.selection
        let font = Theme.headerFont(grid.zoom)
        for c in first...last {
            let x = grid.columns.x(c) - ox, w = grid.columns.width(c)
            let r = NSRect(x: x, y: 0, width: w, height: bounds.height)
            let selected = sel.cols.contains(c)
            let whole = grid.selectionMode == .columns || grid.selectionMode == .all
            if selected {
                (whole ? Theme.selectionStrong : Theme.headerSelected).setFill()
                r.fill()
            } else if grid.hovered?.col == c {
                Theme.hover.setFill()
                r.fill()
            }
            let name = CellAddress.columnName(c) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: selected ? Theme.text : Theme.secondaryText]
            let size = name.size(withAttributes: attrs)
            name.draw(at: NSPoint(x: x + (w - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
            Theme.gridLine.setFill()
            NSRect(x: (x + w).rounded() - 1, y: 0, width: 1, height: bounds.height).fill()
        }
        Theme.headerLine.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    override func resetCursorRects() {
        guard let content else { return }
        let ox = content.scrollOffset.x
        let first = grid.columns.column(at: ox), last = grid.columns.column(at: ox + bounds.width)
        for c in first...last {
            addCursorRect(NSRect(x: grid.columns.x(c + 1) - ox - 4, y: 0, width: 8, height: bounds.height), cursor: .resizeLeftRight)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if grid.isEditing { grid.commitEditing() }
        window?.makeFirstResponder(grid)
        if let c = boundary(near: p.x) {
            if event.clickCount == 2 { autofit(c); return }
            resizing = (c, p.x, grid.columns.width(c))
            return
        }
        let c = grid.columns.column(at: p.x + (content?.scrollOffset.x ?? 0))
        if event.modifierFlags.contains(.shift), grid.selectionMode == .columns {
            grid.selectColumns(grid.active.col, c)
        } else {
            grid.selectColumns(c, c)
        }
        dragAnchor = grid.active.col
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let r = resizing {
            let width = max(Theme.minColumnWidth * grid.zoom, r.startWidth + p.x - r.startX)
            grid.columns.widths[r.column] = width / grid.zoom
            grid.needsDisplay = true
            grid.updateSelectionLayers(animated: false)
            needsDisplay = true
            content?.sticky.needsDisplay = true
            return
        }
        if let anchor = dragAnchor {
            grid.selectColumns(anchor, grid.columns.column(at: p.x + (content?.scrollOffset.x ?? 0)))
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let r = resizing, let content {
            content.delegate?.content(content, setWidth: grid.columns.widths[r.column].map { $0 }, forColumn: r.column)
            window?.invalidateCursorRects(for: self)
        }
        resizing = nil
        dragAnchor = nil
    }

    /// Double-clicking a column edge fits the column to its widest entry.
    private func autofit(_ c: Int) {
        guard let content else { return }
        let used = grid.workbook.usedSize(sheet: grid.sheet)
        var widest: CGFloat = 0
        let font = Theme.cellFont(1), bold = Theme.cellFont(1, bold: true)
        for r in 0..<min(used.rows, 5000) {
            let text = grid.workbook.display(sheet: grid.sheet, CellAddress(row: r, col: c)).text
            guard !text.isEmpty else { continue }
            let attrs: [NSAttributedString.Key: Any] = [.font: grid.headerRow && r == 0 ? bold : font]
            widest = max(widest, (text as NSString).size(withAttributes: attrs).width)
        }
        let width = widest == 0 ? nil : min(600, ceil(widest + Theme.cellPadding * 2 + 4))
        content.delegate?.content(content, setWidth: width, forColumn: c)
    }
}

final class RowHeaderView: HeaderBase {
    private var dragAnchor: Int?

    override func draw(_ dirtyRect: NSRect) {
        guard let content else { return }
        let oy = content.scrollOffset.y
        let rh = grid.rowHeight
        let first = grid.row(at: oy), last = grid.row(at: oy + bounds.height)
        let sel = grid.selection
        let font = Theme.headerFont(grid.zoom)
        let pinned = grid.headerRow && oy > rh * 0.5
        for r in first...last {
            let y = CGFloat(r) * rh - oy
            if pinned && y < rh { continue }  // under row 1's pinned number
            let rect = NSRect(x: 0, y: y, width: bounds.width, height: rh)
            let selected = sel.rows.contains(r)
            let whole = grid.selectionMode == .rows || grid.selectionMode == .all
            if selected {
                (whole ? Theme.selectionStrong : Theme.headerSelected).setFill()
                rect.fill()
            } else if grid.hovered?.row == r {
                Theme.hover.setFill()
                rect.fill()
            }
            let label = String(r + 1) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: selected ? Theme.text : Theme.secondaryText]
            let size = label.size(withAttributes: attrs)
            label.draw(at: NSPoint(x: bounds.width - size.width - 8, y: y + (rh - size.height) / 2), withAttributes: attrs)
            Theme.gridLine.setFill()
            NSRect(x: 0, y: (y + rh).rounded() - 1, width: bounds.width, height: 1).fill()
        }
        // Row 1's number stays pinned beside the pinned title row.
        if pinned {
            let pin = NSRect(x: 0, y: 0, width: bounds.width, height: rh + 1)
            if sel.rows.contains(0) { Theme.headerSelected.setFill(); pin.fill() }
            let label = "1" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: sel.rows.contains(0) ? Theme.text : Theme.secondaryText]
            let size = label.size(withAttributes: attrs)
            label.draw(at: NSPoint(x: bounds.width - size.width - 8, y: (rh - size.height) / 2), withAttributes: attrs)
            Theme.headerLine.setFill()
            NSRect(x: 0, y: rh, width: bounds.width, height: 1).fill()
        }
        Theme.headerLine.setFill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if grid.isEditing { grid.commitEditing() }
        window?.makeFirstResponder(grid)
        if grid.headerRow, (content?.scrollOffset.y ?? 0) > grid.rowHeight * 0.5, p.y < grid.rowHeight {
            grid.selectRows(0, 0)
            return
        }
        let r = grid.row(at: p.y + (content?.scrollOffset.y ?? 0))
        if event.modifierFlags.contains(.shift), grid.selectionMode == .rows {
            grid.selectRows(grid.active.row, r)
        } else {
            grid.selectRows(r, r)
        }
        dragAnchor = grid.active.row
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor = dragAnchor else { return }
        let p = convert(event.locationInWindow, from: nil)
        grid.selectRows(anchor, grid.row(at: p.y + (content?.scrollOffset.y ?? 0)))
    }

    override func mouseUp(with event: NSEvent) { dragAnchor = nil }
}

final class CornerView: HeaderBase {
    override func draw(_ dirtyRect: NSRect) {
        if grid.selectionMode == .all {
            Theme.selectionStrong.setFill()
            bounds.fill()
        }
        // A small corner mark: click here to select everything. It sits on the row numbers' right edge.
        // It's centred in the header's height, and shrinks with the header when zoomed out.
        let mark = NSBezierPath()
        let s = min(8, (bounds.height / 3).rounded()), inset: CGFloat = 8
        let bottom = bounds.maxY - ((bounds.height - s) / 2).rounded()
        mark.move(to: NSPoint(x: bounds.maxX - inset, y: bottom - s))
        mark.line(to: NSPoint(x: bounds.maxX - inset, y: bottom))
        mark.line(to: NSPoint(x: bounds.maxX - inset - s, y: bottom))
        mark.close()
        Theme.tertiaryText.setFill()
        mark.fill()
        Theme.headerLine.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
    }

    override func mouseDown(with event: NSEvent) {
        if grid.isEditing { grid.commitEditing() }
        window?.makeFirstResponder(grid)
        grid.selectAll(nil)
    }
}

/// Row 1, pinned under the column letters while the sheet scrolls, when it holds column titles.
final class StickyRowView: HeaderBase {
    override func draw(_ dirtyRect: NSRect) {
        guard let content else { return }
        let ox = content.scrollOffset.x
        Theme.canvas.setFill()
        bounds.fill()
        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform()
        t.translateX(by: -ox, yBy: 0)
        t.concat()
        grid.paint(area: NSRect(x: ox, y: 0, width: bounds.width, height: grid.rowHeight), firstRow: 0, lastRow: 0, sticky: true)
        NSGraphicsContext.restoreGraphicsState()
        Theme.headerLine.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if grid.isEditing { grid.commitEditing() }
        window?.makeFirstResponder(grid)
        grid.select(CellAddress(row: 0, col: grid.columns.column(at: p.x + (content?.scrollOffset.x ?? 0))),
                    extend: event.modifierFlags.contains(.shift), scroll: false)
    }
}

// MARK: - Bottom bar

/// Sheet tabs on the left, a live summary of the selection on the right.
final class BottomBar: NSView {
    var onSelectSheet: ((Int) -> Void)?
    private var names: [String] = []
    private var selected = 0
    private var tabFrames: [NSRect] = []
    private let pill = CALayer()
    /// A fainter plate under the pointer, on a tab that isn't the chosen one.
    private let hoverPill = CALayer()
    private var hoveredTab: Int? { didSet { if hoveredTab != oldValue { layoutTabs(animated: false) } } }
    private var labels: [CATextLayer] = []
    private let status = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        pill.cornerRadius = (Theme.bottomBarHeight - 8) / 2
        hoverPill.cornerRadius = pill.cornerRadius
        layer?.addSublayer(hoverPill)
        layer?.addSublayer(pill)
        status.font = Theme.barFont
        status.textColor = Theme.text
        status.alignment = .right
        status.lineBreakMode = .byTruncatingHead
        status.wantsLayer = true
        addSubview(status)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setSheets(_ names: [String], selected: Int) {
        let animate = names == self.names && selected != self.selected
        self.names = names
        self.selected = selected
        layoutTabs(animated: animate)
        needsDisplay = true
    }

    /// Changes the status line with a short cross-fade.
    func setStatus(_ text: String) { setFigures([("", text)]) }

    /// Shows labelled figures, such as Sum and Average. The figures are in the text colour and their labels in the
    /// secondary one, so the numbers are what's read first.
    func setFigures(_ figures: [(label: String, value: String)]) {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        style.lineBreakMode = .byTruncatingHead
        let line = NSMutableAttributedString()
        for (i, f) in figures.enumerated() {
            if i > 0 { line.append(NSAttributedString(string: "    ")) }
            if !f.label.isEmpty { line.append(NSAttributedString(string: f.label + " ", attributes: [.foregroundColor: Theme.secondaryText])) }
            line.append(NSAttributedString(string: f.value, attributes: [.foregroundColor: Theme.text]))
        }
        line.addAttributes([.font: Theme.barFont, .paragraphStyle: style], range: NSRange(location: 0, length: line.length))
        guard line.string != status.stringValue else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = Theme.fast
        status.layer?.add(fade, forKey: "fade")
        status.attributedStringValue = line
    }

    override func layout() {
        super.layout()
        layoutTabs(animated: false)
    }

    private func layoutTabs(animated: Bool) {
        let font = Theme.tabFont
        var x: CGFloat = 4
        tabFrames = names.map { name in
            let w = ceil((name as NSString).size(withAttributes: [.font: font]).width) + 24
            defer { x += w + 4 }
            return NSRect(x: x, y: 4, width: w, height: max(0, bounds.height - 8))
        }
        let tabsEnd = x + 8
        status.frame = NSRect(x: tabsEnd, y: (bounds.height - 16) / 2, width: max(0, bounds.width - tabsEnd - 16), height: 16)
        guard selected < tabFrames.count else { return }
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(Theme.medium)
            CATransaction.setAnimationTimingFunction(Theme.ease)
        } else {
            CATransaction.setDisableActions(true)
        }
        pill.frame = tabFrames[selected]
        CATransaction.commit()

        // Labels sit above the pill, so it slides under them.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while labels.count < names.count {
            let l = CATextLayer()
            l.alignmentMode = .center
            l.truncationMode = .end
            layer?.addSublayer(l)
            labels.append(l)
        }
        while labels.count > names.count { labels.removeLast().removeFromSuperlayer() }
        let scale = window?.backingScaleFactor ?? 2
        let hovered = hoveredTab.flatMap { $0 < tabFrames.count && $0 != selected ? $0 : nil }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            pill.backgroundColor = Theme.selectionStrong.cgColor
            hoverPill.backgroundColor = (hovered == nil ? NSColor.clear : Theme.controlHover).cgColor
            if let hovered { hoverPill.frame = tabFrames[hovered] }
            for (i, l) in labels.enumerated() {
                l.string = NSAttributedString(string: names[i], attributes: [
                    .font: font, .foregroundColor: i == selected || i == hovered ? Theme.text : Theme.secondaryText])
                l.contentsScale = scale
                let f = tabFrames[i]
                l.frame = NSRect(x: f.minX, y: f.midY - 8, width: f.width, height: 16)
            }
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layoutTabs(animated: false)
        needsDisplay = true
    }


    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let i = tabFrames.firstIndex(where: { $0.contains(p) }), i != selected { onSelectSheet?(i) }
    }

    // A tab answers the pointer before it's clicked, as the toolbar's buttons do.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { hoveredTab = nil }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hoveredTab = tabFrames.firstIndex { $0.contains(p) }
    }
}

final class FormulaBar: NSView {
    static let height: CGFloat = 36
    let ref = NSTextField(labelWithString: "A1")
    let field = NSTextField()
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(ref)
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        // The reference sits over the row numbers' column; the field runs to the window's edge.
        let refWidth: CGFloat = 64
        ref.frame = NSRect(x: 8, y: (bounds.height - 16) / 2, width: refWidth - 8, height: 16)
        field.frame = NSRect(x: refWidth + 4, y: 6, width: bounds.width - refWidth - 12, height: bounds.height - 12)
    }

    override func draw(_ dirtyRect: NSRect) {}
}
