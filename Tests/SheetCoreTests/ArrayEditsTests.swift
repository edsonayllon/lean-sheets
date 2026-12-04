import XCTest
@testable import SheetCore

/// Edits to the cells of an array formula's range, for every way a range comes to be where it is: read from the
/// file (worked out here, or kept with the file's results), pasted as a copy, or moved by cut and paste. An edit
/// to part of a range is refused and changes nothing; an edit to all of it goes through.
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
        let cut = w.copiedCells(sheet: 1, block, cut: true)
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
            ("pasted, with a result that was empty when it was copied", {
                // The formula reads A and B as `products` does. A2 is blank at the copy, so the second result
                // is "", and 10 afterwards.
                let w = try self.book(self.over("IF($A$1:$A$3=\"\",\"\",$A$1:$A$3*$B$1:$B$3)", ["6", "20", "42"]))
                self.type(w, ["A2": ""])
                self.copyPaste(w, self.r("D5:D7"), to: "F5")
                self.type(w, ["A2": "10"])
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

    func testNoEditChangesPartOfAnyKindOfRange() throws {
        for (name, make) in ranges {
            // Each edit starts from a fresh workbook, and says whether it went through.
            func refused(_ edit: String, _ body: (Workbook, CellRange, [CellAddress]) -> CellRange?) throws {
                let (w, range) = try make()
                let at = cells(range)
                let before = (values: at.map { w.value(sheet: 1, $0) }, sheets: w.sheets, edits: w.editCount, xml: try sheet2(w))
                // It says which range stopped it. A pasted range has the one it was copied from in the same rows,
                // which stops a sort or a deleted row first.
                let stopped = body(w, range, at)
                XCTAssertTrue(stopped == range || (name.hasPrefix("pasted") && stopped == self.r("D5:D7")), "\(name), \(edit): \(String(describing: stopped))")
                XCTAssertEqual(w.sheets, before.sheets, "\(name), \(edit)")
                XCTAssertEqual(w.editCount, before.edits, "\(name), \(edit)")
                XCTAssertEqual(try sheet2(w), before.xml, "\(name), \(edit)")
                try check(w, Array(zip(at, before.values)), "\(name), \(edit)")
            }
            try refused("its formula deleted") { w, _, at in w.setInputs(sheet: 1, [at[0]: ""]) }
            try refused("a number typed over its formula") { w, _, at in w.setInputs(sheet: 1, [at[0]: "5"]) }
            try refused("a later cell typed over") { w, _, at in w.setInputs(sheet: 1, [at[1]: "777"]) }
            try refused("a formula typed in a later cell") { w, _, at in w.setInputs(sheet: 1, [at[2]: "=1"]) }
            try refused("the number it holds typed into a later cell") { w, _, at in w.setInputs(sheet: 1, [at[1]: w.input(sheet: 1, at[1])]) }
            try refused("a later cell cleared") { w, _, at in w.setInputs(sheet: 1, [at[2]: ""]) }
            try refused("two of its cells cleared, as a cut of them would") { w, _, at in w.setInputs(sheet: 1, [at[0]: "", at[1]: ""]) }
            try refused("a later cell pasted over") { w, _, at in w.paste(sheet: 1, [at[1]: "hello"]) }
            try refused("a formula pasted over its formula") { w, _, at in w.paste(sheet: 1, [at[0]: "=1"]) }
            try refused("filled down from its formula") { w, _, at in
                let copy = w.copiedCells(sheet: 1, CellRange(at[0], at[0]))
                return w.paste(sheet: 1, [at[1]: copy.cells[0][0], at[2]: copy.cells[0][0]], arrays: [at[1]: copy.arrays[0], at[2]: copy.arrays[0]])
            }
            try refused("cut cells moved onto part of it") { w, _, at in
                w.moveCells([["x"], ["y"]], from: self.r("J1:J2"), sheet: 1, to: CellAddress(row: at[2].row, col: at[2].col), sheet: 1)
            }
            try refused("a row inserted through it") { w, _, at in w.insertRows(sheet: 1, at: at[1].row, count: 1) }
            try refused("the row of a later cell deleted") { w, _, at in w.deleteRows(sheet: 1, at: at[1].row, count: 1) }
            try refused("the row of its formula deleted") { w, _, at in w.deleteRows(sheet: 1, at: at[0].row, count: 2) }
            try refused("rows deleted from above it into it") { w, _, at in w.deleteRows(sheet: 1, at: at[0].row - 2, count: 3) }
            try refused("sorted") { w, range, _ in
                w.sortRows(sheet: 1, rows: range.start.row..<(range.end.row + 1), by: range.start.col, ascending: false)
            }
            try refused("sorted with the rows above") { w, range, _ in
                w.sortRows(sheet: 1, rows: 0..<(range.start.row + 1), by: 0, ascending: false)
            }
        }
    }

    func testEveryKindOfRangeCanBeChangedWhole() throws {
        for (name, make) in ranges {
            func run(_ edit: String, _ body: (Workbook, CellRange, [CellAddress], [CellValue]) throws -> [(CellAddress, CellValue)]) throws {
                let (w, range) = try make()
                let at = cells(range)
                let before = at.map { w.value(sheet: 1, $0) }
                XCTAssertFalse(before.contains(.empty), "\(name): \(before)")
                try check(w, Array(zip(at, before)), "\(name), untouched")
                try check(w, try body(w, range, at, before), "\(name), \(edit)")
            }
            func down(_ cell: CellAddress, _ n: Int) -> CellAddress { CellAddress(row: cell.row + n, col: cell.col) }
            let keeps = name.contains("keeping")

            try run("cleared") { w, _, at, _ in
                XCTAssertNil(w.setInputs(sheet: 1, Dictionary(uniqueKeysWithValues: at.map { ($0, "") })), name)
                XCTAssertFalse(w.coversArrayFormulas(sheet: 1, at), name)
                return at.map { ($0, .empty) }
            }
            try run("cleared, then a formula typed where its formula was") { w, _, at, _ in
                w.setInputs(sheet: 1, Dictionary(uniqueKeysWithValues: at.map { ($0, "") }))
                w.setInputs(sheet: 1, [at[0]: "=1", at[1]: "5"])
                return [(at[0], .number(1)), (at[1], .number(5)), (at[2], .empty)]
            }
            try run("pasted over") { w, _, at, _ in
                XCTAssertNil(w.paste(sheet: 1, [at[0]: "1", at[1]: "=2", at[2]: "3", down(at[2], 1): "4"]), name)
                XCTAssertFalse(w.coversArrayFormulas(sheet: 1, at), name)
                return [(at[0], .number(1)), (at[1], .number(2)), (at[2], .number(3))]
            }
            try run("cut cells moved onto it") { w, _, at, _ in
                XCTAssertNil(w.moveCells([["x"], ["y"], ["z"]], from: self.r("J1:J3"), sheet: 1, to: at[0], sheet: 1), name)
                return [(at[0], .text("x")), (at[1], .text("y")), (at[2], .text("z"))]
            }
            try run("its rows deleted") { w, _, at, _ in
                XCTAssertNil(w.deleteRows(sheet: 1, at: at[0].row, count: 3), name)
                XCTAssertFalse(w.coversArrayFormulas(sheet: 1, at), name)
                return at.map { ($0, .empty) }
            }
            try run("rows inserted above it") { w, _, at, before in
                XCTAssertNil(w.insertRows(sheet: 1, at: at[0].row, count: 2), name)
                return [(at[0], .empty), (at[1], .empty)] + zip(at, before).map { (down($0, 2), $1) }
            }
            try run("a row inserted below it") { w, _, at, before in
                XCTAssertNil(w.insertRows(sheet: 1, at: at[2].row + 1, count: 1), name)
                return Array(zip(at, before))
            }
            try run("the rows above it sorted") { w, _, at, before in
                XCTAssertNil(w.sortRows(sheet: 1, rows: 0..<3, by: 1, ascending: false), name)
                // Its formula reads rows 1 to 3 wherever their numbers went; one that keeps its results doesn't.
                let sorted = keeps ? before : name == "moved" ? self.numbers(42, 20, 6) : self.numbers(42, 50, 6)
                return Array(zip(at, sorted))
            }
            try run("cut") { w, range, at, before in
                self.cutPaste(w, range, to: "H10")
                return at.map { ($0, .empty) } + Array(zip(self.cells("H10:H12"), before))
            }
            try run("copied") { w, range, at, before in
                self.copyPaste(w, range, to: "H10")
                // A copy is worked out here, so one Lean Sheets can't work out says so.
                return Array(zip(at, before)) + (keeps ? [(self.a("H10"), .error("#NAME?"))] : Array(zip(self.cells("H10:H12"), before)))
            }
            try run("a formula typed over its formula") { w, _, at, _ in
                XCTAssertNil(w.setInputs(sheet: 1, [at[0]: "=$B$1:$B$3*2"]), name)
                return Array(zip(at, self.numbers(6, 10, 14)))
            }
            try run("Replace All of what a later cell shows") { w, _, at, before in
                w.setInputs(sheet: 1, [self.a("J1"): w.shownInput(sheet: 1, at[1])])
                XCTAssertEqual(w.replaceAll(sheet: 1, w.shownInput(sheet: 1, at[1]), with: "123"), 1, name)
                return Array(zip(at, before)) + [(self.a("J1"), .number(123))]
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
            let w = try book(dates)
            if moved { cutPaste(w, r("D5:D6"), to: "F5") } else { copyPaste(w, r("D5:D6"), to: "F5") }
            type(w, ["A2": "5"])
            let what = moved ? "moved" : "pasted"
            XCTAssertEqual(w.shownInput(sheet: 1, a("F6")), date, what)
            XCTAssertEqual(w.display(sheet: 1, a("F6")).text, date, what)
            // Copied on from there as a plain value, it's still a date.
            copyPaste(w, r("F6"), to: "H1")
            XCTAssertEqual(w.input(sheet: 1, a("H1")), date, what)
            XCTAssertEqual(try Workbook.open(xlsx: w.xlsxData()).display(sheet: 1, a("H1")).text, date, what)
        }
    }

    func testAnErrorCopiedOutOfARangeIsStillAnError() throws {
        // A1:A2 over three cells: the third is past the result's edge, which is #N/A.
        let short = "<row r=\"5\"><c r=\"D5\"><f t=\"array\" ref=\"D5:D7\">$A$1:$A$2*1</f><v>2</v></c></row>"
            + "<row r=\"6\"><c r=\"D6\"><v>4</v></c></row><row r=\"7\"><c r=\"D7\" t=\"e\"><v>#N/A</v></c></row>"
        let w = try book(short)
        XCTAssertEqual(w.sheets[1].xlsx?.cells[a("D5")]?.arrayLive, true)
        copyPaste(w, r("D5:D7"), to: "F5")
        XCTAssertEqual(values(w, "F5:F7"), [.number(2), .number(4), .error("#N/A")])
        // On its own it's a plain value: an error typed into a workbook is that error, as in Excel.
        copyPaste(w, r("F7"), to: "H1")
        type(w, ["G1": "=ISERROR(H1)"])
        XCTAssertEqual(w.input(sheet: 1, a("H1")), "#N/A")
        XCTAssertEqual(w.value(sheet: 1, a("H1")), .error("#N/A"))
        XCTAssertEqual(w.value(sheet: 1, a("G1")), .bool(true))
        XCTAssertTrue(try sheet2(w).contains("<c r=\"H1\" t=\"e\"><v>#N/A</v></c>"))
        XCTAssertEqual(try Workbook.open(xlsx: w.xlsxData()).value(sheet: 1, a("H1")), .error("#N/A"))
        // Text that only looks like an error stays text: it's typed with an apostrophe.
        let text = try Workbook.open(xlsx: XLSXTests.fixture(sheet2: "<row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>#N/A</t></is></c></row>"))
        XCTAssertEqual(text.value(sheet: 1, a("A1")), .text("#N/A"))
        XCTAssertEqual(text.input(sheet: 1, a("A1")), "'#N/A")
        text.setFonts(sheet: 1, [a("A1")]) { var f = $0; f.bold = true; return f }  // so the cell is written again
        XCTAssertEqual(try Workbook.open(xlsx: text.xlsxData()).value(sheet: 1, a("A1")), .text("#N/A"))
        XCTAssertEqual(XLSXWriter.richInput(fromPlain: "#N/A"), "'#N/A")
    }

    // MARK: A formula typed over an array formula

    func testAFormulaTypedOverAnArrayWithABlankCellFillsTheBlankToo() throws {
        // D6 is "" in the file, so the array keeps the file's results. A new formula is worked out here, for
        // every cell of the range, the blank one and one the file left out (D8) included.
        let w = try book("<row r=\"5\"><c r=\"D5\"><f t=\"array\" ref=\"D5:D8\">IF(A1:A4&lt;&gt;4,A1:A4,\"\")</f><v>2</v></c></row>"
            + "<row r=\"6\"><c r=\"D6\" t=\"str\"><v></v></c></row><row r=\"7\"><c r=\"D7\"><v>6</v></c></row>")
        XCTAssertEqual(w.sheets[1].xlsx?.cells[a("D5")]?.arrayLive, false)
        type(w, ["D5": "=A1:A4*2"])
        XCTAssertEqual(values(w, "D5:D8"), numbers(4, 8, 12, 0))
        XCTAssertEqual(w.setInputs(sheet: 1, [a("D6"): "1"]), r("D5:D8"))
        XCTAssertTrue(try sheet2(w).contains("<f t=\"array\" ref=\"D5:D8\">A1:A4*2</f>"))
        XCTAssertEqual(values(try Workbook.open(xlsx: w.xlsxData()), "D5:D8"), numbers(4, 8, 12, 0))
    }

}
