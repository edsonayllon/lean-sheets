import XCTest
@testable import SheetCore

final class XLSXTests: XCTestCase {
    /// A small workbook written by hand: shared strings, a date style, a shared formula, a merged cell, a
    /// calculation chain and a part Lean Sheets doesn't know about. No real-world files are used.
    static func fixture(sheet2 override: String? = nil) -> Data {
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let pkg = "http://schemas.openxmlformats.org/package/2006/relationships"
        let types = """
        <?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
        <Default Extension="xml" ContentType="application/xml"/>\
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>\
        <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>\
        <Override PartName="/xl/worksheets/sheet2.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>\
        <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>\
        <Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>\
        <Override PartName="/xl/calcChain.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.calcChain+xml"/>\
        </Types>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="\(pkg)">\
        <Relationship Id="rId1" Type="\(rel)/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """
        let workbook = """
        <?xml version="1.0" encoding="UTF-8"?><workbook xmlns="\(main)" xmlns:r="\(rel)"><sheets>\
        <sheet name="Budget" sheetId="1" r:id="rId1"/><sheet name="Notes" sheetId="2" r:id="rId2"/></sheets>\
        <definedNames><definedName name="Total">Budget!$B$4</definedName></definedNames></workbook>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="\(pkg)">\
        <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/>\
        <Relationship Id="rId2" Type="\(rel)/worksheet" Target="/xl/worksheets/sheet2.xml"/>\
        <Relationship Id="rId3" Type="\(rel)/styles" Target="styles.xml"/>\
        <Relationship Id="rId4" Type="\(rel)/sharedStrings" Target="sharedStrings.xml"/>\
        <Relationship Id="rId5" Type="\(rel)/calcChain" Target="calcChain.xml"/></Relationships>
        """
        let styles = """
        <?xml version="1.0" encoding="UTF-8"?><styleSheet xmlns="\(main)"><numFmts count="1">\
        <numFmt numFmtId="164" formatCode="&quot;$&quot;#,##0.00"/></numFmts>\
        <fonts count="2"><font><sz val="11"/></font><font><b/><sz val="11"/></font></fonts>\
        <fills count="1"><fill><patternFill patternType="none"/></fill></fills>\
        <borders count="1"><border/></borders><cellStyleXfs count="1"><xf numFmtId="0"/></cellStyleXfs>\
        <cellXfs count="4"><xf numFmtId="0" fontId="0"/><xf numFmtId="0" fontId="1" applyFont="1"/>\
        <xf numFmtId="164" fontId="0" applyNumberFormat="1"/><xf numFmtId="14" fontId="0" applyNumberFormat="1"/></cellXfs>\
        </styleSheet>
        """
        let strings = """
        <?xml version="1.0" encoding="UTF-8"?><sst xmlns="\(main)" count="5" uniqueCount="5">\
        <si><t>Item</t></si><si><t>Cost</t></si><si><r><rPr><b/></rPr><t>Rent</t></r><r><t> (home)</t></r></si>\
        <si><t>Food</t></si><si><t>007</t></si></sst>
        """
        let sheet1 = """
        <?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="\(main)" xmlns:r="\(rel)"><dimension ref="A1:C5"/>\
        <sheetViews><sheetView workbookViewId="0"><selection activeCell="B4" sqref="B4"/></sheetView></sheetViews>\
        <cols><col min="1" max="1" width="20" customWidth="1"/></cols><sheetData>\
        <row r="1" spans="1:3" ht="20" customHeight="1"><c r="A1" s="1" t="s"><v>0</v></c><c r="B1" s="1" t="s"><v>1</v></c><c r="C1" t="s"><v>4</v></c></row>\
        <row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2" s="2"><v>1200</v></c><c r="C2"><f t="shared" ref="C2:C3" si="0">B2*2</f><v>2400</v></c></row>\
        <row r="3"><c r="A3" t="s"><v>3</v></c><c r="B3" s="2"><v>300.5</v></c><c r="C3"><f t="shared" si="0"/><v>601</v></c></row>\
        <row r="4"><c r="B4" s="2"><f>SUM(B2:B3)</f><v>1500.5</v></c><c r="C4" s="3"><v>45000</v></c></row>\
        <row r="5"><c r="A5" t="inlineStr"><is><t>inline</t></is></c><c r="B5" t="b"><v>1</v></c><c r="C5"><f>_xlfn.SOMEFUTURE(1)</f><v>42</v></c></row>\
        </sheetData><mergeCells count="1"><mergeCell ref="A5:A6"/></mergeCells>\
        <pageMargins left="0.7" right="0.7" top="0.75" bottom="0.75" header="0.3" footer="0.3"/></worksheet>
        """
        let defaultSheet2 = """
        <?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="\(main)"><sheetData><row r="1"><c r="A1"><f>Budget!B4*2</f><v>3001</v></c></row></sheetData></worksheet>
        """
        let sheet2 = override.map { "<?xml version=\"1.0\" encoding=\"UTF-8\"?><worksheet xmlns=\"\(main)\"><sheetData>\($0)</sheetData></worksheet>" } ?? defaultSheet2
        let chain = "<?xml version=\"1.0\"?><calcChain xmlns=\"\(main)\"><c r=\"C2\" i=\"1\"/></calcChain>"
        return Zip.write([
            ZipEntry(name: "[Content_Types].xml", data: Data(types.utf8)),
            ZipEntry(name: "_rels/.rels", data: Data(rootRels.utf8)),
            ZipEntry(name: "xl/workbook.xml", data: Data(workbook.utf8)),
            ZipEntry(name: "xl/_rels/workbook.xml.rels", data: Data(rels.utf8)),
            ZipEntry(name: "xl/styles.xml", data: Data(styles.utf8)),
            ZipEntry(name: "xl/sharedStrings.xml", data: Data(strings.utf8)),
            ZipEntry(name: "xl/worksheets/sheet1.xml", data: Data(sheet1.utf8)),
            ZipEntry(name: "xl/worksheets/sheet2.xml", data: Data(sheet2.utf8)),
            ZipEntry(name: "xl/calcChain.xml", data: Data(chain.utf8)),
            ZipEntry(name: "xl/media/unknown.bin", data: Data([1, 2, 3, 4])),
        ])
    }

    func a(_ s: String) -> CellAddress { CellAddress(s)! }

    func testZipRoundTrip() throws {
        let entries = [ZipEntry(name: "a.txt", data: Data(String(repeating: "hello ", count: 500).utf8)),
                       ZipEntry(name: "dir/b.bin", data: Data([0, 1, 2]))]
        XCTAssertEqual(try Zip.read(Zip.write(entries)), entries)
    }

    func testReadsValuesFormatsAndFormulas() throws {
        let book = try Workbook.open(xlsx: Self.fixture())
        XCTAssertEqual(book.sheets.map(\.name), ["Budget", "Notes"])
        XCTAssertEqual(book.display(sheet: 0, a("A2")).text, "Rent (home)")
        XCTAssertEqual(book.display(sheet: 0, a("B2")).text, "$1,200.00")
        XCTAssertEqual(book.input(sheet: 0, a("B2")), "1200")
        XCTAssertEqual(book.input(sheet: 0, a("C1")), "'007")
        XCTAssertEqual(book.display(sheet: 0, a("C1")).text, "007")
        XCTAssertEqual(book.input(sheet: 0, a("C3")), "=B3*2")  // shared formula expanded
        XCTAssertEqual(book.value(sheet: 0, a("C3")), .number(601))
        XCTAssertEqual(book.display(sheet: 0, a("B4")).text, "$1,500.50")
        XCTAssertEqual(book.input(sheet: 0, a("C4")), "2023-03-15")
        XCTAssertEqual(book.display(sheet: 0, a("C4")).text, "2023-03-15")
        XCTAssertEqual(book.display(sheet: 0, a("A5")).text, "inline")
        XCTAssertEqual(book.display(sheet: 0, a("B5")).text, "TRUE")
        XCTAssertEqual(book.value(sheet: 0, a("C5")), .number(42))  // unknown function: cached result
        XCTAssertEqual(book.value(sheet: 1, a("A1")), .number(3001.0))
        XCTAssertEqual(book.sheets[0].columnWidths[0], 145)
    }

    func testSaveWithoutEditsKeepsEveryPart() throws {
        let original = try Zip.read(Self.fixture())
        let book = try Workbook.open(xlsx: Self.fixture())
        let saved = try Zip.read(book.xlsxData())
        func part(_ entries: [ZipEntry], _ name: String) -> Data? { entries.first { $0.name == name }?.data }
        for name in ["xl/styles.xml", "xl/sharedStrings.xml", "xl/media/unknown.bin", "_rels/.rels"] {
            XCTAssertEqual(part(saved, name), part(original, name), name)
        }
        XCTAssertNil(part(saved, "xl/calcChain.xml"))
        let types = String(decoding: part(saved, "[Content_Types].xml")!, as: UTF8.self)
        XCTAssertFalse(types.contains("calcChain"))
        let sheet = String(decoding: part(saved, "xl/worksheets/sheet1.xml")!, as: UTF8.self)
        XCTAssertTrue(sheet.contains("<c r=\"A2\" t=\"s\"><v>2</v></c>"), sheet)  // untouched cells verbatim
        XCTAssertTrue(sheet.contains("<f>B3*2</f>"), sheet)  // shared formula written in full
        XCTAssertTrue(sheet.contains("<mergeCell ref=\"A5:A6\"/>"))
        XCTAssertTrue(sheet.contains("ht=\"20\""))
        let workbook = String(decoding: part(saved, "xl/workbook.xml")!, as: UTF8.self)
        XCTAssertTrue(workbook.contains("</definedNames><calcPr fullCalcOnLoad=\"1\"/>"), workbook)
    }

    func testEditsSurviveSaveAndReopen() throws {
        let book = try Workbook.open(xlsx: Self.fixture())
        book.setInput(sheet: 0, a("B3"), "500")
        book.setInput(sheet: 0, a("A3"), "Groceries & more")
        book.setInput(sheet: 0, a("D1"), "2026-11-27")
        book.setInput(sheet: 0, a("D2"), "15%")
        book.setInput(sheet: 0, a("D3"), "=CONCAT(A3,\"!\")")
        XCTAssertEqual(book.display(sheet: 0, a("B4")).text, "$1,700.00")

        let reopened = try Workbook.open(xlsx: book.xlsxData())
        XCTAssertEqual(reopened.display(sheet: 0, a("B3")).text, "$500.00")  // keeps its currency style
        XCTAssertEqual(reopened.value(sheet: 0, a("B4")), .number(1700))
        XCTAssertEqual(reopened.input(sheet: 0, a("A3")), "Groceries & more")
        XCTAssertEqual(reopened.display(sheet: 0, a("D1")).text, "2026-11-27")
        XCTAssertEqual(reopened.value(sheet: 0, a("D1")), .number(46353))
        XCTAssertEqual(reopened.display(sheet: 0, a("D2")).text, "15%")
        XCTAssertEqual(reopened.input(sheet: 0, a("D3")), "=CONCAT(A3,\"!\")")
        XCTAssertEqual(reopened.value(sheet: 0, a("D3")), .text("Groceries & more!"))
        XCTAssertEqual(reopened.value(sheet: 1, a("A1")), .number(3400))
        let sheet = String(decoding: try Zip.read(book.xlsxData()).first { $0.name == "xl/worksheets/sheet1.xml" }!.data, as: UTF8.self)
        XCTAssertTrue(sheet.contains("<f>SUM(B2:B3)</f><v>1700</v>"), sheet)  // cached result refreshed
        XCTAssertTrue(sheet.contains("_xlfn.CONCAT"))
        XCTAssertTrue(sheet.contains("<dimension ref=\"A1:D5\"/>"), sheet)
    }

    func testInsertRowMovesMergesAndSelections() throws {
        let book = try Workbook.open(xlsx: Self.fixture())
        book.insertRows(sheet: 0, at: 0, count: 1)
        XCTAssertEqual(book.input(sheet: 0, a("B5")), "=SUM(B3:B4)")
        XCTAssertEqual(book.input(sheet: 1, a("A1")), "=Budget!B5*2")
        let reopened = try Workbook.open(xlsx: book.xlsxData())
        XCTAssertEqual(reopened.value(sheet: 0, a("B5")), .number(1500.5))
        let sheet = String(decoding: try Zip.read(book.xlsxData()).first { $0.name == "xl/worksheets/sheet1.xml" }!.data, as: UTF8.self)
        XCTAssertTrue(sheet.contains("<mergeCell ref=\"A6:A7\"/>"), sheet)
        XCTAssertTrue(sheet.contains("activeCell=\"B5\""), sheet)
        XCTAssertTrue(sheet.contains("<row r=\"2\" ht=\"20\""), sheet)
    }

    func testDeletingAMergedRowDropsTheMerge() throws {
        let book = try Workbook.open(xlsx: Self.fixture())
        book.deleteRows(sheet: 0, at: 4, count: 2)
        let sheet = String(decoding: try Zip.read(book.xlsxData()).first { $0.name == "xl/worksheets/sheet1.xml" }!.data, as: UTF8.self)
        XCTAssertFalse(sheet.contains("mergeCell"), sheet)
    }

    func testCSVSavedAsXLSX() throws {
        let book = Workbook.open(csv: Data("name,zip,joined,paid\nAnn,02134,2026-01-05,TRUE\nBo,90210,2025-12-31,12.5\n".utf8), name: "People")
        book.setColumnWidth(sheet: 0, column: 0, width: 150)
        let reopened = try Workbook.open(xlsx: book.xlsxData())
        XCTAssertEqual(reopened.sheets[0].name, "People")
        XCTAssertEqual(reopened.display(sheet: 0, a("B2")).text, "02134")
        XCTAssertEqual(reopened.value(sheet: 0, a("B3")), .number(90210))
        XCTAssertEqual(reopened.display(sheet: 0, a("C2")).text, "2026-01-05")
        XCTAssertEqual(reopened.value(sheet: 0, a("D2")), .bool(true))
        XCTAssertEqual(reopened.value(sheet: 0, a("D3")), .number(12.5))
        XCTAssertEqual(reopened.sheets[0].columnWidths[0], 150)
    }

    func testNumberFormats() {
        XCTAssertEqual(NumberFormat.format(1234.5, code: "#,##0.00"), "1,234.50")
        XCTAssertEqual(NumberFormat.format(-1234.5, code: "#,##0.00;(#,##0.00)"), "(1,234.50)")
        XCTAssertEqual(NumberFormat.format(0.256, code: "0%"), "26%")
        XCTAssertEqual(NumberFormat.format(45000, code: "m/d/yyyy"), "3/15/2023")
        XCTAssertEqual(NumberFormat.format(45000.75, code: "yyyy-mm-dd h:mm AM/PM"), "2023-03-15 6:00 PM")
        XCTAssertEqual(NumberFormat.format(45000, code: "dddd, mmmm d"), "Wednesday, March 15")
        XCTAssertEqual(NumberFormat.format(1234567, code: "[$€-407]#,##0"), "€1,234,567")
        XCTAssertEqual(NumberFormat.format(12345678, code: "0.0,,\" M\""), "12.3 M")
        XCTAssertEqual(NumberFormat.format(0.5, code: "h:mm"), "12:00")
        XCTAssertEqual(NumberFormat.general(0.1 + 0.2), "0.3")
        XCTAssertEqual(NumberFormat.general(1e20), "1E+20")
        XCTAssertEqual(NumberFormat.serial(year: 1900, month: 1, day: 1), 1)
        XCTAssertEqual(NumberFormat.serial(year: 1900, month: 3, day: 1), 61)
    }

    func testArrayFormulaKeepsItsResultAndAttributes() throws {
        let rows = """
        <row r="1"><c r="A1"><v>2</v></c><c r="B1"><v>3</v></c></row>\
        <row r="2"><c r="A2"><v>4</v></c><c r="B2"><v>5</v></c></row>\
        <row r="3"><c r="C3"><f t="array" ref="C3">SUM(A1:A2*B1:B2)</f><v>26</v></c></row>
        """
        let book = try Workbook.open(xlsx: Self.fixture(sheet2: rows))
        XCTAssertEqual(book.value(sheet: 1, a("C3")), .number(26))
        let sheet = String(decoding: try Zip.read(book.xlsxData()).first { $0.name == "xl/worksheets/sheet2.xml" }!.data, as: UTF8.self)
        XCTAssertTrue(sheet.contains("<f t=\"array\" ref=\"C3\">SUM(A1:A2*B1:B2)</f><v>26</v>"), sheet)
    }

    func arrayBook() throws -> Workbook {
        try Workbook.open(xlsx: Self.fixture(sheet2: """
        <row r="1"><c r="A1"><v>2</v></c><c r="B1"><v>3</v></c></row>\
        <row r="2"><c r="A2"><v>4</v></c><c r="B2"><v>5</v></c></row>\
        <row r="3"><c r="C3"><f t="array" ref="C3">SUM(A1:A2*B1:B2)</f><v>26</v></c>\
        <c r="D3"><f t="array" ref="D3:D4">A1:A2*B1:B2</f><v>6</v></c></row><row r="4"><c r="D4"><v>20</v></c></row>
        """))
    }

    func sheet2(_ book: Workbook) throws -> String {
        String(decoding: try Zip.read(book.xlsxData()).first { $0.name == "xl/worksheets/sheet2.xml" }!.data, as: UTF8.self)
    }

    func testArrayFormulasStayArraysWhenTheyMove() throws {
        let book = try arrayBook()
        XCTAssertTrue(try sheet2(book).contains("<f t=\"array\" ref=\"D3:D4\">A1:A2*B1:B2</f><v>6</v>"))

        book.insertRows(sheet: 1, at: 2, count: 1)  // the formulas move down a row; their references don't
        XCTAssertEqual(book.value(sheet: 1, a("C4")), .number(26))
        var xml = try sheet2(book)
        XCTAssertTrue(xml.contains("<c r=\"C4\"><f t=\"array\" ref=\"C4\">SUM(A1:A2*B1:B2)</f><v>26</v>"), xml)
        XCTAssertTrue(xml.contains("<f t=\"array\" ref=\"D4:D5\">"), xml)

        book.insertRows(sheet: 1, at: 0, count: 1)  // now the references move too
        XCTAssertEqual(book.input(sheet: 1, a("C5")), "=SUM(A2:A3*B2:B3)")
        XCTAssertEqual(book.value(sheet: 1, a("C5")), .number(26))

        let sorted = try arrayBook()
        sorted.sortRows(sheet: 1, rows: 0..<3, by: 0, ascending: false)  // row 3 (blank key) stays last
        XCTAssertEqual(sorted.value(sheet: 1, a("C3")), .number(26))
        xml = try sheet2(sorted)
        XCTAssertTrue(xml.contains("<f t=\"array\" ref=\"C3\">"), xml)
    }

    func testArrayFormulaKeepsBeingAnArrayAfterAFontChange() throws {
        let book = try arrayBook()
        book.setFonts(sheet: 1, [a("C3")]) { f in var f = f; f.bold = true; return f }
        let xml = try sheet2(book)
        XCTAssertTrue(xml.contains("<f t=\"array\" ref=\"C3\">SUM(A1:A2*B1:B2)</f><v>26</v>"), xml)
    }
}
