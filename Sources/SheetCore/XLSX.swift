import Foundation

/// The .xlsx file as it was opened. Saving starts from these parts and replaces only what changed, so charts,
/// styles, comments, defined names and anything else Lean Sheets doesn't edit survive untouched.
struct XLSXPackage: Equatable {
    var entries: [ZipEntry]
    var workbookPath: String
    var workbookRelsPath: String
    var stylesPath: String?
    /// numFmtId for each cell style (cellXfs index).
    var styleFormats: [Int] = []
    /// The raw <xf .../> of each cell style, for deriving new ones.
    var styleXfs: [String] = []
    var customFormats: [Int: String] = [:]
    /// Each <font> in styles.xml, and the fontId of each cell style.
    var fonts: [CellFont] = []
    var styleFonts: [Int] = []
    /// The "_xlfn." style prefixes the file's formulas carry, by function name, put back when one is rewritten.
    var functionPrefixes: [String: String] = [:]

    func font(style: Int?) -> CellFont? {
        let id = style.flatMap { $0 >= 0 && $0 < styleFonts.count ? styleFonts[$0] : nil } ?? 0
        return id < fonts.count ? fonts[id] : nil
    }

    func formatCode(style: Int) -> String? {
        guard style >= 0, style < styleFormats.count else { return nil }
        let id = styleFormats[style]
        return customFormats[id] ?? NumberFormat.builtIn[id]
    }

    func entry(_ path: String) -> Data? { entries.first { $0.name == path }?.data }
}

enum XLSXError: Error, CustomStringConvertible {
    case missing(String)

    var description: String {
        switch self {
        case .missing(let part): return "This doesn't look like an Excel workbook (\(part) is missing)."
        }
    }
}

// MARK: - Reading

enum XLSXReader {
    static func read(_ data: Data) throws -> Workbook {
        let entries = try Zip.read(data)
        func get(_ path: String) -> [UInt8]? { entries.first { $0.name == path }.map { [UInt8]($0.data) } }

        // _rels/.rels names the workbook part.
        var workbookPath = "xl/workbook.xml"
        if let rels = get("_rels/.rels") {
            for (_, type, target) in relationships(rels) where type.hasSuffix("/officeDocument") {
                workbookPath = resolve(target, base: "")
            }
        }
        guard let workbookXML = get(workbookPath) else { throw XLSXError.missing(workbookPath) }
        let workbookDir = directory(of: workbookPath)
        let relsPath = workbookDir + "_rels/" + fileName(of: workbookPath) + ".rels"

        var targets: [String: String] = [:]
        var stylesPath: String?
        var sharedStringsPath: String?
        if let rels = get(relsPath) {
            for (id, type, target) in relationships(rels) {
                let path = resolve(target, base: workbookDir)
                targets[id] = path
                if type.hasSuffix("/styles") { stylesPath = path }
                if type.hasSuffix("/sharedStrings") { sharedStringsPath = path }
            }
        }

        // Sheets, in tab order, and the date system.
        var sheetRefs: [(name: String, path: String)] = []
        var date1904 = false
        var scanner = XMLScanner(workbookXML)
        while let tag = scanner.nextTag() {
            guard !tag.isEnd else { continue }
            switch tag.localName {
            case "workbookPr":
                let v = tag.attr("date1904")
                date1904 = v == "1" || v == "true"
            case "sheet":
                if let id = tag.attr("id"), let path = targets[id], get(path) != nil {
                    sheetRefs.append((tag.attr("name") ?? "Sheet\(sheetRefs.count + 1)", path))
                }
            default: break
            }
        }

        let strings = sharedStringsPath.flatMap(get).map(sharedStrings) ?? []
        var package = XLSXPackage(entries: entries, workbookPath: workbookPath, workbookRelsPath: relsPath, stylesPath: stylesPath)
        if let stylesPath, let styles = get(stylesPath) { readStyles(styles, into: &package) }

        var sheets: [Sheet] = []
        for ref in sheetRefs {
            guard let xml = get(ref.path) else { continue }
            sheets.append(readSheet(xml, name: ref.name, path: ref.path, strings: strings, package: &package, date1904: date1904))
        }
        if sheets.isEmpty { throw XLSXError.missing("a worksheet") }

        let book = Workbook(sheets: sheets, format: .xlsx)
        book.package = package
        book.functionPrefixes = package.functionPrefixes
        book.date1904 = date1904
        return book
    }

    static func relationships(_ xml: [UInt8]) -> [(id: String, type: String, target: String)] {
        var out: [(String, String, String)] = []
        var scanner = XMLScanner(xml)
        while let tag = scanner.nextTag() {
            if !tag.isEnd && tag.localName == "Relationship", tag.attr("TargetMode") != "External",
               let id = tag.attr("Id"), let type = tag.attr("Type"), let target = tag.attr("Target") {
                out.append((id, type, target))
            }
        }
        return out
    }

    static func directory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[...slash])
    }

    static func fileName(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }

    /// Resolves a relationship target against the directory of the part that names it.
    static func resolve(_ target: String, base: String) -> String {
        var parts: [Substring] = target.hasPrefix("/") ? [] : base.split(separator: "/")
        for piece in target.split(separator: "/") {
            if piece == ".." { _ = parts.popLast() } else if piece != "." { parts.append(piece) }
        }
        return parts.joined(separator: "/")
    }

    static func sharedStrings(_ xml: [UInt8]) -> [String] {
        var out: [String] = []
        var scanner = XMLScanner(xml)
        var current = ""
        var inItem = false
        var phoneticDepth = 0
        while let event = scanner.next() {
            guard case .tag(let tag) = event else { continue }
            switch tag.localName {
            case "si":
                if tag.isEnd { out.append(current); inItem = false } else if tag.selfClosing { out.append("") } else { current = ""; inItem = true }
            case "rPh":
                if !tag.selfClosing { phoneticDepth += tag.isEnd ? -1 : 1 }
            case "t" where !tag.isEnd && !tag.selfClosing && inItem:
                let text = scanner.textUntilEnd(of: tag.name)
                if phoneticDepth == 0 { current += text }
            default: break
            }
        }
        return out
    }

    static func readStyles(_ xml: [UInt8], into package: inout XLSXPackage) {
        var scanner = XMLScanner(xml)
        var inCellXfs = false
        var inFonts = false
        while let tag = scanner.nextTag() {
            switch tag.localName {
            case "fonts":
                inFonts = !tag.isEnd && !tag.selfClosing
            case "font" where inFonts && !tag.isEnd:
                var end = tag.end
                if !tag.selfClosing { _ = scanner.skipElement(tag.name); end = scanner.pos }
                package.fonts.append(CellFont.parse(String(decoding: xml[tag.start..<end], as: UTF8.self)))
            case "numFmt" where !tag.isEnd:
                if let id = tag.attr("numFmtId").flatMap(Int.init), let code = tag.attr("formatCode") {
                    package.customFormats[id] = code
                }
            case "cellXfs":
                inCellXfs = !tag.isEnd && !tag.selfClosing
            case "xf" where inCellXfs && !tag.isEnd:
                package.styleFormats.append(tag.attr("numFmtId").flatMap(Int.init) ?? 0)
                package.styleFonts.append(tag.attr("fontId").flatMap(Int.init) ?? 0)
                var end = tag.end
                if !tag.selfClosing { end = scanner.skipElement(tag.name); end = scanner.pos }
                package.styleXfs.append(String(decoding: xml[tag.start..<end], as: UTF8.self))
            default: break
            }
        }
    }

    /// What someone would type to get this number, given the cell's format.
    static func numberInput(_ n: Double, code: String?, date1904: Bool) -> String {
        if let code, NumberFormat.isDate(code) { return CellInput.dateInput(n, date1904: date1904) }
        if let code, NumberFormat.stripLiterals(code).contains("%") { return plain(n * 100) + "%" }
        return plain(n)
    }

    static func plain(_ n: Double) -> String {
        if n == n.rounded(), abs(n) < 1e15 { return String(Int64(n)) }
        // Round away binary noise (0.1 + 0.2), keeping 15 significant digits like a spreadsheet does.
        let s = String(format: "%.15g", n)
        if let back = Double(s), back == n || abs(back - n) <= abs(n) * 1e-15 { return s.contains("e") ? String(n) : s }
        return String(n)
    }

    static func textInput(_ t: String) -> String {
        if case .text(let back) = CellInput.parse(t, rich: true), back == t, !Workbook.errorValues.contains(t) { return t }
        return "'" + t
    }

    static func readSheet(_ xml: [UInt8], name: String, path: String, strings: [String], package: inout XLSXPackage,
                          date1904: Bool) -> Sheet {
        var sheet = Sheet(name: name)
        var state = XLSXSheetState(path: path, ns: "", prefix: "", suffix: "")
        var scanner = XMLScanner(xml)
        var dataStart: XMLScanner.Tag?
        var colWidths: [Int: Double] = [:]

        // Everything before <sheetData>: columns and the default width are read, the rest kept as is.
        while let tag = scanner.nextTag() {
            if tag.localName == "sheetData" && !tag.isEnd { dataStart = tag; break }
            guard !tag.isEnd else { continue }
            switch tag.localName {
            case "sheetFormatPr":
                if let w = tag.attr("defaultColWidth").flatMap(Double.init) { sheet.defaultColumnWidth = w * 7 + 5 }
            case "col":
                guard let lo = tag.attr("min").flatMap(Int.init), let hi = tag.attr("max").flatMap(Int.init), lo >= 1 else { break }
                let attrs = tag.attributes.filter { !["min", "max", "width"].contains($0.name) }
                let width = tag.attr("width").flatMap(Double.init)
                for c in (lo - 1)..<min(hi, 16384) {
                    if !attrs.isEmpty { state.colAttrs[c] = attrs }
                    if let width, tag.attr("customWidth") == "1" || tag.attr("customWidth") == "true" || width > 0 {
                        colWidths[c] = (width * 7 + 5).rounded()
                    }
                }
            default: break
            }
        }
        guard let start = dataStart else {
            state.prefix = String(decoding: xml, as: UTF8.self)
            sheet.xlsx = state
            return sheet
        }
        state.ns = start.prefix
        state.prefix = String(decoding: xml[0..<start.start], as: UTF8.self)
        // Columns set across the whole sheet (min=1 max=16384) aren't per-column widths worth showing.
        if colWidths.count < 16384 { sheet.columnWidths = colWidths }

        var inputs: [(CellAddress, String)] = []
        var maxRow = -1
        var row = -1
        var col = -1
        var masters: [String: (body: String, at: CellAddress)] = [:]

        if start.selfClosing {
            state.suffix = String(decoding: xml[start.end...], as: UTF8.self)
        } else {
            while let tag = scanner.nextTag() {
                if tag.localName == "sheetData" && tag.isEnd {
                    state.suffix = String(decoding: xml[tag.end...], as: UTF8.self)
                    break
                }
                if tag.localName == "row" && !tag.isEnd {
                    row = tag.attr("r").flatMap(Int.init).map { $0 - 1 } ?? row + 1
                    col = -1
                    let attrs = tag.attributes.filter { $0.name != "r" && $0.name != "spans" }
                    if !attrs.isEmpty { state.rowAttrs[row] = attrs }
                    continue
                }
                guard tag.localName == "c" && !tag.isEnd else { continue }

                let address = tag.attr("r").flatMap { CellAddress($0) } ?? CellAddress(row: max(row, 0), col: col + 1)
                row = address.row
                col = address.col
                let type = tag.attr("t")
                let style = tag.attr("s").flatMap(Int.init)
                var formula: String?
                var formulaAttrs: [XMLAttribute] = []
                var rawValue: String?
                var inline = ""
                var innerStart = tag.end, innerEnd = tag.end

                if !tag.selfClosing {
                    innerStart = tag.end
                    var phonetic = 0
                    while let child = scanner.nextTag() {
                        if child.isEnd && child.localName == "c" { innerEnd = child.start; break }
                        if child.isEnd { if child.localName == "rPh" { phonetic -= 1 }; continue }
                        switch child.localName {
                        case "f":
                            formulaAttrs = child.attributes
                            formula = child.selfClosing ? "" : scanner.textUntilEnd(of: child.name)
                        case "v":
                            rawValue = child.selfClosing ? "" : scanner.textUntilEnd(of: child.name)
                        case "rPh":
                            if !child.selfClosing { phonetic += 1 }
                        case "t":
                            if !child.selfClosing {
                                let t = scanner.textUntilEnd(of: child.name)
                                if phonetic == 0 { inline += t }
                            }
                        default: break
                        }
                    }
                }

                // The cell's value as stored.
                var value: CellValue = .empty
                switch type {
                case "s": value = rawValue.flatMap(Int.init).flatMap { $0 < strings.count ? .text(strings[$0]) : nil } ?? .text("")
                case "inlineStr": value = .text(inline)
                case "str": value = .text(rawValue ?? "")
                case "b": value = .bool(rawValue == "1" || rawValue == "true")
                case "e": value = .error(rawValue ?? "#N/A")
                case "d": value = .text(rawValue ?? "")
                default: value = rawValue.flatMap { Double($0) }.map(CellValue.number) ?? .empty
                }

                var input: String
                var shared = false
                var arrayExtent: CellAddress?
                if var body = formula {
                    let fType = formulaAttrs.first { $0.name == "t" }?.value
                    let si = formulaAttrs.first { $0.name == "si" }?.value
                    if fType == "array" {
                        let parts = (formulaAttrs.first { $0.name == "ref" }?.value ?? "").split(separator: ":")
                        let end = parts.last.flatMap { CellAddress($0) } ?? address
                        arrayExtent = CellAddress(row: max(0, end.row - address.row), col: max(0, end.col - address.col))
                    }
                    if fType == "shared" {
                        shared = true
                        if let si {
                            if !body.isEmpty {
                                masters[si] = (body, address)
                            } else if let master = masters[si] {
                                body = Formula.translate(master.body, rows: address.row - master.at.row, cols: address.col - master.at.col)
                            }
                        }
                    }
                    input = body.isEmpty ? "" : "=" + Formula.fromFile(body, prefixes: &package.functionPrefixes)
                    if body.isEmpty { shared = false }
                } else {
                    switch value {
                    case .empty: input = ""
                    case .number(let n): input = numberInput(n, code: style.flatMap { package.formatCode(style: $0) }, date1904: date1904)
                    case .text(let t): input = t.isEmpty ? "" : textInput(t)
                    case .bool(let b): input = b ? "TRUE" : "FALSE"
                    case .error(let e): input = e
                    }
                }

                let inner = innerEnd > innerStart ? String(decoding: xml[innerStart..<innerEnd], as: UTF8.self) : ""
                var cell = XLSXCell(
                    attrs: tag.attributes.filter { $0.name != "r" },
                    inner: inner,
                    style: style,
                    originalInput: input,
                    originalValue: value,
                    shared: shared,
                    arrayExtent: arrayExtent
                )
                cell.formulaAttrs = formulaAttrs.filter { ["ca", "aca"].contains($0.name) }
                state.cells[address] = cell
                if arrayExtent != nil { state.fileArrays[address] = cell }
                if !input.isEmpty {
                    inputs.append((address, input))
                    maxRow = max(maxRow, address.row)
                }
            }
        }

        var rows = [[String]](repeating: [], count: maxRow + 1)
        for (a, input) in inputs {
            if rows[a.row].count <= a.col { rows[a.row].append(contentsOf: [String](repeating: "", count: a.col - rows[a.row].count + 1)) }
            rows[a.row][a.col] = input
        }
        sheet.rows = rows
        // The other cells of a multi-cell array formula hold only values; mark them so they follow the formula.
        // A cell of the range the file left out is marked too, so the whole range is known as the array's (up
        // to a size no real array formula has; past it, only the cells the file has are marked).
        for (anchor, cell) in state.cells {
            guard let e = cell.arrayExtent, e != CellAddress(row: 0, col: 0) else { continue }
            let all = (e.row + 1) * (e.col + 1) <= Workbook.markedRangeLimit
            if !all { state.unmarkedRanges = true }
            for r in 0...e.row {
                for c in 0...e.col where r > 0 || c > 0 {
                    let at = CellAddress(row: anchor.row + r, col: anchor.col + c)
                    if all, state.cells[at] == nil { state.cells[at] = XLSXCell.arriving(over: nil, input: "", value: .empty) }
                    state.cells[at]?.arrayMember = CellAddress(row: r, col: c)
                }
            }
        }
        sheet.xlsx = state
        return sheet
    }
}

extension XMLScanner {
    var isDone: Bool { pos >= bytes.count }
}

// MARK: - Writing

enum XLSXWriter {
    static let mainNS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let relNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    static func write(_ book: Workbook) throws -> Data {
        guard let package = book.package, book.sheets.allSatisfy({ $0.xlsx != nil }) else {
            // Not from an .xlsx (a CSV or a new sheet): start from a blank workbook with the same sheets.
            let template = try XLSXReader.read(blankPackage(sheetNames: book.sheets.map(\.name)))
            template.functionPrefixes = book.functionPrefixes
            for i in book.sheets.indices {
                var sheet = template.sheets[i]
                let plain = book.format != .xlsx
                sheet.rows = book.sheets[i].rows.map { row in row.map { plain ? richInput(fromPlain: $0) : $0 } }
                sheet.columnWidths = book.sheets[i].columnWidths
                sheet.fontEdits = book.sheets[i].fontEdits
                // Array formulas pasted into a new workbook.
                for (a, cell) in book.sheets[i].xlsx?.cells ?? [:] where cell.array || cell.arrayMember != nil {
                    sheet.xlsx?.cells[a] = cell
                }
                template.sheets[i] = sheet
            }
            template.columnsEdited = Set(book.sheets.indices)
            return try write(template)
        }

        var entries = package.entries
        var styles = StyleAdder(package: package)
        var anyFormula = false
        // What marks a formula as one that spills, in this file (see `dynamicMark`).
        let mark = dynamicMark(in: package)
        book.spillMark = mark.index
        book.usedSpillMark = false
        defer { book.spillMark = nil }

        for (index, sheet) in book.sheets.enumerated() {
            guard let state = sheet.xlsx else { continue }
            let (xml, hasFormula) = sheetXML(book: book, index: index, sheet: sheet, state: state, styles: &styles,
                                             columnsEdited: book.columnsEdited.contains(index))
            anyFormula = anyFormula || hasFormula
            replace(&entries, state.path, Data(xml.utf8))
        }

        if let stylesPath = package.stylesPath, !styles.added.isEmpty || !styles.addedFonts.isEmpty, let data = package.entry(stylesPath) {
            replace(&entries, stylesPath, Data(styles.patch(String(decoding: data, as: UTF8.self)).utf8))
        }

        // The first formula that spills in a file brings the part that says what the mark means.
        if book.usedSpillMark, !mark.hasPart { addDynamicArrayPart(&entries, package: package) }

        // Excel rebuilds its calculation chain; a stale one makes it report the file as damaged.
        removeCalcChain(&entries, package: package)

        if anyFormula, let data = package.entry(package.workbookPath) {
            replace(&entries, package.workbookPath, Data(fullCalcOnLoad(String(decoding: data, as: UTF8.self)).utf8))
        }
        return Zip.write(entries)
    }

    /// A CSV cell as it should be typed into a workbook: numbers, ISO dates, TRUE/FALSE and percentages become
    /// values; anything else (including "007" and "1,200") stays exactly as it was, as text.
    static func richInput(fromPlain s: String) -> String {
        switch CellInput.parse(s, rich: true) {
        case .empty, .formula: return s
        case .number:
            let t = s.trimmingCharacters(in: .whitespaces)
            let digits = t.drop { $0 == "-" || $0 == "+" }
            let leadingZero = digits.count > 1 && digits.hasPrefix("0") && !digits.hasPrefix("0.")
            return CSV.isPlainNumber(t) && !leadingZero ? s : "'" + s
        case .date, .bool, .percent: return s
        case .text(let t): return t == s && !Workbook.errorValues.contains(s) ? s : "'" + s
        }
    }

    // MARK: Formulas that spill

    static let metadataType = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheetMetadata+xml"
    static let metadataRelation = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/sheetMetadata"
    /// The part Excel writes for a workbook whose only cell metadata is "this formula spills": cm="1" on a
    /// cell points at the one entry of cellMetadata, which points at the one dynamic-array entry.
    static let metadataXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        + "<metadata xmlns=\"\(mainNS)\" xmlns:xda=\"http://schemas.microsoft.com/office/spreadsheetml/2017/dynamicarray\">"
        + "<metadataTypes count=\"1\"><metadataType name=\"XLDAPR\" minSupportedVersion=\"120000\" copy=\"1\" pasteAll=\"1\" "
        + "pasteValues=\"1\" merge=\"1\" splitFirst=\"1\" rowColShift=\"1\" clearFormats=\"1\" clearComments=\"1\" assign=\"1\" "
        + "coerce=\"1\" cellMeta=\"1\"/></metadataTypes><futureMetadata name=\"XLDAPR\" count=\"1\"><bk><extLst>"
        + "<ext uri=\"{bdbb8cdc-fa1e-496e-a857-3c3f30c029c3}\"><xda:dynamicArrayProperties fDynamic=\"1\" fCollapsed=\"0\"/></ext>"
        + "</extLst></bk></futureMetadata><cellMetadata count=\"1\"><bk><rc t=\"1\" v=\"0\"/></bk></cellMetadata></metadata>"

    static func metadataPath(_ package: XLSXPackage) -> String {
        let folder = package.workbookPath.split(separator: "/").dropLast().joined(separator: "/")
        return (folder.isEmpty ? "" : folder + "/") + "metadata.xml"
    }

    /// The number a cell's cm attribute takes to say its formula spills: the place, counting from 1, of the
    /// entry in the file's cell metadata that says so. A file without that part gets one on save, where the
    /// number is 1. A file whose part says other things about cells but not this has no such number, and a
    /// formula that spills is saved in it as an array formula fixed to its range.
    static func dynamicMark(in package: XLSXPackage) -> (index: Int?, hasPart: Bool) {
        guard let data = package.entry(metadataPath(package)) else { return (1, false) }
        var scanner = XMLScanner([UInt8](data))
        var types: [String] = []
        var dynamic = Set<Int>()  // the entries of the dynamic-array list that say "spills"
        var section = "", future = "", entry = -1
        while let tag = scanner.nextTag() {
            let name = String(tag.localName)
            if ["metadataTypes", "futureMetadata", "cellMetadata", "valueMetadata"].contains(name) {
                section = tag.isEnd ? "" : name
                future = tag.attr("name") ?? ""
                entry = -1
                continue
            }
            guard !tag.isEnd else { continue }
            switch (section, name) {
            case ("metadataTypes", "metadataType"): types.append(tag.attr("name") ?? "")
            case (_, "bk"): entry += 1
            case ("futureMetadata", "dynamicArrayProperties"):
                if future == "XLDAPR", tag.attr("fDynamic") == "1" { dynamic.insert(entry) }
            case ("cellMetadata", "rc"):
                if let t = tag.attr("t").flatMap({ Int($0) }), let v = tag.attr("v").flatMap({ Int($0) }),
                   types.indices.contains(t - 1), types[t - 1] == "XLDAPR", dynamic.contains(v) {
                    return (entry + 1, true)
                }
            default: break
            }
        }
        return (nil, true)
    }

    /// Adds the metadata part, and says so where a package lists its parts and where the workbook lists what it uses.
    static func addDynamicArrayPart(_ entries: inout [ZipEntry], package: XLSXPackage) {
        let path = metadataPath(package)
        entries.append(ZipEntry(name: path, data: Data(metadataXML.utf8)))
        if let i = entries.firstIndex(where: { $0.name == "[Content_Types].xml" }) {
            let types = String(decoding: entries[i].data, as: UTF8.self)
            if let end = types.range(of: "</Types>", options: .backwards) {
                let override = "<Override PartName=\"/\(path)\" ContentType=\"\(metadataType)\"/>"
                entries[i].data = Data(types.replacingCharacters(in: end, with: override + "</Types>").utf8)
            }
        }
        if let i = entries.firstIndex(where: { $0.name == package.workbookRelsPath }) {
            let rels = String(decoding: entries[i].data, as: UTF8.self)
            if let end = rels.range(of: "</Relationships>", options: .backwards) {
                var n = 1
                while rels.contains("Id=\"rId\(n)\"") { n += 1 }
                let relation = "<Relationship Id=\"rId\(n)\" Type=\"\(metadataRelation)\" Target=\"metadata.xml\"/>"
                entries[i].data = Data(rels.replacingCharacters(in: end, with: relation + "</Relationships>").utf8)
            }
        }
    }

    static func replace(_ entries: inout [ZipEntry], _ path: String, _ data: Data) {
        if let i = entries.firstIndex(where: { $0.name == path }) {
            entries[i].data = data
        } else {
            entries.append(ZipEntry(name: path, data: data))
        }
    }

    // MARK: Sheet XML

    static func sheetXML(book: Workbook, index: Int, sheet: Sheet, state: XLSXSheetState, styles: inout StyleAdder,
                         columnsEdited: Bool) -> (String, Bool) {
        let ns = state.ns
        var byRow: [Int: Set<Int>] = [:]
        for (r, row) in sheet.rows.enumerated() {
            for (c, v) in row.enumerated() where !v.isEmpty { byRow[r, default: []].insert(c) }
        }
        for a in state.cells.keys { byRow[a.row, default: []].insert(a.col) }
        for a in sheet.fontEdits.keys { byRow[a.row, default: []].insert(a.col) }
        // The cells a formula's result fills hold nothing, and are written with what they show.
        for a in book.spilledCells(sheet: index) { byRow[a.row, default: []].insert(a.col) }
        for r in state.rowAttrs.keys where byRow[r] == nil { byRow[r] = [] }

        var out = ""
        out.reserveCapacity(sheet.rows.count * 64)
        var hasFormula = false
        var minRow = Int.max, maxRow = -1, minCol = Int.max, maxCol = -1

        for r in byRow.keys.sorted() {
            var cellsXML = ""
            for c in byRow[r]!.sorted() {
                let a = CellAddress(row: r, col: c)
                let input = sheet.input(a)
                if input.hasPrefix("=") { hasFormula = true }
                guard let xml = cellXML(book: book, index: index, a, input: input, meta: state.cells[a],
                                        fileArray: state.fileArrays[a], ns: ns, styles: &styles) else {
                    continue
                }
                cellsXML += xml
                minRow = min(minRow, r); maxRow = max(maxRow, r); minCol = min(minCol, c); maxCol = max(maxCol, c)
            }
            let attrs = (state.rowAttrs[r] ?? []).map { " \($0.name)=\"\(XMLScanner.escape($0.value, attribute: true))\"" }.joined()
            if cellsXML.isEmpty && attrs.isEmpty { continue }
            out += "<\(ns)row r=\"\(r + 1)\"\(attrs)"
            out += cellsXML.isEmpty ? "/>" : ">\(cellsXML)</\(ns)row>"
        }

        var prefix = state.prefix
        let dimension = maxRow < 0 ? "A1" : CellRange(CellAddress(row: minRow, col: minCol), CellAddress(row: maxRow, col: maxCol)).description
        prefix = prefix.replacingOccurrences(
            of: "<\(ns)dimension ref=\"[^\"]*\"", with: "<\(ns)dimension ref=\"\(dimension)\"", options: .regularExpression)
        if columnsEdited { prefix = replaceCols(prefix, sheet: sheet, state: state) }

        let data = out.isEmpty ? "<\(ns)sheetData/>" : "<\(ns)sheetData>\(out)</\(ns)sheetData>"
        return (prefix + data + state.suffix, hasFormula)
    }

    static func cellXML(book: Workbook, index: Int, _ a: CellAddress, input: String, meta: XLSXCell?,
                        fileArray: XLSXCell? = nil, ns: String, styles: inout StyleAdder) -> String? {
        let ref = a.description
        // An unchanged formula whose result moved (a cell it reads was edited) is rewritten with the new result.
        // One that differs from the file's only in its last digits hasn't moved: Excel adds up in its own order.
        let staleResult = input.hasPrefix("=") && meta.map { m in
            let now = book.value(sheet: index, a)
            return !Workbook.sameResult(now, m.originalValue) && now != .error("#NAME?")
        } == true
        let fontEdit = book.sheets[index].fontEdits[a]
        let fileFont = book.package?.font(style: meta?.style)
        let fontChanged = fontEdit.map { f in !(fileFont.map { f.looksLike($0) } ?? false) } ?? false
        // A cell of a spilling formula taken up from the file, still showing what the file has: the file's own XML.
        if let original = book.sheets[index].xlsx?.spillOriginals[a], original.input == input, original.style == meta?.style, !fontChanged {
            let now = input.isEmpty ? book.spilledValue(sheet: index, a) : book.value(sheet: index, a)
            let fits = input.isEmpty || book.spillReference(sheet: index, a) == original.range
            if fits, let now, Workbook.sameResult(now, original.value) { return original.xml }
        }
        // A cell a spilling formula fills: its result there, so a reader that doesn't recalculate shows it.
        if input.isEmpty, let filled = book.spilledValue(sheet: index, a) {
            let st = (fontChanged ? fontEdit.map { styles.style(base: meta?.style, font: $0) } : nil) ?? meta?.style
            let open = { (t: String?) in "<\(ns)c r=\"\(ref)\"" + (st.map { " s=\"\($0)\"" } ?? "") + (t.map { " t=\"\($0)\"" } ?? "") + ">" }
            switch filled {
            case .number(let n): return open(nil) + "<\(ns)v>\(XLSXReader.plain(n))</\(ns)v></\(ns)c>"
            case .text(let t): return open("str") + "<\(ns)v>\(XMLScanner.escape(t))</\(ns)v></\(ns)c>"
            case .bool(let b): return open("b") + "<\(ns)v>\(b ? 1 : 0)</\(ns)v></\(ns)c>"
            case .error(let e): return open("e") + "<\(ns)v>\(XMLScanner.escape(e))</\(ns)v></\(ns)c>"
            case .empty: return st.map { "<\(ns)c r=\"\(ref)\" s=\"\($0)\"/>" }
            }
        }
        // A cell inside a multi-cell array formula holds only a value: write the array's new value there.
        if let m = meta, m.arrayMember != nil,
           !m.fromFile || !Workbook.sameResult(book.value(sheet: index, a), m.originalValue) {
            let st = (fontChanged ? fontEdit.map { styles.style(base: m.style, font: $0) } : nil) ?? m.style
            let open = { (t: String?) in "<\(ns)c r=\"\(ref)\"" + (st.map { " s=\"\($0)\"" } ?? "") + (t.map { " t=\"\($0)\"" } ?? "") + ">" }
            switch book.value(sheet: index, a) {
            case .number(let n): return open(nil) + "<\(ns)v>\(XLSXReader.plain(n))</\(ns)v></\(ns)c>"
            case .text(let t): return open("str") + "<\(ns)v>\(XMLScanner.escape(t))</\(ns)v></\(ns)c>"
            case .bool(let b): return open("b") + "<\(ns)v>\(b ? 1 : 0)</\(ns)v></\(ns)c>"
            case .error(let e): return open("e") + "<\(ns)v>\(XMLScanner.escape(e))</\(ns)v></\(ns)c>"
            case .empty: return st.map { "<\(ns)c r=\"\(ref)\" s=\"\($0)\"/>" }
            }
        }
        // An array formula's XML names its own range, so it's only kept while the formula is where the file had
        // it, reads what it did there and still has the range it had there to itself. Once rows, columns or
        // cells have moved it's written fresh.
        let reach = meta?.array == true ? book.arrayReach(sheet: index, a) : nil
        let arrayMoved = meta.map { m in
            m.array && !(fileArray?.inner == m.inner && fileArray?.originalInput == input && reach == fileArray?.arrayExtent)
        } ?? false
        if let m = meta, m.fromFile, input == m.originalInput, !m.shared, !arrayMoved, !staleResult, !fontChanged {
            let attrs = m.attrs.map { " \($0.name)=\"\(XMLScanner.escape($0.value, attribute: true))\"" }.joined()
            return m.inner.isEmpty ? "<\(ns)c r=\"\(ref)\"\(attrs)/>" : "<\(ns)c r=\"\(ref)\"\(attrs)>\(m.inner)</\(ns)c>"
        }

        var style = meta?.style
        if fontChanged, let f = fontEdit { style = styles.style(base: style, font: f) }
        // Excel marks a formula that spills (FILTER, SORT, or any range result) with cm. Without the mark it
        // opens as an old Ctrl-Shift-Enter array fixed to its range, so the file's formula keeps its mark. One
        // whose range has been broken up loses it: spilling again, it would run into the cells left behind.
        var spill = meta.flatMap { m in m.array && input == m.originalInput && reach == m.arrayExtent ? m.attrs.first { $0.name == "cm" } : nil }
            .map { " cm=\"\(XMLScanner.escape($0.value, attribute: true))\"" } ?? ""
        // A formula typed here that spills: marked as one, and written with the range it fills now. Where the
        // file has no way to mark it (see `dynamicMark`), it's an array formula fixed to that range.
        let fills = book.spillReference(sheet: index, a)
        if fills != nil, let mark = book.spillMark {
            spill = " cm=\"\(mark)\""
            book.usedSpillMark = true
        }
        func open(_ type: String? = nil) -> String {
            "<\(ns)c r=\"\(ref)\"" + (style.map { " s=\"\($0)\"" } ?? "") + (type.map { " t=\"\($0)\"" } ?? "") + spill + ">"
        }
        let close = "</\(ns)c>"
        func number(_ n: Double) -> String { XLSXReader.plain(n) }

        if Workbook.errorValues.contains(input) { return open("e") + "<\(ns)v>\(XMLScanner.escape(input))</\(ns)v>" + close }
        switch CellInput.parse(input, rich: true) {
        case .empty:
            return style.map { "<\(ns)c r=\"\(ref)\" s=\"\($0)\"/>" }
        case .number(let n):
            return open() + "<\(ns)v>\(number(n))</\(ns)v>" + close
        case .date(var d):
            if book.date1904 { d -= 1462 }
            let code = style.flatMap { book.package?.formatCode(style: $0) }
            if code == nil || !NumberFormat.isDate(code!) { style = styles.style(base: style, numFmt: d == floor(d) ? 14 : 22) }
            return open() + "<\(ns)v>\(number(d))</\(ns)v>" + close
        case .percent(let p):
            let code = style.flatMap { book.package?.formatCode(style: $0) } ?? "General"
            if !NumberFormat.stripLiterals(code).contains("%") {
                style = styles.style(base: style, numFmt: (p * 100) == (p * 100).rounded() ? 9 : 10)
            }
            return open() + "<\(ns)v>\(number(p))</\(ns)v>" + close
        case .bool(let b):
            return open("b") + "<\(ns)v>\(b ? 1 : 0)</\(ns)v>" + close
        case .text(let t):
            let space = t != t.trimmingCharacters(in: .whitespacesAndNewlines) ? " xml:space=\"preserve\"" : ""
            return open("inlineStr") + "<\(ns)is><\(ns)t\(space)>\(XMLScanner.escape(t))</\(ns)t></\(ns)is>" + close
        case .formula(let body):
            // What else Excel noted on the formula (that it's always recalculated, say) stays with it.
            let kept = (meta?.fromFile == true ? meta?.formulaAttrs ?? [] : [])
                .map { " \($0.name)=\"\(XMLScanner.escape($0.value, attribute: true))\"" }.joined()
            var fOpen = "<\(ns)f\(kept)>"
            if let fills { fOpen = "<\(ns)f t=\"array\" ref=\"\(fills.description)\"\(kept)>" }
            if let e = reach {
                let range = CellRange(a, CellAddress(row: a.row + e.row, col: a.col + e.col))
                fOpen = "<\(ns)f t=\"array\" ref=\"\(e == CellAddress(row: 0, col: 0) ? ref : range.description)\"\(kept)>"
            }
            let f = fOpen + "\(XMLScanner.escape(Formula.toFile(body, prefixes: book.functionPrefixes)))</\(ns)f>"
            switch book.value(sheet: index, a) {
            case .number(let n): return open() + f + "<\(ns)v>\(number(n))</\(ns)v>" + close
            case .text(let t): return open("str") + f + "<\(ns)v>\(XMLScanner.escape(t))</\(ns)v>" + close
            case .bool(let b): return open("b") + f + "<\(ns)v>\(b ? 1 : 0)</\(ns)v>" + close
            case .error(let e) where e != "#NAME?" && e != "#CIRC!" && e != "#ERROR!" && e != "#SPILL!":
                return open("e") + f + "<\(ns)v>\(XMLScanner.escape(e))</\(ns)v>" + close
            default: return open() + f + close
            }
        }
    }

    /// Rewrites <cols> from the sheet's column widths and per-column attributes.
    static func replaceCols(_ prefix: String, sheet: Sheet, state: XLSXSheetState) -> String {
        let ns = state.ns
        let columns = Set(sheet.columnWidths.keys).union(state.colAttrs.keys).filter { $0 >= 0 && $0 < 16384 }.sorted()
        var specs: [(lo: Int, hi: Int, body: String)] = []
        for c in columns {
            var body = ""
            if let w = sheet.columnWidths[c] {
                let chars = max(0, (w - 5) / 7)
                body += " width=\"\(String(format: "%.4g", chars))\""
            }
            for attr in state.colAttrs[c] ?? [] where attr.name != "customWidth" {
                body += " \(attr.name)=\"\(XMLScanner.escape(attr.value, attribute: true))\""
            }
            if sheet.columnWidths[c] != nil { body += " customWidth=\"1\"" }
            if let last = specs.last, last.hi == c - 1, last.body == body {
                specs[specs.count - 1].hi = c
            } else {
                specs.append((c, c, body))
            }
        }
        let cols = specs.isEmpty ? "" :
            "<\(ns)cols>" + specs.map { "<\(ns)col min=\"\($0.lo + 1)\" max=\"\($0.hi + 1)\"\($0.body)/>" }.joined() + "</\(ns)cols>"
        if let range = prefix.range(of: "<\(ns)cols>[\\s\\S]*?</\(ns)cols>", options: .regularExpression) {
            return prefix.replacingCharacters(in: range, with: cols)
        }
        if let range = prefix.range(of: "<\(ns)cols/>") { return prefix.replacingCharacters(in: range, with: cols) }
        return prefix + cols
    }

    /// Moves cell references in attributes (merged cells, selections, conditional formats, hyperlinks) after
    /// rows or columns are inserted or deleted.
    static func shiftRefAttributes(_ xml: String, rows byRows: Bool, at k: Int, count n: Int) -> String {
        let pattern = #"(\s)(ref|sqref|activeCell|topLeftCell)="([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return xml }
        let ns = NSString(string: xml)
        var out = ""
        var cursor = 0
        for match in regex.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let lead = ns.substring(with: match.range(at: 1))
            let name = ns.substring(with: match.range(at: 2))
            let value = ns.substring(with: match.range(at: 3))
            var tokens: [String] = []
            for token in value.split(separator: " ") {
                let parts = token.split(separator: ":")
                func move(_ s: Substring, _ role: Formula.RefRole) -> FormulaRef? {
                    guard var r = Formula.parseCellRef(String(s), sheet: nil) else { return nil }
                    if byRows {
                        guard let row = r.row else { return r }
                        guard let m = Workbook.moved(row, role, at: k, count: n) else { return nil }
                        r.row = m
                    } else {
                        guard let m = Workbook.moved(r.col, role, at: k, count: n) else { return nil }
                        r.col = m
                    }
                    return r
                }
                if parts.count == 2 {
                    if let a = move(parts[0], .start), let b = move(parts[1], .end),
                       (a.row ?? 0) <= (b.row ?? 0), a.col <= b.col {
                        tokens.append(a.text + ":" + b.text)
                    }
                } else if parts.count == 1, let a = move(parts[0], .single) {
                    tokens.append(a.text)
                } else if parts.count == 1 && Formula.parseCellRef(String(parts[0]), sheet: nil) == nil {
                    tokens.append(String(token))  // not a reference; leave it
                }
            }
            out += "\(lead)\(name)=\"\(tokens.joined(separator: " "))\""
            cursor = match.range.location + match.range.length
        }
        out += ns.substring(from: cursor)

        // Drop elements whose only reference was deleted, then fix their counts.
        out = out.replacingOccurrences(of: #"<[\w:]*(mergeCell|hyperlink|selection)\b[^<>]*\b(ref|sqref)=""[^<>]*/>"#, with: "",
                                       options: .regularExpression)
        out = out.replacingOccurrences(
            of: #"<([\w]+:)?(conditionalFormatting|dataValidation)\b[^<>]*\bsqref=""[^<>]*>[\s\S]*?</[\w:]*\2>"#, with: "",
            options: .regularExpression)
        for (container, item) in [("mergeCells", "mergeCell"), ("dataValidations", "dataValidation")] {
            guard let r = out.range(of: "<([\\w]+:)?\(container) count=\"\\d+\"", options: .regularExpression) else { continue }
            let count = out.components(separatedBy: "<\(item) ").count - 1 + out.components(separatedBy: ":\(item) ").count - 1
            let head = String(out[r]).replacingOccurrences(of: "count=\"\\d+\"", with: "count=\"\(count)\"", options: .regularExpression)
            out.replaceSubrange(r, with: head)
        }
        out = out.replacingOccurrences(of: #"<([\w]+:)?mergeCells count="0"\s*>\s*</([\w]+:)?mergeCells>"#, with: "", options: .regularExpression)
        return out
    }

    // MARK: Workbook parts

    static func removeCalcChain(_ entries: inout [ZipEntry], package: XLSXPackage) {
        guard let chain = entries.first(where: { $0.name.hasSuffix("calcChain.xml") })?.name else { return }
        entries.removeAll { $0.name == chain }
        if let i = entries.firstIndex(where: { $0.name == "[Content_Types].xml" }) {
            let s = String(decoding: entries[i].data, as: UTF8.self)
            entries[i].data = Data(s.replacingOccurrences(of: #"<Override[^>]*calcChain[^>]*/>"#, with: "", options: .regularExpression).utf8)
        }
        if let i = entries.firstIndex(where: { $0.name == package.workbookRelsPath }) {
            let s = String(decoding: entries[i].data, as: UTF8.self)
            entries[i].data = Data(s.replacingOccurrences(of: #"<Relationship[^>]*calcChain[^>]*/>"#, with: "", options: .regularExpression).utf8)
        }
    }

    /// Asks Excel to recalculate on open, since edited cells may change results it cached.
    static func fullCalcOnLoad(_ xml: String) -> String {
        if let r = xml.range(of: #"<([\w]+:)?calcPr\b[^>]*"#, options: .regularExpression) {
            let tag = String(xml[r])
            if tag.contains("fullCalcOnLoad") { return xml }
            return xml.replacingCharacters(in: r, with: tag + " fullCalcOnLoad=\"1\"")
        }
        // calcPr goes after definedNames / externalReferences / functionGroups / sheets, whichever comes last.
        for anchor in ["definedNames", "externalReferences", "functionGroups", "sheets"] {
            if let r = xml.range(of: #"</([\w]+:)?\#(anchor)>"#, options: .regularExpression) {
                let prefix = xml[r].dropFirst(2).split(separator: ":").count > 1 ? String(xml[r].dropFirst(2).split(separator: ":")[0]) + ":" : ""
                return xml.replacingCharacters(in: r, with: String(xml[r]) + "<\(prefix)calcPr fullCalcOnLoad=\"1\"/>")
            }
        }
        return xml
    }

    /// Adds cell styles (for dates and percentages typed into unformatted cells) to styles.xml.
    struct StyleAdder {
        var package: XLSXPackage
        var added: [String] = []
        var cache: [String: Int] = [:]
        /// New <font> elements: the font and the one it was based on.
        var addedFonts: [(font: CellFont, base: CellFont)] = []
        var fontCache: [CellFont: Int] = [:]

        /// The raw <xf> of a style, including ones added during this save.
        func xf(_ style: Int?) -> String {
            let i = style ?? 0
            if i >= package.styleXfs.count, i - package.styleXfs.count < added.count { return added[i - package.styleXfs.count] }
            return package.styleXfs[min(max(0, i), package.styleXfs.count - 1)]
        }

        func formatOf(_ style: Int?) -> Int { style.flatMap { $0 < package.styleFormats.count ? package.styleFormats[$0] : nil } ?? 0 }

        /// A style like `base` but with font `font`, adding the font to <fonts> unless an identical one exists.
        mutating func style(base: Int?, font: CellFont) -> Int? {
            guard !package.styleXfs.isEmpty else { return base }
            let fontId: Int
            if let i = package.fonts.firstIndex(where: { $0.looksLike(font) }) {
                fontId = i
            } else if let i = fontCache[font] {
                fontId = i
            } else {
                fontId = package.fonts.count + addedFonts.count
                addedFonts.append((font, package.font(style: base) ?? CellFont()))
                fontCache[font] = fontId
            }
            let key = "\(base ?? 0):font\(fontId)"
            if let s = cache[key] { return s }
            var x = xf(base)
            if x.range(of: #"fontId="\d+""#, options: .regularExpression) != nil {
                x = x.replacingOccurrences(of: #"fontId="\d+""#, with: "fontId=\"\(fontId)\"", options: .regularExpression)
            } else {
                x = x.replacingOccurrences(of: #"<([\w]+:)?xf\b"#, with: "$0 fontId=\"\(fontId)\"", options: .regularExpression)
            }
            if x.contains("applyFont=") {
                x = x.replacingOccurrences(of: #"applyFont="[^"]*""#, with: "applyFont=\"1\"", options: .regularExpression)
            } else {
                x = x.replacingOccurrences(of: #"<([\w]+:)?xf\b"#, with: "$0 applyFont=\"1\"", options: .regularExpression)
            }
            let index = package.styleXfs.count + added.count
            added.append(x)
            cache[key] = index
            return index
        }

        mutating func style(base: Int?, numFmt: Int) -> Int? {
            guard !package.styleXfs.isEmpty else { return base }
            let key = "\(base ?? 0):\(numFmt)"
            if let s = cache[key] { return s }
            var xf = self.xf(base)
            if xf.range(of: #"numFmtId="\d+""#, options: .regularExpression) != nil {
                xf = xf.replacingOccurrences(of: #"numFmtId="\d+""#, with: "numFmtId=\"\(numFmt)\"", options: .regularExpression)
            } else {
                xf = xf.replacingOccurrences(of: #"<([\w]+:)?xf\b"#, with: "$0 numFmtId=\"\(numFmt)\"", options: .regularExpression)
            }
            if !xf.contains("applyNumberFormat") {
                xf = xf.replacingOccurrences(of: #"<([\w]+:)?xf\b"#, with: "$0 applyNumberFormat=\"1\"", options: .regularExpression)
            }
            let index = package.styleXfs.count + added.count
            added.append(xf)
            cache[key] = index
            return index
        }

        func patch(_ styles: String) -> String {
            var out = styles
            if !addedFonts.isEmpty, let close = out.range(of: #"</([\w]+:)?fonts>"#, options: .regularExpression) {
                let p = String(out[close].dropFirst(2).dropLast("fonts>".count))
                out.insert(contentsOf: addedFonts.map { $0.font.xml(base: $0.base, prefix: p) }.joined(), at: close.lowerBound)
                let total = package.fonts.count + addedFonts.count
                if let open = out.range(of: #"<([\w]+:)?fonts count="\d+""#, options: .regularExpression) {
                    let head = String(out[open]).replacingOccurrences(of: #"count="\d+""#, with: "count=\"\(total)\"", options: .regularExpression)
                    out.replaceSubrange(open, with: head)
                }
            }
            guard !added.isEmpty, let close = out.range(of: #"</([\w]+:)?cellXfs>"#, options: .regularExpression) else { return out }
            out.insert(contentsOf: added.joined(), at: close.lowerBound)
            let total = package.styleXfs.count + added.count
            if let open = out.range(of: #"<([\w]+:)?cellXfs count="\d+""#, options: .regularExpression) {
                let head = String(out[open]).replacingOccurrences(of: #"count="\d+""#, with: "count=\"\(total)\"", options: .regularExpression)
                out.replaceSubrange(open, with: head)
            }
            return out
        }
    }

    // MARK: Blank workbook

    static func sheetName(_ name: String, taken: Set<String>) -> String {
        var clean = String(name.map { "[]:*?/\\".contains($0) ? "_" : $0 }.prefix(31))
        clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
        if clean.isEmpty { clean = "Sheet" }
        var candidate = clean
        var n = 2
        while taken.contains(candidate.lowercased()) {
            let suffix = " \(n)"
            candidate = String(clean.prefix(31 - suffix.count)) + suffix
            n += 1
        }
        return candidate
    }

    static func blankPackage(sheetNames: [String]) -> Data {
        let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        var names: [String] = []
        var taken = Set<String>()
        for n in sheetNames {
            let clean = sheetName(n, taken: taken)
            names.append(clean)
            taken.insert(clean.lowercased())
        }

        var types = header + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
        types += "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
        types += "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
        types += "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
        types += "<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
        for i in names.indices {
            types += "<Override PartName=\"/xl/worksheets/sheet\(i + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }
        types += "</Types>"

        let rootRels = header + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + "<Relationship Id=\"rId1\" Type=\"\(relNS)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"

        var workbook = header + "<workbook xmlns=\"\(mainNS)\" xmlns:r=\"\(relNS)\"><bookViews><workbookView/></bookViews><sheets>"
        var rels = header + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for (i, name) in names.enumerated() {
            workbook += "<sheet name=\"\(XMLScanner.escape(name, attribute: true))\" sheetId=\"\(i + 1)\" r:id=\"rId\(i + 1)\"/>"
            rels += "<Relationship Id=\"rId\(i + 1)\" Type=\"\(relNS)/worksheet\" Target=\"worksheets/sheet\(i + 1).xml\"/>"
        }
        workbook += "</sheets></workbook>"
        rels += "<Relationship Id=\"rId\(names.count + 1)\" Type=\"\(relNS)/styles\" Target=\"styles.xml\"/></Relationships>"

        let styles = header + "<styleSheet xmlns=\"\(mainNS)\">"
            + "<fonts count=\"1\"><font><sz val=\"11\"/><name val=\"Calibri\"/><family val=\"2\"/></font></fonts>"
            + "<fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills>"
            + "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"
            + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
            + "<cellXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/></cellXfs>"
            + "<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles>"
            + "</styleSheet>"

        let sheet = header + "<worksheet xmlns=\"\(mainNS)\" xmlns:r=\"\(relNS)\"><dimension ref=\"A1\"/>"
            + "<sheetViews><sheetView workbookViewId=\"0\"/></sheetViews><sheetFormatPr defaultRowHeight=\"15\"/>"
            + "<sheetData/><pageMargins left=\"0.7\" right=\"0.7\" top=\"0.75\" bottom=\"0.75\" header=\"0.3\" footer=\"0.3\"/></worksheet>"

        var entries = [
            ZipEntry(name: "[Content_Types].xml", data: Data(types.utf8)),
            ZipEntry(name: "_rels/.rels", data: Data(rootRels.utf8)),
            ZipEntry(name: "xl/workbook.xml", data: Data(workbook.utf8)),
            ZipEntry(name: "xl/_rels/workbook.xml.rels", data: Data(rels.utf8)),
            ZipEntry(name: "xl/styles.xml", data: Data(styles.utf8)),
        ]
        for i in names.indices {
            entries.append(ZipEntry(name: "xl/worksheets/sheet\(i + 1).xml", data: Data(sheet.utf8)))
        }
        return Zip.write(entries)
    }
}
