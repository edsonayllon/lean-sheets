import AppKit
import SheetCore
import UniformTypeIdentifiers

enum FileTypes {
    static let xlsx = "org.openxmlformats.spreadsheetml.sheet"
    static let csv = "public.comma-separated-values-text"
    static let tsv = "public.tab-separated-values-text"

    static func kind(of typeName: String, url: URL?) -> String {
        let ext = url?.pathExtension.lowercased() ?? ""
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

    // Saves happen only when asked. An .xlsx or .csv from somewhere else shouldn't be rewritten behind
    // someone's back; unsaved work is still kept safe by autosave to a separate place.
    override class var autosavesInPlace: Bool { false }
    override class var autosavesDrafts: Bool { true }
    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { true }

    override func makeWindowControllers() {
        addWindowController(SheetWindowController(document: self))
    }

    // MARK: Reading

    override func read(from url: URL, ofType typeName: String) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        // When restoring after a crash, `url` is the autosaved copy; name the sheet after the real file.
        workbook = try SheetDocument.workbook(from: data, typeName: typeName, url: url, name: fileURL)
        currentSheet = 0
    }

    override func read(from data: Data, ofType typeName: String) throws {
        workbook = try SheetDocument.workbook(from: data, typeName: typeName, url: fileURL)
    }

    static func workbook(from data: Data, typeName: String, url: URL?, name nameURL: URL? = nil) throws -> Workbook {
        let name = (nameURL ?? url)?.deletingPathExtension().lastPathComponent ?? "Sheet1"
        switch FileTypes.kind(of: typeName, url: url) {
        case FileTypes.xlsx:
            do {
                return try Workbook.open(xlsx: data)
            } catch {
                throw NSError(domain: "LeanSheets", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Lean Sheets couldn't open this workbook.",
                    NSLocalizedRecoverySuggestionErrorKey: "\(error) Old .xls files need converting to .xlsx first.",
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
                self.onReload?()
            }
            completionHandler(error)
        }
    }

    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        try super.revert(toContentsOf: url, ofType: typeName)
        onReload?()
    }

    // MARK: Editing (every change goes through here, so it can be undone)

    func setInputs(_ changes: [CellAddress: String], sheet: Int, actionName: String) {
        // A cell of an array formula's range typed back to the number the file had: nothing in its text
        // changes, so it's taken out of the range, and undo restores the workbook.
        let typedBack = workbook.typedBackToFileValue(changes, sheet: sheet)
        if !typedBack.isEmpty {
            perform(actionName, sheet: sheet) { book in
                book.detachFromArrays(sheet: sheet, typedBack)
                book.setInputs(sheet: sheet, book.withArrayResults(changes, sheet: sheet))
            }
            return
        }
        // Clearing an array formula also leaves its results in the rest of its range.
        let changes = workbook.withArrayResults(changes, sheet: sheet)
        var old: [CellAddress: String] = [:]
        for a in changes.keys { old[a] = workbook.input(sheet: sheet, a) }
        guard old != changes else { return }
        workbook.setInputs(sheet: sheet, changes)
        undoManager?.registerUndo(withTarget: self) { doc in
            doc.setInputs(old, sheet: sheet, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        onChange?(sheet, Array(changes.keys))
    }

    /// Paste and Fill. Where array formulas come or go, more changes than what's typed in the cells, so undo
    /// restores the workbook as it was.
    func paste(_ changes: [CellAddress: String], arrays: [CellAddress: Workbook.ArrayCopy], sheet: Int, actionName: String) {
        guard !arrays.isEmpty || workbook.coversArrayFormulas(sheet: sheet, changes.keys) else {
            setInputs(changes, sheet: sheet, actionName: actionName)
            return
        }
        perform(actionName, sheet: sheet) { $0.paste(sheet: sheet, changes, arrays: arrays) }
    }

    /// A change to the sheet's shape (insert, delete, sort, widths). Undo restores the whole workbook as it was.
    func perform(_ actionName: String, sheet: Int, _ body: (Workbook) -> Void) {
        let before = workbook.snapshot()
        body(workbook)
        registerRestore(before, after: workbook.snapshot(), actionName: actionName, sheet: sheet)
        onChange?(sheet, nil)
    }

    private func registerRestore(_ snapshot: Workbook.Snapshot, after: Workbook.Snapshot, actionName: String, sheet: Int) {
        undoManager?.registerUndo(withTarget: self) { doc in
            doc.workbook.restore(snapshot)
            doc.registerRestore(after, after: snapshot, actionName: actionName, sheet: sheet)
            doc.onChange?(sheet, nil)
        }
        undoManager?.setActionName(actionName)
    }
}
