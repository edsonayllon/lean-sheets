import Foundation
import SheetCore

/// What an AI agent can do to a spreadsheet file: look at it, read a range, find text and write cells. Each call
/// opens the file, does one thing and (for a write) saves it, through the same engine as the app, so a write
/// changes only the cells it names and the rest of the file comes back as it was.
///
/// The tools are described once here and used by every way in: the MCP server today, an assistant inside the
/// app later.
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

    public static let tools: [Tool] = [
        Tool(
            name: "describe_workbook",
            title: "Describe a spreadsheet file",
            description: "Lists the sheets of a .csv, .tsv or .xlsx file with each one's size and first row. "
                + "Call this first to learn the sheet names and where the data is.",
            inputSchema: [
                "type": "object",
                "properties": ["path": pathProperty],
                "required": ["path"],
                "additionalProperties": false,
            ],
            readOnly: true),
        Tool(
            name: "read_range",
            title: "Read cells",
            description: "Returns the cells of a range as a tab-separated grid with column letters and row numbers, "
                + "showing each cell as the spreadsheet shows it ($1,200.00, 15%, 2026-11-27), followed by the "
                + "formulas in the range. Without a range it reads the sheet from A1. At most \(maxRows) rows and "
                + "\(maxColumns) columns come back per call; the reply says when there is more.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "path": pathProperty,
                    "sheet": sheetProperty,
                    "range": ["type": "string", "description": "A range such as A1:F40, or one cell such as B7."],
                ],
                "required": ["path"],
                "additionalProperties": false,
            ],
            readOnly: true),
        Tool(
            name: "find",
            title: "Find text",
            description: "Finds the cells whose shown text contains the query, ignoring case, in one sheet or "
                + "in every sheet. Returns each cell's address and text, up to \(maxMatches) matches.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "path": pathProperty,
                    "query": ["type": "string", "description": "The text to look for."],
                    "sheet": [
                        "type": "string",
                        "description": "Sheet name, or its number counting from 1. Leave out to search every sheet.",
                    ],
                ],
                "required": ["path", "query"],
                "additionalProperties": false,
            ],
            readOnly: true),
        Tool(
            name: "write_cells",
            title: "Write cells",
            description: "Sets cells as if typed in and saves the file in its own format. A value starting with = "
                + "is a formula; an empty string clears the cell. Only the named cells change: the rest of the "
                + "file, formatting included, is kept as it was. The reply lists what changed and what the "
                + "formulas that depend on it now show. Give single cells in `cells`, or a block of rows in `rows` "
                + "starting at `start`. Set `dry_run` to see the result without saving.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "path": pathProperty,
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
                    "dry_run": ["type": "boolean", "description": "Work out the result but don't save the file."],
                ],
                "required": ["path"],
                "additionalProperties": false,
            ],
            readOnly: false),
    ]

    /// Runs a tool and returns what to tell the agent. A `Failure` is something the agent can act on (a path
    /// that isn't there, a range that isn't one); it's told in words, with what to do instead.
    public static func call(_ name: String, _ arguments: JSON) throws -> String {
        switch name {
        case "describe_workbook": return try describe(arguments)
        case "read_range": return try readRange(arguments)
        case "find": return try find(arguments)
        case "write_cells": return try writeCells(arguments)
        default: throw Failure("There is no tool named \(name).")
        }
    }

    // MARK: Files

    struct OpenFile {
        var url: URL
        var book: Workbook
        var isTabSeparated: Bool
        var name: String { url.lastPathComponent }
    }

    static func open(_ arguments: JSON) throws -> OpenFile {
        guard let path = arguments["path"]?.string, !path.isEmpty else { throw Failure("Give the file's path in `path`.") }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let ext = url.pathExtension.lowercased()
        guard ["csv", "tsv", "tab", "txt", "xlsx"].contains(ext) else {
            throw Failure("\(url.lastPathComponent) isn't a .csv, .tsv or .xlsx file. Older .xls, .numbers and .ods files need exporting to .xlsx or CSV first.")
        }
        guard let data = try? Data(contentsOf: url) else {
            throw Failure("There's no readable file at \(url.path). Check the path; it must be absolute.")
        }
        let tabs = ext == "tsv" || ext == "tab"
        if ext == "xlsx" {
            guard let book = try? Workbook.open(xlsx: data) else {
                throw Failure("\(url.lastPathComponent) couldn't be read as an Excel workbook. It may be damaged or protected with a password.")
            }
            return OpenFile(url: url, book: book, isTabSeparated: false)
        }
        let name = url.deletingPathExtension().lastPathComponent
        return OpenFile(url: url, book: Workbook.open(csv: data, name: name, delimiter: tabs ? 9 : nil), isTabSeparated: tabs)
    }

    static func save(_ file: OpenFile) throws {
        let data: Data
        switch file.book.format {
        case .xlsx:
            guard let d = try? file.book.xlsxData() else { throw Failure("\(file.name) couldn't be written. Nothing was saved.") }
            data = d
        case .csv: data = file.book.csvData(sheet: 0)
        }
        do { try data.write(to: file.url, options: .atomic) } catch {
            throw Failure("\(file.name) couldn't be saved (\(error.localizedDescription)). The file is unchanged.")
        }
    }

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

    static func describe(_ arguments: JSON) throws -> String {
        let file = try open(arguments)
        var lines = ["\(file.name): \(file.book.format == .xlsx ? "Excel workbook" : file.isTabSeparated ? "tab-separated text" : "delimited text"), \(file.book.sheets.count) sheet\(file.book.sheets.count == 1 ? "" : "s")"]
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

    static func readRange(_ arguments: JSON) throws -> String {
        let file = try open(arguments)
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

    static func find(_ arguments: JSON) throws -> String {
        let file = try open(arguments)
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

    static func writeCells(_ arguments: JSON) throws -> String {
        let file = try open(arguments)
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

        if let stopped = book.setInputs(sheet: sheet, changes) {
            throw Failure("Nothing was changed. \(stopped.description) is filled by one array formula, which is changed whole or not at all: write to all of its cells, or to its first cell only.")
        }
        let dryRun = arguments["dry_run"]?.bool ?? false
        if !dryRun { try save(file) }

        let name = book.sheets[sheet].name
        var lines = [dryRun ? "Dry run: \(file.name) was not saved." : "Saved \(file.name)."]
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
        let moved = watched.compactMap { w -> String? in
            let new = book.display(sheet: w.sheet, w.cell).text
            return new == w.before ? nil : "\(book.sheets[w.sheet].name)!\(w.cell)\t\(flat(w.before)) → \(flat(new))"
        }
        if !moved.isEmpty {
            lines.append("Recalculated \(moved.count) formula\(moved.count == 1 ? "" : "s"):")
            lines += moved.prefix(maxListed)
            if moved.count > maxListed { lines.append("… and \(moved.count - maxListed) more") }
        }
        return lines.joined(separator: "\n")
    }
}
