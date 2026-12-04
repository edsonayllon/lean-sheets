import XCTest
@testable import SheetCore

final class CSVTests: XCTestCase {
    /// Opening and saving without edits must give back the same bytes.
    func assertRoundTrip(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let data = Data(text.utf8)
        let book = Workbook.open(csv: data, name: "t")
        XCTAssertEqual(String(decoding: book.csvData(sheet: 0), as: UTF8.self), text, file: file, line: line)
    }

    func testRoundTripsCommonShapes() {
        assertRoundTrip("a,b,c\n1,2,3\n")
        assertRoundTrip("a,b,c\r\n1,2,3\r\n")
        assertRoundTrip("a,b\n1,2")  // no trailing newline
        assertRoundTrip("name,note\n\"Smith, J\",\"said \"\"hi\"\"\"\n")
        assertRoundTrip("a,b\n\"line one\nline two\",x\n")
        assertRoundTrip("\"a\",\"b\"\n\"1\",\"2\"\n")  // everything quoted
        assertRoundTrip("\"name\",\"age\"\n\"Ann\",31\n")  // text quoted, numbers not
        assertRoundTrip("a;b;c\n1;2;3\n")
        assertRoundTrip("a\tb\n1\t2\n")
        assertRoundTrip("a,b,c\n1,2\n3\n")  // ragged
        assertRoundTrip("id,zip\n007,02134\n")  // leading zeros stay
        assertRoundTrip("a,,c\n,,\n")  // blank fields and a blank column
        assertRoundTrip("a\n\nb\n")  // blank line in the middle
        assertRoundTrip("")
        assertRoundTrip("date,desc\n1/2,\"COFFEE\"\n1/3,TEA\n")  // mixed quoting
    }

    func testBOMAndEncodings() {
        let bom = Data([0xEF, 0xBB, 0xBF]) + Data("a,b\n1,2\n".utf8)
        let book = Workbook.open(csv: bom, name: "t")
        XCTAssertEqual(book.input(sheet: 0, CellAddress(row: 0, col: 0)), "a")
        XCTAssertEqual(book.csvData(sheet: 0), bom)

        let latin = Data([0x63, 0x61, 0x66, 0xE9, 0x2C, 0x93, 0x31, 0x94, 0x0A])  // café,“1” in Windows-1252
        let book2 = Workbook.open(csv: latin, name: "t")
        XCTAssertEqual(book2.input(sheet: 0, CellAddress(row: 0, col: 0)), "café")
        XCTAssertEqual(book2.input(sheet: 0, CellAddress(row: 0, col: 1)), "“1”")
        book2.setInput(sheet: 0, CellAddress(row: 0, col: 1), "€2")
        XCTAssertEqual(book2.csvData(sheet: 0), Data([0x63, 0x61, 0x66, 0xE9, 0x2C, 0x80, 0x32, 0x0A]))
            }

    func testEditKeepsEverythingElse() {
        let book = Workbook.open(csv: Data("\"a\",\"b\"\r\n\"1\",\"2\"\r\n".utf8), name: "t")
        book.setInput(sheet: 0, CellAddress(row: 1, col: 1), "two")
        XCTAssertEqual(String(decoding: book.csvData(sheet: 0), as: UTF8.self), "\"a\",\"b\"\r\n\"1\",\"two\"\r\n")
    }

    func testClearedEditsDontLeaveBlankRowsOrColumns() {
        let book = Workbook.open(csv: Data("a,b\n1,2\n".utf8), name: "t")
        book.setInput(sheet: 0, CellAddress(row: 9, col: 6), "x")
        book.setInput(sheet: 0, CellAddress(row: 9, col: 6), "")
        XCTAssertEqual(String(decoding: book.csvData(sheet: 0), as: UTF8.self), "a,b\n1,2\n")
    }

    func testAddingAColumnPadsRectangularFiles() {
        let book = Workbook.open(csv: Data("a,b\n1,2\n".utf8), name: "t")
        book.setInput(sheet: 0, CellAddress(row: 0, col: 2), "c")
        XCTAssertEqual(String(decoding: book.csvData(sheet: 0), as: UTF8.self), "a,b,c\n1,2,\n")
    }

    func testDelimiterSniffing() {
        XCTAssertEqual(CSV.parse(Data("a;b;c\n1;2;3\n".utf8)).format.delimiter, 59)
        XCTAssertEqual(CSV.parse(Data("a\tb\n1\t2\n".utf8)).format.delimiter, 9)
        XCTAssertEqual(CSV.parse(Data("a,b\n\"x;y\",2\n".utf8)).format.delimiter, 44)
    }

    func testFormulasInCSVEvaluateAndSaveAsTyped() {
        let book = Workbook.open(csv: Data("1,2,=A1+B1\n".utf8), name: "t")
        XCTAssertEqual(book.display(sheet: 0, CellAddress(row: 0, col: 2)).text, "3")
        XCTAssertEqual(String(decoding: book.csvData(sheet: 0), as: UTF8.self), "1,2,=A1+B1\n")
    }
}
