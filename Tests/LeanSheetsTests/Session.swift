import AppKit
import XCTest
@testable import LeanSheets
@testable import SheetCore

/// One open document with its window and grid, driven the way a person drives it: select, type, cut, paste,
/// undo. Nothing is shown unless a test asks for it, and each session has a pasteboard of its own, so running
/// the tests doesn't touch what's on screen or what someone has copied.
final class Session {
    let document = SheetDocument()
    let controller: SheetWindowController
    let pasteboard: NSPasteboard
    var grid: GridView { controller.grid }
    var workbook: Workbook { document.workbook }
    var window: NSWindow { controller.window! }

    /// Opens a workbook whose one sheet has `rows` as its <sheetData>. `sharing` gives it another session's
    /// pasteboard, as two windows of the app share one.
    init(_ rows: String = Session.sample, sharing other: Session? = nil) throws {
        _ = NSApplication.shared
        try document.read(from: Session.xlsx(rows), ofType: FileTypes.xlsx)
        controller = SheetWindowController(document: document)
        document.addWindowController(controller)
        pasteboard = other?.pasteboard ?? NSPasteboard.withUniqueName()
        controller.grid.pasteboard = pasteboard
    }

    deinit {
        window.close()
        pasteboard.releaseGlobally()
    }

    /// Puts the window on screen, fully transparent, for what only happens there: alerts, and the toolbar.
    func show() {
        window.alphaValue = 0
        window.orderFront(nil)
        window.layoutIfNeeded()
    }

    // MARK: What a person does

    /// One user action. The app gets one undo step for each because the run loop comes round between them,
    /// so here it's turned once after each.
    func act(_ body: () -> Void) {
        body()
        RunLoop.current.run(until: Date())
    }

    func select(_ cells: String) {
        let range = Session.range(cells)
        grid.select(range.start, animated: false, scroll: false)
        if !range.isSingle { grid.select(range.end, extend: true, animated: false, scroll: false) }
    }

    /// Starts typing in a cell and presses Return. False if the editor didn't open.
    @discardableResult
    func type(_ text: String, in cell: String) -> Bool {
        select(cell)
        var opened = false
        act {
            grid.beginEditing(initial: text, byTyping: true)
            opened = grid.isEditing
            grid.commitEditing()
        }
        return opened
    }

    func copy(_ cells: String) { select(cells); grid.copy(nil) }
    func cut(_ cells: String) { select(cells); act { grid.cut(nil) } }
    func paste(at cell: String) { select(cell); act { grid.paste(nil) } }
    func delete(_ cells: String) { select(cells); act { grid.delete(nil) } }
    func fillDown(_ cells: String) { select(cells); act { grid.fillDown(nil) } }
    func undo() { document.undoManager?.undo() }
    func redo() { document.undoManager?.redo() }
    var canUndo: Bool { document.undoManager?.canUndo == true }

    /// The words of the alert that's up, if one is, which is then dismissed.
    func dismissAlert() -> String? {
        guard let sheet = window.attachedSheet else { return nil }
        func words(_ view: NSView) -> [String] {
            ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(words)
        }
        let text = sheet.contentView.map(words)?.joined(separator: " ")
        window.endSheet(sheet)
        RunLoop.current.run(until: Date())
        return text
    }

    // MARK: What a person sees

    func value(_ cell: String) -> CellValue { workbook.value(sheet: 0, Session.address(cell)) }
    func values(_ cells: String) -> [CellValue] {
        let range = Session.range(cells)
        return range.rows.flatMap { r in range.cols.map { workbook.value(sheet: 0, CellAddress(row: r, col: $0)) } }
    }
    func input(_ cell: String) -> String { workbook.input(sheet: 0, Session.address(cell)) }
    var formulaBar: NSTextField { controller.content.formulaBar.field }
    /// The cells Copy or Cut last put on the pasteboard, and whether it was a cut.
    var copied: (cells: [[String]], cut: Bool)? {
        guard let data = pasteboard.data(forType: GridView.cellsType),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cells = payload["cells"] as? [[String]] else { return nil }
        return (cells, payload["cut"] as? Bool == true)
    }
    /// The sheet as it would be saved.
    func saved() throws -> String {
        String(decoding: try Zip.read(workbook.xlsxData()).first { $0.name == "xl/worksheets/sheet1.xml" }!.data, as: UTF8.self)
    }

    static func address(_ s: String) -> CellAddress { CellAddress(s)! }
    static func range(_ s: String) -> CellRange {
        let p = s.split(separator: ":")
        return CellRange(CellAddress(p[0])!, CellAddress(p[p.count - 1])!)
    }

    // MARK: The workbook

    /// A1:B3 holds 2,3 / 4,5 / 6,7 and H1 is =A1*2. D5:D7 is one array formula, {=A1:A3*B1:B3}: 6, 20, 42.
    /// G5 is a one-cell array formula, {=SUM(A1:A3*B1:B3)}: 68. C9:C10 is a FILTER that Lean Sheets doesn't
    /// work out, showing the file's 4 and 6, and E9 an XMATCH, another function it doesn't have.
    static let sample = """
    <row r="1"><c r="A1"><v>2</v></c><c r="B1"><v>3</v></c><c r="H1"><f>A1*2</f><v>4</v></c></row>\
    <row r="2"><c r="A2"><v>4</v></c><c r="B2"><v>5</v></c></row>\
    <row r="3"><c r="A3"><v>6</v></c><c r="B3"><v>7</v></c></row>\
    <row r="5"><c r="D5"><f t="array" ref="D5:D7">A1:A3*B1:B3</f><v>6</v></c>\
    <c r="G5"><f t="array" ref="G5">SUM(A1:A3*B1:B3)</f><v>68</v></c></row>\
    <row r="6"><c r="D6"><v>20</v></c></row><row r="7"><c r="D7"><v>42</v></c></row>\
    <row r="9"><c r="C9"><f t="array" ref="C9:C10">_xlfn._xlws.FILTER(A1:A3,B1:B3&gt;3)</f><v>4</v></c>\
    <c r="E9"><f>_xlfn.XMATCH(4,A1:A3)</f><v>2</v></c></row>\
    <row r="10"><c r="C10"><v>6</v></c></row>
    """

    static func xlsx(_ rows: String) -> Data {
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let pkg = "http://schemas.openxmlformats.org/package/2006/relationships"
        let sheet = "application/vnd.openxmlformats-officedocument.spreadsheetml"
        let parts = [
            "[Content_Types].xml": """
            <?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
            <Default Extension="xml" ContentType="application/xml"/>\
            <Override PartName="/xl/workbook.xml" ContentType="\(sheet).sheet.main+xml"/>\
            <Override PartName="/xl/worksheets/sheet1.xml" ContentType="\(sheet).worksheet+xml"/></Types>
            """,
            "_rels/.rels": """
            <?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="\(pkg)">\
            <Relationship Id="rId1" Type="\(rel)/officeDocument" Target="xl/workbook.xml"/></Relationships>
            """,
            "xl/workbook.xml": """
            <?xml version="1.0" encoding="UTF-8"?><workbook xmlns="\(main)" xmlns:r="\(rel)"><sheets>\
            <sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>
            """,
            "xl/_rels/workbook.xml.rels": """
            <?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="\(pkg)">\
            <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/></Relationships>
            """,
            "xl/worksheets/sheet1.xml": """
            <?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="\(main)"><sheetData>\(rows)</sheetData></worksheet>
            """,
        ]
        let order = ["[Content_Types].xml", "_rels/.rels", "xl/workbook.xml", "xl/_rels/workbook.xml.rels", "xl/worksheets/sheet1.xml"]
        return Zip.write(order.map { ZipEntry(name: $0, data: Data(parts[$0]!.utf8)) })
    }
}
