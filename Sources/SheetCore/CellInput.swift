import Foundation

/// Turns what someone typed into a value.
public enum CellInput {
    public enum Parsed: Equatable {
        case empty
        case formula(String)  // body without "="
        case number(Double)
        case date(Double)  // serial day number
        case percent(Double)
        case bool(Bool)
        case text(String)
    }

    /// `rich` turns on spreadsheet-style typing (dates, "12%", "$1,200", TRUE, a leading ' for literal text),
    /// which an .xlsx stores as typed values. Plain CSV keeps text as text, apart from numbers and formulas.
    public static func parse(_ s: String, rich: Bool) -> Parsed {
        if s.isEmpty { return .empty }
        if s.hasPrefix("="), s.count > 1 { return .formula(String(s.dropFirst())) }
        if rich, s.hasPrefix("'") { return .text(String(s.dropFirst())) }
        let t = s.trimmingCharacters(in: .whitespaces)
        if CSV.isPlainNumber(t), let n = Double(t) { return .number(n) }
        guard rich else { return .text(s) }
        let upper = t.uppercased()
        if upper == "TRUE" { return .bool(true) }
        if upper == "FALSE" { return .bool(false) }
        if t.hasSuffix("%"), let n = parseNumber(String(t.dropLast())) { return .percent(n / 100) }
        if let n = parseNumber(t) { return .number(n) }
        if let d = parseDate(t) { return .date(d) }
        return .text(s)
    }

    /// A CSV field that reads as a number though it isn't written as a plain one: "$1,200", "45%", "2026-11-27".
    /// The field itself stays exactly as typed; this only lets it sum, sort and line up like a number.
    public static func looseNumber(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasSuffix("%"), let n = parseNumber(String(t.dropLast())) { return n / 100 }
        return parseNumber(t) ?? parseDate(t)
    }

    /// How a plain CSV number is shown: decimals get thousands separators ("1234567.5" as "1,234,567.5").
    /// Whole numbers stay as typed, since they're as often years, IDs or ZIP codes as amounts.
    public static func readable(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t == s, CSV.isPlainNumber(t), !t.contains("e"), !t.contains("E"),
              let dot = t.firstIndex(of: ".") else { return s }
        var sign = ""
        var whole = t[..<dot]
        if let f = whole.first, f == "-" || f == "+" { sign = String(f); whole = whole.dropFirst() }
        guard whole.count > 3, !whole.hasPrefix("0") else { return s }
        var out = ""
        for (i, ch) in whole.enumerated() {
            if i > 0 && (whole.count - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return sign + out + String(t[dot...])
    }

    /// "1,234.5", "$12", "-3", "(4)" style numbers.
    public static func parseNumber(_ s: String) -> Double? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        if CSV.isPlainNumber(t) { return Double(t) }
        var negative = false
        if t.hasPrefix("(") && t.hasSuffix(")") { negative = true; t = String(t.dropFirst().dropLast()) }
        if t.hasPrefix("-") { negative.toggle(); t.removeFirst() }
        for symbol in ["$", "€", "£", "¥"] where t.hasPrefix(symbol) { t.removeFirst(); break }
        if t.hasPrefix("-") { negative.toggle(); t.removeFirst() }
        if t.contains(",") {
            // Commas only as thousands separators: 1,234 or 12,345,678.9
            let parts = t.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            let groups = parts[0].split(separator: ",", omittingEmptySubsequences: false)
            guard groups.count > 1, let first = groups.first, (1...3).contains(first.count),
                  groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
            t = groups.joined() + (parts.count > 1 ? "." + parts[1] : "")
        }
        guard CSV.isPlainNumber(t), let n = Double(t) else { return nil }
        return negative ? -n : n
    }

    /// "2026-11-27", "2026-11-27 14:30", "2026-11-27 14:30:05" to a serial day number.
    public static func parseDate(_ s: String) -> Double? {
        let parts = s.split(separator: " ", omittingEmptySubsequences: true)
        guard (1...2).contains(parts.count) else { return nil }
        let ymd = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard ymd.count == 3, ymd[0].count == 4, let y = Int(ymd[0]), let m = Int(ymd[1]), let d = Int(ymd[2]),
              (1...12).contains(m), (1...31).contains(d), y >= 1900 else { return nil }
        var serial = NumberFormat.serial(year: y, month: m, day: d)
        if parts.count == 2 {
            let hms = parts[1].split(separator: ":")
            guard (2...3).contains(hms.count), let h = Int(hms[0]), let mi = Int(hms[1]), (0..<24).contains(h), (0..<60).contains(mi) else {
                return nil
            }
            let sec = hms.count == 3 ? Int(hms[2]) ?? 0 : 0
            serial += Double(h * 3600 + mi * 60 + sec) / 86400
        }
        return serial
    }

    /// How a date serial is shown for editing.
    public static func dateInput(_ serial: Double, date1904: Bool) -> String {
        guard serial >= 0, serial < NumberFormat.maxSerial(date1904: date1904) else { return NumberFormat.general(serial) }
        let p = NumberFormat.dateParts(serial, date1904: date1904)
        func pad(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }
        var s = "\(p.year)-\(pad(p.month))-\(pad(p.day))"
        if serial != floor(serial) {
            s += " \(pad(p.hour)):\(pad(p.minute))"
            if p.second != 0 { s += ":\(pad(p.second))" }
        }
        return s
    }
}
