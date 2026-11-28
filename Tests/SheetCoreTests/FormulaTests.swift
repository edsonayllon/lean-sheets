import XCTest
@testable import SheetCore

final class FormulaTests: XCTestCase {
    func book(_ rows: [[String]], rich: Bool = false) -> Workbook {
        Workbook(sheets: [Sheet(name: "Sheet1", rows: rows)], format: rich ? .xlsx : .csv(CSVFormat()))
    }

    func eval(_ formula: String, _ rows: [[String]] = [], rich: Bool = false) -> CellValue {
        var r = rows
        r.append([formula])
        let b = book(r, rich: rich)
        return b.value(sheet: 0, CellAddress(row: r.count - 1, col: 0))
    }

    func testArithmeticAndPrecedence() {
        XCTAssertEqual(eval("=1+2*3"), .number(7))
        XCTAssertEqual(eval("=(1+2)*3"), .number(9))
        XCTAssertEqual(eval("=-2^2"), .number(4))
        XCTAssertEqual(eval("=2^3^2"), .number(64))  // left to right, like Excel
        XCTAssertEqual(eval("=50%"), .number(0.5))
        XCTAssertEqual(eval("=1/0"), .error("#DIV/0!"))
        XCTAssertEqual(eval("=\"a\"&\"b\"&1"), .text("ab1"))
        XCTAssertEqual(eval("=1<2"), .bool(true))
        XCTAssertEqual(eval("=\"B\"=\"b\""), .bool(true))
    }

    func testReferencesAndAggregates() {
        let rows = [["1", "2", "x"], ["3", "4", ""]]
        XCTAssertEqual(eval("=SUM(A1:B2)", rows), .number(10))
        XCTAssertEqual(eval("=SUM(B:B)", rows), .number(6))
        XCTAssertEqual(eval("=SUM(A:A)", rows), .error("#CIRC!"))  // the formula sits in column A
        XCTAssertEqual(eval("=AVERAGE(A1:B2)", rows), .number(2.5))
        XCTAssertEqual(eval("=COUNT(A1:C2)", rows), .number(4))
        XCTAssertEqual(eval("=COUNTA(A1:C2)", rows), .number(5))
        XCTAssertEqual(eval("=MAX(A1:B2)-MIN(A1:B2)", rows), .number(3))
        XCTAssertEqual(eval("=$A$1+B$1", rows), .number(3))
    }

    func testFunctions() {
        let rows = [["apple", "3"], ["pear", "5"], ["plum", "7"]]
        XCTAssertEqual(eval("=VLOOKUP(\"pear\",A1:B3,2,FALSE)", rows), .number(5))
        XCTAssertEqual(eval("=INDEX(B1:B3,MATCH(\"plum\",A1:A3,0))", rows), .number(7))
        XCTAssertEqual(eval("=SUMIF(B1:B3,\">4\")", rows), .number(12))
        XCTAssertEqual(eval("=COUNTIF(A1:A3,\"p*\")", rows), .number(2))
        XCTAssertEqual(eval("=SUMIFS(B1:B3,A1:A3,\"p*\",B1:B3,\"<7\")", rows), .number(5))
        XCTAssertEqual(eval("=IF(B1>2,\"big\",\"small\")", rows), .text("big"))
        XCTAssertEqual(eval("=IFERROR(1/0,\"none\")"), .text("none"))
        XCTAssertEqual(eval("=ROUND(2.675,2)"), .number(2.68))
        XCTAssertEqual(eval("=UPPER(LEFT(\"hello\",2))&LEN(\"abc\")"), .text("HE3"))
        XCTAssertEqual(eval("=TEXTJOIN(\"-\",TRUE,A1:A3)", rows), .text("apple-pear-plum"))
        XCTAssertEqual(eval("=TEXT(0.256,\"0.0%\")"), .text("25.6%"))
        XCTAssertEqual(eval("=YEAR(DATE(2026,11,27))"), .number(2026))
        XCTAssertEqual(eval("=XLOOKUP(\"plum\",A1:A3,B1:B3)", rows), .number(7))
    }

    func testCyclesAndUnknownFunctions() {
        let b = book([["=B1", "=A1"]])
        XCTAssertEqual(b.value(sheet: 0, CellAddress(row: 0, col: 0)), .error("#CIRC!"))
        XCTAssertEqual(eval("=NOSUCHFUNCTION(1)"), .error("#NAME?"))
    }

    func testCrossSheetReferences() {
        let b = Workbook(sheets: [Sheet(name: "Data", rows: [["4"]]), Sheet(name: "My Sheet", rows: [["=Data!A1*2"]])],
                         format: .xlsx)
        XCTAssertEqual(b.value(sheet: 1, CellAddress(row: 0, col: 0)), .number(8))
        b.sheets[0].rows = [["5"]]
        XCTAssertEqual(b.value(sheet: 1, CellAddress(row: 0, col: 0)), .number(10))
    }

    func testInsertAndDeleteRowsMoveReferences() {
        let b = book([["1"], ["2"], ["3"], ["=SUM(A1:A3)", "=A3"]])
        b.insertRows(sheet: 0, at: 1, count: 1)
        XCTAssertEqual(b.input(sheet: 0, CellAddress(row: 4, col: 0)), "=SUM(A1:A4)")
        XCTAssertEqual(b.input(sheet: 0, CellAddress(row: 4, col: 1)), "=A4")
        XCTAssertEqual(b.value(sheet: 0, CellAddress(row: 4, col: 0)), .number(6))

        b.deleteRows(sheet: 0, at: 3, count: 1)  // the row A4 pointed at
        XCTAssertEqual(b.input(sheet: 0, CellAddress(row: 3, col: 0)), "=SUM(A1:A3)")
        XCTAssertEqual(b.input(sheet: 0, CellAddress(row: 3, col: 1)), "=#REF!")
    }

    func testInsertColumnMovesReferences() {
        let b = book([["1", "2", "=A1+B1"]])
        b.insertColumns(sheet: 0, at: 1, count: 1)
        XCTAssertEqual(b.input(sheet: 0, CellAddress(row: 0, col: 3)), "=A1+C1")
        XCTAssertEqual(b.value(sheet: 0, CellAddress(row: 0, col: 3)), .number(3))
    }

    func testTranslateForFill() {
        XCTAssertEqual(Formula.translate("A1+$B$1+B$2+$C3", rows: 2, cols: 1), "B3+$B$1+C$2+$C5")
        XCTAssertEqual(Workbook.copiedInput("=A1", from: CellAddress(row: 1, col: 1), to: CellAddress(row: 0, col: 0)), "=#REF!")
    }

    func testFutureFunctionPrefixes() {
        XCTAssertEqual(Formula.toFile("CONCAT(A1,\"x\")+SUM(B1)"), "_xlfn.CONCAT(A1,\"x\")+SUM(B1)")
        XCTAssertEqual(Formula.fromFile("_xlfn.CONCAT(A1)"), "CONCAT(A1)")
    }

    func testRichTyping() {
        XCTAssertEqual(CellInput.parse("12%", rich: true), .percent(0.12))
        XCTAssertEqual(CellInput.parse("$1,234.50", rich: true), .number(1234.5))
        XCTAssertEqual(CellInput.parse("'007", rich: true), .text("007"))
        XCTAssertEqual(CellInput.parse("2023-03-15", rich: true), .date(45000))
        XCTAssertEqual(CellInput.parse("1,234", rich: false), .text("1,234"))
        XCTAssertEqual(CellInput.parse("1,23", rich: true), .text("1,23"))
    }

    func testSortKeepsHeaderOutAndEmptiesLast() {
        let b = book([["name", "n"], ["b", "2"], ["", ""], ["a", "10"], ["c", "1"]])
        XCTAssertTrue(b.hasHeaderRow(sheet: 0))
        b.sortRows(sheet: 0, rows: 1..<5, by: 1, ascending: true)
        XCTAssertEqual(b.sheets[0].rows.map { $0.first ?? "" }, ["name", "c", "b", "a", ""])
    }
}
