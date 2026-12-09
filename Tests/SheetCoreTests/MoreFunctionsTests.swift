import XCTest
@testable import SheetCore

/// The second set of functions, held to the results Excel documents for them.
final class MoreFunctionsTests: XCTestCase {
    func eval(_ formula: String, _ rows: [[String]] = []) -> CellValue {
        var r = rows
        r.append([formula])
        let book = Workbook(sheets: [Sheet(name: "Sheet1", rows: r)], format: .csv(CSVFormat()))
        return book.value(sheet: 0, CellAddress(row: r.count - 1, col: 0))
    }

    func close(_ formula: String, _ expected: Double, _ rows: [[String]] = [], accuracy: Double = 1e-6, line: UInt = #line) {
        guard case .number(let got) = eval(formula, rows) else { return XCTFail("\(formula) gave \(eval(formula, rows))", line: line) }
        XCTAssertEqual(got, expected, accuracy: accuracy, formula, line: line)
    }

    func testMath() {
        let rows = [["3", "4", "2", "7"], ["8", "6", "6", "7"], ["1", "9", "5", "3"]]
        close("=SUMPRODUCT(A1:B3,C1:D3)", 156, rows)
        close("=SUMPRODUCT((A1:A3>2)*B1:B3)", 10, rows)  // the rows where A is over 2: 4 + 6
        XCTAssertEqual(eval("=SUMPRODUCT(A1:B3,C1:C3)", rows), .error("#VALUE!"))
        close("=SUMSQ(3,4)", 25)
        close("=QUOTIENT(-10,3)", -3)
        XCTAssertEqual(eval("=QUOTIENT(1,0)"), .error("#DIV/0!"))
        close("=GCD(24,36)", 12)
        close("=LCM(24,36)", 72)
        close("=FACT(5)", 120)
        close("=FACT(0)", 1)
        XCTAssertEqual(eval("=FACT(-1)"), .error("#NUM!"))
        close("=COMBIN(8,2)", 28)
        close("=EVEN(1.5)", 2)
        close("=EVEN(-1)", -2)
        close("=ODD(3)", 3)
        close("=ODD(2)", 3)
        XCTAssertEqual(eval("=ISEVEN(4)"), .bool(true))
        XCTAssertEqual(eval("=ISODD(4)"), .bool(false))
        close("=SIN(PI()/2)", 1)
        close("=COS(0)", 1)
        close("=ATAN2(1,1)", Double.pi / 4)
        close("=DEGREES(PI())", 180)
        close("=RADIANS(180)", Double.pi)
        guard case .number(let r) = eval("=RAND()") else { return XCTFail() }
        XCTAssertTrue((0..<1).contains(r))
        guard case .number(let d) = eval("=RANDBETWEEN(3,5)") else { return XCTFail() }
        XCTAssertTrue([3, 4, 5].contains(d))
    }

    func testStatistics() {
        let data = [["3", "5"], ["4", "6"], ["5", "4"], ["2", "7"], ["3", ""]]
        close("=LARGE(A1:B5,3)", 5, data)
        close("=SMALL(A1:B5,2)", 3, data)
        XCTAssertEqual(eval("=LARGE(A1:B5,10)", data), .error("#NUM!"))
        close("=PERCENTILE(A1:A4,0.3)", 1.9, [["1"], ["2"], ["3"], ["4"]])
        close("=QUARTILE(A1:A8,1)", 3.5, [["1"], ["2"], ["4"], ["7"], ["8"], ["9"], ["10"], ["12"]])
        let ranks = [["7"], ["3.5"], ["3.5"], ["1"], ["2"]]
        close("=RANK(3.5,A1:A5,1)", 3, ranks)
        close("=RANK(7,A1:A5)", 1, ranks)
        XCTAssertEqual(eval("=RANK(9,A1:A5)", ranks), .error("#N/A"))
        close("=MODE(A1:A6)", 4, [["5.6"], ["4"], ["4"], ["3"], ["2"], ["4"]])
        XCTAssertEqual(eval("=MODE(1,2,3)"), .error("#N/A"))
        close("=GEOMEAN(4,5,8,7,11,4,3)", 5.476987)
        let pairs = [["3", "9"], ["2", "7"], ["4", "12"], ["5", "15"], ["6", "17"]]
        close("=CORREL(A1:A5,B1:B5)", 0.997054486, pairs)
        let line = [["2", "6"], ["3", "5"], ["9", "11"], ["1", "7"], ["8", "5"], ["7", "4"], ["5", "4"]]
        close("=SLOPE(A1:A7,B1:B7)", 0.305556, line)
        close("=INTERCEPT(A1:A5,B1:B5)", 0.0483871, line)
    }

    func testLookingThingsUp() {
        let rows = [["10", "20"], ["30", "40"], ["50", "60"]]
        close("=ROW()", 4, rows)  // the formula sits in A4
        close("=COLUMN()", 1, rows)
        close("=ROW(B3)", 3, rows)
        close("=COLUMN(B3)", 2, rows)
        close("=ROWS(A1:B3)", 3, rows)
        close("=COLUMNS(A1:B3)", 2, rows)
        XCTAssertEqual(eval("=CHOOSE(2,\"a\",\"b\",\"c\")"), .text("b"))
        XCTAssertEqual(eval("=CHOOSE(4,\"a\",\"b\",\"c\")"), .error("#VALUE!"))
        close("=INDIRECT(\"B2\")", 40, rows)
        close("=SUM(INDIRECT(\"A1:A3\"))", 90, rows)
        XCTAssertEqual(eval("=INDIRECT(\"not a cell\")"), .error("#REF!"))
        close("=SUM(OFFSET(A1,1,0,2,1))", 80, rows)  // A2:A3
        close("=OFFSET(A1,2,1)", 60, rows)
        XCTAssertEqual(eval("=OFFSET(A1,-1,0)", rows), .error("#REF!"))
    }

    func testDates() {
        func serial(_ y: Int, _ m: Int, _ d: Int) -> Double { NumberFormat.serial(year: y, month: m, day: d) }
        close("=EDATE(DATE(2011,1,15),1)", serial(2011, 2, 15))
        close("=EDATE(DATE(2011,1,31),1)", serial(2011, 2, 28))  // held at the month's last day
        close("=EDATE(DATE(2011,1,15),-2)", serial(2010, 11, 15))
        close("=EOMONTH(DATE(2011,1,1),1)", serial(2011, 2, 28))
        close("=EOMONTH(DATE(2012,1,1),1)", serial(2012, 2, 29))
        close("=EOMONTH(DATE(2011,1,1),-3)", serial(2010, 10, 31))
        close("=DATEDIF(DATE(2001,6,1),DATE(2002,8,15),\"D\")", 440)
        close("=DATEDIF(DATE(2001,6,1),DATE(2002,8,15),\"Y\")", 1)
        close("=DATEDIF(DATE(2001,6,1),DATE(2002,8,15),\"M\")", 14)
        close("=DATEDIF(DATE(2001,6,1),DATE(2002,8,15),\"YM\")", 2)
        close("=DATEDIF(DATE(2001,6,1),DATE(2002,8,15),\"MD\")", 14)
        close("=DATEDIF(DATE(2001,6,1),DATE(2002,8,15),\"YD\")", 75)
        XCTAssertEqual(eval("=DATEDIF(DATE(2002,1,1),DATE(2001,1,1),\"D\")"), .error("#NUM!"))
        close("=WEEKNUM(DATE(2012,3,9))", 10)
        close("=WEEKNUM(DATE(2012,3,9),2)", 11)
        close("=WEEKNUM(DATE(2012,1,1))", 1)
        close("=NETWORKDAYS(DATE(2012,10,1),DATE(2013,3,1))", 110)
        close("=NETWORKDAYS(DATE(2012,10,1),DATE(2013,3,1),DATE(2012,11,22))", 109)
        close("=NETWORKDAYS(DATE(2013,3,1),DATE(2012,10,1))", -110)
        close("=WORKDAY(DATE(2008,10,1),151)", serial(2009, 4, 30))
        close("=WORKDAY(DATE(2008,10,1),151,A1:A3)", serial(2009, 5, 5), [["=DATE(2008,11,26)"], ["=DATE(2008,12,4)"], ["=DATE(2009,1,21)"]])
        close("=WORKDAY(DATE(2008,10,6),-1)", serial(2008, 10, 3))  // back over the weekend
        close("=TIME(12,0,0)", 0.5)
        close("=TIME(6,30,0)", 6.5 / 24)
        close("=DATEVALUE(\"2011-08-22\")", 40777)
    }

    func testMoneyOverTime() {
        close("=PMT(0.05/12,60,10000)", -188.7123364, accuracy: 1e-5)
        close("=PMT(0,10,1000)", -100)
        close("=FV(0.06/12,10,-200,-500,1)", 2581.4033741, accuracy: 1e-5)
        close("=PV(0.08/12,12*20,500,,0)", -59777.14585, accuracy: 1e-4)
        close("=NPER(0.12/12,-100,-1000,10000,1)", 59.6738657, accuracy: 1e-5)
        close("=NPV(0.1,-10000,3000,4200,6800)", 1188.4434123, accuracy: 1e-5)
        let flows = [["-70000"], ["12000"], ["15000"], ["18000"], ["21000"], ["26000"]]
        close("=IRR(A1:A6)", 0.0866309, flows)
        close("=IRR(A1:A5)", -0.0212448, flows)
        XCTAssertEqual(eval("=IRR(A2:A6)", flows), .error("#NUM!"))  // nothing paid out
        close("=RATE(4*12,-200,8000)", 0.0077014725)
    }

    func testText() {
        XCTAssertEqual(eval("=REPLACE(\"abcdefghijk\",6,5,\"*\")"), .text("abcde*k"))
        XCTAssertEqual(eval("=REPLACE(\"2009\",3,2,\"10\")"), .text("2010"))
        XCTAssertEqual(eval("=CHAR(65)"), .text("A"))
        close("=CODE(\"Alphabet\")", 65)
        XCTAssertEqual(eval("=CLEAN(CHAR(9)&\"text\"&CHAR(10))"), .text("text"))
        XCTAssertEqual(eval("=T(\"x\")"), .text("x"))
        XCTAssertEqual(eval("=T(5)"), .text(""))
        close("=N(TRUE)", 1)
        close("=N(\"x\")", 0)
        XCTAssertEqual(eval("=ISLOGICAL(TRUE)"), .bool(true))
        XCTAssertEqual(eval("=ISNONTEXT(5)"), .bool(true))
        XCTAssertEqual(eval("=ISNONTEXT(\"x\")"), .bool(false))
    }

    func testTheThirdSet() {
        let fruit = [["apple", "5"], ["grape", "9"], ["pear", "12"], ["plum", "20"]]
        close("=XMATCH(\"pear\",A1:A4)", 3, fruit)
        close("=XMATCH(\"p*\",A1:A4,2)", 3, fruit)
        close("=XMATCH(\"p*\",A1:A4,2,-1)", 4, fruit)
        close("=XMATCH(10,B1:B4,-1)", 2, fruit)  // the next smaller, 9
        close("=XMATCH(10,B1:B4,1)", 3, fruit)  // the next larger, 12
        XCTAssertEqual(eval("=XMATCH(\"kiwi\",A1:A4)", fruit), .error("#N/A"))
        XCTAssertEqual(eval("=LOOKUP(10,B1:B4,A1:A4)", fruit), .text("grape"))
        XCTAssertEqual(eval("=LOOKUP(\"pear\",A1:B4)", fruit), .number(12))
        XCTAssertEqual(eval("=LOOKUP(1,B1:B4,A1:A4)", fruit), .error("#N/A"))

        close("=YEARFRAC(DATE(2012,1,1),DATE(2012,7,30))", 0.58055556)
        close("=YEARFRAC(DATE(2012,1,1),DATE(2012,7,30),1)", 0.57650273)
        close("=YEARFRAC(DATE(2012,1,1),DATE(2012,7,30),3)", 0.57808219)
        close("=YEARFRAC(DATE(2012,1,1),DATE(2014,1,1),1)", 731.0 / (1096.0 / 3))
        close("=DAYS360(DATE(2011,1,30),DATE(2011,2,1))", 1)
        close("=DAYS360(DATE(2011,1,1),DATE(2011,12,31))", 360)
        close("=DAYS360(DATE(2011,1,1),DATE(2011,12,31),TRUE)", 359)
        close("=ISOWEEKNUM(DATE(2012,3,9))", 10)
        close("=ISOWEEKNUM(DATE(2021,1,1))", 53)  // a Friday, still in 2020's last week
        close("=ISOWEEKNUM(DATE(2024,12,30))", 1)  // a Monday, already in 2025's first

        XCTAssertEqual(eval("=TEXTBEFORE(\"a-b-c\",\"-\")"), .text("a"))
        XCTAssertEqual(eval("=TEXTBEFORE(\"a-b-c\",\"-\",2)"), .text("a-b"))
        XCTAssertEqual(eval("=TEXTAFTER(\"a-b-c\",\"-\",-1)"), .text("c"))
        XCTAssertEqual(eval("=TEXTAFTER(\"name@example.com\",\"@\")"), .text("example.com"))
        XCTAssertEqual(eval("=TEXTAFTER(\"abc\",\"-\")"), .error("#N/A"))
        XCTAssertEqual(eval("=FIXED(1234.567,1)"), .text("1,234.6"))
        XCTAssertEqual(eval("=FIXED(1234.567)"), .text("1,234.57"))
        XCTAssertEqual(eval("=FIXED(-1234.567,1,TRUE)"), .text("-1234.6"))
        close("=NUMBERVALUE(\"2.500,27\",\",\",\".\")", 2500.27)
        close("=NUMBERVALUE(\"3.5%\")", 0.035)
        XCTAssertEqual(eval("=NUMBERVALUE(\"abc\")"), .error("#VALUE!"))

        let mixed = [["10", "x"], ["20", "TRUE"], ["30", ""]]
        close("=SUBTOTAL(9,A1:A3)", 60, mixed)
        close("=SUBTOTAL(1,A1:A3)", 20, mixed)
        close("=SUBTOTAL(104,A1:A3)", 30, mixed)
        XCTAssertEqual(eval("=SUBTOTAL(12,A1:A3)", mixed), .error("#VALUE!"))
        // Text counts as 0 (in a CSV, "TRUE" is text too) and the blank isn't counted.
        close("=AVERAGEA(A1:B3)", 12, mixed)
        close("=AVERAGEA(TRUE,3)", 2)
        close("=MAXA(B1:B3,TRUE)", 1, mixed)
        close("=MINA(B1:B3)", 0, mixed)
    }

    /// The names Excel added in 2010 go into the file with their prefix, or Excel shows #NAME?.
    func testNewerNamesAreStoredWithTheirPrefix() throws {
        let book = Workbook.blank()
        book.setInputs(sheet: 0, [CellAddress("A1")!: "1", CellAddress("A2")!: "=RANK.EQ(A1,A1:A1)+PERCENTILE.INC(A1:A1,0.5)"])
        let sheet = String(decoding: try Zip.read(book.xlsxData()).first { $0.name == "xl/worksheets/sheet1.xml" }!.data, as: UTF8.self)
        XCTAssertTrue(sheet.contains("_xlfn.RANK.EQ(A1,A1:A1)+_xlfn.PERCENTILE.INC(A1:A1,0.5)"), sheet)
    }
}
