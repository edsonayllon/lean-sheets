using LeanSheets.Engine;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace LeanSheets;

/// <summary>
/// The assistant beside the sheet: ask about the spreadsheet or say what to change. It works on the open
/// document with the same tools the MCP server offers, so only the cells it writes change, and nothing is saved.
/// The counterpart of the Mac's AssistantPanel and AssistantController, keeping the same three promises:
/// nothing leaves the PC until the person agrees once; everything one answer changes is one step on the undo
/// list; a question that fails costs nothing and, where it can be, is kept to try again.
/// </summary>
public sealed partial class AssistantPane : UserControl, IDisposable
{
    private readonly DocumentWindow _host;
    private readonly StackPanel _log = new() { Spacing = 8, Padding = new Thickness(12) };
    private readonly ScrollViewer _scroll;
    private readonly TextBox _question = new() { PlaceholderText = "Ask about this sheet", AcceptsReturn = false, TextWrapping = TextWrapping.Wrap, MaxHeight = 120 };
    private readonly Button _send = new() { Width = 32, Height = 32, Padding = new Thickness(0), CornerRadius = new CornerRadius(16) };
    private readonly HyperlinkButton _left = new() { Padding = new Thickness(0), FontSize = Theme.BarFontSize };
    private readonly IQuestionStore _store;
    private AssistantConversation? _conversation;
    private CancellationTokenSource? _working;
    private string _questionId = Guid.NewGuid().ToString();
    private bool _wrote;
    private int? _leftBefore;

    public AssistantPane(DocumentWindow host)
    {
        _host = host;
        _store = QuestionStores.Current;
        _scroll = new ScrollViewer { Content = _log, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        var root = new Grid { BorderThickness = new Thickness(1, 0, 0, 0), BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"] };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var header = new Grid { Padding = new Thickness(12, 8, 8, 8) };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(new StackPanel
        {
            Children =
            {
                new TextBlock { Text = "Assistant", FontWeight = FontWeights.SemiBold },
                _left,
            },
        });
        var close = new Button { Content = new FontIcon { Glyph = "", FontSize = 12 }, Width = 28, Height = 28, Padding = new Thickness(0), Background = new SolidColorBrush(Colors.Transparent), BorderThickness = new Thickness(0) };
        ToolTipService.SetToolTip(close, "Hide the assistant");
        close.Click += (_, _) => _host.ToggleAssistant();
        Grid.SetColumn(close, 1);
        header.Children.Add(close);
        root.Children.Add(header);

        Grid.SetRow(_scroll, 1);
        root.Children.Add(_scroll);

        var ask = new Grid { Padding = new Thickness(12), ColumnSpacing = 8 };
        ask.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        ask.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ask.Children.Add(_question);
        Grid.SetColumn(_send, 1);
        ask.Children.Add(_send);
        Grid.SetRow(ask, 2);
        root.Children.Add(ask);
        Content = root;

        SetBusy(false);
        _send.Click += (_, _) => { if (_working is not null) _working.Cancel(); else Send(); };
        _question.KeyDown += (_, e) => { if (e.Key == VirtualKey.Enter) { e.Handled = true; Send(); } };
        _left.Click += (_, _) => _ = OfferPacksAsync("Each pack is yours until it's used; questions don't expire.");
        _left.Visibility = Visibility.Collapsed;

        if (!_store.CanAsk)
        {
            _question.IsEnabled = false;
            _question.PlaceholderText = "Not in this copy";
            AddNotice(_store.WhyNot);
        }
        else
        {
            AddHint("Ask a question about this sheet, or say what to change. Changes show in the sheet as they're made, and Undo takes them back.");
            // Before the person has agreed to anything, nothing is sent, not even to ask what's left.
            if (Settings.Current.AssistantConsent) _ = ConnectAsync();
        }
    }

    public void FocusQuestion() => _question.Focus(FocusState.Programmatic);

    public void Dispose()
    {
        _working?.Cancel();
        _conversation?.Dispose();
        _conversation = null;
    }

    private AssistantConversation Conversation => _conversation ??= new AssistantConversation(
        new HttpAssistantTransport(string.IsNullOrEmpty(Settings.Current.AssistantApi) ? HttpAssistantTransport.Production : new Uri(Settings.Current.AssistantApi)),
        _store.CredentialsAsync);

    private async Task ConnectAsync()
    {
        try
        {
            await Conversation.RefreshLeftAsync();
            await _store.DeliverUnfinishedAsync(Conversation);
        }
        catch (AssistantException)
        {
            // What's left shows once the server can be reached.
        }
        ShowLeft();
    }

    // MARK: Asking

    private void Send()
    {
        var text = _question.Text.Trim();
        if (text.Length == 0 || _working is not null || !_store.CanAsk) return;
        _ = SendAsync(text);
    }

    private async Task SendAsync(string text)
    {
        if (!Settings.Current.AssistantConsent)
        {
            if (!await AskConsentAsync()) return;
            _ = ConnectAsync();
        }
        _question.Text = "";
        await StartAsync(text);
    }

    /// <summary>Asks <paramref name="text"/>, or with null carries on the question that stopped partway.</summary>
    private async Task StartAsync(string? text)
    {
        if (_working is not null) return;
        if (_host.Grid.IsEditing) _host.Grid.CommitEditing();
        if (text is not null)
        {
            AddBubble(text, question: true);
            _questionId = Guid.NewGuid().ToString();
            _wrote = false;
            _leftBefore = Conversation.Left?.Total;
            _host.Grid.Lit.Clear();
        }
        _working = new CancellationTokenSource();
        SetBusy(true);
        try
        {
            var answer = text is not null
                ? await Conversation.AskAsync(Framed(text), Run, _working.Token)
                : await Conversation.ResumeAsync(Run, _working.Token);
            AddBubble(answer.Length == 0 ? "Done." : answer, question: false);
        }
        catch (AssistantException failure)
        {
            Show(failure);
        }
        catch (OperationCanceledException)
        {
            AddNotice("Stopped." + (_wrote ? " What it had already changed is still in the sheet, and Undo takes it back." : ""));
        }
        finally
        {
            _working = null;
            SetBusy(false);
            ShowLeft();
        }
    }

    /// <summary>The question with what the person is looking at, so "fix this" and "this column" mean something.</summary>
    private string Framed(string text)
    {
        var info = _host.Doc.Info;
        var sheet = info.Sheets.Count > _host.Grid.Sheet ? info.Sheets[_host.Grid.Sheet].Name : "";
        var file = _host.FilePath is { } path ? Path.GetFileName(path) : info.Name;
        return $"[In Lean Sheets: the file is {file}, the sheet in view is \"{sheet}\", and {_host.Grid.Selection} is selected.]\n\n{text}";
    }

    /// <summary>Runs one tool call on the open document, so it can be undone with the rest of the answer.</summary>
    private (string Text, bool IsError) Run(ToolCall call)
    {
        AddChip(call.Chip.Length > 0 ? call.Chip : call.Name);
        try
        {
            var ran = _host.Doc.RunTool(_questionId, call.Name, call.Input);
            if (ran.ChangedSheet is not null)
            {
                _wrote = true;
                _host.AssistantChanged(ran);
            }
            return (ran.Text, ran.IsError);
        }
        catch (EngineException error)
        {
            return (error.Message, true);
        }
    }

    // MARK: When it goes wrong

    private void Show(AssistantException failure)
    {
        if (failure.Code == "no_questions")
        {
            _ = OfferPacksAsync(Conversation.FailureMessage(failure, _wrote, false));
            return;
        }
        var notCounted = _leftBefore is { } before && Conversation.Left?.Total == before;
        var message = Conversation.FailureMessage(failure, _wrote, notCounted);
        var retry = Conversation.CanResume && failure.Code is "offline" or "busy" or "failed";
        AddNotice(message, retry ? new List<(string, Action)> { ("Try Again", () => _ = StartAsync(null)) } : null);
    }

    // MARK: Questions left, and more of them

    private void ShowLeft()
    {
        if (Conversation.Left is not { } left) { _left.Visibility = Visibility.Collapsed; return; }
        _left.Content = left.Total == 0 ? "No questions left"
            : left.Paid == 0 ? $"{left.Free} free question{(left.Free == 1 ? "" : "s")} left"
            : $"{left.Total} question{(left.Total == 1 ? "" : "s")} left";
        _left.IsEnabled = Conversation.Packs.Count > 0 && !QuestionStores.ForScreenshots;
        _left.Visibility = Visibility.Visible;
    }

    /// <summary>Shows the packs the Microsoft Store sells, under <paramref name="why"/>. The only place anything is sold.</summary>
    private async Task OfferPacksAsync(string why)
    {
        if (Conversation.Packs.Count == 0 && _working is null)
        {
            try { await Conversation.RefreshLeftAsync(); } catch (AssistantException) { }
            ShowLeft();
        }
        var offers = QuestionStores.ForScreenshots ? [] : await _store.OffersAsync(Conversation.Packs);
        if (offers.Count == 0)
        {
            AddNotice(why + (QuestionStores.ForScreenshots ? "" : " More can't be bought right now."));
            return;
        }
        AddNotice(why, offers.Select(o => ($"{o.Pack.Questions} questions  {o.Price}", (Action)(() => _ = BuyAsync(o.Pack)))).ToList());
    }

    private async Task BuyAsync(QuestionPack pack)
    {
        try
        {
            switch (await _store.BuyAsync(pack, Conversation, _host))
            {
                case PurchaseOutcome.Added:
                    ShowLeft();
                    // A question that was waiting for them is carried on.
                    if (Conversation.CanResume && (Conversation.Left?.Total ?? 0) > 0) await StartAsync(null);
                    break;
                case PurchaseOutcome.Pending:
                    AddNotice("The purchase is waiting for approval. The questions are added when it's approved.");
                    break;
            }
        }
        catch (Exception error) when (error is AssistantException or System.Runtime.InteropServices.COMException)
        {
            AddNotice("The purchase couldn't be completed. If it was paid for, the questions are added the next time you open the assistant.");
        }
    }

    // MARK: Consent

    /// <summary>Asked once, before the first question is sent: what leaves the PC, where it goes and what's kept.</summary>
    private async Task<bool> AskConsentAsync()
    {
        var answer = await Dialogs.ShowAsync(XamlRoot, "Send cells to the assistant?",
            "To answer, the assistant reads the cells your question is about. Your question and those cells are sent to Lean Sheets' server and on to Claude, the AI from Anthropic that writes the answer. Lean Sheets keeps a count of your questions and nothing else.\n\nNothing is sent until you ask, and anything the assistant changes can be undone.",
            "Allow", close: "Not Now");
        if (answer != ContentDialogResult.Primary) return false;
        Settings.Current.AssistantConsent = true;
        Settings.Current.Save();
        return true;
    }

    // MARK: The conversation, shown

    private void SetBusy(bool busy)
    {
        _send.Content = new FontIcon { Glyph = busy ? "" : "", FontSize = 14 };
        ToolTipService.SetToolTip(_send, busy ? "Stop" : "Ask");
        _question.IsEnabled = !busy && _store.CanAsk;
    }

    private void AddBubble(string text, bool question)
    {
        var bubble = new Border
        {
            Padding = new Thickness(10, 6, 10, 6),
            CornerRadius = new CornerRadius(10),
            HorizontalAlignment = question ? HorizontalAlignment.Right : HorizontalAlignment.Stretch,
            Background = question ? new SolidColorBrush(Theme.For(ActualTheme).SelectionStrong) : new SolidColorBrush(Colors.Transparent),
            Child = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true },
        };
        Add(bubble);
    }

    private void AddChip(string text) => Add(new Border
    {
        Padding = new Thickness(8, 2, 8, 2),
        CornerRadius = new CornerRadius(6),
        HorizontalAlignment = HorizontalAlignment.Left,
        Background = new SolidColorBrush(Theme.For(ActualTheme).ControlHover),
        Child = new TextBlock { Text = text, FontFamily = new FontFamily("Cascadia Mono, Consolas"), FontSize = 11 },
    });

    private void AddHint(string text) => Add(new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, Opacity = 0.7 });

    private void AddNotice(string text, IReadOnlyList<(string Title, Action Run)>? actions = null)
    {
        var panel = new StackPanel { Spacing = 6 };
        panel.Children.Add(new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, Opacity = 0.85 });
        foreach (var (title, run) in actions ?? [])
        {
            var button = new Button { Content = title, HorizontalAlignment = HorizontalAlignment.Left };
            button.Click += (_, _) => run();
            panel.Children.Add(button);
        }
        Add(panel);
    }

    private void Add(UIElement element)
    {
        _log.Children.Add(element);
        _scroll.UpdateLayout();
        _scroll.ChangeView(null, _scroll.ScrollableHeight, null);
    }
}
