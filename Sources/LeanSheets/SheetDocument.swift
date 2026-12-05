import AppKit
import SheetCore
import UniformTypeIdentifiers

enum FileTypes {
    static let xlsx = "org.openxmlformats.spreadsheetml.sheet"
    static let csv = "public.comma-separated-values-text"
    static let tsv = "public.tab-separated-values-text"
    /// Read by converting: what LibreOffice saves, and what Excel saved before 2007.
    static let ods = "org.oasis-open.opendocument.spreadsheet"
    static let xls = "com.microsoft.excel.xls"

    static func kind(of typeName: String, url: URL?) -> String {
        let ext = url?.pathExtension.lowercased() ?? ""
        if typeName == ods || ext == "ods" { return ods }
        if typeName == xls || ext == "xls" { return xls }
        if typeName == xlsx || ext == "xlsx" || ext == "xlsm" { return xlsx }
        if typeName == tsv || ext == "tsv" || ext == "tab" { return tsv }
        if let t = UTType(typeName), t.conforms(to: .tabSeparatedText) { return tsv }
        return csv
    }
}

/// One open spreadsheet file. Undo, the edited dot, Save As with a format menu, Open Recent and crash recovery
/// all come from NSDocument.
@objc(SheetDocument)
final class SheetDocument: NSDocument {
    private(set) var workbook = Workbook.blank()
    /// The sheet shown in the window; CSV and TSV saves write this one.
    var currentSheet = 0
    /// Called after every change, with the cells that changed (nil for structural changes).
    var onChange: ((_ sheet: Int, _ cells: [CellAddress]?) -> Void)?
    var onReload: (() -> Void)?
    /// The file this workbook was converted from when it was opened (.ods, .xls), until the window is made.
    private var convertedFrom: URL?

    // Saves happen only when asked. An .xlsx or .csv from somewhere else shouldn't be rewritten behind
    // someone's back; unsaved work is still kept safe by autosave to a separate place.
    override class var autosavesInPlace: Bool { false }
    override class var autosavesDrafts: Bool { true }
    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { true }

    override func makeWindowControllers() {
        let controller = SheetWindowController(document: self)
        addWindowController(controller)
        if let original = convertedFrom {
            convertedFrom = nil
            becomeConvertedCopy(of: original, in: controller.window)
        }
    }

    /// An .ods or .xls is opened as a new workbook holding what was read from it. It has no file of its own
    /// yet, so Save asks where to put the .xlsx, and the original is never written to. The person is told
    /// once, in the window, what came across and what didn't.
    private func becomeConvertedCopy(of original: URL, in window: NSWindow?) {
        let old = FileTypes.kind(of: "", url: original) == FileTypes.xls
        fileURL = nil
        fileType = FileTypes.xlsx
        fileModificationDate = nil
        displayName = original.deletingPathExtension().lastPathComponent
        updateChangeCount(.changeDone)
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Opened as a copy"
        alert.informativeText = "\(original.lastPathComponent) is \(old ? "an old Excel workbook" : "an OpenDocument spreadsheet"), which Lean Sheets reads but doesn't save. This is a copy of it as an Excel workbook: \(old ? "the values came across, with each formula's last result in place of the formula" : "the values and formulas came across"), and formatting and charts did not. The original file is unchanged."
        alert.addButton(withTitle: "OK")
        // Shown once the window is on screen, so it arrives as a sheet on it.
        DispatchQueue.main.async { alert.beginSheetModal(for: window) }
    }

    // MARK: Reading

    override func read(from url: URL, ofType typeName: String) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        // When restoring after a crash, `url` is the autosaved copy; name the sheet after the real file.
        workbook = try SheetDocument.workbook(from: data, typeName: typeName, url: url, name: fileURL)
        currentSheet = 0
        let kind = FileTypes.kind(of: typeName, url: url)
        if kind == FileTypes.ods || kind == FileTypes.xls { convertedFrom = url }
    }

    override func read(from data: Data, ofType typeName: String) throws {
        workbook = try SheetDocument.workbook(from: data, typeName: typeName, url: fileURL)
    }

    static func workbook(from data: Data, typeName: String, url: URL?, name nameURL: URL? = nil) throws -> Workbook {
        let name = (nameURL ?? url)?.deletingPathExtension().lastPathComponent ?? "Sheet1"
        switch FileTypes.kind(of: typeName, url: url) {
        case FileTypes.ods, FileTypes.xls:
            let old = FileTypes.kind(of: typeName, url: url) == FileTypes.xls
            do {
                return old ? try XLS.read(data) : try ODS.read(data)
            } catch {
                throw NSError(domain: "LeanSheets", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Lean Sheets couldn't open this \(old ? "workbook" : "spreadsheet").",
                    NSLocalizedRecoverySuggestionErrorKey: "\(error)",
                ])
            }
        case FileTypes.xlsx:
            do {
                return try Workbook.open(xlsx: data)
            } catch {
                throw NSError(domain: "LeanSheets", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Lean Sheets couldn't open this workbook.",
                    NSLocalizedRecoverySuggestionErrorKey: "\(error)",
                ])
            }
        case FileTypes.tsv:
            return Workbook.open(csv: data, name: name, delimiter: 9)
        default:
            return Workbook.open(csv: data, name: name)
        }
    }

    // MARK: Writing

    override func writableTypes(for saveOperation: NSDocument.SaveOperationType) -> [String] {
        [FileTypes.xlsx, FileTypes.csv, FileTypes.tsv]
    }

    override func data(ofType typeName: String) throws -> Data {
        let sheet = min(currentSheet, workbook.sheets.count - 1)
        switch FileTypes.kind(of: typeName, url: nil) {
        case FileTypes.xlsx:
            return try workbook.xlsxData()
        case FileTypes.tsv:
            var format = CSVFormat.tab
            if case .csv(let f) = workbook.format { format = f; format.delimiter = 9 }
            return workbook.csvData(sheet: sheet, format: format)
        default:
            var format = CSVFormat()
            if case .csv(let f) = workbook.format { format = f; if f.delimiter == 9 { format.delimiter = 44 } }
            return workbook.csvData(sheet: sheet, format: format)
        }
    }

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        let target = FileTypes.kind(of: typeName, url: url)
        let changesFormat = saveOperation != .autosaveElsewhereOperation && fileType.map { FileTypes.kind(of: $0, url: fileURL) } != target

        // CSV holds one sheet. Say so before the others are left out, instead of after.
        if changesFormat, target != FileTypes.xlsx, workbook.sheets.count > 1, let window = windowControllers.first?.window {
            let alert = NSAlert()
            alert.messageText = "Save only “\(workbook.sheets[currentSheet].name)”?"
            alert.informativeText = "A \(target == FileTypes.tsv ? "TSV" : "CSV") file holds one sheet, so the other \(workbook.sheets.count - 1) and any formatting won't be in it. The original workbook isn't changed."
            alert.addButton(withTitle: "Save This Sheet")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    self.finishSave(to: url, ofType: typeName, for: saveOperation, reload: true, completionHandler: completionHandler)
                } else {
                    completionHandler(CocoaError(.userCancelled))
                }
            }
            return
        }
        finishSave(to: url, ofType: typeName, for: saveOperation, reload: changesFormat, completionHandler: completionHandler)
    }

    private func finishSave(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType, reload: Bool,
                            completionHandler: @escaping (Error?) -> Void) {
        super.save(to: url, ofType: typeName, for: saveOperation) { error in
            // After Save As in another format, show the file as it now is, so later saves match it.
            if error == nil, reload, saveOperation == .saveAsOperation || saveOperation == .saveOperation,
               let data = try? Data(contentsOf: url), let book = try? SheetDocument.workbook(from: data, typeName: typeName, url: url) {
                let sheet = self.currentSheet
                self.workbook = book
                self.currentSheet = min(sheet, book.sheets.count - 1)
                self.undoManager?.removeAllActions()
                self.assisted = nil
                self.onReload?()
            }
            completionHandler(error)
        }
    }

    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        try super.revert(toContentsOf: url, ofType: typeName)
        onReload?()
    }

    // MARK: Changes made by something else

    /// Called after the file was changed by another program and read again, with the cells on the sheet in
    /// view that now show something else.
    var onExternalChange: ((_ cells: [CellAddress]) -> Void)?

    /// The system says the file changed. An AI agent writing through the MCP server is the usual cause, and
    /// the person watching should see its edit arrive.
    override func presentedItemDidChange() {
        super.presentedItemDidChange()
        DispatchQueue.main.async { [weak self] in self?.reloadIfChangedOnDisk() }
    }

    /// Shows what another program saved over the file, if it did. Unsaved work here is never replaced: the
    /// file is left alone until a save, when the system asks which version to keep. True if it reloaded.
    @discardableResult
    func reloadIfChangedOnDisk() -> Bool {
        guard let url = fileURL, let type = fileType, !isDocumentEdited,
              // Asked of the file system each time: a URL remembers the dates it has already been asked for.
              let onDisk = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
              let known = fileModificationDate, onDisk > known else { return false }
        let before = workbook
        let sheet = currentSheet
        // A file caught halfway through being written doesn't open; it's read again when the next change is reported.
        guard let book = try? SheetDocument.workbook(from: Data(contentsOf: url), typeName: type, url: url) else { return false }
        workbook = book
        currentSheet = min(sheet, book.sheets.count - 1)
        fileModificationDate = onDisk
        undoManager?.removeAllActions()
        assisted = nil
        onExternalChange?(SheetDocument.changedCells(from: before, to: book, sheet: currentSheet))
        return true
    }

    /// The cells of a sheet that show something else in `new` than in `old`. Past 200,000 cells it isn't
    /// worked out: the sheet is still reloaded, there's just no flash to say where.
    static func changedCells(from old: Workbook, to new: Workbook, sheet: Int) -> [CellAddress] {
        guard old.sheets.indices.contains(sheet), new.sheets.indices.contains(sheet) else { return [] }
        let a = old.usedSize(sheet: sheet), b = new.usedSize(sheet: sheet)
        let rows = max(a.rows, b.rows), cols = max(a.cols, b.cols)
        guard rows * cols <= 200_000 else { return [] }
        var changed: [CellAddress] = []
        for row in 0..<rows {
            for col in 0..<cols {
                let cell = CellAddress(row: row, col: col)
                if old.display(sheet: sheet, cell) != new.display(sheet: sheet, cell) { changed.append(cell) }
            }
        }
        return changed
    }

    // MARK: Editing (every change goes through here, so it can be undone)

    /// Called when an edit is refused because it would have changed part of the array formula in `range`.
    var onRefuse: ((_ sheet: Int, _ range: CellRange) -> Void)?

    /// Typing and clearing. Like `paste` and `attempt`, it returns false if the edit was refused.
    @discardableResult
    func setInputs(_ changes: [CellAddress: String], sheet: Int, actionName: String) -> Bool {
        // An edit to an array formula's cells that's allowed (a new formula for it, or all of it cleared) is
        // more than those cells' text changing, so undo restores the workbook as it was.
        assisted = nil
        if workbook.coversArrayFormulas(sheet: sheet, changes.keys) {
            return attempt(actionName, sheet: sheet) { $0.setInputs(sheet: sheet, changes) }
        }
        var old: [CellAddress: String] = [:]
        for a in changes.keys { old[a] = workbook.input(sheet: sheet, a) }
        guard old != changes else { return true }
        if let stopped = workbook.setInputs(sheet: sheet, changes) {
            onRefuse?(sheet, stopped)
            return false
        }
        undoManager?.registerUndo(withTarget: self) { doc in
            doc.setInputs(old, sheet: sheet, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        onChange?(sheet, Array(changes.keys))
        return true
    }

    /// Paste and Fill. Where array formulas come or go, more changes than what's typed in the cells, so undo
    /// restores the workbook as it was.
    @discardableResult
    func paste(_ changes: [CellAddress: String], arrays: [CellAddress: Workbook.ArrayCopy], sheet: Int, actionName: String) -> Bool {
        guard !arrays.isEmpty || workbook.coversArrayFormulas(sheet: sheet, changes.keys) else {
            return setInputs(changes, sheet: sheet, actionName: actionName)
        }
        return attempt(actionName, sheet: sheet) { $0.paste(sheet: sheet, changes, arrays: arrays) }
    }

    /// An edit an array formula can stop: the workbook's own answer says whether it happened. `body` returns
    /// the range that stopped it, as the workbook's editing functions do. Stopped, nothing is recorded for
    /// undo and the window is told why.
    @discardableResult
    func attempt(_ actionName: String, sheet: Int, _ body: (Workbook) -> CellRange?) -> Bool {
        assisted = nil
        let before = workbook.snapshot()
        if let stopped = body(workbook) {
            onRefuse?(sheet, stopped)
            return false
        }
        registerRestore(before, after: workbook.snapshot(), actionName: actionName, sheet: sheet)
        onChange?(sheet, nil)
        return true
    }

    /// A change nothing stops (widths, fonts). Undo restores the whole workbook as it was.
    func perform(_ actionName: String, sheet: Int, _ body: (Workbook) -> Void) {
        attempt(actionName, sheet: sheet) { body($0); return nil }
    }

    private func registerRestore(_ snapshot: Workbook.Snapshot, after: Workbook.Snapshot, actionName: String, sheet: Int) {
        undoManager?.registerUndo(withTarget: self) { doc in
            doc.workbook.restore(snapshot)
            doc.registerRestore(after, after: snapshot, actionName: actionName, sheet: sheet)
            doc.onChange?(sheet, nil)
        }
        undoManager?.setActionName(actionName)
    }

    // MARK: Changes made by the assistant

    /// What the assistant changed while answering one question: the workbook before its first change and
    /// after its latest. It's one step on the undo list however many changes the answer took.
    private final class AssistedEdit {
        let question: UUID
        let before: Workbook.Snapshot
        var after: Workbook.Snapshot
        var sheet: Int

        init(question: UUID, before: Workbook.Snapshot, after: Workbook.Snapshot, sheet: Int) {
            self.question = question
            self.before = before
            self.after = after
            self.sheet = sheet
        }
    }

    /// The assistant's step at the top of the undo list, while nothing else has happened since. A change by
    /// the person, an undo, a save in another format or a reload closes it, and the assistant's next change
    /// starts a step of its own.
    private var assisted: AssistedEdit?

    /// Runs one of the assistant's tools on the workbook. `body` returns the tool's answer and what it changed
    /// (nil if it only read), and a tool that throws has changed nothing. The changes made for one `question`
    /// undo together.
    func assist<T>(_ question: UUID, _ body: (Workbook) throws -> (result: T, change: (sheet: Int, cells: [CellAddress]?)?)) rethrows -> T {
        let before = workbook.snapshot()
        let ran: (result: T, change: (sheet: Int, cells: [CellAddress]?)?)
        do {
            ran = try body(workbook)
        } catch {
            // A refusal comes before anything is written. Restoring is for a failure that didn't.
            workbook.restore(before)
            throw error
        }
        guard let done = ran.change else { return ran.result }
        if let edit = assisted, edit.question == question {
            edit.after = workbook.snapshot()
            edit.sheet = done.sheet
            // A save in between made the document clean; it has changed again.
            if !isDocumentEdited { updateChangeCount(.changeDone) }
        } else {
            let edit = AssistedEdit(question: question, before: before, after: workbook.snapshot(), sheet: done.sheet)
            assisted = edit
            registerAssisted(edit, restoresBefore: true)
        }
        onAssist?(done.sheet, done.cells)
        return ran.result
    }

    /// Called after the assistant changed the workbook, in place of `onChange`.
    var onAssist: ((_ sheet: Int, _ cells: [CellAddress]?) -> Void)?

    private func registerAssisted(_ edit: AssistedEdit, restoresBefore: Bool) {
        undoManager?.registerUndo(withTarget: self) { doc in
            // Undone or redone, the step is whole: nothing is added to it afterwards.
            doc.assisted = nil
            doc.workbook.restore(restoresBefore ? edit.before : edit.after)
            doc.registerAssisted(edit, restoresBefore: !restoresBefore)
            doc.onChange?(edit.sheet, nil)
        }
        undoManager?.setActionName("Assistant Changes")
    }
}
