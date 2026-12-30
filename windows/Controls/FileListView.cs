using System;
using System.Collections;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation.Peers;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using MarGibFiles.Models;
using Brush = System.Windows.Media.Brush;
using Brushes = System.Windows.Media.Brushes;
using Cursors = System.Windows.Input.Cursors;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using MouseEventArgs = System.Windows.Input.MouseEventArgs;
using Pen = System.Windows.Media.Pen;
using Point = System.Windows.Point;
using ScrollBar = System.Windows.Controls.Primitives.ScrollBar;
using Size = System.Windows.Size;
using ToolTip = System.Windows.Controls.ToolTip;

namespace MarGibFiles.Controls;

public sealed class FileColumn
{
    internal FileColumn(string sortKey, double width, bool alignRight = false)
    {
        SortKey = sortKey;
        Width = width;
        AlignRight = alignRight;
    }

    public string SortKey { get; }
    public string Header { get; set; } = "";
    public double Width { get; set; }
    public bool AlignRight { get; }
    internal double X { get; set; }
    internal double ActualWidth { get; set; }
}

/// <summary>
/// The file list of a panel. It draws only the rows on screen, in one pass and without a control
/// per cell, so showing a folder costs the same for ten files and for a hundred thousand.
/// </summary>
public sealed class FileListView : FrameworkElement
{
    private const double HeaderHeight = 28;
    private const double Inset = 4;
    private const double TextGap = 8;
    private const double MinNameWidth = 150;
    private const double MinColumnWidth = 36;

    private readonly ScrollBar _bar = new() { Orientation = System.Windows.Controls.Orientation.Vertical, Cursor = Cursors.Arrow, Focusable = false };
    private readonly DispatcherTimer _hoverTimer = new(DispatcherPriority.Background);
    private readonly ToolTip _tip = new() { Placement = PlacementMode.Mouse };

    private IReadOnlyList<FileEntryItem> _items = Array.Empty<FileEntryItem>();
    private readonly HashSet<FileEntryItem> _selected = new();
    private int _focus = -1;
    private int _anchor = -1;
    private bool _marking; // rows are being marked with Insert, so arrows only move the cursor
    private double _offset;
    private int _hover = -1;
    private int _pressed = -1;
    private bool _selectOnRelease;
    private Point _pressPoint;
    private FileColumn? _resizing;
    private double _resizeStart, _resizeWidth;
    private string _sortKey = "";
    private bool _sortDescending;
    private bool _isActivePanel;
    private static TextPainter Regular => ProgramFonts.Regular;
    private static TextPainter Semibold => ProgramFonts.Semibold;
    private double _dip = 1;

    public FileListView()
    {
        Focusable = true;
        FocusVisualStyle = null;
        ClipToBounds = true;
        Columns = new[]
        {
            new FileColumn("Name", 0),
            new FileColumn("Extension", 58),
            new FileColumn("SizeBytes", 86, alignRight: true),
            new FileColumn("Modified", 126),
            new FileColumn("AttributesText", 48)
        };
        AddVisualChild(_bar);
        AddLogicalChild(_bar);
        _bar.ValueChanged += (_, _) => { _offset = _bar.Value; HideTip(); InvalidateVisual(); Peer?.RowsChanged(); };
        _hoverTimer.Tick += async (_, _) => await ShowTipAsync();
        Unloaded += (_, _) => HideTip();
    }

    // ── Public surface ──

    public static readonly DependencyProperty FontSizeProperty = DependencyProperty.Register(
        nameof(FontSize), typeof(double), typeof(FileListView),
        new FrameworkPropertyMetadata(12.0, FrameworkPropertyMetadataOptions.AffectsArrange | FrameworkPropertyMetadataOptions.AffectsRender));

    public double FontSize { get => (double)GetValue(FontSizeProperty); set => SetValue(FontSizeProperty, value); }

    public IReadOnlyList<FileColumn> Columns { get; }

    private bool _showsAttributes = true;
    public bool ShowsAttributes
    {
        get => _showsAttributes;
        set { if (_showsAttributes != value) { _showsAttributes = value; InvalidateArrange(); InvalidateVisual(); } }
    }
    public Func<FileEntryItem, string>? TipProvider { get; set; }
    private Func<FileEntryItem, (Git.GitSign? Sign, bool IsIgnored)>? _gitMarks;
    /// <summary>What Git says about a row. There is room for its signs only where this is not null.</summary>
    public Func<FileEntryItem, (Git.GitSign? Sign, bool IsIgnored)>? GitMarks
    {
        get => _gitMarks;
        set { _gitMarks = value; InvalidateVisual(); Peer?.RowsChanged(); }
    }

    private Func<FileEntryItem, (Websites.WebWay Way, bool IsSkipped)>? _siteMarks;
    /// <summary>Which files of a website wait to go, and in which direction. There is room for these signs only where this is not null.</summary>
    public Func<FileEntryItem, (Websites.WebWay Way, bool IsSkipped)>? SiteMarks
    {
        get => _siteMarks;
        set { if (value == null && _siteMarks == null) return; _siteMarks = value; InvalidateVisual(); Peer?.RowsChanged(); }
    }

    public TimeSpan TipDelay { get; set; } = TimeSpan.FromSeconds(1.8);

    /// <summary>Text shown under the parent row when a folder is empty or cannot be read.</summary>
    public string Message { get; private set; } = "";

    /// <summary>The panel that commands work on; the other one shows its selection in a quieter color.</summary>
    public bool IsActivePanel
    {
        get => _isActivePanel;
        set { if (_isActivePanel != value) { _isActivePanel = value; InvalidateVisual(); } }
    }

    public event EventHandler? SelectionChanged;
    /// <summary>One click is about to take away a selection of many.</summary>
    public event EventHandler? SelectionLeaving;
    public event EventHandler<string>? SortRequested;
    public event EventHandler? ItemActivated;
    public event EventHandler<FileEntryItem>? ItemMiddleClicked;
    public event EventHandler? DragStarted;
    public event EventHandler? ColumnsResized;

    public IReadOnlyList<FileEntryItem> Items => _items;
    /// <summary>Rows were marked by Insert or by a pattern, so a single selected row is more than the cursor.</summary>
    public bool IsMarking => _marking || _selected.Count > 1;
    public bool IsSelected(FileEntryItem item) => _selected.Contains(item);

    /// <summary>Selected rows in the order in which they are displayed.</summary>
    public List<FileEntryItem> SelectedItems =>
        _selected.Count <= 1 ? _selected.ToList() : _items.Where(_selected.Contains).ToList();

    /// <summary>The focused row when it is selected, otherwise the first selected one.</summary>
    public FileEntryItem? SelectedItem
    {
        get
        {
            if (_selected.Count == 0) return null;
            if (_focus >= 0 && _focus < _items.Count && _selected.Contains(_items[_focus])) return _items[_focus];
            return _items.FirstOrDefault(_selected.Contains);
        }
        set
        {
            int i = value == null ? -1 : IndexOf(value);
            if (i >= 0) SelectedIndex = i;
        }
    }

    public int SelectedIndex
    {
        get => _focus;
        set
        {
            if (_items.Count == 0) return;
            SelectOnly(Clamp(value));
            ScrollToRow(_focus);
        }
    }

    /// <summary>Shows a list. For the same entries in a new order the selection stays; a new folder starts from the top.</summary>
    public void SetItems(IReadOnlyList<FileEntryItem> items, bool isNewFolder, string message = "")
    {
        var focused = _focus >= 0 && _focus < _items.Count ? _items[_focus] : null;
        int before = _selected.Count;
        _items = items;
        Message = message;
        _hover = _pressed = -1;
        HideTip();

        if (isNewFolder)
        {
            _selected.Clear();
            _marking = false;
            _offset = 0;
        }
        else if (before > 0)
        {
            var present = new HashSet<FileEntryItem>(items);
            _selected.RemoveWhere(x => !present.Contains(x));
        }
        _focus = isNewFolder || focused == null ? 0 : Math.Max(0, IndexOf(focused));
        if (items.Count == 0) _focus = -1;
        _anchor = _focus;
        UpdateScrollBar(ActualHeight);
        InvalidateVisual();
        Peer?.RowsChanged();
        if (_selected.Count != before) SelectionChanged?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>The scroll position in pixels.</summary>
    public double ScrollOffset { get => _offset; set => SetOffset(value); }

    /// <summary>A note over the list while a slow disk is being read; empty hides it.</summary>
    public void SetBusy(string text)
    {
        if (text == _busy) return;
        _busy = text;
        InvalidateVisual();
    }
    private string _busy = "";


    /// <summary>Redraws after properties of the entries changed.</summary>
    public void Refresh() => InvalidateVisual();

    /// <summary>Takes new colors after a theme change.</summary>
    public void RefreshTheme()
    {
        _brushes.Clear();
        _pens.Clear();
        InvalidateVisual();
    }

    public void SetSort(string key, bool descending)
    {
        _sortKey = key;
        _sortDescending = descending;
        InvalidateVisual();
    }

    public void SelectAll() => SetSelection(_items.Where(x => !x.IsParentEntry));

    public void SetSelection(IEnumerable<FileEntryItem> items)
    {
        var wanted = items.ToList();
        _selected.Clear();
        foreach (var it in wanted) _selected.Add(it);
        _marking = wanted.Count > 0;
        OnSelectionChanged();
    }

    /// <summary>Insert key: marks or unmarks the row under the cursor, keeps the other marks and goes one row down.</summary>
    public void ToggleAndMoveDown() => Toggle(1);

    public void Toggle(int step)
    {
        if (_focus < 0 || _focus >= _items.Count) return;
        var it = _items[_focus];
        if (!_marking)
        {
            // Until now the only selected row was just the cursor
            if (_selected.Count == 1 && _selected.Contains(it)) _selected.Clear();
            _marking = true;
        }
        if (!it.IsParentEntry && !_selected.Remove(it)) _selected.Add(it);
        _focus = _anchor = Clamp(_focus + step);
        ScrollToRow(_focus);
        OnSelectionChanged();
    }

    /// <summary>Moves the cursor to a file. What is marked stays marked.</summary>
    public void PointTo(string path)
    {
        int i = 0;
        while (i < _items.Count && _items[i].FullPath != path) i++;
        if (i == _items.Count || i == _focus) return;
        if (!IsMarking) SelectOnly(i);
        _focus = _anchor = i;
        ScrollToRow(i);
        InvalidateVisual();
    }

    public void ScrollToRow(int index)
    {
        if (index < 0) return;
        double top = index * RowHeight;
        if (top < _offset) SetOffset(top);
        else if (top + RowHeight > _offset + ViewHeight) SetOffset(top + RowHeight - ViewHeight);
    }

    public FileEntryItem? ItemAt(Point p)
    {
        int i = RowAt(p);
        return i < 0 ? null : _items[i];
    }

    // ── Layout ──

    private double RowHeight => Math.Round(FontSize * 1.3 + 9);
    private double ViewHeight => Math.Max(0, ActualHeight - HeaderHeight);
    private double ListWidth => Math.Max(0, ActualWidth - (_bar.Visibility == Visibility.Visible ? _bar.DesiredSize.Width : 0));
    private int Clamp(int i) => Math.Max(0, Math.Min(_items.Count - 1, i));

    private int IndexOf(FileEntryItem item)
    {
        for (int i = 0; i < _items.Count; i++) if (ReferenceEquals(_items[i], item)) return i;
        return -1;
    }

    private int RowAt(Point p)
    {
        if (p.Y < HeaderHeight || p.Y >= ActualHeight || p.X < 0 || p.X >= ListWidth) return -1;
        int i = (int)((p.Y - HeaderHeight + _offset) / RowHeight);
        return i < _items.Count ? i : -1;
    }

    protected override int VisualChildrenCount => 1;
    protected override Visual GetVisualChild(int index) => _bar;
    protected override IEnumerator LogicalChildren { get { yield return _bar; } }

    protected override Size MeasureOverride(Size available)
    {
        _bar.Measure(available);
        return new Size(double.IsInfinity(available.Width) ? 300 : available.Width, double.IsInfinity(available.Height) ? 200 : available.Height);
    }

    protected override Size ArrangeOverride(Size size)
    {
        UpdateScrollBar(size.Height);
        double w = _bar.DesiredSize.Width;
        _bar.Arrange(new Rect(Math.Max(0, size.Width - w), HeaderHeight, w, Math.Max(0, size.Height - HeaderHeight)));
        return size;
    }

    private void UpdateScrollBar(double height)
    {
        double view = Math.Max(0, height - HeaderHeight);
        double max = Math.Max(0, _items.Count * RowHeight - view);
        double offset = Math.Min(_offset, max);
        _bar.Maximum = max;
        _bar.ViewportSize = view;
        _bar.LargeChange = Math.Max(RowHeight, view - RowHeight);
        _bar.SmallChange = RowHeight;
        // Hidden instead of collapsed keeps its measured width
        _bar.Visibility = max > 0.5 ? Visibility.Visible : Visibility.Hidden;
        _bar.Value = _offset = offset;
    }

    private void SetOffset(double value) => _bar.Value = Math.Max(0, Math.Min(value, _bar.Maximum));

    private void LayoutColumns(double width)
    {
        // The name takes what is left; in a narrow panel less important columns give way first
        double room = width - Inset * 2, others = 0;
        for (int i = 1; i < Columns.Count; i++) others += Columns[i].ActualWidth = i == 4 && !_showsAttributes ? 0 : Columns[i].Width;
        foreach (int drop in new[] { 4, 1, 3, 2 })
        {
            if (room - others >= MinNameWidth) break;
            others -= Columns[drop].ActualWidth;
            Columns[drop].ActualWidth = 0;
        }
        Columns[0].ActualWidth = Math.Max(0, room - others);
        double x = Inset;
        foreach (var c in Columns) { c.X = x; x += c.ActualWidth; }
    }

    // ── Drawing ──

    private readonly Dictionary<string, Brush> _brushes = new();
    private readonly Dictionary<(string, double), Pen> _pens = new();

    private Brush Theme(string key)
    {
        if (_brushes.TryGetValue(key, out var b)) return b;
        return _brushes[key] = TryFindResource(key) as Brush ?? Brushes.Gray;
    }

    private Pen Line(string key, double width = 1)
    {
        if (_pens.TryGetValue((key, width), out var p)) return p;
        p = new Pen(Theme(key), width) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round, LineJoin = PenLineJoin.Round };
        if (p.CanFreeze) p.Freeze();
        return _pens[(key, width)] = p;
    }

    protected override void OnDpiChanged(DpiScale oldDpi, DpiScale newDpi)
    {
        base.OnDpiChanged(oldDpi, newDpi);
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext dc)
    {
        double width = ActualWidth, height = ActualHeight;
        if (width < 20 || height < HeaderHeight) return;
        _dip = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        dc.DrawRectangle(Brushes.Transparent, null, new Rect(0, 0, width, height)); // catches the mouse everywhere
        LayoutColumns(ListWidth);
        DrawHeader(dc);

        dc.PushClip(new RectangleGeometry(new Rect(0, HeaderHeight, width, height - HeaderHeight)));
        double rh = RowHeight;
        var (first, last) = VisibleRows;
        for (int i = first; i <= last; i++) DrawRow(dc, i, Math.Round((HeaderHeight + i * rh - _offset) * _dip) / _dip, rh);
        if (Message.Length > 0)
            Regular.Draw(dc, Message, Inset + TextGap, HeaderHeight + rh * (_items.Count + 1), width - 24, FontSize, Theme("TextSecondary"), _dip);
        if (_busy.Length > 0)
        {
            double w = Math.Min(width - 24, Regular.Measure(_busy, FontSize, _dip) + 32), y = HeaderHeight + rh * 1.5;
            dc.DrawRoundedRectangle(Theme("BgPopup"), Line("AccentBlue"), new Rect((width - w) / 2, y, w, rh + 8), 8, 8);
            Regular.Draw(dc, _busy, (width - w) / 2 + 16, y + rh / 2 + 4, w - 32, FontSize, Theme("TextPrimary"), _dip);
        }
        dc.Pop();
    }

    private void DrawHeader(DrawingContext dc)
    {
        const double middle = HeaderHeight / 2;
        for (int i = 0; i < Columns.Count; i++)
        {
            var c = Columns[i];
            if (c.ActualWidth <= 0) continue;
            bool sorted = c.SortKey == _sortKey;
            double arrow = sorted ? 12 : 0;
            Semibold.Draw(dc, c.Header, c.X + TextGap, middle, c.ActualWidth - TextGap * 2 - arrow, 11.5, Theme(sorted ? "TextPrimary" : "TextSecondary"), _dip, c.AlignRight);
            if (sorted)
            {
                double x = c.X + c.ActualWidth - TextGap - 7, d = _sortDescending ? 1.8 : -1.8;
                var pen = Line("AccentBlue", 1.5);
                dc.DrawLine(pen, new Point(x, middle - d), new Point(x + 3.5, middle + d));
                dc.DrawLine(pen, new Point(x + 3.5, middle + d), new Point(x + 7, middle - d));
            }
            if (i > 0) dc.DrawLine(Line("BorderControl"), new Point(c.X + 0.5, 7.5), new Point(c.X + 0.5, HeaderHeight - 7.5));
        }
        dc.DrawLine(Line("BorderSubtle"), new Point(0, HeaderHeight - 0.5), new Point(ListWidth, HeaderHeight - 0.5));
    }

    private void DrawRow(DrawingContext dc, int index, double y, double rh)
    {
        var it = _items[index];
        bool selected = _selected.Contains(it), strong = selected && _isActivePanel;
        var row = new Rect(Inset, y, Math.Max(0, ListWidth - Inset * 2), rh);

        string? fill = strong ? "SelectionBg" : selected ? "SelectionIdleBg" : it.CompareTag switch
        {
            "unique" => "CmpUniqueBg",
            "newer" => "CmpNewerBg",
            "diff" => "CmpDiffBg",
            _ => index == _hover ? "BgTabHover" : (index & 1) == 1 ? "BgAltRow" : null
        };
        if (fill != null) dc.DrawRoundedRectangle(Theme(fill), null, row, 5, 5);
        if (index == _focus && _isActivePanel && (!selected || _marking))
        {
            row.Inflate(-0.5, -0.5);
            dc.DrawRoundedRectangle(null, Line(strong ? "SelectionText" : "AccentBlue"), row, 5, 5);
        }

        var main = Theme(strong ? "SelectionText" : "TextPrimary");
        var side = Theme(strong ? "SelectionText" : "TextSecondary");
        double middle = y + rh / 2, size = FontSize, icon = Math.Round(size * 1.45);
        var name = Columns[0];
        double iconX = name.X + TextGap - 2;

        var (sign, isIgnored) = it.IsParentEntry || _gitMarks == null ? (null, false) : _gitMarks(it);
        var (way, isSkipped) = it.IsParentEntry || _siteMarks == null ? default : _siteMarks(it);
        bool isPale = (isIgnored || isSkipped) && !strong;
        if (isPale) dc.PushOpacity(0.5);

        if (it.IsParentEntry)
        {
            double cx = iconX + icon / 2;
            var pen = Line(strong ? "SelectionText" : "TextSecondary", 1.5);
            dc.DrawLine(pen, new Point(cx, middle + 5), new Point(cx, middle - 5));
            dc.DrawLine(pen, new Point(cx, middle - 5), new Point(cx - 4, middle - 1));
            dc.DrawLine(pen, new Point(cx, middle - 5), new Point(cx + 4, middle - 1));
        }
        else
        {
            if (it.IsHidden) dc.PushOpacity(0.55);
            FileIcons.Draw(dc, it.FileKind, iconX, middle, icon, strong);
            if (it.Handle is Servers.ServerEntry { IsBroken: true })
            {
                // An exclamation mark in the corner: a link that leads nowhere
                var at = new Point(iconX + icon - 3, middle + icon / 2 - 4);
                dc.DrawEllipse(Theme("AccentRed"), null, at, 5, 5);
                dc.DrawLine(Line("BgPopup", 1.5), new Point(at.X, at.Y - 3), new Point(at.X, at.Y + 0.5));
                dc.DrawEllipse(Theme("BgPopup"), null, new Point(at.X, at.Y + 2.8), 0.8, 0.8);
            }
            if (it.IsHidden) dc.Pop();
        }

        double textX = iconX + icon + 8, textWidth = name.X + name.ActualWidth - textX - TextGap;
        const double signWidth = 18;
        double signs = name.X + name.ActualWidth - TextGap;
        if (_siteMarks != null && !it.IsParentEntry)
        {
            textWidth -= signWidth;
            signs -= signWidth;
            var (mark, color) = way switch { Websites.WebWay.Up => ("↑", "AccentAmber"), Websites.WebWay.Down => ("↓", "AccentBlue"), Websites.WebWay.Both => ("!", "AccentRed"), _ => ("", "") };
            if (mark.Length > 0) Semibold.Draw(dc, mark, signs + 4, middle, 14, size, Theme(strong ? "SelectionText" : color), _dip);
        }
        if (_gitMarks != null && !it.IsParentEntry)
        {
            textWidth -= signWidth;
            if (sign is { } known) DrawSign(dc, known, signs - signWidth + 4, middle, size, strong);
        }
        if (it.TagColor.Length > 0)
        {
            textWidth -= 14;
            dc.DrawEllipse(TagBrush(it.TagColor), strong ? Line("SelectionText") : null, new Point(textX + textWidth + 9, middle), 4, 4);
        }
        if (it.IsCloudOnly)
        {
            textWidth -= 18;
            dc.PushTransform(new TranslateTransform(textX + textWidth + 3, middle - 6));
            dc.DrawGeometry(null, Line(strong ? "SelectionText" : "AccentBlue", 1.3), Cloud);
            dc.Pop();
        }
        Regular.Draw(dc, it.Name, textX, middle, textWidth, size, main, _dip);

        DrawCell(dc, 1, it.Extension, middle, side);
        DrawCell(dc, 2, it.SizeDisplay, middle, side);
        DrawCell(dc, 3, it.ModifiedDisplay, middle, side);
        DrawCell(dc, 4, it.AttributesText, middle, side);

        var sizes = Columns[2];
        if (sizes.ActualWidth > 0 && it.SizeRatio >= 3 && !it.IsParentEntry)
        {
            double w = Math.Max(3, (sizes.ActualWidth - TextGap * 2) * it.SizeRatio / 100);
            dc.DrawRoundedRectangle(strong ? side : Theme("SizeBar"), null, new Rect(sizes.X + sizes.ActualWidth - TextGap - w, y + rh - 3.5, w, 2), 1, 1);
        }
        if (isPale) dc.Pop();
    }

    private void DrawSign(DrawingContext dc, Git.GitSign sign, double x, double middle, double size, bool strong)
    {
        var brush = Theme(strong ? "SelectionText" : Services.GitService.ColorOf(sign));
        if (sign == Git.GitSign.Inside) dc.DrawEllipse(brush, null, new Point(x + 6, middle), 2.6, 2.6);
        else Semibold.Draw(dc, Git.GitChange.LetterOf(sign), x, middle, 14, size, brush, _dip);
    }

    private void DrawCell(DrawingContext dc, int column, string text, double middle, Brush brush)
    {
        var c = Columns[column];
        if (c.ActualWidth > 0) Regular.Draw(dc, text, c.X + TextGap, middle, c.ActualWidth - TextGap * 2, FontSize - 0.5, brush, _dip, c.AlignRight);
    }

    private static readonly Geometry Cloud = Geometry.Parse("M3.2,9.5 H10 A2.6,2.6 0 0 0 10.4,4.4 A3.6,3.6 0 0 0 3.6,3.9 A2.9,2.9 0 0 0 3.2,9.5 Z");

    private static Brush TagBrush(string color) => color switch
    {
        "Red" => Brushes.Tomato,
        "Orange" => Brushes.Orange,
        "Green" => Brushes.LimeGreen,
        "Blue" => Brushes.DodgerBlue,
        _ => Brushes.MediumOrchid
    };

    // ── Selection and keyboard ──

    /// <summary>The user goes to one row, so all the others lose their selection.</summary>
    private void Choose(int index)
    {
        if (IsMarking && _selected.Count > 0) SelectionLeaving?.Invoke(this, EventArgs.Empty);
        SelectOnly(index);
    }

    private void SelectOnly(int index)
    {
        _selected.Clear();
        _marking = false;
        if (index >= 0) _selected.Add(_items[index]);
        _focus = _anchor = index;
        OnSelectionChanged();
    }

    private void SelectRange(int from, int to, bool keepOthers)
    {
        if (!keepOthers) _selected.Clear();
        _marking = false;
        for (int i = Math.Max(0, Math.Min(from, to)); i <= Math.Max(from, to); i++)
            if (!_items[i].IsParentEntry) _selected.Add(_items[i]);
        _focus = to;
        OnSelectionChanged();
    }

    private void OnSelectionChanged()
    {
        InvalidateVisual();
        SelectionChanged?.Invoke(this, EventArgs.Empty);
        Peer?.ReportFocus();
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        var mod = Keyboard.Modifiers;
        if (e.Handled || _items.Count == 0 || mod.HasFlag(ModifierKeys.Alt)) return;
        bool shift = mod.HasFlag(ModifierKeys.Shift), ctrl = mod.HasFlag(ModifierKeys.Control);
        int page = Math.Max(1, (int)(ViewHeight / RowHeight) - 1), target;
        switch (e.Key)
        {
            case Key.Up: target = _focus - 1; break;
            case Key.Down: target = _focus + 1; break;
            case Key.PageUp: target = _focus - page; break;
            case Key.PageDown: target = _focus + page; break;
            case Key.Home: target = 0; break;
            case Key.End: target = _items.Count - 1; break;
            case Key.A when ctrl: SelectAll(); e.Handled = true; return;
            default: return;
        }
        e.Handled = true;
        target = Clamp(target);
        if (shift) SelectRange(_anchor < 0 ? target : _anchor, target, ctrl);
        else if (ctrl || _marking)
        {
            _focus = _anchor = target;
            InvalidateVisual();
            Peer?.ReportFocus();
        }
        else Choose(target);
        ScrollToRow(target);
    }

    // ── Mouse ──

    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        base.OnMouseWheel(e);
        int lines = SystemParameters.WheelScrollLines;
        SetOffset(_offset - e.Delta / 120.0 * (lines < 0 ? ViewHeight : lines * RowHeight));
        SetHover(RowAt(e.GetPosition(this)));
        e.Handled = true;
    }

    private FileColumn? EdgeAt(Point p)
    {
        if (p.Y >= HeaderHeight) return null;
        for (int i = 1; i < Columns.Count; i++)
            if (Columns[i].ActualWidth > 0 && Math.Abs(p.X - Columns[i].X) <= 4) return Columns[i];
        return null;
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonDown(e);
        if (e.OriginalSource != this) return; // the scroll bar
        Focus();
        HideTip();
        var p = e.GetPosition(this);

        if (p.Y < HeaderHeight)
        {
            _resizing = EdgeAt(p);
            if (_resizing != null)
            {
                _resizeStart = p.X;
                _resizeWidth = _resizing.Width;
                CaptureMouse();
            }
            else if (Columns.FirstOrDefault(c => c.ActualWidth > 0 && p.X >= c.X && p.X < c.X + c.ActualWidth) is { } column)
                SortRequested?.Invoke(this, column.SortKey);
            return;
        }

        int i = RowAt(p);
        if (i < 0) return;
        if (e.ClickCount == 2)
        {
            _pressed = -1;
            ItemActivated?.Invoke(this, EventArgs.Empty);
            return;
        }

        var it = _items[i];
        var mod = Keyboard.Modifiers;
        _pressed = i;
        _pressPoint = p;
        _selectOnRelease = false;
        if (mod.HasFlag(ModifierKeys.Shift)) SelectRange(_anchor < 0 ? i : _anchor, i, mod.HasFlag(ModifierKeys.Control));
        else if (mod.HasFlag(ModifierKeys.Control))
        {
            _marking = false;
            if (!_selected.Remove(it) && !it.IsParentEntry) _selected.Add(it);
            _focus = _anchor = i;
            OnSelectionChanged();
        }
        else if (_selected.Count > 1 && _selected.Contains(it)) _selectOnRelease = true; // perhaps all of them will be dragged
        else Choose(i);
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        if (_resizing != null)
        {
            _resizing = null;
            ReleaseMouseCapture();
            ColumnsResized?.Invoke(this, EventArgs.Empty);
        }
        if (_selectOnRelease && _pressed >= 0 && _pressed == RowAt(e.GetPosition(this))) Choose(_pressed);
        _pressed = -1;
        _selectOnRelease = false;
    }

    protected override void OnMouseDown(MouseButtonEventArgs e)
    {
        base.OnMouseDown(e);
        if (e.OriginalSource != this || e.ChangedButton == MouseButton.Left) return;
        int i = RowAt(e.GetPosition(this));
        if (i < 0) return;
        if (e.ChangedButton == MouseButton.Middle) ItemMiddleClicked?.Invoke(this, _items[i]);
        else if (e.ChangedButton == MouseButton.Right)
        {
            Focus();
            HideTip();
            if (!_selected.Contains(_items[i])) Choose(i);
            else { _focus = i; InvalidateVisual(); }
        }
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        var p = e.GetPosition(this);
        if (_resizing != null)
        {
            _resizing.Width = Math.Max(MinColumnWidth, Math.Min(ListWidth / 2, _resizeWidth + _resizeStart - p.X));
            InvalidateVisual();
            return;
        }
        Cursor = EdgeAt(p) != null ? Cursors.SizeWE : null;

        if (_pressed >= 0 && e.LeftButton == MouseButtonState.Pressed)
        {
            if (Math.Abs(p.X - _pressPoint.X) < 8 && Math.Abs(p.Y - _pressPoint.Y) < 8) return;
            _pressed = -1;
            _selectOnRelease = false;
            DragStarted?.Invoke(this, EventArgs.Empty);
            return;
        }
        SetHover(RowAt(p));
    }

    protected override void OnMouseLeave(MouseEventArgs e)
    {
        base.OnMouseLeave(e);
        SetHover(-1);
    }

    private void SetHover(int index)
    {
        if (index == _hover) return;
        _hover = index;
        HideTip();
        if (index >= 0 && TipProvider != null)
        {
            _hoverTimer.Interval = TipDelay;
            _hoverTimer.Start();
        }
        InvalidateVisual();
    }

    private void HideTip()
    {
        _hoverTimer.Stop();
        if (_tip.IsOpen) _tip.IsOpen = false;
    }

    private async Task ShowTipAsync()
    {
        _hoverTimer.Stop();
        int row = _hover;
        var provider = TipProvider;
        if (row < 0 || row >= _items.Count || provider == null || ContextMenu?.IsOpen == true) return;
        var it = _items[row];
        // Counting the contents of a folder on a slow disk must not stop the window
        string text = await Task.Run(() => provider(it));
        if (_hover != row || row >= _items.Count || !ReferenceEquals(_items[row], it) || !IsMouseOver) return;
        _tip.Content = text;
        _tip.PlacementTarget = this;
        _tip.IsOpen = true;
    }

    // ── Accessibility ──

    protected override AutomationPeer OnCreateAutomationPeer() => new FileListPeer(this);
    private FileListPeer? Peer => UIElementAutomationPeer.FromElement(this) as FileListPeer;

    internal (int First, int Last) VisibleRows =>
        _items.Count == 0 ? (0, -1) : ((int)(_offset / RowHeight), Math.Min(_items.Count - 1, (int)((_offset + ViewHeight) / RowHeight)));

    internal Rect RowRect(int index)
    {
        var r = new Rect(Inset, HeaderHeight + index * RowHeight - _offset, Math.Max(0, ListWidth - Inset * 2), RowHeight);
        r.Intersect(new Rect(0, HeaderHeight, ActualWidth, ViewHeight));
        return r;
    }

    internal void SetSelected(FileEntryItem item, bool selected)
    {
        if (selected) _selected.Add(item); else _selected.Remove(item);
        OnSelectionChanged();
    }

    internal void Activate(FileEntryItem item)
    {
        SelectedItem = item;
        ItemActivated?.Invoke(this, EventArgs.Empty);
    }
}
