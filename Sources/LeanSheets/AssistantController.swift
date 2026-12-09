import AppKit
import SheetAgent
import SheetCore
import StoreKit

/// The assistant for one window: it takes a question from the panel, lets the model work on the open
/// spreadsheet through the same tools the MCP server offers, and shows what happened.
///
/// Three promises are kept here. Nothing leaves the Mac until the person has agreed to it once. Everything the
/// assistant changes for one question is one step on the undo list. And a question that fails costs nothing
/// and, where it can be, is kept to try again.
@MainActor
final class AssistantController {
    let panel = AssistantPanel()
    private weak var host: SheetWindowController?
    private let store: QuestionSelling
    private let session: AssistantSession
    private let offered: Bool
    /// Whether the person has agreed to cells being sent. Read each time, so agreeing in one window counts in all.
    var hasConsent: () -> Bool = { AssistantConfig.hasConsent }

    private var task: Task<Void, Never>?
    /// The question being answered: its changes to the sheet undo together.
    private var question = UUID()
    /// Whether the question being answered has changed the sheet yet.
    private var wrote = false
    /// How many questions were left when the question being answered was asked, if the server had said.
    private var leftBefore: Int?
    private var greeted = false
    private var observer: NSObjectProtocol?

    init(host: SheetWindowController, transport: AssistantTransport = WebTransport(),
         record: @escaping (_ refresh: Bool) async throws -> String = Install.record, offered: Bool = AssistantConfig.isOffered,
         store: QuestionSelling? = nil) {
        self.host = host
        self.offered = offered
        self.store = store ?? QuestionStore.shared
        session = AssistantSession(transport: transport, record: record)
        panel.onSend = { [weak self] in self?.send($0) }
        panel.onStop = { [weak self] in self?.task?.cancel() }
        panel.onLeft = { [weak self] in self?.offerPacks("Each pack is yours until it's used; questions don't expire.") }
        observer = NotificationCenter.default.addObserver(forName: .questionsLeftChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.purchaseArrived() }
        }
    }

    deinit {
        task?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// Whether a question is being answered.
    var isWorking: Bool { task != nil }

    /// Waits for the question being answered, if one is. For tests.
    func finish() async { await task?.value }

    /// The window is closing: a question still being answered is stopped, since its sheet is going away.
    func close() {
        task?.cancel()
        task = nil
    }

    // MARK: Opening

    /// The panel came into view.
    func opened() {
        guard offered else {
            if !greeted {
                panel.disable("Not in this copy")
                panel.addNotice("The assistant comes with the copy of Lean Sheets from the Mac App Store. This copy lets an AI you already use, such as Claude Code, work on your files through its MCP server.")
            }
            greeted = true
            return
        }
        if !greeted, !panel.hasConversation {
            panel.addHint("Ask a question about this sheet, or say what to change. Changes show in the sheet as they're made, and Undo takes them back.")
        }
        greeted = true
        // Before the person has agreed to anything, nothing is sent, not even to ask what's left.
        if hasConsent() { connect() }
    }

    private func connect() {
        store.start()
        guard task == nil else { return }
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.session.refreshLeft()
            self.showLeft()
        }
    }

    // MARK: Asking

    func send(_ text: String) {
        guard offered, task == nil else { return }
        guard hasConsent() else {
            askConsent { [weak self] allowed in
                guard let self else { return }
                if allowed { self.start(text); self.connect() } else { self.panel.setDraft(text) }
            }
            return
        }
        start(text)
    }

    /// Asks `text`, or with nil carries on the question that stopped partway.
    private func start(_ text: String?) {
        guard task == nil, let host else { return }
        if host.grid.isEditing { host.grid.commitEditing() }
        if let text {
            panel.addQuestion(text)
            question = UUID()
            wrote = false
            leftBefore = session.left?.total
            host.grid.lit = []
        }
        panel.setBusy(true)
        task = Task { [weak self] in
            guard let self else { return }
            let runTool: AssistantSession.ToolRunner = { [weak self] call in
                await self?.run(call) ?? ("The window was closed.", true)
            }
            do {
                let answer: String
                if let text {
                    answer = try await self.session.ask(self.framed(text), runTool: runTool)
                } else {
                    answer = try await self.session.resume(runTool: runTool)
                }
                self.panel.setBusy(false)
                self.panel.addAnswer(answer.isEmpty ? "Done." : answer)
            } catch let failure as AssistantFailure {
                self.panel.setBusy(false)
                self.show(failure)
            } catch {
                self.panel.setBusy(false)
                self.panel.addNotice("Stopped." + self.whatStays)
            }
            // A closed window has already let go of this question.
            guard !Task.isCancelled || self.task != nil else { return }
            self.task = nil
            self.showLeft()
        }
    }

    /// The question with what the person is looking at, so "fix this" and "this column" mean something.
    private func framed(_ text: String) -> String {
        guard let host else { return text }
        let book = host.workbook
        let sheet = book.sheets.indices.contains(host.sheetIndex) ? book.sheets[host.sheetIndex].name : ""
        return "[In Lean Sheets: the file is \(fileName), the sheet in view is \"\(sheet)\", and \(host.grid.selection.description) is selected.]\n\n\(text)"
    }

    private var fileName: String {
        host?.sheetDocument?.fileURL?.lastPathComponent ?? host?.sheetDocument?.displayName ?? "Untitled"
    }

    /// Runs one tool call on the open workbook, through the document so it can be undone.
    private func run(_ call: AssistantToolCall) -> (text: String, isError: Bool) {
        guard let document = host?.sheetDocument, !Task.isCancelled else { return ("The spreadsheet was closed.", true) }
        panel.addChip(AssistantController.chip(call))
        let name = fileName
        do {
            let text = try document.assist(question) { book -> (result: String, change: (sheet: Int, cells: [CellAddress]?)?) in
                let ran = try SheetTools.call(call.name, call.input, on: book, named: name)
                if ran.change != nil { wrote = true }
                return (ran.text, ran.change.map { ($0.sheet, $0.cells) })
            }
            return (text, false)
        } catch let failure as SheetTools.Failure {
            return (failure.message, true)
        } catch {
            return ("The tool failed: \(error)", true)
        }
    }

    /// A tool call in a few words, as the website's replay shows it: `write_cells D2 = 8`.
    static func chip(_ call: AssistantToolCall) -> String { call.chip }

    // MARK: When it goes wrong

    /// A reminder, after a question that stopped, that what it had already done is still there.
    private var whatStays: String {
        wrote ? " What it had already changed is still in the sheet, and Undo takes it back." : ""
    }

    /// Said only when it's known: the server's count of what's left is the same as before the question.
    private var notCounted: String {
        guard let before = leftBefore, let after = session.left?.total, after == before else { return "" }
        return " The question wasn't counted."
    }

    private func show(_ failure: AssistantFailure) {
        let again: [(title: String, run: () -> Void)] = session.canResume ? [("Try Again", { [weak self] in self?.start(nil) })] : []
        if case .server("no_questions", _) = failure {
            return offerPacks(failure.message(store: "the App Store", wrote: wrote, notCounted: false, paidLeft: session.left?.paid))
        }
        let message = failure.message(store: "the App Store", wrote: wrote, notCounted: !notCounted.isEmpty, paidLeft: session.left?.paid)
        // Only the failures that pass can be tried again from where they stopped.
        let retry: Bool
        switch failure {
        case .offline: retry = true
        case .server(let code, _): retry = ["busy", "failed"].contains(code)
        case .invalidResponse: retry = false
        }
        panel.addNotice(message, actions: retry ? again : [])
    }

    // MARK: Questions left, and more of them

    private func showLeft() {
        guard let left = session.left else { return panel.setLeft(nil, canBuy: false) }
        let text: String
        if left.total == 0 {
            text = "No questions left"
        } else if left.paid == 0 {
            text = "\(left.free) free question\(left.free == 1 ? "" : "s") left"
        } else {
            text = "\(left.total) question\(left.total == 1 ? "" : "s") left"
        }
        panel.setLeft(text, canBuy: !session.packs.isEmpty)
    }

    /// Shows the packs the App Store sells, under `why`. This is the only place anything is sold.
    private func offerPacks(_ why: String) {
        Task { [weak self] in
            guard let self else { return }
            // What's on sale comes with what's left; if that was never heard (no connection then), ask now.
            if self.session.packs.isEmpty, self.task == nil {
                _ = try? await self.session.refreshLeft()
                self.showLeft()
            }
            let offers = await self.store.offers(for: self.session.packs)
            guard !offers.isEmpty else {
                self.panel.addNotice(why + " More can't be bought right now.")
                return
            }
            self.panel.addNotice(why, actions: offers.map { offer in
                ("\(offer.pack.questions) questions  \(offer.price)", { [weak self] in self?.buy(offer.pack) })
            })
        }
    }

    private func buy(_ pack: QuestionPack) {
        Task { [weak self] in
            guard let self else { return }
            do {
                switch try await self.store.buy(pack) {
                case .added, .cancelled: break  // an added pack is announced to every window by `purchaseArrived`
                case .pending: self.panel.addNotice("The purchase is waiting for approval. The questions are added when it's approved.")
                }
            } catch {
                self.panel.addNotice("The purchase couldn't be completed. If it was paid for, the questions are added the next time you open the assistant.")
            }
        }
    }

    /// Questions were bought (here, in another window, or approved later). A question that was waiting for
    /// them is carried on.
    private func purchaseArrived() {
        guard offered, task == nil else { return }
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.session.refreshLeft()
            self.showLeft()
            if self.session.canResume, (self.session.left?.total ?? 0) > 0 { self.start(nil) }
        }
    }

    // MARK: Consent

    /// Asked once, before the first question is sent: what leaves the Mac, where it goes and what's kept.
    private func askConsent(_ done: @escaping (Bool) -> Void) {
        guard let window = host?.window else { return done(false) }
        let alert = NSAlert()
        alert.messageText = "Send cells to the assistant?"
        alert.informativeText = "To answer, the assistant reads the cells your question is about. Your question and those cells are sent to Lean Sheets' server and on to Claude, the AI from Anthropic that writes the answer. Lean Sheets keeps a count of your questions and nothing else.\n\nNothing is sent until you ask, and anything the assistant changes can be undone."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Not Now")
        alert.beginSheetModal(for: window) { response in
            let allowed = response == .alertFirstButtonReturn
            if allowed { AssistantConfig.hasConsent = true }
            done(allowed)
        }
    }
}
