import XCTest
@testable import SheetCore

/// What both apps' windows do with the engine (Editing.swift): file kinds, Copy and Paste, Fill and the bottom
/// bar. The Mac app's own tests drive the same code through its grid; these run on Linux and Windows too.
final class EditingTests: XCTestCase {
    func a(_ s: String) -> CellAddress { CellAddress(s)! }
    func r(_ s: String) -> CellRange {
        let parts = s.split(separator: ":")
        return CellRange(CellAddress(parts[0])!, CellAddress(parts.last!)!)
    }

    func book(_ rows: [[String]]) -> Workbook {
        Workbook(sheets: [Sheet(name: "Sheet1", rows: rows)], format: .csv(CSVFormat()))
    }

    func testFileKindsComeFromTheExtension() {
        XCTAssertEqual(FileKind(extension: "XLSX"), .xlsx)
        XCTAssertEqual(FileKind(extension: "xlsm"), .xlsx)
        XCTAssertEqual(FileKind(extension: "tab"), .tsv)
        XCTAssertEqual(FileKind(extension: "ods"), .ods)
        XCTAssertEqual(FileKind(extension: "xls"), .xls)
        XCTAssertEqual(FileKind(extension: "txt"), .csv)
        XCTAssertTrue(FileKind.xls.isConverted)
        XCTAssertFalse(FileKind.csv.isConverted)
        XCTAssertTrue(FileKind.xls.convertedMessage(fileName: "Old.xls")!.hasPrefix("Old.xls is an old Excel workbook"))
        XCTAssertNil(FileKind.xlsx.convertedMessage(fileName: "New.xlsx"))
    }

    func testACSVReadAndWrittenByKindComesBackByteForByte() throws {
        let bytes = Data("name;qty\r\n007;\"3;4\"\r\n".utf8)
        let book = try Workbook.read(bytes, kind: .csv, name: "Orders")
        XCTAssertEqual(book.sheets[0].name, "Orders")
        XCTAssertEqual(try book.data(as: .csv, sheet: 0), bytes)
        // As TSV it keeps everything but the delimiter.
        XCTAssertEqual(String(decoding: try book.data(as: .tsv, sheet: 0), as: UTF8.self), "name\tqty\r\n007\t3;4\r\n")
    }

    func testABrokenWorkbookSaysWhatCouldNotBeOpened() {
        XCTAssertThrowsError(try Workbook.read(Data("not a zip".utf8), kind: .xlsx, name: "x")) { error in
            XCTAssertEqual((error as? OpenFailure)?.message, "Lean Sheets couldn't open this workbook.")
        }
        XCTAssertThrowsError(try Workbook.read(Data("nope".utf8), kind: .ods, name: "x")) { error in
            XCTAssertEqual((error as? OpenFailure)?.message, "Lean Sheets couldn't open this spreadsheet.")
        }
    }

    func testChangedCellsAreTheOnesThatShowSomethingElse() {
        let old = book([["1", "2"], ["=A1+B1"]])
        let new = book([["1", "5"], ["=A1+B1"]])
        XCTAssertEqual(Workbook.changedCells(from: old, to: new, sheet: 0), [a("B1"), a("A2")])
        XCTAssertEqual(Workbook.changedCells(from: old, to: new, sheet: 3), [])
    }

    func testCopyPutsTextForOtherProgramsAndFormulasForLeanSheets() {
        let w = book([["2", "a\tb"], ["=A1*2", "x"]])
        let copied = Clipboard.copy(w, sheet: 0, r("A1:B2"), cut: false)
        XCTAssertEqual(copied.text, "2\t\"a\tb\"\n4\tx")
        XCTAssertEqual(copied.payload["cells"] as? [[String]], [["2", "a\tb"], ["=A1*2", "x"]])
        // It survives the trip through JSON that both platforms' clipboards make.
        let back = Clipboard.decode(Clipboard.encode(copied.payload)!)!
        XCTAssertEqual(back["cells"] as? [[String]], [["2", "a\tb"], ["=A1*2", "x"]])
        XCTAssertEqual(back["doc"] as? String, w.identifier)
    }

    func testAPastedCopyShiftsItsReferences() {
        let w = book([["2"], ["=A1*2"]])
        let payload = Clipboard.decode(Clipboard.encode(Clipboard.copy(w, sheet: 0, r("A2"), cut: false).payload)!)
        guard case .cells(let changes, _, let filled) = Clipboard.plan(w, sheet: 0, selection: r("C5"), repeatToFill: true, payload: payload, text: "4") else {
            return XCTFail("expected cells")
        }
        XCTAssertEqual(changes, [a("C5"): "=C4*2"])
        XCTAssertEqual(filled, r("C5"))
    }

    func testOneCopiedCellFillsTheSelection() {
        let w = book([["7"]])
        guard case .cells(let changes, _, let filled) = Clipboard.plan(w, sheet: 0, selection: r("B1:C2"), repeatToFill: true, payload: nil, text: "9") else {
            return XCTFail("expected cells")
        }
        XCTAssertEqual(changes.count, 4)
        XCTAssertEqual(Set(changes.values), ["9"])
        XCTAssertEqual(filled, r("B1:C2"))
        // Whole rows or columns selected: the block goes in once.
        guard case .cells(let once, _, _) = Clipboard.plan(w, sheet: 0, selection: r("B1:C2"), repeatToFill: false, payload: nil, text: "9") else {
            return XCTFail("expected cells")
        }
        XCTAssertEqual(once, [a("B1"): "9"])
    }

    func testACutPastedInTheSameUnchangedWorkbookIsAMove() {
        let w = book([["2", "=A1*2"]])
        let cut = Clipboard.copy(w, sheet: 0, r("A1"), cut: true)
        _ = w.setInputs(sheet: 0, w.clearing(sheet: 0, r("A1")))
        var payload = cut.payload
        payload["edits"] = w.editCount  // as the apps do, after the clear
        guard case .move(let cells, _, let from, let sheet, let to, let landed) = Clipboard.plan(w, sheet: 0, selection: r("D3"), repeatToFill: true, payload: payload, text: nil) else {
            return XCTFail("expected a move")
        }
        XCTAssertEqual(cells, [["2"]])
        XCTAssertEqual(from, r("A1"))
        XCTAssertEqual(sheet, 0)
        XCTAssertEqual(to, a("D3"))
        XCTAssertEqual(landed, r("D3"))
        XCTAssertNil(w.moveCells(cells, from: from, sheet: sheet, to: to, sheet: 0))
        XCTAssertEqual(w.input(sheet: 0, a("B1")), "=D3*2")
        let after = Clipboard.payloadAfterMove(payload, w, sheet: 0, landed: landed)
        XCTAssertEqual(after["cut"] as? Bool, false)
        XCTAssertEqual(after["row"] as? Int, 2)
        // Changed since the cut: a paste, not a move.
        _ = w.setInput(sheet: 0, a("Z9"), "x")
        guard case .cells = Clipboard.plan(w, sheet: 0, selection: r("F1"), repeatToFill: true, payload: payload, text: nil) else {
            return XCTFail("expected a paste")
        }
    }

    func testFillCopiesTheFirstCellOfEachColumnOrRow() {
        let w = book([["1", "=A1+1"], ["", ""], ["", ""]])
        let down = Clipboard.fill(w, sheet: 0, r("B1:B3"), down: true)
        XCTAssertEqual(down?.changes, [a("B2"): "=A2+1", a("B3"): "=A3+1"])
        XCTAssertNil(Clipboard.fill(w, sheet: 0, r("B1"), down: true))
        XCTAssertEqual(Clipboard.fill(w, sheet: 0, r("A1:C1"), down: false)?.changes, [a("B1"): "1", a("C1"): "1"])
    }

    func testTheBottomBarSumsARangeAndDescribesTheSheetOtherwise() {
        let w = book([["Item", "Qty"], ["a", "2"], ["b", "3"]])
        let figures = w.statusFigures(sheet: 0, selection: r("B1:B3"))
        XCTAssertEqual(figures.map(\.label), ["Sum", "Average", "Min", "Max", "Count"])
        XCTAssertEqual(figures.map(\.value), ["5", "2.5", "2", "3", "3"])
        XCTAssertEqual(w.statusFigures(sheet: 0, selection: r("A1:A3")).map(\.value), ["Count 3"])
        XCTAssertEqual(w.statusFigures(sheet: 0, selection: r("D1:E2")).map(\.value), ["Empty"])
        XCTAssertEqual(w.statusFigures(sheet: 0, selection: r("A1")).map(\.value), ["3 rows × 2 columns"])
    }

    func testSortTakesTheSelectedRowsOrTheTableBelowItsTitle() {
        let w = book([["Item", "Qty"], ["b", "3"], ["a", "2"]])
        XCTAssertEqual(w.rowsToSort(sheet: 0, selection: r("A2:A3"), selectingCells: true), 1..<3)
        XCTAssertEqual(w.rowsToSort(sheet: 0, selection: r("A1"), selectingCells: true), 1..<3)
        XCTAssertNil(book([["x"]]).rowsToSort(sheet: 0, selection: r("A1"), selectingCells: true))
    }

    func testUsedTrimsAWholeColumnToTheData() {
        let w = book([["1"], ["2"]])
        XCTAssertEqual(w.used(sheet: 0, r("A1:A1048576")), r("A1:A2"))
        XCTAssertEqual(w.clearing(sheet: 0, r("A1:B5")), [a("A1"): "", a("A2"): ""])
    }

    func testMessagesNameTheCells() {
        XCTAssertTrue(Workbook.refusal(r("D5:D7")).detail.hasPrefix("Cells D5:D7 hold one array formula."))
        let w = Workbook(sheets: [Sheet(name: "Orders", rows: [["x"]]), Sheet(name: "Two")], format: .xlsx)
        XCTAssertEqual(w.singleSheetWarning(sheet: 0, as: .csv).title, "Save only “Orders”?")
        XCTAssertEqual(w.replaceAllStatus(sheet: 0, "zz", replaced: 0), "No cells contain “zz”")
        XCTAssertEqual(w.replaceAllStatus(sheet: 0, "x", replaced: 1), "Replaced in 1 cell")
    }
}
