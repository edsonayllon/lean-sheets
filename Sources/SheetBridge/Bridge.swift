import Foundation
import SheetAgent
import SheetCore

/// What another program (the Windows app, written in C#) asks of the engine: open documents, by number, and
/// JSON requests on them. Everything is checked before it's used, and a bad request comes back as
/// `{"error": "..."}`: nothing here may stop the program that loaded it, so there's no force-unwrap, no
/// precondition and no unchecked index on anything that came in.
///
/// Cells are named as in a spreadsheet ("B4", ranges "A1:C9"); sheets by index from 0. Every call comes from
/// the window's own (UI) thread; the lock only keeps two windows' calls from crossing.
public enum Bridge {
    private static var documents: [Int: Document] = [:]
    private static var loops: [Int: AssistantLoop] = [:]
    private static var nextHandle = 1
    private static let lock = NSLock()

    public struct Refusal: Error { public var message: String }

    // MARK: Documents

    /// Opens a file's bytes as a document. Returns `{"handle": n, ...info}` or an error with `detail`.
    public static func open(_ data: Data, kind: String, name: String) -> JSON {
        guard let kind = FileKind(rawValue: kind.lowercased()) else { return error("Unknown kind of file: \(kind)") }
        do {
            let book = try Workbook.read(data, kind: kind, name: name)
            return add(Document(workbook: book, kind: kind, name: name), converted: kind.isConverted ? kind : nil)
        } catch let failure as OpenFailure {
            return ["error": .string(failure.message), "detail": .string(failure.detail)]
        } catch {
            return Bridge.error("Lean Sheets couldn't open this file.")
        }
    }

    /// A new, empty document.
    public static func blank(name: String) -> JSON {
        add(Document.blank(name: name.isEmpty ? "Untitled" : name), converted: nil)
    }

    private static func add(_ doc: Document, converted: FileKind?) -> JSON {
        lock.lock()
        let handle = nextHandle
        nextHandle += 1
        documents[handle] = doc
        lock.unlock()
        var out = info(doc)
        out["handle"] = .number(Double(handle))
        if let converted, let message = converted.convertedMessage(fileName: "\(doc.name).\(converted.rawValue)") {
            out["converted"] = .string(message)
        }
        return .object(out)
    }

    public static func close(_ handle: Int) {
        lock.lock()
        documents[handle] = nil
        lock.unlock()
    }

    static func document(_ handle: Int) -> Document? {
        lock.lock()
        defer { lock.unlock() }
        return documents[handle]
    }

    /// The file's bytes in `kind`, for Save. A CSV or TSV holds the sheet in view.
    public static func save(_ handle: Int, kind: String) -> Result<Data, Refusal> {
        guard let doc = document(handle) else { return .failure(Refusal(message: "No such document")) }
        guard let kind = FileKind(rawValue: kind.lowercased()), !kind.isConverted else {
            return .failure(Refusal(message: "Lean Sheets can't save as \(kind)"))
        }
        do {
            return .success(try doc.workbook.data(as: kind, sheet: doc.currentSheet))
        } catch {
            return .failure(Refusal(message: "The workbook couldn't be written. Nothing was saved."))
        }
    }

    /// Saved in the kind it already was (or a CSV as TSV and back, which reads the same): no longer edited.
    public static func saved(_ handle: Int, kind: String, name: String) -> JSON {
        guard let doc = document(handle) else { return error("No such document") }
        guard let kind = FileKind(rawValue: kind.lowercased()), !kind.isConverted else { return error("Unknown kind of file: \(kind)") }
        doc.saved(kind: kind, name: name.isEmpty ? doc.name : name)
        return .object(info(doc))
    }

    /// The engine's version, the same as the MCP server's.
    public static var version: String { MCPServer.version }

    /// The file was read again: after Save As in another format (`saved` true: the document is now that file),
    /// or because another program changed it. Returns the cells in view that show something else.
    public static func reload(_ handle: Int, data: Data, kind: String, name: String, saved: Bool) -> JSON {
        guard let doc = document(handle) else { return error("No such document") }
        guard let kind = FileKind(rawValue: kind.lowercased()) else { return error("Unknown kind of file: \(kind)") }
        // A file caught halfway through being written doesn't open; it's read again at the next change.
        guard let book = try? Workbook.read(data, kind: kind, name: name) else { return error("The file couldn't be read again.") }
        if saved {
            doc.saved(kind: kind, name: name, reload: book)
            return .object(info(doc))
        }
        guard let changed = doc.reloaded(book) else { return error("The document has unsaved changes, so the file wasn't read again.") }
        var out = info(doc)
        out["changed"] = .array(changed.map { .string($0.description) })
        return .object(out)
    }

    // MARK: Requests

    /// Runs one request, `{"method": "...", ...}`, on a document.
    public static func call(_ handle: Int, _ request: String) -> String {
        guard let json = JSON.parse(request), let method = json["method"]?.string else {
            return error("The request isn't a JSON object with a method.").line
        }
        guard let doc = document(handle) else { return error("No such document").line }
        do {
            return try run(method, json, on: doc).line
        } catch let refusal as Refusal {
            return error(refusal.message).line
        } catch let failure as SheetTools.Failure {
            return error(failure.message).line
        } catch {
            return Bridge.error("\(error)").line
        }
    }

    static func error(_ message: String) -> JSON { ["error": .string(message)] }

    static func info(_ doc: Document) -> [String: JSON] {
        let book = doc.workbook
        return [
            "name": .string(doc.name),
            "kind": .string(doc.kind.rawValue),
            "sheet": .number(Double(doc.currentSheet)),
            "sheets": .array(book.sheets.indices.map { s in
                let used = book.usedSize(sheet: s)
                return ["name": .string(book.sheets[s].name), "rows": .number(Double(used.rows)), "cols": .number(Double(used.cols))]
            }),
            "edited": .bool(doc.isEdited),
            "undo": doc.undoName.map(JSON.string) ?? .null,
            "redo": doc.redoName.map(JSON.string) ?? .null,
            "fonts": .bool(book.supportsFonts),
            "headerRow": .bool(book.hasHeaderRow(sheet: doc.currentSheet)),
            "workbook": .string(book.identifier),
        ]
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func run(_ method: String, _ p: JSON, on doc: Document) throws -> JSON {
        let book = doc.workbook
        switch method {
        case "info":
            return .object(info(doc))

        case "markUnsaved":
            doc.markUnsaved()
            return .object(info(doc))

        case "setSheet":
            doc.currentSheet = try sheet(p, book)
            return .object(info(doc))

        case "cells":
            let s = try sheet(p, book)
            let area = try range(p, "range")
            return cells(book, sheet: s, area)

        case "input":
            let s = try sheet(p, book)
            let a = try cell(p, "cell")
            let array = book.arrayFormulaRange(sheet: s, a)
            return ["input": .string(book.shownInput(sheet: s, a)),
                    "array": array.map { .string($0.description) } ?? .null,
                    "editable": .bool(array == nil || array?.start == a)]

        case "setInputs":
            let s = try sheet(p, book)
            guard let given = p["changes"]?.object else { throw Refusal(message: "changes must be an object of cells and text") }
            var changes: [CellAddress: String] = [:]
            for (name, value) in given {
                guard let a = CellAddress(name), a.row < maxRows, a.col < maxCols else { throw Refusal(message: "Not a cell: \(name)") }
                guard let text = value.string else { throw Refusal(message: "The text for \(name) must be a string") }
                changes[a] = text
            }
            return edited(doc, s, doc.setInputs(changes, sheet: s, action: p["action"]?.string ?? "Typing"))

        case "clear":
            let s = try sheet(p, book)
            let area = book.used(sheet: s, try range(p, "range"))
            let changes = book.clearing(sheet: s, area)
            guard !changes.isEmpty else { return edited(doc, s, nil) }
            return edited(doc, s, doc.setInputs(changes, sheet: s, action: "Clear"))

        case "copy", "cut":
            let s = try sheet(p, book)
            let area = book.used(sheet: s, try range(p, "range"))
            let copied = Clipboard.copy(book, sheet: s, area, cut: method == "cut")
            var payload = copied.payload
            if method == "cut" {
                // Taken before the cells are cleared, and handed back only if they are.
                let changes = book.clearing(sheet: s, area)
                if !changes.isEmpty, let stopped = doc.setInputs(changes, sheet: s, action: "Clear") { return edited(doc, s, stopped) }
                payload["edits"] = book.editCount  // after the clear, so any later change makes the cut stale
            }
            guard let data = Clipboard.encode(payload) else { throw Refusal(message: "The cells couldn't be copied.") }
            var out = info(doc)
            out["text"] = .string(copied.text)
            out["payload"] = .string(String(decoding: data, as: UTF8.self))
            return .object(out)

        case "paste":
            let s = try sheet(p, book)
            let selection = try range(p, "selection")
            let payload = p["payload"]?.string.flatMap { Clipboard.decode(Data($0.utf8)) }
            switch Clipboard.plan(book, sheet: s, selection: selection, repeatToFill: p["repeat"]?.bool ?? true,
                                  payload: payload, text: p["text"]?.string) {
            case .nothing:
                return .object(info(doc))
            case .move(let cells, let arrays, let from, let fromSheet, let to, let landed):
                let stopped = doc.attempt("Paste", sheet: s) { $0.moveCells(cells, arrays: arrays, from: from, sheet: fromSheet, to: to, sheet: s) }
                var out = edited(doc, s, stopped)
                if stopped == nil, let payload, let data = Clipboard.encode(Clipboard.payloadAfterMove(payload, book, sheet: s, landed: landed)) {
                    out = merged(out, ["select": .string(landed.description), "payload": .string(String(decoding: data, as: UTF8.self))])
                }
                return out
            case .cells(let changes, let arrays, let filled):
                let stopped = doc.paste(changes, arrays: arrays, sheet: s, action: "Paste")
                return stopped == nil ? merged(edited(doc, s, nil), ["select": .string(filled.description)]) : edited(doc, s, stopped)
            }

        case "fill":
            let s = try sheet(p, book)
            let down = p["down"]?.bool ?? true
            guard let fill = Clipboard.fill(book, sheet: s, book.used(sheet: s, try range(p, "range")), down: down) else { return edited(doc, s, nil) }
            return edited(doc, s, doc.paste(fill.changes, arrays: fill.arrays, sheet: s, action: down ? "Fill Down" : "Fill Right"))

        case "insertRows", "deleteRows", "insertColumns", "deleteColumns":
            let s = try sheet(p, book)
            let at = try int(p, "at", in: 0..<(method.hasSuffix("Rows") ? maxRows : maxCols))
            let count = try int(p, "count", in: 1..<(method.hasSuffix("Rows") ? maxRows : maxCols))
            let plural = count > 1
            let name: String
            switch method {
            case "insertRows": name = plural ? "Insert Rows" : "Insert Row"
            case "deleteRows": name = plural ? "Delete Rows" : "Delete Row"
            case "insertColumns": name = plural ? "Insert Columns" : "Insert Column"
            default: name = plural ? "Delete Columns" : "Delete Column"
            }
            return edited(doc, s, doc.attempt(name, sheet: s) { book in
                switch method {
                case "insertRows": return book.insertRows(sheet: s, at: at, count: count)
                case "deleteRows": return book.deleteRows(sheet: s, at: at, count: count)
                case "insertColumns": return book.insertColumns(sheet: s, at: at, count: count)
                default: return book.deleteColumns(sheet: s, at: at, count: count)
                }
            })

        case "sort":
            let s = try sheet(p, book)
            let selection = book.used(sheet: s, try range(p, "selection"))
            let column = try int(p, "column", in: 0..<maxCols)
            guard let rows = book.rowsToSort(sheet: s, selection: selection, selectingCells: p["cells"]?.bool ?? true) else {
                return merged(.object(info(doc)), ["sorted": .bool(false)])
            }
            let ascending = p["ascending"]?.bool ?? true
            let out = edited(doc, s, doc.attempt("Sort", sheet: s) { $0.sortRows(sheet: s, rows: rows, by: column, ascending: ascending) })
            return merged(out, ["sorted": .bool(true), "rows": [.number(Double(rows.lowerBound)), .number(Double(rows.upperBound))]])

        case "find":
            let s = try sheet(p, book)
            let query = p["query"]?.string ?? ""
            let after = try p["after"].map { _ in try cell(p, "after") }
            let hit = query.isEmpty ? nil : book.find(sheet: s, query, after: after, backwards: p["backwards"]?.bool ?? false)
            return ["cell": hit.map { .string($0.description) } ?? .null]

        case "matches":
            let s = try sheet(p, book)
            let query = p["query"]?.string ?? ""
            return ["cells": .array(query.isEmpty ? [] : book.allMatches(sheet: s, query).map { .string($0.description) })]

        case "replaceAll":
            let s = try sheet(p, book)
            guard let query = p["query"]?.string, !query.isEmpty else { throw Refusal(message: "Nothing to find") }
            let replacement = p["replacement"]?.string ?? ""
            var count = 0
            doc.perform("Replace All", sheet: s) { count = $0.replaceAll(sheet: s, query, with: replacement) }
            return merged(.object(info(doc)), ["count": .number(Double(count)),
                                              "status": .string(doc.workbook.replaceAllStatus(sheet: s, query, replaced: count))])

        case "status":
            let s = try sheet(p, book)
            let selection = try range(p, "selection")
            let area = p["cells"]?.bool == false ? book.used(sheet: s, selection) : selection
            return ["figures": .array(book.statusFigures(sheet: s, selection: area).map { [.string($0.label), .string($0.value)] })]

        case "refusal":
            let refusal = Workbook.refusal(try range(p, "range"))
            return ["title": .string(refusal.title), "message": .string(refusal.detail)]

        case "font":
            let s = try sheet(p, book)
            let a = try cell(p, "cell")
            return ["font": font(book.font(sheet: s, a) ?? book.defaultFont), "default": font(book.defaultFont)]

        case "setFont":
            let s = try sheet(p, book)
            guard book.supportsFonts else { throw Refusal(message: "A CSV file can't hold fonts. Save it as a workbook first.") }
            let area = book.used(sheet: s, try range(p, "range"))
            let cells = area.rows.flatMap { r in area.cols.map { CellAddress(row: r, col: $0) } }
            guard cells.count <= 1_000_000 else { throw Refusal(message: "Too many cells") }
            let size = p["size"]?.number
            if let size, !(1...409).contains(size) { throw Refusal(message: "A font size is from 1 to 409 points") }
            doc.perform(p["action"]?.string ?? "Font", sheet: s) { book in
                book.setFonts(sheet: s, cells) { f in
                    var f = f
                    if let v = p["bold"]?.bool { f.bold = v }
                    if let v = p["italic"]?.bool { f.italic = v }
                    if let v = p["underline"]?.bool { f.underline = v }
                    if let v = p["strike"]?.bool { f.strike = v }
                    if let v = p["name"]?.string { f.name = v.isEmpty ? nil : v }
                    if let size { f.size = size }
                    return f
                }
            }
            return edited(doc, s, nil)

        case "columnWidths":
            let s = try sheet(p, book)
            var widths: [String: JSON] = [:]
            for (c, w) in book.sheets[s].columnWidths { widths[String(c)] = .number(w) }
            return ["widths": .object(widths)]

        case "setColumnWidth":
            let s = try sheet(p, book)
            let column = try int(p, "column", in: 0..<maxCols)
            let width = p["width"]?.number
            // In points at 100% (the XLSX reader and writer convert Excel's character widths).
            if let width, !(0...4000).contains(width) { throw Refusal(message: "A column is from 0 to 4000 points wide") }
            doc.perform("Column Width", sheet: s) { $0.setColumnWidth(sheet: s, column: column, width: width) }
            return edited(doc, s, nil)

        case "undo", "redo":
            let sheet = method == "undo" ? doc.undo() : doc.redo()
            if let sheet { doc.currentSheet = sheet }
            return .object(info(doc))

        case "runTool":
            guard let question = p["question"]?.string, let tool = p["tool"]?.string else { throw Refusal(message: "runTool needs a question and a tool") }
            do {
                let ran = try doc.assist(question: question, tool: tool, input: p["input"] ?? .object([:]))
                var out = info(doc)
                out["text"] = .string(ran.text)
                out["isError"] = .bool(false)
                if let change = ran.change {
                    out["changedSheet"] = .number(Double(change.sheet))
                    out["changed"] = change.cells.map { .array($0.map { .string($0.description) }) } ?? .null
                }
                return .object(out)
            } catch let failure as SheetTools.Failure {
                // A refusal is the model's to read, not the app's: it goes back to the model as the tool's answer.
                return merged(.object(info(doc)), ["text": .string(failure.message), "isError": .bool(true)])
            }

        default:
            throw Refusal(message: "Unknown method: \(method)")
        }
    }

    // MARK: Reading requests

    static let maxRows = 1_048_576
    static let maxCols = 16_384

    static func sheet(_ p: JSON, _ book: Workbook) throws -> Int {
        guard let n = p["sheet"]?.number, n == n.rounded(), n >= 0, Int(n) < book.sheets.count else {
            throw Refusal(message: "No such sheet")
        }
        return Int(n)
    }

    static func cell(_ p: JSON, _ key: String) throws -> CellAddress {
        guard let name = p[key]?.string, let a = CellAddress(name), a.row < maxRows, a.col < maxCols else {
            throw Refusal(message: "\(key) must name a cell, like B4")
        }
        return a
    }

    static func range(_ p: JSON, _ key: String) throws -> CellRange {
        guard let text = p[key]?.string else { throw Refusal(message: "\(key) must name cells, like A1:C9") }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2, let a = CellAddress(parts[0]), let b = CellAddress(parts[parts.count - 1]),
              a.row < maxRows, b.row < maxRows, a.col < maxCols, b.col < maxCols else {
            throw Refusal(message: "\(key) must name cells, like A1:C9")
        }
        return CellRange(a, b)
    }

    static func int(_ p: JSON, _ key: String, in allowed: Range<Int>) throws -> Int {
        guard let n = p[key]?.number, n == n.rounded(), n >= Double(allowed.lowerBound), n < Double(allowed.upperBound) else {
            throw Refusal(message: "\(key) must be a whole number from \(allowed.lowerBound) to \(allowed.upperBound - 1)")
        }
        return Int(n)
    }

    // MARK: Answers

    /// An edit's answer: the document as it now is, or the array formula that refused it with the words to say.
    static func edited(_ doc: Document, _ sheet: Int, _ stopped: CellRange?) -> JSON {
        var out = info(doc)
        if let stopped {
            let refusal = Workbook.refusal(stopped)
            out["refused"] = .string(stopped.description)
            out["title"] = .string(refusal.title)
            out["message"] = .string(refusal.detail)
        }
        return .object(out)
    }

    static func merged(_ base: JSON, _ more: [String: JSON]) -> JSON {
        var out = base.object ?? [:]
        out.merge(more) { _, new in new }
        return .object(out)
    }

    static func font(_ f: CellFont) -> JSON {
        var out: [String: JSON] = ["bold": .bool(f.bold), "italic": .bool(f.italic), "underline": .bool(f.underline), "strike": .bool(f.strike)]
        if let name = f.name { out["name"] = .string(name) }
        if let size = f.size { out["size"] = .number(size) }
        if let color = f.color { out["color"] = .string(color) }
        return .object(out)
    }

    /// What the grid draws in `area`: `[row, col, text, kind, font]` for each cell that shows something, where
    /// kind is 1 text, 2 number, 3 true/false, 4 error, and font indexes `fonts` (-1: the workbook's default).
    /// At most 100,000 cells are asked for at once.
    static func cells(_ book: Workbook, sheet s: Int, _ area: CellRange) -> JSON {
        guard area.rowCount * area.colCount <= 100_000 else { return error("Ask for at most 100,000 cells at once") }
        let used = book.usedSize(sheet: s)
        var out: [JSON] = []
        var fonts: [CellFont] = []
        var fontIndex: [CellFont: Int] = [:]
        let lastRow = Swift.min(area.end.row, Swift.max(0, used.rows + 64))
        let lastCol = Swift.min(area.end.col, Swift.max(0, used.cols + 64))
        if area.start.row <= lastRow && area.start.col <= lastCol {
            for r in area.start.row...lastRow {
                for c in area.start.col...lastCol {
                    let a = CellAddress(row: r, col: c)
                    if book.input(sheet: s, a).isEmpty && book.spilledValue(sheet: s, a) == nil { continue }
                    let d = book.display(sheet: s, a)
                    guard !d.text.isEmpty else { continue }
                    var index = -1
                    if book.supportsFonts, let f = book.font(sheet: s, a) {
                        if let known = fontIndex[f] { index = known } else {
                            index = fonts.count
                            fonts.append(f)
                            fontIndex[f] = index
                        }
                    }
                    out.append([.number(Double(r)), .number(Double(c)), .string(d.text), .number(Double(kindNumber(d.kind))), .number(Double(index))])
                }
            }
        }
        return ["cells": .array(out), "fonts": .array(fonts.map(font)), "default": font(book.defaultFont)]
    }

    static func kindNumber(_ kind: CellKind) -> Int {
        switch kind {
        case .empty: return 0
        case .text: return 1
        case .number: return 2
        case .bool: return 3
        case .error: return 4
        }
    }
}

// MARK: The assistant

extension Bridge {
    /// A new conversation with the assistant. Its number is used with `assistant(_:_:)`.
    public static func newAssistant() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let handle = nextHandle
        nextHandle += 1
        loops[handle] = AssistantLoop()
        return handle
    }

    public static func closeAssistant(_ handle: Int) {
        lock.lock()
        loops[handle] = nil
        lock.unlock()
    }

    /// One move of a conversation (`AssistantLoop`), as JSON: `{"method": "ask", "question": "..."}`, then
    /// `credentials`, `receive`, `toolResults` or `failed` as the answers say, and `refreshLeft`, `credit`,
    /// `resume`, `reset`, `abandon` and `stop`. Each answer says what to do next (`"next"`) and what's left.
    public static func assistant(_ handle: Int, _ request: String) -> String {
        lock.lock()
        let loop = loops[handle]
        lock.unlock()
        guard let loop else { return error("No such conversation").line }
        guard let p = JSON.parse(request), let method = p["method"]?.string else {
            return error("The request isn't a JSON object with a method.").line
        }
        let next: AssistantLoop.Next?
        switch method {
        case "ask":
            guard let question = p["question"]?.string, !question.isEmpty else { return error("ask needs a question").line }
            next = loop.ask(question)
        case "resume": next = loop.resume()
        case "refreshLeft": next = loop.refreshLeft()
        case "credit":
            guard let fields = p["fields"]?.object, !fields.isEmpty else { return error("credit needs the purchase's fields").line }
            next = loop.credit(fields)
        case "credentials":
            guard let fields = p["fields"]?.object else { return error("credentials needs fields").line }
            next = loop.credentials(fields)
        case "receive":
            guard let status = p["status"]?.number, status == status.rounded(), (0...999).contains(status) else { return error("receive needs a status").line }
            next = loop.receive(status: Int(status), body: Data((p["body"]?.string ?? "").utf8))
        case "toolResults":
            guard let results = p["results"]?.array else { return error("toolResults needs results").line }
            next = loop.toolResults(results.map { ($0["text"]?.string ?? "", $0["isError"]?.bool ?? false) })
        case "failed":
            // The request couldn't be sent: the connection is down ("offline"), or a store record couldn't be had.
            let code = p["code"]?.string ?? "offline"
            next = loop.failed(code == "offline" ? .offline : .server(code: code, left: nil))
        case "failureMessage":
            // What the panel says for a failure `code`, with what the question had done.
            let code = p["code"]?.string ?? "invalid_response"
            let failure: AssistantFailure = code == "offline" ? .offline : code == "invalid_response" ? .invalidResponse : .server(code: code, left: nil)
            return JSON.object(["message": .string(failure.message(store: "the Microsoft Store", wrote: p["wrote"]?.bool ?? false,
                                                                    notCounted: p["notCounted"]?.bool ?? false, paidLeft: loop.left?.paid))]).line
        case "reset": loop.reset(); next = nil
        case "abandon": loop.abandon(); next = nil
        case "stop": loop.stop(); next = nil
        default: return error("Unknown method: \(method)").line
        }
        var out: [String: JSON] = ["canResume": .bool(loop.canResume)]
        if let left = loop.left { out["left"] = ["free": .number(Double(left.free)), "paid": .number(Double(left.paid))] }
        out["packs"] = .array(loop.packs.map { ["product": .string($0.product), "questions": .number(Double($0.questions))] })
        switch next {
        case .none: out["next"] = "none"
        case .credentials(let refresh)?: out["next"] = "credentials"; out["refresh"] = .bool(refresh)
        case .post(let path, let body)?: out["next"] = "post"; out["path"] = .string(path); out["body"] = .string(String(decoding: body, as: UTF8.self))
        case .runTools(let calls)?:
            out["next"] = "runTools"
            out["calls"] = .array(calls.map { ["id": .string($0.id), "name": .string($0.name), "input": $0.input, "chip": .string($0.chip)] })
        case .answered(let text)?: out["next"] = "answered"; out["text"] = .string(text)
        case .left?: out["next"] = "left"
        case .failed(let failure)?:
            out["next"] = "failed"
            switch failure {
            case .offline: out["code"] = "offline"
            case .invalidResponse: out["code"] = "invalid_response"
            case .server(let code, _): out["code"] = .string(code)
            }
            out["resumable"] = .bool(failure.canResume)
        }
        return JSON.object(out).line
    }
}
