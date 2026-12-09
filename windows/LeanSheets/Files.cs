using LeanSheets.Engine;
using Microsoft.UI.Xaml;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace LeanSheets;

/// <summary>Opening and saving files: the pickers, and a write that never leaves half a file behind.</summary>
public static class Files
{
    public static readonly string[] OpenExtensions = [".csv", ".tsv", ".tab", ".txt", ".xlsx", ".xlsm", ".ods", ".xls"];

    public static async Task<string?> PickOpenAsync(Window window)
    {
        var picker = new FileOpenPicker { SuggestedStartLocation = PickerLocationId.DocumentsLibrary, ViewMode = PickerViewMode.List };
        foreach (var ext in OpenExtensions) picker.FileTypeFilter.Add(ext);
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(window));
        var file = await picker.PickSingleFileAsync();
        return file?.Path;
    }

    /// <summary>Save As: where, and in which kind. The kinds offered start with <paramref name="current"/>.</summary>
    public static async Task<(string Path, FileKind Kind)?> PickSaveAsync(Window window, string name, FileKind current)
    {
        var picker = new FileSavePicker { SuggestedStartLocation = PickerLocationId.DocumentsLibrary, SuggestedFileName = name };
        var kinds = new List<FileKind> { FileKind.Xlsx, FileKind.Csv, FileKind.Tsv };
        if (kinds.Remove(current)) kinds.Insert(0, current);
        foreach (var kind in kinds)
        {
            picker.FileTypeChoices.Add(kind switch
            {
                FileKind.Xlsx => "Excel workbook",
                FileKind.Tsv => "Tab-separated text",
                _ => "Comma-separated values",
            }, new List<string> { kind.Extension() });
        }
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(window));
        var file = await picker.PickSaveFileAsync();
        if (file is null) return null;
        return (file.Path, FileKinds.FromExtension(Path.GetExtension(file.Path)));
    }

    /// <summary>
    /// Writes the whole file or nothing: to a temporary file beside it, then swapped in. A file another program has
    /// open without sharing (Excel keeps every file it shows open) can't be replaced; that's said plainly.
    /// </summary>
    public static void WriteAtomically(string path, byte[] bytes)
    {
        var folder = Path.GetDirectoryName(Path.GetFullPath(path)) ?? ".";
        var temp = Path.Combine(folder, $".~{Path.GetFileName(path)}.{Guid.NewGuid():N}.tmp");
        try
        {
            File.WriteAllBytes(temp, bytes);
            if (File.Exists(path)) File.Replace(temp, path, null, ignoreMetadataErrors: true); else File.Move(temp, path);
        }
        catch (IOException error) when (IsInUse(error))
        {
            throw new IOException($"{Path.GetFileName(path)} is open in another program, such as Excel, so it couldn't be replaced. Close it there and save again. The file is unchanged.", error);
        }
        finally
        {
            try { if (File.Exists(temp)) File.Delete(temp); } catch (IOException) { }
        }
    }

    private static bool IsInUse(IOException error) => (error.HResult & 0xFFFF) is 32 or 33 or 1175 or 1176 or 1177;

    public static string DisplayName(string path) => Path.GetFileNameWithoutExtension(path);
}
