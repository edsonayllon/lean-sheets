import Foundation

/// A cell position, zero-based: row 0, column 0 is A1.
public struct CellAddress: Hashable, Comparable, CustomStringConvertible {
    public var row: Int
    public var col: Int

    public init(row: Int, col: Int) {
        self.row = row
        self.col = col
    }

    public static func < (a: CellAddress, b: CellAddress) -> Bool {
        a.row != b.row ? a.row < b.row : a.col < b.col
    }

    /// "B4" style name.
    public var description: String { CellAddress.columnName(col) + String(row + 1) }

    public static func columnName(_ index: Int) -> String {
        var n = index + 1
        var name = ""
        while n > 0 {
            let r = (n - 1) % 26
            name = String(UnicodeScalar(UInt8(65 + r))) + name
            n = (n - 1) / 26
        }
        return name
    }

    /// Column index for letters like "AB" (case-insensitive), or nil.
    public static func columnIndex(_ letters: Substring) -> Int? {
        guard !letters.isEmpty, letters.count <= 3 else { return nil }
        var n = 0
        for u in letters.utf8 {
            let c = u >= 97 ? u - 32 : u
            guard c >= 65 && c <= 90 else { return nil }
            n = n * 26 + Int(c - 64)
        }
        return n - 1
    }

    /// Parses "B4" (dollar signs allowed). Returns nil for anything else.
    public init?(_ name: Substring) {
        let s = name.filter { $0 != "$" }
        guard let split = s.firstIndex(where: { $0.isNumber }),
              let col = CellAddress.columnIndex(s[s.startIndex..<split][...]),
              let row = Int(s[split...]), row >= 1 else { return nil }
        self.init(row: row - 1, col: col)
    }

    public init?(_ name: String) { self.init(name[...]) }
}

/// A rectangle of cells, inclusive on both ends.
public struct CellRange: Hashable {
    public var start: CellAddress
    public var end: CellAddress

    public init(_ a: CellAddress, _ b: CellAddress) {
        start = CellAddress(row: min(a.row, b.row), col: min(a.col, b.col))
        end = CellAddress(row: max(a.row, b.row), col: max(a.col, b.col))
    }

    public var rows: ClosedRange<Int> { start.row...end.row }
    public var cols: ClosedRange<Int> { start.col...end.col }
    public var rowCount: Int { end.row - start.row + 1 }
    public var colCount: Int { end.col - start.col + 1 }
    public var isSingle: Bool { start == end }

    public func contains(_ a: CellAddress) -> Bool { rows.contains(a.row) && cols.contains(a.col) }

    public var description: String { isSingle ? start.description : "\(start):\(end)" }
}

/// What a cell evaluates to.
public enum CellValue: Equatable {
    case empty
    case number(Double)
    case text(String)
    case bool(Bool)
    case error(String)

    public var number: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    public var isEmpty: Bool { self == .empty }
}

/// An attribute on an XML element, in the order the file had it.
public struct XMLAttribute: Equatable {
    public var name: String
    public var value: String
}
