import XCTest
import SheetAgent
import SheetCore
@testable import SheetBridge

/// The engine as the Windows app sees it: documents by number and JSON requests, through the same functions the
/// C interface calls. Nothing a request holds may stop the program, so bad ones are tried here too.
final class BridgeTests: XCTestCase {
    var handles: [Int] = []

    override func tearDown() {
        handles.forEach(Bridge.close)
        handles = []
    }

    func open(_ csv: String, kind: String = "csv", name: String = "Orders") throws -> Int {
        let opened = Bridge.open(Data(csv.utf8), kind: kind, name: name)
        let handle = try XCTUnwrap(opened["handle"]?.number, "\(opened)")
        handles.append(Int(handle))
        return Int(handle)
    }

    @discardableResult
    func call(_ handle: Int, _ request: JSON) -> JSON {
        JSON.parse(Bridge.call(handle, request.line)) ?? .null
    }

    func input(_ handle: Int, _ cell: String) -> String? {
        call(handle, ["method": "input", "sheet": 0, "cell": .string(cell)])["input"]?.string
    }

    func shown(_ handle: Int, _ range: String) -> [String: String] {
        var out: [String: String] = [:]
        for cell in call(handle, ["method": "cells", "sheet": 0, "range": .string(range)])["cells"]?.array ?? [] {
            guard let row = cell.array, row.count == 5, let r = row[0].number, let c = row[1].number, let text = row[2].string else { continue }
            out[CellAddress(row: Int(r), col: Int(c)).description] = text
        }
        return out
    }

    // MARK: Bad requests

    func testBadRequestsAreAnsweredWithAnErrorAndNothingElse() throws {
        let h = try open("a,b\n1,2\n")
        XCTAssertNotNil(JSON.parse(Bridge.call(h, "not json"))?["error"])
        XCTAssertNotNil(JSON.parse(Bridge.call(h, "[1,2]"))?["error"])
        XCTAssertNotNil(JSON.parse(Bridge.call(987_654, #"{"method":"info"}"#))?["error"])
        XCTAssertNotNil(call(h, ["method": "nope"])["error"])
        XCTAssertNotNil(call(h, ["method": "cells", "sheet": 5, "range": "A1:B2"])["error"])
        XCTAssertNotNil(call(h, ["method": "cells", "sheet": -1, "range": "A1:B2"])["error"])
        XCTAssertNotNil(call(h, ["method": "cells", "sheet": .number(0.5), "range": "A1:B2"])["error"])
        XCTAssertNotNil(call(h, ["method": "cells", "sheet": 0, "range": "A0:B2"])["error"])
        XCTAssertNotNil(call(h, ["method": "cells", "sheet": 0, "range": "A1:B2:C3"])["error"])
        XCTAssertNotNil(call(h, ["method": "cells", "sheet": 0, "range": "A1:XFE1"])["error"])
        XCTAssertNotNil(call(h, ["method": "cells", "sheet": 0, "range": "A1:Z9999"])["error"], "too many cells at once")
        XCTAssertNotNil(call(h, ["method": "setInputs", "sheet": 0, "changes": ["ZZZZ1": "x"]])["error"])
        XCTAssertNotNil(call(h, ["method": "setInputs", "sheet": 0, "changes": ["A1": 5]])["error"])
        XCTAssertNotNil(call(h, ["method": "setInputs", "sheet": 0, "changes": "A1"])["error"])
        XCTAssertNotNil(call(h, ["method": "insertRows", "sheet": 0, "at": -1, "count": 1])["error"])
        XCTAssertNotNil(call(h, ["method": "insertRows", "sheet": 0, "at": 0, "count": 0])["error"])
        XCTAssertNotNil(call(h, ["method": "setColumnWidth", "sheet": 0, "column": 0, "width": 99999])["error"])
        XCTAssertNotNil(call(h, ["method": "setFont", "sheet": 0, "range": "A1", "bold": true])["error"], "a CSV holds no fonts")
        XCTAssertNotNil(call(h, ["method": "paste", "sheet": 0, "selection": "A1", "payload": "{\"cells\":5}"])["error"] ?? .null)
        XCTAssertNotNil(Bridge.open(Data("x".utf8), kind: "docx", name: "x")["error"])
        XCTAssertNotNil(Bridge.open(Data("not a zip".utf8), kind: "xlsx", name: "x")["detail"])
        guard case .failure = Bridge.save(h, kind: "ods") else { return XCTFail("ods can't be written") }
        guard case .failure = Bridge.save(424_242, kind: "csv") else { return XCTFail("no such document") }
        // Nothing above changed the file.
        XCTAssertEqual(call(h, ["method": "info"])["edited"], false)
    }

    func testAPayloadFromSomewhereElseIsReadAsNothingRatherThanTrusted() throws {
        let h = try open("1\n")
        for payload in [#"{"cells":[["x"]],"row":-5,"col":0}"#, #"{"cells":[[1]],"row":0,"col":0}"#, #"{"row":0}"#, "[]", "zzz"] {
            let answer = call(h, ["method": "paste", "sheet": 0, "selection": "C3", "payload": .string(payload), "text": "ok"])
            XCTAssertNil(answer["error"], payload)
        }
    }

    // MARK: Documents

    func testOpeningGivesTheSheetsAndTheirSize() throws {
        let opened = Bridge.open(Data("Item,Qty\nTea,2\nCoffee,3\n".utf8), kind: "csv", name: "Orders")
        handles.append(Int(opened["handle"]?.number ?? 0))
        XCTAssertEqual(opened["name"], "Orders")
        XCTAssertEqual(opened["kind"], "csv")
        XCTAssertEqual(opened["sheets"]?.array?.first?["rows"], 3)
        XCTAssertEqual(opened["sheets"]?.array?.first?["cols"], 2)
        XCTAssertEqual(opened["edited"], false)
        XCTAssertEqual(opened["headerRow"], true)
        XCTAssertNil(opened["converted"])
    }

    func testCellsComeWithTheirKind() throws {
        let h = try open("Tea,2,=1=1,=1/0\n")
        let row = call(h, ["method": "cells", "sheet": 0, "range": "A1:D1"])["cells"]?.array ?? []
        XCTAssertEqual(row.compactMap { $0.array?[3].number }, [1, 2, 3, 4])
        XCTAssertEqual(row.compactMap { $0.array?[2].string }, ["Tea", "2", "TRUE", "#DIV/0!"])
    }

    func testEditsUndoAndRedoAndKeepTheEditedFlag() throws {
        let h = try open("1,2\n=A1+B1\n")
        let typed = call(h, ["method": "setInputs", "sheet": 0, "changes": ["B1": "5"], "action": "Typing"])
        XCTAssertEqual(typed["edited"], true)
        XCTAssertEqual(typed["undo"], "Typing")
        XCTAssertEqual(shown(h, "A2"), ["A2": "6"])
        call(h, ["method": "insertRows", "sheet": 0, "at": 0, "count": 2])
        XCTAssertEqual(input(h, "A4"), "=A3+B3")
        XCTAssertEqual(call(h, ["method": "undo"])["redo"], "Insert Rows")
        XCTAssertEqual(input(h, "A2"), "=A1+B1")
        let back = call(h, ["method": "undo"])
        XCTAssertEqual(back["edited"], false, "back where the file was")
        XCTAssertEqual(back["undo"], .null)
        XCTAssertEqual(shown(h, "A2"), ["A2": "3"])
        XCTAssertEqual(call(h, ["method": "redo"])["edited"], true)
        XCTAssertEqual(shown(h, "A2"), ["A2": "6"])
        // Saved here, it's clean; one undo away from the save, it's edited again.
        XCTAssertEqual(Bridge.saved(h, kind: "csv", name: "Orders")["edited"], false)
        XCTAssertEqual(call(h, ["method": "undo"])["edited"], true)
    }

    func testUndoingAsFarAsTheListGoesAfterItWasTrimmedIsStillEdited() throws {
        let h = try open("0\n")
        let doc = try XCTUnwrap(Bridge.document(h))
        for i in 1...(Document.undoLevels + 50) { doc.setInputs([CellAddress(row: 0, col: 0): String(i)], sheet: 0, action: "Typing") }
        while doc.undo() != nil {}
        XCTAssertEqual(doc.workbook.input(sheet: 0, CellAddress(row: 0, col: 0)), "50")
        XCTAssertTrue(doc.isEdited, "the first 50 edits are still in the sheet")
    }

    func testAFileChangedElsewhereNeverReplacesUnsavedWork() throws {
        let h = try open("1\n")
        call(h, ["method": "setInputs", "sheet": 0, "changes": ["A1": "mine"]])
        XCTAssertNotNil(Bridge.reload(h, data: Data("theirs\n".utf8), kind: "csv", name: "Orders", saved: false)["error"])
        XCTAssertEqual(input(h, "A1"), "mine")
        XCTAssertEqual(call(h, ["method": "info"])["undo"], "Typing")
    }

    func testARestoredDraftShowsAsEditedUntilSaved() throws {
        let h = try open("1\n")
        XCTAssertEqual(call(h, ["method": "markUnsaved"])["edited"], true)
        XCTAssertEqual(Bridge.saved(h, kind: "csv", name: "Orders")["edited"], false)
    }

    func testAnUnsavedDocumentIsEditedFromTheStart() {
        let blank = Bridge.blank(name: "")
        handles.append(Int(blank["handle"]?.number ?? 0))
        XCTAssertEqual(blank["edited"], true)
        XCTAssertEqual(blank["name"], "Untitled")
    }

    func testSavingAnUneditedFileGivesBackItsBytes() throws {
        let csv = "name;qty\r\n007;\"3;4\"\r\n"
        let h = try open(csv)
        guard case .success(let bytes) = Bridge.save(h, kind: "csv") else { return XCTFail("not saved") }
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), csv)
        guard case .success(let xlsx) = Bridge.save(h, kind: "xlsx") else { return XCTFail("not saved") }
        // Save As in another format reads the file as written, and starts the undo list over.
        call(h, ["method": "setInputs", "sheet": 0, "changes": ["A2": "8"]])
        let reloaded = Bridge.reload(h, data: xlsx, kind: "xlsx", name: "Orders", saved: true)
        XCTAssertEqual(reloaded["kind"], "xlsx")
        XCTAssertEqual(reloaded["edited"], false)
        XCTAssertEqual(reloaded["undo"], .null)
        XCTAssertEqual(input(h, "A2"), "'007", "text that looks like a number, as Excel shows it")
    }

    func testAFileChangedElsewhereSaysWhichCellsChanged() throws {
        let h = try open("1,2\n3,4\n")
        let answer = Bridge.reload(h, data: Data("1,2\n3,9\n".utf8), kind: "csv", name: "Orders", saved: false)
        XCTAssertEqual(answer["changed"], ["B2"])
        XCTAssertEqual(shown(h, "B2"), ["B2": "9"])
        XCTAssertNotNil(Bridge.reload(h, data: Data("PK\u{3}\u{4}half".utf8), kind: "xlsx", name: "Orders", saved: false)["error"])
    }

    func testARefusedEditRecordsNothingAndSaysWhichCellsRefusedIt() throws {
        let h = try open("1\n2\n")
        let doc = try XCTUnwrap(Bridge.document(h))
        let range = CellRange(CellAddress(row: 0, col: 2), CellAddress(row: 2, col: 2))
        XCTAssertEqual(doc.attempt("Paste", sheet: 0) { _ in range }, range)
        XCTAssertNil(doc.undoName)
        XCTAssertFalse(doc.isEdited)
        let answer = Bridge.edited(doc, 0, range)
        XCTAssertEqual(answer["refused"], "C1:C3")
        XCTAssertEqual(answer["title"], "You can't change part of an array formula.")
        XCTAssertEqual(answer["message"]?.string?.hasPrefix("Cells C1:C3 hold one array formula."), true)
        // A spilled list is one formula; its cells hold nothing of their own.
        call(h, ["method": "setInputs", "sheet": 0, "changes": ["C1": "=SEQUENCE(3)"]])
        XCTAssertEqual(shown(h, "C1:C3"), ["C1": "1", "C2": "2", "C3": "3"])
    }

    func testFillSortFindAndStatus() throws {
        let h = try open("Item,Qty\nb,3\na,2\nc,=B2+B3\n")
        let sorted = call(h, ["method": "sort", "sheet": 0, "selection": "A1", "cells": true, "column": 0, "ascending": true])
        XCTAssertEqual(sorted["sorted"], true)
        XCTAssertEqual(sorted["rows"], [1, 4])
        XCTAssertEqual(shown(h, "A2:A4").values.sorted(), ["a", "b", "c"])
        XCTAssertEqual(input(h, "A2"), "a")
        let found = call(h, ["method": "find", "sheet": 0, "query": "c", "after": "A1"])
        XCTAssertEqual(found["cell"], "A4")
        XCTAssertEqual(call(h, ["method": "matches", "sheet": 0, "query": "b"])["cells"], ["A3", "B4"], "formulas are searched too")
        let status = call(h, ["method": "status", "sheet": 0, "selection": "B2:B3"])
        XCTAssertEqual(status["figures"]?.array?.first, ["Sum", "5"])
        call(h, ["method": "setInputs", "sheet": 0, "changes": ["D2": "=B2*2", "D3": "", "D4": ""]])
        call(h, ["method": "fill", "sheet": 0, "range": "D2:D4", "down": true])
        XCTAssertEqual(input(h, "D4"), "=B4*2")
        let replaced = call(h, ["method": "replaceAll", "sheet": 0, "query": "a", "replacement": "z"])
        XCTAssertEqual(replaced["status"], "Replaced in 1 cell")
        XCTAssertEqual(replaced["undo"], "Replace All")
    }

    func testCopyAndPasteBetweenWindowsAndACutMovesInTheSame() throws {
        let one = try open("2,=A1*2\n", name: "One")
        let two = try open("", name: "Two")
        let copied = call(one, ["method": "copy", "sheet": 0, "range": "A1:B1"])
        XCTAssertEqual(copied["text"], "2\t4")
        let payload = try XCTUnwrap(copied["payload"]?.string)
        let pasted = call(two, ["method": "paste", "sheet": 0, "selection": "C3", "payload": .string(payload), "text": "2\t4"])
        XCTAssertEqual(pasted["select"], "C3:D3")
        XCTAssertEqual(input(two, "D3"), "=C3*2")

        let cut = call(one, ["method": "cut", "sheet": 0, "range": "A1"])
        XCTAssertEqual(input(one, "A1"), "")
        let moved = call(one, ["method": "paste", "sheet": 0, "selection": "F5", "payload": cut["payload"] ?? .null])
        XCTAssertEqual(moved["select"], "F5")
        XCTAssertEqual(input(one, "B1"), "=F5*2", "the formula follows a moved cell")
        // Pasting again copies from the new place.
        let again = try XCTUnwrap(moved["payload"]?.string.flatMap { Clipboard.decode(Data($0.utf8)) })
        XCTAssertEqual(again["cut"] as? Bool, false)
    }

    func testFontsAndWidthsInAWorkbook() throws {
        let h = try open("1\n")
        guard case .success(let xlsx) = Bridge.save(h, kind: "xlsx") else { return XCTFail("not saved") }
        let opened = Bridge.open(xlsx, kind: "xlsx", name: "Book")
        let w = Int(opened["handle"]?.number ?? 0)
        handles.append(w)
        XCTAssertEqual(opened["fonts"], true)
        call(w, ["method": "setFont", "sheet": 0, "range": "A1", "bold": true, "size": 14, "action": "Bold"])
        XCTAssertEqual(call(w, ["method": "font", "sheet": 0, "cell": "A1"])["font"]?["bold"], true)
        XCTAssertEqual(call(w, ["method": "font", "sheet": 0, "cell": "A1"])["font"]?["size"], 14)
        let cells = call(w, ["method": "cells", "sheet": 0, "range": "A1"])
        XCTAssertEqual(cells["fonts"]?.array?.count, 1)
        call(w, ["method": "setColumnWidth", "sheet": 0, "column": 2, "width": 20])
        XCTAssertEqual(call(w, ["method": "columnWidths", "sheet": 0])["widths"], ["2": 20])
        XCTAssertEqual(call(w, ["method": "undo"])["redo"], "Column Width")
    }

    // MARK: The assistant

    func reply(_ content: String, stop: String) -> String {
        #"{"content":\#(content),"stop_reason":"\#(stop)","left":{"free":4,"paid":0}}"#
    }

    func testAQuestionRunsItsToolsOnTheOpenDocumentAndUndoesInOneStep() throws {
        let h = try open("Cafe,Bags\nHarbor,6\n")
        let a = Bridge.newAssistant()
        defer { Bridge.closeAssistant(a) }
        func step(_ request: JSON) -> JSON { JSON.parse(Bridge.assistant(a, request.line)) ?? .null }

        XCTAssertEqual(step(["method": "ask", "question": "Harbor had 8 bags"])["next"], "credentials")
        let post = step(["method": "credentials", "fields": ["storeIdKey": "key-1"]])
        XCTAssertEqual(post["next"], "post")
        XCTAssertEqual(post["path"], "ask")
        let body = try XCTUnwrap(post["body"]?.string.flatMap(JSON.parse))
        XCTAssertEqual(body["storeIdKey"], "key-1")
        XCTAssertNil(body["appTransaction"])

        let tools = step(["method": "receive", "status": 200, "body": .string(reply(
            #"[{"type":"tool_use","id":"t1","name":"write_cells","input":{"cells":{"B2":8}}},{"type":"tool_use","id":"t2","name":"write_cells","input":{"cells":{"C2":"=B2*2"}}}]"#,
            stop: "tool_use"))])
        XCTAssertEqual(tools["next"], "runTools")
        XCTAssertEqual(tools["left"]?["free"], 4)
        var results: [JSON] = []
        for c in tools["calls"]?.array ?? [] {
            let ran = call(h, ["method": "runTool", "question": "q1", "tool": c["name"] ?? .null, "input": c["input"] ?? .null])
            XCTAssertEqual(ran["isError"], false, "\(ran)")
            results.append(["text": ran["text"] ?? "", "isError": ran["isError"] ?? false])
        }
        XCTAssertEqual(shown(h, "B2:C2"), ["B2": "8", "C2": "16"])
        XCTAssertEqual(step(["method": "toolResults", "results": .array(results)])["next"], "credentials")
        XCTAssertEqual(step(["method": "credentials", "fields": ["storeIdKey": "key-1"]])["next"], "post")
        let answered = step(["method": "receive", "status": 200, "body": .string(reply(#"[{"type":"text","text":"Done: 8 bags."}]"#, stop: "end_turn"))])
        XCTAssertEqual(answered["next"], "answered")
        XCTAssertEqual(answered["text"], "Done: 8 bags.")
        XCTAssertEqual(answered["canResume"], false)

        // Both writes are one step.
        let undone = call(h, ["method": "undo"])
        XCTAssertEqual(undone["redo"], "Assistant Changes")
        XCTAssertEqual(undone["undo"], .null)
        XCTAssertEqual(shown(h, "B2:C2"), ["B2": "6"])
    }

    func testARefusedToolGoesBackToTheModelAndChangesNothing() throws {
        let h = try open("1\n")
        let ran = call(h, ["method": "runTool", "question": "q", "tool": "write_cells", "input": ["cells": ["not a cell": 1]]])
        XCTAssertEqual(ran["isError"], true)
        XCTAssertNotNil(ran["text"]?.string)
        XCTAssertEqual(ran["edited"], false)
    }

    func testAnUnacceptedRecordIsAskedForAgainOnceAndALostConnectionCanBeResumed() {
        let loop = AssistantLoop()
        XCTAssertEqual(loop.ask("hi"), .credentials(refresh: false))
        guard case .post = loop.credentials(["appTransaction": "old"]) else { return XCTFail("expected a post") }
        XCTAssertEqual(loop.receive(status: 401, body: Data(#"{"error":"unverified"}"#.utf8)), .credentials(refresh: true))
        guard case .post = loop.credentials(["appTransaction": "new"]) else { return XCTFail("expected a post") }
        XCTAssertEqual(loop.receive(status: 401, body: Data(#"{"error":"unverified"}"#.utf8)), .failed(.server(code: "unverified", left: nil)))
        XCTAssertFalse(loop.canResume)

        _ = loop.ask("again")
        _ = loop.credentials([:])
        XCTAssertEqual(loop.failed(.offline), .failed(.offline))
        XCTAssertTrue(loop.canResume)
        XCTAssertEqual(loop.resume(), .credentials(refresh: false))
        loop.stop()
        XCTAssertFalse(loop.canResume)
    }

    func testWhatsLeftAndBuyingGoThroughTheSameSteps() throws {
        let a = Bridge.newAssistant()
        defer { Bridge.closeAssistant(a) }
        func step(_ request: JSON) -> JSON { JSON.parse(Bridge.assistant(a, request.line)) ?? .null }
        XCTAssertEqual(step(["method": "refreshLeft"])["next"], "credentials")
        let post = step(["method": "credentials", "fields": ["storeIdKey": "k"]])
        XCTAssertEqual(post["path"], "questions")
        let left = step(["method": "receive", "status": 200, "body": #"{"left":{"free":2,"paid":10},"packs":[{"product":"q25","questions":25}]}"#])
        XCTAssertEqual(left["next"], "left")
        XCTAssertEqual(left["left"]?["paid"], 10)
        XCTAssertEqual(left["packs"]?.array?.first?["questions"], 25)

        _ = step(["method": "credit", "fields": ["msPurchase": "receipt"]])
        let credit = step(["method": "credentials", "fields": ["storeIdKey": "k"]])
        XCTAssertEqual(credit["path"], "purchases")
        let sent = try XCTUnwrap(credit["body"]?.string.flatMap(JSON.parse))
        XCTAssertEqual(sent["msPurchase"], "receipt")
        XCTAssertEqual(sent["storeIdKey"], "k")
        XCTAssertNotNil(step(["method": "bogus"])["error"])
        XCTAssertNotNil(JSON.parse(Bridge.assistant(999_999, #"{"method":"reset"}"#))?["error"])
    }
}
