import XCTest
@testable import SheetCore

/// Tests for the problems the third release review found.
final class ReviewFix3Tests: XCTestCase {
    func a(_ s: String) -> CellAddress { CellAddress(s)! }

    /// Rows 1-3: A = 2,4,6 and B = 3,5,7, then `more`.
    func book(_ more: String) throws -> Workbook {
        try Workbook.open(xlsx: XLSXTests.fixture(sheet2: """
        <row r="1"><c r="A1"><v>2</v></c><c r="B1"><v>3</v></c></row>\
        <row r="2"><c r="A2"><v>4</v></c><c r="B2"><v>5</v></c></row>\
        <row r="3"><c r="A3"><v>6</v></c><c r="B3"><v>7</v></c></row>\
        \(more)
        """))
    }

    func sheet2(_ book: Workbook) throws -> String {
        String(decoding: try Zip.read(book.xlsxData()).first { $0.name == "xl/worksheets/sheet2.xml" }!.data, as: UTF8.self)
    }

    /// Cuts `block` on the second sheet (clearing it, as the app does) and pastes it at `to`.
    func cutPaste(_ w: Workbook, _ block: String, to: String) {
        let p = block.split(separator: ":")
        let r = CellRange(CellAddress(p[0])!, CellAddress(p[p.count - 1])!)
        let cut = w.copiedCells(sheet: 1, r, cut: true)
        var clear: [CellAddress: String] = [:]
        for row in r.rows { for c in r.cols { clear[CellAddress(row: row, col: c)] = "" } }
        w.setInputs(sheet: 1, clear)
        w.moveCells(cut.cells, arrays: cut.arrays, from: r, sheet: 1, to: a(to), sheet: 1)
    }

    // MARK: Saving array formulas

    func testAnUntouchedArrayFormulaIsSavedAsItWas() throws {
        // One Lean Sheets works out itself, and a spilling SORTBY it doesn't. cm marks a formula that spills.
        let live = "<c r=\"A5\" cm=\"1\"><f t=\"array\" aca=\"1\" ref=\"A5\" ca=\"1\">SUM(A1:A3*B1:B3)</f><v>68</v></c>"
        let spill = "<c r=\"C5\" cm=\"1\"><f t=\"array\" ref=\"C5:C6\">_xlfn.SORTBY(A1:A3,B1:B3&gt;3)</f><v>4</v></c>"
        let w = try book("<row r=\"5\">\(live)\(spill)</row><row r=\"6\"><c r=\"C6\"><v>6</v></c></row>")
        XCTAssertEqual(w.value(sheet: 1, a("A5")), .number(68))
        w.setInput(sheet: 1, a("E1"), "an edit somewhere else")
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains(live), xml)
        XCTAssertTrue(xml.contains(spill), xml)
    }

    func testARewrittenFormulaKeepsWhatExcelNotedOnIt() throws {
        // ca and aca say the formula is always recalculated. Inserting a row moves both formulas' references,
        // so both are written again.
        let w = try book("<row r=\"5\"><c r=\"A5\"><f t=\"array\" aca=\"1\" ref=\"A5\" ca=\"1\">SUM(A1:A3*B1:B3)</f><v>68</v></c>"
            + "<c r=\"B5\"><f ca=\"1\">A1+A2</f><v>6</v></c></row>")
        w.insertRows(sheet: 1, at: 0, count: 1)
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<c r=\"A6\"><f t=\"array\" ref=\"A6\" aca=\"1\" ca=\"1\">SUM(A2:A4*B2:B4)</f><v>68</v></c>"), xml)
        XCTAssertTrue(xml.contains("<c r=\"B6\"><f ca=\"1\">A2+A3</f><v>6</v></c>"), xml)
        // Nothing else on an <f> goes along: a data table's attributes don't belong on a formula typed over it.
        let table = try book("<row r=\"5\"><c r=\"E5\"><f t=\"dataTable\" ref=\"E5:E6\" dt2D=\"0\" dtr=\"0\" r1=\"A1\"/><v>3</v></c></row>")
        table.setInput(sheet: 1, a("E5"), "=A1*2")
        XCTAssertTrue(try sheet2(table).contains("<c r=\"E5\"><f>A1*2</f><v>4</v></c>"))
    }

    func testAResultThatDiffersOnlyInItsLastDigitsIsNotAChange() throws {
        // 0.1 + 0.2 + 0.3 is 0.6000000000000001 here; the file says 0.6. Close enough to work out live, and
        // close enough to leave the file's cell alone. The same goes for an ordinary formula.
        let array = "<c r=\"C1\"><f t=\"array\" ref=\"C1\" ca=\"1\">SUM(A1:A3*1)</f><v>0.6</v></c>"
        let plain = "<c r=\"D1\"><f ca=\"1\">A1+A2+A3</f><v>0.6</v></c>"
        let w = try Workbook.open(xlsx: XLSXTests.fixture(sheet2: "<row r=\"1\"><c r=\"A1\"><v>0.1</v></c>\(array)\(plain)</row>"
            + "<row r=\"2\"><c r=\"A2\"><v>0.2</v></c></row><row r=\"3\"><c r=\"A3\"><v>0.3</v></c></row>"))
        XCTAssertTrue(w.sheets[1].xlsx!.cells[a("C1")]!.arrayLive)
        XCTAssertNotEqual(w.value(sheet: 1, a("C1")), .number(0.6))
        w.setInput(sheet: 1, a("F1"), "an edit somewhere else")
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains(array), xml)
        XCTAssertTrue(xml.contains(plain), xml)
    }

    func testARewrittenArrayFormulaKeepsItsSpillMarkAndPrefix() throws {
        let w = try book("<row r=\"5\"><c r=\"C5\" cm=\"1\"><f t=\"array\" ref=\"C5:C6\">_xlfn.SORTBY(A1:A3,B1:B3&gt;3)</f><v>4</v></c></row>"
            + "<row r=\"6\"><c r=\"C6\"><v>6</v></c></row>")
        w.insertRows(sheet: 1, at: 3, count: 1)
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<c r=\"C6\" cm=\"1\"><f t=\"array\" ref=\"C6:C7\">_xlfn.SORTBY(A1:A3,B1:B3&gt;3)</f><v>4</v></c>"), xml)
    }

    func testTwoArrayFormulasThatSwapRowsAreWrittenFresh() throws {
        // Same text in both rows, so only the file's own XML tells them apart: each names its own cell.
        let w = try book("<row r=\"5\"><c r=\"A5\"><v>2</v></c><c r=\"B5\"><f t=\"array\" ref=\"B5\">SUM($A$1:$A$3*$B$1:$B$3)</f><v>68</v></c></row>"
            + "<row r=\"6\"><c r=\"A6\"><v>1</v></c><c r=\"B6\"><f t=\"array\" ref=\"B6\">SUM($A$1:$A$3*$B$1:$B$3)</f><v>68</v></c></row>")
        w.sortRows(sheet: 1, rows: 4..<6, by: 0, ascending: true)
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<c r=\"B5\"><f t=\"array\" ref=\"B5\">"), xml)
        XCTAssertTrue(xml.contains("<c r=\"B6\"><f t=\"array\" ref=\"B6\">"), xml)
    }

    // MARK: Function prefixes

    func testAFunctionKeepsThePrefixTheFileGaveIt() throws {
        // LET isn't a function Lean Sheets knows, so the file's result is kept; SORT takes two prefixes.
        let w = try book("<row r=\"5\"><c r=\"A5\"><f>_xlfn.XMATCH(A1,A1:A3)+_xlfn.LET(_xlpm.x,A1,_xlpm.x*2)+SUM(_xlfn._xlws.SORT(A1:A3))</f><v>17</v></c></row>")
        XCTAssertEqual(w.input(sheet: 1, a("A5")), "=XMATCH(A1,A1:A3)+LET(_xlpm.x,A1,_xlpm.x*2)+SUM(SORT(A1:A3))")
        XCTAssertEqual(w.value(sheet: 1, a("A5")), .number(17))
        w.insertRows(sheet: 1, at: 0, count: 1)  // the references move, so the formula is written again
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<f>_xlfn.XMATCH(A2,A2:A4)+_xlfn.LET(_xlpm.x,A2,_xlpm.x*2)+SUM(_xlfn._xlws.SORT(A2:A4))</f>"), xml)
    }

    func testTypedSortAndFilterGetBothPrefixes() {
        XCTAssertEqual(Formula.toFile("SORT(A1:A3)+FILTER(A1:A3,B1:B3)+UNIQUE(A1:A3)"),
                       "_xlfn._xlws.SORT(A1:A3)+_xlfn._xlws.FILTER(A1:A3,B1:B3)+_xlfn.UNIQUE(A1:A3)")
        XCTAssertEqual(Formula.toFile("_xlfn.CONCAT(A1)"), "_xlfn.CONCAT(A1)")
    }

    // MARK: Moving array formulas

    func testACutArrayFormulaIsStillOneWhereItLands() throws {
        let w = try book("<row r=\"5\"><c r=\"A5\" cm=\"1\"><f t=\"array\" ref=\"A5\">SUM(A1:A3*B1:B3)</f><v>68</v></c>"
            + "<c r=\"B5\"><f>A5+1</f><v>69</v></c></row>")
        cutPaste(w, "A5", to: "D8")
        XCTAssertEqual(w.input(sheet: 1, a("D8")), "=SUM(A1:A3*B1:B3)")
        XCTAssertEqual(w.value(sheet: 1, a("D8")), .number(68))   // 6 if it became an ordinary formula
        XCTAssertEqual(w.value(sheet: 1, a("B5")), .number(69))
        w.setInput(sheet: 1, a("A1"), "10")
        XCTAssertEqual(w.value(sheet: 1, a("D8")), .number(92))
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<c r=\"D8\" cm=\"1\"><f t=\"array\" ref=\"D8\">SUM(A1:A3*B1:B3)</f><v>92</v></c>"), xml)
        XCTAssertFalse(xml.contains("r=\"A5\""), xml)
    }

    func testAnArrayFormulaLeanSheetsCantWorkOutKeepsItsResultWhenCut() throws {
        let w = try book("<row r=\"5\"><c r=\"A5\"><f t=\"array\" ref=\"A5\">NOTYET(A1:A3)</f><v>7</v></c></row>")
        cutPaste(w, "A5", to: "A9")
        XCTAssertEqual(w.value(sheet: 1, a("A9")), .number(7))
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<c r=\"A9\"><f t=\"array\" ref=\"A9\">NOTYET(A1:A3)</f><v>7</v></c>"), xml)
    }

    func testAWholeArrayRangeMovesTogether() throws {
        let rows = "<row r=\"5\"><c r=\"D5\"><f t=\"array\" ref=\"D5:D7\">A1:A3*B1:B3</f><v>6</v></c></row>"
            + "<row r=\"6\"><c r=\"D6\"><v>20</v></c></row><row r=\"7\"><c r=\"D7\"><v>42</v></c></row>"
        let w = try book(rows)
        cutPaste(w, "D5:D7", to: "F1")
        w.setInput(sheet: 1, a("A2"), "10")
        XCTAssertEqual(w.value(sheet: 1, a("F1")), .number(6))
        XCTAssertEqual(w.value(sheet: 1, a("F2")), .number(50))
        XCTAssertEqual(w.value(sheet: 1, a("F3")), .number(42))
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<f t=\"array\" ref=\"F1:F3\">A1:A3*B1:B3</f><v>6</v>"), xml)
        XCTAssertTrue(xml.contains("<c r=\"F2\"><v>50</v></c>"), xml)

        // Cut without the rest of its range, the formula goes alone and the cells left behind keep their values.
        let part = try book(rows)
        cutPaste(part, "D5", to: "F1")
        XCTAssertEqual(part.value(sheet: 1, a("F1")), .number(6))
        XCTAssertEqual(part.value(sheet: 1, a("D6")), .number(20))
        XCTAssertTrue(try sheet2(part).contains("<f t=\"array\" ref=\"F1\">A1:A3*B1:B3</f><v>6</v>"))
    }

    // MARK: Array formulas over a range

    let range = "<row r=\"5\"><c r=\"D5\" cm=\"1\"><f t=\"array\" ref=\"D5:D7\">A1:A3*B1:B3</f><v>6</v></c></row>"
        + "<row r=\"6\"><c r=\"D6\"><v>20</v></c></row><row r=\"7\"><c r=\"D7\"><v>42</v></c></row>"

    func testASingleResultFillsItsWholeRange() throws {
        // Excel puts a single value in every cell of the range, and a single row in every row.
        let w = try book("<row r=\"5\"><c r=\"D5\"><f t=\"array\" ref=\"D5:D6\">SUM(A1:A3)</f><v>12</v></c></row>"
            + "<row r=\"6\"><c r=\"D6\"><v>12</v></c></row>")
        XCTAssertTrue(w.sheets[1].xlsx!.cells[a("D5")]!.arrayLive)
        w.setInput(sheet: 1, a("A1"), "10")
        XCTAssertEqual(w.value(sheet: 1, a("D6")), .number(20))
        XCTAssertEqual(Evaluator.element([[.number(1), .number(2)]], 3, 1), .number(2))
        XCTAssertEqual(Evaluator.element([[.number(1)], [.number(2)]], 1, 5), .number(2))
        XCTAssertEqual(Evaluator.element([[.number(1)], [.number(2)]], 2, 0), .error("#N/A"))
    }

    func testAnArrayWithABlankCellKeepsTheFileResultsAndTheBlankCell() throws {
        // D6 is "" in the file, so it has no input to show a later result in.
        let blank = "<c r=\"D6\" t=\"str\"><v></v></c>"
        let w = try book("<row r=\"5\"><c r=\"D5\"><f t=\"array\" ref=\"D5:D7\">IF(A1:A3&lt;&gt;4,A1:A3,\"\")</f><v>2</v></c></row>"
            + "<row r=\"6\">\(blank)</row><row r=\"7\"><c r=\"D7\"><v>6</v></c></row>")
        XCTAssertFalse(w.sheets[1].xlsx!.cells[a("D5")]!.arrayLive)
        w.setInput(sheet: 1, a("A2"), "5")
        XCTAssertEqual(w.value(sheet: 1, a("D7")), .number(6))
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains(blank), xml)
        XCTAssertTrue(xml.contains("<f t=\"array\" ref=\"D5:D7\">"), xml)
    }

    func testARowInsideAnArrayRangeCantBeDeleted() throws {
        // Excel refuses it too. Saved as D5:D7 with a row gone, the range would take in the 99 that moved up.
        let w = try book(range + "<row r=\"8\"><c r=\"D8\"><v>99</v></c></row>")
        let before = try sheet2(w)
        XCTAssertNotNil(w.deleteRows(sheet: 1, at: 5, count: 1))  // row 6, the middle of D5:D7
        XCTAssertEqual(try sheet2(w), before)
        // All its rows at once is fine.
        XCTAssertNil(w.deleteRows(sheet: 1, at: 4, count: 3))
        XCTAssertEqual(w.value(sheet: 1, a("D5")), .number(99))
        XCTAssertFalse(try sheet2(w).contains("t=\"array\""))
    }

    func testAnArrayRangeThatMovesWholeKeepsItsRange() throws {
        let w = try book(range)
        w.insertRows(sheet: 1, at: 3, count: 2)
        XCTAssertTrue(try sheet2(w).contains("<c r=\"D7\" cm=\"1\"><f t=\"array\" ref=\"D7:D9\">A1:A3*B1:B3</f><v>6</v></c>"))
    }

    func testPastingOverAnArrayFormulaReplacesIt() throws {
        let w = try book("<row r=\"5\"><c r=\"A5\"><f t=\"array\" ref=\"A5\">SUM(A1:A3*B1:B3)</f><v>68</v></c>"
            + "<c r=\"C5\"><f>A1:A3</f><v>2</v></c></row>")
        cutPaste(w, "C5", to: "A5")
        XCTAssertEqual(w.value(sheet: 1, a("A5")), .number(2))
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<c r=\"A5\"><f>A1:A3</f><v>2</v></c>"), xml)
    }

    // MARK: Opening a workbook full of array formulas

    func testAWorkbookWithTooMuchArrayWorkKeepsTheFileResults() throws {
        // 40 conditional sums over 40 rows: about 6,400 cells read and elements worked out.
        var rows = ""
        for r in 1...40 {
            rows += "<row r=\"\(r)\"><c r=\"A\(r)\"><v>\(r % 4)</v></c><c r=\"B\(r)\"><v>1</v></c>"
                + "<c r=\"C\(r)\"><f t=\"array\" ref=\"C\(r)\">SUM(IF($A$1:$A$40=A\(r),$B$1:$B$40))</f><v>10</v></c>"
                + "<c r=\"D\(r)\"><f>C\(r)+B\(r)</f><v>11</v></c></row>"
        }
        let data = XLSXTests.fixture(sheet2: rows)

        let light = try Workbook.open(xlsx: data)
        XCTAssertTrue(light.sheets[1].xlsx!.cells.values.filter(\.array).allSatisfy(\.arrayLive))
        light.setInput(sheet: 1, a("B1"), "5")
        XCTAssertEqual(light.value(sheet: 1, a("C5")), .number(14))

        // With less work allowed than they need, none is worked out, and nothing half-read is left behind.
        let heavy = try XLSXReader.read(data)
        heavy.checkArrayFormulas(work: 2000)
        XCTAssertFalse(heavy.sheets[1].xlsx!.cells.values.contains(where: \.arrayLive))
        for r in 1...40 {
            XCTAssertEqual(heavy.value(sheet: 1, a("C\(r)")), .number(10))
            XCTAssertEqual(heavy.value(sheet: 1, a("D\(r)")), .number(11))
        }
        heavy.setInput(sheet: 1, a("B1"), "5")
        XCTAssertEqual(heavy.value(sheet: 1, a("C5")), .number(10))
        XCTAssertEqual(heavy.value(sheet: 1, a("D1")), .number(15))
    }

    func testOpeningOnABackgroundThreadDoesNotOverflowItsStack() throws {
        // Documents are read on a background thread, whose stack is 512 KB. The array formula at the bottom
        // reads the end of a 5,000-row running total, which is worked out one row inside the next.
        let n = 5000
        var rows = "<row r=\"1\"><c r=\"A1\"><v>1</v></c><c r=\"B1\"><v>1</v></c></row>"
        for r in 2...n {
            rows += "<row r=\"\(r)\"><c r=\"A\(r)\"><v>1</v></c>"
                + "<c r=\"B\(r)\"><f>IF(A\(r)&gt;0,SUM(B\(r - 1):B\(r - 1))+A\(r),0)</f><v>\(r)</v></c></row>"
        }
        rows += "<row r=\"\(n + 1)\"><c r=\"C\(n + 1)\"><f t=\"array\" ref=\"C\(n + 1)\">MAX(B\(n - 2):B\(n)*1)</f><v>\(n)</v></c></row>"
        let data = XLSXTests.fixture(sheet2: rows)
        let opened = expectation(description: "opened")
        var live = false
        let thread = Thread {
            let w = try? Workbook.open(xlsx: data)
            live = w?.sheets[1].xlsx?.cells[CellAddress(row: n, col: 2)]?.arrayLive ?? false
            opened.fulfill()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        wait(for: [opened], timeout: 60)
        XCTAssertTrue(live)
    }

    func testADeepChainOnThisThreadStaysInsideItsStack() {
        // On Windows the main thread's stack is often 1 MB, not the Mac's 8 MB, and the Windows app evaluates on
        // its UI thread. A 5,000-row running total, each row inside the next, has to come out without
        // running off the end of it.
        let rows = [["1"]] + (1..<5000).map { ["=A\($0)+1"] }
        let w = Workbook(sheets: [Sheet(name: "Sheet1", rows: rows)], format: .csv(CSVFormat()))
        XCTAssertEqual(w.value(sheet: 0, CellAddress(row: 4999, col: 0)), .number(5000))
        XCTAssertGreaterThan(Workbook.stackBudget(), 0)
    }
}
