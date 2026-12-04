import XCTest
@testable import SheetCore

final class ArrayFormulaTests: XCTestCase {
    func a(_ s: String) -> CellAddress { CellAddress(s)! }

    /// Rows 1-3: A = 2,4,6, B = 3,5,7, C = x,yy,zzz. Array formulas below with the results Excel saved.
    func book(_ arrays: String) throws -> Workbook {
        try Workbook.open(xlsx: XLSXTests.fixture(sheet2: """
        <row r="1"><c r="A1"><v>2</v></c><c r="B1"><v>3</v></c><c r="C1" t="inlineStr"><is><t>x</t></is></c></row>\
        <row r="2"><c r="A2"><v>4</v></c><c r="B2"><v>5</v></c><c r="C2" t="inlineStr"><is><t>yy</t></is></c></row>\
        <row r="3"><c r="A3"><v>6</v></c><c r="B3"><v>7</v></c><c r="C3" t="inlineStr"><is><t>zzz</t></is></c></row>\
        \(arrays)
        """))
    }

    func cell(_ ref: String, _ formula: String, _ cached: String, range: String? = nil) -> String {
        "<c r=\"\(ref)\"><f t=\"array\" ref=\"\(range ?? ref)\">\(formula)</f><v>\(cached)</v></c>"
    }

    func testArrayFormulasAreWorkedOutAndFollowEdits() throws {
        let w = try book("<row r=\"5\">"
            + cell("A5", "SUM(A1:A3*B1:B3)", "68")
            + cell("B5", "SUM(IF(A1:A3&gt;2,B1:B3))", "12")
            + cell("C5", "SUM(LEN(C1:C3))", "6")
            + cell("D5", "INDEX(B1:B3,MATCH(1,(A1:A3=4)*(B1:B3=5),0))", "5")
            + cell("E5", "MAX(IF(A1:A3&lt;5,B1:B3))", "5")
            + "</row>")
        XCTAssertEqual(w.value(sheet: 1, a("A5")), .number(68))
        XCTAssertEqual(w.value(sheet: 1, a("B5")), .number(12))
        XCTAssertEqual(w.value(sheet: 1, a("C5")), .number(6))
        XCTAssertEqual(w.value(sheet: 1, a("D5")), .number(5))
        XCTAssertEqual(w.value(sheet: 1, a("E5")), .number(5))
        for r in ["A5", "B5", "C5", "D5", "E5"] { XCTAssertTrue(w.sheets[1].xlsx!.cells[a(r)]!.arrayLive, r) }

        w.setInput(sheet: 1, a("A1"), "10")
        XCTAssertEqual(w.value(sheet: 1, a("A5")), .number(10 * 3 + 20 + 42))
        XCTAssertEqual(w.value(sheet: 1, a("B5")), .number(15))
        XCTAssertEqual(w.value(sheet: 1, a("E5")), .number(5))
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<f t=\"array\" ref=\"A5\">SUM(A1:A3*B1:B3)</f><v>92</v>"), xml)
    }

    func testAFormulaThatDisagreesWithTheFileKeepsTheFileResult() throws {
        // The cached 99 isn't what the engine gets (68): the file's value is shown and saved untouched.
        let w = try book("<row r=\"5\">" + cell("A5", "SUM(A1:A3*B1:B3)", "99")
            + cell("B5", "SOMEFUTURE(A1:A3)", "7") + "</row>")
        XCTAssertEqual(w.value(sheet: 1, a("A5")), .number(99))
        XCTAssertEqual(w.value(sheet: 1, a("B5")), .number(7))
        w.setInput(sheet: 1, a("B1"), "100")
        XCTAssertEqual(w.value(sheet: 1, a("A5")), .number(99))
        XCTAssertTrue(try sheet2(w).contains("SUM(A1:A3*B1:B3)</f><v>99</v>"))
    }

    func testMultiCellArraysFillTheirRange() throws {
        let w = try book("<row r=\"5\">" + cell("D5", "A1:A3*B1:B3", "6", range: "D5:D7") + "</row>"
            + "<row r=\"6\"><c r=\"D6\"><v>20</v></c></row><row r=\"7\"><c r=\"D7\"><v>42</v></c></row>")
        XCTAssertEqual(w.value(sheet: 1, a("D6")), .number(20))
        w.setInput(sheet: 1, a("A2"), "10")
        XCTAssertEqual(w.value(sheet: 1, a("D5")), .number(6))
        XCTAssertEqual(w.value(sheet: 1, a("D6")), .number(50))
        XCTAssertEqual(w.value(sheet: 1, a("D7")), .number(42))
        let xml = try sheet2(w)
        XCTAssertTrue(xml.contains("<c r=\"D6\"><v>50</v></c>"), xml)
        XCTAssertTrue(xml.contains("<f t=\"array\" ref=\"D5:D7\">A1:A3*B1:B3</f><v>6</v>"), xml)
    }

    func testOrdinaryFormulasStillTakeTheFirstCell() {
        let w = Workbook(sheets: [Sheet(name: "S", rows: [["2", "3"], ["4", "5"], ["=SUM(A1:A2*B1:B2)"]])], format: .xlsx)
        XCTAssertEqual(w.value(sheet: 0, a("A3")), .number(6))
    }

    func sheet2(_ book: Workbook) throws -> String {
        String(decoding: try Zip.read(book.xlsxData()).first { $0.name == "xl/worksheets/sheet2.xml" }!.data, as: UTF8.self)
    }
}
