import AppKit
import UniformTypeIdentifiers
import SheetCore

extension NSToolbarItem.Identifier {
    static let cellRef = NSToolbarItem.Identifier("cellRef")
    static let formula = NSToolbarItem.Identifier("formula")
    static let insert = NSToolbarItem.Identifier("insert")
    static let sort = NSToolbarItem.Identifier("sort")
    static let tableTools = NSToolbarItem.Identifier("tableTools")
    static let search = NSToolbarItem.Identifier("search")
    static let assistant = NSToolbarItem.Identifier("assistant")
}

/// One window per document: toolbar with the formula bar, the grid, and the bottom bar.
final class SheetWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, GridViewDelegate,
    SheetContentDelegate, NSTextFieldDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    let content = SheetContentView(frame: NSRect(x: 0, y: 0, width: 1120, height: 720))
    var grid: GridView { content.grid }
    private weak var sheetOwner: SheetDocument?
    var sheetDocument: SheetDocument? { (document as? SheetDocument) ?? sheetOwner }
    var workbook: Workbook { sheetDocument?.workbook ?? grid.workbook }
    private(set) var sheetIndex = 0

    private var refField: NSTextField { content.formulaBar.ref }
    private var formulaField: NSTextField { content.formulaBar.field }
    /// The built-in assistant, made the first time its panel is opened.
    private(set) lazy var assistant: AssistantController = {
        let made = AssistantController(host: self)
        assistantIfMade = made
        return made
    }()
    private var assistantIfMade: AssistantController?
    private weak var findField: FindField?
    private var searchField: NSTextField? { findField?.field }
    private var query = ""

    init(document: SheetDocument) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.minSize = NSSize(width: 520, height: 320)
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.contentView = content
        window.tabbingMode = .preferred
        sheetOwner = document
        super.init(window: window)
        window.delegate = self
        shouldCascadeWindows = true
        if !window.setFrameUsingName("LeanSheetsWindow") { window.center() }

        let toolbar = NSToolbar(identifier: "SheetToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = false
        window.toolbar = toolbar

        refField.font = Theme.refFont
        refField.textColor = Theme.secondaryText
        refField.alignment = .center
        refField.lineBreakMode = .byTruncatingMiddle
        formulaField.placeholderString = "Value or =formula"
        formulaField.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        formulaField.delegate = self
        formulaField.bezelStyle = .roundedBezel
        formulaField.lineBreakMode = .byTruncatingTail
        formulaField.cell?.isScrollable = true
        formulaField.usesSingleLineMode = true

        content.delegate = self
        grid.delegate = self
        content.bottomBar.onSelectSheet = { [weak self] i in self?.showSheet(i) }
        let zoom = UserDefaults.standard.double(forKey: "zoom")
        if zoom > 0 { grid.zoom = CGFloat(zoom) }

        document.onChange = { [weak self] sheet, cells in self?.documentChanged(sheet: sheet, cells: cells) }
        document.onRefuse = { [weak self] _, range in self?.refuse(range) }
        document.onReload = { [weak self] in self?.reloadAll() }
        document.onExternalChange = { [weak self] cells in self?.fileChangedElsewhere(cells) }
        document.onAssist = { [weak self] sheet, cells in self?.assistantChanged(sheet: sheet, cells: cells) }
        reloadAll()
        // The panel is where it was left: open in a new window if it was open in the last.
        if UserDefaults.standard.bool(forKey: "AssistantOpen") { setAssistant(shown: true, animated: false) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func windowDidLoad() {
        super.windowDidLoad()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        window?.makeFirstResponder(grid)
    }

    func windowWillClose(_ notification: Notification) { assistantIfMade?.close() }

    func windowDidResize(_ notification: Notification) { window?.saveFrame(usingName: "LeanSheetsWindow") }
    func windowDidMove(_ notification: Notification) { window?.saveFrame(usingName: "LeanSheetsWindow") }

    // MARK: Loading

    func reloadAll() {
        grid.workbook = workbook
        showSheet(min(sheetDocument?.currentSheet ?? 0, workbook.sheets.count - 1), force: true)
    }

    func showSheet(_ index: Int, force: Bool = false) {
        guard force || index != sheetIndex else { return }
        if grid.isEditing { grid.commitEditing() }
        grid.lit = []
        sheetIndex = index
        sheetDocument?.currentSheet = index
        grid.workbook = workbook
        grid.sheet = index
        grid.headerRow = workbook.hasHeaderRow(sheet: index)
        grid.fitColumnsToContent()
        grid.reloadData()
        grid.select(CellAddress(row: 0, col: 0), animated: false)
        content.scrollView.contentView.scroll(to: NSPoint(x: -content.scrollView.contentInsets.left, y: -content.scrollView.contentInsets.top))
        content.bottomBar.setSheets(workbook.sheets.map(\.name), selected: index)
        content.refreshHeaders()
        updateMatches()
        updateStatus()
    }

    /// Another program saved over the file and it's been read again. The sheet is redrawn where it stands,
    /// keeping the selection and the scroll position, and the cells that now show something else flash, so
    /// an edit made by an AI agent is seen arriving.
    private func fileChangedElsewhere(_ cells: [CellAddress]) {
        guard workbook.sheets.indices.contains(sheetIndex), !grid.isEditing else { return reloadAll() }
        grid.workbook = workbook
        grid.headerRow = workbook.hasHeaderRow(sheet: sheetIndex)
        grid.reloadData(keepSize: true)
        content.refreshHeaders()
        content.bottomBar.setSheets(workbook.sheets.map(\.name), selected: sheetIndex)
        grid.pulse(cells)
        updateFormulaBar()
        updateMatches()
        updateStatus()
    }

    /// The assistant changed the sheet. It's redrawn like any change, and the cells that now show something
    /// else stay lit until the next change, so what was done can be read off the sheet.
    private func assistantChanged(sheet: Int, cells: [CellAddress]?) {
        // What one answer changes adds up; rows or columns moving puts the earlier cells somewhere else.
        let kept = sheet == sheetIndex && cells != nil ? grid.lit : []
        documentChanged(sheet: sheet, cells: cells)
        guard let cells, !cells.isEmpty else { return }
        grid.lit = kept.union(cells)
        if let first = cells.min() { grid.scrollToCell(first) }
    }

    private func documentChanged(sheet: Int, cells: [CellAddress]?) {
        grid.lit = []
        if sheet != sheetIndex { showSheet(sheet) }
        grid.workbook = workbook
        grid.headerRow = workbook.hasHeaderRow(sheet: sheetIndex)
        grid.reloadData(keepSize: true)
        content.refreshHeaders()
        content.bottomBar.setSheets(workbook.sheets.map(\.name), selected: sheetIndex)
        if let cells, !cells.isEmpty {
            // Undo and redo bring the cells they change into view and select them.
            if let um = sheetDocument?.undoManager, um.isUndoing || um.isRedoing {
                let rows = cells.map(\.row), cols = cells.map(\.col)
                grid.select(CellAddress(row: rows.min()!, col: cols.min()!), animated: true)
                grid.select(CellAddress(row: rows.max()!, col: cols.max()!), extend: true, animated: true, scroll: false)
            }
            grid.pulse(cells)
        }
        updateFormulaBar()
        updateMatches()
        updateStatus()
    }

    // MARK: Grid delegate

    func gridSelectionDidChange(_ grid: GridView) {
        if NSFontPanel.sharedFontPanelExists, NSFontPanel.shared.isVisible { syncFontPanel() }
        content.refreshHeaders()
        updateFormulaBar()
        updateStatus()
    }

    func grid(_ grid: GridView, commit changes: [CellAddress: String], actionName: String) -> Bool {
        sheetDocument?.setInputs(changes, sheet: sheetIndex, actionName: actionName) ?? false
    }

    func grid(_ grid: GridView, paste changes: [CellAddress: String], arrays: [CellAddress: Workbook.ArrayCopy], actionName: String) -> Bool {
        sheetDocument?.paste(changes, arrays: arrays, sheet: sheetIndex, actionName: actionName) ?? false
    }

    func grid(_ grid: GridView, moveCells cells: [[String]], arrays: [Workbook.ArrayCopy], from block: CellRange, sheet: Int, to: CellAddress) -> Bool {
        let onto = sheetIndex
        return sheetDocument?.attempt("Paste", sheet: onto) { book in
            book.moveCells(cells, arrays: arrays, from: block, sheet: sheet, to: to, sheet: onto)
        } ?? false
    }

    func grid(_ grid: GridView, refused range: CellRange) { refuse(range) }

    /// An edit was refused because it would have changed part of the array formula in `range`. An alert, as in
    /// Excel: a line in the status bar would be gone with the next move of the selection.
    private func refuse(_ range: CellRange) {
        // One alert at a time: every key pressed on such a cell asks again.
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "You can't change part of an array formula."
        alert.informativeText = "Cells \(range.description) hold one array formula. Clear, cut, paste over or delete all of them at once, or edit the formula in \(range.start.description)."
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    func grid(_ grid: GridView, editingTextDidChange text: String?) {
        formulaField.stringValue = text ?? workbook.shownInput(sheet: sheetIndex, grid.active)
    }

    func gridDidChangeGeometry(_ grid: GridView) {
        content.needsLayout = true
        content.refreshHeaders()
    }

    func gridContextMenu(_ grid: GridView) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        menu.addItem(withTitle: "Cut", action: #selector(GridView.cut(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Copy", action: #selector(GridView.copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste", action: #selector(GridView.paste(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Clear", action: #selector(GridView.delete(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        let rows = grid.usedSelection.rowCount, cols = grid.usedSelection.colCount
        add(rows > 1 ? "Insert \(rows) Rows Above" : "Insert Row Above", #selector(insertRowAbove(_:)))
        add(rows > 1 ? "Insert \(rows) Rows Below" : "Insert Row Below", #selector(insertRowBelow(_:)))
        add(cols > 1 ? "Insert \(cols) Columns Before" : "Insert Column Before", #selector(insertColumnBefore(_:)))
        add(cols > 1 ? "Insert \(cols) Columns After" : "Insert Column After", #selector(insertColumnAfter(_:)))
        menu.addItem(.separator())
        add(rows > 1 ? "Delete \(rows) Rows" : "Delete Row", #selector(deleteRows(_:)))
        add(cols > 1 ? "Delete \(cols) Columns" : "Delete Column", #selector(deleteColumns(_:)))
        menu.addItem(.separator())
        add("Sort Ascending", #selector(sortAscending(_:)))
        add("Sort Descending", #selector(sortDescending(_:)))
        return menu
    }

    // MARK: Content delegate

    func content(_ view: SheetContentView, setWidth width: CGFloat?, forColumn column: Int) {
        sheetDocument?.perform("Column Width", sheet: sheetIndex) { book in
            book.setColumnWidth(sheet: sheetIndex, column: column, width: width.map { Double($0) })
        }
    }

    func content(_ view: SheetContentView, didSelectSheet index: Int) { showSheet(index) }

    // MARK: Formula bar

    private func updateFormulaBar() {
        let s = grid.selection
        switch grid.selectionMode {
        case .cells: refField.stringValue = s.description
        case .columns: refField.stringValue = "\(CellAddress.columnName(s.start.col)):\(CellAddress.columnName(s.end.col))"
        case .rows: refField.stringValue = "\(s.start.row + 1):\(s.end.row + 1)"
        case .all: refField.stringValue = "All"
        }
        if window?.firstResponder !== formulaField.currentEditor(), !grid.isEditing {
            formulaField.stringValue = workbook.shownInput(sheet: sheetIndex, grid.active)
            // A cell of an array formula's range other than its first can't be typed in, so the field doesn't
            // take typing there: what was typed would only be refused and lost.
            let range = workbook.arrayFormulaRange(sheet: sheetIndex, grid.active)
            formulaField.isEditable = range == nil || range?.start == grid.active
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control === formulaField {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                let text = formulaField.stringValue
                if text != workbook.shownInput(sheet: sheetIndex, grid.active) {
                    sheetDocument?.setInputs([grid.active: text], sheet: sheetIndex, actionName: "Typing")
                }
                window?.makeFirstResponder(grid)
                if selector == #selector(NSResponder.insertNewline(_:)) { grid.insertNewline(nil) } else { grid.insertTab(nil) }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                formulaField.stringValue = workbook.shownInput(sheet: sheetIndex, grid.active)
                window?.makeFirstResponder(grid)
                return true
            default:
                return false
            }
        }
        if control === searchField {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                findNext(nil)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                findField?.text = ""
                query = ""
                updateMatches()
                updateStatus()
                window?.makeFirstResponder(grid)
                return true
            default:
                return false
            }
        }
        return false
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        if obj.object as AnyObject === formulaField, grid.isEditing { grid.commitEditing() }
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as AnyObject === searchField {
            query = searchField?.stringValue ?? ""
            updateMatches()
            updateStatus()
        }
    }

    // MARK: Find

    private func updateMatches() {
        grid.matches = query.isEmpty ? [] : Set(workbook.allMatches(sheet: sheetIndex, query))
    }

    @objc func focusSearch(_ sender: Any?) {
        // The field in the toolbar now. The toolbar can ask for the item again (for its Customise sheet),
        // and the one remembered last may be a copy that's gone.
        func find(in view: NSView?) -> FindField? {
            guard let view else { return nil }
            return view as? FindField ?? view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        if let shown = window?.toolbar?.items.lazy.compactMap({ find(in: $0.view) }).first { findField = shown }
        if let field = searchField, field.window === window { window?.makeFirstResponder(field) }
    }

    @objc func findNext(_ sender: Any?) { find(backwards: false) }
    @objc func findPrevious(_ sender: Any?) { find(backwards: true) }

    @objc func useSelectionForFind(_ sender: Any?) {
        let text = workbook.display(sheet: sheetIndex, grid.active).text
        guard !text.isEmpty else { return }
        query = text
        findField?.text = text
        updateMatches()
        updateStatus()
    }

    private func find(backwards: Bool) {
        guard !query.isEmpty else { focusSearch(nil); return }
        if let hit = workbook.find(sheet: sheetIndex, query, after: grid.active, backwards: backwards) {
            grid.select(hit)
            window?.makeFirstResponder(grid)
            grid.pulse([hit])
        } else {
            NSSound.beep()
        }
    }

    @objc func findAndReplace(_ sender: Any?) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Find and Replace"
        alert.informativeText = "Replaces text in every cell of “\(workbook.sheets[sheetIndex].name)” except formulas. You can undo it."
        let find = NSTextField(frame: NSRect(x: 0, y: 32, width: 280, height: 24))
        find.placeholderString = "Find"
        find.stringValue = query
        let replace = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        replace.placeholderString = "Replace with"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 56))
        box.addSubview(find)
        box.addSubview(replace)
        alert.accessoryView = box
        alert.addButton(withTitle: "Replace All")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = find.stringValue.isEmpty ? find : replace
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn, !find.stringValue.isEmpty else { return }
            var count = 0
            self.sheetDocument?.perform("Replace All", sheet: self.sheetIndex) { book in
                count = book.replaceAll(sheet: self.sheetIndex, find.stringValue, with: replace.stringValue)
            }
            let status: String
            if count > 0 {
                status = "Replaced in \(count) cell\(count == 1 ? "" : "s")"
            } else {
                let matches = self.workbook.allMatches(sheet: self.sheetIndex, find.stringValue)
                if matches.isEmpty {
                    status = "No cells contain “\(find.stringValue)”"
                } else if matches.allSatisfy({ self.workbook.isFormula(sheet: self.sheetIndex, $0) }) {
                    status = "Only formulas contain “\(find.stringValue)”, and Replace All leaves formulas alone"
                } else {
                    status = "Nothing changed"
                }
            }
            self.content.bottomBar.setStatus(status)
        }
    }

    // MARK: Status

    private func updateStatus() {
        if !query.isEmpty {
            let n = grid.matches.count
            content.bottomBar.setStatus(n == 0 ? "No matches" : "\(n) match\(n == 1 ? "" : "es")")
            return
        }
        let s = grid.usedSelection
        if !s.isSingle && s.rowCount * s.colCount <= 2_000_000 {
            var sum = 0.0, count = 0, filled = 0
            var lo = Double.infinity, hi = -Double.infinity
            for r in s.rows {
                for c in s.cols {
                    let a = CellAddress(row: r, col: c)
                    if workbook.input(sheet: sheetIndex, a).isEmpty && workbook.spilledValue(sheet: sheetIndex, a) == nil { continue }
                    filled += 1
                    if case .number(let n) = workbook.value(sheet: sheetIndex, a) {
                        sum += n; count += 1; lo = min(lo, n); hi = max(hi, n)
                    }
                }
            }
            func f(_ n: Double) -> String { NumberFormat.format(n, code: abs(n) >= 1e15 ? "0.00E+00" : "#,##0.##########") }
            if count > 0 {
                content.bottomBar.setFigures([("Sum", f(sum)), ("Average", f(sum / Double(count))), ("Min", f(lo)), ("Max", f(hi)),
                                              ("Count", String(filled))])
            } else {
                content.bottomBar.setStatus(filled == 0 ? "Empty" : "Count \(filled)")
            }
            return
        }
        let used = workbook.usedSize(sheet: sheetIndex)
        let rows = NumberFormat.format(Double(used.rows), code: "#,##0"), cols = NumberFormat.format(Double(used.cols), code: "#,##0")
        content.bottomBar.setStatus(used.rows == 0 ? "Empty sheet" : "\(rows) row\(used.rows == 1 ? "" : "s") × \(cols) column\(used.cols == 1 ? "" : "s")")
    }

    // MARK: Table actions

    @objc func insertRowAbove(_ sender: Any?) { insertRows(below: false) }
    @objc func insertRowBelow(_ sender: Any?) { insertRows(below: true) }
    @objc func insertColumnBefore(_ sender: Any?) { insertColumns(after: false) }
    @objc func insertColumnAfter(_ sender: Any?) { insertColumns(after: true) }

    private func insertRows(below: Bool) {
        if grid.isEditing { grid.commitEditing() }
        let s = grid.usedSelection
        let at = below ? s.end.row + 1 : s.start.row
        let n = s.rowCount
        guard sheetDocument?.attempt(n > 1 ? "Insert Rows" : "Insert Row", sheet: sheetIndex, {
            $0.insertRows(sheet: sheetIndex, at: at, count: n)
        }) == true else { return }
        grid.selectRows(at, at + n - 1)
        grid.pulse((at..<(at + n)).flatMap { r in (0..<max(1, workbook.usedSize(sheet: sheetIndex).cols)).map { CellAddress(row: r, col: $0) } })
    }

    private func insertColumns(after: Bool) {
        if grid.isEditing { grid.commitEditing() }
        let s = grid.usedSelection
        let at = after ? s.end.col + 1 : s.start.col
        let n = s.colCount
        guard sheetDocument?.attempt(n > 1 ? "Insert Columns" : "Insert Column", sheet: sheetIndex, {
            $0.insertColumns(sheet: sheetIndex, at: at, count: n)
        }) == true else { return }
        grid.selectColumns(at, at + n - 1)
    }

    @objc func deleteRows(_ sender: Any?) {
        if grid.isEditing { grid.cancelEditing() }
        let s = grid.usedSelection
        guard sheetDocument?.attempt(s.rowCount > 1 ? "Delete Rows" : "Delete Row", sheet: sheetIndex, {
            $0.deleteRows(sheet: sheetIndex, at: s.start.row, count: s.rowCount)
        }) == true else { return }
        grid.select(CellAddress(row: s.start.row, col: grid.active.col))
    }

    @objc func deleteColumns(_ sender: Any?) {
        if grid.isEditing { grid.cancelEditing() }
        let s = grid.usedSelection
        guard sheetDocument?.attempt(s.colCount > 1 ? "Delete Columns" : "Delete Column", sheet: sheetIndex, {
            $0.deleteColumns(sheet: sheetIndex, at: s.start.col, count: s.colCount)
        }) == true else { return }
        grid.select(CellAddress(row: grid.active.row, col: s.start.col))
    }

    @objc func sortAscending(_ sender: Any?) { sort(ascending: true) }
    @objc func sortDescending(_ sender: Any?) { sort(ascending: false) }

    /// Sorts whole rows by the selected column. A title row stays on top.
    private func sort(ascending: Bool) {
        if grid.isEditing { grid.commitEditing() }
        let s = grid.usedSelection
        let used = workbook.usedSize(sheet: sheetIndex)
        var rows: Range<Int>
        if grid.selectionMode == .cells && s.rowCount > 1 {
            rows = s.start.row..<(s.end.row + 1)
        } else {
            rows = (workbook.hasHeaderRow(sheet: sheetIndex) ? 1 : 0)..<used.rows
        }
        guard rows.count > 1 else { NSSound.beep(); return }
        let column = grid.active.col
        guard sheetDocument?.attempt("Sort", sheet: sheetIndex, {
            $0.sortRows(sheet: sheetIndex, rows: rows, by: column, ascending: ascending)
        }) == true else { return }
        grid.pulse(rows.prefix(200).map { CellAddress(row: $0, col: column) })
    }


    // MARK: Assistant

    var isAssistantShown: Bool { content.sidePanelWidth > 0 }

    @objc func toggleAssistant(_ sender: Any?) { setAssistant(shown: !isAssistantShown, animated: true) }

    /// Opens the panel and asks a question, as if it had been typed there.
    func askAssistant(_ question: String) {
        if !isAssistantShown { setAssistant(shown: true, animated: true) }
        assistant.send(question)
    }

    private func setAssistant(shown: Bool, animated: Bool) {
        UserDefaults.standard.set(shown, forKey: "AssistantOpen")
        if shown { content.sidePanel = assistant.panel }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? Theme.medium : 0
            context.timingFunction = Theme.ease
            context.allowsImplicitAnimation = true
            content.sidePanelWidth = shown ? SheetContentView.sidePanelFullWidth : 0
            content.layoutSubtreeIfNeeded()
        }
        if shown {
            assistant.opened()
            if animated { assistant.panel.focus() }
        } else if window?.firstResponder !== grid {
            window?.makeFirstResponder(grid)
        }
    }

    // MARK: View

    @objc func zoomIn(_ sender: Any?) { setZoom(grid.zoom * 1.15) }
    @objc func zoomOut(_ sender: Any?) { setZoom(grid.zoom / 1.15) }
    @objc func actualSize(_ sender: Any?) { setZoom(1) }

    private func setZoom(_ z: CGFloat) {
        let z = min(3, max(0.5, (z * 100).rounded() / 100))
        if grid.isEditing { grid.commitEditing() }
        grid.zoom = z
        UserDefaults.standard.set(Double(z), forKey: "zoom")
        content.needsLayout = true
        content.refreshHeaders()
        grid.scrollToCell(grid.active)
    }

    // MARK: Fonts

    @objc func toggleBold(_ sender: Any?) { toggleFont("Bold", \.bold) }
    @objc func toggleItalic(_ sender: Any?) { toggleFont("Italic", \.italic) }
    @objc func toggleUnderline(_ sender: Any?) { toggleFont("Underline", \.underline) }
    @objc func toggleStrikethrough(_ sender: Any?) { toggleFont("Strikethrough", \.strike) }

    /// Turns a style on for every selected cell, or off if the active cell already has it.
    private func toggleFont(_ name: String, _ key: WritableKeyPath<CellFont, Bool>) {
        let on = !(workbook.font(sheet: sheetIndex, grid.active)?[keyPath: key] ?? false)
        setFonts(name) { var f = $0; f[keyPath: key] = on; return f }
    }

    /// Font panel changes (typeface, size, weight) for the selected cells.
    @objc func changeFont(_ sender: Any?) {
        guard let manager = sender as? NSFontManager ?? Optional(NSFontManager.shared) else { return }
        let current = grid.screenFont(workbook.font(sheet: sheetIndex, grid.active), bold: false)
        let picked = manager.convert(current)
        let base = workbook.defaultFont
        let baseSize = base.size ?? 11
        let size = (Double(picked.pointSize / grid.zoom) / 13 * baseSize * 2).rounded() / 2
        let systemFamily = NSFont.systemFont(ofSize: 13).familyName
        let family = picked.familyName == systemFamily ? nil : picked.familyName
        let traits = manager.traits(of: picked)
        setFonts("Font") { old in
            var f = old
            f.size = size
            f.name = family ?? base.name
            f.bold = traits.contains(.boldFontMask)
            f.italic = traits.contains(.italicFontMask)
            return f
        }
    }

    @objc func showFonts(_ sender: Any?) {
        guard workbook.supportsFonts else { offerWorkbook(then: nil); return }
        syncFontPanel()
        NSFontManager.shared.target = nil
        NSFontManager.shared.orderFrontFontPanel(sender)
    }

    private func syncFontPanel() {
        guard workbook.supportsFonts else { return }
        let f = grid.screenFont(workbook.font(sheet: sheetIndex, grid.active), bold: false)
        NSFontManager.shared.setSelectedFont(f, isMultiple: false)
    }

    private func setFonts(_ actionName: String, _ change: @escaping (CellFont) -> CellFont) {
        guard workbook.supportsFonts else { offerWorkbook(then: { [weak self] in self?.setFonts(actionName, change) }); return }
        if grid.isEditing { grid.commitEditing() }
        var cells: [CellAddress] = []
        let s = grid.usedSelection
        for r in s.rows { for c in s.cols { cells.append(CellAddress(row: r, col: c)) } }
        if cells.isEmpty { cells = [grid.active] }
        let sheet = sheetIndex
        sheetDocument?.perform(actionName, sheet: sheet) { $0.setFonts(sheet: sheet, cells, change) }
        syncFontPanel()
    }

    /// A CSV holds only text, so bold and fonts would be lost on save. Offer to keep the sheet as a workbook.
    private func offerWorkbook(then action: (() -> Void)?) {
        guard let window, let doc = sheetDocument else { return }
        let alert = NSAlert()
        alert.messageText = "Save as an Excel workbook to use fonts?"
        alert.informativeText = "A CSV file holds only text, so bold, italics and fonts can't be saved in it. Saving a copy as an Excel workbook keeps them. The CSV file isn't changed."
        alert.addButton(withTitle: "Save as Workbook…")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [UTType(FileTypes.xlsx) ?? .data]
            let base = doc.fileURL?.deletingPathExtension().lastPathComponent ?? doc.displayName ?? "Untitled"
            panel.nameFieldStringValue = base + ".xlsx"
            panel.directoryURL = doc.fileURL?.deletingLastPathComponent()
            panel.beginSheetModal(for: window) { result in
                guard result == .OK, let url = panel.url else { return }
                doc.save(to: url, ofType: FileTypes.xlsx, for: .saveAsOperation) { error in
                    if let error { doc.presentError(error); return }
                    action?()
                }
            }
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let fontKeys: [Selector: KeyPath<CellFont, Bool>] = [
            #selector(toggleBold(_:)): \.bold, #selector(toggleItalic(_:)): \.italic,
            #selector(toggleUnderline(_:)): \.underline, #selector(toggleStrikethrough(_:)): \.strike,
        ]
        if let action = item.action, let key = fontKeys[action] {
            item.state = workbook.font(sheet: sheetIndex, grid.active)?[keyPath: key] == true ? .on : .off
            return true
        }
        switch item.action {
        case #selector(findNext(_:)), #selector(findPrevious(_:)): return !query.isEmpty
        case #selector(deleteRows(_:)), #selector(deleteColumns(_:)), #selector(sortAscending(_:)), #selector(sortDescending(_:)):
            return workbook.usedSize(sheet: sheetIndex).rows > 0
        case #selector(actualSize(_:)): return grid.zoom != 1
        case #selector(toggleAssistant(_:)):
            item.title = isAssistantShown ? "Hide Assistant" : "Show Assistant"
            return true
        default: return true
        }
    }

    /// An icon button with a chevron that opens a menu of table commands.
    private func pullDown(symbol: String, label: String, toolTip: String, items: [(String, Selector)]) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.isBordered = false
        button.toolTip = toolTip
        button.setAccessibilityLabel(label)
        let icon = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        button.menu?.addItem(icon)
        button.imagePosition = .imageOnly
        for (title, action) in items {
            button.menu?.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return button
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .tableTools, .search, .assistant]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.tableTools, .insert, .sort, .search, .assistant, .flexibleSpace, .space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .cellRef:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Cell"
            item.view = refField
            refField.translatesAutoresizingMaskIntoConstraints = false
            refField.widthAnchor.constraint(equalToConstant: 56).isActive = true
            return item
        case .formula:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Formula"
            item.view = formulaField
            item.visibilityPriority = .high
            // The formula field takes all the room the title leaves, so there's no dead gap.
            item.minSize = NSSize(width: 200, height: 28)
            item.maxSize = NSSize(width: 10000, height: 28)
            formulaField.translatesAutoresizingMaskIntoConstraints = false
            formulaField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
            formulaField.widthAnchor.constraint(lessThanOrEqualToConstant: 10000).isActive = true
            return item
        case .tableTools:
            // Insert and Sort share one Liquid Glass capsule, drawn here because the transparent titlebar
            // leaves plain toolbar items without one.
            let insert = pullDown(symbol: "plus.rectangle.on.rectangle", label: "Insert", toolTip: "Insert rows or columns",
                                  items: [("Row Above", #selector(insertRowAbove(_:))), ("Row Below", #selector(insertRowBelow(_:))),
                                          ("Column Before", #selector(insertColumnBefore(_:))), ("Column After", #selector(insertColumnAfter(_:)))])
            let sort = pullDown(symbol: "arrow.up.arrow.down", label: "Sort", toolTip: "Sort rows by the selected column",
                                items: [("Sort A to Z (smallest first)", #selector(sortAscending(_:))),
                                        ("Sort Z to A (largest first)", #selector(sortDescending(_:)))])
            // Each button has a plate that shows under the pointer, 4 pt inside the capsule.
            let stack = NSStackView(views: [HoverPlate(around: insert), HoverPlate(around: sort)])
            stack.spacing = 0
            stack.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
            let capsule = SheetContentView.makeGlass(around: stack, cornerRadius: 16)
            capsule.translatesAutoresizingMaskIntoConstraints = false
            capsule.heightAnchor.constraint(equalToConstant: 32).isActive = true
            capsule.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Table"
            item.view = capsule
            return item
        case .insert:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "Insert"
            item.toolTip = "Insert rows or columns"
            item.image = NSImage(systemSymbolName: "plus.rectangle.on.rectangle", accessibilityDescription: "Insert")
            let menu = NSMenu()
            for (title, action) in [("Row Above", #selector(insertRowAbove(_:))), ("Row Below", #selector(insertRowBelow(_:))),
                                    ("Column Before", #selector(insertColumnBefore(_:))), ("Column After", #selector(insertColumnAfter(_:)))] {
                menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
            }
            item.menu = menu
            item.showsIndicator = true
            return item
        case .sort:
            // One labelled menu, like Insert: bare up/down arrows read as "move", not "sort".
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "Sort"
            item.toolTip = "Sort rows by the selected column"
            item.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: "Sort")
            let menu = NSMenu()
            for (title, action) in [("Sort A to Z  (smallest first)", #selector(sortAscending(_:))),
                                    ("Sort Z to A  (largest first)", #selector(sortDescending(_:)))] {
                menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
            }
            item.menu = menu
            item.showsIndicator = true
            return item
        case .search:
            // Find sits in a glass capsule of its own, the same height and shape as the tools beside it. The
            // system's search item has no visible field under the transparent titlebar.
            let find = FindField(placeholder: "Find")
            find.field.delegate = self
            find.onClear = { [weak self] in
                self?.query = ""
                self?.updateMatches()
                self?.updateStatus()
            }
            let capsule = SheetContentView.makeGlass(around: find, cornerRadius: 16)
            capsule.translatesAutoresizingMaskIntoConstraints = false
            find.translatesAutoresizingMaskIntoConstraints = false
            // 240 pt wide when there's room, narrowing to 120 in a small window so it stays in the toolbar.
            let preferred = capsule.widthAnchor.constraint(equalToConstant: 240)
            preferred.priority = .defaultLow
            NSLayoutConstraint.activate([
                capsule.heightAnchor.constraint(equalToConstant: 32),
                capsule.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
                capsule.widthAnchor.constraint(lessThanOrEqualToConstant: 240),
                preferred,
                find.leadingAnchor.constraint(equalTo: capsule.leadingAnchor),
                find.trailingAnchor.constraint(equalTo: capsule.trailingAnchor),
                find.topAnchor.constraint(equalTo: capsule.topAnchor),
                find.bottomAnchor.constraint(equalTo: capsule.bottomAnchor),
            ])
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Find"
            item.view = capsule
            // Find is reached from the keyboard, so it's the last thing to leave a crowded toolbar.
            item.visibilityPriority = .high
            // Only the one that goes in the toolbar: the Customise sheet asks for a copy of its own.
            if flag { findField = find }
            return item
        case .assistant:
            // One button in a capsule of its own, the same shape as the tools and Find beside it.
            let button = NSButton()
            button.isBordered = false
            button.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Assistant")?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
            button.toolTip = "Ask the assistant about this sheet"
            button.target = self
            button.action = #selector(toggleAssistant(_:))
            button.setAccessibilityLabel("Assistant")
            let stack = NSStackView(views: [HoverPlate(around: button)])
            stack.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
            let capsule = SheetContentView.makeGlass(around: stack, cornerRadius: 16)
            capsule.translatesAutoresizingMaskIntoConstraints = false
            capsule.heightAnchor.constraint(equalToConstant: 32).isActive = true
            capsule.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Assistant"
            item.view = capsule
            item.visibilityPriority = .high
            return item
        default:
            return nil
        }
    }
}
