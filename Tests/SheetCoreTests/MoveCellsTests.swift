import XCTest
@testable import SheetCore

final class MoveCellsTests: XCTestCase {
    func a(_ s: String) -> CellAddress { CellAddress(s)! }
    func range(_ s: String) -> CellRange {
        let p = s.split(separator: ":")
        return CellRange(CellAddress(p[0])!, CellAddress(p[p.count - 1])!)
    }

    /// Cuts `block` (clearing it, as the app does) and pastes it at `to`.
    func cutPaste(_ w: Workbook, _ block: String, sheet: Int = 0, to: String, onto: Int = 0) {
        let r = range(block)
        let cells = r.rows.map { row in r.cols.map { w.input(sheet: sheet, CellAddress(row: row, col: $0)) } }
        var clear: [CellAddress: String] = [:]
        for row in r.rows { for c in r.cols { clear[CellAddress(row: row, col: c)] = "" } }
        w.setInputs(sheet: sheet, clear)
        w.moveCells(cells, from: r, sheet: sheet, to: a(to), sheet: onto)
    }

    func testFormulasElsewhereFollowTheMovedCells() {
        let w = Workbook(sheets: [Sheet(name: "Data", rows: [["5", "=A1*2", "=SUM(A1:A2)", "=SUM(A1:A9)"], ["7"]]),
                                  Sheet(name: "Other", rows: [["=Data!A1+1", "=SUM(Data!A1:A2)"]])], format: .xlsx)
        cutPaste(w, "A1:A2", to: "F3")
        XCTAssertEqual(w.input(sheet: 0, a("F3")), "5")
        XCTAssertEqual(w.input(sheet: 0, a("A1")), "")
        XCTAssertEqual(w.input(sheet: 0, a("B1")), "=F3*2")
        XCTAssertEqual(w.input(sheet: 0, a("C1")), "=SUM(F3:F4)")
        XCTAssertEqual(w.input(sheet: 0, a("D1")), "=SUM(A1:A9)")  // only partly moved: stays, as in Excel
        XCTAssertEqual(w.input(sheet: 1, a("A1")), "=Data!F3+1")
        XCTAssertEqual(w.input(sheet: 1, a("B1")), "=SUM(Data!F3:F4)")
        XCTAssertEqual(w.value(sheet: 0, a("B1")), .number(10))
        XCTAssertEqual(w.value(sheet: 1, a("B1")), .number(12))
    }

    func testMovedFormulasKeepPointingWhereTheyDid() {
        let w = Workbook(sheets: [Sheet(name: "S", rows: [["5", "=A1*2", "=$A$1+D1", "3"]])], format: .xlsx)
        cutPaste(w, "A1:C1", to: "A5")
        XCTAssertEqual(w.input(sheet: 0, a("B5")), "=A5*2")       // inside the block: moves with it
        XCTAssertEqual(w.input(sheet: 0, a("C5")), "=$A$5+D1")    // absolute too; D1 stays
        XCTAssertEqual(w.value(sheet: 0, a("C5")), .number(8))
    }

    func testReferencesToOverwrittenCellsBecomeRefErrors() {
        let w = Workbook(sheets: [Sheet(name: "S", rows: [["1", "", "9", "=C1+A1"]])], format: .xlsx)
        cutPaste(w, "A1", to: "C1")
        XCTAssertEqual(w.input(sheet: 0, a("D1")), "=#REF!+C1")
    }

    func testMovingToAnotherSheetNamesTheSheets() {
        let w = Workbook(sheets: [Sheet(name: "One", rows: [["5", "=A1+B9", "=B1"]]), Sheet(name: "Two Here")], format: .xlsx)
        cutPaste(w, "A1:B1", sheet: 0, to: "C3", onto: 1)
        XCTAssertEqual(w.input(sheet: 1, a("D3")), "=C3+One!B9")
        XCTAssertEqual(w.input(sheet: 0, a("C1")), "='Two Here'!D3")
        XCTAssertEqual(w.value(sheet: 0, a("C1")), .number(5))
    }

    func testEveryEditCountsAndUndoBreaksACut() {
        let w = Workbook(sheets: [Sheet(name: "S", rows: [["1"]])], format: .xlsx)
        let before = w.editCount
        w.setInput(sheet: 0, a("B1"), "2")
        XCTAssertNotEqual(w.editCount, before)
        let snap = w.snapshot()
        let mid = w.editCount
        w.restore(snap)
        XCTAssertNotEqual(w.editCount, mid)
        XCTAssertNotEqual(Workbook.blank().identifier, w.identifier)
    }
}
