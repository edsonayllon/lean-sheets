import Foundation

/// Reads an old Excel workbook (.xls, the binary format Excel 97 to 2003 saved) into a workbook. Like `ODS`,
/// it's a one-way conversion and the original is never written to. What comes across is what each cell shows:
/// numbers, text, dates, and for a formula the result it last had. The formulas themselves, which the file
/// keeps as compiled tokens, don't yet, and neither do formatting or charts.
public enum XLS {
    public enum Failure: Error, CustomStringConvertible {
        case notAWorkbook
        case tooOld
        case protected

        public var description: String {
            switch self {
            case .notAWorkbook: return "The file isn't an Excel workbook Lean Sheets can read."
            case .tooOld: return "The workbook was saved by a version of Excel from before 1997, which Lean Sheets can't read."
            case .protected: return "The workbook is protected with a password."
            }
        }
    }

    public static func read(_ data: Data) throws -> Workbook {
        let stream = try CompoundFile([UInt8](data)).stream(named: ["Workbook", "Book"])
        let records = Records(stream)
        guard let first = records.at(0), first.id == 0x0809, first.data.count >= 4 else { throw Failure.notAWorkbook }
        guard u16(first.data, 0) == 0x0600 else { throw Failure.tooOld }

        // The workbook's own part: the shared strings, the number formats and where each sheet starts.
        var strings: [String] = []
        var date1904 = false
        var formatOfXF: [Int] = []
        var customFormats: [Int: String] = [:]
        var bound: [(name: String, offset: Int)] = []
        var position = 0
        while let record = records.at(position) {
            position = record.next
            switch record.id {
            case 0x000A: position = Int.max  // end of the workbook's part
            case 0x002F: throw Failure.protected
            case 0x0022: date1904 = record.data.count >= 2 && u16(record.data, 0) == 1
            case 0x00E0: if record.data.count >= 4 { formatOfXF.append(u16(record.data, 2)) }
            case 0x041E:
                if record.data.count >= 5 { customFormats[u16(record.data, 0)] = string(record.data, at: 2, countBytes: 2).text }
            case 0x0085:
                // A worksheet (type 0); chart and macro sheets hold no cells.
                if record.data.count >= 8, record.data[5] == 0 {
                    bound.append((string(record.data, at: 6, countBytes: 1).text, Int(u32(record.data, 0))))
                }
            case 0x00FC:
                // The table can run on through CONTINUE records.
                var parts = [record.data]
                var after = record.next
                while let more = records.at(after), more.id == 0x003C { parts.append(more.data); after = more.next }
                strings = sharedStrings(parts)
                position = after
            default: break
            }
            if position == Int.max { break }
        }
        guard !bound.isEmpty else { throw Failure.notAWorkbook }

        func isDate(_ xf: Int) -> Bool {
            guard formatOfXF.indices.contains(xf) else { return false }
            let format = formatOfXF[xf]
            if let custom = customFormats[format] { return looksLikeDate(custom) }
            return (14...22).contains(format) || (27...36).contains(format) || (45...47).contains(format) || (50...58).contains(format)
        }
        func isPercent(_ xf: Int) -> Bool {
            guard formatOfXF.indices.contains(xf) else { return false }
            let format = formatOfXF[xf]
            return customFormats[format].map { $0.contains("%") } ?? (format == 9 || format == 10)
        }
        func number(_ n: Double, xf: Int) -> String {
            if isDate(xf), n >= 1 { return CellInput.dateInput(n.rounded(.down), date1904: date1904) }
            if isPercent(xf) { return ODS.number((n * 100 * 1e9).rounded() / 1e9) + "%" }
            return ODS.number(n)
        }

        let book = Workbook(sheets: ODS.sheets(named: bound.map(\.name)), format: .xlsx)
        for (index, sheet) in bound.enumerated() {
            var inputs: [CellAddress: String] = [:]
            var pendingString: CellAddress?  // a formula whose text result is in the STRING record that follows
            var position = sheet.offset
            guard let start = records.at(position), start.id == 0x0809 else { continue }
            position = start.next
            while let record = records.at(position), record.id != 0x000A {
                position = record.next
                let d = record.data
                guard d.count >= 6 else { continue }
                let cell = CellAddress(row: u16(d, 0), col: u16(d, 2))
                let xf = u16(d, 4)
                switch record.id {
                case 0x00FD where d.count >= 10:  // a shared string
                    let i = Int(u32(d, 6))
                    if strings.indices.contains(i) { inputs[cell] = ODS.textInput(strings[i]) }
                case 0x0203 where d.count >= 14:  // a number
                    inputs[cell] = number(f64(d, 6), xf: xf)
                case 0x027E where d.count >= 10:  // a number packed into four bytes
                    inputs[cell] = number(rk(u32(d, 6)), xf: xf)
                case 0x00BD:  // a row of packed numbers: first column, then (format, number) pairs, then last column
                    var offset = 4, col = u16(d, 2)
                    while offset + 6 <= d.count - 2 {
                        inputs[CellAddress(row: cell.row, col: col)] = number(rk(u32(d, offset + 2)), xf: u16(d, offset))
                        offset += 6
                        col += 1
                    }
                case 0x0006 where d.count >= 14:  // a formula: only what it last showed comes across
                    if d[12] == 0xFF, d[13] == 0xFF {
                        switch d[6] {
                        case 0: pendingString = cell
                        case 1: inputs[cell] = d[8] != 0 ? "TRUE" : "FALSE"
                        case 2: inputs[cell] = ODS.textInput(errorText(d[8]))
                        default: break
                        }
                    } else {
                        inputs[cell] = number(f64(d, 6), xf: xf)
                    }
                case 0x0207:  // the text a formula showed
                    if let cell = pendingString { inputs[cell] = ODS.textInput(string(d, at: 0, countBytes: 2).text) }
                    pendingString = nil
                case 0x0205 where d.count >= 8:  // TRUE, FALSE or an error
                    inputs[cell] = d[7] != 0 ? ODS.textInput(errorText(d[6])) : (d[6] != 0 ? "TRUE" : "FALSE")
                case 0x0204 where d.count >= 9:  // text kept in the cell
                    inputs[cell] = ODS.textInput(string(d, at: 6, countBytes: 2).text)
                default: break
                }
            }
            let kept = inputs.filter { !$0.value.isEmpty && $0.key.row < 1_048_576 && $0.key.col < 16_384 }
            if !kept.isEmpty { book.setInputs(sheet: index, kept) }
        }
        return book
    }

    // MARK: Records

    struct Record {
        var id: Int
        var data: ArraySlice<UInt8>
        var next: Int
    }

    /// The workbook stream as records: two bytes of kind, two of length, then that many bytes.
    struct Records {
        let bytes: [UInt8]
        init(_ bytes: [UInt8]) { self.bytes = bytes }

        func at(_ position: Int) -> Record? {
            guard position >= 0, position + 4 <= bytes.count else { return nil }
            let length = Int(bytes[position + 2]) | Int(bytes[position + 3]) << 8
            let end = position + 4 + length
            guard end <= bytes.count else { return nil }
            return Record(id: Int(bytes[position]) | Int(bytes[position + 1]) << 8, data: ArraySlice(Array(bytes[(position + 4)..<end])), next: end)  // copied, so its indices start at 0
        }
    }

    static func u16(_ d: ArraySlice<UInt8>, _ offset: Int) -> Int {
        let i = d.startIndex + offset
        return Int(d[i]) | Int(d[i + 1]) << 8
    }

    static func u32(_ d: ArraySlice<UInt8>, _ offset: Int) -> UInt32 {
        let i = d.startIndex + offset
        return UInt32(d[i]) | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2]) << 16 | UInt32(d[i + 3]) << 24
    }

    static func f64(_ d: ArraySlice<UInt8>, _ offset: Int) -> Double {
        Double(bitPattern: UInt64(u32(d, offset)) | UInt64(u32(d, offset + 4)) << 32)
    }

    /// A number packed into 30 bits: an integer or the top of a double, either one optionally divided by 100.
    static func rk(_ packed: UInt32) -> Double {
        let value = packed & 2 != 0 ? Double(Int32(bitPattern: packed) >> 2) : Double(bitPattern: UInt64(packed & 0xFFFF_FFFC) << 32)
        return packed & 1 != 0 ? value / 100 : value
    }

    static func errorText(_ code: UInt8) -> String {
        switch code {
        case 0x00: return "#NULL!"
        case 0x07: return "#DIV/0!"
        case 0x0F: return "#VALUE!"
        case 0x17: return "#REF!"
        case 0x1D: return "#NAME?"
        case 0x24: return "#NUM!"
        default: return "#N/A"
        }
    }

    /// Whether a number format shows a date or a time: it has a d, m, y, h or s outside quotes and brackets.
    static func looksLikeDate(_ format: String) -> Bool {
        var quoted = false, bracketed = false
        var previous: Character = " "
        for c in format.lowercased() {
            defer { previous = c }
            if previous == "\\" { continue }
            if c == "\"" { quoted.toggle(); continue }
            if quoted { continue }
            if c == "[" { bracketed = true; continue }
            if c == "]" { bracketed = false; continue }
            if !bracketed, "dmyhs".contains(c) { return true }
        }
        return false
    }

    /// A string with its length up front (in one or two bytes), then a byte saying whether its characters are
    /// one byte each or two.
    static func string(_ d: ArraySlice<UInt8>, at offset: Int, countBytes: Int) -> (text: String, end: Int) {
        guard d.count >= offset + countBytes + 1 else { return ("", d.count) }
        let count = countBytes == 1 ? Int(d[d.startIndex + offset]) : u16(d, offset)
        let flags = d[d.startIndex + offset + countBytes]
        var position = offset + countBytes + 1
        let wide = flags & 1 != 0
        if flags & 8 != 0 { position += 2 }  // formatting runs
        if flags & 4 != 0 { position += 4 }  // phonetic text
        var units: [UInt16] = []
        for _ in 0..<count {
            guard position + (wide ? 2 : 1) <= d.count else { break }
            units.append(wide ? UInt16(u16(d, position)) : UInt16(d[d.startIndex + position]))
            position += wide ? 2 : 1
        }
        return (String(decoding: units, as: UTF16.self), position)
    }

    /// The shared string table, whose strings can run from one record into the next. Where a string's
    /// characters do, the next record starts with a byte saying how wide the rest of them are.
    static func sharedStrings(_ parts: [ArraySlice<UInt8>]) -> [String] {
        var part = 0, offset = 8  // past the two counts
        func available() -> Int { part < parts.count ? parts[part].count - offset : 0 }
        func advance() -> Bool {
            while part < parts.count, available() <= 0 { part += 1; offset = 0 }
            return part < parts.count
        }
        func byte() -> UInt8? {
            guard advance() else { return nil }
            defer { offset += 1 }
            return parts[part][parts[part].startIndex + offset]
        }
        func skip(_ count: Int) {
            var left = count
            while left > 0, advance() {
                let step = min(left, available())
                offset += step
                left -= step
            }
        }
        guard let first = parts.first, first.count >= 8 else { return [] }
        let total = Int(u32(first, 4))
        var strings: [String] = []
        strings.reserveCapacity(min(total, 1_000_000))
        while strings.count < total {
            guard let low = byte(), let high = byte(), let flags = byte() else { break }
            let count = Int(low) | Int(high) << 8
            var wide = flags & 1 != 0
            var runs = 0, extra = 0
            if flags & 8 != 0 { guard let a = byte(), let b = byte() else { break }; runs = Int(a) | Int(b) << 8 }
            if flags & 4 != 0 {
                guard let a = byte(), let b = byte(), let c = byte(), let d = byte() else { break }
                extra = Int(a) | Int(b) << 8 | Int(c) << 16 | Int(d) << 24
            }
            var units: [UInt16] = []
            units.reserveCapacity(count)
            while units.count < count {
                if available() <= 0 {
                    // The characters carry on in the next record, which says again how wide they are.
                    part += 1
                    offset = 0
                    guard part < parts.count, let again = byte() else { break }
                    wide = again & 1 != 0
                }
                if wide {
                    guard available() >= 2, let a = byte(), let b = byte() else { break }
                    units.append(UInt16(a) | UInt16(b) << 8)
                } else {
                    guard let a = byte() else { break }
                    units.append(UInt16(a))
                }
            }
            skip(runs * 4 + extra)
            strings.append(String(decoding: units, as: UTF16.self))
        }
        return strings
    }

    // MARK: The container

    /// The file an .xls is kept in: a small file system of sectors, with the workbook as one stream in it.
    struct CompoundFile {
        let bytes: [UInt8]
        let sectorSize: Int
        var fat: [UInt32] = []
        var miniFat: [UInt32] = []
        var miniStream: [UInt8] = []
        var entries: [(name: String, type: UInt8, start: UInt32, size: Int)] = []
        static let endOfChain: UInt32 = 0xFFFF_FFFE
        static let cutoff = 4096

        init(_ bytes: [UInt8]) throws {
            self.bytes = bytes
            guard bytes.count >= 512, Array(bytes[0..<8]) == [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] else { throw Failure.notAWorkbook }
            let shift = Int(bytes[0x1E]) | Int(bytes[0x1F]) << 8
            guard shift == 9 || shift == 12 else { throw Failure.notAWorkbook }
            sectorSize = 1 << shift

            // The list of sectors that hold the allocation table: 109 in the header, the rest chained.
            var tableSectors: [UInt32] = []
            for i in 0..<109 { tableSectors.append(word(0x4C + i * 4)) }
            var next = word(0x44)
            var guardCount = 0
            while next < 0xFFFF_FFFA, guardCount < 10_000 {
                let base = offset(of: next)
                guard base + sectorSize <= bytes.count else { break }
                for i in 0..<(sectorSize / 4 - 1) { tableSectors.append(word(base + i * 4)) }
                next = word(base + sectorSize - 4)
                guardCount += 1
            }
            for sector in tableSectors where sector < 0xFFFF_FFFA {
                let base = offset(of: sector)
                guard base + sectorSize <= bytes.count else { continue }
                for i in 0..<(sectorSize / 4) { fat.append(word(base + i * 4)) }
            }

            let directory = chain(from: word(0x30), limit: nil)
            var position = 0
            while position + 128 <= directory.count {
                let entry = directory[position..<(position + 128)]
                let nameBytes = max(0, min(64, Int(entry[position + 0x40]) | Int(entry[position + 0x41]) << 8) - 2)
                var units: [UInt16] = []
                for i in stride(from: 0, to: nameBytes, by: 2) { units.append(UInt16(entry[position + i]) | UInt16(entry[position + i + 1]) << 8) }
                let start = XLS.u32(entry, 0x74), size = Int(XLS.u32(entry, 0x78))
                entries.append((String(decoding: units, as: UTF16.self), entry[position + 0x42], start, size))
                position += 128
            }
            guard let root = entries.first else { throw Failure.notAWorkbook }
            miniStream = chain(from: root.start, limit: root.size)
            let miniTable = chain(from: word(0x3C), limit: nil)
            for i in stride(from: 0, to: miniTable.count - 3, by: 4) {
                miniFat.append(UInt32(miniTable[i]) | UInt32(miniTable[i + 1]) << 8 | UInt32(miniTable[i + 2]) << 16 | UInt32(miniTable[i + 3]) << 24)
            }
        }

        func word(_ at: Int) -> UInt32 {
            guard at + 4 <= bytes.count else { return CompoundFile.endOfChain }
            return UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }

        func offset(of sector: UInt32) -> Int { (Int(sector) + 1) * sectorSize }

        /// The sectors of a chain, joined. A chain that loops or runs off the file ends where it goes wrong.
        func chain(from start: UInt32, limit: Int?) -> [UInt8] {
            var out: [UInt8] = []
            var sector = start
            var steps = 0
            while sector < 0xFFFF_FFFA, steps <= fat.count {
                let base = offset(of: sector)
                guard base < bytes.count else { break }
                out += bytes[base..<min(base + sectorSize, bytes.count)]
                guard Int(sector) < fat.count else { break }
                sector = fat[Int(sector)]
                steps += 1
            }
            if let limit, out.count > limit { out.removeSubrange(limit...) }
            return out
        }

        func stream(named names: [String]) throws -> [UInt8] {
            for name in names {
                guard let entry = entries.first(where: { $0.type == 2 && $0.name == name }) else { continue }
                if entry.size >= CompoundFile.cutoff { return chain(from: entry.start, limit: entry.size) }
                // A small stream lives in 64-byte pieces inside the root's stream.
                var out: [UInt8] = []
                var sector = entry.start
                var steps = 0
                while sector < 0xFFFF_FFFA, steps <= miniFat.count {
                    let base = Int(sector) * 64
                    guard base < miniStream.count else { break }
                    out += miniStream[base..<min(base + 64, miniStream.count)]
                    guard Int(sector) < miniFat.count else { break }
                    sector = miniFat[Int(sector)]
                    steps += 1
                }
                if out.count > entry.size { out.removeSubrange(entry.size...) }
                return out
            }
            throw Failure.notAWorkbook
        }
    }
}
