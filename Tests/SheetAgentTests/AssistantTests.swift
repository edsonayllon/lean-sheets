import XCTest
import SheetCore
@testable import SheetAgent

/// The assistant's conversation with its server, against a stand-in server that answers from a script, and the
/// tools run on a workbook held in memory, as the app runs them on the one in a window.
@MainActor
final class AssistantTests: XCTestCase {
    /// Answers each request with the next scripted reply and keeps what it was sent.
    final class Server: AssistantTransport {
        var replies: [(status: Int, body: String)]
        var requests: [(path: String, body: JSON, text: String)] = []

        init(_ replies: [(Int, String)]) { self.replies = replies.map { (status: $0.0, body: $0.1) } }

        func post(_ path: String, body: Data) async throws -> (status: Int, body: Data) {
            let text = String(decoding: body, as: UTF8.self)
            requests.append((path, JSON.parse(text) ?? .null, text))
            guard !replies.isEmpty else { throw AssistantFailure.offline }
            let reply = replies.removeFirst()
            if reply.status == 0 { throw AssistantFailure.offline }
            return (reply.status, Data(reply.body.utf8))
        }
    }

    /// Orders: qty, price, a total per row and a sum under them.
    func book() -> Workbook {
        let book = Workbook(sheets: [Sheet(name: "Orders")], format: .xlsx)
        book.setInputs(sheet: 0, [
            CellAddress("A1")!: "Qty", CellAddress("B1")!: "Price", CellAddress("C1")!: "Total",
            CellAddress("A2")!: "6", CellAddress("B2")!: "48", CellAddress("C2")!: "=A2*B2",
            CellAddress("A3")!: "2", CellAddress("B3")!: "10", CellAddress("C3")!: "=A3*B3",
            CellAddress("C4")!: "=SUM(C2:C3)",
        ])
        return book
    }

    func session(_ server: Server, records: [String] = ["record"]) -> AssistantSession {
        var asked = 0
        return AssistantSession(transport: server) { refresh in
            defer { asked += 1 }
            return records[min(refresh ? 1 : 0, records.count - 1)]
        }
    }

    /// Runs each call on `book`, as the app does, and keeps the names of what ran.
    func runner(_ book: Workbook, ran: @escaping (String) -> Void = { _ in }) -> AssistantSession.ToolRunner {
        { call in
            ran(call.name)
            do { return (try SheetTools.call(call.name, call.input, on: book, named: "Orders.xlsx").text, false) }
            catch { return ((error as? SheetTools.Failure)?.message ?? "\(error)", true) }
        }
    }

    // A reply's content with things a careless round trip would change: an empty string, a number written
    // with a decimal point, an escaped letter and spacing of its own.
    let thinking = #"[ {"type":"thinking","thinking":"","signature":"abc+/="}, {"type":"tool_use","id":"toolu_1","name":"write_cells","input":{"cells":{"A2":8.0},"note":"café"}} ]"#

    func toolReply(_ content: String, free: Int = 19) -> String {
        #"{"content":\#(content),"stop_reason":"tool_use","left":{"free":\#(free),"paid":0}}"#
    }

    func textReply(_ text: String, free: Int = 19) -> String {
        #"{"content":[{"type":"text","text":"\#(text)"}],"stop_reason":"end_turn","left":{"free":\#(free),"paid":0}}"#
    }

    // MARK: The tools on an open workbook

    func testOpenToolsTakeNoPathAndNoDryRun() {
        XCTAssertEqual(SheetTools.openTools.map(\.name), SheetTools.tools.map(\.name))
        for tool in SheetTools.openTools {
            XCTAssertNil(tool.inputSchema["properties"]?["path"], tool.name)
            XCTAssertNil(tool.inputSchema["properties"]?["dry_run"], tool.name)
            XCTAssertFalse(tool.description.contains("saves the file"), tool.name)
            XCTAssertFalse(tool.inputSchema["required"]?.array?.contains("path") ?? true, tool.name)
        }
        XCTAssertEqual(SheetTools.tools.first?.inputSchema["required"], ["path"])
    }

    func testAWriteChangesTheOpenWorkbookAndSaysWhichCellsNowShowSomethingElse() throws {
        let book = book()
        let result = try SheetTools.call("write_cells", ["cells": ["A2": 8]], on: book, named: "Orders.xlsx")
        XCTAssertEqual(book.display(sheet: 0, CellAddress("C4")!).text, "404")
        // The cell written, and the two formulas that follow from it.
        XCTAssertEqual(result.change, SheetTools.Change(sheet: 0, cells: [CellAddress("A2")!, CellAddress("C2")!, CellAddress("C4")!]))
        XCTAssertTrue(result.text.hasPrefix("Changed Orders.xlsx, which is open in Lean Sheets."), result.text)
        XCTAssertTrue(result.text.contains("Orders!C4\t308 → 404"), result.text)
    }

    func testReadingAnOpenWorkbookChangesNothingAndRowsMovingHaveNoCellList() throws {
        let book = book()
        let read = try SheetTools.call("read_range", ["range": "C4"], on: book, named: "Orders.xlsx")
        XCTAssertNil(read.change)
        XCTAssertEqual(read.text, "Orders!C4\n\tC\n4\t308\n\nFormulas:\nC4\t=SUM(C2:C3)")
        XCTAssertTrue(try SheetTools.call("describe_workbook", [:], on: book, named: "Orders.xlsx").text.hasPrefix("Orders.xlsx: Excel workbook, 1 sheet"))
        let inserted = try SheetTools.call("insert", ["row": 2], on: book, named: "Orders.xlsx")
        XCTAssertEqual(inserted.change, SheetTools.Change(sheet: 0, cells: nil))
        XCTAssertEqual(book.input(sheet: 0, CellAddress("A3")!), "6")
    }

    func testAnOpenWorkbookHasNoDryRunAndNoToolsButItsOwn() {
        let book = book()
        XCTAssertThrowsError(try SheetTools.call("write_cells", ["cells": ["A2": 8], "dry_run": true], on: book, named: "Orders.xlsx"))
        XCTAssertEqual(book.input(sheet: 0, CellAddress("A2")!), "6")
        XCTAssertThrowsError(try SheetTools.call("open_file", [:], on: book, named: "Orders.xlsx"))
    }

    // MARK: A question

    func testAQuestionRunsItsToolsAndSendsEachAnswerBackAsItCame() async throws {
        let server = Server([(200, toolReply(thinking)), (200, textReply("A2 is now 8, and the total is 404."))])
        let session = session(server)
        let book = book()
        var ran: [String] = []

        let answer = try await session.ask("Make the first order 8.", runTool: runner(book) { ran.append($0) })

        XCTAssertEqual(answer, "A2 is now 8, and the total is 404.")
        XCTAssertEqual(ran, ["write_cells"])
        XCTAssertEqual(book.input(sheet: 0, CellAddress("A2")!), "8")
        XCTAssertEqual(session.left, QuestionsLeft(free: 19, paid: 0))
        XCTAssertFalse(session.canResume)

        XCTAssertEqual(server.requests.map(\.path), ["ask", "ask"])
        let first = server.requests[0].body, second = server.requests[1].body
        XCTAssertEqual(first["appTransaction"], "record")
        XCTAssertEqual(first["messages"], [["role": "user", "content": "Make the first order 8."]])
        XCTAssertEqual(first["tools"]?.array?.count, 7)
        XCTAssertEqual(first["tools"]?.array?.first?["input_schema"]?["type"], "object")
        // Both steps are one question, and carry the same tools so the server can read them from cache.
        XCTAssertEqual(first["turn"], second["turn"])
        XCTAssertEqual(first["tools"], second["tools"])
        XCTAssertNotNil(first["turn"]?.string?.range(of: "^[A-Za-z0-9-]{8,64}$", options: .regularExpression))
        // The model's content is in the next request exactly as the server wrote it.
        XCTAssertTrue(server.requests[1].text.contains(#"{"role":"assistant","content":\#(thinking)}"#))
        let results = second["messages"]?.array?.last
        XCTAssertEqual(results?["role"], "user")
        XCTAssertEqual(results?["content"]?.array?.first?["type"], "tool_result")
        XCTAssertEqual(results?["content"]?.array?.first?["tool_use_id"], "toolu_1")
        XCTAssertNil(results?["content"]?.array?.first?["is_error"])
    }

    func testAToolThatRefusesIsToldToTheModelAsAnError() async throws {
        let call = #"[{"type":"tool_use","id":"toolu_9","name":"read_range","input":{"sheet":"Nope"}}]"#
        let server = Server([(200, toolReply(call)), (200, textReply("There is no such sheet."))])
        _ = try await session(server).ask("Read Nope.", runTool: runner(book()))
        let block = server.requests[1].body["messages"]?.array?.last?["content"]?.array?.first
        XCTAssertEqual(block?["is_error"], true)
        XCTAssertEqual(block?["content"], "There's no sheet named \"Nope\". The sheets are: Orders.")
    }

    func testALaterQuestionCarriesTheEarlierOnesAndIsAQuestionOfItsOwn() async throws {
        let server = Server([(200, textReply("308.")), (200, textReply("404.", free: 18))])
        let session = session(server)
        _ = try await session.ask("What's the total?", runTool: runner(book()))
        _ = try await session.ask("And if the first order were 8?", runTool: runner(book()))
        let second = server.requests[1].body
        XCTAssertEqual(second["messages"]?.array?.count, 3)
        XCTAssertEqual(second["messages"]?.array?.first?["content"], "What's the total?")
        XCTAssertNotEqual(server.requests[0].body["turn"], second["turn"])
        XCTAssertEqual(session.left?.free, 18)
    }

    func testALongConversationStartsOverInsteadOfGrowingWithoutEnd() async throws {
        let long = String(repeating: "x", count: 25_000)
        let server = Server([(200, textReply("a")), (200, textReply("b")), (200, textReply("c")), (200, textReply("d"))])
        let session = session(server)
        for question in [long, long, long, "Short."] { _ = try await session.ask(question, runTool: runner(book())) }
        XCTAssertEqual(server.requests[2].body["messages"]?.array?.count, 5)
        // The fourth would have carried over 60,000 bytes of earlier questions, so it's sent alone.
        XCTAssertEqual(server.requests[3].body["messages"], [["role": "user", "content": "Short."]])
    }

    func testAToolsAnswerIsCutToWhatAQuestionCanCarry() {
        let message = AssistantWire.results([(id: "t", text: String(repeating: "y", count: 50_000), isError: false)])
        let text = JSON.parse(message)?["content"]?.array?.first?["content"]?.string ?? ""
        XCTAssertLessThan(text.utf8.count, 8_100)
        XCTAssertTrue(text.hasSuffix("Ask for a smaller range to see the rest."))
        // The cut is by weight, not letters: text in a script that takes three bytes a letter is cut to the same weight.
        let wide = AssistantWire.results([(id: "t", text: String(repeating: "表", count: 20_000), isError: false)])
        let cut = JSON.parse(wide)?["content"]?.array?.first?["content"]?.string ?? ""
        XCTAssertLessThan(cut.utf8.count, 8_100)
        XCTAssertGreaterThan(cut.utf8.count, 6_000)
        XCTAssertTrue(cut.hasPrefix("表表"))
        XCTAssertEqual(JSON.parse(AssistantWire.results([(id: "t", text: "", isError: false)]))?["content"]?.array?.first?["content"], "(nothing)")
    }

    func testAQuestionThatReadsALotStaysInsideWhatTheServerTakes() async throws {
        // Every step reads as much as one tool may return, after an earlier question that was long but allowed.
        let call = #"[{"type":"tool_use","id":"t","name":"big","input":{}}]"#
        let server = Server([(200, textReply("Noted."))] + Array(repeating: (200, toolReply(call)), count: 9) + [(200, textReply("Done."))])
        let session = session(server)
        _ = try await session.ask(String(repeating: "z", count: 50_000), runTool: runner(book()))
        let answer = try await session.ask("Read everything.") { _ in (String(repeating: "表", count: 20_000), false) }
        XCTAssertEqual(answer, "Done.")
        for request in server.requests {
            // The server refuses a conversation over 120,000 bytes or 64 messages.
            let messages = request.body["messages"] ?? .null
            XCTAssertLessThan(messages.line.utf8.count, 120_000)
            XCTAssertLessThanOrEqual(messages.array?.count ?? 0, 64)
        }
        // The earlier questions were let go once this one needed the room.
        XCTAssertEqual(server.requests.last?.body["messages"]?.array?.first?["content"], "Read everything.")
    }

    func testAQuestionTooBigOnItsOwnStopsBeforeTheServerRefusesIt() async throws {
        // A model whose own turns are huge: nothing here can make them smaller.
        let huge = #"[{"type":"text","text":"\#(String(repeating: "w", count: 30_000))"},{"type":"tool_use","id":"t","name":"big","input":{}}]"#
        let server = Server(Array(repeating: (200, toolReply(huge)), count: 10))
        let session = session(server)
        do {
            _ = try await session.ask("Go on.") { _ in ("ok", false) }
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? AssistantFailure, .server(code: "too_much", left: QuestionsLeft(free: 19, paid: 0)))
        }
        XCTAssertFalse(session.canResume)
        XCTAssertLessThan(server.requests.count, 10)
        for request in server.requests { XCTAssertLessThan((request.body["messages"] ?? .null).line.utf8.count, 120_000) }
    }

    // MARK: When it goes wrong

    func testARecordTheServerWontTakeIsRefreshedOnce() async throws {
        let server = Server([(401, #"{"error":"unverified"}"#), (200, textReply("Done."))])
        let answer = try await session(server, records: ["old", "fresh"]).ask("Hello", runTool: runner(book()))
        XCTAssertEqual(answer, "Done.")
        XCTAssertEqual(server.requests.map { $0.body["appTransaction"] }, ["old", "fresh"])
        XCTAssertEqual(server.requests[0].body["turn"], server.requests[1].body["turn"])

        // Refused again with a fresh record, it's told to the person instead of asked for ever.
        let never = Server([(401, #"{"error":"unverified"}"#), (401, #"{"error":"unverified"}"#)])
        do {
            _ = try await session(never).ask("Hello", runTool: runner(book()))
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? AssistantFailure, .server(code: "unverified", left: nil))
        }
        XCTAssertEqual(never.requests.count, 2)
    }

    func testAStepThatFailsIsCarriedOnWithoutRunningItsToolsAgain() async throws {
        let server = Server([(200, toolReply(thinking)), (503, #"{"error":"busy","left":{"free":19,"paid":0}}"#), (200, textReply("Done."))])
        let session = session(server)
        let book = book()
        var ran = 0
        do {
            _ = try await session.ask("Make the first order 8.", runTool: runner(book) { _ in ran += 1 })
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? AssistantFailure, .server(code: "busy", left: QuestionsLeft(free: 19, paid: 0)))
        }
        XCTAssertTrue(session.canResume)

        let answer = try await session.resume(runTool: runner(book) { _ in ran += 1 })
        XCTAssertEqual(answer, "Done.")
        XCTAssertEqual(ran, 1)
        XCTAssertEqual(server.requests[1].text, server.requests[2].text)
        XCTAssertFalse(session.canResume)
    }

    func testAQuestionWithNoneLeftWaitsForMoreToBeBought() async throws {
        let server = Server([
            (402, #"{"error":"no_questions","left":{"free":0,"paid":0}}"#),
            (200, #"{"left":{"free":0,"paid":200}}"#),
            (200, textReply("308.", free: 0)),
        ])
        let session = session(server)
        do {
            _ = try await session.ask("What's the total?", runTool: runner(book()))
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? AssistantFailure, .server(code: "no_questions", left: QuestionsLeft(free: 0, paid: 0)))
        }
        XCTAssertEqual(session.left?.total, 0)
        let credited = try await session.credit(transaction: "signed")
        XCTAssertEqual(credited, QuestionsLeft(free: 0, paid: 200))
        XCTAssertEqual(server.requests[1].path, "purchases")
        XCTAssertEqual(server.requests[1].body, ["appTransaction": "record", "transaction": "signed"])
        let answer = try await session.resume(runTool: runner(book()))
        XCTAssertEqual(answer, "308.")
        XCTAssertEqual(server.requests[2].body["turn"], server.requests[0].body["turn"])
    }

    func testAQuestionThatCantBeCarriedOnIsDropped() async throws {
        for (status, code) in [(422, "refused"), (409, "too_many_steps"), (503, "unavailable"), (400, "invalid_request")] {
            let server = Server([(status, #"{"error":"\#(code)"}"#), (200, textReply("Fine."))])
            let session = session(server)
            do {
                _ = try await session.ask("Something", runTool: runner(book()))
                XCTFail("expected a failure")
            } catch {
                XCTAssertEqual(error as? AssistantFailure, .server(code: code, left: nil))
            }
            XCTAssertFalse(session.canResume, code)
            // And it isn't sent again with the next question.
            _ = try await session.ask("Something else", runTool: runner(book()))
            XCTAssertEqual(server.requests[1].body["messages"]?.array?.count, 1, code)
        }
    }

    func testNoConnectionCanBeTriedAgainAndNonsenseCant() async throws {
        let offline = Server([(0, "")])
        let session = session(offline)
        do { _ = try await session.ask("Hello", runTool: runner(book())); XCTFail("expected a failure") } catch {
            XCTAssertEqual(error as? AssistantFailure, .offline)
        }
        XCTAssertTrue(session.canResume)

        for body in ["<html>", #"{"content":[],"stop_reason":"tool_use"}"#, #"{"content":"text","stop_reason":"end_turn"}"#] {
            let server = Server([(200, body)])
            do { _ = try await self.session(server).ask("Hello", runTool: runner(book())); XCTFail("expected a failure") } catch {
                XCTAssertEqual(error as? AssistantFailure, .invalidResponse, body)
            }
        }
        // A gateway's error page isn't the server's own answer, but it does mean "later".
        XCTAssertEqual(AssistantWire.failure(status: 503, body: Data("<html>".utf8)), .server(code: "busy", left: nil))
    }

    func testAModelThatNeverStopsCallingToolsIsStopped() async throws {
        let call = #"[{"type":"tool_use","id":"t","name":"describe_workbook","input":{}}]"#
        let server = Server(Array(repeating: (200, toolReply(call)), count: 12))
        do { _ = try await session(server).ask("Loop", runTool: runner(book())); XCTFail("expected a failure") } catch {
            XCTAssertEqual(error as? AssistantFailure, .server(code: "too_many_steps", left: QuestionsLeft(free: 19, paid: 0)))
        }
        XCTAssertEqual(server.requests.count, 10)
    }

    // MARK: What's left

    func testWhatsLeftAndWhatsSoldComeFromTheServer() async throws {
        let server = Server([(200, #"{"left":{"free":3,"paid":40},"packs":[{"product":"com.leansheets.app.questions.200","questions":200},{"product":"bad"}]}"#)])
        let session = session(server)
        let left = try await session.refreshLeft()
        XCTAssertEqual(left, QuestionsLeft(free: 3, paid: 40))
        XCTAssertEqual(session.left?.total, 43)
        XCTAssertEqual(session.packs, [QuestionPack(product: "com.leansheets.app.questions.200", questions: 200)])
        XCTAssertEqual(server.requests[0].path, "questions")
        XCTAssertEqual(server.requests[0].body, ["appTransaction": "record"])
    }

    // MARK: Reading a value as written

    func testAValueIsTakenFromAnObjectExactlyAsWritten() {
        func raw(_ key: String, _ text: String) -> String? { AssistantWire.rawValue(of: key, in: Data(text.utf8)) }
        XCTAssertEqual(raw("content", #"{"a":1,"content":[{"x":"]}\"","n":1.0}],"b":2}"#), #"[{"x":"]}\"","n":1.0}]"#)
        XCTAssertEqual(raw("content", #" { "content" : [ 1 , 2 ] } "#), "[ 1 , 2 ]")
        XCTAssertEqual(raw("n", #"{"s":"content","n":12.50}"#), "12.50")
        XCTAssertEqual(raw("s", #"{"s":"a\\","t":1}"#), #""a\\""#)
        // A key inside a nested object isn't the object's own.
        XCTAssertNil(raw("content", #"{"a":{"content":1}}"#))
        XCTAssertNil(raw("content", #"["content"]"#))
        XCTAssertNil(raw("content", #"{"content":[1,2"#))
        XCTAssertNil(raw("content", ""))
    }
}
