import Foundation

/// Renders numbers the way a spreadsheet's number format code says ("#,##0.00", "0%", "m/d/yyyy", ...).
/// Covers the formats people actually use; anything unusual falls back to General.
public enum NumberFormat {
    /// Excel's built-in format ids.
    public static let builtIn: [Int: String] = [
        0: "General", 1: "0", 2: "0.00", 3: "#,##0", 4: "#,##0.00",
        9: "0%", 10: "0.00%", 11: "0.00E+00", 12: "# ?/?", 13: "# ??/??",
        14: "yyyy-mm-dd", 15: "d-mmm-yy", 16: "d-mmm", 17: "mmm-yy",
        18: "h:mm AM/PM", 19: "h:mm:ss AM/PM", 20: "h:mm", 21: "h:mm:ss", 22: "yyyy-mm-dd h:mm",
        37: "#,##0 ;(#,##0)", 38: "#,##0 ;[Red](#,##0)", 39: "#,##0.00;(#,##0.00)", 40: "#,##0.00;[Red](#,##0.00)",
        45: "mm:ss", 46: "[h]:mm:ss", 47: "mmss.0", 48: "##0.0E+0", 49: "@",
    ]

    /// Up to ten significant digits, no trailing zeros: what a spreadsheet shows for a plain number.
    public static func general(_ n: Double) -> String {
        if n.isNaN { return "#NUM!" }
        if n.isInfinite { return "#DIV/0!" }
        if n == n.rounded() && abs(n) < 1e15 { return String(Int64(n)) }
        let a = abs(n)
        if a >= 1e11 || a < 1e-9 {
            var s = String(format: "%.5E", n)
            // 1.50000E+12 -> 1.5E+12
            if let e = s.firstIndex(of: "E") {
                var mantissa = String(s[..<e])
                if mantissa.contains(".") {
                    while mantissa.hasSuffix("0") { mantissa.removeLast() }
                    if mantissa.hasSuffix(".") { mantissa.removeLast() }
                }
                s = mantissa + s[e...]
            }
            return s
        }
        let digitsBefore = a >= 1 ? Int(log10(a)) + 1 : 0
        let decimals = max(0, min(15, 10 - digitsBefore))
        var s = String(format: "%.\(decimals)f", n)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        if s == "-0" { s = "0" }
        return s
    }

    public static func isDate(_ code: String) -> Bool {
        let stripped = stripLiterals(code).lowercased()
        if stripped.contains("general") { return false }
        return stripped.contains(where: { "ymdhs".contains($0) })
    }

    /// Formats `n` with `code`; `date1904` picks the workbook's date system.
    public static func format(_ n: Double, code: String, date1904: Bool = false) -> String {
        let sections = splitSections(code)
        guard let first = sections.first, !first.isEmpty, first.lowercased() != "general" else { return general(n) }
        var section = first
        var value = n
        var negativeHandled = false
        if sections.count >= 2 && n < 0 {
            section = sections[1]
            value = -n
            negativeHandled = true
        } else if sections.count >= 3 && n == 0 {
            section = sections[2]
        }
        // Drop [Red], [$-409] and the like, keeping currency symbols such as [$€-407].
        section = section.replacingOccurrences(of: #"\[\$([^\]-]*)-?[^\]]*\]"#, with: "\"$1\"", options: .regularExpression)
        section = section.replacingOccurrences(of: #"\[(?!h\]|m\]|s\])[^\]]*\]"#, with: "", options: [.regularExpression, .caseInsensitive])
        if section.lowercased() == "general" { return general(value) }
        if section == "@" { return general(n) }

        if isDate(section) {
            // Excel shows #### for a number outside its date range (before day 0 or after 9999-12-31).
            guard value >= 0, value < maxSerial(date1904: date1904) else { return "########" }
            return formatDate(value, section, date1904: date1904)
        }
        let text = formatNumber(value, section)
        if !negativeHandled && n < 0 && !text.hasPrefix("-") && value < 0 { return "-" + text }
        return text
    }

    // MARK: Numbers

    static func formatNumber(_ input: Double, _ section: String) -> String {
        // Split into literal text and the numeric pattern.
        var prefix = "", suffix = "", pattern = ""
        var inPattern = false, afterPattern = false
        var chars = Array(section)
        var i = 0
        func literal(_ s: String) { if afterPattern || inPattern { suffix += s; afterPattern = true; inPattern = false } else { prefix += s } }
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "\"":
                var s = ""
                i += 1
                while i < chars.count && chars[i] != "\"" { s.append(chars[i]); i += 1 }
                literal(s)
            case "\\":
                if i + 1 < chars.count { literal(String(chars[i + 1])); i += 1 }
            case "_":
                if i + 1 < chars.count { literal(" "); i += 1 }
            case "*":
                if i + 1 < chars.count { i += 1 }
            case "0", "#", "?", ".", ",", "E", "e", "+":
                if afterPattern && (c == "," || c == ".") { suffix.append(c); break }
                if (c == "E" || c == "e" || c == "+") && !inPattern { literal(String(c)); break }
                if !afterPattern { inPattern = true; pattern.append(c) } else { suffix.append(c) }
                if c == "E" || c == "e" {
                    // keep sign and exponent digits in the pattern
                    while i + 1 < chars.count && "+-0#".contains(chars[i + 1]) { i += 1; pattern.append(chars[i]) }
                }
            case "%":
                literal("%")
            case "-" where inPattern:
                literal("-")
            default:
                literal(String(c))
            }
            i += 1
        }
        chars = []

        var value = input
        let percents = (prefix + suffix).filter { $0 == "%" }.count
        for _ in 0..<percents { value *= 100 }

        if pattern.isEmpty { return prefix + suffix }

        if let e = pattern.firstIndex(where: { $0 == "E" || $0 == "e" }) {
            let mantissa = pattern[..<e]
            let decimals = mantissa.split(separator: ".", omittingEmptySubsequences: false).dropFirst().first?.count ?? 0
            var s = String(format: "%.\(decimals)E", value)
            if let ep = s.firstIndex(of: "E") {
                let expPart = s[s.index(after: ep)...]
                let sign = expPart.first == "-" ? "-" : "+"
                let digits = expPart.drop(while: { $0 == "+" || $0 == "-" })
                let trimmed = String(Int(digits) ?? 0)
                s = String(s[..<ep]) + "E" + sign + (trimmed.count < 2 ? "0" + trimmed : trimmed)
            }
            return prefix + s + suffix
        }

        // Trailing commas scale by thousands ("0.0,," shows millions).
        var core = pattern
        while core.hasSuffix(",") { core.removeLast(); value /= 1000 }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        let intPattern = String(parts[0])
        let fracPattern = parts.count > 1 ? String(parts[1]) : ""
        let grouping = intPattern.contains(",")
        let minFrac = fracPattern.filter { $0 == "0" }.count
        let maxFrac = fracPattern.filter { $0 == "0" || $0 == "#" || $0 == "?" }.count
        let minInt = intPattern.filter { $0 == "0" }.count

        let negative = value < 0
        let rounded = String(format: "%.\(maxFrac)f", abs(value))
        let pieces = rounded.split(separator: ".", omittingEmptySubsequences: false)
        var intDigits = String(pieces[0])
        var frac = pieces.count > 1 ? String(pieces[1]) : ""
        while frac.count > minFrac && frac.hasSuffix("0") { frac.removeLast() }
        if intDigits == "0" && minInt == 0 { intDigits = "" }
        while intDigits.count < minInt { intDigits = "0" + intDigits }
        if grouping && intDigits.count > 3 {
            var grouped = ""
            for (k, ch) in intDigits.reversed().enumerated() {
                if k > 0 && k % 3 == 0 { grouped.append(",") }
                grouped.append(ch)
            }
            intDigits = String(grouped.reversed())
        }
        var body = intDigits
        if !frac.isEmpty || (fracPattern.count > 0 && minFrac > 0) { body += "." + frac }
        let isZero = Double(rounded) == 0
        return (negative && !isZero ? "-" : "") + prefix + body + suffix
    }

    // MARK: Dates

    /// Converts a serial day number to its parts (1900 date system unless `date1904`).
    /// One past the last date serial Excel can show (9999-12-31 is 2958465).
    public static let maxSerial: Double = 2_958_466

    /// The same limit in the workbook's date system (1904 serials count from four years later).
    public static func maxSerial(date1904: Bool) -> Double { date1904 ? maxSerial - 1462 : maxSerial }

    public static func dateParts(_ serial: Double, date1904: Bool = false) -> (year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int, weekday: Int) {
        // Callers check the range first; this only keeps a stray value from trapping in the Int conversion.
        let serial = serial.isFinite ? Swift.min(Swift.max(serial, -maxSerial), maxSerial) : 0
        var days = Int(floor(serial))
        var secondsOfDay = Int(((serial - floor(serial)) * 86400).rounded())
        if secondsOfDay >= 86400 { secondsOfDay -= 86400; days += 1 }
        // Day 0 is 1899-12-31 (1900 system), and Excel's phantom 29 Feb 1900 is day 60.
        var julianDays: Int
        if date1904 {
            julianDays = days + 1461
        } else {
            julianDays = days
            if days >= 60 { julianDays -= 1 }
            if days == 60 { return (1900, 2, 29, secondsOfDay / 3600, secondsOfDay / 60 % 60, secondsOfDay % 60, 4) }
        }
        let (y, m, d) = civil(fromDays: julianDays)
        let weekday = ((julianDays % 7) + 7) % 7  // 0 = Sunday for 1899-12-31
        return (y, m, d, secondsOfDay / 3600, secondsOfDay / 60 % 60, secondsOfDay % 60, weekday)
    }

    /// Days since 1899-12-31 to (year, month, day).
    static func civil(fromDays d: Int) -> (Int, Int, Int) {
        // Shift to days since 1970-01-01, then use Howard Hinnant's algorithm.
        let z = d - 25568 + 719_468  // 1970-01-01 is 25568 real days after 1899-12-31
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return (month <= 2 ? y + 1 : y, month, day)
    }

    /// (year, month, day) to the 1900-system serial.
    public static func serial(year: Int, month: Int, day: Int) -> Double {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let daysSince1970 = era * 146_097 + doe - 719_468
        var serial = daysSince1970 + 25569
        if serial < 61 { serial -= 1 }  // before Excel's phantom leap day
        return Double(serial)
    }

    static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                             "October", "November", "December"]
    static let dayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    static func formatDate(_ serial: Double, _ section: String, date1904: Bool) -> String {
        let p = dateParts(serial, date1904: date1904)
        let chars = Array(section)
        let lower = section.lowercased()
        let twelveHour = lower.contains("am/pm") || lower.contains("a/p")

        // Tokenize so "m" can be told apart as month or minute.
        enum Token { case lit(String), y(Int), mo(Int), d(Int), h(Int), mi(Int), s(Int), ampm(Bool), elapsedH }
        var tokens: [Token] = []
        var i = 0
        func run(_ c: Character) -> Int {
            var n = 0
            while i + n < chars.count && chars[i + n].lowercased() == String(c) { n += 1 }
            return n
        }
        while i < chars.count {
            let c = chars[i]
            let lc = Character(c.lowercased())
            if c == "\"" {
                var s = ""
                i += 1
                while i < chars.count && chars[i] != "\"" { s.append(chars[i]); i += 1 }
                i += 1
                tokens.append(.lit(s))
                continue
            }
            if c == "\\" && i + 1 < chars.count { tokens.append(.lit(String(chars[i + 1]))); i += 2; continue }
            if section.dropFirst(i).lowercased().hasPrefix("am/pm") { tokens.append(.ampm(true)); i += 5; continue }
            if section.dropFirst(i).lowercased().hasPrefix("a/p") { tokens.append(.ampm(false)); i += 3; continue }
            if section.dropFirst(i).lowercased().hasPrefix("[h]") { tokens.append(.elapsedH); i += 3; continue }
            switch lc {
            case "y": let n = run("y"); tokens.append(.y(n)); i += n
            case "m": let n = run("m"); tokens.append(.mo(n)); i += n
            case "d": let n = run("d"); tokens.append(.d(n)); i += n
            case "h": let n = run("h"); tokens.append(.h(n)); i += n
            case "s": let n = run("s"); tokens.append(.s(n)); i += n
            case "_", "*": tokens.append(.lit(" ")); i += 2
            case "[", "]": i += 1
            default: tokens.append(.lit(String(c))); i += 1
            }
        }
        // An "m" right after an hour or right before a second is minutes.
        for k in 0..<tokens.count {
            guard case .mo(let n) = tokens[k], n <= 2 else { continue }
            var prevIsHour = false, nextIsSecond = false
            for j in stride(from: k - 1, through: 0, by: -1) {
                if case .lit = tokens[j] { continue }
                if case .h = tokens[j] { prevIsHour = true }
                if case .elapsedH = tokens[j] { prevIsHour = true }
                break
            }
            for j in (k + 1)..<max(k + 1, tokens.count) {
                if case .lit = tokens[j] { continue }
                if case .s = tokens[j] { nextIsSecond = true }
                break
            }
            if prevIsHour || nextIsSecond { tokens[k] = .mi(n) }
        }

        func pad(_ v: Int, _ width: Int) -> String {
            let s = String(v)
            return s.count < width ? String(repeating: "0", count: width - s.count) + s : s
        }
        var out = ""
        for t in tokens {
            switch t {
            case .lit(let s): out += s
            case .y(let n): out += n <= 2 ? pad(p.year % 100, 2) : String(p.year)
            case .mo(let n):
                switch n {
                case 1: out += String(p.month)
                case 2: out += pad(p.month, 2)
                case 3: out += String(monthNames[p.month - 1].prefix(3))
                case 5: out += String(monthNames[p.month - 1].prefix(1))
                default: out += monthNames[p.month - 1]
                }
            case .d(let n):
                switch n {
                case 1: out += String(p.day)
                case 2: out += pad(p.day, 2)
                case 3: out += String(dayNames[p.weekday].prefix(3))
                default: out += dayNames[p.weekday]
                }
            case .h(let n):
                var h = p.hour
                if twelveHour { h = h % 12; if h == 0 { h = 12 } }
                out += n >= 2 ? pad(h, 2) : String(h)
            case .elapsedH: out += String(Int(floor(serial * 24)))
            case .mi(let n): out += n >= 2 ? pad(p.minute, 2) : String(p.minute)
            case .s(let n): out += n >= 2 ? pad(p.second, 2) : String(p.second)
            case .ampm(let full): out += p.hour < 12 ? (full ? "AM" : "A") : (full ? "PM" : "P")
            }
        }
        return out
    }

    // MARK: Helpers

    static func splitSections(_ code: String) -> [String] {
        var sections: [String] = []
        var current = ""
        var inQuote = false
        var escaped = false
        for c in code {
            if escaped { current.append(c); escaped = false; continue }
            if c == "\\" { current.append(c); escaped = true; continue }
            if c == "\"" { inQuote.toggle() }
            if c == ";" && !inQuote { sections.append(current); current = ""; continue }
            current.append(c)
        }
        sections.append(current)
        return sections
    }

    static func stripLiterals(_ code: String) -> String {
        var out = ""
        var inQuote = false, inBracket = false, skipNext = false
        for c in code {
            if skipNext { skipNext = false; continue }
            if c == "\"" { inQuote.toggle(); continue }
            if inQuote { continue }
            if c == "\\" || c == "_" || c == "*" { skipNext = true; continue }
            if c == "[" { inBracket = true; continue }
            if c == "]" { inBracket = false; continue }
            if inBracket { continue }
            out.append(c)
        }
        return out
    }
}
