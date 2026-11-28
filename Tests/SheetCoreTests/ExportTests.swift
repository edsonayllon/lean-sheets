import XCTest
@testable import SheetCore

/// Writes sample files for checking in another app (Excel, Numbers, openpyxl). Runs only when
/// LEAN_SHEETS_EXPORT_DIR is set.
final class ExportTests: XCTestCase {
    func testExportSamples() throws {
        guard let dir = ProcessInfo.processInfo.environment["LEAN_SHEETS_EXPORT_DIR"] else { return }
        let url = URL(fileURLWithPath: dir)
        let edited = try Workbook.open(xlsx: XLSXTests.fixture())
        edited.setInput(sheet: 0, CellAddress("B3")!, "500")
        edited.setInput(sheet: 0, CellAddress("D1")!, "2026-11-27")
        edited.insertRows(sheet: 0, at: 0, count: 1)
        try XLSXTests.fixture().write(to: url.appendingPathComponent("fixture.xlsx"))
        try edited.xlsxData().write(to: url.appendingPathComponent("edited.xlsx"))
        let csv = Workbook.open(csv: Data("name,zip,joined,total\nAnn,02134,2026-01-05,=SUM(1,2)\n".utf8), name: "People")
        try csv.xlsxData().write(to: url.appendingPathComponent("from-csv.xlsx"))
    }
}
