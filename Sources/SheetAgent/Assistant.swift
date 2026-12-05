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

    /// The body of one step. `messages` are already JSON, and are joined as they are.
    static func askBody(record: String, turn: String, tools: [SheetTools.Tool], messages: [String]) -> Data {
        let head = JSON.object([
            "appTransaction": .string(record),
            "turn": .string(turn),
            "tools": .array(tools.map { ["name": .string($0.name), "description": .string($0.description), "input_schema": $0.inputSchema] }),
        ]).line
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

/// One conversation with the assistant about one open spreadsheet. A question is asked, the model's tool calls
/// are run by the caller, and the answer comes back as text. Earlier questions stay in the conversation, so
/// "now do the same for column D" works.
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
    private let tools: [SheetTools.Tool]

    /// The server's latest word on what's left, once it has said.
    public private(set) var left: QuestionsLeft?
    public private(set) var packs: [QuestionPack] = []

    /// Finished questions, as the messages they were.
    private var history: [String] = []
    /// The question being answered, or one that stopped partway and can be carried on.
    private var current: (turn: String, messages: [String])?

    /// Earlier questions are sent again with each new one, and paid for each time. Past this the conversation
    /// starts over: the spreadsheet itself holds what the earlier answers did.
    static let maxHistoryMessages = 30
    static let maxHistoryBytes = 60_000
    /// The server stops a question at 10 steps; this is the same stop on this side.
    static let maxSteps = 10

    public init(transport: AssistantTransport, tools: [SheetTools.Tool] = SheetTools.openTools,
                record: @escaping (_ refresh: Bool) async throws -> String) {
        self.transport = transport
        self.tools = tools
        self.record = record
    }

    /// Whether a question stopped partway and `resume` can carry it on.
    public var canResume: Bool { current != nil }

    /// Forgets the conversation. The questions already asked stay counted.
    public func reset() {
        history = []
        current = nil
    }

    /// Drops a question that stopped partway, keeping the ones before it.
    public func abandon() { current = nil }

    /// Asks the server how many questions are left and what it sells. Costs nothing.
    @discardableResult
    public func refreshLeft() async throws -> QuestionsLeft {
        let json = try await call("questions", [:])
        guard let left = QuestionsLeft(json["left"]) else { throw AssistantFailure.invalidResponse }
        self.left = left
        packs = (json["packs"]?.array ?? []).compactMap { pack in
            guard let product = pack["product"]?.string, let questions = pack["questions"]?.number, questions >= 1 else { return nil }
            return QuestionPack(product: product, questions: Int(questions))
        }
        return left
    }

    /// Hands the server the App Store's signed record of a purchase. It adds the questions once, however many
    /// times it's told, so this is safe to send again after a failure.
    @discardableResult
    public func credit(transaction: String) async throws -> QuestionsLeft {
        let json = try await call("purchases", ["transaction": .string(transaction)])
        guard let left = QuestionsLeft(json["left"]) else { throw AssistantFailure.invalidResponse }
        self.left = left
        return left
    }

    /// Asks a new question and returns the answer's text. `runTool` is called for each thing the model wants
    /// done to the spreadsheet, in order.
    public func ask(_ question: String, runTool: ToolRunner) async throws -> String {
        current = nil
        if history.count > AssistantSession.maxHistoryMessages || history.reduce(0, { $0 + $1.utf8.count }) > AssistantSession.maxHistoryBytes {
            history = []
        }
        current = (UUID().uuidString, [AssistantWire.user(question)])
        return try await run(runTool)
    }

    /// Carries on the question that stopped partway.
    public func resume(runTool: ToolRunner) async throws -> String {
        try await run(runTool)
    }

    private func run(_ runTool: ToolRunner) async throws -> String {
        guard var question = current else { throw AssistantFailure.invalidResponse }
        do {
            for _ in 0..<AssistantSession.maxSteps {
                try Task.checkCancellation()
                // What was read so far has to fit in one request. The earlier questions go first; if this one
                // alone is too much, it stops here instead of being refused by the server.
                let size = { (messages: [String]) in messages.reduce(0) { $0 + $1.utf8.count + 1 } }
                if size(history + question.messages) > AssistantWire.maxConversationBytes { history = [] }
                if size(question.messages) > AssistantWire.maxConversationBytes { throw AssistantFailure.server(code: "too_much", left: left) }
                let reply = try await step(turn: question.turn, messages: history + question.messages)
                if let left = reply.left { self.left = left }
                question.messages.append(AssistantWire.assistant(rawContent: reply.rawContent))
                if reply.stopReason != "tool_use" {
                    history += question.messages
                    current = nil
                    return reply.text
                }
                var results: [(id: String, text: String, isError: Bool)] = []
                for call in reply.calls {
                    try Task.checkCancellation()
                    let result = await runTool(call)
                    results.append((call.id, result.text, result.isError))
                }
                question.messages.append(AssistantWire.results(results))
                // Kept only now, when it ends with this side's turn again: that's a place it can be carried on from.
                current = question
            }
            throw AssistantFailure.server(code: "too_many_steps", left: left)
        } catch let failure as AssistantFailure {
            if case .server(_, let left?) = failure { self.left = left }
            if !failure.canResume { current = nil }
            throw failure
        } catch {
            // Stopped by the person, or something unforeseen: the question isn't carried on.
            current = nil
            throw error
        }
    }

    private func step(turn: String, messages: [String]) async throws -> AssistantWire.Reply {
        var refreshed = false
        while true {
            let body = AssistantWire.askBody(record: try await record(refreshed), turn: turn, tools: tools, messages: messages)
            let answer = try await transport.post("ask", body: body)
            do {
                return try AssistantWire.reply(status: answer.status, body: answer.body)
            } catch AssistantFailure.server(code: "unverified", _) where !refreshed {
                // The record this Mac holds can be too old to be accepted; a fresh one is signed anew.
                refreshed = true
            }
        }
    }

    /// A plain call: JSON fields in, a JSON object out, with the install's record added.
    private func call(_ path: String, _ fields: [String: JSON]) async throws -> JSON {
        var refreshed = false
        while true {
            var fields = fields
            fields["appTransaction"] = .string(try await record(refreshed))
            let answer = try await transport.post(path, body: Data(JSON.object(fields).line.utf8))
            if answer.status == 200 {
                guard let json = JSON.parse(String(decoding: answer.body, as: UTF8.self)), json.object != nil else { throw AssistantFailure.invalidResponse }
                return json
            }
            let failure = AssistantWire.failure(status: answer.status, body: answer.body)
            if case .server(code: "unverified", _) = failure, !refreshed { refreshed = true; continue }
            throw failure
        }
    }
}
