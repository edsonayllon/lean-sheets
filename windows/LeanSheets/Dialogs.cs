using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace LeanSheets;

/// <summary>Questions and messages, as Windows asks them: a dialog over the window, one at a time.</summary>
public static class Dialogs
{
    private static readonly HashSet<XamlRoot> Showing = [];

    /// <summary>Shows a dialog; null if one is already open over this window (every key on a refused cell asks again).</summary>
    public static async Task<ContentDialogResult?> ShowAsync(XamlRoot root, string title, object content, string primary,
        string? secondary = null, string? close = "Cancel", ContentDialogButton focus = ContentDialogButton.Primary)
    {
        if (!Showing.Add(root)) return null;
        try
        {
            var dialog = new ContentDialog
            {
                XamlRoot = root,
                Title = title,
                Content = content is string text ? new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, MaxWidth = 440 } : content,
                PrimaryButtonText = primary,
                DefaultButton = focus,
            };
            if (secondary is not null) dialog.SecondaryButtonText = secondary;
            if (close is not null) dialog.CloseButtonText = close;
            return await dialog.ShowAsync();
        }
        finally
        {
            Showing.Remove(root);
        }
    }

    public static Task<ContentDialogResult?> TellAsync(XamlRoot root, string title, string message) =>
        ShowAsync(root, title, message, "OK", close: null);
}
