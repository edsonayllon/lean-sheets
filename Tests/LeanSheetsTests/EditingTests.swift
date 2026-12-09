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

/// A file that another program saves over while it's open, as an AI agent does through the MCP server.
final class ExternalChangeTests: XCTestCase {
    /// A session whose document is a real file in a folder of its own.
    func onDisk() throws -> (Session, URL) {
        let s = try Session()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LeanSheetsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Book.xlsx")
        try s.workbook.xlsxData().write(to: url)
        s.document.fileURL = url
        s.document.fileType = FileTypes.xlsx
        s.document.fileModificationDate = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        return (s, url)
    }

    /// Saves `cell` = `input` over the file, as another program would, with a later modification date.
    func writeElsewhere(_ url: URL, _ cell: String, _ input: String) throws {
        let book = try Workbook.open(xlsx: Data(contentsOf: url))
        book.setInput(sheet: 0, CellAddress(cell)!, input)
        try book.xlsxData().write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
    }

    func testAnEditSavedByAnotherProgramShowsUpAndSaysWhichCellsChanged() throws {
        let (s, url) = try onDisk()
        s.select("B2")
        var flashed: [CellAddress]?
        let shown = s.document.onExternalChange
        s.document.onExternalChange = { cells in flashed = cells; shown?(cells) }
        XCTAssertFalse(s.document.reloadIfChangedOnDisk())  // nothing has changed yet

        try writeElsewhere(url, "A1", "10")
        XCTAssertTrue(s.document.reloadIfChangedOnDisk())
        XCTAssertEqual(s.value("A1"), .number(10))
        XCTAssertEqual(s.value("H1"), .number(20))
        // A1 and what's worked out from it (H1 is =A1*2), and nothing that stayed the same.
        XCTAssertEqual(flashed?.contains(CellAddress("A1")!), true)
        XCTAssertEqual(flashed?.contains(CellAddress("H1")!), true)
        XCTAssertEqual(flashed?.contains(CellAddress("B1")!), false)
        // The person is left where they were, with the same cell selected.
        XCTAssertEqual(s.grid.selection.start, CellAddress("B2")!)
        XCTAssertFalse(s.document.isDocumentEdited)
        XCTAssertFalse(s.document.reloadIfChangedOnDisk())  // and it's read once, not again
    }

    func testUnsavedWorkIsNeverReplacedByWhatAnotherProgramSaved() throws {
        let (s, url) = try onDisk()
        s.type("77", in: "B2")
        s.document.updateChangeCount(.changeDone)
        try writeElsewhere(url, "A1", "10")
        XCTAssertFalse(s.document.reloadIfChangedOnDisk())
        XCTAssertEqual(s.input("B2"), "77")
        XCTAssertEqual(s.value("A1"), .number(2))
    }
}

/// A formula whose result fills several cells, typed, copied and typed over in the app.
final class SpillInTheAppTests: XCTestCase {
    func numbers(_ n: Double...) -> [CellValue] { n.map(CellValue.number) }

    func testATypedFormulaFillsTheCellsBelowItAndACopyFillsItsOwn() throws {
        let s = try Session()
        XCTAssertTrue(s.type("=SORT(A1:A3,1,-1)", in: "J1"))
        XCTAssertEqual(s.values("J1:J4"), numbers(6, 4, 2) + [.empty])
        XCTAssertEqual(s.input("J2"), "")  // only the formula's own cell holds anything
        XCTAssertEqual(s.grid.workbook.display(sheet: 0, CellAddress("J3")!).text, "2")

        // Copied with its formula and pasted, the copy fills its own cells: it isn't blocked by pasted values.
        s.copy("J1:J3")
        XCTAssertEqual(s.copied?.cells, [["=SORT(A1:A3,1,-1)"], [""], [""]])
        s.paste(at: "L1")
        XCTAssertEqual(s.input("L1"), "=SORT(C1:C3,1,-1)")  // a copy reads the cells beside it, as any formula does
        s.undo()
        // The cells it fills, copied without it, are pasted as what they show.
        s.copy("J2:J3")
        s.paste(at: "L5")
        XCTAssertEqual(s.values("L5:L6"), numbers(4, 2))
        XCTAssertEqual(s.input("L5"), "4")
        s.undo()

        // Typing in a cell it fills leaves the typing there and blocks the formula, and undo unblocks it.
        XCTAssertTrue(s.type("9", in: "J2"))
        XCTAssertEqual(s.values("J1:J3"), [.error("#SPILL!"), .number(9), .empty])
        s.undo()
        XCTAssertEqual(s.values("J1:J3"), numbers(6, 4, 2))
        // And it follows the data.
        XCTAssertTrue(s.type("10", in: "A2"))
        XCTAssertEqual(s.values("J1:J3"), numbers(10, 6, 2))
    }
}
