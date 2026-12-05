import Foundation

/// Where the evaluator reads cells from.
protocol FormulaHost: AnyObject {
    func cellValue(sheet: Int, row: Int, col: Int) -> CellValue
    func sheetIndex(named: String) -> Int?
    /// Rows and columns that hold anything, so whole-column references stay cheap.
    func usedSize(sheet: Int) -> (rows: Int, cols: Int)
    var date1904: Bool { get }
    /// Counts `units` of array-formula work (one per element). False means stop: the host has had enough and
    /// will throw the result away.
    func allowWork(_ units: Int) -> Bool
}

/// Marks a formula we can't evaluate (an unknown function or a defined name). The file's cached result is shown
/// instead, when there is one.
let unsupportedError = "#UNSUPPORTED"

struct Evaluator {
    let host: FormulaHost
    let sheet: Int
    /// Array (Ctrl-Shift-Enter) evaluation: operators and scalar functions work element by element over ranges
    /// and arrays, where ordinary formulas take a range's first cell.
    var arrayMode = false
    /// The cell whose formula this is, for ROW() and COLUMN() with nothing in the brackets.
    var cell: CellAddress?

    enum Result {
        case value(CellValue)
        case range(sheet: Int, rows: ClosedRange<Int>, cols: ClosedRange<Int>)
        case array([[CellValue]])
    }

    func evaluate(_ e: Expr) -> CellValue {
        scalar(eval(e))
    }

    /// An array formula's whole result, as rows of values.
    func evaluateArray(_ e: Expr) -> [[CellValue]] {
        cells(eval(e))
    }

    func cells(_ r: Result) -> [[CellValue]] {
        switch r {
        case .value(let v): return [[v]]
        case .array(let g): return g.isEmpty ? [[.empty]] : g
        case .range(let s, let rows, let cols):
            return rows.map { r in cols.map { c in host.cellValue(sheet: s, row: r, col: c) } }
        }
    }

    /// Whether a result holds more than one cell (so array evaluation goes element by element).
    func isMulti(_ r: Result) -> Bool {
        switch r {
        case .value: return false
        case .array(let g): return g.count > 1 || (g.first?.count ?? 0) > 1
        case .range(_, let rows, let cols): return rows.count > 1 || cols.count > 1
        }
    }

    /// The value an array has at one position, as Excel stretches it: a single value fills every position, a
    /// single row repeats down and a single column across, and positions past its edge are #N/A. It's the same
    /// rule for an operand of a formula and for the cells of the range a result is shown in.
    static func element(_ grid: [[CellValue]], _ r: Int, _ c: Int) -> CellValue {
        let rr = grid.count == 1 ? 0 : r
        guard rr < grid.count else { return .error("#N/A") }
        let cc = grid[rr].count == 1 ? 0 : c
        return cc < grid[rr].count ? grid[rr][cc] : .error("#N/A")
    }

    /// Applies `f` element by element over grids, Excel-style: a single row or column stretches to fit, and
    /// positions past a smaller grid's edge are #N/A.
    func elementwise(_ grids: [[[CellValue]]], _ f: ([CellValue]) -> CellValue) -> [[CellValue]] {
        let rows = grids.map(\.count).max() ?? 1
        let cols = grids.map { $0.first?.count ?? 1 }.max() ?? 1
        var out: [[CellValue]] = []
        out.reserveCapacity(rows)
        for r in 0..<rows {
            var line: [CellValue] = []
            line.reserveCapacity(cols)
            for c in 0..<cols {
                guard host.allowWork(1) else { return [[.empty]] }
                line.append(f(grids.map { Evaluator.element($0, r, c) }))
            }
            out.append(line)
        }
        return out
    }

    // MARK: Core

    func eval(_ e: Expr) -> Result {
        switch e {
        case .number(let n): return .value(.number(n))
        case .text(let s): return .value(.text(s))
        case .bool(let b): return .value(.bool(b))
        case .error(let s): return .value(.error(s))
        case .missing: return .value(.empty)
        case .value(let v): return .value(v)
        case .ref(let r):
            guard let s = sheetFor(r), let row = r.row else { return .value(.error("#REF!")) }
            return .range(sheet: s, rows: row...row, cols: r.col...r.col)
        case .range(let a, let b):
            guard let s = sheetFor(a) else { return .value(.error("#REF!")) }
            if a.row == nil {
                let used = host.usedSize(sheet: s)
                return .range(sheet: s, rows: 0...max(0, used.rows - 1), cols: min(a.col, b.col)...max(a.col, b.col))
            }
            return .range(sheet: s, rows: min(a.row!, b.row!)...max(a.row!, b.row!), cols: min(a.col, b.col)...max(a.col, b.col))
        case .unary where arrayMode, .percent where arrayMode, .binary where arrayMode:
            return arrayOperator(e)
        case .unary(let op, let inner):
            let v = evaluate(inner)
            if case .error = v { return .value(v) }
            guard let n = number(v) else { return .value(.error("#VALUE!")) }
            return .value(.number(op == "-" ? -n : n))
        case .percent(let inner):
            let v = evaluate(inner)
            if case .error = v { return .value(v) }
            guard let n = number(v) else { return .value(.error("#VALUE!")) }
            return .value(.number(n / 100))
        case .binary(let op, let l, let r):
            return .value(binary(op, evaluate(l), evaluate(r)))
        case .call(let name, let args):
            if let reference = referenceCall(name, args) { return reference }
            if let block = arrayCall(name, args) { return block }
            if arrayMode, let lifted = liftedCall(name, args) { return lifted }
            return .value(call(name, args))
        }
    }

    /// Operators in array mode: element by element when either side holds several cells.
    func arrayOperator(_ e: Expr) -> Result {
        var scalarMode = self
        scalarMode.arrayMode = false
        switch e {
        case .binary(let op, let l, let r):
            let a = eval(l), b = eval(r)
            guard isMulti(a) || isMulti(b) else { return .value(binary(op, scalar(a), scalar(b))) }
            return .array(elementwise([cells(a), cells(b)]) { binary(op, $0[0], $0[1]) })
        case .unary(let op, let inner):
            let a = eval(inner)
            guard isMulti(a) else { return scalarMode.eval(.unary(op, .value(scalar(a)))) }
            return .array(elementwise([cells(a)]) { vs in
                let v = vs[0]
                if case .error = v { return v }
                guard let n = number(v) else { return .error("#VALUE!") }
                return .number(op == "-" ? -n : n)
            })
        case .percent(let inner):
            let a = eval(inner)
            guard isMulti(a) else { return scalarMode.eval(.percent(.value(scalar(a)))) }
            return .array(elementwise([cells(a)]) { vs in
                let v = vs[0]
                if case .error = v { return v }
                guard let n = number(v) else { return .error("#VALUE!") }
                return .number(n / 100)
            })
        default:
            return eval(e)
        }
    }

    /// Functions that read whole ranges, and which of their arguments do (nil: all of them). The other
    /// arguments are scalars, so an array there makes the function run once per element.
    static func rangeArguments(_ name: String, count: Int) -> Set<Int>?? {
        switch name {
        case "SUM", "PRODUCT", "AVERAGE", "MIN", "MAX", "MEDIAN", "STDEV", "STDEV.S", "STDEV.P", "VAR", "VAR.S",
             "VAR.P", "COUNT", "COUNTA", "COUNTBLANK", "AND", "OR", "XOR", "CONCAT":
            return .some(nil)
        case "TEXTJOIN": return Set(2..<max(2, count))
        case "SUMIF", "AVERAGEIF", "COUNTIF": return [0, 2]
        case "COUNTIFS": return Set(stride(from: 0, to: count, by: 2))
        case "SUMIFS", "AVERAGEIFS", "MAXIFS", "MINIFS": return Set([0] + Array(stride(from: 1, to: count, by: 2)))
        case "VLOOKUP", "HLOOKUP", "MATCH": return [1]
        case "INDEX": return [0]
        case "XLOOKUP": return [1, 2]
        case "IF", "IFS", "IFERROR", "IFNA", "NOT", "TRUE", "FALSE", "SWITCH", "ABS", "ROUND", "ROUNDUP", "ROUNDDOWN",
             "INT", "TRUNC", "MOD", "SQRT", "POWER", "EXP", "LN", "LOG10", "LOG", "PI", "SIGN", "CEILING", "FLOOR",
             "MROUND", "LEN", "UPPER", "LOWER", "PROPER", "TRIM", "LEFT", "RIGHT", "MID", "CONCATENATE", "SUBSTITUTE",
             "FIND", "SEARCH", "REPT", "EXACT", "VALUE", "TEXT", "TODAY", "NOW", "DATE", "YEAR", "MONTH", "DAY",
             "WEEKDAY", "HOUR", "MINUTE", "SECOND", "DAYS", "ISBLANK", "ISNUMBER", "ISTEXT", "ISERROR", "ISNA", "NA":
            return []
        default: return moreRangeArguments(name, count: count)  // .none: unknown, so an array argument can't be handled
        }
    }

    /// In array mode, runs a function once per element when an array reaches one of its scalar arguments.
    /// Returns nil when no argument needs that, so the function runs normally.
    func liftedCall(_ name: String, _ args: [Expr]) -> Result? {
        let spec = Evaluator.rangeArguments(name, count: args.count)
        if case .some(.none) = spec { return nil }  // every argument reads whole ranges
        let rangeArgs = spec.flatMap { $0 } ?? []
        var lifted: [Int: [[CellValue]]] = [:]
        var fixed = args
        for (i, a) in args.enumerated() where !rangeArgs.contains(i) {
            if case .missing = a { continue }
            let r = eval(a)
            if isMulti(r) { lifted[i] = cells(r) } else { fixed[i] = .value(scalar(r)) }
        }
        if lifted.isEmpty { return .value(call(name, fixed)) }
        guard spec != nil else { return .value(.error(unsupportedError)) }
        let order = lifted.keys.sorted()
        return .array(elementwise(order.map { lifted[$0]! }) { elements in
            var each = fixed
            for (k, i) in order.enumerated() { each[i] = .value(elements[k]) }
            return call(name, each)
        })
    }

    func sheetFor(_ r: FormulaRef) -> Int? {
        guard let name = r.sheet else { return sheet }
        return host.sheetIndex(named: name)
    }

    func scalar(_ r: Result) -> CellValue {
        switch r {
        case .value(let v): return v
        case .range(let s, let rows, let cols):
            // A multi-cell range used as a single value: take its first cell, like implicit intersection would
            // for the common case.
            return host.cellValue(sheet: s, row: rows.lowerBound, col: cols.lowerBound)
        case .array(let g):
            return g.first?.first ?? .empty
        }
    }

    func binary(_ op: String, _ a: CellValue, _ b: CellValue) -> CellValue {
        if case .error = a { return a }
        if case .error = b { return b }
        switch op {
        case "&": return .text(text(a) + text(b))
        case "=", "<>", "<", ">", "<=", ">=":
            let c = compare(a, b)
            switch op {
            case "=": return .bool(c == 0)
            case "<>": return .bool(c != 0)
            case "<": return .bool(c < 0)
            case ">": return .bool(c > 0)
            case "<=": return .bool(c <= 0)
            default: return .bool(c >= 0)
            }
        default:
            guard let x = number(a), let y = number(b) else { return .error("#VALUE!") }
            switch op {
            case "+": return .number(x + y)
            case "-": return .number(x - y)
            case "*": return .number(x * y)
            case "/": return y == 0 ? .error("#DIV/0!") : .number(x / y)
            case "^":
                let r = pow(x, y)
                return r.isNaN || r.isInfinite ? .error("#NUM!") : .number(r)
            default: return .error("#ERROR!")
            }
        }
    }

    // MARK: Coercion

    func number(_ v: CellValue) -> Double? {
        switch v {
        case .number(let n): return n
        case .bool(let b): return b ? 1 : 0
        case .empty: return 0
        case .text(let s):
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return nil }
            return CellInput.parseNumber(t)
        case .error: return nil
        }
    }

    func text(_ v: CellValue) -> String {
        switch v {
        case .number(let n): return NumberFormat.general(n)
        case .text(let s): return s
        case .bool(let b): return b ? "TRUE" : "FALSE"
        case .empty: return ""
        case .error(let e): return e
        }
    }

    func bool(_ v: CellValue) -> Bool? {
        switch v {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .empty: return false
        case .text(let s):
            if s.uppercased() == "TRUE" { return true }
            if s.uppercased() == "FALSE" { return false }
            return nil
        case .error: return nil
        }
    }

    /// Spreadsheet ordering: numbers < text < booleans; text compares case-insensitively.
    func compare(_ a: CellValue, _ b: CellValue) -> Int {
        func rank(_ v: CellValue) -> Int {
            switch v {
            case .number, .empty: return 0
            case .text: return 1
            case .bool: return 2
            case .error: return 3
            }
        }
        var a = a, b = b
        if a == .empty { if case .text = b { a = .text("") } else if case .bool = b { a = .bool(false) } }
        if b == .empty { if case .text = a { b = .text("") } else if case .bool = a { b = .bool(false) } }
        let ra = rank(a), rb = rank(b)
        if ra != rb { return ra < rb ? -1 : 1 }
        switch (a, b) {
        case (.text(let x), .text(let y)):
            let r = x.compare(y, options: [.caseInsensitive])
            return r == .orderedAscending ? -1 : (r == .orderedSame ? 0 : 1)
        case (.bool(let x), .bool(let y)):
            return x == y ? 0 : (!x ? -1 : 1)
        default:
            let x = number(a) ?? 0, y = number(b) ?? 0
            return x == y ? 0 : (x < y ? -1 : 1)
        }
    }

    // MARK: Argument helpers

    /// Every value in the arguments, flattened. Values that came from ranges are flagged, since aggregate
    /// functions skip text and booleans in ranges but count them when typed directly.
    func values(_ args: [Expr]) -> [(value: CellValue, fromRange: Bool)] {
        var out: [(CellValue, Bool)] = []
        for a in args {
            switch eval(a) {
            case .value(let v): out.append((v, false))
            case .range(let s, let rows, let cols):
                for r in rows { for c in cols { out.append((host.cellValue(sheet: s, row: r, col: c), true)) } }
            case .array(let g):
                // A computed array counts like a range: SUM(IF(…)) skips the FALSEs.
                for row in g { for v in row { out.append((v, true)) } }
            }
        }
        return out
    }

    /// Numbers for SUM-like functions, or the first error.
    func numbers(_ args: [Expr]) -> Result2 {
        var out: [Double] = []
        for (v, fromRange) in values(args) {
            switch v {
            case .number(let n): out.append(n)
            case .error: return .failure(v)
            case .empty: continue
            case .bool(let b): if !fromRange { out.append(b ? 1 : 0) }
            case .text(let s):
                if !fromRange {
                    guard let n = CellInput.parseNumber(s) else { return .failure(.error("#VALUE!")) }
                    out.append(n)
                }
            }
        }
        return .success(out)
    }

    enum Result2 { case success([Double]), failure(CellValue) }

    func grid(_ e: Expr) -> [[CellValue]]? {
        cells(eval(e))
    }

    func arg(_ args: [Expr], _ i: Int) -> CellValue {
        i < args.count ? evaluate(args[i]) : .empty
    }

    func numArg(_ args: [Expr], _ i: Int, default d: Double? = nil) -> Double? {
        if i >= args.count { return d }
        if case .missing = args[i] { return d }
        return number(evaluate(args[i]))
    }

    // MARK: Criteria (COUNTIF and friends)

    /// Exact-match lookup (VLOOKUP/HLOOKUP with FALSE, MATCH with 0): plain equality of the same type, with
    /// * and ? wildcards in a text key. Unlike COUNTIF criteria, "<", ">" and "=" are just characters here.
    func lookupEqual(_ v: CellValue, _ key: CellValue) -> Bool {
        switch (v, key) {
        case (.text(let s), .text(let k)):
            if k.contains("*") || k.contains("?") { return wildcard(s, k) }
            return s.compare(k, options: [.caseInsensitive]) == .orderedSame
        case (.number(let x), .number(let y)): return x == y
        case (.bool(let x), .bool(let y)): return x == y
        default: return false
        }
    }

    func matches(_ v: CellValue, criterion: CellValue) -> Bool {
        var op = "="
        var operand: CellValue = criterion
        if case .text(let s) = criterion {
            for candidate in ["<=", ">=", "<>", "<", ">", "="] where s.hasPrefix(candidate) {
                op = candidate
                let rest = String(s.dropFirst(candidate.count))
                operand = CellInput.parseNumber(rest).map(CellValue.number) ?? (rest.isEmpty ? .empty : .text(rest))
                break
            }
            if op == "=" && operand == criterion, let n = CellInput.parseNumber(s) { operand = .number(n) }
        }
        if case .text(let pattern) = operand, op == "=" || op == "<>", pattern.contains("*") || pattern.contains("?") {
            let hit: Bool
            if case .text(let s) = v { hit = wildcard(s, pattern) } else { hit = false }
            return op == "=" ? hit : !hit
        }
        if operand == .empty {
            return op == "=" ? (v == .empty || v == .text("")) : !(v == .empty || v == .text(""))
        }
        // Numbers only match numbers, text only text (for ordering comparisons).
        switch (v, operand) {
        case (.number, .number), (.text, .text), (.bool, .bool): break
        case (.empty, _): return op == "<>"
        default: return op == "<>"
        }
        let c = compare(v, operand)
        switch op {
        case "=": return c == 0
        case "<>": return c != 0
        case "<": return c < 0
        case ">": return c > 0
        case "<=": return c <= 0
        default: return c >= 0
        }
    }

    func wildcard(_ s: String, _ pattern: String) -> Bool {
        var regex = "^"
        var escape = false
        for ch in pattern {
            if escape { regex += NSRegularExpression.escapedPattern(for: String(ch)); escape = false; continue }
            switch ch {
            case "~": escape = true
            case "*": regex += ".*"
            case "?": regex += "."
            default: regex += NSRegularExpression.escapedPattern(for: String(ch))
            }
        }
        regex += "$"
        return s.range(of: regex, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Indices (row, col) within `range` matching every (range, criterion) pair.
    func conditionalCells(_ pairs: [(Expr, Expr)]) -> [(Int, Int)]? {
        var grids: [[[CellValue]]] = []
        var criteria: [CellValue] = []
        for (r, c) in pairs {
            guard let g = grid(r) else { return nil }
            grids.append(g)
            criteria.append(evaluate(c))
        }
        guard let first = grids.first else { return [] }
        var hits: [(Int, Int)] = []
        for r in 0..<first.count {
            for c in 0..<first[r].count {
                var ok = true
                for (k, g) in grids.enumerated() {
                    guard r < g.count, c < g[r].count, matches(g[r][c], criterion: criteria[k]) else { ok = false; break }
                }
                if ok { hits.append((r, c)) }
            }
        }
        return hits
    }

    // MARK: Functions

    func call(_ name: String, _ args: [Expr]) -> CellValue {
        func agg(_ f: ([Double]) -> CellValue) -> CellValue {
            switch numbers(args) {
            case .success(let ns): return f(ns)
            case .failure(let e): return e
            }
        }
        func n(_ i: Int) -> Double? { numArg(args, i) }
        func s(_ i: Int) -> CellValue { arg(args, i) }
        func errorIn(_ vs: CellValue...) -> CellValue? {
            for v in vs { if case .error = v { return v } }
            return nil
        }
        func round(_ x: Double, _ digits: Double, _ mode: FloatingPointRoundingRule) -> Double {
            let f = pow(10, digits.rounded(.towardZero))
            let scaled = (x * f * 1e9).rounded() / 1e9  // absorb binary noise like 2.675 -> 2.67499999
            return scaled.rounded(mode) / f
        }

        switch name {
        // Aggregates
        case "SUM": return agg { .number($0.reduce(0, +)) }
        case "PRODUCT": return agg { .number($0.isEmpty ? 0 : $0.reduce(1, *)) }
        case "AVERAGE": return agg { $0.isEmpty ? .error("#DIV/0!") : .number($0.reduce(0, +) / Double($0.count)) }
        case "MIN": return agg { .number($0.min() ?? 0) }
        case "MAX": return agg { .number($0.max() ?? 0) }
        case "MEDIAN":
            return agg { ns in
                guard !ns.isEmpty else { return .error("#NUM!") }
                let sorted = ns.sorted()
                let m = sorted.count / 2
                return .number(sorted.count % 2 == 1 ? sorted[m] : (sorted[m - 1] + sorted[m]) / 2)
            }
        case "STDEV", "STDEV.S", "STDEV.P", "VAR", "VAR.S", "VAR.P":
            return agg { ns in
                let population = name.hasSuffix(".P")
                guard ns.count > (population ? 0 : 1) else { return .error("#DIV/0!") }
                let mean = ns.reduce(0, +) / Double(ns.count)
                let v = ns.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(ns.count - (population ? 0 : 1))
                return .number(name.hasPrefix("VAR") ? v : v.squareRoot())
            }
        case "COUNT":
            return .number(Double(values(args).filter { v, fromRange in
                if case .number = v { return true }
                if !fromRange, case .text(let t) = v { return CellInput.parseNumber(t) != nil }
                if !fromRange, case .bool = v { return true }
                return false
            }.count))
        case "COUNTA": return .number(Double(values(args).filter { $0.value != .empty }.count))
        case "COUNTBLANK": return .number(Double(values(args).filter { $0.value == .empty || $0.value == .text("") }.count))

        // Logic
        case "IF":
            let c = s(0)
            if case .error = c { return c }
            guard let b = bool(c) else { return .error("#VALUE!") }
            if b { return args.count > 1 ? evaluate(args[1]) : .bool(true) }
            return args.count > 2 ? evaluate(args[2]) : .bool(false)
        case "IFS":
            var i = 0
            while i + 1 < args.count {
                let c = evaluate(args[i])
                if case .error = c { return c }
                if bool(c) == true { return evaluate(args[i + 1]) }
                i += 2
            }
            return .error("#N/A")
        case "IFERROR":
            let v = s(0)
            if case .error = v { return s(1) }
            return v
        case "IFNA":
            let v = s(0)
            if v == .error("#N/A") { return s(1) }
            return v
        case "AND", "OR", "XOR":
            var result = name == "AND"
            var count = 0
            for (v, _) in values(args) {
                if case .error = v { return v }
                if case .text = v { continue }
                if v == .empty { continue }
                guard let b = bool(v) else { continue }
                count += 1
                switch name {
                case "AND": result = result && b
                case "OR": result = result || b
                default: result = result != b
                }
            }
            return count == 0 ? .error("#VALUE!") : .bool(result)
        case "NOT":
            guard let b = bool(s(0)) else { return .error("#VALUE!") }
            return .bool(!b)
        case "TRUE": return .bool(true)
        case "FALSE": return .bool(false)
        case "SWITCH":
            guard !args.isEmpty else { return .error("#N/A") }
            let target = s(0)
            var i = 1
            while i + 1 < args.count {
                if compare(evaluate(args[i]), target) == 0 { return evaluate(args[i + 1]) }
                i += 2
            }
            return i < args.count ? evaluate(args[i]) : .error("#N/A")

        // Math
        case "ABS": return n(0).map { .number(abs($0)) } ?? .error("#VALUE!")
        case "ROUND", "ROUNDUP", "ROUNDDOWN":
            guard let x = n(0), let d = numArg(args, 1, default: 0) else { return .error("#VALUE!") }
            let mode: FloatingPointRoundingRule = name == "ROUND" ? .toNearestOrAwayFromZero : (name == "ROUNDUP" ? .awayFromZero : .towardZero)
            return .number(round(x, d, mode))
        case "INT": return n(0).map { .number(floor($0)) } ?? .error("#VALUE!")
        case "TRUNC":
            guard let x = n(0), let d = numArg(args, 1, default: 0) else { return .error("#VALUE!") }
            return .number(round(x, d, .towardZero))
        case "MOD":
            guard let x = n(0), let y = n(1) else { return .error("#VALUE!") }
            if y == 0 { return .error("#DIV/0!") }
            return .number(x - y * floor(x / y))
        case "SQRT":
            guard let x = n(0) else { return .error("#VALUE!") }
            return x < 0 ? .error("#NUM!") : .number(x.squareRoot())
        case "POWER":
            guard let x = n(0), let y = n(1) else { return .error("#VALUE!") }
            return binary("^", .number(x), .number(y))
        case "EXP": return n(0).map { .number(Foundation.exp($0)) } ?? .error("#VALUE!")
        case "LN":
            guard let x = n(0), x > 0 else { return .error("#NUM!") }
            return .number(Foundation.log(x))
        case "LOG10":
            guard let x = n(0), x > 0 else { return .error("#NUM!") }
            return .number(Foundation.log10(x))
        case "LOG":
            guard let x = n(0), let b = numArg(args, 1, default: 10), x > 0, b > 0, b != 1 else { return .error("#NUM!") }
            return .number(Foundation.log(x) / Foundation.log(b))
        case "PI": return .number(Double.pi)
        case "SIGN": return n(0).map { .number($0 > 0 ? 1 : ($0 < 0 ? -1 : 0)) } ?? .error("#VALUE!")
        case "CEILING", "FLOOR", "MROUND":
            guard let x = n(0), let m = numArg(args, 1, default: 1) else { return .error("#VALUE!") }
            if m == 0 { return .number(0) }
            let q = x / m
            let r = name == "CEILING" ? ceil(q - 1e-12) : (name == "FLOOR" ? floor(q + 1e-12) : q.rounded())
            return .number(r * m)

        // Text
        case "LEN": return .number(Double(text(s(0)).count))
        case "UPPER": return .text(text(s(0)).uppercased())
        case "LOWER": return .text(text(s(0)).lowercased())
        case "PROPER": return .text(text(s(0)).capitalized)
        case "TRIM":
            return .text(text(s(0)).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " "))
        case "LEFT", "RIGHT":
            let t = text(s(0))
            guard let k = numArg(args, 1, default: 1), k >= 0 else { return .error("#VALUE!") }
            guard let count = k.clampedInt else { return .error("#VALUE!") }
            return .text(String(name == "LEFT" ? t.prefix(count) : t.suffix(count)))
        case "MID":
            let t = Array(text(s(0)))
            guard let start = n(1)?.clampedInt, let len = n(2)?.clampedInt, start >= 1, len >= 0 else { return .error("#VALUE!") }
            let a = min(t.count, start - 1), b = min(t.count, a + len)
            return .text(String(t[a..<b]))
        case "CONCAT", "CONCATENATE":
            var out = ""
            for (v, _) in values(args) {
                if case .error = v { return v }
                out += text(v)
            }
            return .text(out)
        case "TEXTJOIN":
            guard args.count >= 3 else { return .error("#VALUE!") }
            let sep = text(s(0))
            let skipEmpty = bool(s(1)) ?? true
            var parts: [String] = []
            for (v, _) in values(Array(args.dropFirst(2))) {
                if case .error = v { return v }
                let t = text(v)
                if skipEmpty && t.isEmpty { continue }
                parts.append(t)
            }
            return .text(parts.joined(separator: sep))
        case "SUBSTITUTE":
            let t = text(s(0)), old = text(s(1)), new = text(s(2))
            guard !old.isEmpty else { return .text(t) }
            if let w = n(3), args.count > 3 {
                guard let which = w.clampedInt else { return .error("#VALUE!") }
                var count = 0
                var result = ""
                var rest = Substring(t)
                while let r = rest.range(of: old) {
                    count += 1
                    result += rest[..<r.lowerBound]
                    result += count == which ? new : old
                    rest = rest[r.upperBound...]
                }
                return .text(result + rest)
            }
            return .text(t.replacingOccurrences(of: old, with: new))
        case "FIND", "SEARCH":
            let needle = text(s(0)), hay = text(s(1))
            guard let startArg = (numArg(args, 2, default: 1) ?? 1).clampedInt else { return .error("#VALUE!") }
            let start = max(1, startArg)
            guard start <= hay.count + 1 else { return .error("#VALUE!") }
            let from = hay.index(hay.startIndex, offsetBy: start - 1)
            let options: String.CompareOptions = name == "SEARCH" ? [.caseInsensitive] : []
            guard let r = hay.range(of: needle, options: options, range: from..<hay.endIndex) else { return .error("#VALUE!") }
            return .number(Double(hay.distance(from: hay.startIndex, to: r.lowerBound) + 1))
        case "REPT":
            let t = text(s(0))
            // Excel's cell limit is 32,767 characters; a longer result is #VALUE!.
            guard let k = n(1), k >= 0, Double(t.count) * k.rounded(.towardZero) <= 32767, let count = k.clampedInt else {
                return .error("#VALUE!")
            }
            return .text(t.isEmpty ? "" : String(repeating: t, count: count))
        case "EXACT": return .bool(text(s(0)) == text(s(1)))
        case "VALUE":
            let v = s(0)
            if case .number = v { return v }
            return CellInput.parseNumber(text(v).trimmingCharacters(in: .whitespaces)).map(CellValue.number) ?? .error("#VALUE!")
        case "TEXT":
            let v = s(0)
            if let e = errorIn(v) { return e }
            guard let x = number(v) else { return .text(text(v)) }
            return .text(NumberFormat.format(x, code: text(s(1)), date1904: host.date1904))

        // Conditional aggregates
        case "SUMIF", "AVERAGEIF", "COUNTIF":
            guard args.count >= 2, let hits = conditionalCells([(args[0], args[1])]) else { return .error("#VALUE!") }
            if name == "COUNTIF" { return .number(Double(hits.count)) }
            guard let target = grid(args.count > 2 ? args[2] : args[0]) else { return .error("#VALUE!") }
            let ns = hits.compactMap { (r, c) -> Double? in
                guard r < target.count, c < target[r].count else { return nil }
                return target[r][c].number
            }
            if name == "SUMIF" { return .number(ns.reduce(0, +)) }
            return ns.isEmpty ? .error("#DIV/0!") : .number(ns.reduce(0, +) / Double(ns.count))
        case "SUMIFS", "AVERAGEIFS", "MAXIFS", "MINIFS", "COUNTIFS":
            let counting = name == "COUNTIFS"
            let offset = counting ? 0 : 1
            guard args.count >= offset + 2, (args.count - offset) % 2 == 0 else { return .error("#VALUE!") }
            var pairs: [(Expr, Expr)] = []
            var i = offset
            while i + 1 < args.count { pairs.append((args[i], args[i + 1])); i += 2 }
            guard let hits = conditionalCells(pairs) else { return .error("#VALUE!") }
            if counting { return .number(Double(hits.count)) }
            guard let target = grid(args[0]) else { return .error("#VALUE!") }
            let ns = hits.compactMap { (r, c) -> Double? in
                guard r < target.count, c < target[r].count else { return nil }
                return target[r][c].number
            }
            switch name {
            case "SUMIFS": return .number(ns.reduce(0, +))
            case "MAXIFS": return .number(ns.max() ?? 0)
            case "MINIFS": return .number(ns.min() ?? 0)
            default: return ns.isEmpty ? .error("#DIV/0!") : .number(ns.reduce(0, +) / Double(ns.count))
            }

        // Lookup
        case "VLOOKUP", "HLOOKUP":
            guard args.count >= 3, let table = grid(args[1]), let index = n(2)?.clampedInt else { return .error("#VALUE!") }
            let key = s(0)
            let exact = args.count > 3 ? !(bool(s(3)) ?? true) : false
            let vertical = name == "VLOOKUP"
            let count = vertical ? table.count : (table.first?.count ?? 0)
            let k = index - 1
            guard k >= 0, k < (vertical ? (table.first?.count ?? 0) : table.count) else { return .error("#REF!") }
            func keyAt(_ i: Int) -> CellValue { vertical ? table[i][0] : table[0][i] }
            func valueAt(_ i: Int) -> CellValue { vertical ? table[i][k] : table[k][i] }
            if exact {
                for i in 0..<count where lookupEqual(keyAt(i), key) { return valueAt(i) }
                return .error("#N/A")
            }
            var found = -1
            for i in 0..<count {
                if compare(keyAt(i), key) <= 0 { found = i } else { break }
            }
            return found >= 0 ? valueAt(found) : .error("#N/A")
        case "MATCH":
            guard args.count >= 2, let table = grid(args[1]) else { return .error("#N/A") }
            let list = table.count == 1 ? table[0] : table.map { $0.first ?? .empty }
            let key = s(0)
            guard let mode = (numArg(args, 2, default: 1) ?? 1).clampedInt else { return .error("#N/A") }
            if mode == 0 {
                for (i, v) in list.enumerated() where lookupEqual(v, key) {
                    return .number(Double(i + 1))
                }
                return .error("#N/A")
            }
            var found = -1
            for (i, v) in list.enumerated() {
                let c = compare(v, key)
                if mode > 0 ? c <= 0 : c >= 0 { found = i } else { break }
            }
            return found >= 0 ? .number(Double(found + 1)) : .error("#N/A")
        case "INDEX":
            guard let table = grid(args.first ?? .missing) else { return .error("#REF!") }
            guard var r = (numArg(args, 1, default: 0) ?? 0).clampedInt,
                  var c = (numArg(args, 2, default: 0) ?? 0).clampedInt else { return .error("#VALUE!") }
            if table.count == 1 && args.count == 2 { c = r; r = 1 }
            if r == 0 { r = 1 }
            if c == 0 { c = 1 }
            guard r >= 1, r <= table.count, c >= 1, c <= table[r - 1].count else { return .error("#REF!") }
            return table[r - 1][c - 1]
        case "XLOOKUP":
            guard args.count >= 3, let keys = grid(args[1]), let results = grid(args[2]) else { return .error("#VALUE!") }
            let key = s(0)
            let vertical = keys.count > 1
            let list = vertical ? keys.map { $0.first ?? .empty } : (keys.first ?? [])
            for (i, v) in list.enumerated() where compare(v, key) == 0 {
                if vertical { return i < results.count ? (results[i].first ?? .empty) : .error("#N/A") }
                return i < (results.first?.count ?? 0) ? results[0][i] : .error("#N/A")
            }
            return args.count > 3 ? s(3) : .error("#N/A")

        // Dates
        case "TODAY", "NOW":
            let now = Date()
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone.current
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
            var serial = NumberFormat.serial(year: c.year!, month: c.month!, day: c.day!)
            if name == "NOW" { serial += Double(c.hour! * 3600 + c.minute! * 60 + c.second!) / 86400 }
            return .number(host.date1904 ? serial - 1462 : serial)
        case "DATE":
            guard let y = n(0)?.clampedInt, let m = n(1)?.clampedInt, let d = n(2), d.isFinite else { return .error("#VALUE!") }
            var year = y, month = m
            if year >= 0 && year < 1900 { year += 1900 }
            year += (month - 1).floorDiv(12)
            month = (month - 1).floorMod(12) + 1
            guard (1900...9999).contains(year) else { return .error("#NUM!") }
            let serial = NumberFormat.serial(year: year, month: month, day: 1) + d.rounded(.down) - 1 - (host.date1904 ? 1462 : 0)
            guard serial >= 0, serial < NumberFormat.maxSerial(date1904: host.date1904) else { return .error("#NUM!") }
            return .number(serial)
        case "YEAR", "MONTH", "DAY", "WEEKDAY", "HOUR", "MINUTE", "SECOND":
            guard let x = n(0), x >= 0 else { return .error("#VALUE!") }
            guard x < NumberFormat.maxSerial(date1904: host.date1904) else { return .error("#NUM!") }
            let p = NumberFormat.dateParts(x, date1904: host.date1904)
            switch name {
            case "YEAR": return .number(Double(p.year))
            case "MONTH": return .number(Double(p.month))
            case "DAY": return .number(Double(p.day))
            case "HOUR": return .number(Double(p.hour))
            case "MINUTE": return .number(Double(p.minute))
            case "SECOND": return .number(Double(p.second))
            default:
                guard let type = (numArg(args, 1, default: 1) ?? 1).clampedInt else { return .error("#VALUE!") }
                let w = p.weekday  // 0 = Sunday
                switch type {
                case 2: return .number(Double((w + 6) % 7 + 1))
                case 3: return .number(Double((w + 6) % 7))
                default: return .number(Double(w + 1))
                }
            }
        case "DAYS":
            guard let a = n(0), let b = n(1) else { return .error("#VALUE!") }
            return .number(floor(a) - floor(b))

        // Information
        case "ISBLANK": return .bool(s(0) == .empty)
        case "ISNUMBER": if case .number = s(0) { return .bool(true) }; return .bool(false)
        case "ISTEXT": if case .text = s(0) { return .bool(true) }; return .bool(false)
        case "ISERROR": if case .error = s(0) { return .bool(true) }; return .bool(false)
        case "ISNA": return .bool(s(0) == .error("#N/A"))
        case "NA": return .error("#N/A")

        default:
            return moreCall(name, args) ?? .error(unsupportedError)
        }
    }
}

extension Int {
    func floorDiv(_ d: Int) -> Int { Int((Double(self) / Double(d)).rounded(.down)) }
    func floorMod(_ d: Int) -> Int { self - floorDiv(d) * d }
}

extension Double {
    /// A count or position taken from a user's number: nil for NaN or infinity, otherwise truncated and held to
    /// ±1e9 so converting to Int can't trap (no sheet or string comes close to that size).
    var clampedInt: Int? {
        guard isFinite else { return nil }
        return Int(Swift.max(-1e9, Swift.min(1e9, rounded(.towardZero))))
    }
}
