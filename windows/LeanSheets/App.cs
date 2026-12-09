using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.XamlTypeInfo;

namespace LeanSheets;

public static class Program
{
    [STAThread]
    public static void Main(string[] args)
    {
        WinRT.ComWrappersSupport.InitializeComWrappers();
        Application.Start(p =>
        {
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            _ = new App();
        });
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
        Documents.Start(arguments.Where(a => !a.StartsWith("--", StringComparison.Ordinal)).ToArray());
    }
}
