using System.Text.Json;
using System.Text.Json.Nodes;

namespace LeanSheets.Engine;

/// <summary>Something the engine refused or couldn't do, in words to show.</summary>
public sealed class EngineException(string message, string? detail = null) : Exception(message)
{
    public string? Detail { get; } = detail;
}

public sealed record SheetInfo(string Name, int Rows, int Cols);

/// <summary>A document as it is after a call: its sheets, the sheet in view, whether it's edited, and undo.</summary>
public sealed record DocumentInfo(
    string Name, FileKind Kind, int Sheet, IReadOnlyList<SheetInfo> Sheets, bool Edited,
    string? Undo, string? Redo, bool Fonts, bool HeaderRow, string Workbook);

/// <summary>An edit refused because it would change part of the array formula in <see cref="Range"/>.</summary>
public sealed record Refusal(CellRange Range, string Title, string Message);

/// <summary>What an edit did: the document now, and the refusal if it didn't happen.</summary>
public sealed record EditResult(DocumentInfo Info, Refusal? Refused, CellRange? Select = null, string? Payload = null)
{
    public bool Done => Refused is null;
}

public enum CellKind { Empty, Text, Number, Bool, Error }

public sealed record CellFont(bool Bold, bool Italic, bool Underline, bool Strike, string? Name, double? Size, string? Color);

/// <summary>A cell that shows something. <see cref="Font"/> indexes <see cref="CellBlock.Fonts"/>; -1 is the default.</summary>
public readonly record struct ShownCell(int Row, int Col, string Text, CellKind Kind, int Font);

public sealed record CellBlock(IReadOnlyList<ShownCell> Cells, IReadOnlyList<CellFont> Fonts, CellFont Default);

/// <summary>What the cell holds for the formula bar and the editor.</summary>
public sealed record CellInput(string Input, CellRange? Array, bool Editable);

/// <summary>One of the assistant's tools, run on the document.</summary>
public sealed record ToolRun(string Text, bool IsError, int? ChangedSheet, IReadOnlyList<CellAddress>? Changed, DocumentInfo Info);

/// <summary>
/// One open spreadsheet in the engine. Every change goes through here and can be undone; the engine keeps the
/// undo list and the edited flag. Calls come from the window's UI thread.
/// </summary>
public sealed class SheetDocument : IDisposable
{
    private long _handle;

    public DocumentInfo Info { get; private set; }

    /// <summary>For an .ods or .xls: what was converted and what wasn't, to say once when it opens.</summary>
    public string? ConvertedMessage { get; }

    private SheetDocument(long handle, JsonObject opened)
    {
        _handle = handle;
        Info = ParseInfo(opened);
        ConvertedMessage = opened["converted"]?.GetValue<string>();
    }

    public static unsafe SheetDocument Open(byte[] data, FileKind kind, string name)
    {
        string answer;
        fixed (byte* p = data)
        {
            answer = Native.Take(Native.ls_open(p, data.Length, kind.Name(), name));
        }
        return FromOpened(answer);
    }

    public static SheetDocument New(string name = "Untitled") => FromOpened(Native.Take(Native.ls_new(name)));

    private static SheetDocument FromOpened(string answer)
    {
        var json = Parse(answer);
        Fail(json);
        var handle = json["handle"]?.GetValue<double>() ?? 0;
        if (handle <= 0) throw new EngineException("Lean Sheets couldn't open this file.");
        return new SheetDocument((long)handle, json);
    }

    public static string EngineVersion => Native.Take(Native.ls_version());

    public void Dispose()
    {
        if (_handle != 0) Native.ls_close(_handle);
        _handle = 0;
    }

    // MARK: Calls

    /// <summary>One request on the document (see Bridge.run in Sources/SheetBridge). Throws on an error.</summary>
    public JsonObject Call(string method, JsonObject? args = null)
    {
        if (_handle == 0) throw new ObjectDisposedException(nameof(SheetDocument));
        // Built as JSON nodes, not serialised from objects, so nothing here needs reflection (the app is trimmed).
        var request = args ?? new JsonObject();
        request["method"] = method;
        var json = Parse(Native.Take(Native.ls_call(_handle, request.ToJsonString())));
        Fail(json);
        if (json["sheets"] is not null) Info = ParseInfo(json);
        return json;
    }

    private static JsonObject Parse(string text)
    {
        try
        {
            return JsonNode.Parse(text) as JsonObject ?? throw new EngineException("The engine's answer wasn't understood.");
        }
        catch (JsonException)
        {
            throw new EngineException("The engine's answer wasn't understood.");
        }
    }

    private static void Fail(JsonObject json)
    {
        if (json["error"]?.GetValue<string>() is { } message) throw new EngineException(message, json["detail"]?.GetValue<string>());
    }

    private static DocumentInfo ParseInfo(JsonObject json) => new(
        json["name"]?.GetValue<string>() ?? "",
        FileKinds.FromName(json["kind"]?.GetValue<string>() ?? "csv"),
        (int)(json["sheet"]?.GetValue<double>() ?? 0),
        (json["sheets"] as JsonArray ?? []).Select(s => new SheetInfo(
            s?["name"]?.GetValue<string>() ?? "",
            (int)(s?["rows"]?.GetValue<double>() ?? 0),
            (int)(s?["cols"]?.GetValue<double>() ?? 0))).ToList(),
        json["edited"]?.GetValue<bool>() ?? false,
        json["undo"]?.GetValueKind() == JsonValueKind.String ? json["undo"]!.GetValue<string>() : null,
        json["redo"]?.GetValueKind() == JsonValueKind.String ? json["redo"]!.GetValue<string>() : null,
        json["fonts"]?.GetValue<bool>() ?? false,
        json["headerRow"]?.GetValue<bool>() ?? false,
        json["workbook"]?.GetValue<string>() ?? "");

    private EditResult Edit(JsonObject json)
    {
        Refusal? refused = null;
        if (json["refused"]?.GetValue<string>() is { } range && CellRange.Parse(range) is { } r)
        {
            refused = new Refusal(r, json["title"]?.GetValue<string>() ?? "", json["message"]?.GetValue<string>() ?? "");
        }
        var select = json["select"]?.GetValue<string>() is { } s ? CellRange.Parse(s) : null;
        return new EditResult(Info, refused, select, json["payload"]?.GetValue<string>());
    }

    // MARK: Reading

    public void SetSheet(int sheet) => Call("setSheet", new JsonObject { ["sheet"] = sheet });

    public CellBlock Cells(int sheet, CellRange range)
    {
        var json = Call("cells", new JsonObject { ["sheet"] = sheet, ["range"] = range.ToString() });
        var cells = new List<ShownCell>();
        foreach (var node in json["cells"] as JsonArray ?? [])
        {
            if (node is not JsonArray a || a.Count != 5) continue;
            cells.Add(new ShownCell((int)a[0]!.GetValue<double>(), (int)a[1]!.GetValue<double>(), a[2]!.GetValue<string>(),
                (CellKind)(int)a[3]!.GetValue<double>(), (int)a[4]!.GetValue<double>()));
        }
        var fonts = (json["fonts"] as JsonArray ?? []).Select(ParseFont).ToList();
        return new CellBlock(cells, fonts, ParseFont(json["default"]));
    }

    public CellInput Input(int sheet, CellAddress cell)
    {
        var json = Call("input", new JsonObject { ["sheet"] = sheet, ["cell"] = cell.ToString() });
        var array = json["array"]?.GetValueKind() == JsonValueKind.String ? CellRange.Parse(json["array"]!.GetValue<string>()) : null;
        return new CellInput(json["input"]?.GetValue<string>() ?? "", array, json["editable"]?.GetValue<bool>() ?? true);
    }

    /// <summary>The words for an edit refused by the array formula filling <paramref name="range"/>.</summary>
    public Refusal Refusal(CellRange range)
    {
        var json = Call("refusal", new JsonObject { ["range"] = range.ToString() });
        return new Refusal(range, json["title"]?.GetValue<string>() ?? "", json["message"]?.GetValue<string>() ?? "");
    }

    public CellFont Font(int sheet, CellAddress cell) => ParseFont(Call("font", new JsonObject { ["sheet"] = sheet, ["cell"] = cell.ToString() })["font"]);

    private static CellFont ParseFont(JsonNode? f) => new(
        f?["bold"]?.GetValue<bool>() ?? false, f?["italic"]?.GetValue<bool>() ?? false,
        f?["underline"]?.GetValue<bool>() ?? false, f?["strike"]?.GetValue<bool>() ?? false,
        f?["name"]?.GetValue<string>(), f?["size"]?.GetValue<double>(), f?["color"]?.GetValue<string>());

    public IReadOnlyDictionary<int, double> ColumnWidths(int sheet)
    {
        var widths = new Dictionary<int, double>();
        if (Call("columnWidths", new JsonObject { ["sheet"] = sheet })["widths"] is JsonObject o)
        {
            foreach (var (key, value) in o)
            {
                if (int.TryParse(key, out var c) && value is not null) widths[c] = value.GetValue<double>();
            }
        }
        return widths;
    }

    public CellAddress? Find(int sheet, string query, CellAddress? after, bool backwards = false)
    {
        var json = after is { } a ? Call("find", new JsonObject { ["sheet"] = sheet, ["query"] = query, ["after"] = a.ToString(), ["backwards"] = backwards }) : Call("find", new JsonObject { ["sheet"] = sheet, ["query"] = query, ["backwards"] = backwards });
        return json["cell"]?.GetValueKind() == JsonValueKind.String ? CellAddress.Parse(json["cell"]!.GetValue<string>()) : null;
    }

    public IReadOnlyList<CellAddress> Matches(int sheet, string query) =>
        (Call("matches", new JsonObject { ["sheet"] = sheet, ["query"] = query })["cells"] as JsonArray ?? [])
            .Select(n => CellAddress.Parse(n?.GetValue<string>() ?? "")).OfType<CellAddress>().ToList();

    /// <summary>The bottom bar's figures; an empty label means a line of status text.</summary>
    public IReadOnlyList<(string Label, string Value)> Status(int sheet, CellRange selection, bool selectingCells)
    {
        var figures = new List<(string, string)>();
        foreach (var f in Call("status", new JsonObject { ["sheet"] = sheet, ["selection"] = selection.ToString(), ["cells"] = selectingCells })["figures"] as JsonArray ?? [])
        {
            if (f is JsonArray { Count: 2 } pair) figures.Add((pair[0]!.GetValue<string>(), pair[1]!.GetValue<string>()));
        }
        return figures;
    }

    // MARK: Editing

    public EditResult SetInputs(int sheet, IReadOnlyDictionary<CellAddress, string> changes, string action = "Typing")
    {
        var map = new JsonObject();
        foreach (var (cell, text) in changes) map[cell.ToString()] = text;
        return Edit(Call("setInputs", new JsonObject { ["sheet"] = sheet, ["changes"] = map, ["action"] = action }));
    }

    public EditResult SetInput(int sheet, CellAddress cell, string text, string action = "Typing") =>
        SetInputs(sheet, new Dictionary<CellAddress, string> { [cell] = text }, action);

    public EditResult Clear(int sheet, CellRange range) => Edit(Call("clear", new JsonObject { ["sheet"] = sheet, ["range"] = range.ToString() }));

    /// <summary>Copy (or Cut) for the clipboard: text for other programs and Lean Sheets' own payload.</summary>
    public (string Text, string Payload, EditResult Result) Copy(int sheet, CellRange range, bool cut)
    {
        var json = Call(cut ? "cut" : "copy", new JsonObject { ["sheet"] = sheet, ["range"] = range.ToString() });
        return (json["text"]?.GetValue<string>() ?? "", json["payload"]?.GetValue<string>() ?? "", Edit(json));
    }

    /// <summary>
    /// Paste onto <paramref name="selection"/> from Lean Sheets' own <paramref name="payload"/> or another program's
    /// <paramref name="text"/>. <paramref name="repeatToFill"/> is true when cells (not whole rows or columns)
    /// are selected. A moved cut comes back with the payload the clipboard should now hold.
    /// </summary>
    public EditResult Paste(int sheet, CellRange selection, bool repeatToFill, string? payload, string? text)
    {
        var request = new JsonObject { ["sheet"] = sheet, ["selection"] = selection.ToString(), ["repeat"] = repeatToFill };
        if (payload is not null) request["payload"] = payload;
        if (text is not null) request["text"] = text;
        return Edit(Call("paste", request));
    }

    public EditResult Fill(int sheet, CellRange range, bool down) => Edit(Call("fill", new JsonObject { ["sheet"] = sheet, ["range"] = range.ToString(), ["down"] = down }));

    public EditResult InsertRows(int sheet, int at, int count) => Edit(Call("insertRows", new JsonObject { ["sheet"] = sheet, ["at"] = at, ["count"] = count }));
    public EditResult DeleteRows(int sheet, int at, int count) => Edit(Call("deleteRows", new JsonObject { ["sheet"] = sheet, ["at"] = at, ["count"] = count }));
    public EditResult InsertColumns(int sheet, int at, int count) => Edit(Call("insertColumns", new JsonObject { ["sheet"] = sheet, ["at"] = at, ["count"] = count }));
    public EditResult DeleteColumns(int sheet, int at, int count) => Edit(Call("deleteColumns", new JsonObject { ["sheet"] = sheet, ["at"] = at, ["count"] = count }));

    /// <summary>Sorts whole rows by <paramref name="column"/>. Null rows: nothing to sort.</summary>
    public (EditResult Result, (int From, int To)? Rows) Sort(int sheet, CellRange selection, bool selectingCells, int column, bool ascending)
    {
        var json = Call("sort", new JsonObject { ["sheet"] = sheet, ["selection"] = selection.ToString(), ["cells"] = selectingCells, ["column"] = column, ["ascending"] = ascending });
        (int, int)? rows = json["rows"] is JsonArray { Count: 2 } r ? ((int)r[0]!.GetValue<double>(), (int)r[1]!.GetValue<double>()) : null;
        return (Edit(json), rows);
    }

    public (int Count, string Status) ReplaceAll(int sheet, string query, string replacement)
    {
        var json = Call("replaceAll", new JsonObject { ["sheet"] = sheet, ["query"] = query, ["replacement"] = replacement });
        return ((int)(json["count"]?.GetValue<double>() ?? 0), json["status"]?.GetValue<string>() ?? "");
    }

    /// <summary>Sets font parts on a range; parts left null are kept as each cell has them.</summary>
    public EditResult SetFont(int sheet, CellRange range, string action, bool? bold = null, bool? italic = null,
        bool? underline = null, bool? strike = null, string? name = null, double? size = null)
    {
        var request = new JsonObject { ["sheet"] = sheet, ["range"] = range.ToString(), ["action"] = action };
        if (bold is { } b) request["bold"] = b;
        if (italic is { } i) request["italic"] = i;
        if (underline is { } u) request["underline"] = u;
        if (strike is { } s) request["strike"] = s;
        if (name is not null) request["name"] = name;
        if (size is { } z) request["size"] = z;
        return Edit(Call("setFont", request));
    }

    /// <summary>A column's width in points at 100% zoom, or null for the default.</summary>
    public EditResult SetColumnWidth(int sheet, int column, double? width)
    {
        var request = new JsonObject { ["sheet"] = sheet, ["column"] = column };
        if (width is { } w) request["width"] = w;
        return Edit(Call("setColumnWidth", request));
    }

    public DocumentInfo Undo() { Call("undo"); return Info; }
    public DocumentInfo Redo() { Call("redo"); return Info; }

    /// <summary>Runs one of the assistant's tools. The changes made for one question undo together.</summary>
    public ToolRun RunTool(string question, string tool, JsonNode? input)
    {
        var json = Call("runTool", new JsonObject { ["question"] = question, ["tool"] = tool, ["input"] = input?.DeepClone() ?? new JsonObject() });
        IReadOnlyList<CellAddress>? changed = json["changed"] is JsonArray a
            ? a.Select(n => CellAddress.Parse(n?.GetValue<string>() ?? "")).OfType<CellAddress>().ToList()
            : null;
        int? sheet = json["changedSheet"] is { } s ? (int)s.GetValue<double>() : null;
        return new ToolRun(json["text"]?.GetValue<string>() ?? "", json["isError"]?.GetValue<bool>() ?? false, sheet, changed, Info);
    }

    // MARK: Files

    /// <summary>The file's bytes as <paramref name="kind"/>. A CSV or TSV holds the sheet in view.</summary>
    public byte[] Save(FileKind kind)
    {
        var bytes = Native.ls_save(_handle, kind.Name(), out var count, out var error);
        if (bytes == IntPtr.Zero) throw new EngineException(error == IntPtr.Zero ? "Nothing was saved." : Native.Take(error));
        return Native.TakeBytes(bytes, count);
    }

    /// <summary>Written in the kind it already was: no longer edited.</summary>
    public void Saved(FileKind kind, string name)
    {
        var json = Parse(Native.Take(Native.ls_saved(_handle, kind.Name(), name)));
        Fail(json);
        Info = ParseInfo(json);
    }

    /// <summary>
    /// The file read again: after Save As in another format (<paramref name="saved"/>), or because another program
    /// changed it. Returns the cells in view that now show something else. Throws when the document has unsaved
    /// changes, which are never replaced, or when the file can't be read (it may be half written).
    /// </summary>
    public unsafe IReadOnlyList<CellAddress> Reload(byte[] data, FileKind kind, string name, bool saved)
    {
        string answer;
        fixed (byte* p = data)
        {
            answer = Native.Take(Native.ls_reload(_handle, p, data.Length, kind.Name(), name, saved ? 1 : 0));
        }
        var json = Parse(answer);
        Fail(json);
        Info = ParseInfo(json);
        return (json["changed"] as JsonArray ?? []).Select(n => CellAddress.Parse(n?.GetValue<string>() ?? "")).OfType<CellAddress>().ToList();
    }
}
