import XCTest
@testable import SheetCore

/// Formulas whose result fills several cells: UNIQUE, FILTER, SORT, TRANSPOSE, SEQUENCE and TEXTSPLIT.
final class SpillTests: XCTestCase {
    func a(_ s: String) -> CellAddress { CellAddress(s)! }

    func csv(_ rows: [[String]]) -> Workbook {
        Workbook(sheets: [Sheet(name: "Sheet1", rows: rows)], format: .csv(CSVFormat()))
    }

    /// What a block of cells shows, row by row.
    func shown(_ book: Workbook, _ range: String, sheet: Int = 0) -> [[String]] {
        let p = range.split(separator: ":")
        let r = CellRange(CellAddress(p[0])!, CellAddress(p[p.count - 1])!)
        return r.rows.map { row in r.cols.map { book.display(sheet: sheet, CellAddress(row: row, col: $0)).text } }
    }

    let fruit = [["pear", "3"], ["apple", "5"], ["Pear", "1"], ["plum", "5"], ["apple", "5"]]

    func testUniqueFillsTheCellsBelowAndGrowsWithTheData() {
        let book = csv(fruit + [[], ["", "", "", "=UNIQUE(A1:A9)"]])
        XCTAssertEqual(shown(book, "D7:D11"), [["pear"], ["apple"], ["plum"], ["0"], [""]])  // case is ignored; blank cells read as 0
        XCTAssertEqual(book.spillRange(sheet: 0, a("D7")), CellRange(a("D7"), a("D10")))
        XCTAssertEqual(book.input(sheet: 0, a("D8")), "")  // only the formula's own cell holds anything
        book.setInput(sheet: 0, a("A6"), "kiwi")
        XCTAssertEqual(shown(book, "D7:D11"), [["pear"], ["apple"], ["plum"], ["kiwi"], ["0"]])
        // Other formulas read the filled cells like any others.
        book.setInput(sheet: 0, a("F1"), "=COUNTA(D7:D20)")
        XCTAssertEqual(book.value(sheet: 0, a("F1")), .number(5))
        XCTAssertEqual(book.usedSize(sheet: 0).rows, 11)
    }

    func testSomethingInTheWayBlocksTheWholeResult() {
        let book = csv(fruit)
        book.setInput(sheet: 0, a("D1"), "=UNIQUE(A1:A5)")
        XCTAssertEqual(shown(book, "D1:D3"), [["pear"], ["apple"], ["plum"]])
        book.setInput(sheet: 0, a("D2"), "mine")
        XCTAssertEqual(shown(book, "D1:D3"), [["#SPILL!"], ["mine"], [""]])
        XCTAssertNil(book.spillRange(sheet: 0, a("D1")))
        book.setInput(sheet: 0, a("D2"), "")
        XCTAssertEqual(shown(book, "D1:D3"), [["pear"], ["apple"], ["plum"]])
        // Two formulas can't fill the same cell: the one further down the sheet gives way.
        book.setInput(sheet: 0, a("C2"), "=SEQUENCE(1,3)")
        XCTAssertEqual(shown(book, "C1:E3"), [["", "pear", ""], ["#SPILL!", "apple", ""], ["", "plum", ""]])
    }

    func testFilterSortAndFriends() {
        let book = csv(fruit)
        book.setInput(sheet: 0, a("D1"), "=FILTER(A1:B5,B1:B5>3)")
        XCTAssertEqual(shown(book, "D1:E4"), [["apple", "5"], ["plum", "5"], ["apple", "5"], ["", ""]])
        book.setInput(sheet: 0, a("D1"), "=FILTER(A1:B5,B1:B5>9)")
        XCTAssertEqual(shown(book, "D1:E1"), [["#CALC!", ""]])
        book.setInput(sheet: 0, a("D1"), "=FILTER(A1:B5,B1:B5>9,\"none\")")
        XCTAssertEqual(shown(book, "D1:E1"), [["none", ""]])
        book.setInput(sheet: 0, a("D1"), "=FILTER(A1:B5,B1:B3>3)")
        XCTAssertEqual(shown(book, "D1:D1"), [["#VALUE!"]])  // conditions for three rows, five rows of data

        book.setInput(sheet: 0, a("D1"), "=SORT(A1:B5,2,-1)")
        XCTAssertEqual(shown(book, "D1:E5"), [["apple", "5"], ["plum", "5"], ["apple", "5"], ["pear", "3"], ["Pear", "1"]])  // ties keep their order
        book.setInput(sheet: 0, a("D1"), "=SORT(UNIQUE(A1:A5))")
        XCTAssertEqual(shown(book, "D1:D4"), [["apple"], ["pear"], ["plum"], [""]])
        book.setInput(sheet: 0, a("D1"), "=UNIQUE(A1:A5,,TRUE)")
        XCTAssertEqual(shown(book, "D1:D2"), [["plum"], [""]])  // the only one that appears once

        book.setInput(sheet: 0, a("D1"), "=TRANSPOSE(A1:B2)")
        XCTAssertEqual(shown(book, "D1:E2"), [["pear", "apple"], ["3", "5"]])
        book.setInput(sheet: 0, a("D1"), "=SEQUENCE(2,3,10,5)")
        XCTAssertEqual(shown(book, "D1:F2"), [["10", "15", "20"], ["25", "30", "35"]])
        book.setInput(sheet: 0, a("D1"), "=TEXTSPLIT(\"a-b;c\",\"-\",\";\")")
        XCTAssertEqual(shown(book, "D1:E2"), [["a", "b"], ["c", "#N/A"]])
    }

    func testInsideAnotherFunctionTheBlockIsJustAnArgument() {
        let book = csv(fruit)
        book.setInput(sheet: 0, a("D1"), "=SUM(SEQUENCE(4))")
        XCTAssertEqual(book.value(sheet: 0, a("D1")), .number(10))
        XCTAssertNil(book.spilledValue(sheet: 0, a("D2")))
        book.setInput(sheet: 0, a("D1"), "=ROWS(UNIQUE(A1:A5))")
        XCTAssertEqual(book.value(sheet: 0, a("D1")), .number(3))
        book.setInput(sheet: 0, a("D1"), "=INDEX(SORT(B1:B5),1)")
        XCTAssertEqual(book.value(sheet: 0, a("D1")), .number(1))
    }

    func testAFormulaThatReadsWhatItFillsOrIsTooBigGivesAnErrorAndNoMore() {
        let book = csv(fruit)
        book.setInput(sheet: 0, a("D1"), "=UNIQUE(D1:D9)")
        XCTAssertEqual(shown(book, "D1:D1"), [["#CIRC!"]])
        book.setInput(sheet: 0, a("D1"), "=SORT(D:D)")
        XCTAssertEqual(shown(book, "D1:D1"), [["#CIRC!"]])
        book.setInput(sheet: 0, a("D1"), "=SEQUENCE(1048576,16384)")
        XCTAssertEqual(shown(book, "D1:D2"), [["#NUM!"], [""]])
        book.setInput(sheet: 0, a("D1"), "=SEQUENCE(5,20000)")
        XCTAssertEqual(shown(book, "D1:D2"), [["#SPILL!"], [""]])  // it would run off the edge of the sheet
        // One that reads what another fills settles on the second pass.
        book.setInput(sheet: 0, a("D1"), "=UNIQUE(A1:A5)")
        book.setInput(sheet: 0, a("F1"), "=SORT(D1:D3)")
        XCTAssertEqual(shown(book, "F1:F3"), [["apple"], ["pear"], ["plum"]])
    }

    func testFindCopyAndRowsMovingAllSeeWhatIsFilled() {
        let book = csv(fruit)
        book.setInput(sheet: 0, a("D1"), "=UNIQUE(A1:A5)")
        XCTAssertEqual(book.allMatches(sheet: 0, "plum"), [a("D3"), a("A4")])  // row 3 comes before row 4
        XCTAssertEqual(book.shownInput(sheet: 0, a("D3")), "plum")
        // Copied with its formula, a result goes as the formula alone; copied without, as what it shows.
        XCTAssertEqual(book.copiedCells(sheet: 0, CellRange(a("D1"), a("D3"))).cells, [["=UNIQUE(A1:A5)"], [""], [""]])
        XCTAssertEqual(book.copiedCells(sheet: 0, CellRange(a("D2"), a("D3"))).cells, [["apple"], ["plum"]])
        book.insertRows(sheet: 0, at: 0, count: 2)
        XCTAssertEqual(book.input(sheet: 0, a("D3")), "=UNIQUE(A3:A7)")
        XCTAssertEqual(shown(book, "D3:D5"), [["pear"], ["apple"], ["plum"]])
    }

    // MARK: In an Excel file

    func parts(_ data: Data) throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try Zip.read(data).map { ($0.name, String(decoding: $0.data, as: UTF8.self)) })
    }

    /// A new workbook with the fruit in A1:A5 and =UNIQUE(A1:A9) in C1.
    func workbook() -> Workbook {
        let book = Workbook.blank()
        var inputs: [CellAddress: String] = [a("C1"): "=UNIQUE(A1:A9)"]
        for (i, row) in fruit.enumerated() { inputs[CellAddress(row: i, col: 0)] = row[0] }
        book.setInputs(sheet: 0, inputs)
        return book
    }

    func testItIsSavedTheWayExcelMarksAFormulaThatSpills() throws {
        let saved = try parts(workbook().xlsxData())
        let sheet = try XCTUnwrap(saved["xl/worksheets/sheet1.xml"])
        // The formula with the mark and the range it fills, then what each cell of the range shows.
        XCTAssertTrue(sheet.contains("<c r=\"C1\" t=\"str\" cm=\"1\"><f t=\"array\" ref=\"C1:C4\">_xlfn.UNIQUE(A1:A9)</f><v>pear</v></c>"), sheet)
        XCTAssertTrue(sheet.contains("<c r=\"C2\" t=\"str\"><v>apple</v></c>"), sheet)
        XCTAssertTrue(sheet.contains("<c r=\"C4\"><v>0</v></c>"), sheet)
        // And the part that says what the mark means, listed where a package lists its parts.
        XCTAssertEqual(saved["xl/metadata.xml"], XLSXWriter.metadataXML)
        XCTAssertTrue(saved["[Content_Types].xml"]?.contains("<Override PartName=\"/xl/metadata.xml\" ContentType=\"\(XLSXWriter.metadataType)\"/>") == true)
        XCTAssertTrue(saved["xl/_rels/workbook.xml.rels"]?.contains("Type=\"\(XLSXWriter.metadataRelation)\" Target=\"metadata.xml\"/>") == true)
        // A workbook with no such formula gets none of it.
        XCTAssertNil(try parts(Workbook.blank().xlsxData())["xl/metadata.xml"])
    }

    func testReopenedItStillGrowsAndIsWrittenBackByteForByte() throws {
        let first = try workbook().xlsxData()
        let book = try Workbook.open(xlsx: first)
        XCTAssertEqual(book.input(sheet: 0, a("C2")), "")  // taken up as a formula that spills, not a fixed range
        XCTAssertEqual(shown(book, "C1:C5"), [["pear"], ["apple"], ["plum"], ["0"], [""]])
        XCTAssertEqual(try book.xlsxData(), first)
        book.setInput(sheet: 0, a("A6"), "kiwi")
        XCTAssertEqual(shown(book, "C1:C5"), [["pear"], ["apple"], ["plum"], ["kiwi"], ["0"]])
        // Saved again, the range has grown with it and the part isn't added twice.
        let second = try parts(book.xlsxData())
        XCTAssertTrue(second["xl/worksheets/sheet1.xml"]?.contains("<f t=\"array\" ref=\"C1:C5\">_xlfn.UNIQUE(A1:A9)</f>") == true)
        XCTAssertEqual(second["[Content_Types].xml"]?.components(separatedBy: "/xl/metadata.xml").count, 2)
        let again = try Workbook.open(xlsx: book.xlsxData())
        XCTAssertEqual(shown(again, "C1:C5"), [["pear"], ["apple"], ["plum"], ["kiwi"], ["0"]])
    }

    func testABlockedOneIsSavedAsItsOwnCellAndComesBackBlocked() throws {
        let book = workbook()
        book.setInput(sheet: 0, a("C3"), "mine")
        let sheet = try XCTUnwrap(try parts(book.xlsxData())["xl/worksheets/sheet1.xml"])
        XCTAssertTrue(sheet.contains("<c r=\"C1\" cm=\"1\"><f t=\"array\" ref=\"C1\">_xlfn.UNIQUE(A1:A9)</f></c>"), sheet)
        let again = try Workbook.open(xlsx: book.xlsxData())
        XCTAssertEqual(shown(again, "C1:C3"), [["#SPILL!"], [""], ["mine"]])
        again.setInput(sheet: 0, a("C3"), "")
        XCTAssertEqual(shown(again, "C1:C3"), [["pear"], ["apple"], ["plum"]])
    }

    /// A formula that spills in a file Lean Sheets wouldn't write the same way keeps the file's fixed range,
    /// so that file still comes back byte for byte.
    func testAFileItWouldWriteDifferentlyIsLeftAsItIs() throws {
        let rows = "<row r=\"1\"><c r=\"A1\"><v>2</v></c><c r=\"B1\"><v>3</v></c></row>"
            + "<row r=\"2\"><c r=\"A2\"><v>4</v></c><c r=\"B2\"><v>5</v></c></row>"
            + "<row r=\"3\"><c r=\"A3\"><v>6</v></c><c r=\"B3\"><v>7</v></c></row>"
            + "<row r=\"5\"><c r=\"D5\" cm=\"1\"><f t=\"array\" ref=\"D5:D7\" aca=\"1\">_xlfn.UNIQUE(A1:A3)</f><v>2</v></c></row>"
            + "<row r=\"6\"><c r=\"D6\"><v>4</v></c></row><row r=\"7\"><c r=\"D7\"><v>6</v></c></row>"
        let data = XLSXTests.fixture(sheet2: rows)
        let book = try Workbook.open(xlsx: data)
        XCTAssertEqual(book.value(sheet: 1, a("D6")), .number(4))
        XCTAssertEqual(try Zip.read(book.xlsxData()).first { $0.name == "xl/worksheets/sheet2.xml" }?.data,
                       try Zip.read(data).first { $0.name == "xl/worksheets/sheet2.xml" }?.data)
    }

    func testAWorkbookSavedAsCSVTakesWhatIsFilledAlong() {
        let book = workbook()
        // The last row may carry empty fields after its one value; what's compared is what the rows hold.
        let rows = CSV.parse(book.csvData(sheet: 0)).rows.map { row in Array(row.prefix((row.lastIndex { !$0.isEmpty } ?? -1) + 1)) }
        XCTAssertEqual(rows, [["pear", "", "pear"], ["apple", "", "apple"], ["Pear", "", "plum"], ["plum", "", "0"], ["apple"]])
    }

    // MARK: Order, results that move, and many at once

    /// The cells a formula fills are settled before any other formula is worked out. Settled from inside
    /// another formula, the spilling one couldn't read that formula and looked as if it read itself.
    func testWhicheverCellIsShownFirstNothingReadsItself() {
        for first in ["A1", "D1", "C1", "E1", "A2"] {
            let book = csv([["=B1+1", "", "=SUM(B:B)"], ["=B2+1"]])
            book.setInput(sheet: 0, a("D1"), "=UNIQUE(A1:A2)")
            book.setInput(sheet: 0, a("E1"), "=SORT(C1:C2)")
            _ = book.display(sheet: 0, a(first))
            XCTAssertEqual(shown(book, "A1:E2"), [["1", "", "0", "1", "0"], ["1", "", "", "", "0"]], "showing \(first) first")
        }
    }

    func testAResultThatIsDifferentEveryTimeStillSpillsWhenReopened() throws {
        let book = Workbook.blank()
        book.setInput(sheet: 0, a("C1"), "=SEQUENCE(3)*RAND()")
        let again = try Workbook.open(xlsx: book.xlsxData())
        XCTAssertEqual(again.input(sheet: 0, a("C2")), "")
        XCTAssertEqual(again.spillRange(sheet: 0, a("C1")), CellRange(a("C1"), a("C3")))
        // And one whose answer has moved since it was saved, as a list filtered by today's date will have.
        let data = workbook()
        data.setInput(sheet: 0, a("B1"), "1")
        data.setInput(sheet: 0, a("E1"), "=FILTER(A1:A5,A1:A5<>\"plum\")")
        let saved = try data.xlsxData()
        let later = try Workbook.open(xlsx: saved)
        XCTAssertEqual(try later.xlsxData(), saved)
        later.setInput(sheet: 0, a("A2"), "plum")
        XCTAssertEqual(shown(later, "E1:E4"), [["pear"], ["Pear"], ["apple"], [""]])
    }

    func testAReferenceToAWholeResultIsACleanError() {
        let book = csv(fruit)
        book.setInput(sheet: 0, a("D1"), "=UNIQUE(A1:A5)")
        book.setInput(sheet: 0, a("F1"), "=COUNTA(D1#)")
        guard case .error = book.value(sheet: 0, a("F1")) else { return XCTFail("\(book.value(sheet: 0, a("F1")))") }
    }

    func testThousandsOfThemOpenAndSaveQuickly() throws {
        let book = Workbook.blank()
        var inputs: [CellAddress: String] = [:]
        for r in 0..<3000 {
            inputs[CellAddress(row: r, col: 0)] = "a\(r)-b\(r)-c"
            inputs[CellAddress(row: r, col: 1)] = "=TEXTSPLIT(A\(r + 1),\"-\")"
        }
        book.setInputs(sheet: 0, inputs)
        let started = Date()
        let saved = try book.xlsxData()
        let again = try Workbook.open(xlsx: saved)
        XCTAssertEqual(shown(again, "B3000:D3000"), [["a2999", "b2999", "c"]])
        XCTAssertEqual(again.input(sheet: 0, a("C3000")), "")
        XCTAssertEqual(try again.xlsxData(), saved)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }
}
