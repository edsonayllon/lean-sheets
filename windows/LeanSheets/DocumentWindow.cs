using LeanSheets.Engine;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Windows.System;
using Windows.UI.Core;

namespace LeanSheets;

/// <summary>
/// One open spreadsheet in its window: the title bar with the find capsule and the assistant's button, the menus,
/// the formula bar, the grid, sheet tabs and the live summary along the bottom. The counterpart of the Mac's
/// SheetWindowController. Saves happen only when asked; unsaved work goes to a draft (Recovery) meanwhile.
/// </summary>
public sealed partial class DocumentWindow : Window
{
    public SheetDocument Doc { get; private set; }
    /// <summary>The file on disk, or null for a new sheet or a converted copy, which Save asks where to put.</summary>
    public string? FilePath { get; private set; }

    public SheetGrid Grid { get; } = new();
    private readonly TextBlock _title = new() { VerticalAlignment = VerticalAlignment.Center, FontSize = 12, Margin = new Thickness(8, 0, 0, 0) };
    private readonly TextBlock _reference = new() { VerticalAlignment = VerticalAlignment.Center, FontWeight = FontWeights.SemiBold, FontSize = Theme.BarFontSize, Width = 72, TextAlignment = TextAlignment.Center };
    private readonly TextBox _formula = new() { PlaceholderText = "", BorderThickness = new Thickness(0), Background = new SolidColorBrush(Colors.Transparent), VerticalAlignment = VerticalAlignment.Center, FontSize = 13 };
    private readonly TextBox _find = new() { PlaceholderText = "Find", Width = 220, CornerRadius = new CornerRadius(16), VerticalAlignment = VerticalAlignment.Center, Padding = new Thickness(12, 5, 8, 5) };
    private readonly StackPanel _tabs = new() { Orientation = Orientation.Horizontal, Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
    private readonly Border _tabPlate = new() { CornerRadius = new CornerRadius(6), Height = 24, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center, IsHitTestVisible = false };
    private readonly TranslateTransform _tabPlateMove = new();
    private readonly TextBlock _status = new() { VerticalAlignment = VerticalAlignment.Center, TextAlignment = TextAlignment.Right, FontSize = Theme.BarFontSize, TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly InfoBar _info = new() { IsClosable = true, Severity = InfoBarSeverity.Informational, IsOpen = false };
    private readonly Grid _root = new();
    private readonly Grid _titleBar = new() { Height = 44 };
    private readonly Recovery _recovery = new();
    private readonly Microsoft.UI.Dispatching.DispatcherQueueTimer _draftTimer;
    private FileSystemWatcher? _watcher;
    private DateTime _lastWrite;
    private string _query = "";
    private bool _closing;
    public AssistantPane? Assistant { get; private set; }
    private readonly ColumnDefinition _assistantColumn = new() { Width = new GridLength(0) };

    public DocumentWindow(SheetDocument doc, string? path)
    {
        Doc = doc;
        FilePath = path;
        SystemBackdrop = new MicaBackdrop();
        ExtendsContentIntoTitleBar = true;
        AppWindow.Resize(new Windows.Graphics.SizeInt32((int)Settings.Current.WindowWidth, (int)Settings.Current.WindowHeight));
        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "LeanSheets.ico");
        if (File.Exists(icon)) AppWindow.SetIcon(icon);
        AppWindow.Closing += OnClosing;
        AppWindow.Changed += (_, e) =>
        {
            if (e.DidSizeChange && AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Restored })
            {
                Settings.Current.WindowWidth = AppWindow.Size.Width;
                Settings.Current.WindowHeight = AppWindow.Size.Height;
            }
        };
        _draftTimer = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread().CreateTimer();
        _draftTimer.Interval = TimeSpan.FromSeconds(30);
        _draftTimer.IsRepeating = false;
        _draftTimer.Tick += (_, _) => KeepDraft();

        Build();
        Grid.Zoom = Settings.Current.Zoom;
        Grid.Load(Doc, Doc.Info.Sheet);
        Grid.SelectionChanged += () => { UpdateFormulaBar(); UpdateStatus(); };
        Grid.EditingTextChanged += text => _formula.Text = text ?? Doc.Input(Grid.Sheet, Grid.Active).Input;
        Grid.Refused += refusal => _ = Dialogs.TellAsync(Content.XamlRoot, refusal.Title, refusal.Message);
        Grid.Edited += _ => DocumentChanged();
        UpdateTitle();
        ShowSheets();
        UpdateFormulaBar();
        UpdateStatus();
        Watch();
        if (Doc.ConvertedMessage is { } converted) ShowInfo("Opened as a copy", converted);
        Activated += (_, e) => { if (e.WindowActivationState != WindowActivationState.Deactivated) ReloadIfChangedOnDisk(); };
        Closed += (_, _) => { Release(); Documents.Closed(this); };
    }

    // MARK: Layout

    private void Build()
    {
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // title bar
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // menus
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // formula bar
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // message
        _root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        _root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(Theme.BottomBarHeight) });

        // The title bar: the app's icon and the file's name on the left, find and the assistant on the right,
        // and room for the window's own buttons.
        _titleBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _titleBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        _titleBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _titleBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(140) });
        var icon = new FontIcon { Glyph = "", FontSize = 14, Margin = new Thickness(14, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        var left = new StackPanel { Orientation = Orientation.Horizontal, Children = { icon, _title } };
        _titleBar.Children.Add(left);
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        _find.TextChanged += (_, _) => { _query = _find.Text; UpdateMatches(); UpdateStatus(); };
        _find.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter) { FindNext(backwards: Down(VirtualKey.Shift)); e.Handled = true; }
            else if (e.Key == VirtualKey.Escape) { _find.Text = ""; Grid.Focus(FocusState.Programmatic); e.Handled = true; }
        };
        right.Children.Add(_find);
        var assistant = IconButton("", "Assistant (Ctrl+Shift+A)", (_, _) => ToggleAssistant());
        right.Children.Add(assistant);
        Microsoft.UI.Xaml.Controls.Grid.SetColumn(right, 2);
        _titleBar.Children.Add(right);
        _root.Children.Add(_titleBar);
        SetTitleBar(_titleBar);
        // The find capsule and the button take clicks; the rest of the bar drags the window.
        _titleBar.Loaded += (_, _) => SetPassThrough(right);
        _titleBar.SizeChanged += (_, _) => SetPassThrough(right);

        var menus = BuildMenus();
        Microsoft.UI.Xaml.Controls.Grid.SetRow(menus, 1);
        _root.Children.Add(menus);

        var formulaBar = new Grid { Height = 32, Margin = new Thickness(8, 0, 8, 4), CornerRadius = new CornerRadius(8), Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"] };
        formulaBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        formulaBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        formulaBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var fx = new TextBlock { Text = "fx", FontStyle = Windows.UI.Text.FontStyle.Italic, Opacity = 0.6, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(4, 0, 4, 0) };
        Microsoft.UI.Xaml.Controls.Grid.SetColumn(fx, 1);
        Microsoft.UI.Xaml.Controls.Grid.SetColumn(_formula, 2);
        formulaBar.Children.Add(_reference);
        formulaBar.Children.Add(fx);
        formulaBar.Children.Add(_formula);
        _formula.GotFocus += (_, _) => { if (Grid.IsEditing) Grid.CommitEditing(); };
        _formula.KeyDown += OnFormulaKey;
        Microsoft.UI.Xaml.Controls.Grid.SetRow(formulaBar, 2);
        _root.Children.Add(formulaBar);

        Microsoft.UI.Xaml.Controls.Grid.SetRow(_info, 3);
        _root.Children.Add(_info);

        // The sheet, with the assistant beside it when it's open.
        var body = new Grid();
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        body.ColumnDefinitions.Add(_assistantColumn);
        body.Children.Add(Grid);
        Microsoft.UI.Xaml.Controls.Grid.SetRow(body, 4);
        _root.Children.Add(body);
        _body = body;

        // Sheet tabs on the left, a live summary of the selection on the right.
        var bottom = new Grid { Padding = new Thickness(8, 0, 12, 0) };
        bottom.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bottom.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var tabsHost = new Grid();
        _tabPlate.RenderTransform = _tabPlateMove;
        tabsHost.Children.Add(_tabPlate);
        tabsHost.Children.Add(_tabs);
        bottom.Children.Add(new ScrollViewer { Content = tabsHost, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, HorizontalScrollMode = ScrollMode.Enabled });
        Microsoft.UI.Xaml.Controls.Grid.SetColumn(_status, 1);
        bottom.Children.Add(_status);
        Microsoft.UI.Xaml.Controls.Grid.SetRow(bottom, 5);
        _root.Children.Add(bottom);

        Grid.ContextFlyout = ContextMenu();
        _root.ActualThemeChanged += (_, _) => ColorTabs();
        Content = _root;
    }

    private Grid _body = null!;

    private void SetPassThrough(FrameworkElement element)
    {
        if (element.XamlRoot is null) return;
        var scale = element.XamlRoot.RasterizationScale;
        var bounds = element.TransformToVisual(null).TransformBounds(new Windows.Foundation.Rect(0, 0, element.ActualWidth, element.ActualHeight));
        var rect = new Windows.Graphics.RectInt32((int)(bounds.X * scale), (int)(bounds.Y * scale), (int)(bounds.Width * scale), (int)(bounds.Height * scale));
        InputNonClientPointerSource.GetForWindowId(AppWindow.Id).SetRegionRects(NonClientRegionKind.Passthrough, [rect]);
    }

    private static Button IconButton(string glyph, string tip, RoutedEventHandler click)
    {
        var button = new Button
        {
            Content = new FontIcon { Glyph = glyph, FontSize = 16 },
            Width = 36,
            Height = 32,
            Padding = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            CornerRadius = new CornerRadius(6),
        };
        ToolTipService.SetToolTip(button, tip);
        button.Click += click;
        return button;
    }

    // MARK: Menus and shortcuts

    /// <summary>A command in a menu, with its shortcut on the window (a menu's own shortcuts work only while it's open).</summary>
    private MenuFlyoutItem Item(string text, Action run, VirtualKey key = VirtualKey.None, VirtualKeyModifiers modifiers = VirtualKeyModifiers.None, string? glyph = null)
    {
        var item = new MenuFlyoutItem { Text = text };
        if (glyph is not null) item.Icon = new FontIcon { Glyph = glyph };
        item.Click += (_, _) => run();
        if (key != VirtualKey.None)
        {
            var accelerator = new KeyboardAccelerator { Key = key, Modifiers = modifiers };
            accelerator.Invoked += (_, e) => { e.Handled = true; run(); };
            _root.KeyboardAccelerators.Add(accelerator);
            item.KeyboardAcceleratorTextOverride = ShortcutText(key, modifiers);
        }
        return item;
    }

    private static string ShortcutText(VirtualKey key, VirtualKeyModifiers modifiers)
    {
        var parts = new List<string>();
        if (modifiers.HasFlag(VirtualKeyModifiers.Control)) parts.Add("Ctrl");
        if (modifiers.HasFlag(VirtualKeyModifiers.Shift)) parts.Add("Shift");
        if (modifiers.HasFlag(VirtualKeyModifiers.Menu)) parts.Add("Alt");
        parts.Add(key switch
        {
            (VirtualKey)187 => "+",
            (VirtualKey)189 => "-",
            VirtualKey.Number0 => "0",
            VirtualKey.Number5 => "5",
            _ => key.ToString(),
        });
        return string.Join("+", parts);
    }

    private const VirtualKeyModifiers Ctrl = VirtualKeyModifiers.Control;
    private const VirtualKeyModifiers CtrlShift = VirtualKeyModifiers.Control | VirtualKeyModifiers.Shift;

    private MenuFlyoutSubItem _recent = new() { Text = "Open Recent" };

    private MenuBar BuildMenus()
    {
        var file = new MenuBarItem { Title = "File" };
        file.Items.Add(Item("New", () => Documents.New(), VirtualKey.N, Ctrl));
        file.Items.Add(Item("Open…", () => _ = Documents.OpenWithPickerAsync(this), VirtualKey.O, Ctrl));
        file.Items.Add(_recent);
        file.Items.Add(new MenuFlyoutSeparator());
        file.Items.Add(Item("Save", () => _ = SaveAsync(), VirtualKey.S, Ctrl));
        file.Items.Add(Item("Save As…", () => _ = SaveAsAsync(), VirtualKey.S, CtrlShift));
        file.Items.Add(new MenuFlyoutSeparator());
        file.Items.Add(Item("Close", () => _ = RequestCloseAsync(), VirtualKey.W, Ctrl));
        file.Items.Add(Item("Exit", () => _ = Documents.CloseAllAsync()));
        file.Items[0].Loaded += (_, _) => FillRecent();
        _recent.Loaded += (_, _) => FillRecent();

        var edit = new MenuBarItem { Title = "Edit" };
        edit.Items.Add(Item("Undo", Undo, VirtualKey.Z, Ctrl));
        edit.Items.Add(Item("Redo", Redo, VirtualKey.Y, Ctrl));
        edit.Items.Add(new MenuFlyoutSeparator());
        edit.Items.Add(Item("Cut", () => _ = ClipboardAsync("cut"), VirtualKey.X, Ctrl));
        edit.Items.Add(Item("Copy", () => _ = ClipboardAsync("copy"), VirtualKey.C, Ctrl));
        edit.Items.Add(Item("Paste", () => _ = ClipboardAsync("paste"), VirtualKey.V, Ctrl));
        edit.Items.Add(Item("Select All", SelectAll, VirtualKey.A, Ctrl));
        edit.Items.Add(new MenuFlyoutSeparator());
        edit.Items.Add(Item("Fill Down", () => Grid.Fill(down: true), VirtualKey.D, Ctrl));
        edit.Items.Add(Item("Fill Right", () => Grid.Fill(down: false), VirtualKey.R, Ctrl));
        edit.Items.Add(new MenuFlyoutSeparator());
        edit.Items.Add(Item("Find", FocusFind, VirtualKey.F, Ctrl));
        edit.Items.Add(Item("Find Next", () => FindNext(false), VirtualKey.F3));
        edit.Items.Add(Item("Find Previous", () => FindNext(true), VirtualKey.F3, VirtualKeyModifiers.Shift));
        edit.Items.Add(Item("Replace…", () => _ = ReplaceAsync(), VirtualKey.H, Ctrl));

        var sheet = new MenuBarItem { Title = "Sheet" };
        sheet.Items.Add(Item("Insert Rows Above", () => InsertRows(below: false)));
        sheet.Items.Add(Item("Insert Rows Below", () => InsertRows(below: true)));
        sheet.Items.Add(Item("Insert Columns Before", () => InsertColumns(after: false)));
        sheet.Items.Add(Item("Insert Columns After", () => InsertColumns(after: true)));
        sheet.Items.Add(new MenuFlyoutSeparator());
        sheet.Items.Add(Item("Delete Rows", DeleteRows));
        sheet.Items.Add(Item("Delete Columns", DeleteColumns));
        sheet.Items.Add(new MenuFlyoutSeparator());
        sheet.Items.Add(Item("Sort Ascending", () => Sort(ascending: true)));
        sheet.Items.Add(Item("Sort Descending", () => Sort(ascending: false)));

        var format = new MenuBarItem { Title = "Format" };
        format.Items.Add(Item("Bold", () => _ = ToggleFontAsync("Bold", f => f.Bold, (b) => new FontChange(Bold: b)), VirtualKey.B, Ctrl));
        format.Items.Add(Item("Italic", () => _ = ToggleFontAsync("Italic", f => f.Italic, (b) => new FontChange(Italic: b)), VirtualKey.I, Ctrl));
        format.Items.Add(Item("Underline", () => _ = ToggleFontAsync("Underline", f => f.Underline, (b) => new FontChange(Underline: b)), VirtualKey.U, Ctrl));
        format.Items.Add(Item("Strikethrough", () => _ = ToggleFontAsync("Strikethrough", f => f.Strike, (b) => new FontChange(Strike: b)), VirtualKey.Number5, Ctrl));
        format.Items.Add(new MenuFlyoutSeparator());
        format.Items.Add(Item("Font…", () => _ = ChooseFontAsync(), VirtualKey.F, CtrlShift));

        var view = new MenuBarItem { Title = "View" };
        view.Items.Add(Item("Zoom In", () => SetZoom(Grid.Zoom * 1.15), (VirtualKey)187, Ctrl));
        view.Items.Add(Item("Zoom Out", () => SetZoom(Grid.Zoom / 1.15), (VirtualKey)189, Ctrl));
        view.Items.Add(Item("Actual Size", () => SetZoom(1), VirtualKey.Number0, Ctrl));
        view.Items.Add(new MenuFlyoutSeparator());
        view.Items.Add(Item("Assistant", ToggleAssistant, VirtualKey.A, CtrlShift));

        var help = new MenuBarItem { Title = "Help" };
        help.Items.Add(Item("Open CSV and Excel Files with Lean Sheets", () => _ = Launcher.LaunchUriAsync(new Uri("ms-settings:defaultapps"))));
        help.Items.Add(Item("About Lean Sheets", () => _ = Dialogs.TellAsync(Content.XamlRoot, "Lean Sheets",
            $"A small, fast app for CSV and Excel files. It saves your file in the format it came in, and leaves everything it didn't edit exactly as it was.\n\nEngine {SheetDocument.EngineVersion}")));

        // Plain keys that belong to the window, not a menu.
        AddKey(VirtualKey.Add, Ctrl, () => SetZoom(Grid.Zoom * 1.15));
        AddKey(VirtualKey.Subtract, Ctrl, () => SetZoom(Grid.Zoom / 1.15));

        return new MenuBar { Items = { file, edit, sheet, format, view, help }, Margin = new Thickness(4, 0, 0, 0) };
    }

    private void AddKey(VirtualKey key, VirtualKeyModifiers modifiers, Action run)
    {
        var accelerator = new KeyboardAccelerator { Key = key, Modifiers = modifiers };
        accelerator.Invoked += (_, e) => { e.Handled = true; run(); };
        _root.KeyboardAccelerators.Add(accelerator);
    }

    private void FillRecent()
    {
        _recent.Items.Clear();
        foreach (var path in Settings.Current.Recent.Where(File.Exists).Take(10))
        {
            var item = new MenuFlyoutItem { Text = Path.GetFileName(path) };
            ToolTipService.SetToolTip(item, path);
            item.Click += (_, _) => Documents.Open(path);
            _recent.Items.Add(item);
        }
        _recent.IsEnabled = _recent.Items.Count > 0;
    }

    private MenuFlyout ContextMenu()
    {
        var menu = new MenuFlyout();
        menu.Items.Add(new MenuFlyoutItem { Text = "Cut", Command = new Run(() => _ = ClipboardAsync("cut")) });
        menu.Items.Add(new MenuFlyoutItem { Text = "Copy", Command = new Run(() => _ = ClipboardAsync("copy")) });
        menu.Items.Add(new MenuFlyoutItem { Text = "Paste", Command = new Run(() => _ = ClipboardAsync("paste")) });
        menu.Items.Add(new MenuFlyoutItem { Text = "Clear", Command = new Run(() => Grid.ClearSelection()) });
        menu.Items.Add(new MenuFlyoutSeparator());
        var insertAbove = new MenuFlyoutItem { Command = new Run(() => InsertRows(false)) };
        var insertBelow = new MenuFlyoutItem { Command = new Run(() => InsertRows(true)) };
        var insertBefore = new MenuFlyoutItem { Command = new Run(() => InsertColumns(false)) };
        var insertAfter = new MenuFlyoutItem { Command = new Run(() => InsertColumns(true)) };
        var deleteRows = new MenuFlyoutItem { Command = new Run(DeleteRows) };
        var deleteColumns = new MenuFlyoutItem { Command = new Run(DeleteColumns) };
        foreach (var i in new MenuFlyoutItemBase[] { insertAbove, insertBelow, insertBefore, insertAfter, new MenuFlyoutSeparator(), deleteRows, deleteColumns, new MenuFlyoutSeparator() })
        {
            menu.Items.Add(i);
        }
        menu.Items.Add(new MenuFlyoutItem { Text = "Sort Ascending", Command = new Run(() => Sort(true)) });
        menu.Items.Add(new MenuFlyoutItem { Text = "Sort Descending", Command = new Run(() => Sort(false)) });
        menu.Opening += (_, _) =>
        {
            var s = Grid.UsedSelection;
            insertAbove.Text = s.RowCount > 1 ? $"Insert {s.RowCount} Rows Above" : "Insert Row Above";
            insertBelow.Text = s.RowCount > 1 ? $"Insert {s.RowCount} Rows Below" : "Insert Row Below";
            insertBefore.Text = s.ColCount > 1 ? $"Insert {s.ColCount} Columns Before" : "Insert Column Before";
            insertAfter.Text = s.ColCount > 1 ? $"Insert {s.ColCount} Columns After" : "Insert Column After";
            deleteRows.Text = s.RowCount > 1 ? $"Delete {s.RowCount} Rows" : "Delete Row";
            deleteColumns.Text = s.ColCount > 1 ? $"Delete {s.ColCount} Columns" : "Delete Column";
        };
        return menu;
    }

    /// <summary>An ICommand for a menu item.</summary>
    private sealed class Run(Action action) : System.Windows.Input.ICommand
    {
        public event EventHandler? CanExecuteChanged { add { } remove { } }
        public bool CanExecute(object? parameter) => true;
        public void Execute(object? parameter) => action();
    }

    private static bool Down(VirtualKey key) => InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    // MARK: State shown

    private void UpdateTitle()
    {
        var name = Doc.Info.Name.Length > 0 ? Doc.Info.Name : "Untitled";
        var ext = FilePath is null ? "" : Path.GetExtension(FilePath);
        var text = (Doc.Info.Edited ? "*" : "") + name + ext;
        _title.Text = text;
        Title = text + " - Lean Sheets";
    }

    private void DocumentChanged()
    {
        UpdateTitle();
        ShowSheets();
        UpdateFormulaBar();
        UpdateStatus();
        if (_query.Length > 0) UpdateMatches();
        if (Doc.Info.Edited) { _draftTimer.Stop(); _draftTimer.Start(); }
        else { _draftTimer.Stop(); _recovery.Forget(); }
    }

    private void ShowInfo(string title, string message, InfoBarSeverity severity = InfoBarSeverity.Informational)
    {
        _info.Title = title;
        _info.Message = message;
        _info.Severity = severity;
        _info.IsOpen = true;
    }

    private void UpdateFormulaBar()
    {
        var s = Grid.Selection;
        _reference.Text = Grid.Mode switch
        {
            SelectionMode.Columns => $"{CellAddress.ColumnName(s.Start.Col)}:{CellAddress.ColumnName(s.End.Col)}",
            SelectionMode.Rows => $"{s.Start.Row + 1}:{s.End.Row + 1}",
            SelectionMode.All => "All",
            _ => s.ToString(),
        };
        if (_formula.FocusState == FocusState.Unfocused && !Grid.IsEditing)
        {
            var input = Doc.Input(Grid.Sheet, Grid.Active);
            _formula.Text = input.Input;
            // A cell of an array formula's range other than its first can't be typed in.
            _formula.IsReadOnly = !input.Editable;
        }
    }

    private void OnFormulaKey(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.Enter:
            case VirtualKey.Tab:
                var text = _formula.Text;
                if (text != Doc.Input(Grid.Sheet, Grid.Active).Input) Grid.Commit(new Dictionary<CellAddress, string> { [Grid.Active] = text }, "Typing");
                Grid.Focus(FocusState.Programmatic);
                e.Handled = true;
                break;
            case VirtualKey.Escape:
                _formula.Text = Doc.Input(Grid.Sheet, Grid.Active).Input;
                Grid.Focus(FocusState.Programmatic);
                e.Handled = true;
                break;
        }
    }

    private void UpdateStatus()
    {
        if (_query.Length > 0)
        {
            var n = Grid.Matches.Count;
            _status.Text = n == 0 ? "No matches" : $"{n} match{(n == 1 ? "" : "es")}";
            return;
        }
        var figures = Doc.Status(Grid.Sheet, Grid.Selection, Grid.Mode == SelectionMode.Cells);
        _status.Inlines.Clear();
        var secondary = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];
        for (var i = 0; i < figures.Count; i++)
        {
            if (i > 0) _status.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = "    " });
            if (figures[i].Label.Length > 0) _status.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = figures[i].Label + " ", Foreground = secondary });
            _status.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = figures[i].Value });
        }
    }

    // MARK: Sheets

    private void ShowSheets()
    {
        var sheets = Doc.Info.Sheets;
        if (_tabs.Children.Count != sheets.Count || _tabs.Children.OfType<Button>().Select(b => b.Tag as string).SequenceEqual(sheets.Select(s => s.Name)) == false)
        {
            _tabs.Children.Clear();
            for (var i = 0; i < sheets.Count; i++)
            {
                var index = i;
                var tab = new Button
                {
                    Content = sheets[i].Name,
                    Tag = sheets[i].Name,
                    FontSize = Theme.BarFontSize,
                    FontWeight = FontWeights.Medium,
                    Padding = new Thickness(12, 2, 12, 2),
                    Height = 24,
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    CornerRadius = new CornerRadius(6),
                };
                tab.Click += (_, _) => ShowSheet(index);
                tab.SizeChanged += (_, _) => MoveTabPlate(animated: false);
                _tabs.Children.Add(tab);
            }
        }
        _tabs.Visibility = sheets.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        _tabPlate.Visibility = _tabs.Visibility;
        ColorTabs();
        MoveTabPlate(animated: false);
    }

    private void ColorTabs()
    {
        _tabPlate.Background = new SolidColorBrush(Theme.For(_root.ActualTheme).SelectionStrong);
    }

    /// <summary>The highlight slides to the chosen sheet.</summary>
    private void MoveTabPlate(bool animated)
    {
        if (Grid.Sheet >= _tabs.Children.Count || _tabs.Children[Grid.Sheet] is not FrameworkElement tab || tab.ActualWidth == 0) return;
        var x = tab.TransformToVisual(_tabs).TransformPoint(new Windows.Foundation.Point(0, 0)).X;
        _tabPlate.Width = tab.ActualWidth;
        if (!animated)
        {
            _tabPlateMove.X = x;
            return;
        }
        var slide = new DoubleAnimation { To = x, Duration = new Duration(Theme.Medium), EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut } };
        Storyboard.SetTarget(slide, _tabPlateMove);
        Storyboard.SetTargetProperty(slide, "X");
        new Storyboard { Children = { slide } }.Begin();
    }

    private void ShowSheet(int index)
    {
        if (Grid.IsEditing) Grid.CommitEditing();
        Doc.SetSheet(index);
        Grid.Load(Doc, index);
        MoveTabPlate(animated: true);
        UpdateMatches();
        UpdateFormulaBar();
        UpdateStatus();
    }

    // MARK: Edit commands

    private TextBox? FocusedText => FocusManager.GetFocusedElement(Content.XamlRoot) as TextBox;

    private void Undo()
    {
        if (FocusedText is { } t) { t.Undo(); return; }
        if (Grid.IsEditing) Grid.CancelEditing();
        var before = Doc.Info.Sheet;
        Doc.Undo();
        AfterUndo(before);
    }

    private void Redo()
    {
        if (FocusedText is { } t) { t.Redo(); return; }
        if (Grid.IsEditing) Grid.CancelEditing();
        var before = Doc.Info.Sheet;
        Doc.Redo();
        AfterUndo(before);
    }

    private void AfterUndo(int sheetBefore)
    {
        Grid.Lit.Clear();
        if (Doc.Info.Sheet != sheetBefore) Grid.Load(Doc, Doc.Info.Sheet); else Grid.Reload();
        DocumentChanged();
    }

    private async Task ClipboardAsync(string action)
    {
        if (FocusedText is { } t)
        {
            switch (action)
            {
                case "cut": t.CutSelectionToClipboard(); break;
                case "copy": t.CopySelectionToClipboard(); break;
                default: t.PasteFromClipboard(); break;
            }
            return;
        }
        try
        {
            if (action == "paste") await Grid.PasteAsync(); else await Grid.CopyAsync(cut: action == "cut");
        }
        catch (Exception error) when (error is EngineException or System.Runtime.InteropServices.COMException)
        {
            await Dialogs.TellAsync(Content.XamlRoot, "The clipboard couldn't be used", error.Message);
        }
    }

    private void SelectAll()
    {
        if (FocusedText is { } t) { t.SelectAll(); return; }
        Grid.SelectAll();
    }

    private void InsertRows(bool below)
    {
        if (Grid.IsEditing) Grid.CommitEditing();
        var s = Grid.UsedSelection;
        var at = below ? s.End.Row + 1 : s.Start.Row;
        if (!Grid.Apply(Doc.InsertRows(Grid.Sheet, at, s.RowCount))) return;
        Grid.SelectRows(at, at + s.RowCount - 1);
    }

    private void InsertColumns(bool after)
    {
        if (Grid.IsEditing) Grid.CommitEditing();
        var s = Grid.UsedSelection;
        var at = after ? s.End.Col + 1 : s.Start.Col;
        if (!Grid.Apply(Doc.InsertColumns(Grid.Sheet, at, s.ColCount))) return;
        Grid.SelectColumns(at, at + s.ColCount - 1);
    }

    private void DeleteRows()
    {
        if (Grid.IsEditing) Grid.CancelEditing();
        var s = Grid.UsedSelection;
        if (Grid.Apply(Doc.DeleteRows(Grid.Sheet, s.Start.Row, s.RowCount))) Grid.Select(new CellAddress(s.Start.Row, Grid.Active.Col));
    }

    private void DeleteColumns()
    {
        if (Grid.IsEditing) Grid.CancelEditing();
        var s = Grid.UsedSelection;
        if (Grid.Apply(Doc.DeleteColumns(Grid.Sheet, s.Start.Col, s.ColCount))) Grid.Select(new CellAddress(Grid.Active.Row, s.Start.Col));
    }

    /// <summary>Sorts whole rows by the selected column. A title row stays on top.</summary>
    private void Sort(bool ascending)
    {
        if (Grid.IsEditing) Grid.CommitEditing();
        var column = Grid.Active.Col;
        var (result, rows) = Doc.Sort(Grid.Sheet, Grid.UsedSelection, Grid.Mode == SelectionMode.Cells, column, ascending);
        if (rows is not { } r) { _status.Text = "Nothing to sort"; return; }
        if (Grid.Apply(result)) Grid.Pulse(Enumerable.Range(r.From, Math.Min(200, r.To - r.From)).Select(row => new CellAddress(row, column)));
    }

    private void SetZoom(double zoom)
    {
        Grid.Zoom = zoom;
        Settings.Current.Zoom = Grid.Zoom;
        Settings.Current.Save();
    }

    // MARK: Find

    private void FocusFind()
    {
        _find.Focus(FocusState.Keyboard);
        _find.SelectAll();
    }

    private void UpdateMatches()
    {
        Grid.Matches.Clear();
        if (_query.Length > 0) foreach (var m in Doc.Matches(Grid.Sheet, _query)) Grid.Matches.Add(m);
        Grid.Reload();
    }

    private void FindNext(bool backwards)
    {
        if (_query.Length == 0) { FocusFind(); return; }
        if (Doc.Find(Grid.Sheet, _query, Grid.Active, backwards) is { } hit)
        {
            Grid.Select(hit);
            Grid.Focus(FocusState.Programmatic);
            Grid.Pulse(new[] { hit });
        }
        else
        {
            _status.Text = $"No cells contain “{_query}”";
        }
    }

    private async Task ReplaceAsync()
    {
        var find = new TextBox { PlaceholderText = "Find", Text = _query };
        var replace = new TextBox { PlaceholderText = "Replace with", Margin = new Thickness(0, 8, 0, 0) };
        var sheetName = Doc.Info.Sheets[Grid.Sheet].Name;
        var content = new StackPanel
        {
            Width = 320,
            Children =
            {
                new TextBlock { Text = $"Replaces text in every cell of “{sheetName}” except formulas. You can undo it.", TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 12) },
                find,
                replace,
            },
        };
        if (await Dialogs.ShowAsync(Content.XamlRoot, "Find and Replace", content, "Replace All") != ContentDialogResult.Primary || find.Text.Length == 0) return;
        var (_, status) = Doc.ReplaceAll(Grid.Sheet, find.Text, replace.Text);
        Grid.Reload();
        DocumentChanged();
        _status.Text = status;
    }

    // MARK: Fonts

    public sealed record FontChange(bool? Bold = null, bool? Italic = null, bool? Underline = null, bool? Strike = null, string? Name = null, double? Size = null);

    /// <summary>Turns a style on for every selected cell, or off if the active cell already has it.</summary>
    private async Task ToggleFontAsync(string action, Func<CellFont, bool> has, Func<bool, FontChange> change)
    {
        if (!Doc.Info.Fonts) { await OfferWorkbookAsync(); if (!Doc.Info.Fonts) return; }
        var on = !has(Doc.Font(Grid.Sheet, Grid.Active));
        SetFont(action, change(on));
    }

    private void SetFont(string action, FontChange f)
    {
        if (Grid.IsEditing) Grid.CommitEditing();
        Grid.Apply(Doc.SetFont(Grid.Sheet, Grid.UsedSelection, action, f.Bold, f.Italic, f.Underline, f.Strike, f.Name, f.Size));
    }

    private async Task ChooseFontAsync()
    {
        if (!Doc.Info.Fonts) { await OfferWorkbookAsync(); if (!Doc.Info.Fonts) return; }
        var current = Doc.Font(Grid.Sheet, Grid.Active);
        var families = CanvasTextFormat.GetSystemFontFamilies().OrderBy(f => f, StringComparer.CurrentCultureIgnoreCase).ToList();
        var family = new ComboBox { ItemsSource = families, Width = 260, IsEditable = true, Header = "Typeface", SelectedItem = current.Name is { } n && families.Contains(n) ? n : null, Text = current.Name ?? "" };
        var size = new NumberBox { Header = "Size", Value = current.Size ?? 11, Minimum = 1, Maximum = 409, SmallChange = 1, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline, Margin = new Thickness(0, 12, 0, 0), Width = 140, HorizontalAlignment = HorizontalAlignment.Left };
        var content = new StackPanel { Children = { family, size } };
        if (await Dialogs.ShowAsync(Content.XamlRoot, "Font", content, "Apply") != ContentDialogResult.Primary) return;
        var name = (family.SelectedItem as string) ?? family.Text;
        SetFont("Font", new FontChange(Name: string.IsNullOrWhiteSpace(name) ? null : name.Trim(), Size: double.IsNaN(size.Value) ? null : Math.Round(size.Value * 2) / 2));
    }

    /// <summary>A CSV holds only text, so bold and fonts would be lost on save. Offer to keep the sheet as a workbook.</summary>
    private async Task OfferWorkbookAsync()
    {
        var answer = await Dialogs.ShowAsync(Content.XamlRoot, "Save as an Excel workbook to use fonts?",
            "A CSV file holds only text, so bold, italics and fonts can't be saved in it. Saving a copy as an Excel workbook keeps them. The CSV file isn't changed.",
            "Save as Workbook…");
        if (answer != ContentDialogResult.Primary) return;
        await SaveAsAsync(FileKind.Xlsx);
    }

    // MARK: Saving

    /// <summary>Saves to the same file and kind; a new sheet or a converted copy asks where. True if saved.</summary>
    public async Task<bool> SaveAsync()
    {
        if (Grid.IsEditing) Grid.CommitEditing();
        if (FilePath is null) return await SaveAsAsync();
        return await WriteAsync(FilePath, Doc.Info.Kind);
    }

    public async Task<bool> SaveAsAsync(FileKind? only = null)
    {
        if (Grid.IsEditing) Grid.CommitEditing();
        var picked = await Files.PickSaveAsync(this, Doc.Info.Name.Length > 0 ? Doc.Info.Name : "Untitled", only ?? Doc.Info.Kind);
        if (picked is not { } target) return false;
        return await WriteAsync(target.Path, target.Kind);
    }

    private async Task<bool> WriteAsync(string path, FileKind kind)
    {
        // CSV holds one sheet. Say so before the others are left out, instead of after.
        var changesKind = kind != Doc.Info.Kind || FilePath is null;
        if (kind != FileKind.Xlsx && Doc.Info.Sheets.Count > 1 && changesKind)
        {
            var sheet = Doc.Info.Sheets[Grid.Sheet].Name;
            var answer = await Dialogs.ShowAsync(Content.XamlRoot, $"Save only “{sheet}”?",
                $"A {(kind == FileKind.Tsv ? "TSV" : "CSV")} file holds one sheet, so the other {Doc.Info.Sheets.Count - 1} and any formatting won't be in it. The original workbook isn't changed.",
                "Save This Sheet");
            if (answer != ContentDialogResult.Primary) return false;
        }
        try
        {
            var bytes = Doc.Save(kind);
            Files.WriteAtomically(path, bytes);
            _lastWrite = File.GetLastWriteTimeUtc(path);
            var name = Files.DisplayName(path);
            if (kind != Doc.Info.Kind)
            {
                // After Save As in another format, show the file as it now is, so later saves match it.
                Doc.Reload(bytes, kind, name, saved: true);
                Grid.Load(Doc, Math.Min(Grid.Sheet, Doc.Info.Sheets.Count - 1), keepSelection: true);
            }
            else
            {
                Doc.Saved(kind, name);
            }
            var moved = FilePath != path;
            FilePath = path;
            if (moved) Watch();
            Settings.Current.AddRecent(path);
            _info.IsOpen = false;
            DocumentChanged();
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or EngineException)
        {
            await Dialogs.TellAsync(Content.XamlRoot, "The file couldn't be saved", error.Message);
            return false;
        }
    }

    private void KeepDraft()
    {
        if (Doc.Info.Edited) _recovery.Keep(Doc, FilePath);
    }

    // MARK: Changes made by something else

    /// <summary>An AI agent writing through the MCP server is the usual cause, and the person watching should see its edit arrive.</summary>
    private void Watch()
    {
        _watcher?.Dispose();
        _watcher = null;
        if (FilePath is null || Path.GetDirectoryName(FilePath) is not { } folder) return;
        _lastWrite = File.Exists(FilePath) ? File.GetLastWriteTimeUtc(FilePath) : DateTime.MinValue;
        try
        {
            _watcher = new FileSystemWatcher(folder, Path.GetFileName(FilePath)) { NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.Size };
            _watcher.Changed += (_, _) => DispatcherQueue.TryEnqueue(() => ReloadIfChangedOnDisk());
            _watcher.Renamed += (_, _) => DispatcherQueue.TryEnqueue(() => ReloadIfChangedOnDisk());
            _watcher.EnableRaisingEvents = true;
        }
        catch (Exception error) when (error is IOException or ArgumentException or UnauthorizedAccessException)
        {
            // A folder that can't be watched (some network drives): changes show when the window is next activated.
        }
    }

    /// <summary>
    /// Shows what another program saved over the file, if it did. Unsaved work here is never replaced: the file
    /// is left alone, and a line says it changed. A file caught halfway through being written is read again at
    /// the next change.
    /// </summary>
    private void ReloadIfChangedOnDisk()
    {
        if (FilePath is null || _closing || !File.Exists(FilePath)) return;
        var onDisk = File.GetLastWriteTimeUtc(FilePath);
        if (onDisk <= _lastWrite) return;
        if (Doc.Info.Edited)
        {
            ShowInfo("Changed in another program", $"{Path.GetFileName(FilePath)} was saved by another program. Your changes here are kept; saving replaces that version.", InfoBarSeverity.Warning);
            _lastWrite = onDisk;
            return;
        }
        byte[] bytes;
        try
        {
            using var stream = new FileStream(FilePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var memory = new MemoryStream();
            stream.CopyTo(memory);
            bytes = memory.ToArray();
        }
        catch (IOException)
        {
            return;
        }
        try
        {
            var changed = Doc.Reload(bytes, FileKinds.FromExtension(Path.GetExtension(FilePath)), Files.DisplayName(FilePath), saved: false);
            _lastWrite = onDisk;
            if (Grid.IsEditing) Grid.CancelEditing();
            Grid.Load(Doc, Math.Min(Grid.Sheet, Doc.Info.Sheets.Count - 1), keepSelection: true);
            Grid.Pulse(changed);
            DocumentChanged();
        }
        catch (EngineException)
        {
            // Not readable yet; the next change event reads it again.
        }
    }

    // MARK: Closing

    private void OnClosing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (_closing) return;
        args.Cancel = true;
        _ = RequestCloseAsync();
    }

    /// <summary>Closes the window, asking first if there are unsaved changes. False if the person kept it open.</summary>
    public async Task<bool> RequestCloseAsync()
    {
        if (_closing) return true;
        if (Grid.IsEditing) Grid.CommitEditing();
        if (Doc.Info.Edited)
        {
            Activate();
            var name = Doc.Info.Name.Length > 0 ? Doc.Info.Name : "Untitled";
            var answer = await Dialogs.ShowAsync(Content.XamlRoot, "Lean Sheets", $"Do you want to save changes to {name}?", "Save", "Don't Save");
            if (answer == ContentDialogResult.Primary)
            {
                if (!await SaveAsync()) return false;
            }
            else if (answer != ContentDialogResult.Secondary)
            {
                return false;
            }
        }
        _closing = true;
        Close();
        return true;
    }

    /// <summary>Called by the system once the window is really going: everything it held is let go.</summary>
    public void Release()
    {
        _closing = true;
        _draftTimer.Stop();
        _watcher?.Dispose();
        _recovery.Forget();
        Assistant?.Dispose();
        Doc.Dispose();
        Settings.Current.Save();
    }

    // MARK: Assistant

    public void ToggleAssistant()
    {
        Assistant ??= new AssistantPane(this);
        if (!_body.Children.Contains(Assistant))
        {
            Microsoft.UI.Xaml.Controls.Grid.SetColumn(Assistant, 1);
            _body.Children.Add(Assistant);
        }
        var open = _assistantColumn.Width.Value == 0;
        _assistantColumn.Width = new GridLength(open ? 340 : 0);
        Settings.Current.AssistantOpen = open;
        Settings.Current.Save();
        if (open) Assistant.FocusQuestion();
        else Grid.Focus(FocusState.Programmatic);
    }

    /// <summary>The assistant changed the document: show it, and keep the cells it changed lit.</summary>
    public void AssistantChanged(ToolRun run)
    {
        if (run.ChangedSheet is { } sheet && sheet != Grid.Sheet)
        {
            Doc.SetSheet(sheet);
            Grid.Load(Doc, sheet, keepSelection: true);
        }
        else
        {
            Grid.Reload();
        }
        Grid.Lit.Clear();
        if (run.Changed is { } cells)
        {
            foreach (var c in cells) Grid.Lit.Add(c);
            Grid.Pulse(cells);
        }
        DocumentChanged();
    }
}
