using System.Text;
using System.Text.Json.Nodes;
using LeanSheets.Engine;
using Xunit;

namespace LeanSheets.Engine.Tests;

/// <summary>
/// The C# side of the engine, against the real Swift library: strings across the boundary (UTF-8 both ways,
/// freed by the engine), documents, the clipboard, saving, and the assistant's steps with a stand-in server.
/// </summary>
public sealed class EngineTests : IDisposable
{
    private readonly List<IDisposable> _open = [];

    public void Dispose() => _open.ForEach(d => d.Dispose());

    private SheetDocument Open(string csv, string name = "Orders", FileKind kind = FileKind.Csv)
    {
        var doc = SheetDocument.Open(Encoding.UTF8.GetBytes(csv), kind, name);
        _open.Add(doc);
        return doc;
    }

    private static CellAddress A(string name) => CellAddress.Parse(name)!.Value;
    private static CellRange R(string name) => CellRange.Parse(name)!.Value;

    [Fact]
    public void CellNamesGoBothWays()
    {
        Assert.Equal("AB12", new CellAddress(11, 27).ToString());
        Assert.Equal(new CellAddress(11, 27), CellAddress.Parse("$ab$12"));
        Assert.Null(CellAddress.Parse("A0"));
        Assert.Null(CellAddress.Parse("XFE1"));
        Assert.Equal("A1:C3", new CellRange(A("C3"), A("A1")).ToString());
        Assert.Equal(FileKind.Xlsx, FileKinds.FromExtension(".XLSM"));
    }

    [Fact]
    public void TheEngineAnswers()
    {
        Assert.False(string.IsNullOrEmpty(SheetDocument.EngineVersion));
    }

    [Fact]
    public void TextThatIsntAsciiCrossesUnchanged()
    {
        var doc = Open("Café,東京\n");
        Assert.Equal("Orders", doc.Info.Name);
        var cells = doc.Cells(0, R("A1:B1")).Cells;
        Assert.Equal(["Café", "東京"], cells.Select(c => c.Text));
        doc.SetInput(0, A("C1"), "Ünïcødé 🙂");
        Assert.Equal("Ünïcødé 🙂", doc.Input(0, A("C1")).Input);
        Assert.Equal("Café,東京,Ünïcødé 🙂\n", Encoding.UTF8.GetString(doc.Save(FileKind.Csv)));
    }

    [Fact]
    public void ABadFileSaysSoWithoutStoppingAnything()
    {
        var error = Assert.Throws<EngineException>(() => SheetDocument.Open(Encoding.UTF8.GetBytes("not a zip"), FileKind.Xlsx, "x"));
        Assert.Equal("Lean Sheets couldn't open this workbook.", error.Message);
        Assert.NotNull(error.Detail);
        var doc = Open("1\n");
        Assert.Throws<EngineException>(() => doc.Call("cells", new JsonObject { ["sheet"] = 9, ["range"] = "A1" }));
        Assert.Throws<EngineException>(() => doc.Call("nope"));
        Assert.Throws<EngineException>(() => doc.Save(FileKind.Ods));
    }

    [Fact]
    public void EditsUndoAndTheEditedFlag()
    {
        var doc = Open("1,2\n=A1+B1\n");
        Assert.False(doc.Info.Edited);
        var typed = doc.SetInput(0, A("B1"), "5");
        Assert.True(typed.Done);
        Assert.True(typed.Info.Edited);
        Assert.Equal("Typing", typed.Info.Undo);
        Assert.Equal("6", doc.Cells(0, R("A2")).Cells.Single().Text);
        Assert.Equal(CellKind.Number, doc.Cells(0, R("A2")).Cells.Single().Kind);
        doc.Undo();
        Assert.False(doc.Info.Edited);
        Assert.Equal("Typing", doc.Info.Redo);
        doc.Redo();
        Assert.Equal("6", doc.Cells(0, R("A2")).Cells.Single().Text);
        doc.Saved(FileKind.Csv, "Orders");
        Assert.False(doc.Info.Edited);
    }

    [Fact]
    public void CopyPasteAndAMovedCut()
    {
        var one = Open("2,=A1*2\n", "One");
        var two = Open("", "Two");
        var (text, payload, _) = one.Copy(0, R("A1:B1"), cut: false);
        Assert.Equal("2\t4", text);
        var pasted = two.Paste(0, R("C3"), true, payload, text);
        Assert.Equal(R("C3:D3"), pasted.Select);
        Assert.Equal("=C3*2", two.Input(0, A("D3")).Input);

        var cut = one.Copy(0, R("A1"), cut: true);
        Assert.Equal("", one.Input(0, A("A1")).Input);
        var moved = one.Paste(0, R("F5"), true, cut.Payload, cut.Text);
        Assert.Equal("=F5*2", one.Input(0, A("B1")).Input);
        Assert.NotNull(moved.Payload);
    }

    [Fact]
    public void TableActionsAndTheBottomBar()
    {
        var doc = Open("Item,Qty\nb,3\na,2\n");
        var (sorted, rows) = doc.Sort(0, R("A1"), true, 0, ascending: true);
        Assert.True(sorted.Done);
        Assert.Equal((1, 3), rows);
        Assert.Equal("a", doc.Input(0, A("A2")).Input);
        Assert.Equal(("Sum", "5"), doc.Status(0, R("B2:B3"), true)[0]);
        Assert.Equal(("", "3 rows × 2 columns"), doc.Status(0, R("A1"), true)[0]);
        Assert.Equal(A("A3"), doc.Find(0, "b", A("A1")));
        Assert.Single(doc.Matches(0, "Qty"));
        Assert.True(doc.InsertRows(0, 1, 2).Done);
        Assert.Equal(5, doc.Info.Sheets[0].Rows);
        Assert.Equal("Insert Rows", doc.Info.Undo);
        var (count, status) = doc.ReplaceAll(0, "a", "z");
        Assert.Equal(1, count);
        Assert.Equal("Replaced in 1 cell", status);
    }

    [Fact]
    public void AWorkbookHoldsFontsAndWidths()
    {
        var csv = Open("1\n");
        var book = SheetDocument.Open(csv.Save(FileKind.Xlsx), FileKind.Xlsx, "Book");
        _open.Add(book);
        Assert.True(book.Info.Fonts);
        Assert.True(book.SetFont(0, R("A1"), "Bold", bold: true).Done);
        Assert.True(book.Font(0, A("A1")).Bold);
        Assert.Single(book.Cells(0, R("A1")).Fonts);
        book.SetColumnWidth(0, 3, 22);
        Assert.Equal(22, book.ColumnWidths(0)[3]);
        Assert.Throws<EngineException>(() => csv.SetFont(0, R("A1"), "Bold", bold: true));
    }

    [Fact]
    public void AFileChangedElsewhereShowsWhatChanged()
    {
        var doc = Open("1,2\n3,4\n");
        Assert.Equal([A("B2")], doc.Reload(Encoding.UTF8.GetBytes("1,2\n3,9\n"), FileKind.Csv, "Orders", saved: false));
        doc.SetInput(0, A("A1"), "mine");
        Assert.Throws<EngineException>(() => doc.Reload(Encoding.UTF8.GetBytes("x\n"), FileKind.Csv, "Orders", saved: false));
        Assert.Equal("mine", doc.Input(0, A("A1")).Input);
    }

    private sealed class StandInServer(params (int, string)[] answers) : IAssistantTransport
    {
        private readonly Queue<(int, string)> _answers = new(answers);
        public List<(string Path, JsonObject Body)> Sent { get; } = [];

        public Task<(int Status, string Body)> PostAsync(string path, string body, CancellationToken cancellation)
        {
            Sent.Add((path, (JsonObject)JsonNode.Parse(body)!));
            if (_answers.Count == 0) throw new HttpRequestException("offline");
            return Task.FromResult(_answers.Dequeue());
        }
    }

    private static Task<IReadOnlyDictionary<string, string>> Key(bool refresh, CancellationToken _) =>
        Task.FromResult<IReadOnlyDictionary<string, string>>(new Dictionary<string, string> { ["storeIdKey"] = refresh ? "fresh" : "key" });

    private static string Reply(string content, string stop) =>
        "{\"content\":" + content + ",\"stop_reason\":\"" + stop + "\",\"left\":{\"free\":4,\"paid\":1}}";

    [Fact]
    public async Task AQuestionChangesTheDocumentAndUndoesInOneStep()
    {
        var doc = Open("Cafe,Bags\nHarbor,6\n");
        var server = new StandInServer(
            (200, Reply("""[{"type":"tool_use","id":"t1","name":"write_cells","input":{"cells":{"B2":8}}}]""", "tool_use")),
            (200, Reply("""[{"type":"text","text":"Fixed."}]""", "end_turn")));
        using var assistant = new AssistantConversation(server, Key);
        var question = Guid.NewGuid().ToString();
        var answer = await assistant.AskAsync("Harbor had 8", call =>
        {
            var ran = doc.RunTool(question, call.Name, call.Input);
            return (ran.Text, ran.IsError);
        });
        Assert.Equal("Fixed.", answer);
        Assert.Equal(new QuestionsLeft(4, 1), assistant.Left);
        Assert.Equal("8", doc.Input(0, A("B2")).Input);
        Assert.Equal("key", server.Sent[0].Body["storeIdKey"]!.GetValue<string>());
        Assert.Equal("ask", server.Sent[1].Path);
        Assert.Equal("Assistant Changes", doc.Info.Undo);
        doc.Undo();
        Assert.Equal("6", doc.Input(0, A("B2")).Input);
    }

    [Fact]
    public async Task ALostConnectionCanBeResumedAndARefusedRecordIsRenewedOnce()
    {
        var server = new StandInServer((401, """{"error":"unverified"}"""));
        using var assistant = new AssistantConversation(server, Key);
        var failure = await Assert.ThrowsAsync<AssistantException>(() => assistant.AskAsync("hi", _ => ("", false)));
        Assert.Equal("offline", failure.Code);
        Assert.True(failure.Resumable);
        Assert.True(assistant.CanResume);
        Assert.Equal("fresh", server.Sent[1].Body["storeIdKey"]!.GetValue<string>());
    }

    [Fact]
    public async Task WhatsLeftAndBuying()
    {
        var server = new StandInServer(
            (200, """{"left":{"free":2,"paid":0},"packs":[{"product":"questions25","questions":25}]}"""),
            (200, """{"left":{"free":2,"paid":25}}"""));
        using var assistant = new AssistantConversation(server, Key);
        Assert.Equal(new QuestionsLeft(2, 0), await assistant.RefreshLeftAsync());
        Assert.Equal(new QuestionPack("questions25", 25), assistant.Packs.Single());
        Assert.Equal(25, (await assistant.CreditAsync(new Dictionary<string, string> { ["msPurchase"] = "r1" })).Paid);
        Assert.Equal("purchases", server.Sent[1].Path);
        Assert.Equal("r1", server.Sent[1].Body["msPurchase"]!.GetValue<string>());
    }
}
