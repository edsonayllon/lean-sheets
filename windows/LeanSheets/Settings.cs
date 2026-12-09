using System.Text.Json;

namespace LeanSheets;

/// <summary>
/// What the app remembers between launches, in %LOCALAPPDATA%\Lean Sheets: recent files, the window's size, zoom,
/// whether the assistant is open and whether the person agreed to send cells to it. Small, and written whole.
/// </summary>
public sealed class Settings
{
    public List<string> Recent { get; set; } = [];
    public double WindowWidth { get; set; } = 1120;
    public double WindowHeight { get; set; } = 760;
    public double Zoom { get; set; } = 1;
    public bool AssistantOpen { get; set; }
    public bool AssistantConsent { get; set; }
    /// <summary>The Microsoft Store ID key the assistant's requests carry, and when it was made (see MicrosoftStore).</summary>
    public string StoreKey { get; set; } = "";
    public DateTime StoreKeyMade { get; set; }
    /// <summary>A random id for this install, echoed back in the store's key. Not trusted by the server.</summary>
    public string StoreInstall { get; set; } = "";
    /// <summary>For development: the assistant's server (the functions emulator); empty is production.</summary>
    public string AssistantApi { get; set; } = "";

    public static string Folder { get; } = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Lean Sheets");
    private static string FilePath => Path.Combine(Folder, "settings.json");

    private static Settings? _current;
    public static Settings Current => _current ??= Load();

    private static Settings Load()
    {
        try
        {
            return File.Exists(FilePath) ? JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath)) ?? new() : new();
        }
        catch (Exception)
        {
            // A settings file that can't be read is replaced, never a reason not to open.
            return new();
        }
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(Folder);
            var temp = FilePath + ".tmp";
            File.WriteAllText(temp, JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true }));
            File.Move(temp, FilePath, overwrite: true);
        }
        catch (Exception)
        {
            // Remembering is a convenience: losing it isn't worth interrupting anyone over.
        }
    }

    public void AddRecent(string path)
    {
        Recent.RemoveAll(p => string.Equals(p, path, StringComparison.OrdinalIgnoreCase));
        Recent.Insert(0, path);
        if (Recent.Count > 12) Recent.RemoveRange(12, Recent.Count - 12);
        Save();
    }
}

/// <summary>Writes an unexpected error to a log beside the settings, for a bug report. Nothing leaves the PC.</summary>
public static class Crash
{
    public static void Record(Exception error)
    {
        try
        {
            Directory.CreateDirectory(Settings.Folder);
            File.AppendAllText(Path.Combine(Settings.Folder, "errors.log"), $"{DateTime.Now:O}\n{error}\n\n");
        }
        catch (Exception)
        {
            // Nowhere left to say it.
        }
    }
}
