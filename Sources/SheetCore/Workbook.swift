import Foundation
#if os(Windows)
import WinSDK
#endif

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
    /// For a formula, ca and aca from its <f>: Excel's notes that it's always recalculated.
    var formulaAttrs: [XMLAttribute] = []
    /// False for an entry a move or a paste made. `attrs` and `inner` aren't this cell's XML then, so the cell
    /// is always written fresh.
    var fromFile = true

    /// Rewrites the formula the file had, the way the cell's own formula was just rewritten because cells moved
    /// (rows inserted or deleted, a sort, a cut and paste). An array formula nobody edited still matches it
    /// then, which is how it keeps its file result. Everything that moves formulas does it through here.
    mutating func rewriteFormula(_ rewrite: (String) -> String) {
        guard array, originalInput.hasPrefix("=") else { return }
        originalInput = "=" + rewrite(String(originalInput.dropFirst()))
    }

    /// The entry for what a move or a paste puts in a cell: `input`, counted as unedited, with `value` as its
    /// file result. The cell keeps its style, and nothing else the file had there is written back.
    static func arriving(over old: XLSXCell?, input: String, value: CellValue) -> XLSXCell {
        var cell = XLSXCell(attrs: [], inner: "", style: old?.style, originalInput: input, originalValue: value, shared: false)
        cell.fromFile = false
        return cell
    }

    /// The cell stops being an array formula or part of one.
    mutating func clearArray() {
        arrayExtent = nil
        arrayLive = false
        arrayMember = nil
    }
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
    /// Whether some array formula's range is too big to have had every cell marked as part of it when the file
    /// was read (see `Workbook.markedRangeLimit`). Its cells are then found by where they are.
    var unmarkedRanges = false
    var rowAttrs: [Int: [XMLAttribute]] = [:]
    var colAttrs: [Int: [XMLAttribute]] = [:]
    /// The cells of the spilling formulas taken up from the file (see `Workbook.adoptSpills`), as the file has
    /// them. One that still shows what the file has is written back exactly so.
    var spillOriginals: [CellAddress: SpillOriginal] = [:]
}

/// A cell of a spilling formula as the file has it: its XML, and what must still hold for that XML to be right.
struct SpillOriginal: Equatable {
    var xml: String
    var value: CellValue
    /// The formula, in its own cell; empty in the cells it fills.
    var input: String
    var style: Int?
    /// In the formula's own cell, the range it fills.
    var range: CellRange?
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

    /// Rewrites every formula on the sheet because cells moved, and with each array formula what the file had
    /// for it. Cells in `covered` are about to be replaced and are left as they are.
    mutating func rewriteFormulas(leaving covered: CellRange? = nil, _ rewrite: (String) -> String) {
        for r in rows.indices {
            for c in rows[r].indices where rows[r][c].hasPrefix("=") {
                if let covered, covered.contains(CellAddress(row: r, col: c)) { continue }
                let body = String(rows[r][c].dropFirst())
                let rewritten = rewrite(body)
                if rewritten != body { rows[r][c] = "=" + rewritten }
            }
        }
        guard let cells = xlsx?.cells else { return }
        for a in cells.compactMap({ $0.value.array ? $0.key : nil }) { xlsx?.cells[a]?.rewriteFormula(rewrite) }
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
    /// The prefix the file gave each function Lean Sheets doesn't know ("_xlfn." on XMATCH), by its name, so a
    /// formula that's written again still has it. Without it Excel shows #NAME?.
    public internal(set) var functionPrefixes: [String: String] = [:]

    /// Learns the prefixes another workbook's functions had, for formulas pasted in from it.
    public func rememberFunctionPrefixes(_ more: [String: String]) {
        functionPrefixes.merge(more) { mine, _ in mine }
    }
    public internal(set) var date1904 = false
    /// Sheets whose column widths or columns changed, so their <cols> is rewritten on save.
    var columnsEdited = Set<Int>()

    private var memo: [Int: [CellAddress: CellValue]] = [:]
    private var inProgress = Set<Key>()
    /// Whole results of array formulas, for the other cells of their range. Kept like `memo`.
    private var arrayResults: [Key: [[CellValue]]] = [:]
    private var parsed: [String: Expr] = [:]
    private struct Key: Hashable { var sheet: Int; var cell: CellAddress }

    /// The formulas on a sheet that fill cells beyond their own (see "Formulas that spill"), and what they fill.
    struct SpillMap {
        /// Each such formula's whole result, by its cell.
        var grids: [CellAddress: [[CellValue]]] = [:]
        /// The ones with something in the way, which show #SPILL! and fill nothing.
        var blocked = Set<CellAddress>()
        /// The cells filled, each with the cell of the formula that fills it.
        var cover: [CellAddress: CellAddress] = [:]
    }
    /// Kept like `memo`: worked out when first asked for and thrown away by any change.
    private var spillMaps: [Int: SpillMap] = [:]
    private var spillAnchors: [Int: [CellAddress]] = [:]
    private var spillAnchorSets: [Int: Set<CellAddress>] = [:]
    /// Maps made from inside another formula's working out, which that formula's own cell was missing from.
    /// They serve until the outermost one is done, and are then made again properly.
    private var provisionalSpills: [Int: SpillMap] = [:]
    /// The map of a sheet while it's being worked out, as far as it has got.
    private var spillsInProgress: [Int: SpillMap] = [:]
    private var spillBodies: [String: Bool] = [:]
    /// While the workbook is being written as .xlsx: the number that marks a formula as one that spills in
    /// that file, and whether any formula took it.
    var spillMark: Int?
    var usedSpillMark = false
    /// Set when a formula being worked out is read again, or a cell it fills is: it depends on itself.
    private var readItself = false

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

    /// How much stack an evaluation may use on this thread. On Windows a thread's stack is often 1 MB, the main
    /// thread's included (and a .NET app's UI thread), so there it's read from the thread itself: three eighths
    /// of it, which leaves room for whatever called in. Elsewhere it's the sizes above.
    static func stackBudget() -> UInt {
        #if os(Windows)
        var low: ULONG_PTR = 0, high: ULONG_PTR = 0
        GetCurrentThreadStackLimits(&low, &high)
        let size = high > low ? UInt(high - low) : UInt(1 << 20)
        return Swift.min(UInt(maxStack.main), Swift.max(UInt(64 << 10), size / 8 * 3))
        #else
        return UInt(Thread.isMainThread ? maxStack.main : maxStack.background)
        #endif
    }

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
        book.adoptSpills()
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
                var same = Workbook.sameResult(Evaluator.element(grid, 0, 0), cell.originalValue)
                let e = cell.arrayExtent ?? CellAddress(row: 0, col: 0)
                for r in 0...e.row where same {
                    for c in 0...e.col where same && (r > 0 || c > 0) {
                        // A blank cell of the range has nothing in it to show a later result, so an array
                        // with one keeps the file's results.
                        guard let m = cells[CellAddress(row: a.row + r, col: a.col + c)], !m.originalInput.isEmpty else {
                            same = false
                            break
                        }
                        same = Workbook.sameResult(Evaluator.element(grid, r, c), m.originalValue)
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
        // A workbook is written as what's on screen, which takes in the cells that formulas fill. A text file
        // keeps its formulas, and those cells are worked out again when it's next opened.
        let used = keepFormulas ? sheet.usedSize : usedSize(sheet: index)
        let rowCount = max(used.rows, min(sheet.rows.count, extent.rows))
        let colLimit = max(used.cols, extent.cols)
        var rows: [[String]] = []
        rows.reserveCapacity(rowCount)
        for r in 0..<rowCount {
            let typed = r < sheet.rows.count ? sheet.rows[r] : []
            let width = keepFormulas ? min(typed.count, colLimit) : colLimit
            var out: [String] = []
            out.reserveCapacity(width)
            for c in 0..<width {
                out.append(keepFormulas ? typed[c] : display(sheet: index, CellAddress(row: r, col: c)).text)
            }
            // A row is as long as what it holds, as before: only what's shown past its typed cells adds to it.
            if !keepFormulas { while out.count > typed.count, out.last == "" { out.removeLast() } }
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
        if input.isEmpty { return spilledValue(sheet: s, a) ?? .empty }
        if let meta = sheets[s].xlsx?.cells[a] {
            if meta.arrayMember != nil, let v = arrayMemberValue(sheet: s, a, meta) { return v }
            // A value nobody changed is the file's own (its exact number, its text, its error). An entry a
            // paste or a move made has no such value: the cell is what it holds.
            if meta.fromFile, input == meta.originalInput, !input.hasPrefix("=") { return meta.originalValue }
        }
        // An error typed into a workbook is that error, as in Excel. So is an array's result left in a cell.
        if rich, Workbook.errorValues.contains(input) { return .error(input) }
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
            if let meta = sheets[s].xlsx?.cells[a], meta.array, !Workbook.worksOut(meta, input: input) {
                return meta.originalValue
            }
            return formulaValue(sheet: s, a, body: body)
        }
    }

    /// The errors a cell can hold as a value in a workbook.
    static let errorValues: Set<String> = ["#N/A", "#VALUE!", "#REF!", "#DIV/0!", "#NUM!", "#NAME?", "#NULL!"]

    /// Whether Lean Sheets works an array formula out itself: when its result matched the file's at open, and
    /// when there's no file result to keep, because the formula has been edited or the file had none.
    private static func worksOut(_ cell: XLSXCell, input: String) -> Bool {
        cell.arrayLive || input != cell.originalInput || cell.originalValue == .empty
    }

    /// The value of a cell marked as part of a multi-cell array formula's range: its place in the array's
    /// result, or the file's result for it where the array keeps those. The mark alone says it's part of the
    /// range; whatever writes to the cell or separates it from its formula takes the mark off. nil if the
    /// formula isn't there after all, and the cell then reads as what it holds.
    private func arrayMemberValue(sheet s: Int, _ a: CellAddress, _ meta: XLSXCell) -> CellValue? {
        guard let off = meta.arrayMember, let cells = sheets[s].xlsx?.cells else { return nil }
        let anchor = CellAddress(row: a.row - off.row, col: a.col - off.col)
        guard anchor.row >= 0, anchor.col >= 0, let top = cells[anchor], let e = top.arrayExtent,
              off.row <= e.row, off.col <= e.col else { return nil }
        let formula = sheets[s].input(anchor)
        guard formula.hasPrefix("=") else { return nil }
        guard Workbook.worksOut(top, input: formula) else { return meta.originalValue }
        _ = value(sheet: s, anchor)
        guard let grid = arrayResults[Key(sheet: s, cell: anchor)] else { return .error("#CIRC!") }
        let v = Evaluator.element(grid, off.row, off.col)
        return v == .error(unsupportedError) ? .error("#NAME?") : v
    }

    /// What the cell holds, as the formula bar shows it and Copy takes it. That's what is typed in it, except
    /// in the other cells of a multi-cell array formula: what's stored there is the number the file gave them
    /// (or the one they showed when they were copied), so it's the result the cell shows now.
    public func shownInput(sheet s: Int, _ a: CellAddress) -> String {
        let input = sheets[s].input(a)
        let v: CellValue
        if input.isEmpty {
            // A cell a formula's result reaches shows that result, typed the way it would be.
            guard let spilled = spilledValue(sheet: s, a) else { return input }
            v = spilled
        } else {
            guard let meta = sheets[s].xlsx?.cells[a], meta.arrayMember != nil,
                  let member = arrayMemberValue(sheet: s, a, meta) else { return input }
            // What the file stored stands for the file's value. Nothing else that's stored stands for anything.
            if meta.fromFile, input == meta.originalInput, Workbook.sameResult(member, meta.originalValue) { return input }
            v = member
        }
        switch v {
        case .empty: return ""
        case .number(let n):
            // Typed the way the cell shows it: as a date or a percentage where that's its format, or, in a
            // cell with no format of its own, where that's how it was typed.
            return XLSXReader.numberInput(n, code: formatCode(sheet: s, a), date1904: date1904)
        case .text(let t): return t.isEmpty ? "" : XLSXReader.textInput(t)
        case .bool(let b): return b ? "TRUE" : "FALSE"
        case .error(let e): return e
        }
    }

    /// How far the array formula at `a` reaches past its own cell when it's saved: its whole range while every
    /// other cell of the range is still marked as its own (or is empty, where the file had no cell), and only
    /// its own cell if something else is there. Saved with the whole range then, Excel would fill that cell
    /// with the array's result, over what it holds.
    func arrayReach(sheet s: Int, _ a: CellAddress) -> CellAddress? {
        guard let cells = sheets[s].xlsx?.cells, let e = cells[a]?.arrayExtent else { return nil }
        for (at, place) in Workbook.otherCells(of: a, reaching: e) {
            if cells[at]?.arrayMember == place || sheets[s].input(at).isEmpty { continue }
            return CellAddress(row: 0, col: 0)
        }
        return e
    }

    // MARK: Array formulas that fill a range

    /// The cells of an array formula's range other than its own, with their place in the array.
    private static func otherCells(of anchor: CellAddress, reaching e: CellAddress) -> [(at: CellAddress, place: CellAddress)] {
        (0...e.row).flatMap { r in
            (0...e.col).compactMap { c in
                r == 0 && c == 0 ? nil : (CellAddress(row: anchor.row + r, col: anchor.col + c), CellAddress(row: r, col: c))
            }
        }
    }

    /// The multi-cell array formulas on a sheet whose range `comesApart`.
    private func arrayFormulas(sheet s: Int, where comesApart: (CellRange) -> Bool) -> [CellAddress] {
        guard let cells = sheets[s].xlsx?.cells else { return [] }
        return cells.compactMap { a, cell in
            guard let e = cell.arrayExtent, e.row > 0 || e.col > 0 else { return nil }
            return comesApart(CellRange(a, CellAddress(row: a.row + e.row, col: a.col + e.col))) ? a : nil
        }
    }

    /// The multi-cell array formulas on a sheet that have one of `touched` in their range.
    private func arrayFormulas<C: Sequence>(sheet s: Int, with touched: C) -> Set<CellAddress> where C.Element == CellAddress {
        guard let cells = sheets[s].xlsx?.cells else { return [] }
        var found = Set<CellAddress>()
        for a in touched {
            guard let cell = cells[a] else { continue }
            if let e = cell.arrayExtent, e.row > 0 || e.col > 0 { found.insert(a) }
            if let place = cell.arrayMember {
                let anchor = CellAddress(row: a.row - place.row, col: a.col - place.col)
                if let e = cells[anchor]?.arrayExtent, place.row <= e.row, place.col <= e.col { found.insert(anchor) }
            }
        }
        // A range too big to have every cell marked: its cells are the ones inside it.
        if sheets[s].xlsx?.unmarkedRanges == true {
            for (a, cell) in cells {
                guard let e = cell.arrayExtent, (e.row + 1) * (e.col + 1) > Workbook.markedRangeLimit else { continue }
                let range = CellRange(a, CellAddress(row: a.row + e.row, col: a.col + e.col))
                if touched.contains(where: range.contains) { found.insert(a) }
            }
        }
        return found
    }

    /// Every cell of an array formula's range is marked as part of it when the file is read, the cells the
    /// file left out too, up to ranges of this many cells. No real array formula is bigger.
    static let markedRangeLimit = 100_000

    /// What a cell of a worked-out range holds when its result is empty: empty text. A cell with nothing in it
    /// reads as empty and isn't drawn, so a later result would have nowhere to show.
    static let emptyResult = "'"

    /// The cells stop being array formulas or parts of one's range: what a paste covers is replaced.
    private static func clearArrays<C: Sequence>(at cells: C, in sheet: inout Sheet) where C.Element == CellAddress {
        guard sheet.xlsx != nil else { return }
        for a in cells {
            if let cell = sheet.xlsx?.cells[a], cell.array || cell.arrayMember != nil { sheet.xlsx?.cells[a]?.clearArray() }
        }
    }

    /// Whether any of `cells` is an array formula or part of one's range. Writing to them changes more than
    /// what's typed in the cells (see `setInputs`), so it's undone by restoring the workbook; writing to any
    /// other cells changes nothing but their inputs.
    public func coversArrayFormulas<C: Sequence>(sheet s: Int, _ cells: C) -> Bool where C.Element == CellAddress {
        guard let state = sheets[s].xlsx else { return false }
        if cells.contains(where: { a in state.cells[a].map { $0.array || $0.arrayMember != nil } ?? false }) { return true }
        return state.unmarkedRanges && !arrayFormulas(sheet: s, with: cells).isEmpty
    }

    /// The range of the array formula that fills several cells and has `a` among them, if there is one.
    public func arrayFormulaRange(sheet s: Int, _ a: CellAddress) -> CellRange? {
        guard let anchor = arrayFormulas(sheet: s, with: [a]).first, let e = sheets[s].xlsx?.cells[anchor]?.arrayExtent else { return nil }
        return CellRange(anchor, CellAddress(row: anchor.row + e.row, col: anchor.col + e.col))
    }

    /// An edit that might change part of an array formula's range.
    private enum Edit {
        /// Typing in cells or clearing them.
        case inputs([CellAddress: String])
        /// Paste and Fill: cells replaced by copies.
        case paste([CellAddress: String])
        /// Cut cells landing on a range.
        case move(onto: CellRange)
        /// Rows or columns inserted or deleted.
        case shift(rows: Bool, at: Int, count: Int, deleting: Bool)
        case sort(rows: Range<Int>)
    }

    /// The range of an array formula that stops `edit`, if one does. An array formula that fills several cells
    /// is one thing, as in Excel: it can't be changed in part. Typing in one of its cells or clearing it,
    /// pasting or moving cells over some of it, inserting or deleting rows or columns through it, and sorting
    /// its rows apart are all refused. Every function that edits a sheet checks here first; if it's stopped it
    /// changes nothing and returns the range. What goes ahead: an edit that takes in the whole range, and a
    /// formula typed over the array's own formula, which is the array formula from then on.
    private func arrayFormula(splitBy edit: Edit, sheet s: Int) -> CellRange? {
        guard let cells = sheets[s].xlsx?.cells else { return nil }
        func range(_ a: CellAddress) -> CellRange? {
            cells[a]?.arrayExtent.map { CellRange(a, CellAddress(row: a.row + $0.row, col: a.col + $0.col)) }
        }
        func first(where split: (CellRange) -> Bool) -> CellRange? {
            arrayFormulas(sheet: s, where: split).min().flatMap(range)
        }
        switch edit {
        case .inputs(let changes), .paste(let changes):
            var typing = false
            if case .inputs = edit { typing = true }
            for a in arrayFormulas(sheet: s, with: changes.keys).sorted() {
                guard let whole = range(a) else { continue }
                // Its formula is edited.
                if typing, changes[a]?.hasPrefix("=") == true, !changes.keys.contains(where: { $0 != a && whole.contains($0) }) { continue }
                // Otherwise all of it has to be replaced: nothing that holds anything left out. The range is
                // walked only as far as the first such cell, which for one typed cell is at once.
                for r in whole.rows {
                    for c in whole.cols {
                        let at = CellAddress(row: r, col: c)
                        if changes[at] == nil, !sheets[s].input(at).isEmpty { return whole }
                    }
                }
            }
            return nil
        case .move(let onto):
            return first { r in
                r.rows.overlaps(onto.rows) && r.cols.overlaps(onto.cols) && !(onto.contains(r.start) && onto.contains(r.end))
            }
        case .shift(let byRows, let k, let n, let deleting):
            guard n > 0 else { return nil }
            return first { r in
                let span = byRows ? r.rows : r.cols
                if !deleting { return span.lowerBound < k && k <= span.upperBound }
                let gone = k...(k + n - 1)
                return span.overlaps(gone) && !(gone.lowerBound <= span.lowerBound && span.upperBound <= gone.upperBound)
            }
        case .sort(let rows): return first { $0.rowCount > 1 && rows.overlaps($0.rows) }
        }
    }

    /// What `changes` to a sheet's inputs do to the array formulas they write to, once `arrayFormula(splitBy:)`
    /// has let them through. A range that's replaced whole is ordinary cells afterwards. A formula typed over
    /// an array formula is the array formula from then on. The cell of a one-cell array formula stays one
    /// whatever is typed in it, since there's no other way to make a formula an array formula again.
    private func endArrays(writtenBy changes: [CellAddress: String], in sheet: inout Sheet, index s: Int) {
        guard let cells = sheets[s].xlsx?.cells else { return }
        for (a, new) in changes {
            guard let cell = cells[a] else { continue }
            if cell.arrayMember != nil { sheet.xlsx?.cells[a]?.arrayMember = nil }
            guard let e = cell.arrayExtent, e.row > 0 || e.col > 0 else { continue }
            let whole = CellRange(a, CellAddress(row: a.row + e.row, col: a.col + e.col))
            let others = Workbook.otherCells(of: a, reaching: e)
            if !new.hasPrefix("=") || changes.keys.contains(where: { $0 != a && whole.contains($0) }) {
                sheet.xlsx?.cells[a]?.clearArray()
                for (m, place) in others where cells[m]?.arrayMember == place { sheet.xlsx?.cells[m]?.arrayMember = nil }
            } else {
                // The new formula is worked out here, whatever the old one was.
                for (m, place) in others where cells[m]?.arrayMember == place && sheets[s].input(m).isEmpty {
                    sheet.set(Workbook.emptyResult, at: m)
                }
            }
        }
    }

    /// An array formula among copied cells.
    public struct ArrayCopy: Equatable {
        /// Where it is in the copied block.
        public var row: Int, col: Int
        /// How far its range reaches past its own cell, when the whole range was copied with it; otherwise 0.
        public var rows: Int, cols: Int
        /// Excel's mark on a formula that spills. The number means something only in the workbook it's from.
        public var spill: Int?
        /// For a cut array formula that shows the file's results, not ones worked out here: those results,
        /// for each cell of the range it brings. They go where the cut goes. A copy has none: its references
        /// move, so it's always worked out.
        public var results: [[CellValue]]?

        public init(row: Int, col: Int, rows: Int = 0, cols: Int = 0, spill: Int? = nil, results: [[CellValue]]? = nil) {
            (self.row, self.col, self.rows, self.cols, self.spill, self.results) = (row, col, rows, cols, spill, results)
        }

        /// As it's pasted on another sheet without being moved there (a cut pasted after the workbook
        /// changed): worked out, since its formula now reads that sheet's cells.
        public var onAnotherSheet: ArrayCopy {
            var copy = self
            copy.results = nil
            return copy
        }

        /// As it's pasted into another workbook: worked out there for the same reason, and without a spill
        /// mark, which means something only in its own workbook.
        public var inAnotherWorkbook: ArrayCopy {
            var copy = onAnotherSheet
            copy.spill = nil
            return copy
        }

        /// As numbers and text only, for the pasteboard (which holds it as JSON).
        public var plist: [String: Any] {
            var out: [String: Any] = ["at": [row, col], "reach": [rows, cols], "spill": spill ?? 0]
            if let results { out["results"] = results.map { $0.map(ArrayCopy.encode) } }
            return out
        }

        public init?(plist: Any) {
            guard let d = plist as? [String: Any], let at = d["at"] as? [Int], let reach = d["reach"] as? [Int],
                  at.count == 2, reach.count == 2, (at + reach).allSatisfy({ $0 >= 0 }) else { return nil }
            var results: [[CellValue]]?
            if let coded = d["results"] {
                guard let grid = coded as? [[[String]]], grid.count == reach[0] + 1,
                      grid.allSatisfy({ $0.count == reach[1] + 1 }) else { return nil }
                results = grid.map { $0.map(ArrayCopy.decode) }
            }
            let spill = d["spill"] as? Int ?? 0
            self.init(row: at[0], col: at[1], rows: reach[0], cols: reach[1], spill: spill > 0 ? spill : nil, results: results)
        }

        /// A number goes as text, because JSON has no way to write one that isn't finite.
        static func encode(_ v: CellValue) -> [String] {
            switch v {
            case .empty: return ["", ""]
            case .number(let n): return ["n", String(n)]
            case .text(let s): return ["t", s]
            case .bool(let b): return ["b", b ? "1" : "0"]
            case .error(let e): return ["e", e]
            }
        }

        static func decode(_ coded: [String]) -> CellValue {
            guard coded.count == 2 else { return .empty }
            switch coded[0] {
            case "n": return Double(coded[1]).map(CellValue.number) ?? .empty
            case "t": return .text(coded[1])
            case "b": return .bool(coded[1] == "1")
            case "e": return .error(coded[1])
            default: return .empty
            }
        }
    }

    /// What Copy and Cut take from `range`: each cell as the formula bar shows it, and which of them are array
    /// formulas, so they're still array formulas where they're pasted. A `cut` also takes the file's results of
    /// those that keep them.
    public func copiedCells(sheet s: Int, _ range: CellRange, cut: Bool = false) -> (cells: [[String]], arrays: [ArrayCopy]) {
        // A cell a spilling formula fills goes along as what it shows, unless the formula is copied too: then
        // it goes as nothing, and the copy fills it again where it lands.
        let cells = range.rows.map { r in
            range.cols.map { c -> String in
                let at = CellAddress(row: r, col: c)
                if let anchor = spillAnchor(sheet: s, at), range.contains(anchor) { return "" }
                return shownInput(sheet: s, at)
            }
        }
        guard let metas = sheets[s].xlsx?.cells else { return (cells, []) }
        var arrays: [ArrayCopy] = []
        for r in range.rows {
            for c in range.cols {
                let a = CellAddress(row: r, col: c)
                let input = sheets[s].input(a)
                guard let meta = metas[a], let e = meta.arrayExtent, input.hasPrefix("=") else { continue }
                // Its range goes along when all of it was copied and all of it is still the array's.
                let whole = range.contains(CellAddress(row: r + e.row, col: c + e.col)) && arrayReach(sheet: s, a) == e
                let reach = whole ? e : CellAddress(row: 0, col: 0)
                // A formula copied without its range shows one result here, so it isn't left to spill in Excel.
                // Nor is one that was edited: it's saved without the mark where it is, too.
                let spill = whole && input == meta.originalInput ? meta.attrs.first { $0.name == "cm" }.flatMap { Int($0.value) } : nil
                let results: [[CellValue]]? = !cut || Workbook.worksOut(meta, input: input) ? nil : (0...reach.row).map { dr in
                    (0...reach.col).map { dc in value(sheet: s, CellAddress(row: r + dr, col: c + dc)) }
                }
                arrays.append(ArrayCopy(row: r - range.start.row, col: c - range.start.col, rows: reach.row, cols: reach.col,
                                        spill: spill, results: results))
            }
        }
        return (cells, arrays)
    }

    /// Makes the formula that a paste or a move has just put at `a` an array formula, with the other cells of
    /// its range if `copy` has them. One that brings the file's results goes on showing them (a cut); otherwise
    /// it's worked out here.
    private static func land(_ copy: ArrayCopy, at a: CellAddress, in sheet: inout Sheet) {
        guard sheet.xlsx != nil, sheet.input(a).hasPrefix("=") else { return }
        let others = otherCells(of: a, reaching: CellAddress(row: copy.rows, col: copy.cols))
        func result(_ place: CellAddress) -> CellValue {
            guard let results = copy.results, place.row < results.count, place.col < results[place.row].count else { return .empty }
            return results[place.row][place.col]
        }
        var cell = XLSXCell.arriving(over: sheet.xlsx?.cells[a], input: sheet.input(a), value: result(CellAddress(row: 0, col: 0)))
        if let spill = copy.spill { cell.attrs = [XMLAttribute(name: "cm", value: String(spill))] }
        cell.arrayExtent = CellAddress(row: copy.rows, col: copy.cols)
        cell.arrayLive = copy.results == nil
        sheet.xlsx?.cells[a] = cell
        for (m, place) in others {
            if copy.results == nil, sheet.input(m).isEmpty { sheet.set(emptyResult, at: m) }
            var other = XLSXCell.arriving(over: sheet.xlsx?.cells[m], input: sheet.input(m), value: result(place))
            other.arrayMember = place
            sheet.xlsx?.cells[m] = other
        }
    }

    /// Paste and Fill: puts copies in cells. A copied array formula is an array formula where it lands, worked
    /// out there (the file's result belonged to the original). A cut one that brings the file's results goes on
    /// showing them: that's a cut pasted after the workbook changed, which can't be moved but whose formulas
    /// still read the same cells. An array formula whose whole range the paste covers is replaced with the
    /// rest. If the paste would cover part of one, nothing changes and its range is returned (see
    /// `arrayFormula(splitBy:)`, as for every edit below).
    @discardableResult
    public func paste(sheet s: Int, _ changes: [CellAddress: String], arrays: [CellAddress: ArrayCopy] = [:]) -> CellRange? {
        if let stopped = arrayFormula(splitBy: .paste(changes), sheet: s) { return stopped }
        var sheet = sheets[s]
        // A new workbook has nothing from a file to keep its cells in until an array formula needs it.
        if sheet.xlsx == nil, rich, !arrays.isEmpty { sheet.xlsx = XLSXSheetState(path: "", ns: "", prefix: "", suffix: "") }
        Workbook.clearArrays(at: changes.keys, in: &sheet)
        for (a, v) in changes { sheet.set(v, at: a) }
        for (a, var copy) in arrays {
            // The paste left part of its range out.
            let others = Workbook.otherCells(of: a, reaching: CellAddress(row: copy.rows, col: copy.cols))
            if !others.allSatisfy({ changes[$0.at] != nil }) { (copy.rows, copy.cols, copy.spill) = (0, 0, nil) }
            if copy.rows == 0, copy.cols == 0, let first = copy.results?.first?.first { copy.results = [[first]] }
            Workbook.land(copy, at: a, in: &sheet)
        }
        sheets[s] = sheet
        return nil
    }

    private func formulaValue(sheet s: Int, _ a: CellAddress, body: String) -> CellValue {
        let key = Key(sheet: s, cell: a)
        // A formula read while it's being worked out reads itself.
        if inProgress.contains(key) {
            readItself = true
            return .error("#CIRC!")
        }
        if let v = memo[s]?[a] { return v }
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
        let expr = expression(body)
        // A formula that spills is worked out with the others on its sheet, which settles what each may fill.
        if spills(sheet: s, a, body: body) {
            let map = spillMap(s)
            let v: CellValue
            if map.blocked.contains(a) {
                v = .error("#SPILL!")
                if tooDeep == nil, spillsInProgress[s] == nil { memo[s, default: [:]][a] = v }
                return v
            } else if let grid = map.grids[a] ?? (spillsInProgress[s] != nil ? spillGrid(sheet: s, a, expr) : nil), !grid.isEmpty {
                v = grid.first?.first ?? .empty
                if tooDeep == nil, spillsInProgress[s] == nil { memo[s, default: [:]][a] = v }
                return v
            }
            // No result as a block: on to the ordinary way.
        }
        depth += 1
        defer { depth -= 1 }
        inProgress.insert(key)
        defer { inProgress.remove(key) }

        var v: CellValue
        if sheets[s].xlsx?.cells[a]?.array == true {
            let grid = Evaluator(host: self, sheet: s, arrayMode: true, cell: a).evaluateArray(expr)
            v = grid.first?.first ?? .empty
            if tooDeep == nil { arrayResults[key] = grid }
        } else {
            v = Evaluator(host: self, sheet: s, cell: a).evaluate(expr)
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

    private func expression(_ body: String) -> Expr {
        if let e = parsed[body] { return e }
        let e = Formula.parse(body)
        parsed[body] = e
        return e
    }

    // MARK: Formulas that spill

    /// Whether the formula in a cell is one that fills the cells beside and below it with its result: one made
    /// with UNIQUE, FILTER, SORT and their like, typed here. Only its own cell holds anything. The cells it
    /// fills are worked out when they're read, so they grow and shrink with the data, and something typed in
    /// one of them leaves it there and turns the formula to #SPILL!. An array formula from a file that
    /// Lean Sheets keeps as the file had it, with its fixed range, isn't one of these.
    private func spills(sheet s: Int, _ a: CellAddress, body: String) -> Bool {
        if let meta = sheets[s].xlsx?.cells[a] {
            if meta.array || meta.arrayMember != nil { return false }
            // A formula the file has as an ordinary one, still as the file has it, stays one: Excel gives it one cell.
            if meta.fromFile, meta.originalInput == sheets[s].input(a) { return false }
        }
        if let known = spillBodies[body] { return known }
        let answer = Evaluator.spills(expression(body))
        spillBodies[body] = answer
        return answer
    }

    /// The cells of a sheet whose formulas spill, top row first.
    private func anchors(sheet s: Int) -> [CellAddress] {
        if let known = spillAnchors[s] { return known }
        var found: [CellAddress] = []
        for (r, row) in sheets[s].rows.enumerated() {
            for (c, input) in row.enumerated() where input.hasPrefix("=") {
                let a = CellAddress(row: r, col: c)
                if spills(sheet: s, a, body: String(input.dropFirst())) { found.append(a) }
            }
        }
        spillAnchors[s] = found
        spillAnchorSets[s] = Set(found)
        return found
    }

    private func isAnchor(sheet s: Int, _ a: CellAddress) -> Bool {
        if spillAnchorSets[s] == nil { _ = anchors(sheet: s) }
        return spillAnchorSets[s]?.contains(a) ?? false
    }

    /// A spilling formula's whole result. An empty cell in it reads as 0, as Excel has it.
    private func spillGrid(sheet s: Int, _ a: CellAddress, _ expr: Expr) -> [[CellValue]] {
        let key = Key(sheet: s, cell: a)
        guard !inProgress.contains(key) else { return [[.error("#CIRC!")]] }
        inProgress.insert(key)
        defer { inProgress.remove(key) }
        let before = readItself
        readItself = false
        defer { readItself = readItself || before }
        let grid = Evaluator(host: self, sheet: s, arrayMode: true, cell: a).evaluateArray(expr)
        // One that reads its own cell, or a cell it fills, has no answer: it's a circle, and fills nothing.
        if readItself { return [[.error("#CIRC!")]] }
        // With a function Lean Sheets doesn't have in it, it's worked out as any other formula is (and shows #NAME?).
        if grid.count == 1, grid[0] == [.error(unsupportedError)] { return [] }
        return grid.map { row in
            row.map { v in v == .empty ? .number(0) : (v == .error(unsupportedError) ? .error("#NAME?") : v) }
        }
    }

    /// What every spilling formula on a sheet fills. A formula may fill only empty cells that no formula above
    /// it has taken; otherwise it's blocked.
    private func spillMap(_ s: Int) -> SpillMap {
        if let known = spillMaps[s] { return known }
        // Asked for from inside its own making (a spilling formula that reads cells another fills): as far as it has got.
        if let partial = spillsInProgress[s] { return partial }
        if let provisional = provisionalSpills[s] { return provisional }
        let cells = anchors(sheet: s)
        guard !cells.isEmpty else {
            spillMaps[s] = SpillMap()
            return SpillMap()
        }
        // Started while some other formula is half worked out, the spilling formulas can't read that one, and
        // would look as if they read themselves. Such a map is used for now and never kept (see `settleSpills`).
        let nested = !inProgress.isEmpty || !spillsInProgress.isEmpty
        let wasDeep = tooDeep != nil

        func place(_ a: CellAddress, _ grid: [[CellValue]], in map: inout SpillMap) {
            let rows = grid.count, cols = grid.first?.count ?? 0
            guard rows > 0, cols > 0 else { return }
            map.grids[a] = grid
            if rows == 1, cols == 1 { return }
            var free = a.row + rows <= 1_048_576 && a.col + cols <= 16_384
            if free {
                scan: for r in 0..<rows {
                    for c in 0..<cols where r > 0 || c > 0 {
                        let at = CellAddress(row: a.row + r, col: a.col + c)
                        if !sheets[s].input(at).isEmpty || map.cover[at] != nil { free = false; break scan }
                    }
                }
            }
            guard free else {
                map.blocked.insert(a)
                map.grids[a] = nil
                return
            }
            for r in 0..<rows {
                for c in 0..<cols where r > 0 || c > 0 { map.cover[CellAddress(row: a.row + r, col: a.col + c)] = a }
            }
        }
        func forget() {
            // What other formulas worked out along the way may have read a half-made map.
            for sheet in sheets.indices { memo[sheet]?.removeAll(keepingCapacity: true) }
            arrayResults.removeAll()
        }

        // First each formula in turn, reading what the ones before it fill.
        spillsInProgress[s] = SpillMap()
        for a in cells {
            let grid = spillGrid(sheet: s, a, expression(String(sheets[s].input(a).dropFirst())))
            place(a, grid, in: &spillsInProgress[s]!)
        }
        var map = spillsInProgress[s]!
        forget()
        // Then again, each reading what the first pass says all the others fill. One formula alone has
        // nothing of another's to read.
        if cells.count > 1 {
            var second = SpillMap()
            for a in cells { place(a, spillGrid(sheet: s, a, expression(String(sheets[s].input(a).dropFirst()))), in: &second) }
            map = second
            forget()
        }
        spillsInProgress[s] = nil
        if nested {
            provisionalSpills[s] = map
        } else {
            provisionalSpills.removeAll()
            // A pass that ran out of depth is thrown away by the driver, and this with it.
            if tooDeep == nil || wasDeep { spillMaps[s] = map }
        }
        return map
    }

    /// Works out what the spilling formulas fill before any other formula is, while nothing is half done.
    /// A formula that reads an empty cell or a whole column needs to know, and asking from inside its own
    /// working out would be too late: the spilling formulas couldn't read it back.
    private func settleSpills() {
        guard inProgress.isEmpty, spillsInProgress.isEmpty else { return }
        for s in sheets.indices where spillMaps[s] == nil { _ = spillMap(s) }
    }

    /// What a cell with nothing typed in it shows because a formula's result reaches it, if one does.
    public func spilledValue(sheet s: Int, _ a: CellAddress) -> CellValue? {
        guard s >= 0, s < sheets.count, !anchors(sheet: s).isEmpty else { return nil }
        let map = spillMap(s)
        guard let anchor = map.cover[a], let grid = map.grids[anchor] else { return nil }
        if inProgress.contains(Key(sheet: s, cell: anchor)) {
            readItself = true
            return nil
        }
        return Evaluator.element(grid, a.row - anchor.row, a.col - anchor.col)
    }

    /// The cell of the formula whose result fills this one, if one does.
    public func spillAnchor(sheet s: Int, _ a: CellAddress) -> CellAddress? {
        guard s >= 0, s < sheets.count, sheets[s].input(a).isEmpty, !anchors(sheet: s).isEmpty else { return nil }
        return spillMap(s).cover[a]
    }

    /// The range a spilling formula fills, its own cell included: nil for any other cell, and for one that's blocked.
    public func spillRange(sheet s: Int, _ a: CellAddress) -> CellRange? {
        guard s >= 0, s < sheets.count, isAnchor(sheet: s, a), let grid = spillMap(s).grids[a] else { return nil }
        return CellRange(a, CellAddress(row: a.row + grid.count - 1, col: a.col + (grid.first?.count ?? 1) - 1))
    }

    /// Takes up the file's own spilling formulas as formulas that spill here too, so they go on growing and
    /// shrinking with the data. A file has such a formula as an array formula with a mark on it, its range and
    /// a value in each cell of the range. One is taken up if Lean Sheets works it out to the same shape and
    /// would write its cells the way the file has them, leaving aside what each one's value is. The file's own
    /// XML for those cells is kept, and written back for each cell that still shows what the file has, so a
    /// file nobody edits comes back byte for byte. Any other such formula stays fixed to its range.
    func adoptSpills() {
        guard let package else { return }
        let mark = XLSXWriter.dynamicMark(in: package)
        guard mark.hasPart, let number = mark.index else { return }
        defer { spillMark = nil; usedSpillMark = false; invalidate() }
        for s in sheets.indices {
            let before = sheets[s]
            guard let state = before.xlsx else { continue }
            let cells = state.cells
            let found = cells.filter { a, cell in
                cell.array && cell.fromFile && cell.originalInput == before.input(a)
                    && cell.attrs.contains { $0.name == "cm" && $0.value == String(number) }
                    && cell.originalInput.hasPrefix("=") && Evaluator.spills(expression(String(cell.originalInput.dropFirst())))
                    && (cell.arrayExtent.map { ($0.row + 1) * ($0.col + 1) <= Evaluator.maxSpillCells } ?? false)
            }.keys.sorted()
            guard !found.isEmpty else { continue }

            func range(_ a: CellAddress) -> CellRange {
                let e = cells[a]?.arrayExtent ?? CellAddress(row: 0, col: 0)
                return CellRange(a, CellAddress(row: a.row + e.row, col: a.col + e.col))
            }
            func all(_ a: CellAddress) -> [CellAddress] {
                let r = range(a)
                return r.rows.flatMap { row in r.cols.map { CellAddress(row: row, col: $0) } }
            }
            // A cell as the file has it.
            func inFile(_ at: CellAddress) -> String? {
                guard let c = cells[at], c.fromFile else { return nil }
                let attrs = c.attrs.map { " \($0.name)=\"\(XMLScanner.escape($0.value, attribute: true))\"" }.joined()
                return c.inner.isEmpty ? "<\(state.ns)c r=\"\(at)\"\(attrs)/>" : "<\(state.ns)c r=\"\(at)\"\(attrs)>\(c.inner)</\(state.ns)c>"
            }
            // Its XML without the value and the kind of value, which change as the data does.
            func frame(_ xml: String?) -> String? {
                xml?.replacingOccurrences(of: "<\(state.ns)v>[^<]*</\(state.ns)v>", with: "", options: .regularExpression)
                    .replacingOccurrences(of: " t=\"(str|b|e|n)\"", with: "", options: .regularExpression)
            }

            // Every candidate at once: its formula becomes an ordinary one in its own cell, and the cells it fills hold nothing.
            var sheet = before
            for a in found {
                for at in all(a) where at != a {
                    sheet.set("", at: at)
                    sheet.xlsx?.cells[at] = cells[at]?.style == nil ? nil : XLSXCell.arriving(over: cells[at], input: "", value: .empty)
                }
                sheet.xlsx?.cells[a] = XLSXCell.arriving(over: cells[a], input: cells[a]!.originalInput, value: cells[a]!.originalValue)
                sheet.xlsx?.fileArrays[a] = nil
            }
            sheets[s] = sheet
            spillMark = number
            var styles = XLSXWriter.StyleAdder(package: package)
            let kept = found.filter { a in
                spillReference(sheet: s, a) == range(a) && all(a).allSatisfy { at in
                    frame(XLSXWriter.cellXML(book: self, index: s, at, input: sheets[s].input(at), meta: sheets[s].xlsx?.cells[at],
                                             ns: state.ns, styles: &styles)) == frame(inFile(at))
                }
            }
            guard styles.added.isEmpty, styles.addedFonts.isEmpty else { sheets[s] = before; continue }
            // The ones that don't come out the same go back to being what the file has.
            if kept.count < found.count {
                let dropped = Set(found).subtracting(kept)
                for a in dropped {
                    for at in all(a) {
                        sheet.set(before.input(at), at: at)
                        sheet.xlsx?.cells[at] = cells[at]
                    }
                    sheet.xlsx?.fileArrays[a] = state.fileArrays[a]
                }
            }
            for a in kept {
                for at in all(a) {
                    guard let xml = inFile(at), let cell = cells[at] else { continue }
                    sheet.xlsx?.spillOriginals[at] = SpillOriginal(xml: xml, value: cell.originalValue, input: at == a ? cell.originalInput : "",
                                                                   style: cell.style, range: at == a ? range(a) : nil)
                }
            }
            sheets[s] = sheet
        }
    }

    /// For a formula that spills, the range to save it with: what it fills, or its own cell when it's blocked
    /// or its result is one cell. nil for every other cell.
    func spillReference(sheet s: Int, _ a: CellAddress) -> CellRange? {
        guard s >= 0, s < sheets.count, isAnchor(sheet: s, a) else { return nil }
        let map = spillMap(s)
        if map.blocked.contains(a) { return CellRange(a, a) }
        guard let grid = map.grids[a] else { return nil }  // one with a function Lean Sheets doesn't have
        return CellRange(a, CellAddress(row: a.row + grid.count - 1, col: a.col + (grid.first?.count ?? 1) - 1))
    }

    /// Every cell on a sheet that a formula's result fills, the formulas' own cells left out.
    public func spilledCells(sheet s: Int) -> [CellAddress] {
        guard s >= 0, s < sheets.count, !anchors(sheet: s).isEmpty else { return [] }
        return spillMap(s).cover.keys.sorted()
    }

    /// Evaluates `key`, first evaluating (deepest first) the cells its chain reached at the depth limit.
    private func drive(_ key: Key) -> CellValue {
        settleSpills()
        driving = true
        stackStart = stackHere()
        stackLimit = Self.stackBudget()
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
        // A cell with nothing typed in it shows a value only where a formula's result reaches it.
        guard let v = input.isEmpty ? spilledValue(sheet: s, a) : value(sheet: s, a) else { return CellDisplay(text: "", kind: .empty) }
        switch v {
        case .empty: return CellDisplay(text: "", kind: .empty)
        case .text(let t): return CellDisplay(text: t, kind: .text)
        case .bool(let b): return CellDisplay(text: b ? "TRUE" : "FALSE", kind: .bool)
        case .error(let e): return CellDisplay(text: e, kind: .error)
        case .number(let n):
            if !rich && !input.hasPrefix("=") && !input.isEmpty { return CellDisplay(text: CellInput.readable(input), kind: .number) }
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
        spillMaps.removeAll()
        spillAnchors.removeAll()
        spillAnchorSets.removeAll()
        provisionalSpills.removeAll()
    }

    /// Rows and columns up to the last filled cell (cached until the next edit).
    public func usedSize(sheet s: Int) -> (rows: Int, cols: Int) {
        if let size = usedSizes[s] { return size }
        var size = sheets[s].usedSize
        // What formulas fill counts as used too, once it's known: while it's being worked out, only what's typed does.
        guard spillsInProgress[s] == nil else { return size }
        if !anchors(sheet: s).isEmpty {
            for at in spillMap(s).cover.keys { size = (Swift.max(size.rows, at.row + 1), Swift.max(size.cols, at.col + 1)) }
            guard spillMaps[s] != nil else { return size }
        }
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

    @discardableResult
    public func setInput(sheet s: Int, _ a: CellAddress, _ value: String) -> CellRange? {
        setInputs(sheet: s, [a: value])
    }

    /// Sets what's typed in cells. If that would change part of an array formula's range, nothing changes and
    /// the range is returned. Where it changes an array formula in a way that's allowed, setting the old inputs
    /// again doesn't bring the array back (see `coversArrayFormulas`).
    @discardableResult
    public func setInputs(sheet s: Int, _ changes: [CellAddress: String]) -> CellRange? {
        if let stopped = arrayFormula(splitBy: .inputs(changes), sheet: s) { return stopped }
        var sheet = sheets[s]
        endArrays(writtenBy: changes, in: &sheet, index: s)
        for (a, v) in changes { sheet.set(v, at: a) }
        sheets[s] = sheet
        return nil
    }

    public func setColumnWidth(sheet s: Int, column: Int, width: Double?) {
        sheets[s].columnWidths[column] = width
        columnsEdited.insert(s)
    }

    /// Inserts `count` empty rows before `row`, moving formulas and references along. Like the three below, it
    /// changes nothing and returns the range if the rows would go through an array formula's range.
    @discardableResult
    public func insertRows(sheet s: Int, at row: Int, count: Int) -> CellRange? {
        shift(sheet: s, rows: true, at: row, count: count)
    }

    @discardableResult
    public func deleteRows(sheet s: Int, at row: Int, count: Int) -> CellRange? {
        shift(sheet: s, rows: true, at: row, count: -count)
    }

    @discardableResult
    public func insertColumns(sheet s: Int, at col: Int, count: Int) -> CellRange? {
        shift(sheet: s, rows: false, at: col, count: count)
    }

    @discardableResult
    public func deleteColumns(sheet s: Int, at col: Int, count: Int) -> CellRange? {
        shift(sheet: s, rows: false, at: col, count: -count)
    }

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

    private func shift(sheet s: Int, rows byRows: Bool, at k: Int, count n: Int) -> CellRange? {
        guard n != 0, k >= 0 else { return nil }
        if let stopped = arrayFormula(splitBy: .shift(rows: byRows, at: k, count: abs(n), deleting: n < 0), sheet: s) { return stopped }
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
            sheet.rewriteFormulas(rewrite)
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
        return nil
    }

    static func shiftKeys<V>(_ dict: [Int: V], at k: Int, count n: Int) -> [Int: V] {
        var out: [Int: V] = [:]
        for (key, v) in dict {
            if let m = moved(key, .single, at: k, count: n) { out[m] = v }
        }
        return out
    }

    /// Sorts rows `rows` of a sheet by the values in `column`. Empty cells always go last. If that would sort
    /// the rows of an array formula's range apart, nothing changes and the range is returned.
    @discardableResult
    public func sortRows(sheet s: Int, rows: Range<Int>, by column: Int, ascending: Bool) -> CellRange? {
        guard rows.count > 1 else { return nil }
        if let stopped = arrayFormula(splitBy: .sort(rows: rows), sheet: s) { return stopped }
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
                    // The formula moved with its row; its file result still belongs to it.
                    cell?.rewriteFormula { Formula.translate($0, rows: to - from, cols: 0) }
                    x.cells[CellAddress(row: to, col: c)] = cell
                }
                sheet.xlsx = x
            }
        }
        sheets[s] = sheet
        return nil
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
        let metas = sheets[s].xlsx?.cells
        for (r, row) in sheets[s].rows.enumerated() {
            for (c, raw) in row.enumerated() where !raw.isEmpty {
                let a = CellAddress(row: r, col: c)
                let input = metas?[a]?.arrayMember != nil ? shownInput(sheet: s, a) : raw
                if input.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil ||
                    display(sheet: s, a).text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    out.append(a)
                }
            }
        }
        // And the cells a formula's result fills, which hold nothing themselves.
        for a in spilledCells(sheet: s)
        where display(sheet: s, a).text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            out.append(a)
        }
        return out.sorted()
    }

    /// Replaces `query` with `replacement` in every non-formula cell of a sheet. Returns how many cells changed.
    @discardableResult
    public func replaceAll(sheet s: Int, _ query: String, with replacement: String) -> Int {
        guard !query.isEmpty else { return 0 }
        var changes: [CellAddress: String] = [:]
        let metas = sheets[s].xlsx?.cells
        for (r, row) in sheets[s].rows.enumerated() {
            for (c, raw) in row.enumerated() where !raw.isEmpty && !raw.hasPrefix("=") {
                let a = CellAddress(row: r, col: c)
                // The other cells of an array formula's range hold its results: they're left alone, like formulas.
                if metas?[a]?.arrayMember != nil { continue }
                let new = raw.replacingOccurrences(of: query, with: replacement, options: [.caseInsensitive])
                if new != raw { changes[a] = new }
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
    /// cells the paste covers become #REF!. `cells` and `arrays` are what `copiedCells` gave when they were cut.
    /// If they'd land on part of an array formula's range, nothing changes and the range is returned.
    @discardableResult
    public func moveCells(_ cells: [[String]], arrays: [ArrayCopy] = [], from block: CellRange, sheet from: Int,
                          to: CellAddress, sheet onto: Int) -> CellRange? {
        let size = (rows: block.rows.count, cols: block.cols.count)
        let covered = CellRange(to, CellAddress(row: to.row + size.rows - 1, col: to.col + size.cols - 1))
        if let stopped = arrayFormula(splitBy: .move(onto: covered), sheet: onto) { return stopped }
        let move = Move(source: sheets[from].name, block: block, rows: to.row - block.start.row,
                        cols: to.col - block.start.col, destination: sheets[onto].name, overwritten: covered)
        var all = sheets
        let landing = covered.rows.lazy.flatMap { r in covered.cols.lazy.map { CellAddress(row: r, col: $0) } }
        for i in all.indices {
            let name = all[i].name
            all[i].rewriteFormulas(leaving: i == onto ? covered : nil) { move.rewrite($0, writtenOn: name, livesOn: name) }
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
        Workbook.clearArrays(at: landing, in: &all[onto])
        // Array formulas among the cut cells are array formulas where they land. Clearing the cut cells ended
        // them there, so which they were, and the file's results for those that keep them, come from `arrays`.
        let cut = arrays.map { (at: CellAddress(row: block.start.row + $0.row, col: block.start.col + $0.col), copy: $0) }
            .filter { block.contains($0.at) }
        // The cell a one-cell array formula was cut from would otherwise still count as one.
        Workbook.clearArrays(at: cut.map(\.at), in: &all[from])
        for (a, copy) in cut {
            Workbook.land(copy, at: CellAddress(row: a.row + move.rows, col: a.col + move.cols), in: &all[onto])
        }
        sheets = all
        return nil
    }

    /// The input to put in `to` when copying `from`'s content there: formulas move their relative references.
    public static func copiedInput(_ input: String, from: CellAddress, to: CellAddress) -> String {
        guard input.hasPrefix("="), input.count > 1 else { return input }
        return "=" + Formula.translate(String(input.dropFirst()), rows: to.row - from.row, cols: to.col - from.col)
    }
}
