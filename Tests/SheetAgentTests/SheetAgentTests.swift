import XCTest
import SheetCore
@testable import SheetAgent

/// The tools an agent is given, run on files in a folder of their own, and the MCP messages around them.
final class SheetAgentTests: XCTestCase {
    var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SheetAgentTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func file(_ name: String, _ text: String) throws -> String {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url.path
    }

    /// Two sheets: Orders (qty, price, a total per row and a sum) and Summary, which reads Orders.
    func workbook() throws -> String {
        let book = Workbook(sheets: [Sheet(name: "Orders"), Sheet(name: "Summary")], format: .xlsx)
        book.setInputs(sheet: 0, [
            CellAddress("A1")!: "Qty", CellAddress("B1")!: "Price", CellAddress("C1")!: "Total",
            CellAddress("A2")!: "6", CellAddress("B2")!: "48", CellAddress("C2")!: "=A2*B2",
            CellAddress("A3")!: "2", CellAddress("B3")!: "10", CellAddress("C3")!: "=A3*B3",
            CellAddress("C4")!: "=SUM(C2:C3)",
        ])
        book.setInputs(sheet: 1, [CellAddress("A1")!: "All orders", CellAddress("B1")!: "=Orders!C4"])
        let url = folder.appendingPathComponent("Orders.xlsx")
        try book.xlsxData().write(to: url)
        return url.path
    }

    func call(_ tool: String, _ arguments: JSON) throws -> String { try SheetTools.call(tool, arguments) }

    func failure(_ tool: String, _ arguments: JSON) -> String? {
        do { _ = try SheetTools.call(tool, arguments); return nil } catch { return (error as? SheetTools.Failure)?.message }
    }

    // MARK: Reading

    func testDescribeListsSheetsSizesAndFirstRows() throws {
        let text = try call("describe_workbook", ["path": .string(try workbook())])
        XCTAssertEqual(text, """
        Orders.xlsx: Excel workbook, 2 sheets
        1. Orders: 4 rows × 3 columns (A1:C4)
           row 1: Qty\tPrice\tTotal
        2. Summary: 1 row × 2 columns (A1:B1)
           row 1: All orders\t308
        """)
    }

    func testReadRangeShowsResultsThenFormulas() throws {
        let text = try call("read_range", ["path": .string(try workbook()), "range": "A2:C4"])
        XCTAssertEqual(text, """
        Orders!A2:C4
        \tA\tB\tC
        2\t6\t48\t288
        3\t2\t10\t20
        4\t\t\t308

        Formulas:
        C2\t=A2*B2
        C3\t=A3*B3
        C4\t=SUM(C2:C3)
        """)
    }

    func testReadRangeTakesTheSheetFromTheRangeOrByNumber() throws {
        let path = try workbook()
        XCTAssertTrue(try call("read_range", ["path": .string(path), "range": "Summary!B1"]).hasPrefix("Summary!B1\n\tB\n1\t308"))
        XCTAssertTrue(try call("read_range", ["path": .string(path), "sheet": "2"]).hasPrefix("Summary!A1:B1"))
        XCTAssertTrue(try call("read_range", ["path": .string(path), "sheet": "summary"]).hasPrefix("Summary!A1:B1"))
    }

    func testReadRangeStopsAtTheDataAndSaysWhenThereIsMore() throws {
        let rows = (1...(SheetTools.maxRows + 5)).map { "r\($0),x" }.joined(separator: "\n") + "\n"
        let path = try file("long.csv", rows)
        let text = try call("read_range", ["path": .string(path)])
        XCTAssertTrue(text.hasPrefix("long!A1:B\(SheetTools.maxRows)\n"))
        XCTAssertTrue(text.hasSuffix("That's part of A1:B\(SheetTools.maxRows + 5). Ask for the next range to read more."))
        // A range that runs past the data comes back only as far as the data goes.
        XCTAssertTrue(try call("read_range", ["path": .string(path), "range": "A204:Z900"]).hasPrefix("long!A204:B205\n"))
    }

    func testCSVCellsAreShownAsWritten() throws {
        let path = try file("people.csv", "id,zip\n007,02134\n")
        XCTAssertEqual(try call("read_range", ["path": .string(path)]), "people!A1:B2\n\tA\tB\n1\tid\tzip\n2\t007\t02134")
    }

    func testFindSearchesEverySheetOrOne() throws {
        let path = try workbook()
        XCTAssertEqual(try call("find", ["path": .string(path), "query": "308"]),
                       "2 matches for \"308\" in Orders.xlsx\nOrders!C4\t308\nSummary!B1\t308")
        XCTAssertEqual(try call("find", ["path": .string(path), "query": "308", "sheet": "Summary"]),
                       "1 match for \"308\" in Orders.xlsx\nSummary!B1\t308")
        XCTAssertEqual(try call("find", ["path": .string(path), "query": "zebra"]), "No cell in Orders.xlsx contains \"zebra\".")
    }

    // MARK: Writing

    func testWriteSavesAndListsWhatRecalculatedOnEverySheet() throws {
        let path = try workbook()
        let text = try call("write_cells", ["path": .string(path), "cells": ["A2": 8]])
        XCTAssertEqual(text, """
        Saved Orders.xlsx.
        Changed 1 cell:
        Orders!A2\t6 → 8
        Recalculated 3 cells:
        Orders!C2\t288 → 384
        Orders!C4\t308 → 404
        Summary!B1\t308 → 404
        """)
        let saved = try Workbook.open(xlsx: Data(contentsOf: URL(fileURLWithPath: path)))
        XCTAssertEqual(saved.input(sheet: 0, CellAddress("A2")!), "8")
        XCTAssertEqual(saved.value(sheet: 1, CellAddress("B1")!), .number(404))
    }

    func testWriteTakesRowsFormulasAndClears() throws {
        let path = try workbook()
        let text = try call("write_cells", [
            "path": .string(path), "start": "A5", "rows": [[1, .number(2.5), "=A5*B5"]], "cells": ["B3": .null],
        ])
        XCTAssertTrue(text.contains("Orders!C5\t(empty) → 2.5  (=A5*B5)"), text)
        XCTAssertTrue(text.contains("Orders!B3\t10 → (empty)"), text)
        XCTAssertTrue(text.contains("Orders!C3\t20 → 0"), text)
    }

    func testDryRunLeavesTheFileAlone() throws {
        let path = try workbook()
        let before = try Data(contentsOf: URL(fileURLWithPath: path))
        let text = try call("write_cells", ["path": .string(path), "cells": ["A2": "8"], "dry_run": true])
        XCTAssertTrue(text.hasPrefix("Dry run: Orders.xlsx was not saved.\nChanged 1 cell:\nOrders!A2\t6 → 8"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), before)
    }

    /// The promise the app makes holds for an agent's edit: only the cell that was written differs.
    func testWritingACSVCellKeepsEveryOtherByte() throws {
        let original = "id;name;zip\r\n007;\"Ann; A.\";02134\r\n008;Bo;10001\r\n"
        let path = try file("people.csv", original)
        _ = try call("write_cells", ["path": .string(path), "cells": ["B3": "Bob"]])
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), original.replacingOccurrences(of: "Bo;", with: "Bob;"))
    }

    func testTabSeparatedFilesStayTabSeparated() throws {
        let path = try file("t.tsv", "a\tb\n1\t2\n")
        _ = try call("write_cells", ["path": .string(path), "cells": ["B2": "3"]])
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "a\tb\n1\t3\n")
    }

    func testOneCallWritesOneSheetNamedByTheArgumentOrByTheCells() throws {
        let path = try workbook()
        let text = try call("write_cells", ["path": .string(path), "cells": ["Summary!A1": "Everything"], "dry_run": true])
        XCTAssertTrue(text.contains("Summary!A1\tAll orders → Everything"), text)
        let refused = "Nothing was changed. One call writes one sheet, and these cells name more than one. Write each sheet in a call of its own."
        XCTAssertEqual(failure("write_cells", ["path": .string(path), "cells": ["Orders!A2": 1, "Summary!A1": "x"]]), refused)
        XCTAssertEqual(failure("write_cells", ["path": .string(path), "sheet": "Orders", "cells": ["Summary!A1": "x"]]), refused)
        XCTAssertEqual(try Workbook.open(xlsx: Data(contentsOf: URL(fileURLWithPath: path))).input(sheet: 1, CellAddress("A1")!), "All orders")
    }

    func testCellsPastTheEdgeOfASheetAreRefused() throws {
        let path = try workbook()
        XCTAssertEqual(failure("write_cells", ["path": .string(path), "cells": ["A1048577": 1]]),
                       "Nothing was changed. A1048577 is past the last cell a sheet can hold (XFD1048576).")
        XCTAssertEqual(failure("write_cells", ["path": .string(path), "cells": ["XFE1": 1]]),
                       "Nothing was changed. XFE1 is past the last cell a sheet can hold (XFD1048576).")
        XCTAssertEqual(failure("read_range", ["path": .string(path), "sheet": .number(1e300)]), "`sheet` is a sheet's name or its number.")
        XCTAssertEqual(failure("write_cells", ["path": .string(path), "cells": ["A500000": 1]]),
                       "Nothing was changed. A500000 is far past the data on Orders (its data ends at C4). Write within 10000 rows and 500 columns of it.")
        XCTAssertNil(failure("write_cells", ["path": .string(path), "cells": ["A9000": 1], "dry_run": true]))
    }

    // MARK: Rows and columns

    /// A title row, three rows of data, a gap, then a total kept below it.
    func ledger() throws -> String {
        try file("ledger.csv", "name,amount\nCy,30\nAnn,10\nBo,20\n,\nTotal,=SUM(B2:B4)\n")
    }

    func testSortKeepsTheTitleRowAndStopsAtTheFirstEmptyRow() throws {
        let path = try ledger()
        XCTAssertEqual(try call("sort", ["path": .string(path), "column": "B", "descending": true]), """
        Saved ledger.csv.
        Sorted rows 2 to 4 of ledger by column B, largest first; row 1 stayed on top as the title row.
        Column B now starts: 30, 20, 10.
        """)
        _ = try call("sort", ["path": .string(path), "column": "A"])
        // The total below the gap never moved.
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "name,amount\nAnn,10\nBo,20\nCy,30\n,\nTotal,=SUM(B2:B4)\n")
        XCTAssertEqual(try call("sort", ["path": .string(path), "column": "B", "rows": "3:4", "descending": true, "dry_run": true]), """
        Dry run: ledger.csv was not saved.
        Sorted rows 3 to 4 of ledger by column B, largest first.
        Column B now starts: 30, 20.
        """)
        XCTAssertEqual(failure("sort", ["path": .string(path), "column": "7"]), "\"7\" isn't a column. Give its letter, such as C.")
    }

    func testInsertingAndDeletingMovesFormulasWithTheirCells() throws {
        let path = try ledger()
        XCTAssertEqual(try call("insert", ["path": .string(path), "row": 2, "count": 2]), """
        Saved ledger.csv.
        Inserted 2 rows above row 2 on ledger. Formulas were updated to follow.
        ledger now holds 8 rows × 2 columns (A1:B8).
        """)
        XCTAssertTrue(try String(contentsOfFile: path, encoding: .utf8).hasSuffix("Total,=SUM(B4:B6)\n"))
        XCTAssertEqual(try call("delete", ["path": .string(path), "row": 2, "count": 2]), """
        Saved ledger.csv.
        Deleted rows 2 to 3 on ledger. Formulas were updated to follow.
        ledger now holds 6 rows × 2 columns (A1:B6).
        """)
        XCTAssertEqual(try call("insert", ["path": .string(path), "column": "A"]), """
        Saved ledger.csv.
        Inserted 1 column to the left of column A on ledger. Formulas were updated to follow.
        ledger now holds 6 rows × 3 columns (A1:C6).
        """)
        XCTAssertTrue(try String(contentsOfFile: path, encoding: .utf8).hasSuffix(",Total,=SUM(C2:C4)\n"))
        XCTAssertEqual(try call("delete", ["path": .string(path), "column": "a"]).split(separator: "\n")[1], "Deleted column A on ledger. Formulas were updated to follow.")
    }

    func testRowAndColumnChangesSayWhatTheyNeed() throws {
        let path = try ledger()
        let which = "Give `row` (a row number) to work on rows, or `column` (a column letter) to work on columns, and not both."
        XCTAssertEqual(failure("insert", ["path": .string(path)]), which)
        XCTAssertEqual(failure("delete", ["path": .string(path), "row": 1, "column": "A"]), which)
        XCTAssertEqual(failure("delete", ["path": .string(path), "row": 40]), "Nothing was changed. ledger has 6 rows, so there is no row 40 to delete.")
        XCTAssertEqual(failure("insert", ["path": .string(path), "row": 1, "count": 0]), "`count` is how many, from 1 to 10000.")
    }

    // MARK: Formulas that spill

    /// Each tool call opens the file, does one thing and closes it, so a formula that spills has to still be
    /// one when the file is opened again. The same three calls, on a CSV and on a workbook.
    func testAFormulaThatSpillsGrowsBetweenCalls() throws {
        let book = Workbook(sheets: [Sheet(name: "List")], format: .xlsx)
        book.setInputs(sheet: 0, [CellAddress("A1")!: "tea", CellAddress("A2")!: "milk", CellAddress("A3")!: "tea"])
        let xlsx = folder.appendingPathComponent("list.xlsx")
        try book.xlsxData().write(to: xlsx)
        for path in [try file("list.csv", "tea\nmilk\ntea\n"), xlsx.path] {
            let name = URL(fileURLWithPath: path).lastPathComponent
            let sheet = name == "list.csv" ? "list" : "List"
            XCTAssertEqual(try call("write_cells", ["path": .string(path), "cells": ["C1": "=UNIQUE(A1:A9)"]]), """
            Saved \(name).
            Changed 1 cell:
            \(sheet)!C1\t(empty) → tea  (=UNIQUE(A1:A9))
            Recalculated 2 cells:
            \(sheet)!C2\t(empty) → milk
            \(sheet)!C3\t(empty) → 0
            """, name)
            let added = try call("write_cells", ["path": .string(path), "cells": ["A4": "sugar"]])
            XCTAssertTrue(added.hasSuffix("\(sheet)!C3\t0 → sugar\n\(sheet)!C4\t(empty) → 0"), added)
            XCTAssertEqual(try call("read_range", ["path": .string(path), "range": "C1:C5"]), """
            \(sheet)!C1:C4
            \tC
            1\ttea
            2\tmilk
            3\tsugar
            4\t0

            Formulas:
            C1\t=UNIQUE(A1:A9)
            """, name)
            XCTAssertTrue(try call("find", ["path": .string(path), "query": "sugar"]).hasSuffix("\(sheet)!C3\tsugar\n\(sheet)!A4\tsugar"), name)  // row 3 before row 4
        }
    }

    // MARK: Formats that are read by converting

    func testAnODSIsReadButNotWrittenTo() throws {
        let content = """
        <office:document-content xmlns:office="o" xmlns:table="t" xmlns:text="x"><office:body><office:spreadsheet>\
        <table:table table:name="List"><table:table-row>\
        <table:table-cell office:value-type="string"><text:p>Tea</text:p></table:table-cell>\
        <table:table-cell office:value-type="float" office:value="6"><text:p>6</text:p></table:table-cell>\
        </table:table-row></table:table></office:spreadsheet></office:body></office:document-content>
        """
        let url = folder.appendingPathComponent("list.ods")
        try Zip.write([ZipEntry(name: "content.xml", data: Data(content.utf8))]).write(to: url)
        let before = try Data(contentsOf: url)
        XCTAssertEqual(try call("describe_workbook", ["path": .string(url.path)]),
                       "list.ods: OpenDocument spreadsheet, read-only, 1 sheet\n1. List: 1 row × 2 columns (A1:B1)\n   row 1: Tea\t6")
        XCTAssertEqual(try call("read_range", ["path": .string(url.path)]), "List!A1:B1\n\tA\tB\n1\tTea\t6")
        XCTAssertEqual(failure("write_cells", ["path": .string(url.path), "cells": ["B1": 7]]),
                       "Nothing was changed. list.ods is an OpenDocument spreadsheet, which Lean Sheets reads but doesn't write. Open it in Lean Sheets and save it as .xlsx, then edit that file.")
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    // MARK: Refusals an agent can act on

    func testFailuresSayWhatToDoInstead() throws {
        let path = try workbook()
        XCTAssertEqual(failure("read_range", ["path": .string(folder.path + "/none.csv")]),
                       "There's no readable file at \(folder.path)/none.csv. Check the path; it must be absolute.")
        XCTAssertEqual(failure("read_range", ["path": .string(path), "sheet": "Nope"]),
                       "There's no sheet named \"Nope\". The sheets are: Orders, Summary.")
        XCTAssertEqual(failure("read_range", ["path": .string(path), "range": "A:A"]),
                       "\"A:A\" isn't a range. Write one like A1:F40, or a single cell like B7.")
        XCTAssertEqual(failure("write_cells", ["path": .string(path)]),
                       "Nothing to write. Give cells in `cells`, or rows in `rows` with `start`.")
        XCTAssertEqual(failure("describe_workbook", ["path": .string(folder.path + "/book.numbers")]),
                       "book.numbers isn't a spreadsheet file Lean Sheets reads (.csv, .tsv, .xlsx, .ods, .xls). A .numbers file needs exporting to .xlsx or CSV first.")
    }

    // MARK: MCP

    func reply(_ line: String) -> JSON? { MCPServer.handle(line: line).flatMap(JSON.parse) }

    func testHandshakeClientsGetTheVersionTheyAskedForOrTheNewestOlderOne() {
        let r = reply(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        XCTAssertEqual(r?["id"], 1)
        XCTAssertEqual(r?["result"]?["protocolVersion"], "2025-06-18")
        XCTAssertEqual(r?["result"]?["capabilities"], ["tools": [:]])
        XCTAssertEqual(r?["result"]?["serverInfo"]?["name"], "lean-sheets")
        XCTAssertNil(r?["result"]?["resultType"])
        let other = reply(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        XCTAssertEqual(other?["result"]?["protocolVersion"], "2025-11-25")
    }

    func testNotificationsGetNoReplyAndPingGetsAnEmptyOne() {
        XCTAssertNil(MCPServer.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertEqual(MCPServer.handle(line: #"{"jsonrpc":"2.0","id":"p","method":"ping"}"#), #"{"id":"p","jsonrpc":"2.0","result":{}}"#)
    }

    func testClientsWithoutAHandshakeAreAnsweredInTheirOwnTerms() {
        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#
        let discover = reply(#"{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{\#(meta)}}"#)
        XCTAssertEqual(discover?["result"]?["supportedVersions"], ["2026-07-28"])
        XCTAssertEqual(discover?["result"]?["resultType"], "complete")
        let list = reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{\#(meta)}}"#)
        XCTAssertEqual(list?["result"]?["resultType"], "complete")
        XCTAssertEqual(list?["result"]?["cacheScope"], "public")
        let wrong = reply(#"{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2030-01-01"}}}"#)
        XCTAssertEqual(wrong?["error"]?["code"], -32022)
        XCTAssertEqual(wrong?["error"]?["data"], ["supported": ["2026-07-28"], "requested": "2030-01-01"])
    }

    func testToolsAreListedWithSchemasAndOnlyTheWriterIsMarkedAsWriting() {
        let tools = reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)?["result"]?["tools"]?.array ?? []
        XCTAssertEqual(tools.compactMap { $0["name"]?.string }, ["describe_workbook", "read_range", "find", "write_cells", "insert", "delete", "sort"])
        let readers: [JSON] = ["describe_workbook", "read_range", "find"]
        for tool in tools {
            XCTAssertEqual(tool["inputSchema"]?["type"], "object")
            XCTAssertEqual(tool["annotations"]?["readOnlyHint"], .bool(readers.contains(tool["name"] ?? .null)))
        }
    }

    func testAToolCallAnswersWithTextAndAToolFailureIsNotAProtocolError() throws {
        let path = try workbook()
        let ok = reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"read_range","arguments":{"path":"\#(path)","range":"C4"}}}"#)
        XCTAssertEqual(ok?["result"]?["content"], [["type": "text", "text": "Orders!C4\n\tC\n4\t308\n\nFormulas:\nC4\t=SUM(C2:C3)"]])
        XCTAssertNil(ok?["result"]?["isError"])
        let failed = reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"read_range","arguments":{"path":"\#(path)","sheet":"Nope"}}}"#)
        XCTAssertEqual(failed?["result"]?["isError"], true)
        XCTAssertNil(failed?["error"])
    }

    func testUnknownToolsMethodsAndBrokenLinesAreProtocolErrors() {
        XCTAssertEqual(reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"nope"}}"#)?["error"]?["code"], -32602)
        XCTAssertEqual(reply(#"{"jsonrpc":"2.0","id":1,"method":"resources/list"}"#)?["error"]?["code"], -32601)
        XCTAssertEqual(reply("not json")?["error"]?["code"], -32700)
    }

    func testAReplyIsAlwaysOneLine() throws {
        let path = try file("n.csv", "a\n\"two\nlines\"\n")
        let line = MCPServer.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"read_range","arguments":{"path":"\#(path)"}}}"#)
        XCTAssertEqual(line?.contains("\n"), false)
    }

    func testAFailedSaveOnWindowsPointsAtTheProgramHoldingTheFile() {
        let error = CocoaError(.fileWriteNoPermission)
        let mac = SheetTools.saveFailure("Orders.xlsx", error, windows: false)
        let windows = SheetTools.saveFailure("Orders.xlsx", error, windows: true)
        XCTAssertTrue(mac.hasSuffix("The file is unchanged."))
        XCTAssertTrue(windows.hasPrefix(mac))
        XCTAssertTrue(windows.contains("such as Excel, close it there"))
    }
}
