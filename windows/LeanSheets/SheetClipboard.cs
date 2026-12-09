using LeanSheets.Engine;
using Windows.ApplicationModel.DataTransfer;

namespace LeanSheets;

/// <summary>
/// The Windows clipboard, holding cells twice: as Unicode text (tab-separated) for Excel, Notepad and the rest,
/// and in Lean Sheets' own format ("org.leansheets.cells", the same JSON the Mac app writes) with the formulas,
/// array formulas and where they came from, so a cut moves between windows as it does on the Mac.
/// </summary>
public static class SheetClipboard
{
    public const string Format = "org.leansheets.cells";

    /// <summary>The last payload written here, so the text can be kept when it alone is replaced (after a move).</summary>
    private static string? _lastText;

    public static Task WriteAsync(string text, string payload)
    {
        _lastText = text;
        var package = new DataPackage { RequestedOperation = DataPackageOperation.Copy };
        package.SetText(text);
        if (!string.IsNullOrEmpty(payload)) package.SetData(Format, payload);
        Clipboard.SetContent(package);
        Clipboard.Flush();
        return Task.CompletedTask;
    }

    /// <summary>After a move: the cells now come from where they landed. The text stays as it was.</summary>
    public static Task WritePayloadAsync(string payload) => WriteAsync(_lastText ?? "", payload);

    /// <summary>What's on the clipboard: Lean Sheets' own cells, another program's text, or neither.</summary>
    public static async Task<(string? Payload, string? Text)> ReadAsync()
    {
        try
        {
            var view = Clipboard.GetContent();
            string? payload = null, text = null;
            if (view.Contains(Format) && await view.GetDataAsync(Format) is string p) payload = p;
            if (view.Contains(StandardDataFormats.Text)) text = await view.GetTextAsync();
            return (payload, text);
        }
        catch (Exception)
        {
            // Another program holding the clipboard open: nothing to paste this time.
            return (null, null);
        }
    }
}
