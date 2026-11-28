import XCTest
@testable import SheetCore

/// The cells of an array formula's range: what they hold when they're moved, copied, sorted or typed over, and
/// what's saved for them.
final class ArrayCellsTests: XCTestCase {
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

    /// D5:D7 holds A1:A3*B1:B3, which is 6, 20 and 42.
    let range = "<row r=\"5\"><c r=\"D5\" cm=\"1\"><f t=\"array\" ref=\"D5:D7\">A1:A3*B1:B3</f><v>6</v></c></row>"
        + "<row r=\"6\"><c r=\"D6\"><v>20</v></c></row><row r=\"7\"><c r=\"D7\"><v>42</v></c></row>"

    func sheet2(_ book: Workbook) throws -> String {
        String(decoding: try Zip.read(book.xlsxData()).first { $0.name == "xl/worksheets/sheet2.xml" }!.data, as: UTF8.self)
    }

    func cells(_ block: String) -> [CellAddress] {
        let b = r(block)
        return b.rows.flatMap { row in b.cols.map { CellAddress(row: row, col: $0) } }
    }

    func values(_ w: Workbook, _ cells: String) -> [CellValue] {
        let block = r(cells)
        return block.rows.flatMap { row in block.cols.map { w.value(sheet: 1, CellAddress(row: row, col: $0)) } }
    }

    func numbers(_ n: Double...) -> [CellValue] { n.map(CellValue.number) }

    /// Saves the workbook and opens the file again: what another app, or Lean Sheets next time, reads from it.
    func reopened(_ w: Workbook) throws -> Workbook { try Workbook.open(xlsx: w.xlsxData()) }

    /// Cuts `block` on the second sheet (clearing it, as the app does) and pastes it at `to`.
    func cutPaste(_ w: Workbook, _ block: String, to: String) {
        let from = r(block)
        let cut = w.copiedCells(sheet: 1, from)
        var clear: [CellAddress: String] = [:]
        for row in from.rows { for c in from.cols { clear[CellAddress(row: row, col: c)] = "" } }
        w.setInputs(sheet: 1, clear)
        w.moveCells(cut.cells, arrays: cut.arrays, from: from, sheet: 1, to: a(to), sheet: 1)
    }

    /// Copies `block` on the second sheet and pastes it at `to` (in `other`, if given), as the app does.
    func copyPaste(_ w: Workbook, _ block: String, to: String, in other: Workbook? = nil, sheet: Int = 1) {
        let from = r(block), dest = a(to)
        let copied = w.copiedCells(sheet: 1, from)
        var changes: [CellAddress: String] = [:]
        for (dr, row) in copied.cells.enumerated() {
            for (dc, input) in row.enumerated() {
                let at = CellAddress(row: dest.row + dr, col: dest.col + dc)
                changes[at] = Workbook.copiedInput(input, from: CellAddress(row: from.start.row + dr, col: from.start.col + dc), to: at)
            }
        }
        var arrays: [CellAddress: Workbook.ArrayCopy] = [:]
        for var copy in copied.arrays {
            if other != nil { copy.spill = nil }  // the mark belongs to the workbook it came from
            arrays[CellAddress(row: dest.row + copy.row, col: dest.col + copy.col)] = copy
        }
        (other ?? w).paste(sheet: sheet, changes, arrays: arrays)
    }

    // MARK: Saving after a move

    func testAMovedArrayRangeIsSavedWithItsResults() throws {
        // Onto empty cells, and onto cells that held something else.
        for more in ["", "<row r=\"9\"><c r=\"F9\"><v>111</v></c></row><row r=\"10\"><c r=\"F10\"><v>222</v></c></row>"] {
            let w = try book(range + more)
            cutPaste(w, "D5:D7", to: "F8")
            XCTAssertEqual(values(w, "F8:F10"), numbers(6, 20, 42))
            let again = try reopened(w)
            let xml = try sheet2(w)
            XCTAssertEqual(values(again, "F8:F10"), numbers(6, 20, 42), xml)
            XCTAssertEqual(again.sheets[1].xlsx?.cells[a("F8")]?.arrayExtent, CellAddress(row: 2, col: 0))
            XCTAssertEqual(again.sheets[1].xlsx?.cells[a("F8")]?.arrayLive, true)
            XCTAssertEqual(values(again, "D5:D7"), [.empty, .empty, .empty])
            again.setInput(sheet: 1, a("A2"), "10")
            XCTAssertEqual(values(again, "F8:F10"), numbers(6, 50, 42))
        }
    }

    // MARK: A cell of the range that's typed over

    func testACellTypedOverInsideAnArrayRangeIsNotSavedInsideIt() throws {
        let w = try book(range)
        w.setInput(sheet: 1, a("D6"), "777")
        XCTAssertEqual(values(w, "D5:D7"), numbers(6, 777, 42))
        let xml = try sheet2(w)
        // Saved as D5:D7, Excel would write the array's 20 back over the 777.
        XCTAssertTrue(xml.contains("<c r=\"D5\"><f t=\"array\" ref=\"D5\">A1:A3*B1:B3</f><v>6</v></c>"), xml)
        XCTAssertEqual(values(try reopened(w), "D5:D7"), numbers(6, 777, 42))

        let cleared = try book(range)
        cleared.setInput(sheet: 1, a("D7"), "")
        XCTAssertTrue(try sheet2(cleared).contains("<f t=\"array\" ref=\"D5\">"))
        XCTAssertEqual(values(try reopened(cleared), "D5:D7"), [.number(6), .number(20), .empty])
    }

    // MARK: Cells separated from their formula keep the results they show

    func testSortedCellsOfAnArrayRangeKeepTheResultsTheyShow() throws {
        let w = try book(range)
        w.setInput(sheet: 1, a("A2"), "10")
        XCTAssertEqual(values(w, "D5:D7"), numbers(6, 50, 42))
        w.sortRows(sheet: 1, rows: 4..<7, by: 3, ascending: false)
        // 50 and 42 are plain numbers now; the formula went to the last row, where it shows its first result.
        XCTAssertEqual(values(w, "D5:D6"), numbers(50, 42))
        XCTAssertEqual(w.input(sheet: 1, a("D5")), "50")
        XCTAssertEqual(w.input(sheet: 1, a("D7")), "=A3:A5*B3:B5")
        let xml = try sheet2(w)
        // Not D7:D9: Excel would fill two cells below it that hold nothing here. And not marked to spill.
        XCTAssertTrue(xml.contains("<c r=\"D7\"><f t=\"array\" ref=\"D7\">A3:A5*B3:B5</f>"), xml)
        let again = try reopened(w)
        XCTAssertEqual(values(again, "D5:D7"), values(w, "D5:D7"))
        XCTAssertEqual(values(again, "D8:D9"), [.empty, .empty])
    }

    func testCellsLeftWhenARowIsDeletedInsideAnArrayRangeKeepTheResultsTheyShow() throws {
        let w = try book(range)
        w.setInput(sheet: 1, a("A3"), "10")
        XCTAssertEqual(values(w, "D5:D7"), numbers(6, 20, 70))
        w.deleteRows(sheet: 1, at: 5, count: 1)
        XCTAssertEqual(values(w, "D5:D7"), [.number(6), .number(70), .empty])
        XCTAssertEqual(values(try reopened(w), "D5:D7"), [.number(6), .number(70), .empty])

        // The row of the formula itself.
        let top = try book(range)
        top.setInput(sheet: 1, a("A3"), "10")
        top.deleteRows(sheet: 1, at: 4, count: 1)
        XCTAssertEqual(values(top, "D5:D6"), numbers(20, 70))
        XCTAssertEqual(values(try reopened(top), "D5:D6"), numbers(20, 70))

        // A row inserted inside it.
        let wider = try book(range)
        wider.setInput(sheet: 1, a("A3"), "10")
        wider.insertRows(sheet: 1, at: 6, count: 1)
        XCTAssertEqual(values(wider, "D5:D8"), [.number(6), .number(20), .empty, .number(70)])
        XCTAssertTrue(try sheet2(wider).contains("<c r=\"D5\"><f t=\"array\" ref=\"D5\">"))
        XCTAssertEqual(values(try reopened(wider), "D5:D8"), [.number(6), .number(20), .empty, .number(70)])
    }

    func testAMovedArrayRangeTakesTheResultsItShows() throws {
        let w = try book(range)
        w.setInput(sheet: 1, a("A2"), "10")
        cutPaste(w, "D5:D7", to: "D6")  // onto part of where it was
        XCTAssertEqual(values(w, "D5:D8"), [.empty, .number(6), .number(50), .number(42)])
        w.setInput(sheet: 1, a("A3"), "1")
        XCTAssertEqual(values(w, "D6:D8"), numbers(6, 50, 7))
        XCTAssertEqual(values(try reopened(w), "D5:D8"), [.empty, .number(6), .number(50), .number(7)])
    }

    func testCellsLeftBehindByACutKeepTheResultsTheyShow() throws {
        let w = try book(range)
        w.setInput(sheet: 1, a("A2"), "10")
        cutPaste(w, "D5", to: "F1")  // the formula without the rest of its range
        XCTAssertEqual(values(w, "D5:D7"), [.empty, .number(50), .number(42)])
        XCTAssertEqual(w.value(sheet: 1, a("F1")), .number(6))
        w.setInput(sheet: 1, a("A2"), "4")
        XCTAssertEqual(values(w, "D6:D7"), numbers(50, 42))
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<c r=\"F1\"><f t=\"array\" ref=\"F1\">A1:A3*B1:B3</f><v>6</v></c>"), xml)
        XCTAssertEqual(values(try reopened(w), "D5:D7"), [.empty, .number(50), .number(42)])
    }

    // MARK: What a cell of the range holds

    func testACellOfAnArrayRangeHoldsTheResultItShows() throws {
        let w = try book(range)
        XCTAssertEqual(w.shownInput(sheet: 1, a("D6")), "20")
        XCTAssertEqual(w.shownInput(sheet: 1, a("D5")), "=A1:A3*B1:B3")
        w.setInput(sheet: 1, a("A2"), "10")
        XCTAssertEqual(w.input(sheet: 1, a("D6")), "20")       // what the file had; undo puts this back
        XCTAssertEqual(w.shownInput(sheet: 1, a("D6")), "50")  // the formula bar, and Copy
        XCTAssertEqual(w.shownInput(sheet: 1, a("D7")), "42")
        XCTAssertEqual(w.copiedCells(sheet: 1, r("D6:D7")).cells, [["50"], ["42"]])
        // Typed over, it holds what was typed.
        w.setInput(sheet: 1, a("D6"), "7")
        XCTAssertEqual(w.shownInput(sheet: 1, a("D6")), "7")
        XCTAssertEqual(w.value(sheet: 1, a("D6")), .number(7))
    }

    func testADateInAnArrayRangeIsHeldAsADate() throws {
        // F6 is formatted as a date (style 3 of the fixture), so its result is typed as one.
        let w = try book("<row r=\"5\"><c r=\"F5\" s=\"3\"><f t=\"array\" ref=\"F5:F6\">A1:A2+45000</f><v>45002</v></c></row>"
            + "<row r=\"6\"><c r=\"F6\" s=\"3\"><v>45004</v></c></row>")
        XCTAssertEqual(w.shownInput(sheet: 1, a("F6")), CellInput.dateInput(45004, date1904: false))
        w.setInput(sheet: 1, a("A2"), "5")
        XCTAssertEqual(w.shownInput(sheet: 1, a("F6")), CellInput.dateInput(45005, date1904: false))
        w.sortRows(sheet: 1, rows: 4..<6, by: 5, ascending: false)  // F6 goes above its formula, as a date
        XCTAssertEqual(w.input(sheet: 1, a("F5")), CellInput.dateInput(45005, date1904: false))
        XCTAssertEqual(w.value(sheet: 1, a("F5")), .number(45005))
        XCTAssertEqual(try reopened(w).value(sheet: 1, a("F5")), .number(45005))
    }

    func testAnArrayRangeInOneRowStaysWholeWhenItsRowIsSorted() throws {
        let w = try book("<row r=\"5\"><c r=\"A5\"><v>2</v></c><c r=\"D5\"><f t=\"array\" ref=\"D5:E5\">$A$1:$B$1*2</f><v>4</v></c><c r=\"E5\"><v>6</v></c></row>"
            + "<row r=\"6\"><c r=\"A6\"><v>1</v></c></row>")
        w.sortRows(sheet: 1, rows: 4..<6, by: 0, ascending: true)
        w.setInput(sheet: 1, a("B1"), "10")
        XCTAssertEqual(values(w, "D6:E6"), numbers(4, 20))
        XCTAssertTrue(try sheet2(w).contains("<f t=\"array\" ref=\"D6:E6\">$A$1:$B$1*2</f>"))
        XCTAssertEqual(values(try reopened(w), "D6:E6"), numbers(4, 20))
    }

    func testFindAndReplaceReadWhatACellOfAnArrayRangeShows() throws {
        let w = try book(range)
        w.setInput(sheet: 1, a("A2"), "10")  // D6 shows 50; the file had 20
        XCTAssertEqual(w.allMatches(sheet: 1, "20"), [])
        XCTAssertEqual(w.allMatches(sheet: 1, "50"), [a("D6")])
        XCTAssertEqual(w.replaceAll(sheet: 1, "20", with: "99"), 0)
        XCTAssertEqual(w.replaceAll(sheet: 1, "50", with: "51"), 1)
        XCTAssertEqual(values(w, "D5:D7"), numbers(6, 51, 42))
    }

    func testClearingAnArrayFormulaLeavesTheResultsItsRangeShows() throws {
        let w = try book(range)
        w.setInput(sheet: 1, a("A3"), "10")
        XCTAssertEqual(values(w, "D5:D7"), numbers(6, 20, 70))
        // Delete on D5. The app undoes an edit to an array formula's cells by putting the workbook back.
        XCTAssertTrue(w.coversArrayFormulas(sheet: 1, [a("D5")]))
        let before = w.snapshot()
        w.setInput(sheet: 1, a("D5"), "")
        XCTAssertEqual(values(w, "D5:D7"), [.empty, .number(20), .number(70)])
        XCTAssertEqual(w.input(sheet: 1, a("D7")), "70")
        XCTAssertFalse(w.coversArrayFormulas(sheet: 1, cells("D5:D7")))  // ordinary cells now
        XCTAssertEqual(values(try reopened(w), "D5:D7"), [.empty, .number(20), .number(70)])
        // A formula typed there later is an ordinary formula, and the cells left behind stay as they are.
        w.setInput(sheet: 1, a("D5"), "=1")
        XCTAssertEqual(values(w, "D5:D7"), numbers(1, 20, 70))
        w.restore(before)
        w.setInput(sheet: 1, a("A3"), "1")
        XCTAssertEqual(values(w, "D5:D7"), numbers(6, 20, 7))

        // A new formula typed over the array's own is the array formula from then on: the range follows it.
        w.setInput(sheet: 1, a("D5"), "=A1:A3*2")
        XCTAssertEqual(values(w, "D5:D7"), numbers(4, 8, 2))
        XCTAssertTrue(try sheet2(w).contains("<f t=\"array\" ref=\"D5:D7\">A1:A3*2</f>"))
    }

    func testEditsOutsideArrayFormulasChangeOnlyInputs() throws {
        // What lets the app undo ordinary typing by setting the old inputs again.
        let w = try book(range)
        let before = w.sheets[1].xlsx
        XCTAssertFalse(w.coversArrayFormulas(sheet: 1, [a("A2"), a("E6"), a("C5")]))
        w.setInputs(sheet: 1, [a("A2"): "10", a("E6"): "x", a("C5"): "=A1"])
        XCTAssertEqual(w.sheets[1].xlsx, before)
        XCTAssertEqual(values(w, "D5:D7"), numbers(6, 50, 42))
    }

    // MARK: Copies

    func testACopiedArrayFormulaIsOneWhereItIsPasted() throws {
        let w = try book("<row r=\"5\"><c r=\"A5\" cm=\"1\"><f t=\"array\" ref=\"A5\">SUM(A1:A3*B1:B3)</f><v>68</v></c></row>")
        copyPaste(w, "A5", to: "D5")
        XCTAssertEqual(w.input(sheet: 1, a("D5")), "=SUM(D1:D3*E1:E3)")
        w.setInputs(sheet: 1, [a("D1"): "1", a("D2"): "2", a("E1"): "10", a("E2"): "20"])
        XCTAssertEqual(w.value(sheet: 1, a("D5")), .number(50))  // 10 as an ordinary formula
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<c r=\"D5\" cm=\"1\"><f t=\"array\" ref=\"D5\">SUM(D1:D3*E1:E3)</f><v>50</v></c>"), xml)
        XCTAssertTrue(xml.contains("<c r=\"A5\" cm=\"1\"><f t=\"array\" ref=\"A5\">SUM(A1:A3*B1:B3)</f><v>68</v></c>"), xml)
        let again = try reopened(w)
        XCTAssertEqual(again.value(sheet: 1, a("D5")), .number(50))
        XCTAssertEqual(again.sheets[1].xlsx?.cells[a("D5")]?.arrayLive, true)

        // Fill Down is a copy to each cell below.
        let fill = w.copiedCells(sheet: 1, r("A5"))
        w.paste(sheet: 1, [a("A6"): Workbook.copiedInput(fill.cells[0][0], from: a("A5"), to: a("A6"))], arrays: [a("A6"): fill.arrays[0]])
        XCTAssertEqual(w.value(sheet: 1, a("A6")), .number(62))  // 4*5 + 6*7 + 68*0
        XCTAssertTrue(try sheet2(w).contains("<f t=\"array\" ref=\"A6\">SUM(A2:A4*B2:B4)</f>"))
    }

    func testACopiedArrayRangeIsOneWhereItIsPasted() throws {
        let w = try book(range)
        w.setInput(sheet: 1, a("A2"), "10")
        copyPaste(w, "D5:D7", to: "F5")
        XCTAssertEqual(w.input(sheet: 1, a("F5")), "=C1:C3*D1:D3")
        XCTAssertEqual(w.input(sheet: 1, a("F6")), "50")  // what D6 showed, not the 20 the file had
        w.setInputs(sheet: 1, [a("C1"): "1", a("C2"): "2", a("C3"): "3", a("D1"): "4", a("D2"): "5", a("D3"): "6"])
        XCTAssertEqual(values(w, "F5:F7"), numbers(4, 10, 18))
        XCTAssertEqual(values(w, "D5:D7"), numbers(6, 50, 42))
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<c r=\"F5\" cm=\"1\"><f t=\"array\" ref=\"F5:F7\">C1:C3*D1:D3</f><v>4</v></c>"), xml)
        let again = try reopened(w)
        XCTAssertEqual(values(again, "F5:F7"), numbers(4, 10, 18))
        XCTAssertEqual(values(again, "D5:D7"), numbers(6, 50, 42))
        again.setInput(sheet: 1, a("C3"), "10")
        XCTAssertEqual(values(again, "F5:F7"), numbers(4, 10, 60))
    }

    func testAnArrayFormulaCopiedWithoutItsRangeFillsOneCell() throws {
        let w = try book(range)
        copyPaste(w, "D5:D6", to: "F5")  // the formula and one of its two other cells
        XCTAssertEqual(w.copiedCells(sheet: 1, r("D5:D6")).arrays, [Workbook.ArrayCopy(row: 0, col: 0)])
        XCTAssertEqual(w.sheets[1].xlsx?.cells[a("F6")]?.arrayMember, nil)
        XCTAssertEqual(w.input(sheet: 1, a("F6")), "20")
        // One result, so it isn't left marked to spill over the 20 in Excel.
        XCTAssertTrue(try sheet2(w).contains("<c r=\"F5\"><f t=\"array\" ref=\"F5\">C1:C3*D1:D3</f>"))
        // The other cells alone are plain values.
        copyPaste(w, "D6:D7", to: "H1")
        XCTAssertEqual(w.copiedCells(sheet: 1, r("D6:D7")).arrays, [])
        XCTAssertEqual(values(w, "H1:H2"), numbers(20, 42))
        XCTAssertTrue(try sheet2(w).contains("<c r=\"H1\"><v>20</v></c>"))
        // A formula that was edited is saved without the mark to spill, and so is a copy of it.
        XCTAssertEqual(w.copiedCells(sheet: 1, r("D5:D7")).arrays, [Workbook.ArrayCopy(row: 0, col: 0, rows: 2, cols: 0, spill: 1)])
        w.setInput(sheet: 1, a("D5"), "=A1:A3*B1:B3*2")
        XCTAssertEqual(w.copiedCells(sheet: 1, r("D5:D7")).arrays, [Workbook.ArrayCopy(row: 0, col: 0, rows: 2, cols: 0)])
        XCTAssertEqual(w.shownInput(sheet: 1, a("D6")), "40")
    }

    func testACopyOfAnArrayFormulaLeanSheetsCantWorkOutSaysSo() throws {
        let w = try book("<row r=\"5\"><c r=\"A5\"><f t=\"array\" ref=\"A5\">NOTYET(A1:A3)</f><v>7</v></c></row>")
        copyPaste(w, "A5", to: "B5")
        // The 7 was the result for A1:A3. Excel works the copy out when it opens the file.
        XCTAssertEqual(w.value(sheet: 1, a("B5")), .error("#NAME?"))
        XCTAssertEqual(w.value(sheet: 1, a("A5")), .number(7))
        XCTAssertTrue(try sheet2(w).contains("<c r=\"B5\"><f t=\"array\" ref=\"B5\">NOTYET(B1:B3)</f></c>"))
        XCTAssertEqual(try reopened(w).value(sheet: 1, a("B5")), .error("#NAME?"))
    }

    func testPastingOverPartOfAnArrayRangeBreaksItUp() throws {
        let w = try book(range)
        w.setInput(sheet: 1, a("A3"), "10")
        XCTAssertTrue(w.coversArrayFormulas(sheet: 1, [a("D6")]))
        XCTAssertFalse(w.coversArrayFormulas(sheet: 1, [a("E6")]))
        w.paste(sheet: 1, [a("D6"): "hello"])
        XCTAssertEqual(values(w, "D5:D7"), [.number(6), .text("hello"), .number(70)])
        w.setInput(sheet: 1, a("A3"), "1")
        XCTAssertEqual(values(w, "D5:D7"), [.number(6), .text("hello"), .number(70)])
        XCTAssertTrue(try sheet2(w).contains("<c r=\"D5\"><f t=\"array\" ref=\"D5\">A1:A3*B1:B3</f><v>6</v></c>"))
        XCTAssertEqual(values(try reopened(w), "D5:D7"), [.number(6), .text("hello"), .number(70)])

        // Over the formula itself: an ordinary formula pasted there is an ordinary formula.
        let top = try book(range)
        top.setInput(sheet: 1, a("A3"), "10")
        top.paste(sheet: 1, [a("D5"): "=A1:A3"])
        XCTAssertEqual(top.sheets[1].xlsx?.cells[a("D5")]?.array, false)
        XCTAssertEqual(values(top, "D6:D7"), numbers(20, 70))
        XCTAssertTrue(try sheet2(top).contains("<c r=\"D5\"><f>A1:A3</f>"))
    }

    func testAnArrayFormulaPastedIntoANewWorkbookIsSavedAsOne() throws {
        let w = try book("<row r=\"5\"><c r=\"A5\" cm=\"1\"><f t=\"array\" ref=\"A5\">SUM(A1:A3*B1:B3)</f><v>68</v></c></row>")
        let new = Workbook.blank()
        new.setInputs(sheet: 0, [a("A1"): "2", a("A2"): "4", a("B1"): "3", a("B2"): "5"])
        copyPaste(w, "A5", to: "A5", in: new, sheet: 0)
        XCTAssertEqual(new.value(sheet: 0, a("A5")), .number(26))  // 6 as an ordinary formula
        let again = try reopened(new)
        XCTAssertEqual(again.value(sheet: 0, a("A5")), .number(26))
        XCTAssertEqual(again.sheets[0].xlsx?.cells[a("A5")]?.arrayExtent, CellAddress(row: 0, col: 0))
        XCTAssertEqual(again.sheets[0].xlsx?.cells[a("A5")]?.attrs.contains { $0.name == "cm" }, false)

        // A CSV has no array formulas: the copy is an ordinary formula there.
        let csv = Workbook.open(csv: Data("2,3\n4,5\n".utf8), name: "t")
        copyPaste(w, "A5", to: "A5", in: csv, sheet: 0)
        XCTAssertEqual(csv.value(sheet: 0, a("A5")), .number(6))
    }

    func testCopiedArrayFormulasSurviveThePasteboard() throws {
        // The pasteboard holds them as JSON. 0.1 + 0.2 must come back as exactly that, and JSON can't write a
        // number that isn't finite.
        let results: [[CellValue]] = [[.number(0.1 + 0.2), .text("a \"b\"\n"), .bool(true)],
                                      [.error("#N/A"), .empty, .number(-.infinity)]]
        for copy in [Workbook.ArrayCopy(row: 1, col: 2, rows: 1, cols: 2, spill: 1, results: results),
                     Workbook.ArrayCopy(row: 0, col: 0), Workbook.ArrayCopy(row: 3, col: 0, results: [[.text("")]])] {
            let data = try JSONSerialization.data(withJSONObject: ["arrays": [copy.plist]])
            let back = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let list = try XCTUnwrap(back?["arrays"] as? [Any])
            XCTAssertEqual(Workbook.ArrayCopy(plist: list[0]), copy)
        }
        XCTAssertEqual(Workbook.ArrayCopy.decode(Workbook.ArrayCopy.encode(.number(.nan))).number?.isNaN, true)
        XCTAssertNil(Workbook.ArrayCopy(plist: [0, 0, 0]))
        XCTAssertNil(Workbook.ArrayCopy(plist: ["at": [0, -1], "reach": [0, 0]]))
        XCTAssertNil(Workbook.ArrayCopy(plist: ["at": [0, 0], "reach": [1, 0], "results": [[["n", "1"]]]]))  // one row short
    }

    // MARK: A cut that can't be moved

    func testACutPastedLaterOrElsewhereKeepsTheResultsItShowed() throws {
        // FILTER isn't worked out here, so the range shows the file's 4 and 6. Cut, then pasted after another
        // change or into another window, nothing about the formula has changed: it still shows them.
        let spill = "<row r=\"5\"><c r=\"C5\" cm=\"1\"><f t=\"array\" ref=\"C5:C6\">_xlfn._xlws.FILTER(A1:A3,B1:B3&gt;3)</f><v>4</v></c></row>"
            + "<row r=\"6\"><c r=\"C6\"><v>6</v></c></row>"
        func pasteCut(into other: Workbook?, sameWorkbook: Bool) throws -> Workbook {
            let w = try book(spill)
            let cut = w.copiedCells(sheet: 1, r("C5:C6"))
            XCTAssertEqual(cut.arrays, [Workbook.ArrayCopy(row: 0, col: 0, rows: 1, cols: 0, spill: 1, results: [[.number(4)], [.number(6)]])])
            w.setInputs(sheet: 1, [a("C5"): "", a("C6"): ""])
            w.setInput(sheet: 1, a("H1"), "something else")  // the cut can't be moved any more
            var arrays = cut.arrays[0]
            if !sameWorkbook { arrays.spill = nil }
            let target = other ?? w
            target.paste(sheet: 1, [a("F8"): Workbook.movedInput(cut.cells[0][0], block: r("C5:C6"), rows: 3, cols: 3), a("F9"): cut.cells[1][0]],
                         arrays: [a("F8"): arrays], cut: true)
            return target
        }
        let same = try pasteCut(into: nil, sameWorkbook: true)
        XCTAssertEqual(values(same, "F8:F9"), numbers(4, 6))
        XCTAssertTrue(try sheet2(same).contains("<c r=\"F8\" cm=\"1\"><f t=\"array\" ref=\"F8:F9\">_xlfn._xlws.FILTER(A1:A3,B1:B3&gt;3)</f><v>4</v></c>"))
        XCTAssertEqual(values(try reopened(same), "F8:F9"), numbers(4, 6))

        let other = try pasteCut(into: try book(""), sameWorkbook: false)
        XCTAssertEqual(values(other, "F8:F9"), numbers(4, 6))
        XCTAssertTrue(try sheet2(other).contains("<c r=\"F8\"><f t=\"array\" ref=\"F8:F9\">"))
        XCTAssertEqual(values(try reopened(other), "F8:F9"), numbers(4, 6))

        // A copy is another formula, so it's worked out, and this one can't be.
        let w = try book(spill)
        copyPaste(w, "C5:C6", to: "F8")
        XCTAssertEqual(w.value(sheet: 1, a("F8")), .error("#NAME?"))
        XCTAssertEqual(values(w, "C5:C6"), numbers(4, 6))
    }

    // MARK: An array formula that was edited

    func testAnEditedArrayFormulaIsWorkedOutWhereverItGoes() throws {
        // NOTYET isn't a function here, so the formula keeps the file's 7 and 8 until it's edited.
        let w = try book("<row r=\"5\"><c r=\"D5\"><f t=\"array\" ref=\"D5:D6\">NOTYET(A1:A2)</f><v>7</v></c></row>"
            + "<row r=\"6\"><c r=\"D6\"><v>8</v></c></row>")
        XCTAssertEqual(values(w, "D5:D6"), numbers(7, 8))
        w.setInput(sheet: 1, a("D5"), "=A1:A2*B1:B2")
        XCTAssertEqual(values(w, "D5:D6"), numbers(6, 20))  // the whole range, not 6 and the file's 8
        XCTAssertEqual(w.shownInput(sheet: 1, a("D6")), "20")
        cutPaste(w, "D5:D6", to: "F8")
        XCTAssertEqual(values(w, "F8:F9"), numbers(6, 20))  // not the 7 that belonged to NOTYET
        let again = try reopened(w)
        XCTAssertEqual(values(again, "F8:F9"), numbers(6, 20))
        XCTAssertEqual(again.sheets[1].xlsx?.cells[a("F8")]?.arrayLive, true)
    }

    // MARK: Columns

    func testAColumnInsertedInsideAnArrayRangeBreaksItUp() throws {
        let across = "<row r=\"5\"><c r=\"D5\"><f t=\"array\" ref=\"D5:E5\">$A$1:$B$1*2</f><v>4</v></c><c r=\"E5\"><v>6</v></c></row>"
        let w = try book(across)
        w.setInput(sheet: 1, a("B1"), "10")
        XCTAssertEqual(values(w, "D5:E5"), numbers(4, 20))
        w.insertColumns(sheet: 1, at: 4, count: 1)  // between D and E
        XCTAssertEqual(values(w, "D5:F5"), [.number(4), .empty, .number(20)])
        XCTAssertTrue(try sheet2(w).contains("<c r=\"D5\"><f t=\"array\" ref=\"D5\">$A$1:$B$1*2</f><v>4</v></c>"))
        XCTAssertEqual(values(try reopened(w), "D5:F5"), [.number(4), .empty, .number(20)])

        // Before the range, it moves whole.
        let whole = try book(across)
        whole.insertColumns(sheet: 1, at: 3, count: 1)
        whole.setInput(sheet: 1, a("B1"), "10")
        XCTAssertEqual(values(whole, "E5:F5"), numbers(4, 20))
        XCTAssertTrue(try sheet2(whole).contains("<f t=\"array\" ref=\"E5:F5\">$A$1:$B$1*2</f>"))

        // Its first column deleted, the cell that's left keeps its result.
        let cut = try book(across)
        cut.setInput(sheet: 1, a("B1"), "10")
        cut.deleteColumns(sheet: 1, at: 3, count: 1)
        XCTAssertEqual(cut.value(sheet: 1, a("D5")), .number(20))
    }

    // MARK: Typing the number the file had

    func testTheNumberTheFileHadCanBeTypedBackIntoACellOfAnArrayRange() throws {
        let w = try book(range)
        w.setInput(sheet: 1, a("A2"), "10")  // D6 shows 50 and still holds the file's 20
        w.setInput(sheet: 1, a("D6"), "20")
        XCTAssertEqual(values(w, "D5:D7"), numbers(6, 20, 42))
        XCTAssertEqual(w.shownInput(sheet: 1, a("D6")), "20")
        w.setInput(sheet: 1, a("A3"), "10")
        XCTAssertEqual(values(w, "D5:D7"), numbers(6, 20, 42))  // typing in the range broke it up
        XCTAssertTrue(try sheet2(w).contains("<f t=\"array\" ref=\"D5\">"))
        XCTAssertEqual(values(try reopened(w), "D5:D7"), numbers(6, 20, 42))
    }

    // MARK: A range with an empty result in it

    func testACopiedRangeWithAnEmptyResultIsPastedAsItsFormulaAndValues() throws {
        let w = try book("<row r=\"5\"><c r=\"D5\"><f t=\"array\" ref=\"D5:D7\">IF($A$1:$A$3&gt;1,$A$1:$A$3,\"\")</f><v>2</v></c></row>"
            + "<row r=\"6\"><c r=\"D6\"><v>4</v></c></row><row r=\"7\"><c r=\"D7\"><v>6</v></c></row>")
        w.setInput(sheet: 1, a("A2"), "1")
        XCTAssertEqual(values(w, "D5:D7"), [.number(2), .text(""), .number(6)])
        copyPaste(w, "D5:D7", to: "F5")
        // F6 is empty, and an empty cell can't show a later result. So the copy isn't one range that Excel
        // would fill and Lean Sheets wouldn't: it's the formula in F5 and a plain 6 in F7.
        w.setInput(sheet: 1, a("A2"), "4")
        XCTAssertEqual(values(w, "D5:D7"), numbers(2, 4, 6))
        XCTAssertEqual(values(w, "F5:F7"), [.number(2), .empty, .number(6)])
        XCTAssertTrue(try sheet2(w).contains("<f t=\"array\" ref=\"F5\">"))
        XCTAssertEqual(values(try reopened(w), "F5:F7"), [.number(2), .empty, .number(6)])
    }

    func testACutRangeThatKeepsTheFileResultsMovesWholeWithABlankCell() throws {
        // D6 is "" in the file, so the array keeps the file's results; it still moves as one range.
        let w = try book("<row r=\"5\"><c r=\"D5\" cm=\"1\"><f t=\"array\" ref=\"D5:D7\">NOTYET(A1:A3)</f><v>7</v></c></row>"
            + "<row r=\"6\"><c r=\"D6\" t=\"str\"><v></v></c></row><row r=\"7\"><c r=\"D7\"><v>9</v></c></row>")
        cutPaste(w, "D5:D7", to: "F8")
        XCTAssertEqual(values(w, "F8:F10"), [.number(7), .empty, .number(9)])
        XCTAssertTrue(try sheet2(w).contains("<c r=\"F8\" cm=\"1\"><f t=\"array\" ref=\"F8:F10\">NOTYET(A1:A3)</f><v>7</v></c>"))
        XCTAssertEqual(values(try reopened(w), "F8:F10"), [.number(7), .empty, .number(9)])
    }
}
