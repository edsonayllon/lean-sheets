namespace LeanSheets.Engine;

/// <summary>A cell, zero-based: row 0, column 0 is A1. Named as in a spreadsheet when it crosses to the engine.</summary>
public readonly record struct CellAddress(int Row, int Col) : IComparable<CellAddress>
{
    public const int MaxRows = 1_048_576;
    public const int MaxCols = 16_384;

    public static string ColumnName(int index)
    {
        var n = index + 1;
        var name = "";
        while (n > 0)
        {
            var r = (n - 1) % 26;
            name = (char)('A' + r) + name;
            n = (n - 1) / 26;
        }
        return name;
    }

    public override string ToString() => ColumnName(Col) + (Row + 1);

    /// <summary>Parses "B4" (dollar signs allowed), or returns null.</summary>
    public static CellAddress? Parse(string text)
    {
        var s = text.Replace("$", "").Trim();
        var i = 0;
        var col = 0;
        while (i < s.Length && char.IsAsciiLetter(s[i]))
        {
            col = col * 26 + (char.ToUpperInvariant(s[i]) - 'A' + 1);
            i++;
            if (i > 3) return null;
        }
        if (i == 0 || i == s.Length || !int.TryParse(s.AsSpan(i), out var row) || row < 1) return null;
        if (row > MaxRows || col > MaxCols) return null;
        return new CellAddress(row - 1, col - 1);
    }

    public int CompareTo(CellAddress other) => Row != other.Row ? Row.CompareTo(other.Row) : Col.CompareTo(other.Col);
}

/// <summary>A rectangle of cells, inclusive on both ends.</summary>
public readonly record struct CellRange
{
    public CellAddress Start { get; }
    public CellAddress End { get; }

    public CellRange(CellAddress a, CellAddress b)
    {
        Start = new CellAddress(Math.Min(a.Row, b.Row), Math.Min(a.Col, b.Col));
        End = new CellAddress(Math.Max(a.Row, b.Row), Math.Max(a.Col, b.Col));
    }

    public CellRange(CellAddress single) : this(single, single) { }

    public int RowCount => End.Row - Start.Row + 1;
    public int ColCount => End.Col - Start.Col + 1;
    public bool IsSingle => Start == End;
    public bool Contains(CellAddress a) => a.Row >= Start.Row && a.Row <= End.Row && a.Col >= Start.Col && a.Col <= End.Col;

    public override string ToString() => IsSingle ? Start.ToString() : $"{Start}:{End}";

    public static CellRange? Parse(string text)
    {
        var parts = text.Split(':');
        if (parts.Length is < 1 or > 2) return null;
        var a = CellAddress.Parse(parts[0]);
        var b = CellAddress.Parse(parts[^1]);
        return a is { } x && b is { } y ? new CellRange(x, y) : null;
    }
}

/// <summary>A spreadsheet file's kind, as the engine names it.</summary>
public enum FileKind { Csv, Tsv, Xlsx, Ods, Xls }

public static class FileKinds
{
    public static string Name(this FileKind kind) => kind.ToString().ToLowerInvariant();

    public static FileKind FromExtension(string extension) => extension.TrimStart('.').ToLowerInvariant() switch
    {
        "ods" => FileKind.Ods,
        "xls" => FileKind.Xls,
        "xlsx" or "xlsm" => FileKind.Xlsx,
        "tsv" or "tab" => FileKind.Tsv,
        _ => FileKind.Csv,
    };

    public static FileKind FromName(string name) => name switch
    {
        "tsv" => FileKind.Tsv,
        "xlsx" => FileKind.Xlsx,
        "ods" => FileKind.Ods,
        "xls" => FileKind.Xls,
        _ => FileKind.Csv,
    };

    public static string Extension(this FileKind kind) => "." + kind.Name();

    public static bool IsConverted(this FileKind kind) => kind is FileKind.Ods or FileKind.Xls;
}
