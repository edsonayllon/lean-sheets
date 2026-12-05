import Foundation

/// A reference inside a formula: B4, $B$4, Sheet2!B4, or a whole column (A:A) when `row` is nil.
public struct FormulaRef: Equatable {
    public var sheet: String?
    public var row: Int?
    public var col: Int
    public var absRow = false
    public var absCol = false

    public init(sheet: String? = nil, row: Int?, col: Int, absRow: Bool = false, absCol: Bool = false) {
        self.sheet = sheet
        self.row = row
        self.col = col
        self.absRow = absRow
        self.absCol = absCol
    }

    var text: String {
        (absCol ? "$" : "") + CellAddress.columnName(col) + (row.map { (absRow ? "$" : "") + String($0 + 1) } ?? "")
    }
}

indirect enum Expr {
    case number(Double)
    case text(String)
    case bool(Bool)
    case error(String)
    case ref(FormulaRef)
    case range(FormulaRef, FormulaRef)
    case unary(String, Expr)
    case percent(Expr)
    case binary(String, Expr, Expr)
    case call(String, [Expr])
    case missing
    /// A value already worked out: one element of an array, handed to a function evaluated element by element.
    case value(CellValue)
}

/// Functions newer than Excel 2007 are stored with an "_xlfn." prefix in the file.
let futureFunctions: Set<String> = ["CONCAT", "TEXTJOIN", "IFNA", "XLOOKUP", "IFS", "MAXIFS", "MINIFS", "SWITCH",
                                    "XOR", "DAYS", "STDEV.S", "STDEV.P", "VAR.S", "VAR.P", "UNIQUE", "SORT", "FILTER",
                                    "RANK.EQ", "PERCENTILE.INC", "QUARTILE.INC", "MODE.SNGL",
                                    "XMATCH", "TEXTBEFORE", "TEXTAFTER", "ISOWEEKNUM", "NUMBERVALUE", "SEQUENCE", "TEXTSPLIT",
                                    "SORTBY", "LET"]
/// Of those, the ones Excel stores as "_xlfn._xlws.".
let worksheetFutureFunctions: Set<String> = ["SORT", "FILTER"]

public enum Formula {
    // MARK: Tokens

    struct Token {
        enum Kind { case number, string, name, sheet, op, lparen, rparen, comma, colon, error, space }
        var kind: Kind
        var text: String
        var range: Range<Int>  // in Characters of the formula body
    }

    static let errorLiterals = ["#DIV/0!", "#N/A", "#NAME?", "#NULL!", "#NUM!", "#REF!", "#VALUE!", "#GETTING_DATA"]

    static func tokenize(_ s: String) -> [Token] {
        let c = Array(s)
        var tokens: [Token] = []
        var i = 0
        func isNameChar(_ ch: Character) -> Bool { ch.isLetter || ch.isNumber || ch == "_" || ch == "." || ch == "$" || ch == "\\" }
        while i < c.count {
            let ch = c[i]
            let start = i
            if ch == " " || ch == "\n" || ch == "\r" || ch == "\t" {
                while i < c.count && (c[i] == " " || c[i] == "\n" || c[i] == "\r" || c[i] == "\t") { i += 1 }
                tokens.append(Token(kind: .space, text: String(c[start..<i]), range: start..<i))
                continue
            }
            if ch == "\"" {
                var text = ""
                i += 1
                while i < c.count {
                    if c[i] == "\"" {
                        if i + 1 < c.count && c[i + 1] == "\"" { text.append("\""); i += 2; continue }
                        i += 1
                        break
                    }
                    text.append(c[i])
                    i += 1
                }
                tokens.append(Token(kind: .string, text: text, range: start..<i))
                continue
            }
            if ch == "'" {
                var name = ""
                i += 1
                while i < c.count {
                    if c[i] == "'" {
                        if i + 1 < c.count && c[i + 1] == "'" { name.append("'"); i += 2; continue }
                        i += 1
                        break
                    }
                    name.append(c[i])
                    i += 1
                }
                if i < c.count && c[i] == "!" { i += 1 }
                tokens.append(Token(kind: .sheet, text: name, range: start..<i))
                continue
            }
            if ch == "#" {
                let rest = String(c[i...]).uppercased()
                if let e = errorLiterals.first(where: { rest.hasPrefix($0) }) {
                    i += e.count
                    tokens.append(Token(kind: .error, text: e, range: start..<i))
                    continue
                }
            }
            if ch.isNumber || (ch == "." && i + 1 < c.count && c[i + 1].isNumber) {
                // A number, unless it runs into letters (then it's a name like a row-less ref we don't handle).
                while i < c.count && (c[i].isNumber || c[i] == ".") { i += 1 }
                if i < c.count && (c[i] == "E" || c[i] == "e"), i + 1 < c.count,
                   c[i + 1].isNumber || ((c[i + 1] == "+" || c[i + 1] == "-") && i + 2 < c.count && c[i + 2].isNumber) {
                    i += 2
                    while i < c.count && c[i].isNumber { i += 1 }
                }
                tokens.append(Token(kind: .number, text: String(c[start..<i]), range: start..<i))
                continue
            }
            if isNameChar(ch) {
                while i < c.count && isNameChar(c[i]) { i += 1 }
                let name = String(c[start..<i])
                if i < c.count && c[i] == "!" {
                    i += 1
                    tokens.append(Token(kind: .sheet, text: name, range: start..<i))
                } else {
                    tokens.append(Token(kind: .name, text: name, range: start..<i))
                }
                continue
            }
            switch ch {
            case "(": tokens.append(Token(kind: .lparen, text: "(", range: start..<i + 1))
            case ")": tokens.append(Token(kind: .rparen, text: ")", range: start..<i + 1))
            case ",", ";": tokens.append(Token(kind: .comma, text: ",", range: start..<i + 1))
            case ":": tokens.append(Token(kind: .colon, text: ":", range: start..<i + 1))
            case "<", ">":
                if i + 1 < c.count && (c[i + 1] == "=" || (ch == "<" && c[i + 1] == ">")) {
                    tokens.append(Token(kind: .op, text: String(c[i...i + 1]), range: start..<i + 2))
                    i += 2
                    continue
                }
                tokens.append(Token(kind: .op, text: String(ch), range: start..<i + 1))
            default:
                tokens.append(Token(kind: .op, text: String(ch), range: start..<i + 1))
            }
            i += 1
        }
        return tokens
    }

    static func parseCellRef(_ name: String, sheet: String?) -> FormulaRef? {
        var chars = Substring(name)
        var absCol = false, absRow = false
        if chars.first == "$" { absCol = true; chars = chars.dropFirst() }
        let letters = chars.prefix(while: { $0.isASCII && $0.isLetter })
        guard !letters.isEmpty, let col = CellAddress.columnIndex(letters) else { return nil }
        var rest = chars.dropFirst(letters.count)
        if rest.isEmpty { return FormulaRef(sheet: sheet, row: nil, col: col, absRow: false, absCol: absCol) }
        if rest.first == "$" { absRow = true; rest = rest.dropFirst() }
        guard !rest.isEmpty, rest.allSatisfy({ $0.isASCII && $0.isNumber }), let row = Int(rest), row >= 1, row <= 1_048_576 else {
            return nil
        }
        return FormulaRef(sheet: sheet, row: row - 1, col: col, absRow: absRow, absCol: absCol)
    }

    // MARK: Parsing

    struct Parser {
        var tokens: [Token]
        var pos = 0

        init(_ formula: String) {
            tokens = Formula.tokenize(formula).filter { $0.kind != .space }
        }

        var peek: Token? { pos < tokens.count ? tokens[pos] : nil }
        mutating func take() -> Token? {
            defer { pos += 1 }
            return peek
        }

        mutating func parse() -> Expr {
            let e = comparison()
            if pos < tokens.count { return .error("#ERROR!") }
            return e
        }

        mutating func comparison() -> Expr {
            var lhs = concat()
            while let t = peek, t.kind == .op, ["=", "<>", "<", ">", "<=", ">="].contains(t.text) {
                pos += 1
                lhs = .binary(t.text, lhs, concat())
            }
            return lhs
        }

        mutating func concat() -> Expr {
            var lhs = additive()
            while let t = peek, t.kind == .op, t.text == "&" {
                pos += 1
                lhs = .binary("&", lhs, additive())
            }
            return lhs
        }

        mutating func additive() -> Expr {
            var lhs = multiplicative()
            while let t = peek, t.kind == .op, t.text == "+" || t.text == "-" {
                pos += 1
                lhs = .binary(t.text, lhs, multiplicative())
            }
            return lhs
        }

        mutating func multiplicative() -> Expr {
            var lhs = power()
            while let t = peek, t.kind == .op, t.text == "*" || t.text == "/" {
                pos += 1
                lhs = .binary(t.text, lhs, power())
            }
            return lhs
        }

        mutating func power() -> Expr {
            var lhs = unary()
            while let t = peek, t.kind == .op, t.text == "^" {
                pos += 1
                lhs = .binary("^", lhs, unary())
            }
            return lhs
        }

        mutating func unary() -> Expr {
            if let t = peek, t.kind == .op, t.text == "-" || t.text == "+" {
                pos += 1
                return .unary(t.text, unary())
            }
            var e = primary()
            while let t = peek, t.kind == .op, t.text == "%" {
                pos += 1
                e = .percent(e)
            }
            return e
        }

        mutating func primary() -> Expr {
            guard let t = take() else { return .error("#ERROR!") }
            switch t.kind {
            case .number: return Double(t.text).map(Expr.number) ?? .error("#ERROR!")
            case .string: return .text(t.text)
            case .error: return .error(t.text)
            case .lparen:
                let e = comparison()
                guard peek?.kind == .rparen else { return .error("#ERROR!") }
                pos += 1
                return e
            case .sheet:
                guard let n = take(), n.kind == .name, let ref = Formula.parseCellRef(n.text, sheet: t.text) else {
                    return .error("#REF!")
                }
                return rangeTail(ref)
            case .name:
                if peek?.kind == .lparen {
                    pos += 1
                    var args: [Expr] = []
                    if peek?.kind == .rparen { pos += 1; return .call(Formula.canonicalName(t.text), []) }
                    while true {
                        if let p = peek, p.kind == .comma || p.kind == .rparen {
                            args.append(.missing)
                        } else {
                            args.append(comparison())
                        }
                        guard let sep = take() else { return .error("#ERROR!") }
                        if sep.kind == .rparen { break }
                        if sep.kind != .comma { return .error("#ERROR!") }
                    }
                    return .call(Formula.canonicalName(t.text), args)
                }
                let upper = t.text.uppercased()
                if upper == "TRUE" { return .bool(true) }
                if upper == "FALSE" { return .bool(false) }
                if let ref = Formula.parseCellRef(t.text, sheet: nil) {
                    if ref.row == nil && peek?.kind != .colon { return .error("#NAME?") }
                    return rangeTail(ref)
                }
                return .call("#NAME", [])  // a defined name we don't resolve
            default:
                return .error("#ERROR!")
            }
        }

        mutating func rangeTail(_ first: FormulaRef) -> Expr {
            guard peek?.kind == .colon else {
                return first.row == nil ? .error("#REF!") : .ref(first)
            }
            pos += 1
            var sheet = first.sheet
            if let s = peek, s.kind == .sheet { sheet = s.text; pos += 1 }
            guard let n = take(), n.kind == .name, var second = Formula.parseCellRef(n.text, sheet: sheet) else {
                return .error("#REF!")
            }
            second.sheet = first.sheet
            if (first.row == nil) != (second.row == nil) { return .error("#REF!") }
            return .range(first, second)
        }
    }

    static func canonicalName(_ name: String) -> String {
        var n = name.uppercased()
        for prefix in ["_XLFN._XLWS.", "_XLFN.", "_XLWS."] where n.hasPrefix(prefix) { n.removeFirst(prefix.count) }
        return n
    }

    static func parse(_ formulaBody: String) -> Expr {
        var p = Parser(formulaBody)
        return p.parse()
    }

    // MARK: Rewriting

    public enum RefRole { case single, start, end }

    /// Rewrites every reference in a formula body (no leading "="). `transform` returns the new reference, or nil
    /// when it no longer exists (that reference becomes #REF!).
    public static func rewriteRefs(_ body: String, _ transform: (FormulaRef, RefRole) -> FormulaRef?) -> String {
        rewriteRefs(body, single: { transform($0, .single) }, range: { first, second in
            guard let a = transform(first, .start), let b = transform(second, .end) else { return nil }
            // A range whose every row (or column) was deleted comes back with its end before its start.
            if first.col <= second.col && a.col > b.col { return nil }
            if let r1 = first.row, let r2 = second.row, let n1 = a.row, let n2 = b.row, r1 <= r2 && n1 > n2 { return nil }
            return (a, b)
        })
    }

    /// Rewrites references, seeing both ends of a range at once. A returned reference's `sheet` is written out,
    /// so a transform can point a reference at another sheet. nil makes it #REF!.
    static func rewriteRefs(_ body: String, single: (FormulaRef) -> FormulaRef?,
                            range: (FormulaRef, FormulaRef) -> (FormulaRef, FormulaRef)?) -> String {
        let chars = Array(body)
        let tokens = tokenize(body)
        var out = ""
        var cursor = 0
        var i = 0

        func sheetText(_ name: String) -> String {
            let plain = name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." } && !(name.first?.isNumber ?? true)
            return plain ? name + "!" : "'" + name.replacingOccurrences(of: "'", with: "''") + "'!"
        }

        func next(_ k: Int) -> Int {
            var j = k
            while j < tokens.count && tokens[j].kind == .space { j += 1 }
            return j
        }

        while i < tokens.count {
            let t = tokens[i]
            var sheet: String?
            var nameIndex = i
            if t.kind == .sheet {
                sheet = t.text
                nameIndex = i + 1
            }
            guard nameIndex < tokens.count, tokens[nameIndex].kind == .name,
                  let first = parseCellRef(tokens[nameIndex].text, sheet: sheet),
                  next(nameIndex + 1) >= tokens.count || tokens[next(nameIndex + 1)].kind != .lparen else {
                i += 1
                continue
            }
            // A range? name ":" [sheet] name
            var endIndex = nameIndex
            var second: FormulaRef?
            if nameIndex + 2 < tokens.count, tokens[nameIndex + 1].kind == .colon {
                var k = nameIndex + 2
                var s2 = sheet
                if tokens[k].kind == .sheet { s2 = tokens[k].text; k += 1 }
                if k < tokens.count, tokens[k].kind == .name, let r2 = parseCellRef(tokens[k].text, sheet: s2) {
                    second = r2
                    second?.sheet = sheet
                    endIndex = k
                }
            }
            if first.row == nil && second == nil { i += 1; continue }  // a bare word, not a column range

            out += String(chars[cursor..<t.range.lowerBound])
            if let second {
                if let (a, b) = range(first, second) {
                    out += (a.sheet.map(sheetText) ?? "") + a.text + ":" + b.text
                } else {
                    out += "#REF!"
                }
            } else if let a = single(first) {
                out += (a.sheet.map(sheetText) ?? "") + a.text
            } else {
                out += "#REF!"
            }
            cursor = tokens[endIndex].range.upperBound
            i = endIndex + 1
        }
        out += String(chars[cursor..<chars.count])
        return out
    }

    /// Moves relative references by (rows, cols), as copying a formula does. Absolute parts stay put.
    public static func translate(_ body: String, rows dr: Int, cols dc: Int) -> String {
        rewriteRefs(body) { ref, _ in
            var r = ref
            if !r.absCol { r.col += dc }
            if let row = r.row, !r.absRow { r.row = row + dr }
            if r.col < 0 || (r.row ?? 0) < 0 { return nil }
            return r
        }
    }

    /// Renames function calls in a formula body, e.g. adding or removing "_xlfn.".
    static func mapFunctionNames(_ body: String, _ transform: (String) -> String) -> String {
        let chars = Array(body)
        let tokens = tokenize(body)
        var out = ""
        var cursor = 0
        for (i, t) in tokens.enumerated() where t.kind == .name {
            var j = i + 1
            while j < tokens.count && tokens[j].kind == .space { j += 1 }
            guard j < tokens.count, tokens[j].kind == .lparen else { continue }
            let renamed = transform(t.text)
            guard renamed != t.text else { continue }
            out += String(chars[cursor..<t.range.lowerBound]) + renamed
            cursor = t.range.upperBound
        }
        return out + String(chars[cursor..<chars.count])
    }

    /// The formula as stored in an .xlsx file: newer functions get their "_xlfn." prefix back. `prefixes` are
    /// the ones the opened file used, by function name, so a function Lean Sheets doesn't know (XMATCH, LET)
    /// goes back as it came. Without its prefix Excel shows #NAME? instead of working the formula out.
    public static func toFile(_ body: String, prefixes: [String: String] = [:]) -> String {
        mapFunctionNames(body) { name in
            let upper = name.uppercased()
            if upper.hasPrefix("_XL") { return name }
            if let prefix = prefixes[upper] { return prefix + name }
            guard futureFunctions.contains(upper) else { return name }
            return (worksheetFutureFunctions.contains(upper) ? "_xlfn._xlws." : "_xlfn.") + name
        }
    }

    /// The formula as a person should see it (prefixes from the file removed).
    public static func fromFile(_ body: String) -> String {
        var prefixes: [String: String] = [:]
        return fromFile(body, prefixes: &prefixes)
    }

    /// The same, noting each prefix it removes in `prefixes` (by function name) for `toFile` to put back.
    static func fromFile(_ body: String, prefixes: inout [String: String]) -> String {
        mapFunctionNames(body) { name in
            let upper = name.uppercased()
            for prefix in ["_XLFN._XLWS.", "_XLFN.", "_XLWS."] where upper.hasPrefix(prefix) {
                let bare = String(name.dropFirst(prefix.count))
                prefixes[bare.uppercased()] = String(name.prefix(prefix.count))
                return bare
            }
            return name
        }
    }
}
