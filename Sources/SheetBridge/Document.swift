import Foundation
import SheetAgent
import SheetCore

/// One open spreadsheet for an app that isn't the Mac's (the Windows app): the workbook, its undo and redo, and
/// whether it has changes that aren't saved. It follows the rules of the Mac's `SheetDocument`, which gets the
/// same things from NSDocument and NSUndoManager:
///
/// - typing and clearing undo by putting the old text back; anything an array formula takes part in, and every
///   structural change, undoes by restoring the whole workbook as it was;
/// - an edit an array formula refuses records nothing;
/// - everything the assistant changes while answering one question is one step.
public final class Document {
    public private(set) var workbook: Workbook
    /// The kind of the file on disk: what Save writes. A converted file (.ods, .xls) is a new .xlsx.
    public private(set) var kind: FileKind
    /// The file's name without its extension, for the window's title and a CSV's sheet.
    public private(set) var name: String
    /// The sheet shown; a CSV or TSV save writes this one.
    public var currentSheet = 0 {
        didSet { currentSheet = Swift.max(0, Swift.min(currentSheet, workbook.sheets.count - 1)) }
    }

    /// One step on the undo list. `undo` and `redo` put the workbook back as it was before and after it.
    struct Step {
        var id: Int
        var name: String
        var sheet: Int
        var undo: Restore
        var redo: Restore
        /// The question whose answer this is, for the assistant's changes; nil for the person's own.
        var question: String?
    }

    enum Restore {
        case inputs([CellAddress: String])
        case snapshot(Workbook.Snapshot)
    }

    private var undoStack: [Step] = []
    private var redoStack: [Step] = []
    private var nextID = 1
    /// The id of the step at the top of the undo list when the file was last saved or read; -1 if the document
    /// has never been saved (a new or converted one), so it shows as edited from the start.
    private var savedID = 0
    /// The undo list is kept to this many steps, as NSUndoManager's levels would.
    static let undoLevels = 200

    public init(workbook: Workbook, kind: FileKind, name: String) {
        self.workbook = workbook
        self.kind = kind.isConverted ? .xlsx : kind
        self.name = name
        if kind.isConverted { savedID = -1 }
    }

    /// A new, empty workbook that hasn't been saved.
    public static func blank(name: String = "Untitled") -> Document {
        let doc = Document(workbook: Workbook.blank(), kind: .csv, name: name)
        doc.savedID = -1
        return doc
    }

    // MARK: State

    private var currentID: Int { undoStack.last?.id ?? 0 }
    public var isEdited: Bool { currentID != savedID }
    public var undoName: String? { undoStack.last?.name }
    public var redoName: String? { redoStack.last?.name }

    /// Saved to a file of `kind` named `name`. If the kind changed (Save As in another format), `reload` is the
    /// file as written, which becomes the workbook, so later saves match it, and the undo list starts over.
    public func saved(kind: FileKind, name: String, reload: Workbook? = nil) {
        self.kind = kind
        self.name = name
        if let reload {
            replace(with: reload)
        } else {
            savedID = currentID
        }
    }

    /// Shown as edited until it's saved: a draft restored after a crash isn't the file it belongs to.
    public func markUnsaved() { savedID = -1 }

    /// Another program saved over the file and it was read again. Unsaved work here is never replaced: with
    /// edits it returns nil and changes nothing, and the file is left alone until a save. Otherwise it returns
    /// the cells of the sheet in view that now show something else.
    @discardableResult
    public func reloaded(_ book: Workbook) -> [CellAddress]? {
        guard !isEdited else { return nil }
        let before = workbook
        replace(with: book)
        return Workbook.changedCells(from: before, to: book, sheet: currentSheet)
    }

    private func replace(with book: Workbook) {
        let sheet = currentSheet
        workbook = book
        currentSheet = sheet
        undoStack = []
        redoStack = []
        savedID = 0
    }

    // MARK: Editing (every change goes through here, so it can be undone)

    private func record(_ step: Step) {
        undoStack.append(step)
        if undoStack.count > Document.undoLevels {
            let dropped = undoStack.prefix(undoStack.count - Document.undoLevels)
            // The way back to what's saved is gone with them: undoing everything left can't make it clean.
            if savedID == 0 || dropped.contains(where: { $0.id == savedID }) { savedID = -1 }
            undoStack.removeFirst(dropped.count)
        }
        redoStack = []
    }

    private func newID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    /// Typing and clearing. Returns the range of the array formula that refused it, or nil if it happened.
    @discardableResult
    public func setInputs(_ changes: [CellAddress: String], sheet: Int, action: String) -> CellRange? {
        if workbook.coversArrayFormulas(sheet: sheet, changes.keys) {
            return attempt(action, sheet: sheet) { $0.setInputs(sheet: sheet, changes) }
        }
        var old: [CellAddress: String] = [:]
        for a in changes.keys { old[a] = workbook.input(sheet: sheet, a) }
        guard old != changes else { return nil }
        if let stopped = workbook.setInputs(sheet: sheet, changes) { return stopped }
        record(Step(id: newID(), name: action, sheet: sheet, undo: .inputs(old), redo: .inputs(changes)))
        return nil
    }

    /// Paste and Fill. Where array formulas come or go, more changes than the cells' text, so undo restores the
    /// workbook as it was.
    @discardableResult
    public func paste(_ changes: [CellAddress: String], arrays: [CellAddress: Workbook.ArrayCopy], sheet: Int, action: String) -> CellRange? {
        guard !arrays.isEmpty || workbook.coversArrayFormulas(sheet: sheet, changes.keys) else {
            return setInputs(changes, sheet: sheet, action: action)
        }
        return attempt(action, sheet: sheet) { $0.paste(sheet: sheet, changes, arrays: arrays) }
    }

    /// An edit an array formula can stop. `body` returns the range that stopped it, as the workbook's editing
    /// functions do; stopped, nothing is recorded.
    @discardableResult
    public func attempt(_ action: String, sheet: Int, _ body: (Workbook) -> CellRange?) -> CellRange? {
        let before = workbook.snapshot()
        if let stopped = body(workbook) { return stopped }
        record(Step(id: newID(), name: action, sheet: sheet, undo: .snapshot(before), redo: .snapshot(workbook.snapshot())))
        return nil
    }

    /// A change nothing stops (widths, fonts, Replace All).
    public func perform(_ action: String, sheet: Int, _ body: (Workbook) -> Void) {
        attempt(action, sheet: sheet) { body($0); return nil }
    }

    /// Undoes the last step. Returns the sheet it was on, or nil if there was nothing to undo.
    @discardableResult
    public func undo() -> Int? {
        guard let step = undoStack.popLast() else { return nil }
        apply(step.undo, sheet: step.sheet)
        var redo = step
        redo.question = nil  // undone, the assistant's step is whole: nothing more is added to it
        redoStack.append(redo)
        return step.sheet
    }

    @discardableResult
    public func redo() -> Int? {
        guard let step = redoStack.popLast() else { return nil }
        apply(step.redo, sheet: step.sheet)
        undoStack.append(step)
        return step.sheet
    }

    private func apply(_ restore: Restore, sheet: Int) {
        switch restore {
        case .inputs(let inputs): _ = workbook.setInputs(sheet: sheet, inputs)
        case .snapshot(let snapshot): workbook.restore(snapshot)
        }
    }

    // MARK: Changes made by the assistant

    /// Runs one of the assistant's tools on the workbook, as `SheetDocument.assist` does on the Mac. The changes
    /// made for one `question` undo together, while nothing else has happened since. A tool that throws has
    /// changed nothing.
    public func assist(question: String, tool: String, input: JSON) throws -> (text: String, change: SheetTools.Change?) {
        let before = workbook.snapshot()
        let ran: (text: String, change: SheetTools.Change?)
        do {
            ran = try SheetTools.call(tool, input, on: workbook, named: name)
        } catch {
            workbook.restore(before)
            throw error
        }
        guard let change = ran.change else { return ran }
        if var top = undoStack.last, top.question == question, redoStack.isEmpty {
            top.redo = .snapshot(workbook.snapshot())
            top.sheet = change.sheet
            // A new id, so a save in between doesn't leave the document looking clean.
            top.id = newID()
            undoStack[undoStack.count - 1] = top
        } else {
            record(Step(id: newID(), name: "Assistant Changes", sheet: change.sheet, undo: .snapshot(before),
                        redo: .snapshot(workbook.snapshot()), question: question))
        }
        return ran
    }
}
