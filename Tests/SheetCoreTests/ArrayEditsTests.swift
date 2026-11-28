import XCTest
@testable import SheetCore

/// Edits to the cells of an array formula's range, for every way a range comes to be where it is: read from the
/// file (worked out here, or kept with the file's results), pasted as a copy, or moved by cut and paste.
final class ArrayEditsTests: XCTestCase {
    func a(_ s: String) -> CellAddress { CellAddress(s)! }
    func r(_ s: String) -> CellRange {
        let p = s.split(separator: ":")
        return CellRange(CellAddress(p[0])!, CellAddress(p[p.count - 1])!)
    }

    /// Rows 1-3: A = 2,4,6 and B = 3,5,7, then `more`.
    func book(_ more: String) throws -> Workbook {
        try Workbook.open(xlsx: XLSXTests.fixture(sheet2: """
        <row r="1"><c r="A1"><v>2</v></c><c r="B1"><v>3</v></c></row>\
        <row r="2"><c r="A2"><v>4</v></c><c r="B2"><v>5</v></c></row>\
        <row r="3"><c r="A3"><v>6</v></c><c r="B3"><v>7</v></c></row>\
        \(more)
        """))
    }

    func over(_ formula: String, _ results: [String]) -> String {
        "<row r=\"5\"><c r=\"D5\"><f t=\"array\" ref=\"D5:D7\">\(formula)</f><v>\(results[0])</v></c></row>"
            + "<row r=\"6\"><c r=\"D6\"><v>\(results[1])</v></c></row><row r=\"7\"><c r=\"D7\"><v>\(results[2])</v></c></row>"
    }

    /// D5:D7 holds an array formula that reads the same cells wherever it's copied: 6, 20 and 42.
    var products: String { over("$A$1:$A$3*$B$1:$B$3", ["6", "20", "42"]) }
    /// One Lean Sheets can't work out, so it keeps the file's 7, 8 and 9.
    var kept: String { over("NOTYET($A$1:$A$3)", ["7", "8", "9"]) }

    func sheet2(_ book: Workbook) throws -> String {
        String(decoding: try Zip.read(book.xlsxData()).first { $0.name == "xl/worksheets/sheet2.xml" }!.data, as: UTF8.self)
    }

    func cells(_ block: String) -> [CellAddress] { cells(r(block)) }
    func cells(_ block: CellRange) -> [CellAddress] { block.rows.flatMap { row in block.cols.map { CellAddress(row: row, col: $0) } } }
    func values(_ w: Workbook, _ block: String) -> [CellValue] { cells(block).map { w.value(sheet: 1, $0) } }
    func numbers(_ n: Double...) -> [CellValue] { n.map(CellValue.number) }

    /// What the app does when cells are typed in or cleared.
    func type(_ w: Workbook, _ changes: [String: String]) {
        w.setInputs(sheet: 1, Dictionary(uniqueKeysWithValues: changes.map { (a($0.key), $0.value) }))
    }

    /// Cuts `block` (clearing it, as the app does) and pastes it at `to`.
    func cutPaste(_ w: Workbook, _ block: CellRange, to: String) {
        let cut = w.copiedCells(sheet: 1, block)
        w.setInputs(sheet: 1, Dictionary(uniqueKeysWithValues: cells(block).map { ($0, "") }))
        w.moveCells(cut.cells, arrays: cut.arrays, from: block, sheet: 1, to: a(to), sheet: 1)
    }

    /// Copies `block` and pastes it at `to`, as the app does.
    func copyPaste(_ w: Workbook, _ block: CellRange, to: String) {
        let dest = a(to)
        let copied = w.copiedCells(sheet: 1, block)
        var changes: [CellAddress: String] = [:]
        for (dr, row) in copied.cells.enumerated() {
            for (dc, input) in row.enumerated() {
                let at = CellAddress(row: dest.row + dr, col: dest.col + dc)
                changes[at] = Workbook.copiedInput(input, from: CellAddress(row: block.start.row + dr, col: block.start.col + dc), to: at)
            }
        }
        var arrays: [CellAddress: Workbook.ArrayCopy] = [:]
        for copy in copied.arrays { arrays[CellAddress(row: dest.row + copy.row, col: dest.col + copy.col)] = copy }
        w.paste(sheet: 1, changes, arrays: arrays)
    }

    // MARK: Every kind of range, every kind of edit

    /// The ranges: how each is made, and where it ends up.
    var ranges: [(name: String, make: () throws -> (Workbook, CellRange))] {
        [
            ("from the file, worked out", {
                let w = try self.book(self.products)
                self.type(w, ["A2": "10"])  // D6 shows 50; the file had 20
                return (w, self.r("D5:D7"))
            }),
            ("from the file, keeping its results", { (try self.book(self.kept), self.r("D5:D7")) }),
            ("pasted", {
                let w = try self.book(self.products)
                self.type(w, ["A2": "10"])
                self.copyPaste(w, self.r("D5:D7"), to: "F5")
                return (w, self.r("F5:F7"))
            }),
            ("moved", {
                let w = try self.book(self.products)
                self.type(w, ["A2": "10"])
                self.cutPaste(w, self.r("D5:D7"), to: "F5")
                self.type(w, ["A2": "4"])  // F6 was cut showing 50 and shows 20 again
                return (w, self.r("F5:F7"))
            }),
            ("moved, keeping its results", {
                let w = try self.book(self.kept)
                self.cutPaste(w, self.r("D5:D7"), to: "F5")
                return (w, self.r("F5:F7"))
            }),
        ]
    }

    /// After an edit: `expected` cells have those values, every watched cell reads the same after a save and
    /// reopen, and what the formula bar shows for a cell is the value it shows.
    func check(_ w: Workbook, _ expected: [(CellAddress, CellValue)], _ what: String) throws {
        let again = try Workbook.open(xlsx: w.xlsxData())
        for (cell, value) in expected {
            XCTAssertEqual(w.value(sheet: 1, cell), value, "\(what): \(cell)")
            XCTAssertEqual(again.value(sheet: 1, cell), value, "\(what): \(cell) after reopening")
            let shown = w.shownInput(sheet: 1, cell)
            if shown.hasPrefix("=") { continue }
            switch value {
            case .number(let n): XCTAssertEqual(Double(shown), n, "\(what): \(cell) in the formula bar")
            case .text(let t): XCTAssertEqual(shown, t, "\(what): \(cell) in the formula bar")
            default: XCTAssertEqual(shown, "", "\(what): \(cell) in the formula bar")
            }
        }
    }

    func testEveryEditLeavesEveryKindOfRangeShowingWhatItSaves() throws {
        for (name, make) in ranges {
            // Each edit starts from a fresh workbook. `first`, `second` and `third` are the range's cells.
            func run(_ edit: String, _ body: (Workbook, CellRange, [CellAddress], [CellValue]) throws -> [(CellAddress, CellValue)]) throws {
                let (w, range) = try make()
                let at = cells(range)
                let before = at.map { w.value(sheet: 1, $0) }
                XCTAssertFalse(before.contains(.empty), "\(name): \(before)")
                try check(w, Array(zip(at, before)), "\(name), untouched")
                try check(w, try body(w, range, at, before), "\(name), \(edit)")
            }
            func down(_ cell: CellAddress, _ n: Int = 1) -> CellAddress { CellAddress(row: cell.row + n, col: cell.col) }

            try run("its formula deleted") { w, _, at, before in
                w.setInputs(sheet: 1, [at[0]: ""])
                return [(at[0], .empty), (at[1], before[1]), (at[2], before[2])]
            }
            try run("a later cell typed over") { w, _, at, before in
                w.setInputs(sheet: 1, [at[1]: "777"])
                return [(at[0], before[0]), (at[1], .number(777)), (at[2], before[2])]
            }
            try run("the number it holds typed into a later cell") { w, _, at, before in
                let held = w.input(sheet: 1, at[1])
                w.setInputs(sheet: 1, [at[1]: held])
                return [(at[0], before[0]), (at[1], .number(Double(held)!)), (at[2], before[2])]
            }
            try run("a later cell typed over twice") { w, _, at, before in
                let held = w.input(sheet: 1, at[1])
                w.setInputs(sheet: 1, [at[1]: "9"])
                w.setInputs(sheet: 1, [at[1]: held])
                return [(at[0], before[0]), (at[1], .number(Double(held)!)), (at[2], before[2])]
            }
            try run("a later cell pasted over") { w, _, at, before in
                w.paste(sheet: 1, [at[1]: "hello"])
                return [(at[0], before[0]), (at[1], .text("hello")), (at[2], before[2])]
            }
            try run("a row inserted through it") { w, _, at, before in
                w.insertRows(sheet: 1, at: at[1].row, count: 1)
                return [(at[0], before[0]), (at[1], .empty), (down(at[1]), before[1]), (down(at[2]), before[2])]
            }
            try run("the row of a later cell deleted") { w, _, at, before in
                w.deleteRows(sheet: 1, at: at[1].row, count: 1)
                return [(at[0], before[0]), (at[1], before[2])]
            }
            try run("sorted") { w, range, at, before in
                w.sortRows(sheet: 1, rows: range.start.row..<(range.end.row + 1), by: range.start.col, ascending: false)
                let sorted = before.sorted { $0.number! > $1.number! }
                return Array(zip(at, sorted))
            }
            try run("cut whole") { w, range, at, before in
                self.cutPaste(w, range, to: "H10")
                return at.map { ($0, .empty) } + Array(zip(self.cells("H10:H12"), before))
            }
            try run("copied whole") { w, range, at, before in
                self.copyPaste(w, range, to: "H10")
                // A copy is worked out here, so one Lean Sheets can't work out says so.
                let copy: [CellValue] = name.contains("keeping") ? Array(repeating: .error("#NAME?"), count: 3) : before
                return Array(zip(at, before)) + (name.contains("keeping") ? [] : Array(zip(self.cells("H10:H12"), copy)))
            }
            try run("Replace All in a later cell") { w, _, at, before in
                XCTAssertEqual(w.replaceAll(sheet: 1, w.shownInput(sheet: 1, at[1]), with: "123"), name == "pasted" ? 2 : 1, name)
                return [(at[0], before[0]), (at[1], .number(123)), (at[2], before[2])]
            }
            try run("its formula deleted, then another typed there") { w, _, at, before in
                w.setInputs(sheet: 1, [at[0]: ""])
                w.setInputs(sheet: 1, [at[0]: "=1"])
                return [(at[0], .number(1)), (at[1], before[1]), (at[2], before[2])]
            }
        }
    }

    // MARK: Results that aren't plain numbers

    func testADateInAPastedOrMovedRangeStaysADate() throws {
        // D5:D6 are formatted as dates (style 3 of the fixture). Where they're pasted, the cells have no format
        // of their own: they're dates because that's how they're typed.
        let dates = "<row r=\"5\"><c r=\"D5\" s=\"3\"><f t=\"array\" ref=\"D5:D6\">$A$1:$A$2+45000</f><v>45002</v></c></row>"
            + "<row r=\"6\"><c r=\"D6\" s=\"3\"><v>45004</v></c></row>"
        let date = CellInput.dateInput(45005, date1904: false)
        for moved in [false, true] {
            for edit in ["sorted", "typed in", "formula deleted"] {
                let w = try book(dates)
                if moved { cutPaste(w, r("D5:D6"), to: "F5") } else { copyPaste(w, r("D5:D6"), to: "F5") }
                type(w, ["A2": "5"])
                let what = "\(moved ? "moved" : "pasted"), \(edit)"
                XCTAssertEqual(w.shownInput(sheet: 1, a("F6")), date, what)
                XCTAssertEqual(w.display(sheet: 1, a("F6")).text, date, what)
                var at = a("F6")
                switch edit {
                case "sorted": w.sortRows(sheet: 1, rows: 4..<6, by: 5, ascending: false); at = a("F5")
                case "typed in": type(w, ["F5": "1"])
                default: type(w, ["F5": ""])
                }
                XCTAssertEqual(w.input(sheet: 1, at), date, what)
                XCTAssertEqual(w.display(sheet: 1, at).text, date, what)
                XCTAssertEqual(try Workbook.open(xlsx: w.xlsxData()).display(sheet: 1, at).text, date, what)
            }
        }
    }

    func testAnErrorLeftByABrokenUpRangeIsStillAnError() throws {
        // A1:A2 over three cells: the third is past the result's edge, which is #N/A.
        let short = "<row r=\"5\"><c r=\"D5\"><f t=\"array\" ref=\"D5:D7\">$A$1:$A$2*1</f><v>2</v></c></row>"
            + "<row r=\"6\"><c r=\"D6\"><v>4</v></c></row><row r=\"7\"><c r=\"D7\" t=\"e\"><v>#N/A</v></c></row>"
        let w = try book(short)
        XCTAssertEqual(w.sheets[1].xlsx?.cells[a("D5")]?.arrayLive, true)
        copyPaste(w, r("D5:D7"), to: "F5")
        XCTAssertEqual(values(w, "F5:F7"), [.number(2), .number(4), .error("#N/A")])
        type(w, ["F6": "1", "G1": "=ISERROR(F7)"])
        XCTAssertEqual(values(w, "F5:F7"), [.number(2), .number(1), .error("#N/A")])
        XCTAssertEqual(w.value(sheet: 1, a("G1")), .bool(true))
        XCTAssertTrue(try sheet2(w).contains("<c r=\"F7\" t=\"e\"><v>#N/A</v></c>"))
        XCTAssertEqual(try Workbook.open(xlsx: w.xlsxData()).value(sheet: 1, a("F7")), .error("#N/A"))
        // Text that only looks like an error stays text: it's typed with an apostrophe.
        let text = try Workbook.open(xlsx: XLSXTests.fixture(sheet2: "<row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>#N/A</t></is></c></row>"))
        XCTAssertEqual(text.value(sheet: 1, a("A1")), .text("#N/A"))
        XCTAssertEqual(text.input(sheet: 1, a("A1")), "'#N/A")
        text.setFonts(sheet: 1, [a("A1")]) { var f = $0; f.bold = true; return f }  // so the cell is written again
        XCTAssertEqual(try Workbook.open(xlsx: text.xlsxData()).value(sheet: 1, a("A1")), .text("#N/A"))
        XCTAssertEqual(XLSXWriter.richInput(fromPlain: "#N/A"), "'#N/A")
    }

    // MARK: A formula typed over an array formula

    func testAFormulaTypedOverAnArrayWithAnEmptyCellGoesOnInItsOwnCell() throws {
        // D6 is "" in the file, so the array keeps the file's results. A new formula is worked out here, and
        // the empty cell couldn't show its result, so the range isn't saved for Excel to fill.
        let w = try book("<row r=\"5\"><c r=\"D5\"><f t=\"array\" ref=\"D5:D7\">IF(A1:A3&lt;&gt;4,A1:A3,\"\")</f><v>2</v></c></row>"
            + "<row r=\"6\"><c r=\"D6\" t=\"str\"><v></v></c></row><row r=\"7\"><c r=\"D7\"><v>6</v></c></row>")
        type(w, ["D5": "=A1:A3*2"])
        XCTAssertEqual(values(w, "D5:D7"), [.number(4), .empty, .number(6)])
        XCTAssertTrue(try sheet2(w).contains("<f t=\"array\" ref=\"D5\">A1:A3*2</f>"))
        XCTAssertEqual(values(try Workbook.open(xlsx: w.xlsxData()), "D5:D7"), [.number(4), .empty, .number(6)])
    }

}
