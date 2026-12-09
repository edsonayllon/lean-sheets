import Foundation

/// The assistant inside the app, as a conversation with Lean Sheets' own server (`/api/v1`, described in
/// lean-sheets-website/functions/README.md). The server chooses the model and counts questions; this side holds
/// the conversation and runs the tools, because the spreadsheet is on the person's Mac.
///
/// Nothing here touches the network or the App Store itself: both are handed in, so the whole exchange is
/// tested on Linux with a stand-in server.

/// How many questions an install may still ask: the free ones every install starts with, then bought ones.
public struct QuestionsLeft: Equatable, Sendable {
    public var free: Int
    public var paid: Int
    public var total: Int { free + paid }

    public init(free: Int, paid: Int) {
        self.free = free
        self.paid = paid
    }

    init?(_ json: JSON?) {
        guard let free = json?["free"]?.number, let paid = json?["paid"]?.number else { return nil }
        self.init(free: max(0, Int(free)), paid: max(0, Int(paid)))
    }
}

/// A pack of questions the App Store sells, as the server names it: the server decides how many a product is worth.
public struct QuestionPack: Equatable, Sendable {
    public var product: String
    public var questions: Int
}

public enum AssistantFailure: Error, Equatable {
    /// The server answered with one of its error codes (`no_questions`, `busy`, ...).
    case server(code: String, left: QuestionsLeft?)
    /// The server couldn't be reached.
    case offline
    /// The answer wasn't what the server sends.
    case invalidResponse

    /// Whether the same question can be carried on from where it stopped, once whatever stopped it has passed
    /// (the connection is back, questions were bought). The server gave the failed step back.
    public var canResume: Bool {
        switch self {
        case .offline: return true
        case .server(let code, _): return ["busy", "failed", "no_questions", "daily_limit"].contains(code)
        case .invalidResponse: return false
        }
    }
}

/// How a request reaches the server: JSON by POST to a path under the API, answered with a status and JSON.
/// Throws `AssistantFailure.offline` when there's no connection.
public protocol AssistantTransport {
    func post(_ path: String, body: Data) async throws -> (status: Int, body: Data)
}

/// One call the model asks the app to run.
public struct AssistantToolCall: Equatable {
    public var id: String
    public var name: String
    public var input: JSON

    public init(id: String, name: String, input: JSON) {
        self.id = id
        self.name = name
        self.input = input
    }
}

extension AssistantToolCall {
    /// The call in a few words, as the panel and the website's replay show it: `write_cells D2 = 8`.
    public var chip: String {
        func short(_ text: String) -> String { text.count > 24 ? String(text.prefix(23)) + "…" : text }
        var detail = ""
        switch name {
        case "read_range":
            detail = input["range"]?.string ?? input["sheet"]?.string ?? ""
        case "find":
            detail = input["query"]?.string.map { "\"\(short($0))\"" } ?? ""
        case "write_cells":
            let cells = input["cells"]?.object ?? [:]
            let rows = input["rows"]?.array ?? []
            if rows.isEmpty, cells.count == 1, let (key, value) = cells.first {
                let typed: String
                switch value {
                case .string(let s): typed = s.isEmpty ? "(empty)" : s
                case .number(let n): typed = Int64(exactly: n).map(String.init) ?? String(n)
                case .bool(let b): typed = b ? "TRUE" : "FALSE"
                default: typed = "(empty)"
                }
                detail = "\(key) = \(short(typed))"
            } else {
                let count = cells.count + rows.reduce(0) { $0 + ($1.array?.count ?? 0) }
                detail = "\(count) cells"
            }
        case "insert", "delete":
            let count = input["count"]?.number.map { Int($0) } ?? 1
            if let row = input["row"]?.number { detail = count > 1 ? "\(count) rows at \(Int(row))" : "row \(Int(row))" }
            else if let column = input["column"]?.string { detail = count > 1 ? "\(count) columns at \(column)" : "column \(column)" }
        case "sort":
            detail = input["column"]?.string.map { "by \($0)" } ?? ""
        default: break
        }
        return detail.isEmpty ? name : "\(name) \(detail)"
    }
}

extension AssistantFailure {
    /// What the panel says when a question stops. `store` names where this copy came from ("the App Store",
    /// "the Microsoft Store"); `wrote` adds that what was already changed stays and can be undone; `notCounted`
    /// adds that the question wasn't counted, when that's known. Nil for running out of questions, which the
    /// panel answers by offering packs.
    public func message(store: String, wrote: Bool, notCounted: Bool, paidLeft: Int?) -> String {
        let stays = wrote ? " What it had already changed is still in the sheet, and Undo takes it back." : ""
        let counted = notCounted ? " The question wasn't counted." : ""
        switch self {
        case .offline:
            return "There's no connection to the assistant. Your question is kept." + stays
        case .invalidResponse:
            return "The assistant's answer couldn't be read. Try asking again." + stays
        case .server(let code, _):
            switch code {
            case "no_questions":
                return paidLeft == 0 ? "Your free questions are used up. Your question is kept, and is answered as soon as there are more."
                                     : "You're out of questions. Your question is kept, and is answered as soon as there are more."
            case "busy": return "The assistant is busy. Try again in a moment." + stays
            case "failed": return "Something went wrong on the assistant's side." + stays
            case "daily_limit": return "That's all for today. The assistant is back tomorrow." + stays
            case "too_many_steps": return "That took more steps than one question allows. Ask for it in smaller parts." + stays
            case "too_long": return "The answer was too long to send. Ask for less at once." + stays
            case "refused": return "The assistant can't help with that." + counted + stays
            case "unverified":
                return "This copy of Lean Sheets couldn't be confirmed with \(store), so the assistant can't answer from it. Signing in to \(store) and asking again usually fixes it."
            case "unavailable": return "The assistant is switched off for now." + counted + stays
            case "too_much": return "That question read more of the sheet than one question can carry. Ask about a smaller part of it." + stays
            default: return "Lean Sheets couldn't send that question." + counted + " Asking about a smaller part of the sheet may help." + stays
            }
        }
    }
}

/// The messages that go over the wire, built and read as text.
enum AssistantWire {
    /// What one tool's answer may weigh in the conversation. A model reads all of it on every later step, and a
    /// whole question has to fit in what the server accepts.
    static let maxResultBytes = 8_000
    /// What the server takes as one step's conversation is 120,000 bytes; this leaves room for how it counts.
    static let maxConversationBytes = 110_000

    struct Reply {
        /// The answer's `content`, byte for byte as it came. It goes back unchanged on the next step: the
        /// model's reasoning in it is only valid in the conversation it came from.
        var rawContent: String
        var stopReason: String
        var text: String
        var calls: [AssistantToolCall]
        var left: QuestionsLeft?
    }

    static func user(_ text: String) -> String {
        JSON.object(["role": "user", "content": .string(text)]).line
    }

    static func assistant(rawContent: String) -> String {
        "{\"role\":\"assistant\",\"content\":\(rawContent)}"
    }

    static func results(_ results: [(id: String, text: String, isError: Bool)]) -> String {
        let blocks: [JSON] = results.map { result in
            var text = result.text.isEmpty ? "(nothing)" : result.text
            if text.utf8.count > maxResultBytes {
                // Cut on a whole character: by characters first, then back until the bytes fit.
                var cut = String(text.prefix(maxResultBytes))
                while cut.utf8.count > maxResultBytes { cut.removeLast(max(1, cut.count / 16)) }
                text = cut + "\n… cut short here. Ask for a smaller range to see the rest."
            }
            var block: [String: JSON] = ["type": "tool_result", "tool_use_id": .string(result.id), "content": .string(text)]
            if result.isError { block["is_error"] = true }
            return .object(block)
        }
        return JSON.object(["role": "user", "content": .array(blocks)]).line
    }

    /// The body of one step. `messages` are already JSON, and are joined as they are. `credentials` are the
    /// install's record (`appTransaction` on the Mac).
    static func askBody(credentials: [String: JSON], turn: String, tools: [SheetTools.Tool], messages: [String]) -> Data {
        var fields = credentials
        fields["turn"] = .string(turn)
        fields["tools"] = .array(tools.map { ["name": .string($0.name), "description": .string($0.description), "input_schema": $0.inputSchema] })
        let head = JSON.object(fields).line
        return Data("\(head.dropLast()),\"messages\":[\(messages.joined(separator: ","))]}".utf8)
    }

    static func failure(status: Int, body: Data) -> AssistantFailure {
        guard let json = JSON.parse(String(decoding: body, as: UTF8.self)), let code = json["error"]?.string else {
            return status >= 500 ? .server(code: "busy", left: nil) : .invalidResponse
        }
        return .server(code: code, left: QuestionsLeft(json["left"]))
    }

    static func reply(status: Int, body: Data) throws -> Reply {
        guard status == 200 else { throw failure(status: status, body: body) }
        guard let json = JSON.parse(String(decoding: body, as: UTF8.self)),
              let blocks = json["content"]?.array, let stop = json["stop_reason"]?.string,
              let raw = rawValue(of: "content", in: body) else { throw AssistantFailure.invalidResponse }
        var text: [String] = []
        var calls: [AssistantToolCall] = []
        for block in blocks {
            switch block["type"]?.string {
            case "text": if let t = block["text"]?.string, !t.isEmpty { text.append(t) }
            case "tool_use":
                guard let id = block["id"]?.string, let name = block["name"]?.string else { throw AssistantFailure.invalidResponse }
                calls.append(AssistantToolCall(id: id, name: name, input: block["input"] ?? .object([:])))
            default: break
            }
        }
        if stop == "tool_use", calls.isEmpty { throw AssistantFailure.invalidResponse }
        return Reply(rawContent: raw, stopReason: stop, text: text.joined(separator: "\n\n"), calls: calls, left: QuestionsLeft(json["left"]))
    }

    /// The text of one value of a JSON object, exactly as written, without decoding it. Nil if `data` isn't an
    /// object or has no such key.
    static func rawValue(of key: String, in data: Data) -> String? {
        let bytes = [UInt8](data)
        let wanted = Array(key.utf8)
        var i = 0
        func skipSpace() { while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 } }
        /// Moves past a string, starting on its opening quote. False if it never closes.
        func skipString() -> Bool {
            i += 1
            while i < bytes.count {
                if bytes[i] == 0x5C { i += 2; continue }  // a backslash and what it escapes
                if bytes[i] == 0x22 { i += 1; return true }
                i += 1
            }
            return false
        }
        func skipValue() -> Bool {
            guard i < bytes.count else { return false }
            switch bytes[i] {
            case 0x22: return skipString()
            case 0x7B, 0x5B:  // { [
                var depth = 0
                while i < bytes.count {
                    switch bytes[i] {
                    case 0x22: if !skipString() { return false }; continue
                    case 0x7B, 0x5B: depth += 1
                    case 0x7D, 0x5D: depth -= 1
                    default: break
                    }
                    i += 1
                    if depth == 0 { return true }
                }
                return false
            default:
                while i < bytes.count, ![0x2C, 0x7D, 0x5D, 0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
                return true
            }
        }
        skipSpace()
        guard i < bytes.count, bytes[i] == 0x7B else { return nil }
        i += 1
        while true {
            skipSpace()
            guard i < bytes.count, bytes[i] == 0x22 else { return nil }
            let keyStart = i + 1
            guard skipString() else { return nil }
            let found = Array(bytes[keyStart..<(i - 1)]) == wanted
            skipSpace()
            guard i < bytes.count, bytes[i] == 0x3A else { return nil }
            i += 1
            skipSpace()
            let start = i
            guard skipValue() else { return nil }
            if found { return String(decoding: bytes[start..<i], as: UTF8.self) }
            skipSpace()
            guard i < bytes.count, bytes[i] == 0x2C else { return nil }
            i += 1
        }
    }
}

/// One conversation with the assistant about one open spreadsheet, as steps that the app carries out: a question
/// is asked, each request is sent by the app, the model's tool calls are run by the app, and the answer comes
/// back as text. Earlier questions stay in the conversation, so "now do the same for column D" works.
///
/// It does no input or output of its own and never waits, so the Mac app drives it with Swift concurrency
/// (`AssistantSession`) and the Windows app drives it from C# through the bridge, with the same rules.
public final class AssistantLoop {
    /// What the app does next.
    public enum Next: Equatable {
        /// Supply the install's record (`credentials(_:)`). `refresh` asks for a newly signed one: the server
        /// wouldn't accept the last.
        case credentials(refresh: Bool)
        /// POST `body` to `path` under the API, then hand the answer to `receive(status:body:)`. A request that
        /// can't be sent goes to `failed(_:)` instead.
        case post(path: String, body: Data)
        /// Run these, in order, on the spreadsheet, and hand the answers to `toolResults(_:)`.
        case runTools([AssistantToolCall])
        /// The question's answer.
        case answered(String)
        /// What's left, after `refreshLeft()` or `credit(transaction:)`.
        case left(QuestionsLeft)
        case failed(AssistantFailure)
    }

    private let tools: [SheetTools.Tool]

    /// The server's latest word on what's left, once it has said.
    public private(set) var left: QuestionsLeft?
    public private(set) var packs: [QuestionPack] = []

    /// Finished questions, as the messages they were.
    private var history: [String] = []
    /// The question being answered, or one that stopped partway and can be carried on.
    private var current: (turn: String, messages: [String])?
    /// The request waiting on credentials or on the server's answer.
    private enum Pending {
        case ask(turn: String, messages: [String])
        case call(path: String, fields: [String: JSON])
    }
    private var pending: Pending?
    private var credentialFields: [String: JSON] = [:]
    private var refreshed = false
    private var steps = 0
    private var calls: [AssistantToolCall] = []

    /// Earlier questions are sent again with each new one, and paid for each time. Past this the conversation
    /// starts over: the spreadsheet itself holds what the earlier answers did.
    static let maxHistoryMessages = 30
    static let maxHistoryBytes = 60_000
    /// The server stops a question at 10 steps; this is the same stop on this side.
    static let maxSteps = 10

    public init(tools: [SheetTools.Tool] = SheetTools.openTools) {
        self.tools = tools
    }

    /// Whether a question stopped partway and `resume` can carry it on.
    public var canResume: Bool { current != nil }

    /// Forgets the conversation. The questions already asked stay counted.
    public func reset() {
        history = []
        current = nil
        pending = nil
    }

    /// Drops a question that stopped partway, keeping the ones before it.
    public func abandon() {
        current = nil
        pending = nil
    }

    /// Stopped by the person, or by something unforeseen: the question isn't carried on.
    public func stop() {
        if case .ask = pending { current = nil }
        pending = nil
    }

    // MARK: Starting

    /// Asks a new question.
    public func ask(_ question: String) -> Next {
        current = nil
        if history.count > AssistantLoop.maxHistoryMessages || history.reduce(0, { $0 + $1.utf8.count }) > AssistantLoop.maxHistoryBytes {
            history = []
        }
        current = (UUID().uuidString, [AssistantWire.user(question)])
        steps = 0
        return step()
    }

    /// Carries on the question that stopped partway.
    public func resume() -> Next {
        guard current != nil else { return .failed(.invalidResponse) }
        steps = 0
        return step()
    }

    /// Asks the server how many questions are left and what it sells. Costs nothing.
    public func refreshLeft() -> Next { call("questions", [:]) }

    /// Hands the server the store's signed record of a purchase. It adds the questions once, however many times
    /// it's told, so this is safe to send again after a failure.
    public func credit(transaction: String) -> Next { call("purchases", ["transaction": .string(transaction)]) }

    /// Like `credit(transaction:)`, with the purchase's fields named by the caller (another store's record).
    public func credit(_ fields: [String: JSON]) -> Next { call("purchases", fields) }

    private func call(_ path: String, _ fields: [String: JSON]) -> Next {
        pending = .call(path: path, fields: fields)
        refreshed = false
        return .credentials(refresh: false)
    }

    /// One step of the question: what's been said so far goes to the server.
    private func step() -> Next {
        guard let question = current else { return .failed(.invalidResponse) }
        guard steps < AssistantLoop.maxSteps else { return fail(.server(code: "too_many_steps", left: left)) }
        steps += 1
        // What was read so far has to fit in one request. The earlier questions go first; if this one alone is
        // too much, it stops here instead of being refused by the server.
        let size = { (messages: [String]) in messages.reduce(0) { $0 + $1.utf8.count + 1 } }
        if size(history + question.messages) > AssistantWire.maxConversationBytes { history = [] }
        if size(question.messages) > AssistantWire.maxConversationBytes { return fail(.server(code: "too_much", left: left)) }
        pending = .ask(turn: question.turn, messages: history + question.messages)
        refreshed = false
        return .credentials(refresh: false)
    }

    // MARK: Carrying on

    /// The install's record, as fields of the request (`["appTransaction": jws]` on the Mac).
    public func credentials(_ fields: [String: JSON]) -> Next {
        credentialFields = fields
        switch pending {
        case .ask(let turn, let messages):
            return .post(path: "ask", body: AssistantWire.askBody(credentials: fields, turn: turn, tools: tools, messages: messages))
        case .call(let path, let callFields):
            let body = callFields.merging(fields) { _, record in record }
            return .post(path: path, body: Data(JSON.object(body).line.utf8))
        case nil:
            return .failed(.invalidResponse)
        }
    }

    /// The server's answer to the last `post`.
    public func receive(status: Int, body: Data) -> Next {
        switch pending {
        case .ask:
            let reply: AssistantWire.Reply
            do {
                reply = try AssistantWire.reply(status: status, body: body)
            } catch AssistantFailure.server(code: "unverified", _) where !refreshed {
                // The record this install holds can be too old to be accepted; a fresh one is signed anew.
                refreshed = true
                return .credentials(refresh: true)
            } catch let failure as AssistantFailure {
                return fail(failure)
            } catch {
                return fail(.invalidResponse)
            }
            pending = nil
            guard var question = current else { return .failed(.invalidResponse) }
            if let left = reply.left { self.left = left }
            question.messages.append(AssistantWire.assistant(rawContent: reply.rawContent))
            if reply.stopReason != "tool_use" {
                history += question.messages
                current = nil
                return .answered(reply.text)
            }
            current = (question.turn, question.messages)
            calls = reply.calls
            return .runTools(reply.calls)
        case .call(let path, _):
            if status != 200 {
                let failure = AssistantWire.failure(status: status, body: body)
                if case .server(code: "unverified", _) = failure, !refreshed {
                    refreshed = true
                    return .credentials(refresh: true)
                }
                pending = nil
                return .failed(failure)
            }
            pending = nil
            guard let json = JSON.parse(String(decoding: body, as: UTF8.self)), json.object != nil,
                  let left = QuestionsLeft(json["left"]) else { return .failed(.invalidResponse) }
            self.left = left
            if path == "questions" {
                packs = (json["packs"]?.array ?? []).compactMap { pack in
                    guard let product = pack["product"]?.string, let questions = pack["questions"]?.number, questions >= 1 else { return nil }
                    return QuestionPack(product: product, questions: Int(questions))
                }
            }
            return .left(left)
        case nil:
            return .failed(.invalidResponse)
        }
    }

    /// The answers to the tool calls of `runTools`, in the same order.
    public func toolResults(_ results: [(text: String, isError: Bool)]) -> Next {
        guard var question = current, results.count == calls.count else { return fail(.invalidResponse) }
        question.messages.append(AssistantWire.results(zip(calls, results).map { ($0.id, $1.text, $1.isError) }))
        calls = []
        // Kept only now, when it ends with this side's turn again: that's a place it can be carried on from.
        current = question
        return step()
    }

    /// The request couldn't be sent, or the record couldn't be had. A failure that can be resumed keeps the
    /// question; any other drops it.
    public func failed(_ failure: AssistantFailure) -> Next {
        guard case .ask = pending else {
            pending = nil
            return .failed(failure)
        }
        return fail(failure)
    }

    private func fail(_ failure: AssistantFailure) -> Next {
        pending = nil
        if case .server(_, let left?) = failure { self.left = left }
        if !failure.canResume { current = nil }
        return .failed(failure)
    }
}

/// The assistant for the Mac app: `AssistantLoop` carried out with Swift concurrency, a transport and the App
/// Store's record of the install.
///
/// It lives on the main thread, like the spreadsheet its tools change, so asking what's left while a question
/// is being answered can't trip over it.
@MainActor
public final class AssistantSession {
    /// The answer to one tool call, and whether the tool refused.
    public typealias ToolRunner = @MainActor (AssistantToolCall) async -> (text: String, isError: Bool)

    private let transport: AssistantTransport
    /// The App Store's signed record of this install, which the server counts questions against. Asked for
    /// anew (`refresh`) when the server won't accept the one it was sent.
    private let record: (_ refresh: Bool) async throws -> String
    private let loop: AssistantLoop

    public var left: QuestionsLeft? { loop.left }
    public var packs: [QuestionPack] { loop.packs }

    static let maxHistoryMessages = AssistantLoop.maxHistoryMessages
    static let maxHistoryBytes = AssistantLoop.maxHistoryBytes
    static let maxSteps = AssistantLoop.maxSteps

    public init(transport: AssistantTransport, tools: [SheetTools.Tool] = SheetTools.openTools,
                record: @escaping (_ refresh: Bool) async throws -> String) {
        self.transport = transport
        self.record = record
        loop = AssistantLoop(tools: tools)
    }

    public var canResume: Bool { loop.canResume }
    public func reset() { loop.reset() }
    public func abandon() { loop.abandon() }

    @discardableResult
    public func refreshLeft() async throws -> QuestionsLeft {
        guard case .left(let left) = try await drive(loop.refreshLeft(), runTool: Self.noTools) else { throw AssistantFailure.invalidResponse }
        return left
    }

    @discardableResult
    public func credit(transaction: String) async throws -> QuestionsLeft {
        guard case .left(let left) = try await drive(loop.credit(transaction: transaction), runTool: Self.noTools) else { throw AssistantFailure.invalidResponse }
        return left
    }

    /// Asks a new question and returns the answer's text. `runTool` is called for each thing the model wants
    /// done to the spreadsheet, in order.
    public func ask(_ question: String, runTool: ToolRunner) async throws -> String {
        guard case .answered(let text) = try await drive(loop.ask(question), runTool: runTool) else { throw AssistantFailure.invalidResponse }
        return text
    }

    /// Carries on the question that stopped partway.
    public func resume(runTool: ToolRunner) async throws -> String {
        guard case .answered(let text) = try await drive(loop.resume(), runTool: runTool) else { throw AssistantFailure.invalidResponse }
        return text
    }

    /// For calls that never run tools.
    private static let noTools: ToolRunner = { _ in ("", true) }

    private func drive(_ first: AssistantLoop.Next, runTool: ToolRunner) async throws -> AssistantLoop.Next {
        var next = first
        while true {
            switch next {
            case .credentials(let refresh):
                do {
                    next = loop.credentials(["appTransaction": .string(try await record(refresh))])
                } catch let failure as AssistantFailure {
                    next = loop.failed(failure)
                } catch {
                    loop.stop()
                    throw error
                }
            case .post(let path, let body):
                do {
                    if path == "ask" { try Task.checkCancellation() }
                    let answer = try await transport.post(path, body: body)
                    next = loop.receive(status: answer.status, body: answer.body)
                } catch let failure as AssistantFailure {
                    next = loop.failed(failure)
                } catch {
                    loop.stop()
                    throw error
                }
            case .runTools(let calls):
                var results: [(text: String, isError: Bool)] = []
                for call in calls {
                    if Task.isCancelled { loop.stop(); throw CancellationError() }
                    results.append(await runTool(call))
                }
                next = loop.toolResults(results)
            case .failed(let failure):
                throw failure
            case .answered, .left:
                return next
            }
        }
    }
}
