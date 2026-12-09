import Foundation

// What a spreadsheet window does with the engine, kept here so the Mac app and the Windows app do the same thing:
// reading and writing a file by its kind, what Copy puts on the clipboard and what Paste makes of it, Fill, the
// figures in the bottom bar, and the words used when an edit is refused.

/// A spreadsheet file's kind.
public enum FileKind: String, CaseIterable, Sendable {
    case csv, tsv, xlsx
    /// Read by converting: what LibreOffice saves, and what Excel saved before 2007.
    case ods, xls

    /// The kind a file's extension says it is. Anything not known is read as CSV.
    public init(extension ext: String) {
        switch ext.lowercased() {
        case "ods": self = .ods
        case "xls": self = .xls
        case "xlsx", "xlsm": self = .xlsx
        case "tsv", "tab": self = .tsv
        default: self = .csv
        }
    }

    /// Opened as a new workbook holding what was read, never written back.
    public var isConverted: Bool { self == .ods || self == .xls }

    /// What a converted file is, in words, for the message shown when one opens.
    public var convertedNotice: (what: String, cameAcross: String)? {
        switch self {
        case .xls: return ("an old Excel workbook", "the values came across, with each formula's last result in place of the formula")
        case .ods: return ("an OpenDocument spreadsheet", "the values and formulas came across")
        default: return nil
        }
    }

    /// The message shown once when a converted file opens.
    public func convertedMessage(fileName: String) -> String? {
        guard let notice = convertedNotice else { return nil }
        return "\(fileName) is \(notice.what), which Lean Sheets reads but doesn't save. This is a copy of it as an Excel workbook: \(notice.cameAcross), and formatting and charts did not. The original file is unchanged."
    }
}

/// A file that couldn't be read: what to say, and what went wrong underneath.
public struct OpenFailure: Error, Equatable {
    public var message: String
    public var detail: String
}

extension Workbook {
    /// Reads a file of the given kind. `name` names the sheet of a CSV or TSV.
    public static func read(_ data: Data, kind: FileKind, name: String) throws -> Workbook {
        switch kind {
        case .ods, .xls:
            do {
                return kind == .xls ? try XLS.read(data) : try ODS.read(data)
            } catch {
                throw OpenFailure(message: "Lean Sheets couldn't open this \(kind == .xls ? "workbook" : "spreadsheet").", detail: "\(error)")
            }
        case .xlsx:
            do {
                return try Workbook.open(xlsx: data)
            } catch {
                throw OpenFailure(message: "Lean Sheets couldn't open this workbook.", detail: "\(error)")
            }
        case .tsv:
            return Workbook.open(csv: data, name: name, delimiter: 9)
        case .csv:
            return Workbook.open(csv: data, name: name)
        }
    }

    /// The file's bytes in a kind it can be saved as. A CSV or TSV holds `sheet` only, and keeps the quoting,
    /// encoding and line endings it was opened with.
    public func data(as kind: FileKind, sheet: Int) throws -> Data {
        let sheet = Swift.max(0, Swift.min(sheet, sheets.count - 1))
        switch kind {
        case .xlsx, .ods, .xls:
            return try xlsxData()
        case .tsv:
            var format = CSVFormat.tab
            if case .csv(let f) = self.format { format = f; format.delimiter = 9 }
            return csvData(sheet: sheet, format: format)
        case .csv:
            var format = CSVFormat()
            if case .csv(let f) = self.format { format = f; if f.delimiter == 9 { format.delimiter = 44 } }
            return csvData(sheet: sheet, format: format)
        }
    }

    /// The cells of a sheet that show something else in `new` than in `old`. Past 200,000 cells it isn't
    /// worked out: the sheet is still reloaded, there's just no flash to say where.
    public static func changedCells(from old: Workbook, to new: Workbook, sheet: Int) -> [CellAddress] {
        guard old.sheets.indices.contains(sheet), new.sheets.indices.contains(sheet) else { return [] }
        let a = old.usedSize(sheet: sheet), b = new.usedSize(sheet: sheet)
        let rows = Swift.max(a.rows, b.rows), cols = Swift.max(a.cols, b.cols)
        guard rows * cols <= 200_000 else { return [] }
        var changed: [CellAddress] = []
        for row in 0..<rows {
            for col in 0..<cols {
                let cell = CellAddress(row: row, col: col)
                if old.display(sheet: sheet, cell) != new.display(sheet: sheet, cell) { changed.append(cell) }
            }
        }
        return changed
    }

    /// The part of `range` that holds anything: a whole column or row selected reaches only as far as the
    /// sheet's data (but always at least one cell).
    public func used(sheet: Int, _ range: CellRange) -> CellRange {
        let used = usedSize(sheet: sheet)
        let end = CellAddress(row: Swift.min(range.end.row, Swift.max(range.start.row, used.rows - 1)),
                              col: Swift.min(range.end.col, Swift.max(range.start.col, used.cols - 1)))
        return CellRange(range.start, end)
    }

    /// What clearing `range` changes: each cell that holds something, set to nothing.
    public func clearing(sheet: Int, _ range: CellRange) -> [CellAddress: String] {
        var changes: [CellAddress: String] = [:]
        for r in range.rows {
            for c in range.cols {
                let a = CellAddress(row: r, col: c)
                if !input(sheet: sheet, a).isEmpty { changes[a] = "" }
            }
        }
        return changes
    }

    /// The rows Sort reorders: the selected ones if several cells of a column are selected, otherwise the
    /// whole table below a title row. Nil if there's nothing to sort.
    public func rowsToSort(sheet: Int, selection: CellRange, selectingCells: Bool) -> Range<Int>? {
        let rows: Range<Int>
        if selectingCells && selection.rowCount > 1 {
            rows = selection.start.row..<(selection.end.row + 1)
        } else {
            rows = (hasHeaderRow(sheet: sheet) ? 1 : 0)..<usedSize(sheet: sheet).rows
        }
        return rows.count > 1 ? rows : nil
    }

    /// The bottom bar's figures for a selection: sum, average, min, max and count of a range, or a line about
    /// the sheet for a single cell. A figure with an empty label is a line of status text.
    public func statusFigures(sheet: Int, selection: CellRange) -> [(label: String, value: String)] {
        let s = selection
        if !s.isSingle && s.rowCount * s.colCount <= 2_000_000 {
            var sum = 0.0, count = 0, filled = 0
            var lo = Double.infinity, hi = -Double.infinity
            for r in s.rows {
                for c in s.cols {
                    let a = CellAddress(row: r, col: c)
                    if input(sheet: sheet, a).isEmpty && spilledValue(sheet: sheet, a) == nil { continue }
                    filled += 1
                    if case .number(let n) = value(sheet: sheet, a) {
                        sum += n; count += 1; lo = Swift.min(lo, n); hi = Swift.max(hi, n)
                    }
                }
            }
            func f(_ n: Double) -> String { NumberFormat.format(n, code: abs(n) >= 1e15 ? "0.00E+00" : "#,##0.##########") }
            if count > 0 {
                return [("Sum", f(sum)), ("Average", f(sum / Double(count))), ("Min", f(lo)), ("Max", f(hi)), ("Count", String(filled))]
            }
            return [("", filled == 0 ? "Empty" : "Count \(filled)")]
        }
        let used = usedSize(sheet: sheet)
        let rows = NumberFormat.format(Double(used.rows), code: "#,##0"), cols = NumberFormat.format(Double(used.cols), code: "#,##0")
        return [("", used.rows == 0 ? "Empty sheet" : "\(rows) row\(used.rows == 1 ? "" : "s") × \(cols) column\(used.cols == 1 ? "" : "s")")]
    }

    /// What Replace All says it did.
    public func replaceAllStatus(sheet: Int, _ query: String, replaced count: Int) -> String {
        if count > 0 { return "Replaced in \(count) cell\(count == 1 ? "" : "s")" }
        let matches = allMatches(sheet: sheet, query)
        if matches.isEmpty { return "No cells contain “\(query)”" }
        if matches.allSatisfy({ isFormula(sheet: sheet, $0) }) {
            return "Only formulas contain “\(query)”, and Replace All leaves formulas alone"
        }
        return "Nothing changed"
    }

    /// The words for an edit refused because it would change part of the array formula filling `range`.
    public static func refusal(_ range: CellRange) -> (title: String, detail: String) {
        ("You can't change part of an array formula.",
         "Cells \(range.description) hold one array formula. Clear, cut, paste over or delete all of them at once, or edit the formula in \(range.start.description).")
    }

    /// What asking before saving a workbook of several sheets as one CSV or TSV says.
    public func singleSheetWarning(sheet: Int, as kind: FileKind) -> (title: String, detail: String) {
        ("Save only “\(sheets[sheet].name)”?",
         "A \(kind == .tsv ? "TSV" : "CSV") file holds one sheet, so the other \(sheets.count - 1) and any formatting won't be in it. The original workbook isn't changed.")
    }
}

/// Copy, Cut, Paste and Fill. The clipboard holds the cells twice: as tab-separated text for other programs,
/// and as JSON in Lean Sheets' own format (`Clipboard.format`) with the formulas, array formulas and where they
/// came from.
public enum Clipboard {
    /// The name of Lean Sheets' own clipboard format, on both platforms.
    public static let format = "org.leansheets.cells"

    /// What Copy puts on the clipboard for `range`. A cut is marked with the workbook, sheet and edit count, so
    /// pasting it back into the same, unchanged workbook moves the cells as Excel does (formulas that point at
    /// them follow). A copy shifts relative references instead. Array formulas are listed, so they stay array
    /// formulas where they're pasted.
    public static func copy(_ book: Workbook, sheet: Int, _ range: CellRange, cut: Bool) -> (text: String, payload: [String: Any]) {
        let copied = book.copiedCells(sheet: sheet, range, cut: cut)
        var shown: [String] = []
        for r in range.rows {
            let rowShown = range.cols.map { book.display(sheet: sheet, CellAddress(row: r, col: $0)).text }
            shown.append(rowShown.map { $0.contains("\t") || $0.contains("\n") ? "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" : $0 }.joined(separator: "\t"))
        }
        let payload: [String: Any] = ["row": range.start.row, "col": range.start.col, "cells": copied.cells,
                                      "arrays": copied.arrays.map(\.plist), "cut": cut,
                                      "prefixes": book.functionPrefixes,
                                      "doc": book.identifier, "sheet": sheet, "edits": book.editCount]
        return (shown.joined(separator: "\n"), payload)
    }

    public static func encode(_ payload: [String: Any]) -> Data? { try? JSONSerialization.data(withJSONObject: payload) }

    public static func decode(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }

    /// What a paste does.
    public enum Paste {
        /// Nothing usable on the clipboard.
        case nothing
        /// A cut from this workbook with nothing changed since: move the cells, like Excel. Once moved, the
        /// clipboard should hold `payloadAfterMove`, and `landed` is selected.
        case move(cells: [[String]], arrays: [Workbook.ArrayCopy], from: CellRange, sheet: Int, to: CellAddress, landed: CellRange)
        /// Set these cells (and array formulas), then select `filled`.
        case cells(changes: [CellAddress: String], arrays: [CellAddress: Workbook.ArrayCopy], filled: CellRange)
    }

    /// Works out a paste onto `selection` from what's on the clipboard: Lean Sheets' own `payload` if there is
    /// one, otherwise `text` from another program. `repeatToFill` is true when cells (not whole rows or
    /// columns) are selected: then one copied cell fills the whole selection, and a block repeats to fill a
    /// larger one. A payload from another workbook teaches this one its function prefixes.
    public static func plan(_ book: Workbook, sheet: Int, selection s: CellRange, repeatToFill: Bool,
                            payload obj: [String: Any]?, text: String?) -> Paste {
        var block: [[String]] = []
        var copies: [Workbook.ArrayCopy] = []
        var origin: CellAddress?
        var isCut = false
        var fromSheet: Int?
        if let obj, let cells = obj["cells"] as? [[String]], let r = obj["row"] as? Int, let c = obj["col"] as? Int {
            block = cells
            copies = (obj["arrays"] as? [Any] ?? []).compactMap { Workbook.ArrayCopy(plist: $0) }
            if obj["doc"] as? String != book.identifier {
                // Its array formulas read this workbook's cells now, so they're worked out here.
                copies = copies.map(\.inAnotherWorkbook)
                // Its formulas may use functions this workbook has never seen: they keep the prefixes they had.
                book.rememberFunctionPrefixes(obj["prefixes"] as? [String: String] ?? [:])
            }
            origin = CellAddress(row: r, col: c)
            isCut = obj["cut"] as? Bool == true
            fromSheet = obj["sheet"] as? Int
            if isCut, obj["doc"] as? String == book.identifier, obj["edits"] as? Int == book.editCount,
               let from = obj["sheet"] as? Int, from >= 0, from < book.sheets.count, !cells.isEmpty {
                let width = Swift.max(1, cells.map(\.count).max() ?? 1)
                let moved = CellRange(CellAddress(row: r, col: c), CellAddress(row: r + cells.count - 1, col: c + width - 1))
                let to = s.start
                let landed = CellRange(to, CellAddress(row: to.row + cells.count - 1, col: to.col + width - 1))
                return .move(cells: cells, arrays: copies, from: moved, sheet: from, to: to, landed: landed)
            }
        } else if let text {
            block = CSV.pastedBlock(text)
        }
        guard !block.isEmpty else { return .nothing }
        var changes: [CellAddress: String] = [:]
        // A cut that can't be moved, pasted on another sheet: its array formulas read this sheet's cells now.
        if isCut, fromSheet != sheet { copies = copies.map(\.onAnotherSheet) }
        // Where a cut that can't be moved (it's stale, or from another window) came from.
        let cutBlock = isCut ? origin.map { o in
            CellRange(o, CellAddress(row: o.row + block.count - 1, col: o.col + Swift.max(1, block.map(\.count).max() ?? 1) - 1))
        } : nil
        let fill = repeatToFill && (s.rowCount % block.count == 0) && (s.colCount % Swift.max(1, block[0].count) == 0)
        let rows = fill ? s.rowCount : block.count
        let cols = fill ? s.colCount : (block.map(\.count).max() ?? 1)
        // Each copy of the block has its array formulas in the same places.
        var arrays: [CellAddress: Workbook.ArrayCopy] = [:]
        for copy in copies {
            for dr in stride(from: 0, to: rows, by: block.count) {
                for dc in stride(from: 0, to: cols, by: Swift.max(1, block[0].count)) {
                    arrays[CellAddress(row: s.start.row + dr + copy.row, col: s.start.col + dc + copy.col)] = copy
                }
            }
        }
        for dr in 0..<rows {
            for dc in 0..<cols {
                let src = block[dr % block.count]
                let value = dc % Swift.max(1, src.count) < src.count ? src[dc % Swift.max(1, src.count)] : ""
                let to = CellAddress(row: s.start.row + dr, col: s.start.col + dc)
                if let origin, let moved = cutBlock {
                    changes[to] = Workbook.movedInput(value, block: moved, rows: s.start.row - origin.row, cols: s.start.col - origin.col)
                } else if let origin {
                    let from = CellAddress(row: origin.row + dr % block.count, col: origin.col + dc % Swift.max(1, src.count))
                    changes[to] = Workbook.copiedInput(value, from: from, to: to)
                } else {
                    changes[to] = value
                }
            }
        }
        let filled = CellRange(s.start, CellAddress(row: s.start.row + Swift.max(1, rows) - 1, col: s.start.col + Swift.max(1, cols) - 1))
        return .cells(changes: changes, arrays: arrays, filled: filled)
    }

    /// After a cut was moved: pasting again copies from the new place, the cells as they are there now, since
    /// the move rewrote the references between them.
    public static func payloadAfterMove(_ payload: [String: Any], _ book: Workbook, sheet: Int, landed: CellRange) -> [String: Any] {
        let copied = book.copiedCells(sheet: sheet, landed)
        var out = payload
        out["cells"] = copied.cells
        out["arrays"] = copied.arrays.map(\.plist)
        out["cut"] = false
        out["row"] = landed.start.row
        out["col"] = landed.start.col
        out["sheet"] = sheet
        return out
    }

    /// Fill Down or Fill Right over `range`: each cell becomes a copy of the first one in its column or row,
    /// and a copy of an array formula is one too. Nil when there's nothing to fill.
    public static func fill(_ book: Workbook, sheet: Int, _ s: CellRange, down: Bool)
        -> (changes: [CellAddress: String], arrays: [CellAddress: Workbook.ArrayCopy])? {
        var changes: [CellAddress: String] = [:]
        var arrays: [CellAddress: Workbook.ArrayCopy] = [:]
        func copy(_ src: CellAddress, to cells: [CellAddress]) {
            let copied = book.copiedCells(sheet: sheet, CellRange(src, src))
            for to in cells {
                changes[to] = Workbook.copiedInput(copied.cells[0][0], from: src, to: to)
                arrays[to] = copied.arrays.first
            }
        }
        if down {
            guard s.rowCount > 1 else { return nil }
            for c in s.cols {
                copy(CellAddress(row: s.start.row, col: c), to: ((s.start.row + 1)...s.end.row).map { CellAddress(row: $0, col: c) })
            }
        } else {
            guard s.colCount > 1 else { return nil }
            for r in s.rows {
                copy(CellAddress(row: r, col: s.start.col), to: ((s.start.col + 1)...s.end.col).map { CellAddress(row: r, col: $0) })
            }
        }
        return changes.isEmpty ? nil : (changes, arrays)
    }
}
