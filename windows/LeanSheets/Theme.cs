using Microsoft.UI;
using Microsoft.UI.Xaml;
using Windows.UI;
using Windows.UI.ViewManagement;

namespace LeanSheets;

/// <summary>
/// The app's whole visual vocabulary, the same as the Mac's (Sources/LeanSheets/Theme.swift): a 4 px spacing
/// scale, the system's accent, one typeface, lines and plates made from the text colour at fixed strengths, and
/// three motion speeds. See DESIGN.md.
/// </summary>
public static class Theme
{
    // Spacing (multiples of 4)
    public const double RowHeight = 24;
    public const double HeaderHeight = 24;
    public const double RowHeaderWidth = 48;
    public const double BottomBarHeight = 32;
    public const double CellPadding = 8;
    public const double DefaultColumnWidth = 104;
    public const double MinColumnWidth = 24;

    // Type
    public const string CellFontFamily = "Segoe UI Variable Text";
    public const double CellFontSize = 13;
    public const double HeaderFontSize = 11;
    public const double BarFontSize = 12;

    // Motion: quick for following the hand, medium for things appearing, slow for afterglow.
    public static readonly TimeSpan Fast = TimeSpan.FromSeconds(0.12);
    public static readonly TimeSpan Medium = TimeSpan.FromSeconds(0.24);
    public static readonly TimeSpan Slow = TimeSpan.FromSeconds(0.7);

    private static readonly UISettings Settings = new();

    /// <summary>The colours for one appearance. All of them follow the system's light or dark mode.</summary>
    public sealed record Palette(
        Color Canvas, Color Text, Color SecondaryText, Color GridLine, Color HeaderLine, Color Hover,
        Color ControlHover, Color ControlPressed, Color Error, Color Find, Color Accent,
        Color SelectionFill, Color SelectionStrong, Color SelectionBorder, Color HeaderFill);

    public static Palette For(ElementTheme theme)
    {
        var dark = theme == ElementTheme.Dark;
        var ink = dark ? Colors.White : Colors.Black;
        var accent = Settings.GetColorValue(dark ? UIColorType.AccentLight2 : UIColorType.Accent);
        return new Palette(
            Canvas: dark ? Color.FromArgb(255, 0x1C, 0x1C, 0x1C) : Colors.White,
            Text: dark ? Colors.White : Color.FromArgb(0xE4, 0, 0, 0),
            SecondaryText: WithAlpha(ink, dark ? 0.77 : 0.62),
            // Two rules, clearly apart: a faint one between cells, and one about twice as strong where the headers
            // and the pinned title row end.
            GridLine: WithAlpha(ink, 0.10),
            HeaderLine: WithAlpha(ink, 0.22),
            Hover: WithAlpha(ink, dark ? 0.04 : 0.035),
            ControlHover: WithAlpha(ink, 0.10),
            ControlPressed: WithAlpha(ink, 0.18),
            Error: dark ? Color.FromArgb(255, 0xFF, 0x99, 0xA4) : Color.FromArgb(255, 0xC4, 0x2B, 0x1C),
            Find: dark ? Color.FromArgb(0x73, 0xC9, 0xA4, 0x00) : Color.FromArgb(0x73, 0xFF, 0xD4, 0x00),
            Accent: accent,
            // The accent at three strengths: a soft wash for what's selected, a strong one for a whole row or
            // column, the chosen sheet tab and a cell that just changed, and a line around the selected range.
            SelectionFill: WithAlpha(accent, 0.12),
            SelectionStrong: WithAlpha(accent, 0.28),
            SelectionBorder: WithAlpha(accent, 0.55),
            HeaderFill: WithAlpha(ink, dark ? 0.03 : 0.025));
    }

    public static Color WithAlpha(Color c, double alpha) => Color.FromArgb((byte)Math.Round(255 * Math.Clamp(alpha, 0, 1)), c.R, c.G, c.B);

    /// <summary>Linear blend, for afterglows.</summary>
    public static Color Mix(Color a, Color b, double t) => Color.FromArgb(
        (byte)(a.A + (b.A - a.A) * t), (byte)(a.R + (b.R - a.R) * t), (byte)(a.G + (b.G - a.G) * t), (byte)(a.B + (b.B - a.B) * t));

    /// <summary>Ease-out over 0 to 1, the curve every motion uses.</summary>
    public static double Ease(double t) => 1 - Math.Pow(1 - Math.Clamp(t, 0, 1), 3);
}
