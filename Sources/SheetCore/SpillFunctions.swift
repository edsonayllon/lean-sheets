import Foundation

/// The functions whose result is a block of cells: UNIQUE, FILTER, SORT, TRANSPOSE, SEQUENCE and TEXTSPLIT. A
/// formula made with one fills the cells below and beside it (see `Workbook.spillMap`); inside another function
/// the block is just that function's argument, as in SUM(UNIQUE(A1:A9)).
extension Evaluator {
    static let spillFunctions: Set<String> = ["UNIQUE", "FILTER", "SORT", "TRANSPOSE", "SEQUENCE", "TEXTSPLIT"]

    /// The most cells one of these makes. Past it the answer is #NUM!, not a sheet's worth of memory.
    static let maxSpillCells = 200_000

    /// Whether a formula has one of these functions in it, anywhere.
    static func spills(_ e: Expr) -> Bool {
        switch e {
        case .call(let name, let args): return spillFunctions.contains(name) || args.contains(where: spills)
        case .unary(_, let inner), .percent(let inner): return spills(inner)
        case .binary(_, let l, let r): return spills(l) || spills(r)
        default: return false
        }
    }

    func arrayCall(_ name: String, _ args: [Expr]) -> Result? {
        guard Evaluator.spillFunctions.contains(name) else { return nil }
        // Arguments are worked out element by element, so FILTER(A1:C9, B1:B9>5) gets a column of TRUE and FALSE.
        var each = self
        each.arrayMode = true
        func block(_ i: Int) -> [[CellValue]]? {
            guard i < args.count else { return nil }
            if case .missing = args[i] { return nil }
            return each.cells(each.eval(args[i]))
        }
        func flag(_ i: Int) -> Bool {
            guard i < args.count else { return false }
            if case .missing = args[i] { return false }
            return bool(evaluate(args[i])) ?? false
        }
        func fail(_ error: String) -> Result { .value(.error(error)) }
        func transpose(_ g: [[CellValue]]) -> [[CellValue]] {
            guard let width = g.first?.count else { return [] }
            return (0..<width).map { c in g.map { c < $0.count ? $0[c] : .empty } }
        }

        switch name {
        case "TRANSPOSE":
            guard let g = block(0) else { return fail("#VALUE!") }
            return .array(transpose(g))

        case "UNIQUE":
            // Each different row once, in the order they first appear; or, asked for, only the rows that
            // appear exactly once. With by_col, columns are compared in place of rows.
            guard var rows = block(0) else { return fail("#VALUE!") }
            let byColumn = flag(1), onlyOnce = flag(2)
            if byColumn { rows = transpose(rows) }
            // Rows are told apart by a key made from their values, so a long column takes one pass.
            func key(_ row: [CellValue]) -> String {
                row.map { v -> String in
                    switch v {
                    case .empty: return "e"
                    case .number(let n): return "n\(n == 0 ? 0 : n)"
                    case .text(let t): return "t" + t.lowercased()
                    case .bool(let b): return b ? "b1" : "b0"
                    case .error(let e): return "x" + e
                    }
                }.joined(separator: "\u{1}")
            }
            var kept: [(row: [CellValue], count: Int)] = []
            var place: [String: Int] = [:]
            for row in rows {
                let k = key(row)
                if let i = place[k] {
                    kept[i].count += 1
                } else {
                    place[k] = kept.count
                    kept.append((row, 1))
                }
            }
            var out = kept.filter { !onlyOnce || $0.count == 1 }.map(\.row)
            guard !out.isEmpty else { return fail("#CALC!") }
            if byColumn { out = transpose(out) }
            return .array(out)

        case "FILTER":
            // The rows (or, given a row of conditions, the columns) whose condition is true.
            guard let rows = block(0), let include = block(1) else { return fail("#VALUE!") }
            let conditions = include.flatMap { $0 }
            let byRow = include.count == rows.count && include.allSatisfy { $0.count == 1 }
            let byColumn = !byRow && include.count == 1 && conditions.count == (rows.first?.count ?? 0)
            guard byRow || byColumn else { return fail("#VALUE!") }
            var keep: [Bool] = []
            for c in conditions {
                if case .error = c { return .value(c) }
                guard let b = bool(c) else { return fail("#VALUE!") }
                keep.append(b)
            }
            let out = byRow
                ? zip(rows, keep).filter(\.1).map(\.0)
                : rows.map { row in zip(row, keep).filter(\.1).map(\.0) }
            guard !out.isEmpty, !(out.first?.isEmpty ?? true) else {
                // Nothing passed: what the formula says to show then, or #CALC!.
                if args.count > 2, let otherwise = block(2) { return .array(otherwise) }
                return fail("#CALC!")
            }
            return .array(out)

        case "SORT":
            // Rows in order of one of their columns (the first unless told), smallest first unless told -1.
            // Rows that tie stay in the order they were in, and empty cells go last either way.
            guard var rows = block(0) else { return fail("#VALUE!") }
            let byColumn = flag(3)
            if byColumn { rows = transpose(rows) }
            guard let index = numArg(args, 1, default: 1)?.clampedInt, let order = numArg(args, 2, default: 1)?.clampedInt,
                  order == 1 || order == -1, index >= 1, index <= (rows.first?.count ?? 0) else { return fail("#VALUE!") }
            let column = index - 1
            var sorted = rows.enumerated().sorted { a, b in
                let x = a.element[column], y = b.element[column]
                if x.isEmpty != y.isEmpty { return y.isEmpty }
                let c = compare(x, y)
                if c != 0 { return order == 1 ? c < 0 : c > 0 }
                return a.offset < b.offset
            }.map(\.element)
            if byColumn { sorted = transpose(sorted) }
            return .array(sorted)

        case "SEQUENCE":
            // Numbers counting up across each row, then down: 1, 2, 3 unless given a start and a step.
            guard let rows = numArg(args, 0)?.clampedInt, let cols = numArg(args, 1, default: 1)?.clampedInt,
                  let start = numArg(args, 2, default: 1), let step = numArg(args, 3, default: 1) else { return fail("#VALUE!") }
            guard rows >= 1, cols >= 1 else { return fail("#CALC!") }
            guard rows <= Evaluator.maxSpillCells, cols <= Evaluator.maxSpillCells, rows * cols <= Evaluator.maxSpillCells else { return fail("#NUM!") }
            return .array((0..<rows).map { r in (0..<cols).map { c in .number(start + step * Double(r * cols + c)) } })

        case "TEXTSPLIT":
            // Text cut into columns at one delimiter and, given a second, into rows. Short rows are padded with #N/A.
            guard !args.isEmpty else { return fail("#VALUE!") }
            let whole = text(evaluate(args[0]))
            func delimiter(_ i: Int) -> String? {
                guard i < args.count else { return nil }
                if case .missing = args[i] { return nil }
                let d = text(evaluate(args[i]))
                return d.isEmpty ? nil : d
            }
            let columnCut = delimiter(1), rowCut = delimiter(2)
            guard columnCut != nil || rowCut != nil else { return fail("#VALUE!") }
            let lines = rowCut.map { whole.components(separatedBy: $0) } ?? [whole]
            let rows = lines.map { line in columnCut.map { line.components(separatedBy: $0) } ?? [line] }
            let width = rows.map(\.count).max() ?? 1
            guard rows.count * width <= Evaluator.maxSpillCells else { return fail("#NUM!") }
            return .array(rows.map { row in (0..<width).map { $0 < row.count ? .text(row[$0]) : .error("#N/A") } })

        default: return nil
        }
    }
}
