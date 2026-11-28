import XCTest
@testable import SheetCore

/// Regression tests for the second release review (of the first review's fixes).
final class ReviewFix2Tests: XCTestCase {
    func book(_ rows: [[String]]) -> Workbook { Workbook(sheets: [Sheet(name: "S", rows: rows)], format: .xlsx) }
    func a(_ s: String) -> CellAddress { CellAddress(s)! }

    func testChainsThatReadThePreviousCellTwiceStayFast() {
        var rows: [[String]] = [["100", "0.001"]]
        for r in 1..<1000 { rows.append(["=A\(r)+A\(r)*$B$1"]) }
        let w = book(rows)
        guard case .number(let n) = w.value(sheet: 0, a("A1000")) else { return XCTFail() }
        XCTAssertEqual(n, 100 * pow(1.001, 999), accuracy: 1e-6)
    }

    func testEmptyTextRepeatsInstantly() {
        let w = book([["=REPT(\"\",1E15)", "=REPT(C1,1E9)"]])
        XCTAssertEqual(w.value(sheet: 0, a("A1")), .text(""))
        XCTAssertEqual(w.value(sheet: 0, a("B1")), .text(""))
    }

    func testBlankLookupKeyFindsNothing() {
        let w = book([["x", "1"], ["", "2"], ["=VLOOKUP(D9,A1:B2,2,FALSE)", "=MATCH(D9,A1:A2,0)"]])
        XCTAssertEqual(w.value(sheet: 0, a("A3")), .error("#N/A"))
        XCTAssertEqual(w.value(sheet: 0, a("B3")), .error("#N/A"))
    }

    func testDateLimitIn1904Workbooks() {
        let w = book([["2957500", "=YEAR(A1)", "=YEAR(2957000)"]])
        w.date1904 = true
        w.recalculate()
        XCTAssertEqual(w.value(sheet: 0, a("B1")), .error("#NUM!"))
        XCTAssertEqual(w.value(sheet: 0, a("C1")), .number(9999))
        XCTAssertEqual(NumberFormat.format(2_957_500, code: "yyyy-mm-dd", date1904: true), "########")
        XCTAssertTrue(NumberFormat.format(2_957_500, code: "yyyy-mm-dd").hasPrefix("9997-"))
        XCTAssertEqual(CellInput.dateInput(2_957_500, date1904: true), "2957500")
    }

    func testCutKeepsReferencesInsideTheBlock() {
        let block = CellRange(CellAddress("A1")!, CellAddress("A2")!)
        XCTAssertEqual(Workbook.movedInput("=A1*2", block: block, rows: 0, cols: 2), "=C1*2")
        XCTAssertEqual(Workbook.movedInput("=$A$1+B1", block: block, rows: 4, cols: 0), "=$A$5+B1")
        XCTAssertEqual(Workbook.movedInput("=SUM(A1:A2)+A9", block: block, rows: 1, cols: 1), "=SUM(B2:B3)+A9")
        XCTAssertEqual(Workbook.movedInput("text", block: block, rows: 1, cols: 1), "text")
    }
}
