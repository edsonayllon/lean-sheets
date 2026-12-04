import XCTest
@testable import SheetCore

/// The formats that are read by converting them: .ods and .xls. Each file here is put together by the test.
final class ConvertedFormatsTests: XCTestCase {
    func a(_ s: String) -> CellAddress { CellAddress(s)! }

    // MARK: .ods

    func ods(_ tables: String) -> Data {
        let content = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" \
        xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" \
        xmlns:of="urn:oasis:names:tc:opendocument:xmlns:of:1.2"><office:body><office:spreadsheet>\(tables)\
        </office:spreadsheet></office:body></office:document-content>
        """
        return Zip.write([
            ZipEntry(name: "mimetype", data: Data("application/vnd.oasis.opendocument.spreadsheet".utf8)),
            ZipEntry(name: "content.xml", data: Data(content.utf8)),
        ])
    }

    func testAnODSComesAcrossWithItsValuesAndFormulas() throws {
        let book = try ODS.read(ods("""
        <table:table table:name="Orders">\
        <table:table-row>\
        <table:table-cell office:value-type="string"><text:p>Item</text:p></table:table-cell>\
        <table:table-cell office:value-type="string"><text:p>Qty</text:p></table:table-cell>\
        <table:table-cell office:value-type="string"><text:p>Code</text:p></table:table-cell></table:table-row>\
        <table:table-row>\
        <table:table-cell office:value-type="string"><text:p>Tea &amp; <text:s text:c="2"/>milk</text:p><text:p>second line</text:p></table:table-cell>\
        <table:table-cell office:value-type="float" office:value="6"><text:p>6</text:p></table:table-cell>\
        <table:table-cell office:value-type="string"><text:p>007</text:p></table:table-cell></table:table-row>\
        <table:table-row>\
        <table:table-cell table:number-columns-repeated="1"/>\
        <table:table-cell office:value-type="float" office:value="2.5"><text:p>2,5</text:p></table:table-cell>\
        <table:table-cell office:value-type="percentage" office:value="0.15"><text:p>15%</text:p></table:table-cell></table:table-row>\
        <table:table-row>\
        <table:table-cell office:value-type="date" office:date-value="2026-11-27"><text:p>27.11.26</text:p></table:table-cell>\
        <table:table-cell table:formula="of:=SUM([.B2:.B3];[$Summary.A1])" office:value-type="float" office:value="9.5"><text:p>9,5</text:p></table:table-cell>\
        <table:table-cell office:value-type="boolean" office:boolean-value="true"><text:p>TRUE</text:p></table:table-cell></table:table-row>\
        <table:table-row table:number-rows-repeated="1048570"><table:table-cell table:number-columns-repeated="1024"/></table:table-row>\
        </table:table>\
        <table:table table:name="Summary"><table:table-row>\
        <table:table-cell office:value-type="float" office:value="1"><text:p>1</text:p></table:table-cell>\
        <table:table-cell table:formula="of:=IF([.A1]&gt;0;&quot;a;b&quot;;[$'My Sheet'.C3])" office:value-type="string"><text:p>a;b</text:p></table:table-cell>\
        </table:table-row></table:table>
        """))
        XCTAssertEqual(book.sheets.map(\.name), ["Orders", "Summary"])
        XCTAssertEqual(book.input(sheet: 0, a("A2")), "Tea &   milk\nsecond line")
        XCTAssertEqual(book.value(sheet: 0, a("B2")), .number(6))
        // Text that looks like a number stays text.
        XCTAssertEqual(book.value(sheet: 0, a("C2")), .text("007"))
        XCTAssertEqual(book.value(sheet: 0, a("B3")), .number(2.5))
        XCTAssertEqual(book.display(sheet: 0, a("C3")).text, "15%")
        XCTAssertEqual(book.display(sheet: 0, a("A4")).text, "2026-11-27")
        XCTAssertEqual(book.input(sheet: 0, a("B4")), "=SUM(B2:B3,Summary!A1)")
        XCTAssertEqual(book.value(sheet: 0, a("B4")), .number(9.5))
        XCTAssertEqual(book.value(sheet: 0, a("C4")), .bool(true))
        // A million repeated empty rows are not a million rows of data.
        XCTAssertEqual(book.usedSize(sheet: 0).rows, 4)
        // Separators inside a string are left alone, and a quoted sheet name stays quoted.
        XCTAssertEqual(book.input(sheet: 1, a("B1")), "=IF(A1>0,\"a;b\",'My Sheet'!C3)")
        // And it's an Excel workbook from here on.
        XCTAssertEqual(try Workbook.open(xlsx: book.xlsxData()).value(sheet: 0, a("B4")), .number(9.5))
    }

    func testAFileThatIsNotAnODSIsRefused() {
        XCTAssertThrowsError(try ODS.read(Data("not a zip".utf8)))
        XCTAssertThrowsError(try ODS.read(Zip.write([ZipEntry(name: "other.xml", data: Data())])))
        XCTAssertThrowsError(try ODS.read(ods("")))
    }

    func testOpenFormulaReferences() {
        XCTAssertEqual(ODS.excelFormula("of:=[.A1]+[.$B$2]"), "=A1+$B$2")
        XCTAssertEqual(ODS.excelFormula("of:=SUM([Sheet2.A1:.B2])"), "=SUM(Sheet2!A1:B2)")
        XCTAssertEqual(ODS.excelFormula("of:=[$'It''s here'.A1]"), "='It''s here'!A1")
        XCTAssertNil(ODS.excelFormula("just text"))
    }

    // MARK: .xls

    func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
    func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16 & 0xFFFF) }
    func le64(_ d: Double) -> [UInt8] { (0..<8).map { UInt8(d.bitPattern >> (UInt64($0) * 8) & 0xFF) } }
    /// Byte runs joined end to end. Long chains of + take the compiler too long to work out.
    func bytes(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }
    func zeros(_ count: Int) -> [UInt8] { [UInt8](repeating: 0, count: count) }
    func record(_ id: Int, _ data: [UInt8]) -> [UInt8] { bytes(le16(id), le16(data.count), data) }
    func narrow(_ s: String) -> [UInt8] { bytes(le16(s.utf8.count), [0], Array(s.utf8)) }
    func cell(_ row: Int, _ col: Int, _ xf: Int = 0) -> [UInt8] { bytes(le16(row), le16(col), le16(xf)) }

    /// A compound file holding `stream` as its Workbook: one table sector, one directory sector, then the stream.
    func compoundFile(_ stream: [UInt8]) -> Data {
        var padded = stream
        padded += zeros(max(0, 4096 - padded.count))
        padded += zeros((512 - padded.count % 512) % 512)
        let sectors = padded.count / 512
        let end: [UInt8] = [0xFE, 0xFF, 0xFF, 0xFF]
        var header: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
        header += bytes(zeros(16), le16(0x3E), le16(3), le16(0xFFFE), le16(9), le16(6), zeros(6))
        header += bytes(le32(0), le32(1), le32(1), le32(0), le32(4096), end, le32(0))
        header += bytes(end, le32(0), le32(0), [UInt8](repeating: 0xFF, count: 108 * 4))
        var fat: [UInt8] = [0xFD, 0xFF, 0xFF, 0xFF]
        fat += end
        for i in 0..<sectors { fat += i == sectors - 1 ? end : le32(2 + i + 1) }
        fat += [UInt8](repeating: 0xFF, count: 512 - fat.count)
        func entry(_ name: String, type: UInt8, start: [UInt8], size: Int) -> [UInt8] {
            var e: [UInt8] = []
            for unit in name.utf16 { e += le16(Int(unit)) }
            e += zeros(64 - e.count)
            e += bytes(le16((name.utf16.count + 1) * 2), [type, 1], [UInt8](repeating: 0xFF, count: 12), zeros(36))
            e += bytes(start, le32(size), le32(0))
            return e
        }
        var directory = entry("Root Entry", type: 5, start: end, size: 0)
        // Its size is the padded one: under 4,096 bytes a stream is kept another way, in 64-byte pieces.
        directory += entry("Workbook", type: 2, start: le32(2), size: padded.count)
        directory += zeros(512 - directory.count)
        return Data(bytes(header, fat, directory, padded))
    }

    func testAnXLSComesAcrossWithWhatItsCellsShow() throws {
        let long = String(repeating: "x", count: 20)
        // The shared strings, with the last one split between the table and a CONTINUE record.
        var table = bytes(le32(3), le32(3), narrow("Name"), narrow("007"))
        table += bytes(le16(long.count), [0], Array(long.utf8.prefix(8)))
        let rest = bytes([0], Array(long.utf8.dropFirst(8)))

        var globals = record(0x0809, bytes(le16(0x0600), le16(0x0005), zeros(12)))
        globals += record(0x0022, le16(0))
        globals += record(0x041E, bytes(le16(164), narrow("yyyy-mm-dd")))
        for format in [0, 164, 9] { globals += record(0x00E0, bytes(le16(0), le16(format), zeros(16))) }
        let boundAt = globals.count
        globals += record(0x0085, bytes(le32(0), [0, 0, 4, 0], Array("Data".utf8)))
        globals += record(0x00FC, table)
        globals += record(0x003C, rest)
        globals += record(0x000A, [])

        var sheet = record(0x0809, bytes(le16(0x0600), le16(0x0010), zeros(12)))
        sheet += record(0x00FD, bytes(cell(0, 0), le32(0)))  // A1 "Name"
        sheet += record(0x00FD, bytes(cell(0, 1), le32(1)))  // B1 "007"
        sheet += record(0x00FD, bytes(cell(0, 2), le32(2)))  // C1 the long string
        sheet += record(0x0203, bytes(cell(1, 0), le64(2.5)))  // A2 2.5
        sheet += record(0x027E, bytes(cell(1, 1), le32(42 << 2 | 2)))  // B2 42, as a packed integer
        sheet += record(0x027E, bytes(cell(1, 2), le32(1234 << 2 | 3)))  // C2 12.34, an integer over 100
        sheet += record(0x00BD, bytes(le16(2), le16(0), le16(0), le32(7 << 2 | 2), le16(0), le32(8 << 2 | 2), le16(1)))  // A3 7, B3 8
        sheet += record(0x0006, bytes(cell(3, 0), le64(15), le16(0), le32(0), [0, 0]))  // A4 a formula that showed 15
        sheet += record(0x0006, bytes(cell(3, 1), [0, 0, 0, 0, 0, 0, 0xFF, 0xFF], le16(0), le32(0), [0, 0]))  // B4 a formula that showed text
        sheet += record(0x0207, narrow("done"))
        sheet += record(0x0205, bytes(cell(3, 2), [1, 0]))  // C4 TRUE
        sheet += record(0x0205, bytes(cell(3, 3), [0x07, 1]))  // D4 #DIV/0!
        sheet += record(0x0203, bytes(cell(4, 0, 1), le64(46353)))  // A5 a date
        sheet += record(0x0203, bytes(cell(4, 1, 2), le64(0.15)))  // B5 a percentage
        sheet += record(0x000A, [])

        var stream = globals
        stream += sheet
        stream.replaceSubrange((boundAt + 4)..<(boundAt + 8), with: le32(globals.count))
        let book = try XLS.read(compoundFile(stream))

        XCTAssertEqual(book.sheets.map(\.name), ["Data"])
        XCTAssertEqual(book.value(sheet: 0, a("A1")), .text("Name"))
        XCTAssertEqual(book.value(sheet: 0, a("B1")), .text("007"))
        XCTAssertEqual(book.value(sheet: 0, a("C1")), .text(long))
        XCTAssertEqual(book.value(sheet: 0, a("A2")), .number(2.5))
        XCTAssertEqual(book.value(sheet: 0, a("B2")), .number(42))
        XCTAssertEqual(book.value(sheet: 0, a("C2")), .number(12.34))
        XCTAssertEqual(book.value(sheet: 0, a("A3")), .number(7))
        XCTAssertEqual(book.value(sheet: 0, a("B3")), .number(8))
        XCTAssertEqual(book.value(sheet: 0, a("A4")), .number(15))
        XCTAssertEqual(book.value(sheet: 0, a("B4")), .text("done"))
        XCTAssertEqual(book.value(sheet: 0, a("C4")), .bool(true))
        XCTAssertEqual(book.value(sheet: 0, a("D4")), .error("#DIV/0!"))
        XCTAssertEqual(book.display(sheet: 0, a("A5")).text, "2026-11-27")
        XCTAssertEqual(book.display(sheet: 0, a("B5")).text, "15%")
    }

    func testAFileThatIsNotAnXLSIsRefused() {
        XCTAssertThrowsError(try XLS.read(Data("not a workbook".utf8)))
        XCTAssertThrowsError(try XLS.read(compoundFile(record(0x0809, bytes(le16(0x0500), le16(5))))))  // Excel 95
        var locked = record(0x0809, bytes(le16(0x0600), le16(5)))
        locked += record(0x002F, [0, 0])
        locked += record(0x000A, [])
        XCTAssertThrowsError(try XLS.read(compoundFile(locked))) { XCTAssertEqual("\($0)", "The workbook is protected with a password.") }
    }

    func testWhichNumberFormatsAreDates() {
        XCTAssertTrue(XLS.looksLikeDate("yyyy-mm-dd"))
        XCTAssertTrue(XLS.looksLikeDate("h:mm AM/PM"))
        XCTAssertFalse(XLS.looksLikeDate("#,##0.00"))
        XCTAssertFalse(XLS.looksLikeDate("0.00 \"days\""))
        XCTAssertFalse(XLS.looksLikeDate("[Red]0.00"))
    }
}
