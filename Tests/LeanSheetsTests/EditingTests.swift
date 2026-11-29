import AppKit
import XCTest
@testable import LeanSheets
@testable import SheetCore

/// Typing, clearing and undo, through the grid and the document.
final class EditingTests: XCTestCase {
    func numbers(_ n: Double...) -> [CellValue] { n.map(CellValue.number) }

    func testTypingIsUndoneAndRedoneOneStepAtATime() throws {
        let s = try Session()
        XCTAssertTrue(s.type("10", in: "A2"))
        s.type("note", in: "F1")
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 50, 42))
        s.undo()
        XCTAssertEqual(s.input("F1"), "")
        XCTAssertEqual(s.value("D6"), .number(50))
        s.undo()
        XCTAssertEqual(s.value("D6"), .number(20))
        XCTAssertFalse(s.canUndo)
        s.redo()
        XCTAssertEqual(s.value("D6"), .number(50))
    }

    func testTypingDoesNotStartInALaterCellOfAnArrayRange() throws {
        let s = try Session()
        XCTAssertFalse(s.type("9", in: "D6"))  // the editor never opened
        XCTAssertFalse(s.type("9", in: "D7"))  // and asking again doesn't put up a second alert
        XCTAssertEqual(s.window.sheets.count, 1)
        let alert = try XCTUnwrap(s.dismissAlert())
        XCTAssertTrue(alert.contains("You can't change part of an array formula."), alert)
        XCTAssertTrue(alert.contains("D5:D7"), alert)
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
        XCTAssertFalse(s.canUndo)
        // Next to the range typing starts as usual.
        XCTAssertTrue(s.type("9", in: "E6"))
        XCTAssertNil(s.dismissAlert())
    }

    func testAValueTypedOverTheFirstCellOfARangeIsRefused() throws {
        let s = try Session()
        XCTAssertTrue(s.type("5", in: "D5"))  // its first cell can be typed in: a formula would be taken
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
        XCTAssertFalse(s.canUndo)
        XCTAssertNotNil(s.dismissAlert())
    }

    func testANewFormulaForARangeIsOneUndoStep() throws {
        let s = try Session()
        XCTAssertTrue(s.type("=A1:A3*2", in: "D5"))
        XCTAssertNil(s.dismissAlert())
        XCTAssertEqual(s.values("D5:D7"), numbers(4, 8, 12))
        s.undo()
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
        XCTAssertEqual(s.input("D5"), "=A1:A3*B1:B3")
        // It's the array formula again, not three cells that look like one.
        s.type("10", in: "A2")
        XCTAssertEqual(s.value("D6"), .number(50))
        s.redo()  // nothing to redo after a new edit
        XCTAssertEqual(s.input("D5"), "=A1:A3*B1:B3")
    }

    func testAOneCellArrayFormulaTypedBackIsOneAgain() throws {
        let s = try Session()
        s.type("5", in: "G5")
        XCTAssertEqual(s.value("G5"), .number(5))
        s.type("=SUM(A1:A3*B1:B3)", in: "G5")
        XCTAssertEqual(s.value("G5"), .number(68))  // 6 as an ordinary formula
        s.undo()
        s.undo()
        XCTAssertEqual(s.value("G5"), .number(68))
    }

    func testTheFormulaBarShowsWhatACellShowsAndTakesTypingOnlyWhereItCan() throws {
        let s = try Session()
        s.type("10", in: "A2")
        s.select("D6")
        XCTAssertEqual(s.formulaBar.stringValue, "50")  // the file had 20 there
        XCTAssertFalse(s.formulaBar.isEditable)
        s.select("D5")
        XCTAssertEqual(s.formulaBar.stringValue, "=A1:A3*B1:B3")
        XCTAssertTrue(s.formulaBar.isEditable)
        s.select("A1")
        XCTAssertEqual(s.formulaBar.stringValue, "2")
        XCTAssertTrue(s.formulaBar.isEditable)
    }

    func testDeleteClearsAWholeRangeOrNoneOfIt() throws {
        let s = try Session()
        s.delete("D5")
        XCTAssertNotNil(s.dismissAlert())
        s.delete("D6:D7")
        XCTAssertNotNil(s.dismissAlert())
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
        XCTAssertFalse(s.canUndo)

        s.delete("D5:D7")
        XCTAssertNil(s.dismissAlert())
        XCTAssertEqual(s.values("D5:D7"), [.empty, .empty, .empty])
        s.undo()
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
        s.type("10", in: "A2")
        XCTAssertEqual(s.value("D6"), .number(50))  // the array formula is back, not its numbers
    }

    func testRowsAndSortsGoAroundARangeNotThroughIt() throws {
        let s = try Session()
        s.select("D6")
        s.act { s.controller.deleteRows(nil) }
        XCTAssertNotNil(s.dismissAlert())
        s.act { s.controller.insertRowAbove(nil) }
        XCTAssertNotNil(s.dismissAlert())
        s.select("D5:D7")
        s.act { s.controller.sortDescending(nil) }
        XCTAssertNotNil(s.dismissAlert())
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
        XCTAssertFalse(s.canUndo)
        XCTAssertEqual(s.grid.selection, Session.range("D5:D7"))  // a refused edit doesn't move the selection

        // A row above the range moves it whole.
        s.select("A1")
        s.act { s.controller.insertRowAbove(nil) }
        XCTAssertNil(s.dismissAlert())
        XCTAssertEqual(s.values("D6:D8"), numbers(6, 20, 42))
        XCTAssertTrue(try s.saved().contains("<f t=\"array\" ref=\"D6:D8\">A2:A4*B2:B4</f>"))
        s.undo()
        XCTAssertEqual(s.values("D5:D7"), numbers(6, 20, 42))
    }
}
