using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.XamlTypeInfo;
using Microsoft.Windows.AppLifecycle;

namespace LeanSheets;

public static class Program
{
    /// <summary>The UI thread's queue, for files handed over by a second launch (which arrive on another thread).</summary>
    public static DispatcherQueue? UiQueue { get; private set; }

    [STAThread]
    public static int Main(string[] args)
    {
        WinRT.ComWrappersSupport.InitializeComWrappers();
        // One Lean Sheets per person, as on the Mac: double-clicking a file while it's running opens it in the
        // running app, where an already open file comes forward and unsaved drafts belong to one process. The
        // self-test runs on its own.
        if (!args.Contains("--self-test"))
        {
            var main = AppInstance.FindOrRegisterForKey("LeanSheets");
            if (!main.IsCurrent)
            {
                var activation = AppInstance.GetCurrent().GetActivatedEventArgs();
                // Sent from another thread and waited for here, so this thread doesn't block the hand-over.
                Task.Run(() => main.RedirectActivationToAsync(activation).AsTask()).Wait(TimeSpan.FromSeconds(10));
                return 0;
            }
            main.Activated += (_, activation) => UiQueue?.TryEnqueue(() => Documents.Start(Arguments.Files(activation), handedOver: true));
        }
        Application.Start(p =>
        {
            UiQueue = DispatcherQueue.GetForCurrentThread();
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(UiQueue));
            _ = new App();
        });
        return 0;
    }
}

/// <summary>The files a launch names: from this process's command line, or from a launch handed over to it.</summary>
public static class Arguments
{
    public static string[] Files(string[] args) =>
        args.Where(a => !a.StartsWith("--", StringComparison.Ordinal) && IsSpreadsheet(a)).ToArray();

    public static string[] Files(AppActivationArguments activation)
    {
        if (activation.Kind == ExtendedActivationKind.File && activation.Data is Windows.ApplicationModel.Activation.IFileActivatedEventArgs file)
        {
            return file.Files.Select(f => f.Path).Where(IsSpreadsheet).ToArray();
        }
        if (activation.Data is Windows.ApplicationModel.Activation.ILaunchActivatedEventArgs launch) return Files(Split(launch.Arguments ?? ""));
        return [];
    }

    private static bool IsSpreadsheet(string path) =>
        Files_.OpenExtensions.Contains(Path.GetExtension(path).ToLowerInvariant()) && File.Exists(path);

    private static class Files_
    {
        public static readonly HashSet<string> OpenExtensions = [.. LeanSheets.Files.OpenExtensions];
    }

    /// <summary>A command line split as Windows splits one: spaces between arguments, quotes around one with spaces.</summary>
    public static string[] Split(string line)
    {
        var parts = new List<string>();
        var current = new System.Text.StringBuilder();
        var quoted = false;
        var any = false;
        foreach (var ch in line)
        {
            if (ch == '"') { quoted = !quoted; any = true; continue; }
            if (char.IsWhiteSpace(ch) && !quoted)
            {
                if (any) parts.Add(current.ToString());
                current.Clear();
                any = false;
                continue;
            }
            current.Append(ch);
            any = true;
        }
        if (any) parts.Add(current.ToString());
        return parts.ToArray();
    }
}

/// <summary>
/// The app: one window per document. Files given on the command line (a double-click, Open With) each open in a
/// window; with none, a new sheet does, after offering back any work a crash left unsaved.
/// <c>--self-test &lt;file&gt;</c> checks that the engine loads and a window draws, writes the result to the
/// file and quits (the CI smoke test).
/// </summary>
public sealed class App : Application, IXamlMetadataProvider
{
    // An app with an App.xaml gets this from the code XAML generates: it tells the XAML reader about WinUI's types,
    // which WinUI's own theme resources are written in. Without it they can't be read and the app stops at launch.
    private readonly XamlControlsXamlMetaDataProvider _xamlTypes = new();

    public IXamlType GetXamlType(Type type) => _xamlTypes.GetXamlType(type);
    public IXamlType GetXamlType(string fullName) => _xamlTypes.GetXamlType(fullName);
    public XmlnsDefinition[] GetXmlnsDefinitions() => _xamlTypes.GetXmlnsDefinitions();

    public App()
    {
        UnhandledException += (_, e) => Crash.Record(e.Exception);
        AppDomain.CurrentDomain.UnhandledException += (_, e) => { if (e.ExceptionObject is Exception x) Crash.Record(x); };
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        Resources.MergedDictionaries.Add(new XamlControlsResources());
        var arguments = Environment.GetCommandLineArgs().Skip(1).ToArray();
        var selfTest = Array.IndexOf(arguments, "--self-test");
        if (selfTest >= 0 && selfTest + 1 < arguments.Length)
        {
            SelfTest.Run(arguments[selfTest + 1]);
            return;
        }
        Documents.Start(Arguments.Files(arguments));
    }
}
