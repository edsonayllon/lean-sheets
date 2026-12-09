using System.Runtime.InteropServices;
using Microsoft.Win32;
using Windows.ApplicationModel;

namespace LeanSheets;

/// <summary>
/// Offering Lean Sheets for CSV and Excel files. The Store's copy declares them in its manifest. The zip's copy
/// has no installer, so when the person asks (Help › Open CSV and Excel Files with Lean Sheets) it lists itself
/// for their account only, under HKEY_CURRENT_USER: in Open with, and as a registered app in Settings › Default
/// apps. Windows still asks the person to choose it; nothing here makes it the default.
/// </summary>
public static partial class FileAssociations
{
    private const string ProgId = "LeanSheets.Spreadsheet";
    private const string AppName = "Lean Sheets";
    private static readonly string[] Extensions = [".csv", ".tsv", ".xlsx", ".ods", ".xls"];

    public static bool IsPackaged()
    {
        try
        {
            _ = Package.Current.Id;
            return true;
        }
        catch (InvalidOperationException)
        {
            return false;
        }
        catch (COMException)
        {
            return false;
        }
    }

    /// <summary>Lists the app for the current user, and opens Default apps at it.</summary>
    public static async Task OfferAsync()
    {
        if (!IsPackaged() && Environment.ProcessPath is { } exe)
        {
            Register(exe);
        }
        await Windows.System.Launcher.LaunchUriAsync(new Uri("ms-settings:defaultapps?registeredAppUser=" + Uri.EscapeDataString(AppName)));
    }

    private static void Register(string exe)
    {
        var command = $"\"{exe}\" \"%1\"";
        var icon = Path.Combine(Path.GetDirectoryName(exe) ?? "", "Assets", "LeanSheets.ico");
        using (var prog = Registry.CurrentUser.CreateSubKey($@"Software\Classes\{ProgId}"))
        {
            prog.SetValue("", "Spreadsheet");
            using (var defaultIcon = prog.CreateSubKey("DefaultIcon")) defaultIcon.SetValue("", File.Exists(icon) ? icon : $"{exe},0");
            using var open = prog.CreateSubKey(@"shell\open\command");
            open.SetValue("", command);
        }
        foreach (var ext in Extensions)
        {
            using var key = Registry.CurrentUser.CreateSubKey($@"Software\Classes\{ext}\OpenWithProgids");
            key.SetValue(ProgId, Array.Empty<byte>(), RegistryValueKind.None);
        }
        using (var app = Registry.CurrentUser.CreateSubKey(@"Software\Classes\Applications\LeanSheets.exe"))
        {
            app.SetValue("FriendlyAppName", AppName);
            using (var supported = app.CreateSubKey("SupportedTypes")) foreach (var ext in Extensions) supported.SetValue(ext, "");
            using var open = app.CreateSubKey(@"shell\open\command");
            open.SetValue("", command);
        }
        using (var capabilities = Registry.CurrentUser.CreateSubKey(@"Software\Ayllon Labs\Lean Sheets\Capabilities"))
        {
            capabilities.SetValue("ApplicationName", AppName);
            capabilities.SetValue("ApplicationDescription", "A small, fast app for opening and editing CSV and Excel files.");
            using var associations = capabilities.CreateSubKey("FileAssociations");
            foreach (var ext in Extensions) associations.SetValue(ext, ProgId);
        }
        using (var registered = Registry.CurrentUser.CreateSubKey(@"Software\RegisteredApplications"))
        {
            registered.SetValue(AppName, @"Software\Ayllon Labs\Lean Sheets\Capabilities");
        }
        // Tells Explorer the associations changed, so Open with lists the app at once.
        SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero);
    }

    [LibraryImport("shell32.dll")]
    private static partial void SHChangeNotify(int eventId, uint flags, IntPtr item1, IntPtr item2);
}
