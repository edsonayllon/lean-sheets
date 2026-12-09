using LeanSheets.Engine;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.Graphics.Canvas.UI.Xaml;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;

namespace LeanSheets;

/// <summary>x positions of columns, with the sheet's widths (in points) and zoom.</summary>
public sealed class ColumnLayout
{
    private Dictionary<int, double> _widths = [];
    private readonly List<double> _offsets = [0];
    private double _zoom = 1;

    public IReadOnlyDictionary<int, double> Widths
    {
        get => _widths;
        set { _widths = new Dictionary<int, double>(value); Reset(); }
    }

    public double Zoom
    {
        get => _zoom;
        set { _zoom = value; Reset(); }
    }

    private void Reset() { _offsets.Clear(); _offsets.Add(0); }

    public double Width(int c) => (_widths.TryGetValue(c, out var w) ? w : Theme.DefaultColumnWidth) * _zoom;

    public double X(int c)
    {
        while (_offsets.Count <= c) _offsets.Add(_offsets[^1] + Width(_offsets.Count - 1));
        return _offsets[c];
    }

    public int Column(double x)
    {
        if (x <= 0) return 0;
        while (_offsets[^1] <= x && _offsets.Count < CellAddress.MaxCols + 1) X(_offsets.Count);
        int lo = 0, hi = _offsets.Count - 1;
        while (lo < hi)
        {
            var mid = (lo + hi + 1) / 2;
            if (_offsets[mid] <= x) lo = mid; else hi = mid - 1;
        }
        return Math.Min(lo, CellAddress.MaxCols - 1);
    }
}

public enum SelectionMode { Cells, Columns, Rows, All }

/// <summary>
/// The sheet: cells drawn with Win2D, the column letters and row numbers, the selection, editing in place, and
/// the keyboard and mouse as in any spreadsheet. The Windows counterpart of the Mac's GridView. Every change goes
/// to the document, which keeps undo; the grid only asks and draws.
/// </summary>
public sealed partial class SheetGrid : UserControl
{
    private readonly CanvasControl _canvas = new();
    private readonly ScrollBar _vertical = new() { Orientation = Orientation.Vertical, IndicatorMode = ScrollingIndicatorMode.MouseIndicator };
    private readonly ScrollBar _horizontal = new() { Orientation = Orientation.Horizontal, IndicatorMode = ScrollingIndicatorMode.MouseIndicator };
    private readonly Canvas _overlay = new();
    private readonly Microsoft.UI.Dispatching.DispatcherQueueTimer _frames;

    private SheetDocument? _doc;
    public SheetDocument? Document => _doc;
    public int Sheet { get; private set; }
    public ColumnLayout Columns { get; } = new();

    private CellAddress _active, _extent;
    public SelectionMode Mode { get; private set; } = SelectionMode.Cells;
    public int VirtualRows { get; private set; } = 200;
    public int VirtualCols { get; private set; } = 26;
    public bool HeaderRow { get; set; }
    private bool _fonts;

    private double _scrollX, _scrollY;
    private double _zoom = 1;
    private CellAddress? _hovered;
    private bool _dragging;
    private (int Column, double StartX, double StartWidth)? _resizing;
    private Dictionary<int, double> _autoWidths = [];

    // Motion: the selection glides between nearby cells, and a cell that changed glows and fades.
    private Rect _shownCursor;
    private (Rect From, Rect To, DateTime Start)? _glide;
    private readonly List<(CellAddress Cell, DateTime Start)> _glows = [];

    private TextBox? _editor;
    private bool _editByTyping;

    /// <summary>The selection moved, or what it shows changed.</summary>
    public event Action? SelectionChanged;
    /// <summary>The text in the cell editor, while it's open; null when it closes.</summary>
    public event Action<string?>? EditingTextChanged;
    /// <summary>An edit was refused because it would change part of an array formula.</summary>
    public event Action<Refusal>? Refused;
    /// <summary>The document changed through the grid.</summary>
    public event Action<EditResult>? Edited;

    /// <summary>Cells were fetched from the engine and drawn on a canvas with room for them (the self-test asks).</summary>
    public bool HasPainted { get; private set; }

    public HashSet<CellAddress> Matches { get; } = [];
    /// <summary>The cells the assistant's last answer changed. They stay lit until the next change.</summary>
    public HashSet<CellAddress> Lit { get; } = [];

    public SheetGrid()
    {
        IsTabStop = true;
        UseSystemFocusVisuals = false;
        TabFocusNavigation = KeyboardNavigationMode.Once;
        _frames = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread().CreateTimer();
        _frames.Interval = TimeSpan.FromMilliseconds(16);
        _frames.Tick += (_, _) => Animate();

        var layout = new Grid();
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.Children.Add(_canvas);
        layout.Children.Add(_overlay);
        Grid.SetColumn(_vertical, 1);
        Grid.SetRow(_horizontal, 1);
        layout.Children.Add(_vertical);
        layout.Children.Add(_horizontal);
        Content = layout;

        _canvas.Draw += (_, e) => Paint(e.DrawingSession);
        _canvas.SizeChanged += (_, _) => UpdateScrollBars();
        _vertical.ValueChanged += (_, e) => { _scrollY = e.NewValue; Redraw(); };
        _horizontal.ValueChanged += (_, e) => { _scrollX = e.NewValue; Redraw(); };
        _canvas.PointerPressed += OnPointerPressed;
        _canvas.PointerMoved += OnPointerMoved;
        _canvas.PointerReleased += OnPointerReleased;
        _canvas.PointerExited += (_, _) => SetHovered(null);
        _canvas.PointerWheelChanged += OnWheel;
        _canvas.DoubleTapped += OnDoubleTapped;
        KeyDown += OnKeyDown;
        CharacterReceived += OnCharacter;
        ActualThemeChanged += (_, _) => Redraw();
        Unloaded += (_, _) => { _frames.Stop(); _canvas.RemoveFromVisualTree(); };
    }

    // MARK: Geometry

    public double RowHeight => Math.Round(Theme.RowHeight * _zoom);
    private double HeaderHeight => Theme.HeaderHeight;
    private double RowHeaderWidth => Math.Max(Theme.RowHeaderWidth, 12 + 7.5 * (VirtualRows + 1).ToString().Length);

    public double Zoom
    {
        get => _zoom;
        set
        {
            var z = Math.Clamp(value, 0.5, 3);
            if (Math.Abs(z - _zoom) < 0.001) return;
            _zoom = z;
            Columns.Zoom = z;
            UpdateVirtualSize(shrink: true);
            ScrollToCell(_active);
            Redraw();
        }
    }

    public CellAddress Active => _active;

    public CellRange Selection => Mode switch
    {
        SelectionMode.Columns => new CellRange(new CellAddress(0, _active.Col), new CellAddress(CellAddress.MaxRows - 1, _extent.Col)),
        SelectionMode.Rows => new CellRange(new CellAddress(_active.Row, 0), new CellAddress(_extent.Row, CellAddress.MaxCols - 1)),
        SelectionMode.All => new CellRange(new CellAddress(0, 0), new CellAddress(CellAddress.MaxRows - 1, CellAddress.MaxCols - 1)),
        _ => new CellRange(_active, _extent),
    };

    /// <summary>The selection as the window sees it (rows and columns as far as the sheet's data).</summary>
    public CellRange UsedSelection
    {
        get
        {
            if (Mode == SelectionMode.Cells || _doc is null) return Selection;
            var info = _doc.Info.Sheets[Sheet];
            var s = Selection;
            var end = new CellAddress(Math.Min(s.End.Row, Math.Max(s.Start.Row, info.Rows - 1)), Math.Min(s.End.Col, Math.Max(s.Start.Col, info.Cols - 1)));
            return new CellRange(s.Start, end);
        }
    }

    /// <summary>A cell's rectangle in the canvas, headers included.</summary>
    public Rect CellRect(CellAddress a) => new(
        RowHeaderWidth + Columns.X(a.Col) - _scrollX, HeaderHeight + a.Row * RowHeight - _scrollY, Columns.Width(a.Col), RowHeight);

    private Rect RangeRect(CellRange r)
    {
        var a = CellRect(r.Start);
        var endCol = Math.Min(r.End.Col, VirtualCols - 1);
        var endRow = Math.Min(r.End.Row, VirtualRows - 1);
        var right = RowHeaderWidth + Columns.X(endCol + 1) - _scrollX;
        var bottom = HeaderHeight + (endRow + 1) * RowHeight - _scrollY;
        return new Rect(a.X, a.Y, Math.Max(0, right - a.X), Math.Max(0, bottom - a.Y));
    }

    private CellAddress CellAt(Point p) => new(
        Math.Clamp((int)((p.Y - HeaderHeight + _scrollY) / RowHeight), 0, CellAddress.MaxRows - 1),
        Columns.Column(p.X - RowHeaderWidth + _scrollX));

    private double ViewWidth => Math.Max(0, _canvas.ActualWidth - RowHeaderWidth);
    private double ViewHeight => Math.Max(0, _canvas.ActualHeight - HeaderHeight);
    public int PageRows => Math.Max(1, (int)(ViewHeight / RowHeight) - 1);

    // MARK: Loading

    /// <summary>Shows a sheet of a document. Columns the file gives no width are fitted to what they hold.</summary>
    public void Load(SheetDocument doc, int sheet, bool keepSelection = false)
    {
        CancelEditing();
        _doc = doc;
        Sheet = Math.Clamp(sheet, 0, doc.Info.Sheets.Count - 1);
        _fonts = doc.Info.Fonts;
        HeaderRow = doc.Info.HeaderRow;
        Matches.Clear();
        Lit.Clear();
        if (!keepSelection)
        {
            _active = _extent = new CellAddress(0, 0);
            Mode = SelectionMode.Cells;
            _scrollX = _scrollY = 0;
        }
        FitColumnsToContent();
        Reload(shrink: true);
    }

    /// <summary>Reads the column widths and the sheet's size again, after a change.</summary>
    public void Reload(bool shrink = false)
    {
        if (_doc is null) return;
        HeaderRow = _doc.Info.HeaderRow;
        var widths = new Dictionary<int, double>(_autoWidths);
        foreach (var (c, w) in _doc.ColumnWidths(Sheet)) widths[c] = w;
        Columns.Widths = widths;
        UpdateVirtualSize(shrink);
        Redraw();
    }

    private void FitColumnsToContent()
    {
        _autoWidths = [];
        if (_doc is null) return;
        var info = _doc.Info.Sheets[Sheet];
        if (info.Rows == 0 || info.Cols == 0) return;
        var explicitWidths = _doc.ColumnWidths(Sheet);
        var cols = Math.Min(info.Cols, 256);
        var rows = Math.Min(info.Rows, Math.Min(400, 100_000 / cols));
        var block = _doc.Cells(Sheet, new CellRange(new CellAddress(0, 0), new CellAddress(rows - 1, cols - 1)));
        var device = CanvasDevice.GetSharedDevice();
        using var normal = TextFormat(null, header: false, zoom: 1);
        using var bold = TextFormat(null, header: true, zoom: 1);
        var widest = new Dictionary<int, double>();
        foreach (var cell in block.Cells)
        {
            if (explicitWidths.ContainsKey(cell.Col)) continue;
            var line = cell.Text.Split('\n', '\r')[0];
            using var layout = new CanvasTextLayout(device, line, HeaderRow && cell.Row == 0 ? bold : normal, 10_000, 100);
            widest[cell.Col] = Math.Max(widest.GetValueOrDefault(cell.Col), layout.LayoutBounds.Width);
        }
        foreach (var (c, w) in widest) _autoWidths[c] = Math.Min(320, Math.Max(64, Math.Ceiling(w + Theme.CellPadding * 2 + 6)));
    }

    /// <summary>The grid always reaches past the data and past the window, so there's room to keep typing.</summary>
    private void UpdateVirtualSize(bool shrink)
    {
        if (_doc is null) return;
        var info = _doc.Info.Sheets[Sheet];
        var needRows = Math.Max(Math.Max(info.Rows + 60, (int)((_scrollY + ViewHeight) / RowHeight) + 40), Math.Max(100, _active.Row + 40));
        var needCols = Math.Max(Math.Max(info.Cols + 6, Columns.Column(_scrollX + ViewWidth) + 4), Math.Max(26, _active.Col + 4));
        VirtualRows = Math.Min(CellAddress.MaxRows, shrink ? needRows : Math.Max(VirtualRows, needRows));
        VirtualCols = Math.Min(CellAddress.MaxCols, shrink ? needCols : Math.Max(VirtualCols, needCols));
        UpdateScrollBars();
    }

    private void UpdateScrollBars()
    {
        var contentHeight = VirtualRows * RowHeight;
        var contentWidth = Columns.X(VirtualCols);
        _vertical.ViewportSize = ViewHeight;
        _vertical.Maximum = Math.Max(0, contentHeight - ViewHeight);
        _vertical.SmallChange = RowHeight * 3;
        _vertical.LargeChange = Math.Max(RowHeight, ViewHeight - RowHeight);
        _horizontal.ViewportSize = ViewWidth;
        _horizontal.Maximum = Math.Max(0, contentWidth - ViewWidth);
        _horizontal.SmallChange = Theme.DefaultColumnWidth * _zoom;
        _horizontal.LargeChange = Math.Max(1, ViewWidth - Theme.DefaultColumnWidth);
        _scrollY = Math.Clamp(_scrollY, 0, _vertical.Maximum);
        _scrollX = Math.Clamp(_scrollX, 0, _horizontal.Maximum);
        _vertical.Value = _scrollY;
        _horizontal.Value = _scrollX;
    }

    private void ScrollTo(double x, double y)
    {
        _scrollX = Math.Max(0, x);
        _scrollY = Math.Max(0, y);
        UpdateVirtualSize(shrink: false);
        Redraw();
    }

    public void ScrollToCell(CellAddress a)
    {
        var top = a.Row * RowHeight;
        // The pinned title row covers the top of the view once it has scrolled off.
        var reserved = HeaderRow && a.Row > 0 && _scrollY > 0 ? RowHeight : 0;
        var y = _scrollY;
        if (top < y + reserved) y = top - reserved;
        else if (top + RowHeight > y + ViewHeight) y = top + RowHeight - ViewHeight;
        var left = Columns.X(a.Col);
        var x = _scrollX;
        if (left < x) x = left;
        else if (left + Columns.Width(a.Col) > x + ViewWidth) x = left + Columns.Width(a.Col) - ViewWidth;
        if (x != _scrollX || y != _scrollY) ScrollTo(x, y);
    }

    // MARK: Selection

    public void Select(CellAddress a, bool extend = false, SelectionMode mode = SelectionMode.Cells, bool animated = true, bool scroll = true)
    {
        a = new CellAddress(Math.Clamp(a.Row, 0, CellAddress.MaxRows - 1), Math.Clamp(a.Col, 0, CellAddress.MaxCols - 1));
        var before = CellRect(_active);
        if (extend)
        {
            _extent = a;
        }
        else
        {
            _active = _extent = a;
            Mode = mode;
        }
        if (scroll) ScrollToCell(extend ? _extent : _active);
        UpdateVirtualSize(shrink: false);
        var after = CellRect(_active);
        // Glides between nearby cells; a jump is a jump.
        var near = Math.Abs(before.X - after.X) < 600 && Math.Abs(before.Y - after.Y) < 300;
        _glide = animated && near && !extend ? (before, after, DateTime.UtcNow) : null;
        StartFrames();
        Redraw();
        SelectionChanged?.Invoke();
    }

    public void SelectRange(CellRange r)
    {
        Select(r.Start, animated: false, scroll: false);
        Select(r.End, extend: true, scroll: false);
        ScrollToCell(r.Start);
    }

    public void SelectColumns(int from, int to)
    {
        _active = new CellAddress(0, from);
        _extent = new CellAddress(0, to);
        Mode = SelectionMode.Columns;
        Redraw();
        SelectionChanged?.Invoke();
    }

    public void SelectRows(int from, int to)
    {
        _active = new CellAddress(from, 0);
        _extent = new CellAddress(to, 0);
        Mode = SelectionMode.Rows;
        Redraw();
        SelectionChanged?.Invoke();
    }

    public void SelectAll()
    {
        _active = _extent = new CellAddress(0, 0);
        Mode = SelectionMode.All;
        Redraw();
        SelectionChanged?.Invoke();
    }

    /// <summary>A cell that changed glows briefly and fades.</summary>
    public void Pulse(IEnumerable<CellAddress> cells)
    {
        var now = DateTime.UtcNow;
        foreach (var c in cells.Take(2000)) _glows.Add((c, now));
        StartFrames();
        Redraw();
    }

    private void Move(int dr, int dc, bool extend = false)
    {
        var from = extend ? _extent : _active;
        Select(new CellAddress(from.Row + dr, from.Col + dc), extend);
    }

    /// <summary>Enter and Tab: move within a selected range, or out of the cell.</summary>
    private void Advance(int dr, int dc)
    {
        var s = Selection;
        if (Mode == SelectionMode.Cells && !s.IsSingle)
        {
            var next = new CellAddress(_active.Row + dr, _active.Col + dc);
            if (dc != 0 && (next.Col > s.End.Col || next.Col < s.Start.Col)) next = new CellAddress(next.Row + Math.Sign(dc), dc > 0 ? s.Start.Col : s.End.Col);
            if (dr != 0 && (next.Row > s.End.Row || next.Row < s.Start.Row)) next = new CellAddress(dr > 0 ? s.Start.Row : s.End.Row, next.Col + Math.Sign(dr));
            if (!s.Contains(next)) next = dr + dc > 0 ? s.Start : s.End;
            var before = CellRect(_active);
            _active = next;
            ScrollToCell(next);
            _glide = (before, CellRect(next), DateTime.UtcNow);
            StartFrames();
            Redraw();
            SelectionChanged?.Invoke();
            return;
        }
        Move(dr, dc);
    }

    /// <summary>Ctrl+arrow: to the edge of the data.</summary>
    private void Edge(int dr, int dc, bool extend)
    {
        if (_doc is null) return;
        var info = _doc.Info.Sheets[Sheet];
        var from = extend ? _extent : _active;
        var to = dr < 0 ? new CellAddress(0, from.Col)
            : dr > 0 ? new CellAddress(Math.Max(0, info.Rows - 1), from.Col)
            : dc < 0 ? new CellAddress(from.Row, 0)
            : new CellAddress(from.Row, Math.Max(0, info.Cols - 1));
        Select(to, extend);
    }

    private void SetHovered(CellAddress? a)
    {
        if (_hovered == a) return;
        _hovered = a;
        Redraw();
    }

    // MARK: Drawing

    private void Redraw() => _canvas.Invalidate();

    private void StartFrames()
    {
        if (!_frames.IsRunning) _frames.Start();
    }

    private void Animate()
    {
        var now = DateTime.UtcNow;
        _glows.RemoveAll(g => now - g.Start > Theme.Slow);
        if (_glide is { } g && now - g.Start > Theme.Fast) _glide = null;
        if (_glide is null && _glows.Count == 0) _frames.Stop();
        Redraw();
    }

    private CanvasTextFormat TextFormat(CellFont? f, bool header, double zoom)
    {
        var baseFont = _defaultFont;
        var baseSize = baseFont?.Size ?? 11;
        var size = Theme.CellFontSize * zoom * ((f?.Size ?? baseSize) / baseSize);
        var family = f?.Name is { } name && name != baseFont?.Name ? name : Theme.CellFontFamily;
        return new CanvasTextFormat
        {
            FontFamily = family,
            FontSize = (float)size,
            FontWeight = header || f?.Bold == true ? FontWeights.SemiBold : FontWeights.Normal,
            FontStyle = f?.Italic == true ? Windows.UI.Text.FontStyle.Italic : Windows.UI.Text.FontStyle.Normal,
            WordWrapping = CanvasWordWrapping.NoWrap,
            VerticalAlignment = CanvasVerticalAlignment.Center,
        };
    }

    private CellFont? _defaultFont;

    private static Color? FontColor(CellFont? f)
    {
        if (f?.Color is not { Length: 8 } hex || hex.Equals("FF000000", StringComparison.OrdinalIgnoreCase)) return null;
        if (!uint.TryParse(hex, System.Globalization.NumberStyles.HexNumber, null, out var v)) return null;
        return Color.FromArgb(255, (byte)(v >> 16), (byte)(v >> 8), (byte)v);
    }

    private void Paint(CanvasDrawingSession ds)
    {
        var p = Theme.For(ActualTheme);
        var width = _canvas.ActualWidth;
        var height = _canvas.ActualHeight;
        ds.Clear(p.Canvas);
        if (_doc is null || width <= 0 || height <= 0) return;

        var rh = RowHeight;
        var firstRow = Math.Max(0, (int)(_scrollY / rh));
        var lastRow = Math.Min(VirtualRows - 1, (int)((_scrollY + ViewHeight) / rh) + 1);
        var firstCol = Columns.Column(_scrollX);
        var lastCol = Math.Min(VirtualCols - 1, Columns.Column(_scrollX + ViewWidth));
        // Text runs into empty neighbours, so a few columns past the edge are asked for too.
        var asked = new CellRange(new CellAddress(firstRow, firstCol), new CellAddress(lastRow, Math.Min(CellAddress.MaxCols - 1, lastCol + 8)));
        CellBlock block;
        try
        {
            block = _doc.Cells(Sheet, asked);
        }
        catch (EngineException)
        {
            return;
        }
        _defaultFont = block.Default;
        HasPainted = true;
        var shown = new Dictionary<CellAddress, ShownCell>(block.Cells.Count);
        foreach (var c in block.Cells) shown[new CellAddress(c.Row, c.Col)] = c;

        var content = new Rect(RowHeaderWidth, HeaderHeight, Math.Max(0, width - RowHeaderWidth), Math.Max(0, height - HeaderHeight));
        using (ds.CreateLayer(1, content))
        {
            PaintCells(ds, p, shown, block, firstRow, lastRow, firstCol, lastCol, sticky: false);
            PaintSelection(ds, p);
        }

        // The title row slides in once it scrolls off the top.
        if (HeaderRow && _scrollY > 0)
        {
            var band = new Rect(RowHeaderWidth, HeaderHeight, content.Width, rh);
            using (ds.CreateLayer(1, band))
            {
                ds.FillRectangle(band, p.Canvas);
                var saved = _scrollY;
                _scrollY = 0;
                PaintCells(ds, p, StickyRow(firstCol, lastCol), block, 0, 0, firstCol, lastCol, sticky: true);
                _scrollY = saved;
            }
            ds.DrawLine((float)RowHeaderWidth, (float)(HeaderHeight + rh), (float)width, (float)(HeaderHeight + rh), p.HeaderLine);
        }

        PaintHeaders(ds, p, firstRow, lastRow, firstCol, lastCol, width, height);
    }

    private Dictionary<CellAddress, ShownCell> StickyRow(int firstCol, int lastCol)
    {
        var row = new Dictionary<CellAddress, ShownCell>();
        if (_doc is null) return row;
        foreach (var c in _doc.Cells(Sheet, new CellRange(new CellAddress(0, firstCol), new CellAddress(0, Math.Min(CellAddress.MaxCols - 1, lastCol + 8)))).Cells)
        {
            row[new CellAddress(c.Row, c.Col)] = c;
        }
        return row;
    }

    private void PaintCells(CanvasDrawingSession ds, Theme.Palette p, Dictionary<CellAddress, ShownCell> shown, CellBlock block,
        int firstRow, int lastRow, int firstCol, int lastCol, bool sticky)
    {
        var rh = RowHeight;
        var left = RowHeaderWidth - _scrollX;
        var top = HeaderHeight - _scrollY;
        var right = RowHeaderWidth + ViewWidth;
        var now = DateTime.UtcNow;

        // Hover, find and the assistant's lit cells under everything.
        if (!sticky && _hovered is { } h && Mode == SelectionMode.Cells && _editor is null)
        {
            ds.FillRectangle((float)RowHeaderWidth, (float)(top + h.Row * rh), (float)ViewWidth, (float)rh, p.Hover);
        }
        if (!sticky)
        {
            foreach (var m in Matches) if (m.Row >= firstRow && m.Row <= lastRow) ds.FillRectangle(CellRect(m), p.Find);
            foreach (var c in Lit) if (c.Row >= firstRow && c.Row <= lastRow) ds.FillRectangle(CellRect(c), p.SelectionStrong);
            foreach (var (cell, start) in _glows)
            {
                var t = (now - start).TotalSeconds / Theme.Slow.TotalSeconds;
                ds.FillRectangle(CellRect(cell), Theme.WithAlpha(p.Accent, 0.28 * (1 - Theme.Ease(t))));
            }
        }

        // Grid lines.
        for (var r = firstRow; r <= lastRow + 1; r++)
        {
            var y = (float)(Math.Round(top + r * rh) - 0.5);
            ds.DrawLine((float)RowHeaderWidth, y, (float)right, y, p.GridLine);
        }
        for (var c = firstCol; c <= lastCol + 1; c++)
        {
            var x = (float)(Math.Round(left + Columns.X(c)) - 0.5);
            ds.DrawLine(x, (float)HeaderHeight, x, (float)(HeaderHeight + ViewHeight), p.GridLine);
        }

        // Cell text. Text that doesn't fit spills into empty neighbours, as in any spreadsheet.
        var formats = new Dictionary<(int Font, bool Header), CanvasTextFormat>();
        CanvasTextFormat FormatFor(int font, bool header)
        {
            if (!formats.TryGetValue((font, header), out var f))
            {
                f = TextFormat(_fonts && font >= 0 && font < block.Fonts.Count ? block.Fonts[font] : null, header, _zoom);
                formats[(font, header)] = f;
            }
            return f;
        }
        var pad = Theme.CellPadding * _zoom;
        try
        {
            for (var r = firstRow; r <= lastRow; r++)
            {
                for (var c = firstCol; c <= lastCol; c++)
                {
                    var a = new CellAddress(r, c);
                    if (!shown.TryGetValue(a, out var cell) || cell.Text.Length == 0) continue;
                    if (!sticky && _editor is not null && a == _active) continue;
                    var text = cell.Text;
                    var nl = text.IndexOfAny(['\n', '\r']);
                    if (nl >= 0) text = text[..nl] + " …";
                    var font = _fonts && cell.Font >= 0 && cell.Font < block.Fonts.Count ? block.Fonts[cell.Font] : null;
                    var format = FormatFor(cell.Font, HeaderRow && r == 0);
                    var color = cell.Kind == CellKind.Error ? p.Error : FontColor(font) ?? p.Text;
                    var x0 = left + Columns.X(c);
                    var w = Columns.Width(c);
                    var y = top + r * rh;
                    using var layout = new CanvasTextLayout(ds, text, format, 100_000, (float)rh);
                    if (font?.Underline == true) layout.SetUnderline(0, text.Length, true);
                    if (font?.Strike == true) layout.SetStrikethrough(0, text.Length, true);
                    var textWidth = layout.LayoutBounds.Width;
                    switch (cell.Kind)
                    {
                        case CellKind.Number:
                        {
                            var clip = new Rect(x0 + pad / 2, y, Math.Max(0, w - pad), rh);
                            using (ds.CreateLayer(1, clip))
                            {
                                if (textWidth > clip.Width)
                                {
                                    using var hashes = new CanvasTextLayout(ds, new string('#', Math.Max(1, (int)(clip.Width / 8))), format, 100_000, (float)rh);
                                    ds.DrawTextLayout(hashes, (float)(x0 + w - pad / 2 - hashes.LayoutBounds.Width), (float)y, color);
                                }
                                else
                                {
                                    ds.DrawTextLayout(layout, (float)(x0 + w - pad / 2 - textWidth), (float)y, color);
                                }
                            }
                            break;
                        }
                        case CellKind.Bool:
                        case CellKind.Error:
                            using (ds.CreateLayer(1, new Rect(x0, y, w, rh)))
                            {
                                ds.DrawTextLayout(layout, (float)(x0 + (w - textWidth) / 2), (float)y, color);
                            }
                            break;
                        default:
                        {
                            var span = w;
                            if (textWidth + pad * 2 > w)
                            {
                                var k = c + 1;
                                while (span < textWidth + pad * 2 && x0 + span < right + 400 && !shown.ContainsKey(new CellAddress(r, k))
                                       && !(_editor is not null && new CellAddress(r, k) == _active) && k < CellAddress.MaxCols)
                                {
                                    span += Columns.Width(k);
                                    k++;
                                }
                                if (span > w)
                                {
                                    // Cover the grid lines the text runs over.
                                    ds.FillRectangle((float)(x0 + 1), (float)(y + 1), (float)(span - 2), (float)(rh - 2), p.Canvas);
                                }
                            }
                            using (ds.CreateLayer(1, new Rect(x0, y, span, rh)))
                            {
                                ds.DrawTextLayout(layout, (float)(x0 + pad), (float)y, color);
                            }
                            break;
                        }
                    }
                }
            }
        }
        finally
        {
            foreach (var f in formats.Values) f.Dispose();
        }
    }

    private void PaintSelection(CanvasDrawingSession ds, Theme.Palette p)
    {
        var s = Selection;
        if (Mode != SelectionMode.Cells || !s.IsSingle)
        {
            var r = RangeRect(s);
            ds.FillRectangle(r, p.SelectionFill);
            ds.DrawRectangle((float)r.X + 0.5f, (float)r.Y + 0.5f, (float)r.Width - 1, (float)r.Height - 1, p.SelectionBorder, 1);
        }
        if (_editor is not null) return;
        var target = CellRect(_active);
        var cursor = target;
        if (_glide is { } g)
        {
            var t = Theme.Ease((DateTime.UtcNow - g.Start).TotalSeconds / Theme.Fast.TotalSeconds);
            // The glide was planned in the view as it was; it follows any scroll since.
            var dx = target.X - g.To.X;
            var dy = target.Y - g.To.Y;
            cursor = new Rect(g.From.X + dx + (g.To.X - g.From.X) * t, g.From.Y + dy + (g.To.Y - g.From.Y) * t,
                g.From.Width + (g.To.Width - g.From.Width) * t, g.From.Height + (g.To.Height - g.From.Height) * t);
        }
        _shownCursor = cursor;
        ds.DrawRoundedRectangle((float)cursor.X + 1, (float)cursor.Y + 1, (float)cursor.Width - 2, (float)cursor.Height - 2, 2, 2, p.Accent, 2);
    }

    private void PaintHeaders(CanvasDrawingSession ds, Theme.Palette p, int firstRow, int lastRow, int firstCol, int lastCol, double width, double height)
    {
        var rh = RowHeight;
        var s = Selection;
        using var format = new CanvasTextFormat
        {
            FontFamily = Theme.CellFontFamily,
            FontSize = (float)Theme.HeaderFontSize,
            FontWeight = FontWeights.Medium,
            HorizontalAlignment = CanvasHorizontalAlignment.Center,
            VerticalAlignment = CanvasVerticalAlignment.Center,
            WordWrapping = CanvasWordWrapping.NoWrap,
        };
        // Column letters.
        var band = new Rect(RowHeaderWidth, 0, Math.Max(0, width - RowHeaderWidth), HeaderHeight);
        ds.FillRectangle(band, p.Canvas);
        ds.FillRectangle(band, p.HeaderFill);
        using (ds.CreateLayer(1, band))
        {
            for (var c = firstCol; c <= lastCol; c++)
            {
                var x = RowHeaderWidth + Columns.X(c) - _scrollX;
                var w = Columns.Width(c);
                var selected = c >= s.Start.Col && c <= s.End.Col;
                if (selected) ds.FillRectangle((float)x, 0, (float)w, (float)HeaderHeight, Mode is SelectionMode.Columns or SelectionMode.All ? p.SelectionStrong : p.SelectionFill);
                if (_hovered is { } h && h.Col == c && Mode == SelectionMode.Cells) ds.FillRectangle((float)x, 0, (float)w, (float)HeaderHeight, p.Hover);
                ds.DrawText(CellAddress.ColumnName(c), new Rect(x, 0, w, HeaderHeight), selected ? p.Text : p.SecondaryText, format);
                ds.DrawLine((float)(Math.Round(x + w) - 0.5), 0, (float)(Math.Round(x + w) - 0.5), (float)HeaderHeight, p.GridLine);
            }
        }
        // Row numbers.
        var rows = new Rect(0, HeaderHeight, RowHeaderWidth, Math.Max(0, height - HeaderHeight));
        ds.FillRectangle(rows, p.Canvas);
        ds.FillRectangle(rows, p.HeaderFill);
        using (ds.CreateLayer(1, rows))
        {
            for (var r = firstRow; r <= lastRow; r++)
            {
                var y = HeaderHeight + r * rh - _scrollY;
                var selected = r >= s.Start.Row && r <= s.End.Row;
                if (selected) ds.FillRectangle(0, (float)y, (float)RowHeaderWidth, (float)rh, Mode is SelectionMode.Rows or SelectionMode.All ? p.SelectionStrong : p.SelectionFill);
                ds.DrawText((r + 1).ToString(), new Rect(0, y, RowHeaderWidth, rh), selected ? p.Text : p.SecondaryText, format);
                ds.DrawLine(0, (float)(Math.Round(y + rh) - 0.5), (float)RowHeaderWidth, (float)(Math.Round(y + rh) - 0.5), p.GridLine);
            }
        }
        // The corner, and the lines where the headers end.
        ds.FillRectangle(0, 0, (float)RowHeaderWidth, (float)HeaderHeight, p.Canvas);
        ds.FillRectangle(0, 0, (float)RowHeaderWidth, (float)HeaderHeight, Mode == SelectionMode.All ? p.SelectionStrong : p.HeaderFill);
        ds.DrawLine(0, (float)HeaderHeight - 0.5f, (float)width, (float)HeaderHeight - 0.5f, p.HeaderLine);
        ds.DrawLine((float)RowHeaderWidth - 0.5f, 0, (float)RowHeaderWidth - 0.5f, (float)height, p.HeaderLine);
    }

    // MARK: Mouse

    private enum Spot { Cell, ColumnHeader, ColumnEdge, RowHeader, Corner }

    private (Spot Spot, CellAddress Cell, int Edge) HitTest(Point pt)
    {
        var cell = CellAt(pt);
        if (pt.Y < HeaderHeight && pt.X < RowHeaderWidth) return (Spot.Corner, cell, -1);
        if (pt.Y < HeaderHeight)
        {
            // Within 4 px of a column's right edge: resize that column.
            var x = pt.X - RowHeaderWidth + _scrollX;
            var c = Columns.Column(x);
            if (Math.Abs(Columns.X(c + 1) - x) <= 4) return (Spot.ColumnEdge, cell, c);
            if (c > 0 && Math.Abs(Columns.X(c) - x) <= 4) return (Spot.ColumnEdge, cell, c - 1);
            return (Spot.ColumnHeader, cell, -1);
        }
        if (pt.X < RowHeaderWidth) return (Spot.RowHeader, cell, -1);
        return (Spot.Cell, cell, -1);
    }

    private static bool Down(VirtualKey key) =>
        InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    private void OnPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(_canvas);
        Focus(FocusState.Pointer);
        if (_editor is not null) CommitEditing();
        var (spot, cell, edge) = HitTest(point.Position);
        var shift = e.KeyModifiers.HasFlag(VirtualKeyModifiers.Shift);
        if (point.Properties.IsRightButtonPressed)
        {
            // A right-click outside the selection selects the cell first, as in Excel.
            if (spot == Spot.Cell && !Selection.Contains(cell)) Select(cell, animated: false, scroll: false);
            return;
        }
        switch (spot)
        {
            case Spot.Corner:
                SelectAll();
                break;
            case Spot.ColumnEdge:
                _resizing = (edge, point.Position.X, Columns.Width(edge) / _zoom);
                _canvas.CapturePointer(e.Pointer);
                break;
            case Spot.ColumnHeader:
                if (shift && Mode == SelectionMode.Columns) SelectColumns(_active.Col, cell.Col); else SelectColumns(cell.Col, cell.Col);
                _dragging = true;
                _canvas.CapturePointer(e.Pointer);
                break;
            case Spot.RowHeader:
                if (shift && Mode == SelectionMode.Rows) SelectRows(_active.Row, cell.Row); else SelectRows(cell.Row, cell.Row);
                _dragging = true;
                _canvas.CapturePointer(e.Pointer);
                break;
            default:
                Select(cell, extend: shift && Mode == SelectionMode.Cells, animated: !shift, scroll: false);
                _dragging = true;
                _canvas.CapturePointer(e.Pointer);
                break;
        }
        e.Handled = true;
    }

    private void OnPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        var pt = e.GetCurrentPoint(_canvas).Position;
        if (_resizing is { } r)
        {
            var width = Math.Max(Theme.MinColumnWidth, r.StartWidth + (pt.X - r.StartX) / _zoom);
            var widths = new Dictionary<int, double>(Columns.Widths) { [r.Column] = width };
            Columns.Widths = widths;
            UpdateScrollBars();
            Redraw();
            return;
        }
        var (spot, cell, _) = HitTest(pt);
        ProtectedCursor = InputSystemCursor.Create(spot == Spot.ColumnEdge ? InputSystemCursorShape.SizeWestEast : InputSystemCursorShape.Arrow);
        if (_dragging)
        {
            switch (Mode)
            {
                case SelectionMode.Columns: SelectColumns(_active.Col, cell.Col); break;
                case SelectionMode.Rows: SelectRows(_active.Row, cell.Row); break;
                case SelectionMode.Cells: if (cell != _extent) Select(cell, extend: true); break;
            }
            return;
        }
        SetHovered(spot == Spot.Cell ? cell : null);
    }

    private void OnPointerReleased(object sender, PointerRoutedEventArgs e)
    {
        _dragging = false;
        _canvas.ReleasePointerCapture(e.Pointer);
        if (_resizing is { } r && _doc is not null)
        {
            _resizing = null;
            var width = Columns.Width(r.Column) / _zoom;
            Apply(_doc.SetColumnWidth(Sheet, r.Column, Math.Round(width, 2)));
        }
    }

    private void OnDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        var (spot, cell, edge) = HitTest(e.GetPosition(_canvas));
        if (spot == Spot.ColumnEdge && _doc is not null)
        {
            // Double-clicking a column's edge fits it to what it holds.
            var fit = FitWidth(edge);
            Apply(_doc.SetColumnWidth(Sheet, edge, fit));
            return;
        }
        if (spot == Spot.Cell)
        {
            Select(cell, animated: false, scroll: false);
            BeginEditing(null);
        }
    }

    private double FitWidth(int column)
    {
        if (_doc is null) return Theme.DefaultColumnWidth;
        var rows = Math.Min(Math.Max(1, _doc.Info.Sheets[Sheet].Rows), 2000);
        var block = _doc.Cells(Sheet, new CellRange(new CellAddress(0, column), new CellAddress(rows - 1, column)));
        var device = CanvasDevice.GetSharedDevice();
        double widest = 0;
        foreach (var cell in block.Cells)
        {
            using var format = TextFormat(_fonts && cell.Font >= 0 && cell.Font < block.Fonts.Count ? block.Fonts[cell.Font] : null, HeaderRow && cell.Row == 0, 1);
            using var layout = new CanvasTextLayout(device, cell.Text.Split('\n', '\r')[0], format, 10_000, 100);
            widest = Math.Max(widest, layout.LayoutBounds.Width);
        }
        return widest == 0 ? Theme.DefaultColumnWidth : Math.Min(1000, Math.Ceiling(widest + Theme.CellPadding * 2 + 6));
    }

    private void OnWheel(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(_canvas);
        var delta = point.Properties.MouseWheelDelta;
        if (e.KeyModifiers.HasFlag(VirtualKeyModifiers.Control))
        {
            Zoom *= delta > 0 ? 1.1 : 1 / 1.1;
        }
        else if (point.Properties.IsHorizontalMouseWheel || e.KeyModifiers.HasFlag(VirtualKeyModifiers.Shift))
        {
            ScrollTo(_scrollX + (point.Properties.IsHorizontalMouseWheel ? delta : -delta), _scrollY);
        }
        else
        {
            ScrollTo(_scrollX, _scrollY - delta);
        }
        e.Handled = true;
    }

    // MARK: Keyboard

    private void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (_editor is not null) return;
        var shift = Down(VirtualKey.Shift);
        var ctrl = Down(VirtualKey.Control);
        e.Handled = true;
        switch (e.Key)
        {
            case VirtualKey.Up: if (ctrl) Edge(-1, 0, shift); else Move(-1, 0, shift); break;
            case VirtualKey.Down: if (ctrl) Edge(1, 0, shift); else Move(1, 0, shift); break;
            case VirtualKey.Left: if (ctrl) Edge(0, -1, shift); else Move(0, -1, shift); break;
            case VirtualKey.Right: if (ctrl) Edge(0, 1, shift); else Move(0, 1, shift); break;
            case VirtualKey.PageDown: Move(PageRows, 0, shift); break;
            case VirtualKey.PageUp: Move(-PageRows, 0, shift); break;
            case VirtualKey.Home: if (ctrl) Select(new CellAddress(0, 0), shift); else Select(new CellAddress((shift ? _extent : _active).Row, 0), shift); break;
            case VirtualKey.End: Edge(ctrl ? 1 : 0, 1, shift); break;
            case VirtualKey.Enter: Advance(shift ? -1 : 1, 0); break;
            case VirtualKey.Tab: Advance(0, shift ? -1 : 1); break;
            case VirtualKey.F2: BeginEditing(null); break;
            case VirtualKey.Delete:
            case VirtualKey.Back:
                ClearSelection();
                break;
            case VirtualKey.Escape:
                if (Mode != SelectionMode.Cells || !Selection.IsSingle) Select(_active, animated: false); else e.Handled = false;
                break;
            default:
                e.Handled = false;
                break;
        }
    }

    private void OnCharacter(UIElement sender, CharacterReceivedRoutedEventArgs e)
    {
        if (_editor is not null || char.IsControl(e.Character) || Down(VirtualKey.Control) && !Down(VirtualKey.Menu)) return;
        e.Handled = true;
        BeginEditing(e.Character.ToString(), byTyping: true);
    }

    // MARK: Editing

    public bool IsEditing => _editor is not null;

    public void BeginEditing(string? initial, bool byTyping = false)
    {
        if (_editor is not null || _doc is null) return;
        var input = _doc.Input(Sheet, _active);
        // Only the first cell of an array formula's range can be typed in. Said before the typing, not after it,
        // when what was typed would be lost.
        if (input.Array is { } range && range.Start != _active)
        {
            Refused?.Invoke(_doc.Refusal(range));
            return;
        }
        if (Mode != SelectionMode.Cells) { Mode = SelectionMode.Cells; _extent = _active; }
        ScrollToCell(_active);
        var font = _fonts ? _doc.Font(Sheet, _active) : null;
        var p = Theme.For(ActualTheme);
        var editor = new TextBox
        {
            Text = initial ?? input.Input,
            FontFamily = new FontFamily(font?.Name is { } name && name != _defaultFont?.Name ? name : Theme.CellFontFamily),
            FontSize = Theme.CellFontSize * _zoom * ((font?.Size ?? _defaultFont?.Size ?? 11) / (_defaultFont?.Size ?? 11)),
            FontWeight = font?.Bold == true || HeaderRow && _active.Row == 0 ? FontWeights.SemiBold : FontWeights.Normal,
            Padding = new Thickness(Theme.CellPadding * _zoom - 1, 0, 4, 0),
            MinHeight = 0,
            MinWidth = 0,
            BorderThickness = new Thickness(2),
            BorderBrush = new SolidColorBrush(p.Accent),
            Background = new SolidColorBrush(p.Canvas),
            CornerRadius = new CornerRadius(2),
            VerticalContentAlignment = VerticalAlignment.Center,
            AcceptsReturn = false,
            TextWrapping = TextWrapping.NoWrap,
        };
        editor.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(2);
        editor.PreviewKeyDown += OnEditorKey;
        editor.TextChanged += (_, _) => { LayoutEditor(); EditingTextChanged?.Invoke(editor.Text); };
        editor.LostFocus += (_, _) => DispatcherQueue.TryEnqueue(() =>
        {
            if (_editor == editor && !ReferenceEquals(FocusManager.GetFocusedElement(XamlRoot), editor)) CommitEditing();
        });
        _editor = editor;
        _editByTyping = byTyping;
        _overlay.Children.Add(editor);
        LayoutEditor();
        editor.Focus(FocusState.Programmatic);
        editor.SelectionStart = editor.Text.Length;
        Redraw();
        EditingTextChanged?.Invoke(editor.Text);
    }

    private void LayoutEditor()
    {
        if (_editor is not { } field) return;
        var cell = CellRect(_active);
        using var format = new CanvasTextFormat { FontFamily = field.FontFamily.Source, FontSize = (float)field.FontSize, WordWrapping = CanvasWordWrapping.NoWrap };
        using var layout = new CanvasTextLayout(CanvasDevice.GetSharedDevice(), field.Text, format, 100_000, 100);
        var textWidth = layout.LayoutBounds.Width + Theme.CellPadding * _zoom * 2 + 12;
        var maxWidth = Math.Max(cell.Width, _canvas.ActualWidth - cell.X - 4);
        field.Width = Math.Min(Math.Max(cell.Width + 2, textWidth), maxWidth);
        field.Height = cell.Height + 2;
        Canvas.SetLeft(field, cell.X - 1);
        Canvas.SetTop(field, cell.Y - 1);
    }

    private void OnEditorKey(object sender, KeyRoutedEventArgs e)
    {
        if (_editor is not { } field) return;
        var shift = Down(VirtualKey.Shift);
        switch (e.Key)
        {
            case VirtualKey.Enter when Down(VirtualKey.Menu):
                // Alt+Enter: a new line in the cell, as in Excel.
                var at = field.SelectionStart;
                field.Text = field.Text.Insert(at, "\n");
                field.SelectionStart = at + 1;
                break;
            case VirtualKey.Enter: CommitEditing(); Advance(shift ? -1 : 1, 0); break;
            case VirtualKey.Tab: CommitEditing(); Advance(0, shift ? -1 : 1); break;
            case VirtualKey.Escape: CancelEditing(); break;
            case VirtualKey.Up when _editByTyping: CommitEditing(); Move(-1, 0); break;
            case VirtualKey.Down when _editByTyping: CommitEditing(); Move(1, 0); break;
            case VirtualKey.Left when _editByTyping: CommitEditing(); Move(0, -1); break;
            case VirtualKey.Right when _editByTyping: CommitEditing(); Move(0, 1); break;
            default: return;
        }
        e.Handled = true;
    }

    /// <summary>Clicking somewhere else (the formula bar, another window) keeps what was typed.</summary>
    public void CommitEditing()
    {
        if (_editor is not { } field || _doc is null) return;
        var text = field.Text;
        FinishEditing();
        if (text != _doc.Input(Sheet, _active).Input) Commit(new Dictionary<CellAddress, string> { [_active] = text }, "Typing");
    }

    public void CancelEditing()
    {
        if (_editor is null) return;
        FinishEditing();
        EditingTextChanged?.Invoke(null);
    }

    private void FinishEditing()
    {
        if (_editor is not { } field) return;
        var hadFocus = ReferenceEquals(FocusManager.GetFocusedElement(XamlRoot), field);
        _editor = null;
        field.PreviewKeyDown -= OnEditorKey;
        _overlay.Children.Remove(field);
        if (hadFocus) Focus(FocusState.Programmatic);
        Redraw();
    }

    // MARK: Changes

    /// <summary>Typing and clearing; false if an array formula refused it.</summary>
    public bool Commit(IReadOnlyDictionary<CellAddress, string> changes, string action)
    {
        if (_doc is null || changes.Count == 0) return true;
        return Apply(_doc.SetInputs(Sheet, changes, action), changes.Keys);
    }

    /// <summary>Shows what an edit did: redraws, glows the cells it names, or says why it was refused.</summary>
    public bool Apply(EditResult result, IEnumerable<CellAddress>? changed = null)
    {
        if (result.Refused is { } refusal)
        {
            Refused?.Invoke(refusal);
            return false;
        }
        Lit.Clear();
        Reload();
        if (changed is not null) Pulse(changed);
        Edited?.Invoke(result);
        SelectionChanged?.Invoke();
        return true;
    }

    public bool ClearSelection()
    {
        if (_doc is null) return false;
        return Apply(_doc.Clear(Sheet, UsedSelection));
    }

    public void Fill(bool down)
    {
        if (_doc is null) return;
        var s = UsedSelection;
        if (Apply(_doc.Fill(Sheet, s, down))) Pulse(Cells(s));
    }

    private static IEnumerable<CellAddress> Cells(CellRange r)
    {
        for (var row = r.Start.Row; row <= Math.Min(r.End.Row, r.Start.Row + 200); row++)
            for (var col = r.Start.Col; col <= Math.Min(r.End.Col, r.Start.Col + 50); col++)
                yield return new CellAddress(row, col);
    }

    /// <summary>Puts the selection on the clipboard. A cut clears it, and only then.</summary>
    public async Task CopyAsync(bool cut)
    {
        if (_doc is null) return;
        if (_editor is not null) CommitEditing();
        var (text, payload, result) = _doc.Copy(Sheet, UsedSelection, cut);
        if (cut && !Apply(result)) return;
        await SheetClipboard.WriteAsync(text, payload);
    }

    public async Task PasteAsync()
    {
        if (_doc is null) return;
        if (_editor is not null) CommitEditing();
        var (payload, text) = await SheetClipboard.ReadAsync();
        if (payload is null && text is null) return;
        var result = _doc.Paste(Sheet, Selection, Mode == SelectionMode.Cells, payload, text);
        if (!Apply(result)) return;
        // A moved cut: pasting again copies from where it landed.
        if (result.Payload is { } moved) await SheetClipboard.WritePayloadAsync(moved);
        if (result.Select is { } landed)
        {
            SelectRange(landed);
            Pulse(Cells(landed));
        }
    }
}
