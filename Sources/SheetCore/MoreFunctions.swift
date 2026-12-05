import Foundation

/// The second set of functions: the ones an AI agent or a person coming from Excel reaches for after the
/// basics. `Evaluator.call` tries these when a name isn't one of its own.
extension Evaluator {
    /// Functions here that read whole ranges, and which of their arguments do (see `rangeArguments`).
    static func moreRangeArguments(_ name: String, count: Int) -> Set<Int>?? {
        switch name {
        case "SUMPRODUCT", "SUMSQ", "GCD", "LCM", "MODE", "MODE.SNGL", "GEOMEAN", "CORREL", "SLOPE", "INTERCEPT",
             "AVERAGEA", "MAXA", "MINA":
            return .some(nil)
        case "XMATCH": return [1]
        case "LOOKUP": return [1, 2]
        case "SUBTOTAL": return Set(1..<max(1, count))
        case "YEARFRAC", "DAYS360", "ISOWEEKNUM", "TEXTBEFORE", "TEXTAFTER", "FIXED", "NUMBERVALUE": return []
        case "LARGE", "SMALL", "PERCENTILE", "PERCENTILE.INC", "QUARTILE", "QUARTILE.INC", "IRR", "ROW", "COLUMN",
             "ROWS", "COLUMNS":
            return [0]
        case "RANK", "RANK.EQ": return [1]
        case "NPV": return Set(1..<max(1, count))
        case "NETWORKDAYS", "WORKDAY": return [2]
        case "QUOTIENT", "FACT", "EVEN", "ODD", "RAND", "RANDBETWEEN", "SIN", "COS", "TAN", "ASIN", "ACOS", "ATAN",
             "ATAN2", "RADIANS", "DEGREES", "ISEVEN", "ISODD", "COMBIN", "CHOOSE", "EOMONTH", "EDATE", "DATEDIF",
             "WEEKNUM", "TIME", "DATEVALUE", "PMT", "FV", "PV", "NPER", "RATE", "REPLACE", "CHAR", "CODE", "CLEAN",
             "T", "N", "ISLOGICAL", "ISNONTEXT":
            return []
        default: return .none
        }
    }

    /// Results that are references, not values: a function like SUM can then read the cells they name.
    func referenceCall(_ name: String, _ args: [Expr]) -> Result? {
        switch name {
        case "INDIRECT":
            // The text of a reference ("B2", "Sheet2!A1:C9"), made into that reference.
            guard case .text(let text) = arg(args, 0) else { return .value(.error("#REF!")) }
            switch Formula.parse(text.trimmingCharacters(in: .whitespaces)) {
            case .ref(let r): return eval(.ref(r))
            case .range(let a, let b): return eval(.range(a, b))
            default: return .value(.error("#REF!"))
            }
        case "OFFSET":
            // A range moved down and across from another, and optionally given a new height and width.
            guard !args.isEmpty, case .range(let s, let rows, let cols) = eval(args[0]) else { return .value(.error("#VALUE!")) }
            guard let down = numArg(args, 1, default: 0)?.clampedInt, let across = numArg(args, 2, default: 0)?.clampedInt,
                  let height = numArg(args, 3, default: Double(rows.count))?.clampedInt,
                  let width = numArg(args, 4, default: Double(cols.count))?.clampedInt else { return .value(.error("#VALUE!")) }
            let row = rows.lowerBound + down, col = cols.lowerBound + across
            guard height >= 1, width >= 1, row >= 0, col >= 0, row + height <= 1_048_576, col + width <= 16_384 else {
                return .value(.error("#REF!"))
            }
            return .range(sheet: s, rows: row...(row + height - 1), cols: col...(col + width - 1))
        default: return nil
        }
    }

    /// Just the numbers in what the arguments hold, as SUM takes them.
    private func plainNumbers(_ args: [Expr]) -> [Double]? {
        if case .success(let ns) = numbers(args) { return ns }
        return nil
    }

    private func day(_ args: [Expr], _ i: Int) -> Double? {
        guard let x = numArg(args, i), x >= 0, x < NumberFormat.maxSerial(date1904: host.date1904) else { return nil }
        return x.rounded(.down)
    }

    /// The day number of a year, month and day, with months past December or before January carried into
    /// the year and a day past the month's end held at its last day.
    private func dayNumber(year: Int, month: Int, day: Int) -> Double {
        let y = year + (month - 1).floorDiv(12), m = (month - 1).floorMod(12) + 1
        let first = NumberFormat.serial(year: y, month: m, day: 1)
        let next = NumberFormat.serial(year: y + m / 12, month: m % 12 + 1, day: 1)
        return first + Double(min(day, Int(next - first))) - 1 - (host.date1904 ? 1462 : 0)
    }

    /// Whether two values are the same kind of thing (both numbers, both text), so one can be looked up among the other.
    private func sameKind(_ a: CellValue, _ b: CellValue) -> Bool {
        switch (a, b) {
        case (.number, .number), (.text, .text), (.bool, .bool): return true
        default: return false
        }
    }

    private func days360(_ start: Double, _ end: Double, european: Bool) -> Double {
        let p = NumberFormat.dateParts(start, date1904: host.date1904), q = NumberFormat.dateParts(end, date1904: host.date1904)
        var d1 = p.day, d2 = q.day
        if european {
            d1 = min(d1, 30)
            d2 = min(d2, 30)
        } else {
            // A start on the last day of February counts as the 30th, as a 31st does; an end on the 31st
            // counts as the 30th when the start is on the 30th or later.
            let startEndsFebruary = p.month == 2 && dayNumber(year: p.year, month: 2, day: 31) == start
            if startEndsFebruary || d1 == 31 { d1 = 30 }
            if d2 == 31, d1 >= 30 { d2 = 30 }
        }
        return Double((q.year - p.year) * 360 + (q.month - p.month) * 30 + (d2 - d1))
    }

    private func isWeekend(_ serial: Double) -> Bool {
        let w = NumberFormat.dateParts(serial, date1904: host.date1904).weekday  // 0 is Sunday
        return w == 0 || w == 6
    }

    func moreCall(_ name: String, _ args: [Expr]) -> CellValue? {
        func n(_ i: Int) -> Double? { numArg(args, i) }
        func opt(_ i: Int, _ d: Double) -> Double? { numArg(args, i, default: d) }
        let value = CellValue.error("#VALUE!"), num = CellValue.error("#NUM!")
        /// A finished number, or #NUM! where the sum ran off to infinity or made no sense.
        func finite(_ x: Double) -> CellValue { x.isFinite ? .number(x) : num }

        switch name {
        // Math
        case "SUMPRODUCT":
            // Each argument is worked out element by element, so SUMPRODUCT((A1:A9>1)*B1:B9) counts as in Excel.
            var each = self
            each.arrayMode = true
            let grids = args.map { each.cells(each.eval($0)) }
            guard let first = grids.first else { return value }
            guard grids.allSatisfy({ $0.count == first.count && $0.first?.count == first.first?.count }) else { return value }
            var total = 0.0
            for r in first.indices {
                for c in first[r].indices {
                    var product = 1.0
                    for g in grids {
                        switch g[r][c] {
                        case .number(let x): product *= x
                        case .error: return g[r][c]
                        default: product = 0  // text, TRUE and blanks count as nothing
                        }
                    }
                    total += product
                }
            }
            return .number(total)
        case "SUMSQ":
            guard let ns = plainNumbers(args) else { return value }
            return .number(ns.reduce(0) { $0 + $1 * $1 })
        case "QUOTIENT":
            guard let a = n(0), let b = n(1) else { return value }
            return b == 0 ? .error("#DIV/0!") : .number((a / b).rounded(.towardZero))
        case "GCD", "LCM":
            guard let ns = plainNumbers(args), !ns.isEmpty else { return value }
            guard ns.allSatisfy({ $0 >= 0 && $0 < 9e15 }) else { return num }
            func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
            let ints = ns.map { Int($0) }
            if name == "GCD" { return .number(Double(ints.reduce(0, gcd))) }
            var lcm = 1.0
            for i in ints {
                if i == 0 { return .number(0) }
                lcm = lcm / Double(gcd(Int(lcm), i)) * Double(i)
                guard lcm < 9e15 else { return num }
            }
            return .number(lcm)
        case "FACT":
            guard let x = n(0) else { return value }
            guard x >= 0, x <= 170 else { return num }
            return .number((1...max(1, Int(x))).reduce(1.0) { $0 * Double($1) })
        case "COMBIN":
            guard let total = n(0)?.rounded(.down), let chosen = n(1)?.rounded(.down) else { return value }
            guard total >= 0, chosen >= 0, chosen <= total else { return num }
            var result = 1.0
            for i in 0..<Int(min(chosen, total - chosen, 1e6)) { result = result * (total - Double(i)) / Double(i + 1) }
            return finite(result.rounded())
        case "EVEN", "ODD":
            guard let x = n(0) else { return value }
            var up = x.magnitude.rounded(.up)
            let wantOdd = name == "ODD"
            if (up.truncatingRemainder(dividingBy: 2) == 1) != wantOdd { up += 1 }
            return .number(x < 0 ? -up : up)
        case "ISEVEN", "ISODD":
            guard let x = n(0) else { return value }
            let odd = x.rounded(.towardZero).truncatingRemainder(dividingBy: 2) != 0
            return .bool(name == "ISODD" ? odd : !odd)
        case "RAND": return .number(Double.random(in: 0..<1))
        case "RANDBETWEEN":
            guard let low = n(0)?.rounded(.up), let high = n(1)?.rounded(.down) else { return value }
            guard low <= high, low.magnitude < 9e15, high.magnitude < 9e15 else { return num }
            return .number(Double(Int.random(in: Int(low)...Int(high))))
        case "SIN": return n(0).map { finite(sin($0)) } ?? value
        case "COS": return n(0).map { finite(cos($0)) } ?? value
        case "TAN": return n(0).map { finite(tan($0)) } ?? value
        case "ASIN": return n(0).map { finite(asin($0)) } ?? value
        case "ACOS": return n(0).map { finite(acos($0)) } ?? value
        case "ATAN": return n(0).map { finite(atan($0)) } ?? value
        case "ATAN2":
            guard let x = n(0), let y = n(1) else { return value }
            return x == 0 && y == 0 ? .error("#DIV/0!") : .number(atan2(y, x))
        case "RADIANS": return n(0).map { .number($0 * .pi / 180) } ?? value
        case "DEGREES": return n(0).map { .number($0 * 180 / .pi) } ?? value

        // Statistics
        case "LARGE", "SMALL":
            guard args.count == 2, let ns = plainNumbers([args[0]]), let k = n(1)?.clampedInt else { return value }
            guard k >= 1, k <= ns.count else { return num }
            let sorted = ns.sorted()
            return .number(name == "LARGE" ? sorted[sorted.count - k] : sorted[k - 1])
        case "RANK", "RANK.EQ":
            guard args.count >= 2, let x = n(0), let ns = plainNumbers([args[1]]) else { return value }
            guard ns.contains(x) else { return .error("#N/A") }
            let ascending = (opt(2, 0) ?? 0) != 0
            return .number(Double(ns.filter { ascending ? $0 < x : $0 > x }.count + 1))
        case "PERCENTILE", "PERCENTILE.INC", "QUARTILE", "QUARTILE.INC":
            guard args.count == 2, let ns = plainNumbers([args[0]]), var k = n(1) else { return value }
            if name.hasPrefix("QUARTILE") { k = k.rounded(.down) / 4 }
            guard !ns.isEmpty, k >= 0, k <= 1 else { return num }
            let sorted = ns.sorted()
            let position = k * Double(sorted.count - 1)
            let below = Int(position.rounded(.down)), above = min(below + 1, sorted.count - 1)
            return .number(sorted[below] + (sorted[above] - sorted[below]) * (position - Double(below)))
        case "MODE", "MODE.SNGL":
            guard let ns = plainNumbers(args) else { return value }
            var counts: [Double: Int] = [:]
            for x in ns { counts[x, default: 0] += 1 }
            let most = counts.values.max() ?? 0
            guard most > 1, let first = ns.first(where: { counts[$0] == most }) else { return .error("#N/A") }
            return .number(first)
        case "GEOMEAN":
            guard let ns = plainNumbers(args), !ns.isEmpty else { return value }
            guard ns.allSatisfy({ $0 > 0 }) else { return num }
            return .number(exp(ns.reduce(0) { $0 + log($1) } / Double(ns.count)))
        case "CORREL", "SLOPE", "INTERCEPT":
            // Pairs where both cells hold a number. SLOPE and INTERCEPT take the ys first.
            guard args.count == 2, let a = grid(args[0]), let b = grid(args[1]) else { return value }
            let first = a.flatMap { $0 }, second = b.flatMap { $0 }
            guard first.count == second.count else { return .error("#N/A") }
            var xs: [Double] = [], ys: [Double] = []
            for (p, q) in zip(first, second) {
                if case .error = p { return p }
                if case .error = q { return q }
                if case .number(let x) = p, case .number(let y) = q { xs.append(x); ys.append(y) }
            }
            if name != "CORREL" { swap(&xs, &ys) }
            guard xs.count >= 2 else { return .error("#DIV/0!") }
            let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
            var sxy = 0.0, sxx = 0.0, syy = 0.0
            for (x, y) in zip(xs, ys) { sxy += (x - mx) * (y - my); sxx += (x - mx) * (x - mx); syy += (y - my) * (y - my) }
            switch name {
            case "CORREL": return sxx == 0 || syy == 0 ? .error("#DIV/0!") : .number(sxy / (sxx * syy).squareRoot())
            case "SLOPE": return sxx == 0 ? .error("#DIV/0!") : .number(sxy / sxx)
            default: return sxx == 0 ? .error("#DIV/0!") : .number(my - sxy / sxx * mx)
            }

        case "AVERAGEA", "MAXA", "MINA":
            // Like AVERAGE, MAX and MIN, with text counted as 0 and TRUE as 1.
            var ns: [Double] = []
            for (v, _) in values(args) {
                switch v {
                case .number(let x): ns.append(x)
                case .bool(let b): ns.append(b ? 1 : 0)
                case .text: ns.append(0)
                case .error: return v
                case .empty: continue
                }
            }
            if name == "AVERAGEA" { return ns.isEmpty ? .error("#DIV/0!") : .number(ns.reduce(0, +) / Double(ns.count)) }
            return .number((name == "MAXA" ? ns.max() : ns.min()) ?? 0)
        case "SUBTOTAL":
            // One of eleven totals, picked by number. 101 to 111 are the same ones, for sheets with hidden
            // rows, which Lean Sheets doesn't have.
            let kinds = ["AVERAGE", "COUNT", "COUNTA", "MAX", "MIN", "PRODUCT", "STDEV", "STDEV.P", "SUM", "VAR", "VAR.P"]
            guard args.count >= 2, let which = n(0)?.clampedInt else { return value }
            let index = (which > 100 ? which - 100 : which) - 1
            guard kinds.indices.contains(index) else { return value }
            return call(kinds[index], Array(args.dropFirst()))

        // Looking things up
        case "XMATCH":
            // Where a value is in a row or column: exactly (0), or else the next smaller (-1) or larger (1),
            // or by wildcard (2); from the start, or with -1 from the end.
            guard args.count >= 2, let table = grid(args[1]) else { return .error("#N/A") }
            let list = table.count == 1 ? table[0] : table.map { $0.first ?? .empty }
            let key = arg(args, 0)
            guard let mode = opt(2, 0)?.clampedInt, let search = opt(3, 1)?.clampedInt else { return value }
            let order = search < 0 ? Array(list.indices.reversed()) : Array(list.indices)
            for i in order where mode == 2 ? lookupEqual(list[i], key) : compare(list[i], key) == 0 && sameKind(list[i], key) {
                return .number(Double(i + 1))
            }
            guard mode == 1 || mode == -1 else { return .error("#N/A") }
            var best: Int?
            for i in order where sameKind(list[i], key) {
                let c = compare(list[i], key)
                guard mode == 1 ? c > 0 : c < 0 else { continue }
                if let b = best, mode == 1 ? compare(list[i], list[b]) >= 0 : compare(list[i], list[b]) <= 0 { continue }
                best = i
            }
            return best.map { .number(Double($0 + 1)) } ?? .error("#N/A")
        case "LOOKUP":
            // The last entry of a sorted row or column that isn't past the value, or what's beside it in another.
            guard args.count >= 2, let table = grid(args[1]) else { return .error("#N/A") }
            let wide = (table.first?.count ?? 0) > table.count
            let keys = wide ? table.first ?? [] : table.map { $0.first ?? .empty }
            var results = wide ? table.last ?? [] : table.map { $0.last ?? .empty }
            if args.count > 2, let other = grid(args[2]) { results = other.count == 1 ? other[0] : other.map { $0.first ?? .empty } }
            let key = arg(args, 0)
            var found: Int?
            for (i, k) in keys.enumerated() where sameKind(k, key) {
                if compare(k, key) <= 0 { found = i } else { break }
            }
            guard let found, results.indices.contains(found) else { return .error("#N/A") }
            return results[found]
        case "ROW", "COLUMN":
            if args.isEmpty {
                guard let cell else { return value }
                return .number(Double((name == "ROW" ? cell.row : cell.col) + 1))
            }
            guard case .range(_, let rows, let cols) = eval(args[0]) else { return value }
            return .number(Double((name == "ROW" ? rows.lowerBound : cols.lowerBound) + 1))
        case "ROWS", "COLUMNS":
            guard !args.isEmpty else { return value }
            let cells = cells(eval(args[0]))
            return .number(Double(name == "ROWS" ? cells.count : cells.first?.count ?? 0))
        case "CHOOSE":
            guard let which = n(0)?.clampedInt, which >= 1, which < args.count else { return value }
            return evaluate(args[which])

        // Dates
        case "EDATE", "EOMONTH":
            guard let start = day(args, 0), let months = n(1)?.rounded(.towardZero), months.magnitude < 120_000 else { return value }
            let p = NumberFormat.dateParts(start, date1904: host.date1904)
            let serial = name == "EDATE"
                ? dayNumber(year: p.year, month: p.month + Int(months), day: p.day)
                : dayNumber(year: p.year, month: p.month + Int(months), day: 31)
            return serial >= 0 && serial < NumberFormat.maxSerial(date1904: host.date1904) ? .number(serial) : num
        case "DATEDIF":
            guard let start = day(args, 0), let end = day(args, 1), case .text(let unit) = arg(args, 2) else { return value }
            guard start <= end else { return num }
            let a = NumberFormat.dateParts(start, date1904: host.date1904), b = NumberFormat.dateParts(end, date1904: host.date1904)
            // Whole months between the two, counting one only once its day of the month is reached.
            let months = (b.year - a.year) * 12 + b.month - a.month - (b.day < a.day ? 1 : 0)
            switch unit.uppercased() {
            case "D": return .number(end - start)
            case "M": return .number(Double(months))
            case "Y": return .number(Double(months / 12))
            case "YM": return .number(Double(months % 12))
            case "MD": return .number(end - dayNumber(year: a.year, month: a.month + months, day: a.day))
            case "YD": return .number(end - dayNumber(year: a.year + months / 12, month: a.month, day: a.day))
            default: return num
            }
        case "WEEKNUM":
            guard let date = day(args, 0), let type = opt(1, 1)?.clampedInt else { return value }
            guard type == 1 || type == 2 else { return num }
            let p = NumberFormat.dateParts(date, date1904: host.date1904)
            let jan1 = dayNumber(year: p.year, month: 1, day: 1)
            // How far into its week January 1 falls: weeks start on Sunday (type 1) or Monday (type 2).
            let lead = (NumberFormat.dateParts(jan1, date1904: host.date1904).weekday + (type == 2 ? 6 : 0)) % 7
            return .number(((date - jan1 + Double(lead)) / 7).rounded(.down) + 1)
        case "TIME":
            guard let h = n(0), let m = n(1), let s = n(2) else { return value }
            let seconds = h.rounded(.towardZero) * 3600 + m.rounded(.towardZero) * 60 + s.rounded(.towardZero)
            guard seconds >= 0, seconds.isFinite else { return num }
            return .number(seconds.truncatingRemainder(dividingBy: 86400) / 86400)
        case "DATEVALUE":
            guard case .text(let text) = arg(args, 0), let serial = CellInput.parseDate(text.trimmingCharacters(in: .whitespaces)) else { return value }
            return .number(serial.rounded(.down) - (host.date1904 ? 1462 : 0))
        case "NETWORKDAYS", "WORKDAY":
            guard let start = day(args, 0), let second = n(1)?.rounded(.towardZero), second.magnitude < 4_000_000 else { return value }
            var holidays = Set<Double>()
            if args.count > 2 {
                for (v, _) in values([args[2]]) {
                    if case .error = v { return v }
                    if case .number(let h) = v { holidays.insert(h.rounded(.down)) }
                }
            }
            func works(_ d: Double) -> Bool { !isWeekend(d) && !holidays.contains(d) }
            if name == "NETWORKDAYS" {
                // Working days from one date to the other, both counted; backwards, the count is negative.
                let low = min(start, second), high = max(start, second)
                guard high - low < 4_000_000 else { return num }
                var count = 0.0
                var d = low
                while d <= high { if works(d) { count += 1 }; d += 1 }
                return .number(start <= second ? count : -count)
            }
            var d = start, left = Int(second.magnitude)
            let step: Double = second < 0 ? -1 : 1
            while left > 0 {
                d += step
                guard d >= 0, d < NumberFormat.maxSerial(date1904: host.date1904) else { return num }
                if works(d) { left -= 1 }
            }
            return .number(d)

        case "ISOWEEKNUM":
            // The week its Thursday falls in, counting from the year's first Thursday.
            guard let date = day(args, 0) else { return value }
            let weekday = (NumberFormat.dateParts(date, date1904: host.date1904).weekday + 6) % 7  // 0 is Monday
            let thursday = date - Double(weekday) + 3
            let year = NumberFormat.dateParts(thursday, date1904: host.date1904).year
            return .number(((thursday - dayNumber(year: year, month: 1, day: 1)) / 7).rounded(.down) + 1)
        case "DAYS360":
            // Days between two dates as if every month had 30 days, the American way or (TRUE) the European.
            guard let start = day(args, 0), let end = day(args, 1) else { return value }
            let european = bool(args.count > 2 ? arg(args, 2) : .bool(false)) ?? false
            return .number(days360(start, end, european: european))
        case "YEARFRAC":
            guard let a = day(args, 0), let b = day(args, 1), let basis = opt(2, 0)?.clampedInt else { return value }
            let start = min(a, b), end = max(a, b)
            switch basis {
            case 0: return .number(days360(start, end, european: false) / 360)
            case 2: return .number((end - start) / 360)
            case 3: return .number((end - start) / 365)
            case 4: return .number(days360(start, end, european: true) / 360)
            case 1:
                // Actual days over the length of the year: the year's own, a leap year's if the span of up
                // to a year crosses a February 29, or the average of the years a longer span touches.
                let p = NumberFormat.dateParts(start, date1904: host.date1904), q = NumberFormat.dateParts(end, date1904: host.date1904)
                func leap(_ y: Int) -> Bool { (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 }
                let length: Double
                if p.year == q.year {
                    length = leap(p.year) ? 366 : 365
                } else if end <= dayNumber(year: p.year + 1, month: p.month, day: p.day) {
                    let crosses = (leap(p.year) && start <= dayNumber(year: p.year, month: 2, day: 29))
                        || (leap(q.year) && end >= dayNumber(year: q.year, month: 2, day: 29))
                    length = crosses ? 366 : 365
                } else {
                    length = Double((p.year...q.year).reduce(0) { $0 + (leap($1) ? 366 : 365) }) / Double(q.year - p.year + 1)
                }
                return .number((end - start) / length)
            default: return num
            }

        // Money over time
        case "PMT", "FV", "PV", "NPER":
            // Rate per period, then three of: periods, payment, present value, future value; then when payments fall.
            guard let rate = n(0), let b = n(1), let c = n(2), let d = opt(3, 0), let type = opt(4, 0) else { return value }
            let due = type != 0 ? 1.0 : 0.0
            switch name {
            case "PMT":  // (rate, periods, present, future)
                guard b != 0 else { return num }
                if rate == 0 { return .number(-(c + d) / b) }
                let q = pow(1 + rate, b)
                return finite(-(rate * (c * q + d)) / ((1 + rate * due) * (q - 1)))
            case "FV":  // (rate, periods, payment, present)
                if rate == 0 { return .number(-(d + c * b)) }
                let q = pow(1 + rate, b)
                return finite(-(d * q + c * (1 + rate * due) * (q - 1) / rate))
            case "PV":  // (rate, periods, payment, future)
                if rate == 0 { return .number(-(d + c * b)) }
                let q = pow(1 + rate, b)
                return finite(-(d + c * (1 + rate * due) * (q - 1) / rate) / q)
            default:  // NPER (rate, payment, present, future)
                if rate == 0 { return b == 0 ? num : .number(-(c + d) / b) }
                let top = b * (1 + rate * due) - d * rate, bottom = b * (1 + rate * due) + c * rate
                guard bottom != 0, top / bottom > 0, rate > -1 else { return num }
                return finite(log(top / bottom) / log(1 + rate))
            }
        case "NPV":
            guard let rate = n(0), rate != -1, let flows = plainNumbers(Array(args.dropFirst())) else { return value }
            var total = 0.0
            for (i, flow) in flows.enumerated() { total += flow / pow(1 + rate, Double(i + 1)) }
            return finite(total)
        case "IRR":
            guard !args.isEmpty, let flows = plainNumbers([args[0]]), let guess = opt(1, 0.1) else { return value }
            guard flows.contains(where: { $0 > 0 }), flows.contains(where: { $0 < 0 }) else { return num }
            // Newton's method on the net present value, from the guess.
            var rate = guess
            for _ in 0..<100 {
                var npv = 0.0, slope = 0.0
                for (i, flow) in flows.enumerated() {
                    let t = Double(i)
                    npv += flow / pow(1 + rate, t)
                    slope -= t * flow / pow(1 + rate, t + 1)
                }
                guard slope != 0, npv.isFinite, slope.isFinite else { return num }
                let next = rate - npv / slope
                guard next > -1, next.isFinite else { return num }
                if (next - rate).magnitude < 1e-10 { return .number(next) }
                rate = next
            }
            return num
        case "RATE":
            guard let periods = n(0), let payment = n(1), let present = n(2), let future = opt(3, 0), let type = opt(4, 0),
                  let guess = opt(5, 0.1), periods > 0 else { return value }
            let due = type != 0 ? 1.0 : 0.0
            // What's left over at a rate: zero at the rate being looked for.
            func left(_ r: Double) -> Double {
                if r.magnitude < 1e-12 { return present + payment * periods + future }
                let q = pow(1 + r, periods)
                return present * q + payment * (1 + r * due) * (q - 1) / r + future
            }
            var rate = guess
            for _ in 0..<100 {
                let here = left(rate), step = max(rate.magnitude, 1e-4) * 1e-6
                let slope = (left(rate + step) - here) / step
                guard slope != 0, here.isFinite, slope.isFinite else { return num }
                let next = rate - here / slope
                guard next > -1, next.isFinite else { return num }
                if (next - rate).magnitude < 1e-10 { return .number(next) }
                rate = next
            }
            return num

        // Text
        case "REPLACE":
            guard let start = n(1)?.clampedInt, let count = n(2)?.clampedInt, start >= 1, count >= 0 else { return value }
            let old = Array(text(arg(args, 0)))
            let from = min(start - 1, old.count), to = min(from + count, old.count)
            return .text(String(old[..<from]) + text(arg(args, 3)) + String(old[to...]))
        case "CHAR":
            guard let code = n(0)?.clampedInt else { return value }
            guard (1...255).contains(code), let scalar = Unicode.Scalar(code) else { return value }
            return .text(String(Character(scalar)))
        case "CODE":
            guard let first = text(arg(args, 0)).unicodeScalars.first else { return value }
            return .number(Double(first.value))
        case "CLEAN":
            return .text(String(String.UnicodeScalarView(text(arg(args, 0)).unicodeScalars.filter { $0.value >= 32 })))
        case "T":
            if case .text(let t) = arg(args, 0) { return .text(t) }
            return .text("")
        case "N":
            switch arg(args, 0) {
            case .number(let x): return .number(x)
            case .bool(let b): return .number(b ? 1 : 0)
            case .error(let e): return .error(e)
            default: return .number(0)
            }
        case "TEXTBEFORE", "TEXTAFTER":
            // The text before or after the nth time a delimiter appears; a negative n counts from the end.
            let whole = text(arg(args, 0)), delimiter = text(arg(args, 1))
            guard let instance = opt(2, 1)?.clampedInt, instance != 0, !delimiter.isEmpty else { return value }
            var found: [Range<String.Index>] = []
            var from = whole.startIndex
            while let r = whole.range(of: delimiter, range: from..<whole.endIndex) { found.append(r); from = r.upperBound }
            let index = instance > 0 ? instance - 1 : found.count + instance
            guard found.indices.contains(index) else { return .error("#N/A") }
            return .text(String(name == "TEXTBEFORE" ? whole[..<found[index].lowerBound] : whole[found[index].upperBound...]))
        case "FIXED":
            // A number as text, rounded, with thousands separators unless told not to.
            guard let x = n(0), let places = opt(1, 2)?.clampedInt, places <= 100 else { return value }
            let plain = bool(args.count > 2 ? arg(args, 2) : .bool(false)) ?? false
            let scale = pow(10, Double(places))
            let rounded = ((x * scale).magnitude + 0.5).rounded(.down) / scale * (x < 0 ? -1 : 1)
            let code = (plain ? "0" : "#,##0") + (places > 0 ? "." + String(repeating: "0", count: places) : "")
            return .text(NumberFormat.format(rounded, code: code, date1904: host.date1904))
        case "NUMBERVALUE":
            // Text as a number, told which characters mark the decimals and the thousands.
            var t = text(arg(args, 0)).filter { !$0.isWhitespace }
            let decimal = args.count > 1 ? text(arg(args, 1)) : ".", group = args.count > 2 ? text(arg(args, 2)) : ","
            guard let d = decimal.first, d != group.first else { return value }
            if t.isEmpty { return .number(0) }
            var percents = 0.0
            while t.hasSuffix("%") { t.removeLast(); percents += 1 }
            if let g = group.first { t.removeAll { $0 == g } }
            guard t.filter({ $0 == d }).count <= 1, let x = Double(t.replacingOccurrences(of: String(d), with: ".")) else { return value }
            return .number(x / pow(100, percents))
        case "ISLOGICAL": if case .bool = arg(args, 0) { return .bool(true) }; return .bool(false)
        case "ISNONTEXT": if case .text = arg(args, 0) { return .bool(false) }; return .bool(true)

        default: return nil
        }
    }
}
