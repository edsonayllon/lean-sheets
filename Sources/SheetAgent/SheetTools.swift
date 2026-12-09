import Foundation
import SheetCore

/// What an AI agent can do to a spreadsheet: look at it, read a range, find text and write cells, through the
/// same engine as the app, so a write changes only the cells it names and the rest comes back as it was.
///
/// The tools are described once here and offered two ways. The MCP server gives them a file's path: each call
/// opens the file, does one thing and (for a write) saves it. The assistant inside the app gives them the
/// workbook that's open in a window: nothing is opened or saved, and the app puts each change on its undo list.
public enum SheetTools {
    public struct Failure: Error, Equatable {
        public var message: String
        public init(_ message: String) { self.message = message }
    }

    public struct Tool {
        public var name: String
        public var title: String
        public var description: String
        public var inputSchema: JSON
        public var readOnly: Bool
    }

    /// What a tool changed in an open workbook, for the app to show: the sheet, and the cells if it was cells
    /// (nil when rows or columns moved).
    public struct Change: Equatable {
        public var sheet: Int
        public var cells: [CellAddress]?
    }

    /// The most one `read_range` returns. A model reads every cell it's given, so a large sheet is read in parts.
    public static let maxRows = 200
    public static let maxColumns = 50
    static let maxMatches = 100
    static let maxListed = 50
    /// Past this many formulas the write still happens, but what they recalculated to isn't listed.
    static let maxWatchedFormulas = 20_000
    static let maxSheetRows = 1_048_576
    static let maxSheetColumns = 16_384
    /// How far past a sheet's data a write may land.
    static let maxGapRows = 10_000
    static let maxGapColumns = 500

    static let pathProperty: JSON = [
        "type": "string",
        "description": "Absolute path of a .csv, .tsv or .xlsx file.",
    ]
    static let sheetProperty: JSON = [
        "type": "string",
        "description": "Sheet name, or its number counting from 1. Leave out for the first sheet.",
    ]

    /// The tools for files, each taking the file's `path`: what the MCP server offers.
    public static let tools: [Tool] = definitions(open: false)
    /// The same tools for the workbook open in the app: no `path`, and no `dry_run`, since a change there is
    /// seen at once and can be undone.
    public static let openTools: [Tool] = definitions(open: true)

    /// An input schema. For a file it takes `path` first and, for a change, `dry_run`.
    static func schema(open: Bool, _ properties: [String: JSON], required: [String] = [], changes: Bool = false) -> JSON {
        var properties = properties
        var required = required
        if !open {
            properties["path"] = pathProperty
            required.insert("path", at: 0)
            if changes { properties["dry_run"] = ["type": "boolean", "description": "Work out the result but don't save the file."] }
        }
        return [
            "type": "object",
            "properties": .object(properties),
            "required": .array(required.map(JSON.string)),
            "additionalProperties": false,
        ]
    }

    static func definitions(open: Bool) -> [Tool] {
        // In the app a change shows in the window and waits for the person to save; for a file it's saved.
        let saves = open ? "" : " and saves the file"
        return [
        Tool(
            name: "describe_workbook",
            title: open ? "Describe the open spreadsheet" : "Describe a spreadsheet file",
            description: (open ? "Lists the sheets of the spreadsheet the person has open with each one's size and first row. "
                               : "Lists the sheets of a .csv, .tsv or .xlsx file with each one's size and first row. ")
                + "Call this first to learn the sheet names and where the data is.",
            inputSchema: schema(open: open, [:]),
            readOnly: true),
        Tool(
            name: "read_range",
            title: "Read cells",
            description: "Returns the cells of a range as a tab-separated grid with column letters and row numbers, "
                + "showing each cell as the spreadsheet shows it ($1,200.00, 15%, 2026-11-27), followed by the "
                + "formulas in the range. Without a range it reads the sheet from A1. At most \(maxRows) rows and "
                + "\(maxColumns) columns come back per call; the reply says when there is more.",
            inputSchema: schema(open: open, [
                "sheet": sheetProperty,
                "range": ["type": "string", "description": "A range such as A1:F40, or one cell such as B7."],
            ]),
            readOnly: true),
        Tool(
            name: "find",
            title: "Find text",
            description: "Finds the cells whose shown text contains the query, ignoring case, in one sheet or "
                + "in every sheet. Returns each cell's address and text, up to \(maxMatches) matches.",
            inputSchema: schema(open: open, [
                "query": ["type": "string", "description": "The text to look for."],
                "sheet": [
                    "type": "string",
                    "description": "Sheet name, or its number counting from 1. Leave out to search every sheet.",
                ],
            ], required: ["query"]),
            readOnly: true),
        Tool(
            name: "write_cells",
            title: "Write cells",
            description: "Sets cells as if typed in\(open ? "" : " and saves the file in its own format"). A value starting with = "
                + "is a formula; an empty string clears the cell. Only the named cells change: the rest of the "
                + "\(open ? "spreadsheet" : "file"), formatting included, is kept as it was. The reply lists what changed and what the "
                + "formulas that depend on it now show. Give single cells in `cells`, or a block of rows in `rows` "
                + "starting at `start`."
                + (open ? " The person sees the change at once and can undo it." : " Set `dry_run` to see the result without saving."),
            inputSchema: schema(open: open, [
                "sheet": sheetProperty,
                "cells": [
                    "type": "object",
                    "description": "Cell address to what to type there, for example {\"D2\": \"8\", \"F20\": \"=SUM(F2:F16)\"}.",
                    "additionalProperties": ["type": ["string", "number", "boolean", "null"]],
                ],
                "start": ["type": "string", "description": "Top-left cell for `rows`, such as A20."],
                "rows": [
                    "type": "array",
                    "description": "Rows of values written from `start`, each an array of what to type in the cells.",
                    "items": ["type": "array", "items": ["type": ["string", "number", "boolean", "null"]]],
                ],
            ], changes: true),
            readOnly: false),
        Tool(
            name: "insert",
            title: "Insert rows or columns",
            description: "Inserts empty rows above a row, or empty columns to the left of a column\(open ? "" : ","+saves). "
                + "Everything below or to the right moves over, and formulas that refer to it are updated to "
                + "follow. Give `row` (a row number) or `column` (a column letter), not both.",
            inputSchema: schema(open: open, [
                "sheet": sheetProperty,
                "row": ["type": "integer", "description": "Insert above this row, such as 5."],
                "column": ["type": "string", "description": "Insert to the left of this column, such as C."],
                "count": ["type": "integer", "description": "How many to insert. 1 if left out."],
            ], changes: true),
            readOnly: false),
        Tool(
            name: "delete",
            title: "Delete rows or columns",
            description: "Deletes whole rows or whole columns, with what they hold\(open ? "" : ","+saves). Everything "
                + "below or to the right moves in, and formulas are updated; one that referred to a deleted cell "
                + "shows #REF!. To empty cells without moving anything, use write_cells with empty strings. Give "
                + "`row` or `column`, not both.",
            inputSchema: schema(open: open, [
                "sheet": sheetProperty,
                "row": ["type": "integer", "description": "The first row to delete, such as 5."],
                "column": ["type": "string", "description": "The first column to delete, such as C."],
                "count": ["type": "integer", "description": "How many to delete. 1 if left out."],
            ], changes: true),
            readOnly: false),
        Tool(
            name: "sort",
            title: "Sort rows",
            description: "Sorts the rows of a sheet by one column\(saves). Numbers sort as numbers and "
                + "text as text. A title row at the top stays where it is: it's detected, or say so with `header`. "
                + "Without `rows`, the block of data from the top down to the first empty row is sorted, so totals "
                + "kept below a gap stay where they are.",
            inputSchema: schema(open: open, [
                "sheet": sheetProperty,
                "column": ["type": "string", "description": "The column to sort by, such as B."],
                "rows": ["type": "string", "description": "The rows to sort, as first:last, such as 2:16. Leave out for the block of data at the top."],
                "descending": ["type": "boolean", "description": "Largest first, or Z to A. Smallest first if left out."],
                "header": ["type": "boolean", "description": "Whether row 1 is a title row that stays on top. Detected if left out."],
            ], required: ["column"], changes: true),
            readOnly: false),
        ]
    }

    /// Runs a tool on the file its `path` names and returns what to tell the agent. A `Failure` is something
    /// the agent can act on (a path that isn't there, a range that isn't one); it's told in words, with what
    /// to do instead.
    public static func call(_ name: String, _ arguments: JSON) throws -> String {
        guard tools.contains(where: { $0.name == name }) else { throw Failure("There is no tool named \(name).") }
        return try run(name, arguments, on: try open(arguments)).text
    }

    /// Runs a tool on a workbook that's open in the app. Nothing is read from disk or saved: a write changes
    /// `book` itself and says which cells, and making that undoable is the caller's part. A tool that throws
    /// has changed nothing.
    public static func call(_ name: String, _ arguments: JSON, on book: Workbook, named: String) throws -> (text: String, change: Change?) {
        guard openTools.contains(where: { $0.name == name }) else { throw Failure("There is no tool named \(name).") }
        if arguments["dry_run"]?.bool == true { throw Failure("There's no dry run here. Make the change: the person sees it and can undo it.") }
        return try run(name, arguments, on: OpenFile(url: nil, book: book, isTabSeparated: false, name: named))
    }

    static func run(_ name: String, _ arguments: JSON, on file: OpenFile) throws -> (text: String, change: Change?) {
        switch name {
        case "describe_workbook": return (describe(file), nil)
        case "read_range": return (try readRange(file, arguments), nil)
        case "find": return (try find(file, arguments), nil)
        case "write_cells": return try writeCells(file, arguments)
        case "insert": return try insertOrDelete(file, arguments, deleting: false)
        case "delete": return try insertOrDelete(file, arguments, deleting: true)
        case "sort": return try sort(file, arguments)
        default: throw Failure("There is no tool named \(name).")
        }
    }

    // MARK: Files

    /// The workbook a tool works on: read from a file, or (with no `url`) the one open in the app.
    struct OpenFile {
        var url: URL?
        var book: Workbook
        var isTabSeparated: Bool
        /// Set for a format that's read by converting it (.ods, .xls): it can't be saved back as it was.
        var convertedFrom: String?
        var name: String
    }

    static func open(_ arguments: JSON) throws -> OpenFile {
        guard let path = arguments["path"]?.string, !path.isEmpty else { throw Failure("Give the file's path in `path`.") }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let ext = url.pathExtension.lowercased()
        guard ["csv", "tsv", "tab", "txt", "xlsx", "ods", "xls"].contains(ext) else {
            throw Failure("\(url.lastPathComponent) isn't a spreadsheet file Lean Sheets reads (.csv, .tsv, .xlsx, .ods, .xls). A .numbers file needs exporting to .xlsx or CSV first.")
        }
        guard let data = try? Data(contentsOf: url) else {
            throw Failure("There's no readable file at \(url.path). Check the path; it must be absolute.")
        }
        let tabs = ext == "tsv" || ext == "tab"
        if ext == "ods" || ext == "xls" {
            let kind = ext == "ods" ? "an OpenDocument spreadsheet" : "an old Excel workbook (.xls)"
            guard let book = ext == "ods" ? try? ODS.read(data) : try? XLS.read(data) else {
                throw Failure("\(url.lastPathComponent) couldn't be read as \(kind). It may be damaged or protected with a password.")
            }
            return OpenFile(url: url, book: book, isTabSeparated: false, convertedFrom: kind, name: url.lastPathComponent)
        }
        if ext == "xlsx" {
            guard let book = try? Workbook.open(xlsx: data) else {
                throw Failure("\(url.lastPathComponent) couldn't be read as an Excel workbook. It may be damaged or protected with a password.")
            }
            return OpenFile(url: url, book: book, isTabSeparated: false, name: url.lastPathComponent)
        }
        let name = url.deletingPathExtension().lastPathComponent
        return OpenFile(url: url, book: Workbook.open(csv: data, name: name, delimiter: tabs ? 9 : nil), isTabSeparated: tabs, name: url.lastPathComponent)
    }

    static func save(_ file: OpenFile) throws {
        guard let url = file.url else { return }
        if let kind = file.convertedFrom {
            throw Failure("Nothing was changed. \(file.name) is \(kind), which Lean Sheets reads but doesn't write. Open it in Lean Sheets and save it as .xlsx, then edit that file.")
        }
        let data: Data
        switch file.book.format {
        case .xlsx:
            guard let d = try? file.book.xlsxData() else { throw Failure("\(file.name) couldn't be written. Nothing was saved.") }
            data = d
        case .csv: data = file.book.csvData(sheet: 0)
        }
        do { try data.write(to: url, options: .atomic) } catch {
            throw Failure(saveFailure(file.name, error))
        }
    }

    /// What a failed save says. On Windows a file that another program has open (Excel keeps every file it
    /// shows open) can't be replaced, which is by far the likeliest reason, so it says so.
    static func saveFailure(_ name: String, _ error: Error, windows: Bool = SheetTools.onWindows) -> String {
        let base = "\(name) couldn't be saved (\(error.localizedDescription)). The file is unchanged."
        return windows ? base + " If it's open in another program, such as Excel, close it there and try again." : base
    }

    #if os(Windows)
    static let onWindows = true
    #else
    static let onWindows = false
    #endif

    /// The sheet an argument names: by name (case ignored), or by number from 1. No argument is the first sheet.
    static func sheetIndex(_ argument: JSON?, in book: Workbook) throws -> Int {
        let names = book.sheets.map(\.name)
        let wanted: String
        switch argument {
        case .none, .some(.null): return 0
        case .some(.string(let s)): wanted = s
        case .some(.number(let n)):
            guard let i = Int(exactly: n) else { throw Failure("`sheet` is a sheet's name or its number.") }
            wanted = String(i)
        default: throw Failure("`sheet` is a sheet's name or its number.")
        }
        if let i = names.firstIndex(of: wanted) { return i }
        if let i = names.firstIndex(where: { $0.lowercased() == wanted.lowercased() }) { return i }
        if let n = Int(wanted), names.indices.contains(n - 1) { return n - 1 }
        throw Failure("There's no sheet named \"\(wanted)\". The sheets are: \(names.joined(separator: ", ")).")
    }

    /// "A1:F40" or "B7", with a "Sheet!" in front allowed (it picks the sheet).
    static func parseRange(_ text: String, sheet: inout Int, book: Workbook) throws -> CellRange {
        var rest = text.trimmingCharacters(in: .whitespaces)
        if let bang = rest.lastIndex(of: "!") {
            var name = String(rest[..<bang])
            if name.hasPrefix("'"), name.hasSuffix("'"), name.count >= 2 { name = String(name.dropFirst().dropLast()) }
            sheet = try sheetIndex(.string(name), in: book)
            rest = String(rest[rest.index(after: bang)...])
        }
        let parts = rest.replacingOccurrences(of: "$", with: "").uppercased().split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let a = CellAddress(parts[0]), let b = CellAddress(parts[parts.count - 1]) else {
            throw Failure("\"\(text)\" isn't a range. Write one like A1:F40, or a single cell like B7.")
        }
        return CellRange(a, b)
    }

    static func cellAddress(_ text: String) throws -> CellAddress {
        guard let a = CellAddress(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "").uppercased()) else {
            throw Failure("\"\(text)\" isn't a cell address. Write one like B7.")
        }
        return a
    }

    /// A cell's text on one line of a tab-separated grid.
    static func flat(_ text: String) -> String {
        guard text.contains(where: { $0 == "\t" || $0 == "\n" || $0 == "\r" }) else { return text }
        return text.replacingOccurrences(of: "\t", with: "\\t").replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\n")
    }

    static func usedRange(_ book: Workbook, _ sheet: Int) -> CellRange? {
        let size = book.usedSize(sheet: sheet)
        guard size.rows > 0, size.cols > 0 else { return nil }
        return CellRange(CellAddress(row: 0, col: 0), CellAddress(row: size.rows - 1, col: size.cols - 1))
    }

    // MARK: Tools

    static func describe(_ file: OpenFile) -> String {
        let kind = file.convertedFrom.map { $0.replacingOccurrences(of: "an ", with: "") + ", read-only" }
            ?? (file.book.format == .xlsx ? "Excel workbook" : file.isTabSeparated ? "tab-separated text" : "delimited text")
        var lines = ["\(file.name): \(kind), \(file.book.sheets.count) sheet\(file.book.sheets.count == 1 ? "" : "s")"]
        for (i, sheet) in file.book.sheets.enumerated() {
            guard let used = usedRange(file.book, i) else {
                lines.append("\(i + 1). \(sheet.name): empty")
                continue
            }
            lines.append("\(i + 1). \(sheet.name): \(used.rowCount) row\(used.rowCount == 1 ? "" : "s") × \(used.colCount) column\(used.colCount == 1 ? "" : "s") (\(used.description))")
            let shown = min(used.colCount, 20)
            let first = (0..<shown).map { flat(file.book.display(sheet: i, CellAddress(row: 0, col: $0)).text) }
            lines.append("   row 1: " + first.joined(separator: "\t") + (used.colCount > shown ? "\t…" : ""))
        }
        return lines.joined(separator: "\n")
    }

    static func readRange(_ file: OpenFile, _ arguments: JSON) throws -> String {
        var sheet = try sheetIndex(arguments["sheet"], in: file.book)
        let name = { file.book.sheets[sheet].name }
        var asked: CellRange
        if let text = arguments["range"]?.string, !text.isEmpty {
            asked = try parseRange(text, sheet: &sheet, book: file.book)
        } else if let used = usedRange(file.book, sheet) {
            asked = used
        } else {
            return "\(name()) is empty."
        }
        // Past the data there's nothing to send, so the range stops where the sheet does.
        let used = usedRange(file.book, sheet)
        if let used, asked.end.row > used.end.row || asked.end.col > used.end.col {
            let end = CellAddress(row: min(asked.end.row, max(used.end.row, asked.start.row)),
                                  col: min(asked.end.col, max(used.end.col, asked.start.col)))
            asked = CellRange(asked.start, end)
        }
        let shown = CellRange(asked.start, CellAddress(row: min(asked.end.row, asked.start.row + maxRows - 1),
                                                       col: min(asked.end.col, asked.start.col + maxColumns - 1)))
        var lines = ["\(name())!\(shown.description)"]
        lines.append("\t" + shown.cols.map { CellAddress.columnName($0) }.joined(separator: "\t"))
        var formulas: [String] = []
        for row in shown.rows {
            var cells = [String(row + 1)]
            for col in shown.cols {
                let a = CellAddress(row: row, col: col)
                cells.append(flat(file.book.display(sheet: sheet, a).text))
                if file.book.isFormula(sheet: sheet, a) { formulas.append("\(a)\t\(flat(file.book.shownInput(sheet: sheet, a)))") }
            }
            lines.append(cells.joined(separator: "\t"))
        }
        if !formulas.isEmpty {
            lines.append("")
            lines.append("Formulas:")
            lines += formulas.prefix(maxRows)
            if formulas.count > maxRows { lines.append("… and \(formulas.count - maxRows) more") }
        }
        if shown != asked {
            lines.append("")
            lines.append("That's part of \(asked.description). Ask for the next range to read more.")
        }
        return lines.joined(separator: "\n")
    }

    static func find(_ file: OpenFile, _ arguments: JSON) throws -> String {
        guard let query = arguments["query"]?.string, !query.isEmpty else { throw Failure("Give the text to look for in `query`.") }
        let sheets: [Int]
        switch arguments["sheet"] {
        case .none, .some(.null): sheets = Array(file.book.sheets.indices)
        case let s: sheets = [try sheetIndex(s, in: file.book)]
        }
        var lines: [String] = []
        var total = 0
        for s in sheets {
            for a in file.book.allMatches(sheet: s, query) {
                total += 1
                if lines.count < maxMatches {
                    lines.append("\(file.book.sheets[s].name)!\(a)\t\(flat(file.book.display(sheet: s, a).text))")
                }
            }
        }
        if total == 0 { return "No cell in \(file.name) contains \"\(query)\"." }
        var head = "\(total) match\(total == 1 ? "" : "es") for \"\(query)\" in \(file.name)"
        if total > maxMatches { head += ", the first \(maxMatches) shown" }
        return ([head] + lines).joined(separator: "\n")
    }

    static func wholeNumber(_ value: JSON?) -> Int? {
        guard let n = value?.number, let i = Int(exactly: n) else { return nil }
        return i
    }

    static func columnIndex(_ value: JSON?) throws -> Int? {
        guard let text = value?.string else { return nil }
        let letters = text.trimmingCharacters(in: .whitespaces).uppercased()
        guard !letters.isEmpty, letters.allSatisfy({ $0.isLetter }), let index = CellAddress.columnIndex(letters[...]), index < maxSheetColumns else {
            throw Failure("\"\(text)\" isn't a column. Give its letter, such as C.")
        }
        return index
    }

    /// The first line of a change's answer, and the save that goes with it.
    static func finish(_ file: OpenFile, dryRun: Bool) throws -> String {
        // Open in the app: the change is on screen, and saving is the person's to do.
        if file.url == nil { return "Changed \(file.name), which is open in Lean Sheets. It isn't saved to disk until the person saves." }
        if dryRun {
            if let kind = file.convertedFrom { return "Dry run: \(file.name) is \(kind) and can't be saved; this is what the change would give." }
            return "Dry run: \(file.name) was not saved."
        }
        try save(file)
        return "Saved \(file.name)."
    }

    static func size(_ book: Workbook, _ sheet: Int) -> String {
        guard let used = usedRange(book, sheet) else { return "\(book.sheets[sheet].name) is now empty." }
        return "\(book.sheets[sheet].name) now holds \(used.rowCount) row\(used.rowCount == 1 ? "" : "s") × \(used.colCount) column\(used.colCount == 1 ? "" : "s") (\(used.description))."
    }

    static func insertOrDelete(_ file: OpenFile, _ arguments: JSON, deleting: Bool) throws -> (text: String, change: Change?) {
        let book = file.book
        let sheet = try sheetIndex(arguments["sheet"], in: book)
        let row = wholeNumber(arguments["row"])
        let column = try columnIndex(arguments["column"])
        guard (row == nil) != (column == nil) else {
            throw Failure("Give `row` (a row number) to work on rows, or `column` (a column letter) to work on columns, and not both.")
        }
        let count = wholeNumber(arguments["count"]) ?? 1
        guard (1...maxGapRows).contains(count) else { throw Failure("`count` is how many, from 1 to \(maxGapRows).") }
        let used = book.usedSize(sheet: sheet)
        let name = book.sheets[sheet].name
        let what: String
        let stopped: CellRange?
        if let row {
            guard (1...maxSheetRows).contains(row) else { throw Failure("Rows are numbered from 1.") }
            if deleting, row > used.rows { throw Failure("Nothing was changed. \(name) has \(used.rows) row\(used.rows == 1 ? "" : "s"), so there is no row \(row) to delete.") }
            stopped = deleting ? book.deleteRows(sheet: sheet, at: row - 1, count: count) : book.insertRows(sheet: sheet, at: row - 1, count: count)
            let last = row + count - 1
            what = deleting
                ? (count == 1 ? "Deleted row \(row)" : "Deleted rows \(row) to \(last)")
                : "Inserted \(count) row\(count == 1 ? "" : "s") above row \(row)"
        } else {
            let col = column!
            let letter = CellAddress.columnName(col)
            if deleting, col >= used.cols { throw Failure("Nothing was changed. \(name) has nothing in column \(letter) to delete.") }
            stopped = deleting ? book.deleteColumns(sheet: sheet, at: col, count: count) : book.insertColumns(sheet: sheet, at: col, count: count)
            what = deleting
                ? (count == 1 ? "Deleted column \(letter)" : "Deleted columns \(letter) to \(CellAddress.columnName(col + count - 1))")
                : "Inserted \(count) column\(count == 1 ? "" : "s") to the left of column \(letter)"
        }
        if let stopped {
            throw Failure("Nothing was changed. \(stopped.description) is filled by one array formula, which can't be split: insert or delete outside it, or take all of it.")
        }
        let head = try finish(file, dryRun: arguments["dry_run"]?.bool ?? false)
        return ("\(head)\n\(what) on \(name). Formulas were updated to follow.\n\(size(book, sheet))", Change(sheet: sheet, cells: nil))
    }

    static func sort(_ file: OpenFile, _ arguments: JSON) throws -> (text: String, change: Change?) {
        let book = file.book
        let sheet = try sheetIndex(arguments["sheet"], in: book)
        guard let column = try columnIndex(arguments["column"]) else { throw Failure("Give the column to sort by in `column`, such as B.") }
        let name = book.sheets[sheet].name
        let used = book.usedSize(sheet: sheet)
        let header = arguments["header"]?.bool ?? book.hasHeaderRow(sheet: sheet)
        var first = header ? 1 : 0
        var end = used.rows  // one past the last row sorted
        if let text = arguments["rows"]?.string {
            let parts = text.split(separator: ":").map { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 2, let a = parts[0], let b = parts[1], a >= 1, b >= a else {
                throw Failure("\"\(text)\" isn't a run of rows. Write the first and last, such as 2:16.")
            }
            first = a - 1
            end = min(b, used.rows)
        } else {
            // The data at the top: down to the first row with nothing in it.
            let empty = (first..<used.rows).first { row in (0..<used.cols).allSatisfy { book.display(sheet: sheet, CellAddress(row: row, col: $0)).text.isEmpty } }
            end = empty ?? used.rows
        }
        guard end - first >= 2 else { throw Failure("Nothing was changed. There are fewer than two rows of \(name) to sort.") }
        let descending = arguments["descending"]?.bool ?? false
        if let stopped = book.sortRows(sheet: sheet, rows: first..<end, by: column, ascending: !descending) {
            throw Failure("Nothing was changed. \(stopped.description) is filled by one array formula, and sorting would pull its rows apart.")
        }
        let head = try finish(file, dryRun: arguments["dry_run"]?.bool ?? false)
        let top = (0..<min(3, end - first)).map { flat(book.display(sheet: sheet, CellAddress(row: first + $0, col: column)).text) }
        let text = "\(head)\nSorted rows \(first + 1) to \(end) of \(name) by column \(CellAddress.columnName(column)), \(descending ? "largest first" : "smallest first")\(header && first == 1 ? "; row 1 stayed on top as the title row" : "").\nColumn \(CellAddress.columnName(column)) now starts: \(top.joined(separator: ", "))."
        return (text, Change(sheet: sheet, cells: nil))
    }

    /// What a JSON value types into a cell.
    static func typed(_ value: JSON) throws -> String {
        switch value {
        case .null: return ""
        case .string(let s): return s
        case .bool(let b): return b ? "TRUE" : "FALSE"
        case .number(let n):
            if let i = Int64(exactly: n) { return String(i) }
            return String(n)
        default: throw Failure("A cell takes text, a number, true or false, or null to clear it.")
        }
    }

    static func writeCells(_ file: OpenFile, _ arguments: JSON) throws -> (text: String, change: Change?) {
        var sheet = try sheetIndex(arguments["sheet"], in: file.book)
        var changes: [CellAddress: String] = [:]
        if let cells = arguments["cells"]?.object {
            // A key may name its sheet ("Orders!D2"), but one call writes one sheet: the one `sheet` gives,
            // or else the one the keys agree on.
            var named: Int? = arguments["sheet"] == nil ? nil : sheet
            for (key, value) in cells {
                var s = named ?? sheet
                let range = try parseRange(key, sheet: &s, book: file.book)
                guard range.isSingle else { throw Failure("Each key of `cells` is one cell, like D2. \"\(key)\" is a range; use `rows` with `start` for a block.") }
                if key.contains("!") {
                    guard named == nil || named == s else {
                        throw Failure("Nothing was changed. One call writes one sheet, and these cells name more than one. Write each sheet in a call of its own.")
                    }
                    named = s
                }
                changes[range.start] = try typed(value)
            }
            sheet = named ?? sheet
        }
        if let rows = arguments["rows"]?.array {
            guard let start = arguments["start"]?.string else { throw Failure("`rows` needs `start`, the top-left cell to write from.") }
            let origin = try cellAddress(start)
            for (r, row) in rows.enumerated() {
                guard let values = row.array else { throw Failure("`rows` is an array of rows, each an array of values.") }
                for (c, value) in values.enumerated() {
                    changes[CellAddress(row: origin.row + r, col: origin.col + c)] = try typed(value)
                }
            }
        }
        guard !changes.isEmpty else { throw Failure("Nothing to write. Give cells in `cells`, or rows in `rows` with `start`.") }
        // Excel's own edge. Past it the file couldn't be opened there, and a far cell would make the sheet huge.
        if let far = changes.keys.first(where: { $0.row >= maxSheetRows || $0.col >= maxSheetColumns }) {
            throw Failure("Nothing was changed. \(far) is past the last cell a sheet can hold (XFD1048576).")
        }
        let book = file.book
        if case .csv = book.format, sheet != 0 { throw Failure("A text file has one sheet.") }
        // A cell far below or beside the data is more likely a wrong address than a wish, and it would stretch
        // the sheet (and every whole-column formula) out to reach it.
        let size = book.usedSize(sheet: sheet)
        if let far = changes.keys.sorted().first(where: { $0.row >= size.rows + maxGapRows || $0.col >= size.cols + maxGapColumns }) {
            let last = size.rows > 0 && size.cols > 0 ? "its data ends at \(CellAddress(row: size.rows - 1, col: size.cols - 1))" : "it's empty"
            throw Failure("Nothing was changed. \(far) is far past the data on \(book.sheets[sheet].name) (\(last)). Write within \(maxGapRows) rows and \(maxGapColumns) columns of it.")
        }

        // What every formula shows now, to tell afterwards which ones the write moved.
        var watched: [(sheet: Int, cell: CellAddress, before: String)] = []
        watching: for s in book.sheets.indices {
            guard let used = usedRange(book, s) else { continue }
            for row in used.rows {
                for col in used.cols {
                    let a = CellAddress(row: row, col: col)
                    guard book.isFormula(sheet: s, a), !(s == sheet && changes[a] != nil) else { continue }
                    if watched.count == maxWatchedFormulas { watched = []; break watching }
                    watched.append((s, a, book.display(sheet: s, a).text))
                }
            }
        }
        let before = changes.keys.sorted().map { ($0, book.display(sheet: sheet, $0).text) }
        // And what the cells that formulas fill show: a result that grows or shrinks moves those.
        func filled() -> [Int: [CellAddress: String]] {
            var all: [Int: [CellAddress: String]] = [:]
            for s in book.sheets.indices {
                for a in book.spilledCells(sheet: s).prefix(maxWatchedFormulas) { all[s, default: [:]][a] = book.display(sheet: s, a).text }
            }
            return all
        }
        let filledBefore = filled()

        if let stopped = book.setInputs(sheet: sheet, changes) {
            throw Failure("Nothing was changed. \(stopped.description) is filled by one array formula, which is changed whole or not at all: write to all of its cells, or to its first cell only.")
        }
        let name = book.sheets[sheet].name
        var lines = [try finish(file, dryRun: arguments["dry_run"]?.bool ?? false)]
        let changed = before.compactMap { a, old -> String? in
            let new = book.display(sheet: sheet, a).text
            let input = book.input(sheet: sheet, a)
            guard old != new || input.hasPrefix("=") else { return nil }
            let formula = input.hasPrefix("=") ? "  (\(flat(input)))" : ""
            return "\(name)!\(a)\t\(flat(old.isEmpty ? "(empty)" : old)) → \(flat(new.isEmpty ? "(empty)" : new))\(formula)"
        }
        lines.append("Changed \(changes.count) cell\(changes.count == 1 ? "" : "s")\(changed.isEmpty ? "; they show what they did before." : ":")")
        lines += changed.prefix(maxListed)
        if changed.count > maxListed { lines.append("… and \(changed.count - maxListed) more") }
        // The cells on the written sheet that now show something else, for the app to light up with the written ones.
        var lit = Set(changes.keys)
        var moved = watched.compactMap { w -> String? in
            let new = book.display(sheet: w.sheet, w.cell).text
            if new == w.before { return nil }
            if w.sheet == sheet { lit.insert(w.cell) }
            return "\(book.sheets[w.sheet].name)!\(w.cell)\t\(flat(w.before)) → \(flat(new))"
        }
        let filledAfter = filled()
        for s in book.sheets.indices {
            let cells = Set(filledBefore[s, default: [:]].keys).union(filledAfter[s, default: [:]].keys)
            for a in cells.sorted() where !(s == sheet && changes[a] != nil) {
                let old = filledBefore[s]?[a] ?? "", new = filledAfter[s]?[a] ?? ""
                if old != new, s == sheet { lit.insert(a) }
                if old != new { moved.append("\(book.sheets[s].name)!\(a)\t\(flat(old.isEmpty ? "(empty)" : old)) → \(flat(new.isEmpty ? "(empty)" : new))") }
            }
        }
        if !moved.isEmpty {
            lines.append("Recalculated \(moved.count) cell\(moved.count == 1 ? "" : "s"):")
            lines += moved.prefix(maxListed)
            if moved.count > maxListed { lines.append("… and \(moved.count - maxListed) more") }
        }
        return (lines.joined(separator: "\n"), Change(sheet: sheet, cells: lit.sorted()))
    }
}
