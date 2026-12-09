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
    public sealed record Note(string Draft, string? Original, string Name, FileKind Kind, DateTime Saved);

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
            var note = new Note(DraftPath(kind), original, doc.Info.Name, kind, DateTime.Now);
            File.WriteAllText(NotePath, JsonSerializer.Serialize(note));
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
                if (JsonSerializer.Deserialize<Note>(File.ReadAllText(file)) is { } note && File.Exists(note.Draft)) notes.Add(note);
                else TryDelete(file);
            }
            catch (Exception)
            {
                TryDelete(file);
            }
        }
        return notes.OrderByDescending(n => n.Saved).ToList();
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
