import Foundation

/// What an .xlsx cell looked like in the file, so an unedited cell is written back exactly as it was read.
struct XLSXCell: Equatable {
    var attrs: [XMLAttribute]  // everything but r
    var inner: String  // the raw XML inside <c>
    var style: Int?
    var originalInput: String
    var originalValue: CellValue  // for formulas, the cached result
    var shared: Bool  // part of a shared formula; always written out in full
    /// For an array (Ctrl-Shift-Enter or spilling) formula, how far its range reaches past this cell (0,0 for
    /// one cell). It's written back as an array formula.
    var arrayExtent: CellAddress?
    var array: Bool { arrayExtent != nil }
    /// Whether Lean Sheets works the array formula out itself: true when, at open, its result matched the
    /// file's for every cell. Otherwise it keeps showing the file's result.
    var arrayLive = false
    /// For a value cell inside a multi-cell array formula, where it sits in the array (row and column offset).
    var arrayMember: CellAddress?
}

/// The parts of a worksheet's XML that Lean Sheets doesn't model, kept verbatim.
struct XLSXSheetState: Equatable {
    var path: String
    var ns: String  // element prefix, usually ""
    var prefix: String  // XML before <sheetData>
    var suffix: String  // XML after </sheetData>
    var cells: [CellAddress: XLSXCell] = [:]
    /// Each array formula as the file had it, by where the file had it. One that's still there, unchanged, is
    /// written back exactly as it was; `cells` can't tell, because its entries move with their rows.
    var fileArrays: [CellAddress: XLSXCell] = [:]
    var rowAttrs: [Int: [XMLAttribute]] = [:]
    var colAttrs: [Int: [XMLAttribute]] = [:]
}

public struct Sheet: Equatable {
    public var name: String
    /// What's typed in each cell: "=SUM(A1:A3)", "42", "hello". Rows can be ragged; missing cells are empty.
    public internal(set) var rows: [[String]]
    /// Custom column widths in points.
    public var columnWidths: [Int: Double] = [:]
    public var defaultColumnWidth: Double?
    var xlsx: XLSXSheetState?
    /// For CSV: each row as read (its fields and its exact text), kept in step with inserts and deletes.
    var originalRows: [(fields: [String], text: String)?] = []
    /// Fonts set in Lean Sheets, by cell. They're written into the workbook's styles on save.
    public internal(set) var fontEdits: [CellAddress: CellFont] = [:]

    public static func == (a: Sheet, b: Sheet) -> Bool {
        a.name == b.name && a.rows == b.rows && a.columnWidths == b.columnWidths && a.xlsx == b.xlsx && a.fontEdits == b.fontEdits
    }

    public init(name: String, rows: [[String]] = []) {
        self.name = name
        self.rows = rows
    }

    public func input(_ a: CellAddress) -> String {
        guard a.row >= 0, a.row < rows.count, a.col >= 0, a.col < rows[a.row].count else { return "" }
        return rows[a.row][a.col]
    }

    mutating func set(_ value: String, at a: CellAddress) {
        guard a.row >= 0, a.col >= 0 else { return }
        if a.row >= rows.count {
            if value.isEmpty { return }
            rows.append(contentsOf: [[String]](repeating: [], count: a.row - rows.count + 1))
        }
        if a.col >= rows[a.row].count {
            if value.isEmpty { return }
            rows[a.row].append(contentsOf: [String](repeating: "", count: a.col - rows[a.row].count + 1))
        }
        rows[a.row][a.col] = value
    }

    public var rowCount: Int { rows.count }
    public var columnCount: Int { rows.reduce(0) { Swift.max($0, $1.count) } }

    /// Rows and columns up to the last non-empty cell.
    public var usedSize: (rows: Int, cols: Int) {
        var lastRow = -1, lastCol = -1
        for (r, row) in rows.enumerated() {
            if let c = row.lastIndex(where: { !$0.isEmpty }) {
                lastRow = r
                lastCol = Swift.max(lastCol, c)
            }
        }
        return (lastRow + 1, lastCol + 1)
    }
}

public enum CellKind { case empty, text, number, bool, error }

public struct CellDisplay: Equatable {
    public var text: String
    public var kind: CellKind
}

/// An open spreadsheet: its sheets, and what's needed to save it back in the format it came from.
public final class Workbook: FormulaHost {
    public enum Format: Equatable {
        case csv(CSVFormat)
        case xlsx
    }

    public var sheets: [Sheet] {
        didSet { invalidate() }
    }
    /// Tells this workbook apart from others open at the same time (for cut and paste between windows).
    public let identifier = UUID().uuidString
    /// Goes up with every change, so a cut can tell whether anything happened before it's pasted.
    public private(set) var editCount = 0
    public var format: Format
    var package: XLSXPackage?
    public internal(set) var date1904 = false
    /// Sheets whose column widths or columns changed, so their <cols> is rewritten on save.
    var columnsEdited = Set<Int>()

    private var memo: [Int: [CellAddress: CellValue]] = [:]
    private var inProgress = Set<Key>()
    /// Whole results of array formulas, for the other cells of their range. Kept like `memo`.
    private var arrayResults: [Key: [[CellValue]]] = [:]
    private var parsed: [String: Expr] = [:]
    private struct Key: Hashable { var sheet: Int; var cell: CellAddress }

    // Evaluation recurses once per formula it reads, so a long chain (a running balance down 20,000 rows) would
    // overflow the stack. Past `maxDepth` levels the evaluation stops, remembers the cell it reached in `tooDeep`
    // (outside the values, so IFERROR can't hide it), and memoizes nothing; the driver evaluates that cell first,
    // then tries again.
    static let maxDepth = 250
    private var depth = 0
    private var tooDeep: Key?
    private var driving = false
    // It stops on the stack it has used as well, because a level isn't one size: about 2 KB in a release build
    // and 35 KB in a debug one, more for a formula inside several functions. The main thread has 8 MB. A
    // background thread, where a workbook is opened and its array formulas are checked, has 512 KB in all.
    static let maxStack = (main: 4 << 20, background: 192 << 10)
    private var stackStart: UInt = 0
    private var stackLimit: UInt = 0

    /// Roughly where the stack is now (the address of a local).
    @inline(never)
    private func stackHere() -> UInt {
        var here = 0
        return withUnsafeMutablePointer(to: &here) { UInt(bitPattern: $0) }
    }

    public init(sheets: [Sheet], format: Format) {
        self.sheets = sheets.isEmpty ? [Sheet(name: "Sheet1")] : sheets
        self.format = format
    }

    /// A new, empty workbook. It types like a spreadsheet (dates, percentages) and saves as .xlsx by default.
    public static func blank() -> Workbook {
        Workbook(sheets: [Sheet(name: "Sheet1")], format: .xlsx)
    }

    // MARK: Opening and saving

    public static func open(csv data: Data, name: String, delimiter: UInt8? = nil) -> Workbook {
        let (rows, format, texts) = CSV.parseKeepingText(data, delimiter: delimiter)
        var sheet = Sheet(name: name, rows: rows)
        sheet.originalRows = zip(rows, texts).map { ($0, $1) }
        let book = Workbook(sheets: [sheet], format: .csv(format))
        book.originalExtent = (rows.count, rows.map(\.count).max() ?? 0)
        return book
    }

    public static func open(xlsx data: Data) throws -> Workbook {
        let book = try XLSXReader.read(data)
        book.checkArrayFormulas()
        return book
    }

    /// How much work (cells read and elements worked out) checking the array formulas may take at open: about a
    /// second's worth. A column of thousands of them, each reading thousands of rows, would take most of a minute.
    static let arrayCheckWork = 3_000_000
    /// What's left of that while the check runs; nil the rest of the time, when nothing is counted.
    private var workLeft: Int?

    func allowWork(_ units: Int) -> Bool {
        guard let left = workLeft else { return true }
        workLeft = Swift.max(0, left - units)
        return left >= units
    }

    /// Works out every array formula and compares it with the result saved in the file. Those that match are
    /// worked out live from then on; the rest keep showing the file's result, so an unedited file never gets a
    /// value Lean Sheets computed differently from Excel. If that takes more than `work`, none are worked out
    /// live: they all keep the file's results, and the workbook opens without the wait.
    func checkArrayFormulas(work: Int = Workbook.arrayCheckWork) {
        workLeft = work
        // Whatever was worked out here goes (some of it on cells that were never read once the work ran out).
        defer { workLeft = nil; invalidate() }
        var live: [(sheet: Int, cell: CellAddress)] = []
        for s in sheets.indices {
            guard let cells = sheets[s].xlsx?.cells else { continue }
            for (a, cell) in cells where cell.array && cell.originalInput.hasPrefix("=") {
                let expr = Formula.parse(String(cell.originalInput.dropFirst()))
                let grid = Evaluator(host: self, sheet: s, arrayMode: true).evaluateArray(expr)
                if workLeft == 0 { return }
                var same = Workbook.sameResult(Workbook.element(grid, 0, 0), cell.originalValue)
                let e = cell.arrayExtent ?? CellAddress(row: 0, col: 0)
                for r in 0...e.row where same {
                    for c in 0...e.col where same && (r > 0 || c > 0) {
                        // A blank cell of the range has nothing in it to show a later result, so an array
                        // with one keeps the file's results.
                        guard let m = cells[CellAddress(row: a.row + r, col: a.col + c)], !m.originalInput.isEmpty else {
                            same = false
                            break
                        }
                        same = Workbook.sameResult(Workbook.element(grid, r, c), m.originalValue)
                    }
                }
                if same { live.append((s, a)) }
            }
        }
        guard !live.isEmpty else { return }
        var all = sheets
        for (s, a) in live { all[s].xlsx?.cells[a]?.arrayLive = true }
        sheets = all
    }

    /// The value an array result puts in one cell of its range, as Excel fills it: a single value fills every
    /// cell, a single row repeats down and a single column across, and cells past the result are #N/A.
    static func element(_ grid: [[CellValue]], _ r: Int, _ c: Int) -> CellValue {
        let rr = grid.count == 1 ? 0 : r
        guard rr < grid.count else { return .error("#N/A") }
        let cc = grid[rr].count == 1 ? 0 : c
        return cc < grid[rr].count ? grid[rr][cc] : .error("#N/A")
    }

    /// Whether a computed value matches the file's, allowing for rounding in the last digits.
    static func sameResult(_ a: CellValue, _ b: CellValue) -> Bool {
        switch (a, b) {
        case (.number(let x), .number(let y)): return abs(x - y) <= 1e-9 * Swift.max(1, abs(x), abs(y))
        case (.empty, .text("")), (.text(""), .empty): return true
        case (.error(let x), _) where x == unsupportedError: return false
        default: return a == b
        }
    }

    /// How far the file that was opened reached, so a save doesn't add blank rows or columns left over from
    /// edits that were cleared, and doesn't drop blank ones the file had.
    var originalExtent: (rows: Int, cols: Int) = (0, 0)

    /// The sheet as delimited text. A workbook that came from .xlsx is written as what's on screen.
    public func csvData(sheet index: Int, format override: CSVFormat? = nil) -> Data {
        var csvFormat = override ?? CSVFormat()
        var keepFormulas = false
        var extent = (rows: 0, cols: 0)
        if case .csv(let f) = format {
            csvFormat = override ?? f
            keepFormulas = true
            extent = originalExtent
        }
        let sheet = sheets[index]
        let used = sheet.usedSize
        let rowCount = max(used.rows, min(sheet.rows.count, extent.rows))
        let colLimit = max(used.cols, extent.cols)
        var rows: [[String]] = []
        rows.reserveCapacity(rowCount)
        for r in 0..<rowCount {
            let row = sheet.rows[r]
            let width = min(row.count, colLimit)
            var out: [String] = []
            out.reserveCapacity(width)
            for c in 0..<width {
                out.append(keepFormulas ? row[c] : display(sheet: index, CellAddress(row: r, col: c)).text)
            }
            rows.append(out)
        }
        // Rows nobody touched go back exactly as they were read (quotes, spacing and all).
        let width = csvFormat.rectangular ? (rows.map(\.count).max() ?? 0) : 0
        let original: [String?] = keepFormulas && override == nil ? rows.indices.map { r in
            guard r < sheet.originalRows.count, let o = sheet.originalRows[r], o.fields == rows[r], rows[r].count >= width else { return nil }
            return o.text
        } : []
        return CSV.write(rows, format: csvFormat, original: original)
    }

    public func xlsxData() throws -> Data {
        try XLSXWriter.write(self)
    }

    // MARK: Reading cells

    public func input(sheet: Int, _ a: CellAddress) -> String { sheets[sheet].input(a) }

    var rich: Bool { format == .xlsx }

    public func value(sheet s: Int, _ a: CellAddress) -> CellValue {
        guard s >= 0, s < sheets.count else { return .error("#REF!") }
        let input = sheets[s].input(a)
        if input.isEmpty { return .empty }
        if let v = arrayMemberValue(sheet: s, a, input: input) { return v }
        if let meta = sheets[s].xlsx?.cells[a], input == meta.originalInput, !input.hasPrefix("=") {
            return meta.originalValue
        }
        switch CellInput.parse(input, rich: rich) {
        case .empty: return .empty
        case .number(let n), .percent(let n): return .number(n)
        case .date(let n): return .number(date1904 ? n - 1462 : n)
        case .bool(let b): return .bool(b)
        case .text(let t):
            if !rich, let n = CellInput.looseNumber(t) { return .number(n) }
            return .text(t)
        case .formula(let body):
            // An array formula Lean Sheets can't work out the way Excel did keeps the file's result.
            if let meta = sheets[s].xlsx?.cells[a], meta.array, !meta.arrayLive, input == meta.originalInput {
                return meta.originalValue
            }
            return formulaValue(sheet: s, a, body: body)
        }
    }

    /// The value of an unedited cell inside a live multi-cell array formula: its place in the array's result.
    private func arrayMemberValue(sheet s: Int, _ a: CellAddress, input: String) -> CellValue? {
        guard let cells = sheets[s].xlsx?.cells, let meta = cells[a], let off = meta.arrayMember,
              input == meta.originalInput else { return nil }
        let anchor = CellAddress(row: a.row - off.row, col: a.col - off.col)
        // The formula must still be there and still cover this cell (a sort can separate them).
        guard anchor.row >= 0, anchor.col >= 0, let top = cells[anchor], top.arrayLive, let e = top.arrayExtent,
              off.row <= e.row, off.col <= e.col, sheets[s].input(anchor).hasPrefix("=") else { return nil }
        _ = value(sheet: s, anchor)
        guard let grid = arrayResults[Key(sheet: s, cell: anchor)] else { return .error("#CIRC!") }
        return Workbook.element(grid, off.row, off.col)
    }

    /// How far the array formula at `a` reaches past its own cell when it's saved: its whole range while every
    /// other cell of the range is still its own (or empty), and only its own cell once deleted rows, a sort or
    /// a paste have put something else there. Saved with the whole range then, Excel would fill those cells
    /// with the array's results, over what they hold.
    func arrayReach(sheet s: Int, _ a: CellAddress) -> CellAddress? {
        guard let cells = sheets[s].xlsx?.cells, let e = cells[a]?.arrayExtent else { return nil }
        for r in 0...e.row {
            for c in 0...e.col where r > 0 || c > 0 {
                let at = CellAddress(row: a.row + r, col: a.col + c)
                if cells[at]?.arrayMember == CellAddress(row: r, col: c) || sheets[s].input(at).isEmpty { continue }
                return CellAddress(row: 0, col: 0)
            }
        }
        return e
    }

    private func formulaValue(sheet s: Int, _ a: CellAddress, body: String) -> CellValue {
        if let v = memo[s]?[a] { return v }
        let key = Key(sheet: s, cell: a)
        if !driving { return drive(key) }
        // Once the limit is hit this pass is thrown away, so stop at once: re-walking every other branch
        // without the memo would grow exponentially (a formula that reads the previous row twice).
        if tooDeep != nil { return .error("#CIRC!") }
        let here = stackHere()
        if depth >= Self.maxDepth || Swift.max(here, stackStart) - Swift.min(here, stackStart) > stackLimit {
            tooDeep = key
            return .error("#CIRC!")  // never memoized or shown: the driver retries once `key` has a value
        }
        if inProgress.contains(key) { return .error("#CIRC!") }
        depth += 1
        defer { depth -= 1 }
        inProgress.insert(key)
        defer { inProgress.remove(key) }

        let expr: Expr
        if let e = parsed[body] {
            expr = e
        } else {
            expr = Formula.parse(body)
            parsed[body] = expr
        }
        var v: CellValue
        if sheets[s].xlsx?.cells[a]?.array == true {
            let grid = Evaluator(host: self, sheet: s, arrayMode: true).evaluateArray(expr)
            v = grid.first?.first ?? .empty
            if tooDeep == nil { arrayResults[key] = grid }
        } else {
            v = Evaluator(host: self, sheet: s).evaluate(expr)
        }
        if v == .error(unsupportedError) {
            if let meta = sheets[s].xlsx?.cells[a], meta.originalInput == sheets[s].input(a), meta.originalValue != .empty {
                v = meta.originalValue
            } else {
                v = .error("#NAME?")
            }
        }
        if tooDeep == nil { memo[s, default: [:]][a] = v }
        return v
    }

    /// Evaluates `key`, first evaluating (deepest first) the cells its chain reached at the depth limit.
    private func drive(_ key: Key) -> CellValue {
        driving = true
        stackStart = stackHere()
        stackLimit = UInt(Thread.isMainThread ? Self.maxStack.main : Self.maxStack.background)
        defer { driving = false; tooDeep = nil }
        var pending = [key]
        while let k = pending.last {
            tooDeep = nil
            let v = value(sheet: k.sheet, k.cell)
            guard let next = tooDeep else {
                pending.removeLast()
                if pending.isEmpty { return v }
                continue
            }
            // A cell already waiting below depends on itself: a cycle longer than the depth limit.
            if pending.contains(next) {
                memo[next.sheet, default: [:]][next.cell] = .error("#CIRC!")
            } else {
                pending.append(next)
            }
        }
        return .empty
    }

    /// Whether the cell holds a formula Lean Sheets could not evaluate itself (so it shows the file's last result).
    public func isFormula(sheet s: Int, _ a: CellAddress) -> Bool { sheets[s].input(a).hasPrefix("=") }

    func cellValue(sheet: Int, row: Int, col: Int) -> CellValue {
        if workLeft != nil, !allowWork(1) { return .empty }  // the array check has run out; see checkArrayFormulas
        return value(sheet: sheet, CellAddress(row: row, col: col))
    }

    func sheetIndex(named name: String) -> Int? {
        sheets.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }


    /// The number format that applies to a cell: its style's, or one implied by how it was typed.
    public func formatCode(sheet s: Int, _ a: CellAddress) -> String? {
        if let style = sheets[s].xlsx?.cells[a]?.style, let code = package?.formatCode(style: style), code != "General" {
            return code
        }
        guard rich else { return nil }
        switch CellInput.parse(sheets[s].input(a), rich: true) {
        case .date(let d): return d == floor(d) ? "yyyy-mm-dd" : "yyyy-mm-dd h:mm"
        case .percent(let p): return (p * 100) == (p * 100).rounded() ? "0%" : "0.00%"
        default: return nil
        }
    }

    /// Whether cells can carry fonts. A CSV can't store them, so only workbooks do.
    public var supportsFonts: Bool { rich }

    /// The font a workbook draws text in when a cell sets none (Calibri 11 in a new one).
    public var defaultFont: CellFont {
        package?.fonts.first ?? CellFont(name: "Calibri", size: 11)
    }

    /// The cell's font: one set here, or the one its style has in the file. nil for CSV.
    public func font(sheet s: Int, _ a: CellAddress) -> CellFont? {
        guard rich, s >= 0, s < sheets.count else { return nil }
        if let f = sheets[s].fontEdits[a] { return f }
        return package?.font(style: sheets[s].xlsx?.cells[a]?.style) ?? defaultFont
    }

    /// Changes the font of each cell. Does nothing for CSV.
    public func setFonts(sheet s: Int, _ cells: [CellAddress], _ change: (CellFont) -> CellFont) {
        guard rich else { return }
        var sheet = sheets[s]
        for a in cells {
            let current = font(sheet: s, a) ?? defaultFont
            sheet.fontEdits[a] = change(current)
        }
        sheets[s] = sheet
    }

    /// What the grid shows for a cell.
    public func display(sheet s: Int, _ a: CellAddress) -> CellDisplay {
        let input = sheets[s].input(a)
        if input.isEmpty { return CellDisplay(text: "", kind: .empty) }
        let v = value(sheet: s, a)
        switch v {
        case .empty: return CellDisplay(text: "", kind: .empty)
        case .text(let t): return CellDisplay(text: t, kind: .text)
        case .bool(let b): return CellDisplay(text: b ? "TRUE" : "FALSE", kind: .bool)
        case .error(let e): return CellDisplay(text: e, kind: .error)
        case .number(let n):
            if !rich && !input.hasPrefix("=") { return CellDisplay(text: CellInput.readable(input), kind: .number) }
            if let code = formatCode(sheet: s, a) {
                if code == "@" { return CellDisplay(text: input, kind: .text) }
                return CellDisplay(text: NumberFormat.format(n, code: code, date1904: date1904), kind: .number)
            }
            return CellDisplay(text: NumberFormat.general(n), kind: .number)
        }
    }

    private var usedSizes: [Int: (rows: Int, cols: Int)] = [:]

    private func invalidate() {
        editCount &+= 1
        memo.removeAll(keepingCapacity: true)
        arrayResults.removeAll()
        usedSizes.removeAll()
    }

    /// Rows and columns up to the last filled cell (cached until the next edit).
    public func usedSize(sheet s: Int) -> (rows: Int, cols: Int) {
        if let size = usedSizes[s] { return size }
        let size = sheets[s].usedSize
        usedSizes[s] = size
        return size
    }

    /// Everything an undo needs to put the workbook back.
    public struct Snapshot {
        fileprivate var sheets: [Sheet]
        fileprivate var columnsEdited: Set<Int>
        fileprivate var originalExtent: (rows: Int, cols: Int)
    }

    public func snapshot() -> Snapshot { Snapshot(sheets: sheets, columnsEdited: columnsEdited, originalExtent: originalExtent) }

    public func restore(_ s: Snapshot) {
        sheets = s.sheets
        columnsEdited = s.columnsEdited
        originalExtent = s.originalExtent
    }

    /// Forgets computed results (for volatile functions like TODAY).
    public func recalculate() { invalidate() }

    // MARK: Editing

    public func setInput(sheet s: Int, _ a: CellAddress, _ value: String) {
        sheets[s].set(value, at: a)
    }

    public func setInputs(sheet s: Int, _ changes: [CellAddress: String]) {
        var sheet = sheets[s]
        for (a, v) in changes { sheet.set(v, at: a) }
        sheets[s] = sheet
    }

    public func setColumnWidth(sheet s: Int, column: Int, width: Double?) {
        sheets[s].columnWidths[column] = width
        columnsEdited.insert(s)
    }

    /// Inserts `count` empty rows before `row`, moving formulas and references along.
    public func insertRows(sheet s: Int, at row: Int, count: Int) { shift(sheet: s, rows: true, at: row, count: count) }
    public func deleteRows(sheet s: Int, at row: Int, count: Int) { shift(sheet: s, rows: true, at: row, count: -count) }
    public func insertColumns(sheet s: Int, at col: Int, count: Int) { shift(sheet: s, rows: false, at: col, count: count) }
    public func deleteColumns(sheet s: Int, at col: Int, count: Int) { shift(sheet: s, rows: false, at: col, count: -count) }

    /// Where index `x` ends up after inserting (count > 0) or deleting (count < 0) at `k`; nil if deleted.
    static func moved(_ x: Int, _ role: Formula.RefRole, at k: Int, count n: Int) -> Int? {
        if n > 0 { return x >= k ? x + n : x }
        let d = -n
        let end = k + d - 1
        if x < k { return x }
        if x > end { return x - d }
        switch role {
        case .single: return nil
        case .start: return k
        case .end: return k - 1
        }
    }

    private func shift(sheet s: Int, rows byRows: Bool, at k: Int, count n: Int) {
        guard n != 0, k >= 0 else { return }
        var all = sheets
        let targetName = all[s].name

        // Formulas on every sheet that point at this one.
        for i in all.indices {
            var sheet = all[i]
            func rewrite(_ body: String) -> String {
                Formula.rewriteRefs(body) { ref, role in
                        let pointsHere = ref.sheet.map { $0.caseInsensitiveCompare(targetName) == .orderedSame } ?? (i == s)
                        guard pointsHere else { return ref }
                        var out = ref
                        if byRows {
                            guard let row = ref.row else { return ref }
                            guard let m = Workbook.moved(row, role, at: k, count: n) else { return nil }
                            out.row = m
                        } else {
                            guard let m = Workbook.moved(ref.col, role, at: k, count: n) else { return nil }
                            out.col = m
                        }
                        return out
                }
            }
            for r in sheet.rows.indices {
                for c in sheet.rows[r].indices where sheet.rows[r][c].hasPrefix("=") {
                    let body = String(sheet.rows[r][c].dropFirst())
                    let rewritten = rewrite(body)
                    if rewritten != body { sheet.rows[r][c] = "=" + rewritten }
                }
            }
            // An array formula's file result stays with it when its references move.
            if var x = sheet.xlsx {
                for (a, cell) in x.cells where cell.array && cell.originalInput.hasPrefix("=") {
                    x.cells[a]?.originalInput = "=" + rewrite(String(cell.originalInput.dropFirst()))
                }
                sheet.xlsx = x
            }
            all[i] = sheet
        }

        if case .csv = format {
            if byRows { originalExtent.rows = max(0, originalExtent.rows + (k < originalExtent.rows ? n : 0)) }
            else { originalExtent.cols = max(0, originalExtent.cols + (k < originalExtent.cols ? n : 0)) }
        }

        var sheet = all[s]
        if byRows {
            if n > 0 {
                if k < sheet.originalRows.count { sheet.originalRows.insert(contentsOf: Array(repeating: nil, count: n), at: k) }
            } else if k < sheet.originalRows.count {
                sheet.originalRows.removeSubrange(k..<min(sheet.originalRows.count, k - n))
            }
        } else {
            sheet.originalRows = []
        }
        if byRows {
            if n > 0 {
                if k < sheet.rows.count { sheet.rows.insert(contentsOf: [[String]](repeating: [], count: n), at: k) }
            } else if k < sheet.rows.count {
                sheet.rows.removeSubrange(k..<min(sheet.rows.count, k - n))
            }
        } else {
            for r in sheet.rows.indices {
                if n > 0 {
                    if k < sheet.rows[r].count { sheet.rows[r].insert(contentsOf: [String](repeating: "", count: n), at: k) }
                } else if k < sheet.rows[r].count {
                    sheet.rows[r].removeSubrange(k..<min(sheet.rows[r].count, k - n))
                }
            }
            sheet.columnWidths = Workbook.shiftKeys(sheet.columnWidths, at: k, count: n)
            columnsEdited.insert(s)
        }

        var edits: [CellAddress: CellFont] = [:]
        for (a, f) in sheet.fontEdits {
            var b = a
            if byRows {
                guard let m = Workbook.moved(a.row, .single, at: k, count: n) else { continue }
                b.row = m
            } else {
                guard let m = Workbook.moved(a.col, .single, at: k, count: n) else { continue }
                b.col = m
            }
            edits[b] = f
        }
        sheet.fontEdits = edits

        if var x = sheet.xlsx {
            var cells: [CellAddress: XLSXCell] = [:]
            for (a, cell) in x.cells {
                var b = a
                if byRows {
                    guard let m = Workbook.moved(a.row, .single, at: k, count: n) else { continue }
                    b.row = m
                } else {
                    guard let m = Workbook.moved(a.col, .single, at: k, count: n) else { continue }
                    b.col = m
                }
                cells[b] = cell
            }
            x.cells = cells
            if byRows {
                x.rowAttrs = Workbook.shiftKeys(x.rowAttrs, at: k, count: n)
            } else {
                x.colAttrs = Workbook.shiftKeys(x.colAttrs, at: k, count: n)
            }
            x.prefix = XLSXWriter.shiftRefAttributes(x.prefix, rows: byRows, at: k, count: n)
            x.suffix = XLSXWriter.shiftRefAttributes(x.suffix, rows: byRows, at: k, count: n)
            sheet.xlsx = x
        }
        all[s] = sheet
        sheets = all
    }

    static func shiftKeys<V>(_ dict: [Int: V], at k: Int, count n: Int) -> [Int: V] {
        var out: [Int: V] = [:]
        for (key, v) in dict {
            if let m = moved(key, .single, at: k, count: n) { out[m] = v }
        }
        return out
    }

    /// Sorts rows `rows` of a sheet by the values in `column`. Empty cells always go last.
    public func sortRows(sheet s: Int, rows: Range<Int>, by column: Int, ascending: Bool) {
        guard rows.count > 1 else { return }
        let evaluator = Evaluator(host: self, sheet: s)
        let keyed = rows.map { r -> (Int, CellValue) in (r, value(sheet: s, CellAddress(row: r, col: column))) }
        let order = keyed.sorted { a, b in
            if a.1 == .empty || b.1 == .empty {
                if a.1 == b.1 { return a.0 < b.0 }
                return b.1 == .empty
            }
            let c = evaluator.compare(a.1, b.1)
            if c == 0 { return a.0 < b.0 }
            return ascending ? c < 0 : c > 0
        }.map(\.0)

        var sheet = sheets[s]
        let width = sheet.columnCount
        while sheet.rows.count < rows.upperBound { sheet.rows.append([]) }
        sheet.originalRows = []
        let original = sheet.rows
        let originalCells = sheet.xlsx?.cells
        let originalFonts = sheet.fontEdits
        for r in rows { for c in 0..<max(width, 1) { sheet.fontEdits[CellAddress(row: r, col: c)] = nil } }
        for (offset, from) in order.enumerated() {
            let to = rows.lowerBound + offset
            // Formulas move with their row, so their relative references follow them (as in Excel).
            sheet.rows[to] = original[from].enumerated().map { c, input in
                Workbook.copiedInput(input, from: CellAddress(row: from, col: c), to: CellAddress(row: to, col: c))
            }
            for c in 0..<max(width, 1) {
                if let f = originalFonts[CellAddress(row: from, col: c)] { sheet.fontEdits[CellAddress(row: to, col: c)] = f }
            }
            if var x = sheet.xlsx, let cells = originalCells {
                for c in 0..<max(width, 1) {
                    var cell = cells[CellAddress(row: from, col: c)]
                    if cell?.array == true, let old = cell?.originalInput {
                        // The formula moved with its row; its file result still belongs to it.
                        cell?.originalInput = Workbook.copiedInput(old, from: CellAddress(row: from, col: c), to: CellAddress(row: to, col: c))
                    }
                    x.cells[CellAddress(row: to, col: c)] = cell
                }
                sheet.xlsx = x
            }
        }
        sheets[s] = sheet
    }

    /// Whether row 1 looks like column titles: every filled cell is text, and some column below it isn't.
    public func hasHeaderRow(sheet s: Int) -> Bool {
        let sheet = sheets[s]
        guard sheet.rows.count >= 2, let first = sheet.rows.first, first.contains(where: { !$0.isEmpty }) else { return false }
        for (c, _) in first.enumerated() {
            let v = value(sheet: s, CellAddress(row: 0, col: c))
            if case .number = v { return false }
            if case .bool = v { return false }
        }
        let below = min(sheet.rows.count, 6)
        for c in first.indices {
            for r in 1..<below {
                if case .number = value(sheet: s, CellAddress(row: r, col: c)) { return true }
            }
        }
        // All text: still a header if the first row's values are distinct and not repeated just below.
        let titles = first.filter { !$0.isEmpty }
        return Set(titles).count == titles.count && sheet.rows[1] != first
    }

    /// Next cell after `from` (reading order, wrapping) whose shown text or formula contains `query`.
    public func find(sheet s: Int, _ query: String, after from: CellAddress?, backwards: Bool = false) -> CellAddress? {
        guard !query.isEmpty else { return nil }
        let matches = allMatches(sheet: s, query)
        guard !matches.isEmpty else { return nil }
        guard let from else { return backwards ? matches.last : matches.first }
        if backwards { return matches.last(where: { $0 < from }) ?? matches.last }
        return matches.first(where: { $0 > from }) ?? matches.first
    }

    public func allMatches(sheet s: Int, _ query: String) -> [CellAddress] {
        guard !query.isEmpty else { return [] }
        var out: [CellAddress] = []
        for (r, row) in sheets[s].rows.enumerated() {
            for (c, input) in row.enumerated() where !input.isEmpty {
                let a = CellAddress(row: r, col: c)
                if input.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil ||
                    display(sheet: s, a).text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    out.append(a)
                }
            }
        }
        return out
    }

    /// Replaces `query` with `replacement` in every non-formula cell of a sheet. Returns how many cells changed.
    @discardableResult
    public func replaceAll(sheet s: Int, _ query: String, with replacement: String) -> Int {
        guard !query.isEmpty else { return 0 }
        var changes: [CellAddress: String] = [:]
        for (r, row) in sheets[s].rows.enumerated() {
            for (c, input) in row.enumerated() where !input.isEmpty && !input.hasPrefix("=") {
                let new = input.replacingOccurrences(of: query, with: replacement, options: [.caseInsensitive])
                if new != input { changes[CellAddress(row: r, col: c)] = new }
            }
        }
        if !changes.isEmpty { setInputs(sheet: s, changes) }
        return changes.count
    }

    /// The input for a formula moved by cut and paste: references to cells inside the moved `block` follow it
    /// (absolute ones too), and references to anything outside stay put, as in Excel.
    public static func movedInput(_ input: String, block: CellRange, rows dr: Int, cols dc: Int) -> String {
        guard input.hasPrefix("="), input.count > 1 else { return input }
        let move = Move(source: "", block: block, rows: dr, cols: dc, destination: "", overwritten: nil)
        return "=" + move.rewrite(String(input.dropFirst()), writtenOn: "", livesOn: "")
    }

    /// Cells moved by cut and paste, and how references follow them, as in Excel.
    struct Move {
        var source: String  // sheet names
        var block: CellRange
        var rows: Int
        var cols: Int
        var destination: String
        /// Cells the paste covers. References to them from elsewhere become #REF! (their content is gone).
        var overwritten: CellRange?

        static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

        /// Rewrites a formula written on sheet `writtenOn` that will live on `livesOn`: references into the
        /// block move with it (a range only when it lies wholly inside), references to overwritten cells become
        /// #REF!, and the rest keep pointing at the same cells, naming their sheet if the formula changes sheet.
        func rewrite(_ body: String, writtenOn: String, livesOn: String) -> String {
            func sheetOf(_ r: FormulaRef) -> String { r.sheet ?? writtenOn }
            func inBlock(_ r: FormulaRef) -> Bool {
                guard let row = r.row, Move.same(sheetOf(r), source) else { return false }
                return block.contains(CellAddress(row: row, col: r.col))
            }
            func isOverwritten(_ r: FormulaRef) -> Bool {
                guard let o = overwritten, let row = r.row, Move.same(sheetOf(r), destination) else { return false }
                return o.contains(CellAddress(row: row, col: r.col)) && !inBlock(r)
            }
            func moved(_ r: FormulaRef) -> FormulaRef? {
                var m = r
                m.row = r.row.map { $0 + rows }
                m.col += cols
                if m.col < 0 || (m.row ?? 0) < 0 { return nil }
                m.sheet = Move.same(destination, livesOn) ? (r.sheet == nil ? nil : destination) : destination
                return m
            }
            func kept(_ r: FormulaRef) -> FormulaRef {
                var k = r
                if r.sheet == nil && !Move.same(writtenOn, livesOn) { k.sheet = writtenOn }
                return k
            }
            return Formula.rewriteRefs(body, single: { r in
                if inBlock(r) { return moved(r) }
                if isOverwritten(r) { return nil }
                return kept(r)
            }, range: { a, b in
                if inBlock(a) && inBlock(b) {
                    guard let ma = moved(a), let mb = moved(b) else { return nil }
                    return (ma, mb)
                }
                if isOverwritten(a) && isOverwritten(b) { return nil }
                let ka = kept(a)
                var kb = b
                kb.sheet = ka.sheet
                return (ka, kb)
            })
        }
    }

    /// Pastes cells that were cut from `block` on sheet `from` (and already cleared there) at `to` on sheet
    /// `onto`, the way Excel moves cells: formulas anywhere in the workbook that pointed at the cut cells now
    /// point at their new place, formulas in the moved cells keep pointing where they did, and references to
    /// cells the paste covers become #REF!.
    public func moveCells(_ cells: [[String]], from block: CellRange, sheet from: Int, to: CellAddress, sheet onto: Int) {
        let size = (rows: block.rows.count, cols: block.cols.count)
        let covered = CellRange(to, CellAddress(row: to.row + size.rows - 1, col: to.col + size.cols - 1))
        let move = Move(source: sheets[from].name, block: block, rows: to.row - block.start.row,
                        cols: to.col - block.start.col, destination: sheets[onto].name, overwritten: covered)
        var all = sheets
        // Array formulas among the cut cells, and the value cells of their ranges. They're noted before any
        // rewriting and stay array formulas where they land.
        var arrays: [(at: CellAddress, cell: XLSXCell)] = []
        if let old = all[from].xlsx?.cells {
            func cut(_ a: CellAddress) -> String? {
                let r = a.row - block.start.row, c = a.col - block.start.col
                guard block.contains(a), r < cells.count, c < cells[r].count else { return nil }
                return cells[r][c]
            }
            for a in block.rows.flatMap({ r in block.cols.map { CellAddress(row: r, col: $0) } }) {
                guard var cell = old[a], let e = cell.arrayExtent, cut(a) == cell.originalInput else { continue }
                var members: [(at: CellAddress, cell: XLSXCell)] = []
                for r in 0...e.row {
                    for c in 0...e.col where r > 0 || c > 0 {
                        let m = CellAddress(row: a.row + r, col: a.col + c)
                        if let member = old[m], member.arrayMember == CellAddress(row: r, col: c), cut(m) == member.originalInput {
                            members.append((m, member))
                        }
                    }
                }
                // A range that was only partly cut can't move as one: the formula goes on alone.
                if members.count == (e.row + 1) * (e.col + 1) - 1 {
                    arrays += members
                } else {
                    cell.arrayExtent = CellAddress(row: 0, col: 0)
                }
                arrays.append((a, cell))
            }
        }
        for i in all.indices {
            let name = all[i].name
            for r in all[i].rows.indices {
                for c in all[i].rows[r].indices where all[i].rows[r][c].hasPrefix("=") {
                    let a = CellAddress(row: r, col: c)
                    if i == onto && covered.contains(a) { continue }  // replaced by the paste
                    let input = all[i].rows[r][c]
                    let new = "=" + move.rewrite(String(input.dropFirst()), writtenOn: name, livesOn: name)
                    if new != input { all[i].set(new, at: a) }
                }
            }
            // An array formula's file result stays with it when its references move.
            if var x = all[i].xlsx {
                for (a, cell) in x.cells where cell.array && cell.originalInput.hasPrefix("=") {
                    x.cells[a]?.originalInput = "=" + move.rewrite(String(cell.originalInput.dropFirst()), writtenOn: name, livesOn: name)
                }
                all[i].xlsx = x
            }
        }
        for r in 0..<size.rows {
            for c in 0..<size.cols {
                let input = r < cells.count && c < cells[r].count ? cells[r][c] : ""
                let new = input.hasPrefix("=") && input.count > 1
                    ? "=" + move.rewrite(String(input.dropFirst()), writtenOn: move.source, livesOn: move.destination)
                    : input
                all[onto].set(new, at: CellAddress(row: to.row + r, col: to.col + c))
            }
        }
        func plain(_ sheet: Int, _ a: CellAddress) {
            guard let cell = all[sheet].xlsx?.cells[a], cell.array || cell.arrayMember != nil else { return }
            all[sheet].xlsx?.cells[a]?.arrayExtent = nil
            all[sheet].xlsx?.cells[a]?.arrayLive = false
            all[sheet].xlsx?.cells[a]?.arrayMember = nil
        }
        for (a, _) in arrays { plain(from, a) }
        // What the paste covers is replaced, so an array formula that was there is gone too.
        for r in covered.rows { for c in covered.cols { plain(onto, CellAddress(row: r, col: c)) } }
        for (a, cell) in arrays {
            let landed = CellAddress(row: a.row + move.rows, col: a.col + move.cols)
            // The cell that was there keeps its style; the rest describes the formula that moved in.
            var new = all[onto].xlsx?.cells[landed]
                ?? XLSXCell(attrs: [], inner: "", style: nil, originalInput: "", originalValue: .empty, shared: false)
            new.attrs = new.attrs.filter { $0.name != "cm" } + cell.attrs.filter { $0.name == "cm" }
            new.originalInput = all[onto].input(landed)
            new.originalValue = cell.originalValue
            new.shared = false
            new.arrayExtent = cell.arrayExtent
            new.arrayLive = cell.arrayLive
            new.arrayMember = cell.arrayMember
            all[onto].xlsx?.cells[landed] = new
        }
        sheets = all
    }

    /// The input to put in `to` when copying `from`'s content there: formulas move their relative references.
    public static func copiedInput(_ input: String, from: CellAddress, to: CellAddress) -> String {
        guard input.hasPrefix("="), input.count > 1 else { return input }
        return "=" + Formula.translate(String(input.dropFirst()), rows: to.row - from.row, cols: to.col - from.col)
    }
}
