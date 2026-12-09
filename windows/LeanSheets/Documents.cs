using LeanSheets.Engine;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace LeanSheets;

/// <summary>The open windows, and opening files into them.</summary>
public static class Documents
{
    private static readonly List<DocumentWindow> Windows = [];

    /// <summary>The window most recently opened, for system UI that needs one (the Store's purchase sheet).</summary>
    public static DocumentWindow? Front => Windows.LastOrDefault();

    /// <summary>
    /// At launch: the files asked for, or a new sheet, after offering back any work a crash left. A launch handed
    /// over by a second copy opens its files here, or brings a window forward when it names none.
    /// </summary>
    public static void Start(string[] paths, bool handedOver = false)
    {
        foreach (var path in paths) Open(path);
        if (handedOver)
        {
            if (paths.Length == 0) (Front ?? New()).Activate();
            return;
        }
        if (Windows.Count == 0) New();
        var left = Recovery.Left();
        if (left.Count > 0 && Windows.FirstOrDefault() is { } first) _ = OfferRecoveryAsync(first, left);
    }

    public static DocumentWindow New()
    {
        var number = Windows.Count(w => w.FilePath is null) + 1;
        return Show(SheetDocument.New(number == 1 ? "Untitled" : $"Untitled {number}"), null);
    }

    /// <summary>Opens a file, or brings its window forward if it's open already.</summary>
    public static DocumentWindow? Open(string path)
    {
        var full = Path.GetFullPath(path);
        if (Windows.FirstOrDefault(w => string.Equals(w.FilePath, full, StringComparison.OrdinalIgnoreCase)) is { } open)
        {
            open.Activate();
            return open;
        }
        try
        {
            var bytes = File.ReadAllBytes(full);
            var kind = FileKinds.FromExtension(Path.GetExtension(full));
            var doc = SheetDocument.Open(bytes, kind, Files.DisplayName(full));
            Settings.Current.AddRecent(full);
            // An .ods or .xls opens as a new workbook holding what was read; the original is never written to.
            var window = Show(doc, kind.IsConverted() ? null : full);
            ReplaceUntouchedBlank(window);
            return window;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or EngineException)
        {
            var message = error is EngineException e && e.Detail is { } detail ? $"{error.Message}\n\n{detail}" : error.Message;
            var host = Windows.FirstOrDefault() ?? New();
            _ = Dialogs.TellAsync(host.Content.XamlRoot, $"{Path.GetFileName(full)} couldn't be opened", message);
            return null;
        }
    }

    public static async Task OpenWithPickerAsync(DocumentWindow from)
    {
        if (await Files.PickOpenAsync(from) is { } path) Open(path);
    }

    private static DocumentWindow Show(SheetDocument doc, string? path)
    {
        var window = new DocumentWindow(doc, path);
        Windows.Add(window);
        window.Activate();
        return window;
    }

    /// <summary>The empty sheet shown at launch makes way for the first file opened, as in any document app.</summary>
    private static void ReplaceUntouchedBlank(DocumentWindow opened)
    {
        var blank = Windows.FirstOrDefault(w => w != opened && w.FilePath is null && w.Doc.Info.Undo is null && w.Doc.Info.Sheets.All(s => s.Rows == 0));
        if (blank is not null) _ = blank.RequestCloseAsync();
    }

    public static void Closed(DocumentWindow window)
    {
        Windows.Remove(window);
        if (Windows.Count == 0) Application.Current.Exit();
    }

    public static async Task CloseAllAsync()
    {
        foreach (var window in Windows.ToList())
        {
            if (!await window.RequestCloseAsync()) return;
        }
    }

    private static async Task OfferRecoveryAsync(DocumentWindow host, IReadOnlyList<Recovery.Note> left)
    {
        // Shown once the window is on screen, so it arrives over it.
        await Task.Delay(400);
        var names = string.Join("\n", left.Select(n => $"• {n.Name}{n.Kind.Extension()} ({n.Saved:g})"));
        var answer = await Dialogs.ShowAsync(host.Content.XamlRoot, "Restore unsaved changes?",
            $"Lean Sheets closed before these were saved:\n\n{names}\n\nRestored, each opens as an edited copy for you to save.",
            "Restore", "Discard", "Not Now");
        if (answer == ContentDialogResult.Primary)
        {
            foreach (var note in left)
            {
                try
                {
                    var doc = SheetDocument.Open(File.ReadAllBytes(note.Draft), note.Kind, note.Name);
                    // Edited from the start: the draft isn't the file, so the title says it needs saving.
                    doc.Call("markUnsaved");
                    var window = Show(doc, note.Original is { } o && File.Exists(o) ? o : null);
                    Recovery.Discard(note);
                    _ = window;
                }
                catch (Exception error) when (error is IOException or EngineException)
                {
                    Crash.Record(error);
                }
            }
        }
        else if (answer == ContentDialogResult.Secondary)
        {
            foreach (var note in left) Recovery.Discard(note);
        }
    }
}

/// <summary>
/// The CI smoke test: the engine loads, opens a file and saves it byte for byte, and a window with the grid opens
/// and draws. The result goes to a file (a WinExe has no console), then the app quits.
/// </summary>
public static class SelfTest
{
    public static void Run(string output)
    {
        void Finish(string result)
        {
            try { File.WriteAllText(output, result); } catch (IOException) { }
            Application.Current.Exit();
        }
        try
        {
            var csv = "Item,Qty,Note\nTea,2,Café\nCoffee,3,東京\nTotal,=B2+B3,\n";
            using var doc = SheetDocument.Open(System.Text.Encoding.UTF8.GetBytes(csv), FileKind.Csv, "SelfTest");
            var saved = System.Text.Encoding.UTF8.GetString(doc.Save(FileKind.Csv));
            if (saved != csv) { Finish($"fail: the CSV didn't come back byte for byte: {saved}"); return; }
            var total = doc.Cells(0, new CellRange(new CellAddress(3, 1))).Cells.SingleOrDefault().Text;
            if (total != "5") { Finish($"fail: =B2+B3 showed {total}"); return; }
            var window = new DocumentWindow(SheetDocument.Open(System.Text.Encoding.UTF8.GetBytes(csv), FileKind.Csv, "SelfTest"), null);
            window.Activate();
            // Passes only once the window is up and its grid has drawn cells from the engine; gives up after 20 s.
            var started = DateTime.UtcNow;
            var timer = window.DispatcherQueue.CreateTimer();
            timer.Interval = TimeSpan.FromMilliseconds(250);
            timer.Tick += (_, _) =>
            {
                var drawn = window.Grid.HasPainted && window.Grid.ActualWidth > 0 && window.Title.StartsWith("SelfTest", StringComparison.Ordinal);
                if (drawn)
                {
                    timer.Stop();
                    Finish($"ok {SheetDocument.EngineVersion} window {window.Grid.ActualWidth:0}x{window.Grid.ActualHeight:0} \"{window.Title}\"");
                }
                else if (DateTime.UtcNow - started > TimeSpan.FromSeconds(20))
                {
                    timer.Stop();
                    Finish($"fail: the grid didn't draw (painted {window.Grid.HasPainted}, {window.Grid.ActualWidth:0}x{window.Grid.ActualHeight:0}, title \"{window.Title}\")");
                }
            };
            timer.Start();
        }
        catch (Exception error)
        {
            Finish("fail: " + error);
        }
    }
}
