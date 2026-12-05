import AppKit
import XCTest
import SheetAgent
@testable import LeanSheets
@testable import SheetCore

/// The assistant in a window, with a stand-in for its server: what a question does to the open document, what
/// Undo takes back, and what the panel says when something stops it.
@MainActor
final class AssistantTests: XCTestCase {
    /// Answers each request with the next scripted reply. `before` runs on the main thread ahead of a reply,
    /// for something the person does while the assistant is working.
    final class Server: AssistantTransport {
        var replies: [(status: Int, body: String)]
        var requests: [JSON] = []
        var before: [Int: @MainActor () -> Void] = [:]

        init(_ replies: [(Int, String)]) { self.replies = replies.map { (status: $0.0, body: $0.1) } }

        func post(_ path: String, body: Data) async throws -> (status: Int, body: Data) {
            if let act = before[requests.count] { await act() }
            requests.append(JSON.parse(String(decoding: body, as: UTF8.self)) ?? .null)
            guard !replies.isEmpty else { throw AssistantFailure.offline }
            let reply = replies.removeFirst()
            if reply.status == 0 { throw AssistantFailure.offline }
            return (reply.status, Data(reply.body.utf8))
        }
    }

    func write(_ cells: String, id: String = "t1") -> (Int, String) {
        (200, #"{"content":[{"type":"tool_use","id":"\#(id)","name":"write_cells","input":{"cells":\#(cells)}}],"stop_reason":"tool_use","left":{"free":19,"paid":0}}"#)
    }

    func say(_ text: String) -> (Int, String) {
        (200, #"{"content":[{"type":"text","text":"\#(text)"}],"stop_reason":"end_turn","left":{"free":19,"paid":0}}"#)
    }

    /// A stand-in for the App Store: one price for every pack, and a purchase that is announced as the real one is.
    final class Shop: QuestionSelling {
        var started = false
        var bought: [String] = []
        func start() { started = true }
        func offers(for packs: [QuestionPack]) async -> [PackOffer] { packs.map { PackOffer(pack: $0, price: "$4.99") } }
        func buy(_ pack: QuestionPack) async throws -> PurchaseOutcome {
            bought.append(pack.product)
            NotificationCenter.default.post(name: .questionsLeftChanged, object: nil)
            return .added
        }
    }

    func assistant(_ s: Session, _ server: Server, offered: Bool = true, consent: Bool = true, shop: Shop? = nil) -> AssistantController {
        let controller = AssistantController(host: s.controller, transport: server, record: { _ in "record" }, offered: offered, store: shop ?? Shop())
        controller.hasConsent = { consent }
        return controller
    }

    /// Every word showing in the panel, buttons included.
    func words(_ view: NSView) -> [String] {
        var own: [String] = []
        if let field = view as? NSTextField, !field.stringValue.isEmpty { own.append(field.stringValue) }
        if let button = view as? NSButton, !button.title.isEmpty { own.append(button.title) }
        if let label = view.accessibilityLabel(), !(view is NSControl), !label.isEmpty { own.append(label) }
        return own + view.subviews.flatMap(words)
    }

    func button(_ title: String, in view: NSView) -> NSButton? {
        (view as? NSButton).flatMap { $0.title == title ? $0 : nil } ?? view.subviews.lazy.compactMap { self.button(title, in: $0) }.first
    }

    func testAnAnswersChangesShowInTheSheetAndUndoTogether() async throws {
        let s = try Session()
        let server = Server([write(#"{"A1":10}"#), write(#"{"B1":1}"#, id: "t2"), say("A1 is 10 and B1 is 1.")])
        let assistant = assistant(s, server)

        assistant.send("Change the first row.")
        await assistant.finish()

        XCTAssertEqual(s.value("A1"), .number(10))
        XCTAssertEqual(s.value("B1"), .number(1))
        XCTAssertEqual(s.value("H1"), .number(20))
        // The cells written and the formulas that follow from them stay lit: the row itself, H1, and the array in D5.
        XCTAssertTrue(s.grid.lit.isSuperset(of: ["A1", "B1", "H1", "D5", "G5"].map(Session.address)), "\(s.grid.lit)")
        XCTAssertFalse(s.grid.lit.contains(Session.address("A2")))
        XCTAssertTrue(s.document.isDocumentEdited)
        let said = words(assistant.panel)
        XCTAssertTrue(said.contains("Change the first row."), "\(said)")
        XCTAssertTrue(said.contains("write_cells A1 = 10"), "\(said)")
        XCTAssertTrue(said.contains("write_cells B1 = 1"), "\(said)")
        XCTAssertTrue(said.contains("A1 is 10 and B1 is 1."), "\(said)")
        XCTAssertTrue(said.contains("19 free questions left"), "\(said)")

        // The question as sent says what the person was looking at.
        XCTAssertEqual(server.requests[0]["messages"]?.array?.first?["content"],
                       "[In Lean Sheets: the file is Untitled, the sheet in view is \"Sheet1\", and A1 is selected.]\n\nChange the first row.")

        // One Undo takes back both writes, and nothing is left to undo.
        XCTAssertEqual(s.document.undoManager?.undoActionName, "Assistant Changes")
        s.undo()
        XCTAssertEqual(s.values("A1:B1"), [.number(2), .number(3)])
        XCTAssertEqual(s.value("H1"), .number(4))
        XCTAssertTrue(s.grid.lit.isEmpty)
        XCTAssertFalse(s.canUndo)
        s.redo()
        XCTAssertEqual(s.values("A1:B1"), [.number(10), .number(1)])
    }

    func testWhatThePersonTypesWhileItWorksKeepsItsOwnPlaceInUndo() async throws {
        let s = try Session()
        let server = Server([write(#"{"A1":10}"#), write(#"{"B1":1}"#, id: "t2"), say("Done.")])
        // After the assistant's first write and before its second, the person types in C1.
        server.before[1] = { s.type("9", in: "C1") }
        let assistant = assistant(s, server)

        assistant.send("Change the first row.")
        await assistant.finish()
        XCTAssertEqual(s.values("A1:C1"), [.number(10), .number(1), .number(9)])

        s.undo()  // the assistant's second write
        XCTAssertEqual(s.values("A1:C1"), [.number(10), .number(3), .number(9)])
        s.undo()  // the typing
        XCTAssertEqual(s.values("A1:C1"), [.number(10), .number(3), .empty])
        s.undo()  // the assistant's first write
        XCTAssertEqual(s.values("A1:C1"), [.number(2), .number(3), .empty])
        XCTAssertFalse(s.canUndo)
    }

    func testAToolThatsRefusedChangesNothingAndLeavesNothingToUndo() async throws {
        let s = try Session()
        // D6 is the middle of an array formula, which can't be changed in part.
        let server = Server([write(#"{"D6":1}"#), say("That cell is part of an array formula.")])
        let assistant = assistant(s, server)
        assistant.send("Set D6 to 1.")
        await assistant.finish()
        XCTAssertEqual(s.value("D6"), .number(20))
        XCTAssertFalse(s.canUndo)
        XCTAssertFalse(s.document.isDocumentEdited)
        XCTAssertEqual(server.requests[1]["messages"]?.array?.last?["content"]?.array?.first?["is_error"], true)
    }

    func testNothingIsSentBeforeThePersonAgrees() async throws {
        let s = try Session()
        s.show()
        let server = Server([say("Hello.")])
        let assistant = assistant(s, server, consent: false)
        assistant.opened()
        assistant.send("What's in A1?")
        await assistant.finish()
        let asked = s.dismissAlert() ?? ""
        XCTAssertTrue(asked.contains("Send cells to the assistant?"), asked)
        XCTAssertTrue(asked.contains("Anthropic"), asked)
        XCTAssertTrue(server.requests.isEmpty)
        XCTAssertFalse(assistant.isWorking)
    }

    func testACopyFromOutsideTheAppStoreSaysSoAndSendsNothing() async throws {
        let s = try Session()
        let server = Server([say("Hello.")])
        let assistant = assistant(s, server, offered: false)
        assistant.opened()
        assistant.send("What's in A1?")
        await assistant.finish()
        XCTAssertTrue(server.requests.isEmpty)
        XCTAssertTrue(words(assistant.panel).contains { $0.contains("Mac App Store") })
    }

    func testAQuestionThatLostItsConnectionIsKeptAndTriedAgain() async throws {
        let s = try Session()
        let server = Server([write(#"{"A1":10}"#), (0, ""), say("A1 is 10.")])
        let assistant = assistant(s, server)
        assistant.send("Make A1 ten.")
        await assistant.finish()
        let said = words(assistant.panel)
        XCTAssertTrue(said.contains { $0.hasPrefix("There's no connection to the assistant. Your question is kept.") && $0.contains("Undo takes it back") }, "\(said)")

        let again = try XCTUnwrap(button("Try Again", in: assistant.panel))
        again.performClick(nil)
        await assistant.finish()
        XCTAssertTrue(words(assistant.panel).contains("A1 is 10."))
        // The write isn't made twice: the question carried on from where it stopped.
        XCTAssertEqual(server.requests.count, 3)
        s.undo()
        XCTAssertEqual(s.value("A1"), .number(2))
        XCTAssertFalse(s.canUndo)
    }

    /// Lets the panel's own follow-up work (asking the shop, hearing of a purchase) run to its end.
    func settle(_ assistant: AssistantController) async throws {
        for _ in 0..<6 {
            try await Task.sleep(nanoseconds: 80_000_000)
            await assistant.finish()
        }
    }

    func testOutOfQuestionsOffersAPackAndBuyingOneAnswersTheQuestionThatWaited() async throws {
        let s = try Session()
        let packs = #""packs":[{"product":"pack.200","questions":200}]"#
        let server = Server([
            (402, #"{"error":"no_questions","left":{"free":0,"paid":0}}"#),
            // What's on sale was never heard, so it's asked for when the pack is to be offered.
            (200, #"{"left":{"free":0,"paid":0},\#(packs)}"#),
            // After the purchase, what's left is asked again, and the question that waited is carried on.
            (200, #"{"left":{"free":0,"paid":200},\#(packs)}"#),
            (200, #"{"content":[{"type":"text","text":"A1 holds 2."}],"stop_reason":"end_turn","left":{"free":0,"paid":199}}"#),
        ])
        let shop = Shop()
        let assistant = assistant(s, server, shop: shop)
        assistant.send("What's in A1?")
        try await settle(assistant)
        var said = words(assistant.panel)
        XCTAssertTrue(said.contains { $0.hasPrefix("Your free questions are used up. Your question is kept") }, "\(said)")
        XCTAssertTrue(said.contains("No questions left"), "\(said)")

        let buy = try XCTUnwrap(button("200 questions  $4.99", in: assistant.panel), "\(said)")
        buy.performClick(nil)
        try await settle(assistant)
        XCTAssertEqual(shop.bought, ["pack.200"])
        said = words(assistant.panel)
        XCTAssertTrue(said.contains("A1 holds 2."), "\(said)")
        XCTAssertTrue(said.contains("199 questions left"), "\(said)")
        // The question that waited was sent once more, as the same question, not asked anew.
        XCTAssertEqual(server.requests.count, 4)
        XCTAssertEqual(server.requests[3]["turn"], server.requests[0]["turn"])
    }

    func testWithNoStoreToAskItSaysMoreCantBeBought() async throws {
        let s = try Session()
        let server = Server([(402, #"{"error":"no_questions","left":{"free":0,"paid":0}}"#), (200, #"{"left":{"free":0,"paid":0},"packs":[]}"#)])
        let assistant = assistant(s, server)
        assistant.send("What's in A1?")
        try await settle(assistant)
        let said = words(assistant.panel)
        XCTAssertTrue(said.contains { $0.hasSuffix("More can't be bought right now.") }, "\(said)")
    }

    func testItOnlySaysAQuestionWasntCountedWhenTheCountSaysSo() async throws {
        // Refused on the first step: the server gave the question back, and what's left shows it.
        let s = try Session()
        let first = Server([(200, #"{"left":{"free":20,"paid":0}}"#), (422, #"{"error":"refused","left":{"free":20,"paid":0}}"#)])
        let a = assistant(s, first)
        a.opened()
        try await settle(a)
        a.send("Something it won't do.")
        try await settle(a)
        XCTAssertTrue(words(a.panel).contains("The assistant can't help with that. The question wasn't counted."), "\(words(a.panel))")

        // Refused after a step that worked: the question stays counted, so nothing is claimed.
        let t = try Session()
        let later = Server([(200, #"{"left":{"free":20,"paid":0}}"#), write(#"{"A1":10}"#), (422, #"{"error":"refused","left":{"free":19,"paid":0}}"#)])
        let b = assistant(t, later)
        b.opened()
        try await settle(b)
        b.send("Change A1, then something it won't do.")
        try await settle(b)
        let said = words(b.panel)
        XCTAssertTrue(said.contains("The assistant can't help with that. What it had already changed is still in the sheet, and Undo takes it back."), "\(said)")
        XCTAssertFalse(said.contains { $0.contains("wasn't counted") }, "\(said)")
    }

    func testClosingTheWindowWhileItWorksStopsTheQuestion() async throws {
        var s: Session? = try Session()
        let server = Server([write(#"{"A1":10}"#), write(#"{"B1":1}"#, id: "t2"), say("Done.")])
        let assistant = assistant(s!, server)
        weak var window = s!.controller
        // After the first write, the window closes and everything that held the sheet lets go of it.
        server.before[1] = {
            s?.controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
            assistant.close()
            s = nil
        }
        assistant.send("Change the first row.")
        await assistant.finish()
        try await settle(assistant)
        XCTAssertNil(window)
        XCTAssertFalse(assistant.isWorking)
        // The second write was never run, and nothing was asked after the window went.
        XCTAssertLessThanOrEqual(server.requests.count, 2)
    }

    func testAToolCallIsShownInAFewWords() {
        func chip(_ name: String, _ input: JSON) -> String { AssistantController.chip(AssistantToolCall(id: "t", name: name, input: input)) }
        XCTAssertEqual(chip("describe_workbook", [:]), "describe_workbook")
        XCTAssertEqual(chip("read_range", ["range": "A1:F40"]), "read_range A1:F40")
        XCTAssertEqual(chip("read_range", [:]), "read_range")
        XCTAssertEqual(chip("find", ["query": "Harbor"]), "find \"Harbor\"")
        XCTAssertEqual(chip("write_cells", ["cells": ["D2": 8]]), "write_cells D2 = 8")
        XCTAssertEqual(chip("write_cells", ["cells": ["F20": "=SUM(F2:F16)"]]), "write_cells F20 = =SUM(F2:F16)")
        XCTAssertEqual(chip("write_cells", ["cells": ["D2": 8, "D3": 9]]), "write_cells 2 cells")
        XCTAssertEqual(chip("write_cells", ["start": "A20", "rows": [[1, 2], [3, 4]]]), "write_cells 4 cells")
        XCTAssertEqual(chip("insert", ["row": 5]), "insert row 5")
        XCTAssertEqual(chip("delete", ["column": "C", "count": 2]), "delete 2 columns at C")
        XCTAssertEqual(chip("sort", ["column": "B"]), "sort by B")
    }

    func testThePanelOpensBesideTheSheetAndClosesAgain() throws {
        let s = try Session()
        s.show()
        UserDefaults.standard.removeObject(forKey: "AssistantOpen")
        let full = s.controller.content.scrollView.frame.width
        // The panel slides; where things end up is read once it has.
        func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        s.controller.toggleAssistant(nil)
        settle()
        XCTAssertTrue(s.controller.isAssistantShown)
        XCTAssertEqual(s.controller.content.scrollView.frame.width, full - 340)
        XCTAssertEqual(s.controller.assistant.panel.frame.minX, full - 340)
        s.controller.toggleAssistant(nil)
        settle()
        XCTAssertFalse(s.controller.isAssistantShown)
        XCTAssertEqual(s.controller.content.scrollView.frame.width, full)
        UserDefaults.standard.removeObject(forKey: "AssistantOpen")
    }
}
