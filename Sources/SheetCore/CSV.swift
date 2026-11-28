import Foundation

/// How a delimited text file was written, so saving it changes only the cells that were edited.
public struct CSVFormat: Equatable {
    public enum Quoting: Equatable {
        case minimal  // only fields that need it
        case all  // every field
        case nonNumeric  // every field that isn't a number
    }

    public enum TextEncoding: Equatable {
        case utf8, utf16LE, utf16BE, windows1252
    }

    public var delimiter: UInt8 = 44  // ","
    public var lineEnding = "\n"
    public var hasBOM = false
    public var encoding: TextEncoding = .utf8
    public var quoting: Quoting = .minimal
    public var quoteEmptyFields = false
    public var trailingNewline = true
    /// Whether every row had the same number of fields. Rectangular files stay rectangular when saved.
    public var rectangular = true

    public init() {}

    public static let tab: CSVFormat = {
        var f = CSVFormat()
        f.delimiter = 9
        return f
    }()
}

public enum CSV {
    /// Cells for text pasted from another app. Only tabs split columns, as in other spreadsheets, so a
    /// value such as "Smith, John" or "1,234.56" stays in one cell.
    public static func pastedBlock(_ text: String) -> [[String]] {
        let (rows, _) = parse(Data(text.utf8), delimiter: 9)
        return rows.isEmpty ? [[text]] : rows
    }

    /// Reads delimited text. `delimiter` forces one (for .tsv); otherwise it's detected from the first lines.
    public static func parse(_ data: Data, delimiter forced: UInt8? = nil) -> (rows: [[String]], format: CSVFormat) {
        let r = parseKeepingText(data, delimiter: forced)
        return (r.rows, r.format)
    }

    /// Also returns each row's original text, so unedited rows can be written back exactly as they were.
    static func parseKeepingText(_ data: Data, delimiter forced: UInt8? = nil) -> (rows: [[String]], format: CSVFormat, text: [String]) {
        var format = CSVFormat()
        var bytes = [UInt8](data)

        // Encoding: byte-order marks first, then UTF-8 if it's valid, else Windows-1252 (what Excel writes on
        // a Western Windows machine). Everything becomes UTF-8 bytes before parsing.
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            format.hasBOM = true
            bytes.removeFirst(3)
        } else if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            format.hasBOM = true
            format.encoding = bytes[0] == 0xFF ? .utf16LE : .utf16BE
            let text = String(data: data, encoding: .utf16) ?? ""
            bytes = Array(text.utf8)
        }
        if format.encoding == .utf8 && String(validatingUTF8Bytes: bytes) == nil {
            format.encoding = .windows1252
            bytes = Array(Windows1252.decode(bytes).utf8)
        }

        format.delimiter = forced ?? sniffDelimiter(bytes)
        let d = format.delimiter

        var rows: [[String]] = []
        var texts: [String] = []
        var rowStart = 0
        var row: [String] = []
        var field = [UInt8]()
        var inQuotes = false
        var fieldWasQuoted = false
        var lineEndingFound = false
        var quotedText = 0, quotedNumber = 0, plainText = 0, plainNumber = 0, quotedEmpty = 0, plainEmpty = 0

        func endField() {
            let s = String(decoding: field, as: UTF8.self)
            let numeric = isPlainNumber(s)
            if s.isEmpty {
                if fieldWasQuoted { quotedEmpty += 1 } else { plainEmpty += 1 }
            } else if fieldWasQuoted {
                if numeric { quotedNumber += 1 } else { quotedText += 1 }
            } else {
                if numeric { plainNumber += 1 } else { plainText += 1 }
            }
            row.append(s)
            field.removeAll(keepingCapacity: true)
            fieldWasQuoted = false
        }

        var i = 0
        let n = bytes.count
        while i < n {
            let c = bytes[i]
            if inQuotes {
                if c == 34 {
                    if i + 1 < n && bytes[i + 1] == 34 {
                        field.append(34)
                        i += 2
                        continue
                    }
                    inQuotes = false
                } else {
                    field.append(c)
                }
                i += 1
                continue
            }
            if c == 34 && field.isEmpty && !fieldWasQuoted {
                inQuotes = true
                fieldWasQuoted = true
            } else if c == d {
                endField()
            } else if c == 10 || c == 13 {
                if !lineEndingFound {
                    format.lineEnding = c == 13 ? (i + 1 < n && bytes[i + 1] == 10 ? "\r\n" : "\r") : "\n"
                    lineEndingFound = true
                }
                let rowEnd = i
                if c == 13 && i + 1 < n && bytes[i + 1] == 10 { i += 1 }
                endField()
                rows.append(row)
                texts.append(String(decoding: bytes[rowStart..<rowEnd], as: UTF8.self))
                rowStart = i + 1
                row = []
            } else {
                field.append(c)
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty || fieldWasQuoted {
            endField()
            rows.append(row)
            texts.append(String(decoding: bytes[rowStart..<n], as: UTF8.self))
            format.trailingNewline = false
        } else {
            format.trailingNewline = !rows.isEmpty
        }

        if quotedText + quotedNumber > 0 {
            if plainText + plainNumber == 0 {
                format.quoting = .all
            } else if plainText == 0 && quotedNumber == 0 {
                format.quoting = .nonNumeric
            }
        }
        format.quoteEmptyFields = format.quoting != .minimal && quotedEmpty > 0 && plainEmpty == 0
        if let first = rows.first?.count {
            format.rectangular = rows.allSatisfy { $0.count == first }
        }
        return (rows, format, texts)
    }

    /// `original` holds a row's text as read, used verbatim for rows that weren't edited.
    public static func write(_ rows: [[String]], format: CSVFormat, original: [String?] = []) -> Data {
        let d = format.delimiter
        var width = 0
        if format.rectangular { width = rows.map(\.count).max() ?? 0 }
        var out = [UInt8]()
        let eol = Array(format.lineEnding.utf8)

        for (index, row) in rows.enumerated() {
            if index < original.count, let text = original[index] {
                out.append(contentsOf: Array(text.utf8))
                if index < rows.count - 1 || format.trailingNewline { out.append(contentsOf: eol) }
                continue
            }
            let count = max(row.count, width)
            for c in 0..<count {
                if c > 0 { out.append(d) }
                let value = c < row.count ? row[c] : ""
                let u = Array(value.utf8)
                let needs = u.contains(where: { $0 == d || $0 == 34 || $0 == 10 || $0 == 13 })
                var quote = needs
                switch format.quoting {
                case .minimal: break
                case .all: quote = needs || !u.isEmpty || format.quoteEmptyFields
                case .nonNumeric: quote = needs || (!u.isEmpty && !isPlainNumber(value)) || (u.isEmpty && format.quoteEmptyFields)
                }
                if quote {
                    out.append(34)
                    for b in u {
                        out.append(b)
                        if b == 34 { out.append(34) }
                    }
                    out.append(34)
                } else {
                    out.append(contentsOf: u)
                }
            }
            if index < rows.count - 1 || format.trailingNewline { out.append(contentsOf: eol) }
        }

        switch format.encoding {
        case .utf8:
            return Data((format.hasBOM ? [0xEF, 0xBB, 0xBF] : []) + out)
        case .windows1252:
            return Windows1252.encode(String(decoding: out, as: UTF8.self)) ?? Data(out)
        case .utf16LE, .utf16BE:
            let text = String(decoding: out, as: UTF8.self)
            let body = text.data(using: format.encoding == .utf16LE ? .utf16LittleEndian : .utf16BigEndian) ?? Data()
            let bom: [UInt8] = format.encoding == .utf16LE ? [0xFF, 0xFE] : [0xFE, 0xFF]
            return Data(bom) + body
        }
    }

    /// Picks the delimiter that splits the first lines most consistently.
    static func sniffDelimiter(_ bytes: [UInt8]) -> UInt8 {
        let candidates: [UInt8] = [44, 9, 59, 124]  // , tab ; |
        var counts = [[Int]](repeating: [], count: candidates.count)
        var current = [Int](repeating: 0, count: candidates.count)
        var inQuotes = false
        var lines = 0
        var i = 0
        while i < bytes.count && lines < 50 {
            let c = bytes[i]
            if c == 34 { inQuotes.toggle() }
            if !inQuotes {
                if c == 10 || c == 13 {
                    if c == 13 && i + 1 < bytes.count && bytes[i + 1] == 10 { i += 1 }
                    for k in 0..<candidates.count { counts[k].append(current[k]) }
                    current = [Int](repeating: 0, count: candidates.count)
                    lines += 1
                } else if let k = candidates.firstIndex(of: c) {
                    current[k] += 1
                }
            }
            i += 1
        }
        if current.contains(where: { $0 > 0 }) {
            for k in 0..<candidates.count { counts[k].append(current[k]) }
        }
        var best: UInt8 = 44
        var bestScore = 0
        for (k, list) in counts.enumerated() {
            guard let minCount = list.min(), let maxCount = list.max(), maxCount > 0 else { continue }
            // Consistent counts score high; a delimiter missing from some lines scores by its minimum.
            let score = minCount > 0 ? minCount * 1000 + (minCount == maxCount ? 500 : 0) : maxCount
            if score > bestScore {
                bestScore = score
                best = candidates[k]
            }
        }
        return best
    }

    static func isPlainNumber(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        var seenDigit = false, seenDot = false, seenE = false
        var prev: UInt8 = 0
        for (i, c) in s.utf8.enumerated() {
            switch c {
            case 48...57: seenDigit = true
            case 46: if seenDot || seenE { return false }; seenDot = true
            case 43, 45: if !(i == 0 || prev == 101 || prev == 69) { return false }
            case 101, 69: if seenE || !seenDigit { return false }; seenE = true
            default: return false
            }
            prev = c
        }
        return seenDigit && prev != 101 && prev != 69 && prev != 43 && prev != 45
    }
}

extension String {
    init?(validatingUTF8Bytes bytes: [UInt8]) {
        var iterator = bytes.makeIterator()
        var decoder = UTF8()
        loop: while true {
            switch decoder.decode(&iterator) {
            case .scalarValue: continue
            case .emptyInput: break loop
            case .error: return nil
            }
        }
        self = String(decoding: bytes, as: UTF8.self)
    }
}

/// Windows-1252 by hand, since Foundation on Linux doesn't provide it.
enum Windows1252 {
    static let high: [UInt32] = [0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039,
                                 0x0152, 0x8D, 0x017D, 0x8F, 0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
                                 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178]

    static func decode(_ bytes: [UInt8]) -> String {
        var s = String.UnicodeScalarView()
        for b in bytes {
            let v = b >= 0x80 && b < 0xA0 ? high[Int(b - 0x80)] : UInt32(b)
            s.append(UnicodeScalar(v)!)
        }
        return String(s)
    }

    /// nil if the text has a character Windows-1252 can't hold.
    static func encode(_ text: String) -> Data? {
        var out = [UInt8]()
        for u in text.unicodeScalars {
            if u.value < 0x80 || (u.value >= 0xA0 && u.value <= 0xFF) {
                out.append(UInt8(u.value))
            } else if let i = high.firstIndex(of: u.value) {
                out.append(UInt8(0x80 + i))
            } else {
                return nil
            }
        }
        return Data(out)
    }
}
