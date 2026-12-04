import XCTest
@testable import SheetCore

/// Regression tests for the findings of the 1.0 release review.
final class ReviewFixTests: XCTestCase {
    func book(_ rows: [[String]], rich: Bool = true) -> Workbook {
        Workbook(sheets: [Sheet(name: "S", rows: rows)], format: rich ? .xlsx : .csv(CSVFormat()))
    }
    func a(_ s: String) -> CellAddress { CellAddress(s)! }

    func testSortKeepsFormulasPointingAtTheirOwnRow() {
        let w = book([["3", "10", "=A1*B1"], ["1", "20", "=A2*B2"], ["2", "30", "=A3*B3"]])
        w.sortRows(sheet: 0, rows: 0..<3, by: 0, ascending: true)
        XCTAssertEqual(w.input(sheet: 0, a("C1")), "=A1*B1")
        XCTAssertEqual(w.value(sheet: 0, a("C1")), .number(20))
        XCTAssertEqual(w.value(sheet: 0, a("C2")), .number(60))
        XCTAssertEqual(w.value(sheet: 0, a("C3")), .number(30))
    }

    func testDeletingAWholeRangeGivesRefError() {
        let w = book([["1"], ["2"], ["3"], ["4"], ["5"], ["=SUM(A3:A4)"], ["=SUM(A2:A4)"], ["=SUM(A3:B4)"]])
        w.deleteRows(sheet: 0, at: 2, count: 2)
        XCTAssertEqual(w.input(sheet: 0, a("A4")), "=SUM(#REF!)")
        XCTAssertEqual(w.input(sheet: 0, a("A5")), "=SUM(A2:A2)")  // a range that only partly goes stays
        XCTAssertEqual(w.input(sheet: 0, a("A6")), "=SUM(#REF!)")
        let c = book([["1", "2", "3", "=SUM(B1:C1)"]])
        c.deleteColumns(sheet: 0, at: 1, count: 2)
        XCTAssertEqual(c.input(sheet: 0, a("B1")), "=SUM(#REF!)")
        // Moving a formula (translate) still works as before.
        XCTAssertEqual(Formula.translate("SUM(A1:B2)", rows: 1, cols: 1), "SUM(B2:C3)")
    }

    func testReplaceAllLeavesFormulasAlone() {
        let w = book([["apple", "=SUM(A2:A3)"], ["1", "2"]])
        XCTAssertEqual(w.replaceAll(sheet: 0, "a", with: "b"), 1)
        XCTAssertEqual(w.input(sheet: 0, a("A1")), "bpple")
        XCTAssertEqual(w.input(sheet: 0, a("B1")), "=SUM(A2:A3)")
    }

    func testExactLookupIsPlainEquality() {
        let w = book([["a", "1", "5"], ["c", "2", ">3"], ["5", "3", "4"]])
        func v(_ f: String) -> CellValue { w.setInput(sheet: 0, a("E1"), f); return w.value(sheet: 0, a("E1")) }
        XCTAssertEqual(v("=VLOOKUP(\">b\",A1:B3,2,FALSE)"), .error("#N/A"))
        XCTAssertEqual(v("=VLOOKUP(\"C\",A1:B3,2,FALSE)"), .number(2))
        XCTAssertEqual(v("=VLOOKUP(\"c*\",A1:B3,2,FALSE)"), .number(2))  // wildcards still work
        XCTAssertEqual(v("=MATCH(\"5\",C1:C1,0)"), .error("#N/A"))
        XCTAssertEqual(v("=MATCH(5,C1:C1,0)"), .number(1))
        XCTAssertEqual(v("=MATCH(\">3\",C1:C3,0)"), .number(2))  // the text itself, not "greater than 3"
        XCTAssertEqual(v("=HLOOKUP(\"=a\",A1:C1,1,FALSE)"), .error("#N/A"))
    }

    func testDatesIn1904Workbooks() {
        let w = book([["=DATE(2026,11,27)", "=YEAR(A1)", "=MONTH(A1)", "=DAY(A1)", "=YEAR(TODAY())"]])
        w.date1904 = true
        w.recalculate()
        XCTAssertEqual(w.value(sheet: 0, a("B1")), .number(2026))
        XCTAssertEqual(w.value(sheet: 0, a("C1")), .number(11))
        XCTAssertEqual(w.value(sheet: 0, a("D1")), .number(27))
        XCTAssertEqual(w.value(sheet: 0, a("A1")), .number(46353 - 1462))
        let year = Double(Calendar(identifier: .gregorian).component(.year, from: Date()))
        XCTAssertEqual(w.value(sheet: 0, a("E1")), .number(year))
    }

    func testHugeNumbersDoNotCrash() {
        let w = book([["1E20", "abc", "x"]])
        for f in ["=LEFT(B1,1E20)", "=RIGHT(B1,A1)", "=MID(B1,1,1E19)", "=MID(B1,1E19,1)", "=REPT(\"x\",1E10)",
                  "=FIND(\"b\",B1,1E20)", "=INDEX(A1:C1,1E20)", "=MATCH(1,A1:C1,1E20)", "=SUBSTITUTE(B1,\"a\",\"z\",1E20)",
                  "=YEAR(1E300)", "=YEAR(1E308*10)", "=WEEKDAY(1,1E20)", "=DATE(1E20,1,1)", "=DATE(2020,1E20,1)",
                  "=VLOOKUP(1,A1:C1,1E20,FALSE)", "=TEXT(1E20,\"yyyy-mm-dd\")", "=TEXT(1E20,\"[h]:mm\")"] {
            w.setInput(sheet: 0, a("D1"), f)
            _ = w.display(sheet: 0, a("D1"))
        }
        w.setInput(sheet: 0, a("D1"), "=LEFT(B1,1E20)")
        XCTAssertEqual(w.value(sheet: 0, a("D1")), .text("abc"))
        w.setInput(sheet: 0, a("D1"), "=REPT(\"x\",1E10)")
        XCTAssertEqual(w.value(sheet: 0, a("D1")), .error("#VALUE!"))
        w.setInput(sheet: 0, a("D1"), "=YEAR(1E300)")
        XCTAssertEqual(w.value(sheet: 0, a("D1")), .error("#NUM!"))
        XCTAssertEqual(NumberFormat.format(1e20, code: "yyyy-mm-dd").allSatisfy { $0 == "#" }, true)
        XCTAssertEqual(NumberFormat.format(.infinity, code: "[h]:mm").allSatisfy { $0 == "#" }, true)
        XCTAssertEqual(CellInput.dateInput(1e20, date1904: false), "1E+20")
        XCTAssertEqual(NumberFormat.format(45000, code: "yyyy-mm-dd"), "2023-03-15")
    }

    func testPastedTextWithoutTabsStaysInOneColumn() {
        XCTAssertEqual(CSV.pastedBlock("Smith, John"), [["Smith, John"]])
        XCTAssertEqual(CSV.pastedBlock("1,234.56\n7,890"), [["1,234.56"], ["7,890"]])
        XCTAssertEqual(CSV.pastedBlock("a\tb\nc\td"), [["a", "b"], ["c", "d"]])
        XCTAssertEqual(CSV.pastedBlock(""), [[""]])
    }

    func testLongChainsEvaluateWithoutOverflowingTheStack() {
        var rows: [[String]] = [["1", "1"]]
        for r in 1..<20000 { rows.append(["=A\(r)+1", "=SUM(B\(r):B\(r))+1"]) }
        let w = book(rows)
        XCTAssertEqual(w.value(sheet: 0, a("A20000")), .number(20000))
        XCTAssertEqual(w.value(sheet: 0, a("B20000")), .number(20000))  // through ranges
        w.setInput(sheet: 0, a("A1"), "=A20000")  // a 20,000-cell cycle
        XCTAssertEqual(w.value(sheet: 0, a("A20000")), .error("#CIRC!"))
        w.setInput(sheet: 0, a("A1"), "=IFERROR(A20000,0)")  // an error check must not hide the depth limit
        w.setInput(sheet: 0, a("A1"), "5")
        XCTAssertEqual(w.value(sheet: 0, a("A20000")), .number(20004))
        let iferr = book([["1"]] + (1..<5000).map { ["=IFERROR(A\($0),-1)+1"] })
        XCTAssertEqual(iferr.value(sheet: 0, a("A5000")), .number(5000))
    }
}
