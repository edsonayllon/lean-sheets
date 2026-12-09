using System.Text.Json;
using LeanSheets.Engine;

namespace LeanSheets;

/// <summary>
/// Unsaved work is kept safe if the app or the PC crashes. Thirty seconds after an edit, a draft of the document
/// (in its own kind, so nothing is converted) goes to %LOCALAPPDATA%\Lean Sheets\Recovery with a note of the
/// file it belongs to. Saving, closing without saving, or reverting removes it. At the next launch, drafts that
/// are still there are offered back. Drafts never overwrite the person's file: restoring opens a draft as an
/// edited copy, and saving it is their choice.
/// </summary>
public sealed class Recovery
{
    /// <summary>A draft, the file it belongs to, and the process keeping it (a running one's drafts aren't left over).</summary>
    public sealed record Note(string Draft, string? Original, string Name, FileKind Kind, DateTime Saved, int Process = 0);

    public static string Folder => Path.Combine(Settings.Folder, "Recovery");

    private readonly string _id = Guid.NewGuid().ToString("N");

    private string DraftPath(FileKind kind) => Path.Combine(Folder, _id + kind.Extension());
    private string NotePath => Path.Combine(Folder, _id + ".json");

    /// <summary>Writes the document's draft. Failing to is never a reason to interrupt anyone.</summary>
    public void Keep(SheetDocument doc, string? original)
    {
        try
        {
            Directory.CreateDirectory(Folder);
            var kind = doc.Info.Kind;
            Files.WriteAtomically(DraftPath(kind), doc.Save(kind));
            var note = new Note(DraftPath(kind), original, doc.Info.Name, kind, DateTime.Now, Environment.ProcessId);
            File.WriteAllText(NotePath, JsonSerializer.Serialize(note, AppJson.Default.Note));
        }
        catch (Exception error)
        {
            Crash.Record(error);
        }
    }

    public void Forget()
    {
        foreach (var kind in Enum.GetValues<FileKind>()) TryDelete(DraftPath(kind));
        TryDelete(NotePath);
    }

    /// <summary>Drafts left by a run that didn't end well, newest first.</summary>
    public static IReadOnlyList<Note> Left()
    {
        if (!Directory.Exists(Folder)) return [];
        var notes = new List<Note>();
        foreach (var file in Directory.GetFiles(Folder, "*.json"))
        {
            try
            {
                if (JsonSerializer.Deserialize(File.ReadAllText(file), AppJson.Default.Note) is not { } note || !File.Exists(note.Draft)) { TryDelete(file); continue; }
                // Kept by a Lean Sheets that's still running (one started apart from the others, as the self-test is):
                // its document is open, not lost.
                if (note.Process != Environment.ProcessId && IsRunningLeanSheets(note.Process)) continue;
                notes.Add(note);
            }
            catch (Exception)
            {
                TryDelete(file);
            }
        }
        return notes.OrderByDescending(n => n.Saved).ToList();
    }

    private static bool IsRunningLeanSheets(int id)
    {
        if (id <= 0) return false;
        try
        {
            using var process = System.Diagnostics.Process.GetProcessById(id);
            return !process.HasExited && process.ProcessName.Equals("LeanSheets", StringComparison.OrdinalIgnoreCase);
        }
        catch (ArgumentException)
        {
            return false; // no such process
        }
        catch (InvalidOperationException)
        {
            return false;
        }
    }

    public static void Discard(Note note)
    {
        TryDelete(note.Draft);
        TryDelete(Path.ChangeExtension(note.Draft, ".json"));
    }

    private static void TryDelete(string path)
    {
        try { if (File.Exists(path)) File.Delete(path); } catch (IOException) { } catch (UnauthorizedAccessException) { }
    }
}
