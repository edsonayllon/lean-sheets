import XCTest
@testable import SheetCore

final class FontTests: XCTestCase {
    func testCSVNumbersReadAndShowLikeNumbers() {
        let book = Workbook.open(csv: Data("a,b,c,d,e\n1234567.5,$1,200,45%,2026-11-27,2024\n".utf8), name: "t")
        func cell(_ c: Int) -> CellAddress { CellAddress(row: 1, col: c) }
        XCTAssertEqual(book.display(sheet: 0, cell(0)).text, "1,234,567.5")
        XCTAssertEqual(book.value(sheet: 0, cell(1)), .number(1))  // "$1" then "200": plain comma splits fields
        XCTAssertEqual(book.value(sheet: 0, cell(3)), .number(0.45))
        XCTAssertEqual(book.display(sheet: 0, cell(3)).kind, .number)
        XCTAssertEqual(book.display(sheet: 0, cell(5)).text, "2024")  // whole numbers stay as typed
        XCTAssertNil(book.font(sheet: 0, cell(0)))
        // Saving without edits gives back the same bytes.
        XCTAssertEqual(String(decoding: book.csvData(sheet: 0), as: UTF8.self), "a,b,c,d,e\n1234567.5,$1,200,45%,2026-11-27,2024\n")
    }

    func testReadableKeepsOddNumbersAsTyped() {
        XCTAssertEqual(CellInput.readable("-12345.25"), "-12,345.25")
        XCTAssertEqual(CellInput.readable("0123.5"), "0123.5")
        XCTAssertEqual(CellInput.readable("1e5"), "1e5")
        XCTAssertEqual(CellInput.readable("999.5"), "999.5")
    }

    func testFontsSurviveSaveAndReopen() throws {
        let book = Workbook.blank()
        book.setInput(sheet: 0, CellAddress(row: 0, col: 0), "Title")
        book.setInput(sheet: 0, CellAddress(row: 1, col: 0), "2026-11-27")
        book.setFonts(sheet: 0, [CellAddress(row: 0, col: 0), CellAddress(row: 1, col: 0)]) {
            var f = $0; f.bold = true; f.italic = true; f.name = "Georgia"; f.size = 14; return f
        }
        let reopened = try Workbook.open(xlsx: try book.xlsxData())
        let f = try XCTUnwrap(reopened.font(sheet: 0, CellAddress(row: 0, col: 0)))
        XCTAssertTrue(f.bold && f.italic)
        XCTAssertEqual(f.name, "Georgia")
        XCTAssertEqual(f.size, 14)
        XCTAssertEqual(reopened.font(sheet: 0, CellAddress(row: 1, col: 0))?.bold, true)
        XCTAssertEqual(reopened.display(sheet: 0, CellAddress(row: 1, col: 0)).text, "2026-11-27")
        XCTAssertEqual(reopened.font(sheet: 0, CellAddress(row: 2, col: 0))?.bold, false)

        // Opening and saving again without edits keeps the fonts.
        let again = try Workbook.open(xlsx: try reopened.xlsxData())
        XCTAssertEqual(again.font(sheet: 0, CellAddress(row: 0, col: 0))?.name, "Georgia")
    }

    func testExistingFontsReadFromFixture() throws {
        let book = try Workbook.open(xlsx: XLSXTests.fixture())
        XCTAssertNotNil(book.font(sheet: 0, CellAddress(row: 0, col: 0)))
        book.setFonts(sheet: 0, [CellAddress(row: 0, col: 0)]) { var f = $0; f.underline = true; return f }
        let reopened = try Workbook.open(xlsx: try book.xlsxData())
        XCTAssertEqual(reopened.font(sheet: 0, CellAddress(row: 0, col: 0))?.underline, true)
        XCTAssertEqual(reopened.input(sheet: 0, CellAddress(row: 0, col: 0)), book.input(sheet: 0, CellAddress(row: 0, col: 0)))
    }
}
