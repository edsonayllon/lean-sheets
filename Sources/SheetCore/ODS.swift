import Foundation

/// Reads an OpenDocument spreadsheet (.ods, what LibreOffice saves) into a workbook. It's a conversion, one
/// way: the values and formulas come across and the workbook is saved as .xlsx from then on. Formatting,
/// charts and anything else in the file stay behind in the original, which is never written to.
public enum ODS {
    public enum Failure: Error, CustomStringConvertible {
        case notASpreadsheet

        public var description: String { "The file isn't an OpenDocument spreadsheet Lean Sheets can read." }
    }

    /// A cell repeated more often than this is filled once: a file can say "this cell, a million times" to
    /// colour a whole column, and that isn't a million cells of data.
    static let maxRepeat = 1_000

    public static func read(_ data: Data) throws -> Workbook {
        guard let content = try? Zip.read(data).first(where: { $0.name == "content.xml" }) else { throw Failure.notASpreadsheet }
        var scanner = XMLScanner([UInt8](content.data))
        var names: [String] = []
        var cells: [[CellAddress: String]] = []
        var row = 0

        while let tag = scanner.nextTag() {
            switch tag.localName {
            case "table" where !tag.isEnd:
                names.append(tag.attr("name") ?? "Sheet\(names.count + 1)")
                cells.append([:])
                row = 0
            case "table-row" where !tag.isEnd && !cells.isEmpty:
                let times = max(1, Int(tag.attr("number-rows-repeated") ?? "") ?? 1)
                var inputs: [Int: String] = [:]
                if !tag.selfClosing { inputs = rowInputs(&scanner) }
                // Rows that hold something are written out as often as they repeat; empty ones just move on.
                if !inputs.isEmpty {
                    for r in 0..<(times <= maxRepeat ? times : 1) {
                        for (col, input) in inputs { cells[cells.count - 1][CellAddress(row: row + r, col: col)] = input }
                    }
                }
                row += times
            default: break
            }
        }
        guard !names.isEmpty else { throw Failure.notASpreadsheet }

        let sheets = ODS.sheets(named: names)
        let book = Workbook(sheets: sheets, format: .xlsx)
        for (i, inputs) in cells.enumerated() where !inputs.isEmpty { book.setInputs(sheet: i, inputs) }
        return book
    }

    /// The cells of one row, by column, as what would be typed to get them. Leaves the scanner after the row.
    static func rowInputs(_ scanner: inout XMLScanner) -> [Int: String] {
        var inputs: [Int: String] = [:]
        var col = 0
        while let tag = scanner.nextTag() {
            if tag.isEnd && tag.localName == "table-row" { break }
            guard !tag.isEnd, tag.localName == "table-cell" || tag.localName == "covered-table-cell" else { continue }
            let times = max(1, Int(tag.attr("number-columns-repeated") ?? "") ?? 1)
            let text = tag.selfClosing ? "" : cellText(&scanner, closing: String(tag.localName))
            let input = cellInput(tag, text: text)
            if !input.isEmpty {
                for c in 0..<(times <= maxRepeat ? times : 1) { inputs[col + c] = input }
            }
            col += times
        }
        return inputs
    }

    /// The text a cell shows: its paragraphs, one per line. Leaves the scanner after the cell.
    static func cellText(_ scanner: inout XMLScanner, closing: String) -> String {
        var paragraphs: [String] = []
        var current: String?
        var depth = 0  // cells inside this one (a table in a cell), whose text isn't this cell's
        var skipping = 0  // inside a note or comment
        while let event = scanner.next() {
            switch event {
            case .text(let range):
                if current != nil, skipping == 0 { current! += XMLScanner.decode(scanner.bytes[range]) }
            case .cdata(let range):
                if current != nil, skipping == 0 { current! += String(decoding: scanner.bytes[range], as: UTF8.self) }
            case .tag(let tag):
                let name = tag.localName
                if name == closing {
                    if tag.isEnd {
                        if depth == 0 { return paragraphs.joined(separator: "\n") }
                        depth -= 1
                    } else if !tag.selfClosing {
                        depth += 1
                    }
                } else if name == "annotation" {
                    if !tag.selfClosing { skipping += tag.isEnd ? -1 : 1 }
                } else if skipping > 0 || depth > 0 {
                    continue
                } else if name == "p" || name == "h" {
                    if tag.isEnd || tag.selfClosing {
                        paragraphs.append(current ?? "")
                        current = nil
                    } else {
                        current = ""
                    }
                } else if !tag.isEnd, current != nil {
                    // Runs of spaces, tabs and line breaks are elements, since XML would fold them away.
                    if name == "s" { current! += String(repeating: " ", count: max(1, Int(tag.attr("c") ?? "") ?? 1)) }
                    if name == "tab" { current! += "\t" }
                    if name == "line-break" { current! += "\n" }
                }
            }
        }
        return paragraphs.joined(separator: "\n")
    }

    /// What to type in a cell to get what the file has there.
    static func cellInput(_ cell: XMLScanner.Tag, text: String) -> String {
        if let formula = cell.attr("formula"), let excel = excelFormula(formula) { return excel }
        switch cell.attr("value-type") {
        case "float", "currency":
            if let v = cell.attr("value"), let n = Double(v) { return number(n) }
        case "percentage":
            if let v = cell.attr("value"), let n = Double(v) { return number(n * 100) + "%" }
        case "boolean":
            if let v = cell.attr("boolean-value") { return v == "true" ? "TRUE" : "FALSE" }
        case "date":
            // "2026-11-27" or "2026-11-27T10:30:00". The day comes across; a time of day with it doesn't.
            if let v = cell.attr("date-value"), v.count >= 10 { return String(v.prefix(10)) }
        default: break
        }
        return textInput(text)
    }

    /// Text as it's typed to stay text. What typing would turn into something else ("007", "12%", "=x") is
    /// marked with a leading apostrophe, as a person does.
    static func textInput(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        if case .text(let same) = CellInput.parse(text, rich: true), same == text { return text }
        return "'" + text
    }

    /// Names for the sheets that an .xlsx can hold, each different from the others.
    static func sheets(named names: [String]) -> [Sheet] {
        var used = Set<String>()
        return names.map { name -> Sheet in
            var clean = String(name.map { "[]:*?/\\".contains($0) ? "_" : $0 }.prefix(31))
            if clean.isEmpty { clean = "Sheet" }
            var unique = clean, n = 2
            while used.contains(unique.lowercased()) { unique = "\(clean.prefix(28)) \(n)"; n += 1 }
            used.insert(unique.lowercased())
            return Sheet(name: unique)
        }
    }

    static func number(_ n: Double) -> String {
        if let whole = Int64(exactly: n) { return String(whole) }
        return String(n)
    }

    /// An OpenFormula formula as Excel writes it: "of:=SUM([.A1:.A3];[$Sheet2.B2])" is "=SUM(A1:A3,Sheet2!B2)".
    /// Nil for something that isn't a formula in that notation.
    static func excelFormula(_ formula: String) -> String? {
        guard let equals = formula.firstIndex(of: "="), formula[..<equals].allSatisfy({ $0.isLetter || $0 == ":" }) else { return nil }
        var out = "="
        var chars = formula[formula.index(after: equals)...].makeIterator()
        while let c = chars.next() {
            switch c {
            case "\"":
                // A string is copied as it is, up to its closing quote ("" inside one is a quote).
                out.append(c)
                while let s = chars.next() {
                    out.append(s)
                    if s == "\"" { break }
                }
            case "[":
                var reference = ""
                while let r = chars.next(), r != "]" { reference.append(r) }
                out += excelReference(reference)
            case ";":
                out.append(",")
            default:
                out.append(c)
            }
        }
        return out
    }

    /// ".A1:.B2" is "A1:B2", "$Sheet2.A1" is "Sheet2!A1" and "$'My Sheet'.A1:.B2" is "'My Sheet'!A1:B2".
    static func excelReference(_ reference: String) -> String {
        var sheet: String?
        var parts: [String] = []
        for part in splitOutsideQuotes(reference, at: ":") {
            let pieces = splitOutsideQuotes(part, at: ".")
            guard let cell = pieces.last else { continue }
            if pieces.count > 1, sheet == nil {
                var name = pieces.dropLast().joined(separator: ".")
                if name.hasPrefix("$") { name.removeFirst() }
                if name.hasPrefix("'"), name.hasSuffix("'"), name.count >= 2 {
                    name = String(name.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
                }
                if !name.isEmpty { sheet = name }
            }
            parts.append(cell)
        }
        let cells = parts.joined(separator: ":")
        guard let sheet else { return cells }
        let plain = sheet.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } && !(sheet.first?.isNumber ?? true)
        return (plain ? sheet : "'" + sheet.replacingOccurrences(of: "'", with: "''") + "'") + "!" + cells
    }

    static func splitOutsideQuotes(_ text: String, at separator: Character) -> [String] {
        var parts = [""]
        var quoted = false
        for c in text {
            if c == "'" { quoted.toggle() }
            if c == separator, !quoted { parts.append("") } else { parts[parts.count - 1].append(c) }
        }
        return parts
    }
}
