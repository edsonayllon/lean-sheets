import AppKit
import XCTest
@testable import LeanSheets
@testable import SheetCore

/// Copy, Cut, Paste and Fill, through the grid and the pasteboard.
final class ClipboardTests: XCTestCase {
    func numbers(_ n: Double...) -> [CellValue] { n.map(CellValue.number) }

    func testARefusedCutLeavesThePasteboardAsItWas() throws {
        let s = try Session()
        s.copy("A1")
        s.cut("D5:D6")  // two of the range's three cells
        XCTAssertNotNil(s.dismissAlert())
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
        XCTAssertEqual(s.copied?.cells, [["2"]])
        XCTAssertEqual(s.copied?.cut, false)
        s.paste(at: "F1")
        XCTAssertEqual(s.value("F1"), .number(2))
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
    }

    func testACutThatIsRefusedWhereItIsPastedCanBePastedSomewhereElse() throws {
        let s = try Session()
        s.cut("A1")
        XCTAssertEqual(s.input("A1"), "")
        s.paste(at: "D6")
        XCTAssertNotNil(s.dismissAlert())
        XCTAssertEqual(s.input("D6"), "20")
        XCTAssertEqual(s.copied?.cut, true)  // still a cut, and still good
        s.paste(at: "F1")
        XCTAssertEqual(s.value("F1"), .number(2))
        XCTAssertEqual(s.input("H1"), "=F1*2")  // moved, not copied: the formula that read A1 follows it
        s.undo()
        s.undo()
        XCTAssertEqual(s.input("A1"), "2")
        XCTAssertEqual(s.input("H1"), "=A1*2")
        XCTAssertFalse(s.canUndo)  // the refused paste left no step
    }

    func testACutRangeLandsWholeAndUndoPutsItBack() throws {
        let s = try Session()
        s.cut("D5:D7")
        XCTAssertNil(s.dismissAlert())
        XCTAssertEqual(s.values("D5:D7"), [.empty, .empty, .empty])
        s.paste(at: "F8")
        XCTAssertEqual(s.values("F8:F10"), numbers(6, 20, 42))
        XCTAssertEqual(s.grid.selection, Session.range("F8:F10"))
        s.type("10", in: "A2")
        XCTAssertEqual(s.value("F9"), .number(50))
        XCTAssertTrue(try s.saved().contains("<f t=\"array\" ref=\"F8:F10\">A1:A3*B1:B3</f>"))
        s.undo()
        s.undo()
        XCTAssertEqual(s.values("F8:F10"), [.empty, .empty, .empty])
        s.undo()
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
        s.type("10", in: "A2")
        XCTAssertEqual(s.value("D6"), .number(50))
    }

    func testACutUndoneBeforeItIsPastedPutsTheRangeBack() throws {
        let s = try Session()
        s.cut("D5:D7")
        s.undo()
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
        // The cells on the pasteboard are a cut of a workbook that has changed since, so they paste as a copy.
        s.paste(at: "F8")
        XCTAssertEqual(s.values("F8:F10"), numbers(6, 20, 42))
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
    }

    func testPastingTwiceAfterACutCopiesFromWhereItLanded() throws {
        let s = try Session()
        s.type("5", in: "J1")
        s.type("=J1*2", in: "K1")
        s.cut("J1:K1")
        s.paste(at: "J5")
        s.paste(at: "J7")
        XCTAssertEqual(s.input("K5"), "=J5*2")
        XCTAssertEqual(s.input("K7"), "=J7*2")
        XCTAssertEqual(s.value("K7"), .number(10))
    }

    func testCopiesOfAnArrayFormulaAreArrayFormulas() throws {
        let s = try Session()
        s.copy("G5")
        s.paste(at: "G8")
        XCTAssertEqual(s.input("G8"), "=SUM(A4:A6*B4:B6)")
        s.type("3", in: "A4"); s.type("4", in: "B4"); s.type("1", in: "A5"); s.type("2", in: "B5")
        XCTAssertEqual(s.value("G8"), .number(14))  // 12 as an ordinary formula
        XCTAssertTrue(try s.saved().contains("<f t=\"array\" ref=\"G8\">SUM(A4:A6*B4:B6)</f><v>14</v>"))

        // Fill Down is a copy into each cell below.
        s.fillDown("G5:G6")
        XCTAssertEqual(s.input("G6"), "=SUM(A2:A4*B2:B4)")
        XCTAssertEqual(s.value("G6"), .number(4 * 5 + 6 * 7 + 3 * 4))
        XCTAssertTrue(try s.saved().contains("<f t=\"array\" ref=\"G6\">"))
        s.undo()
        XCTAssertEqual(s.input("G6"), "")
        s.redo()
        XCTAssertEqual(s.value("G6"), .number(74))
    }

    func testACopiedRangeFollowsTheCellsItReadsWhereItIsPasted() throws {
        let s = try Session()
        s.type("10", in: "A2")
        s.copy("D5:D7")
        XCTAssertEqual(s.copied?.cells, [["=A1:A3*B1:B3"], ["50"], ["42"]])  // what the cells show, not what the file had
        s.paste(at: "F5")
        XCTAssertEqual(s.input("F5"), "=C1:C3*D1:D3")
        XCTAssertFalse(s.type("1", in: "F6"))  // one range there too
        XCTAssertNotNil(s.dismissAlert())
        s.undo()
        XCTAssertEqual(s.values("F5:F7"), [.empty, .empty, .empty])
        // Without the formula, its other cells are plain numbers.
        s.copy("D6:D7")
        s.paste(at: "J1")
        XCTAssertEqual(s.values("J1:J2"), numbers(50, 42))
        XCTAssertTrue(s.type("1", in: "J2"))
    }

    func testFillDownOverPartOfARangeIsRefused() throws {
        let s = try Session()
        s.fillDown("D5:D6")
        XCTAssertNotNil(s.dismissAlert())
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
        XCTAssertFalse(s.canUndo)
    }

    func testACutPastedAfterAnotherChangeKeepsItsResultsOnItsOwnSheetOnly() throws {
        // C9:C10 is a FILTER, which isn't worked out here: it shows the file's 4 and 6.
        let s = try Session()
        s.cut("C9:C10")
        s.type("1", in: "J1")  // the workbook has changed, so the cut is pasted, not moved
        s.paste(at: "F12")
        XCTAssertEqual(s.values("F12:F13"), numbers(4, 6))
        XCTAssertTrue(try s.saved().contains("<c r=\"F12\"><f t=\"array\" ref=\"F12:F13\">_xlfn._xlws.FILTER(A1:A3,B1:B3&gt;3)</f><v>4</v></c>"))

        // In another window the formula reads that workbook's cells, so it's worked out there, and can't be.
        let first = try Session()
        let second = try Session("<row r=\"1\"><c r=\"A1\"><v>1</v></c></row>", sharing: first)
        first.cut("C9:C10")
        second.paste(at: "F12")
        XCTAssertEqual(second.values("F12:F13"), [.error("#NAME?"), .error("#NAME?")])
        XCTAssertTrue(try second.saved().contains("<f t=\"array\" ref=\"F12:F13\">_xlfn._xlws.FILTER("))
        // A function the second workbook has never seen keeps the prefix the first one's file gave it.
        first.copy("E9")
        second.paste(at: "E9")
        let xml = try second.saved()
        XCTAssertTrue(xml.contains("<f>_xlfn.XMATCH(4,A1:A3)</f>"), xml)
    }
}
