using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Automation.Peers;
using System.Windows.Automation.Provider;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using MarGibFiles.Editing;
using MarGibFiles.Services;
using Brush = System.Windows.Media.Brush;
using FontFamily = System.Windows.Media.FontFamily;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using MouseEventArgs = System.Windows.Input.MouseEventArgs;
using Pen = System.Windows.Media.Pen;
using Point = System.Windows.Point;
using ScrollBar = System.Windows.Controls.Primitives.ScrollBar;
using Size = System.Windows.Size;

namespace MarGibFiles.Controls;

/// <summary>
/// Shows and edits a text with line numbers and colors. Only the rows on the screen are drawn, so the size of the
/// file does not matter. Letters stand in cells of equal width; Chinese signs and emoji take two of them.
/// </summary>
internal sealed partial class CodeView : FrameworkElement
{
    private const double BarSize = 12, MarkStrip = 12, Inset = 8;
    private const int LongestColored = 20_000, MostColored = 6_000_000;

    private readonly ScrollBar _bar = new() { Orientation = System.Windows.Controls.Orientation.Vertical, Focusable = false, Cursor = System.Windows.Input.Cursors.Arrow };
    private readonly ScrollBar _side = new() { Orientation = System.Windows.Controls.Orientation.Horizontal, Focusable = false, Cursor = System.Windows.Input.Cursors.Arrow };
    private readonly DrawingVisual _caret = new();
    private readonly DispatcherTimer _blink = new() { Interval = TimeSpan.FromMilliseconds(530) };
    private readonly DispatcherTimer _drag = new() { Interval = TimeSpan.FromMilliseconds(40) };
    private readonly Visual[] _children;

    private readonly GlyphTypeface _font;
    private readonly Typeface _typeface;
    private double _dip = 1, _cell = 8, _row = 18, _gutter;
    private double _wish = -1;
    private int _widest;

    public CodeView()
    {
        Focusable = true;
        FocusVisualStyle = null;
        ClipToBounds = true;
        Cursor = System.Windows.Input.Cursors.IBeam;
        (_typeface, _font) = FindFont();
        _children = new Visual[] { _caret, _bar, _side };
        foreach (var c in _children) AddVisualChild(c);
        AddLogicalChild(_bar);
        AddLogicalChild(_side);
        _bar.ValueChanged += (_, _) => { InvalidateVisual(); Scrolled?.Invoke(); };
        _side.ValueChanged += (_, _) => { InvalidateVisual(); Scrolled?.Invoke(); };
        _blink.Tick += (_, _) => _caret.Opacity = _caret.Opacity > 0 ? 0 : 1;
        _drag.Tick += (_, _) => DragTo(Mouse.GetPosition(this));
        Loaded += (_, _) => ThemeService.Changed += InvalidateVisual;
        Unloaded += (_, _) => { ThemeService.Changed -= InvalidateVisual; _blink.Stop(); };
    }

    /// <summary>The font of the Windows terminal, or the older one where it is missing.</summary>
    private static (Typeface, GlyphTypeface) FindFont()
    {
        foreach (string name in new[] { "Cascadia Mono", "Consolas", "Courier New" })
        {
            var face = new Typeface(new FontFamily(name), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            // Windows puts another font in place of a missing one without a word
            if (face.TryGetGlyphTypeface(out var font) && font.FamilyNames.Values.Any(f => f.StartsWith(name, StringComparison.OrdinalIgnoreCase))) return (face, font);
        }
        throw new NotSupportedException("No font with letters of equal width");
    }

    // ── What is shown ──

    private TextDocument _text = new();
    public TextDocument Document
    {
        get => _text;
        set
        {
            _text.Changed -= OnChanged;
            _text = value;
            _text.Changed += OnChanged;
            Indent = EditCommands.IndentOf(_text);
            long size = 0;
            for (int i = 0; i < _text.Count; i++) size += _text[i].Length;
            IsTooLargeForColors = size > MostColored;
            ForgetStates();
            ForgetRows();
            _bar.Value = _side.Value = 0;
            Moved?.Invoke();
        }
    }

    private Syntax? _language;
    public Syntax? Grammar { get => _language; set { _language = value; ForgetStates(); InvalidateVisual(); } }

    /// <summary>One step of indentation in this file.</summary>
    public string Indent { get; set; } = "    ";
    public bool IsTooLargeForColors { get; private set; }

    private bool _isReadOnly = true, _numbers = true, _colors = true, _wrap, _marks;
    public bool IsReadOnly { get => _isReadOnly; set { _isReadOnly = value; InvalidateVisual(); } }
    public bool ShowsNumbers { get => _numbers; set { _numbers = value; ForgetRows(); } }
    public bool ShowsColors { get => _colors; set { _colors = value; InvalidateVisual(); } }
    /// <summary>Spaces, tabs and ends of lines.</summary>
    public bool ShowsMarks { get => _marks; set { _marks = value; InvalidateVisual(); } }
    public bool Wraps
    {
        get => _wrap;
        set
        {
            int line = LineOf((int)(_bar.Value / _row)).Line;
            _wrap = value;
            _side.Value = 0;
            ForgetRows();
            UpdateLayout();
            _bar.Value = FirstRow(line) * _row;
        }
    }

    private double _size = 13;
    public double TextSize
    {
        get => _size;
        set
        {
            value = Math.Max(8, Math.Min(36, value));
            if (_size == value) return;
            int line = LineOf((int)(_bar.Value / _row)).Line;
            _size = value;
            ForgetRows();
            UpdateLayout();
            _bar.Value = FirstRow(line) * _row;
            TextSizeChanged?.Invoke();
        }
    }

    private IReadOnlyList<Hit> _hits = Array.Empty<Hit>();
    private int _hit = -1;
    /// <summary>What the search has found, in order, and the one that is chosen.</summary>
    public void ShowHits(IReadOnlyList<Hit> hits, int chosen) { _hits = hits; _hit = chosen; InvalidateVisual(); }

    private IReadOnlyList<Hit> _same = Array.Empty<Hit>();
    /// <summary>Other places where the selected word stands.</summary>
    public void ShowSame(IReadOnlyList<Hit> hits) { if (hits.Count + _same.Count > 0) { _same = hits; InvalidateVisual(); } }

    /// <summary>The caret or the selection is somewhere else.</summary>
    public event Action? Moved;
    public event Action? Edited;
    public event Action? TextSizeChanged;

    // ── A comparison ──

    /// <summary>Which numbers stand before the lines.</summary>
    public enum Side { Both, Before, After }

    private IReadOnlyList<Git.DiffLine>? _diff;
    private Side _diffSide;
    private int _diffDigits;

    /// <summary>Lines of two versions one under another with the numbers of both, or one side of them.</summary>
    /// <param name="isCut">There is more that is not shown.</param>
    public void ShowDiff(IReadOnlyList<Git.DiffLine> diff, Syntax? grammar, Side side = Side.Both, bool isCut = false)
    {
        (_diff, _diffSide, _chosenRows) = (diff, side, null);
        _diffDigits = Math.Max(3, diff.Count == 0 ? 0 : diff.Max(l => Math.Max(l.Old ?? 0, l.New ?? 0)).ToString(CultureInfo.InvariantCulture).Length);
        var lines = diff.Select(l => l.Text.TrimEnd('\r').Replace('\r', '\u240D'));
        Document = new TextDocument(string.Join("\n", lines) + (isCut ? "\n\u2026" : ""));
        Grammar = grammar;
    }

    private (int From, int To)? _chosenRows;
    /// <summary>The difference that is looked at has a line at its left side.</summary>
    public void ChooseRows(int from, int to) { _chosenRows = (from, to); InvalidateVisual(); }

    private IReadOnlyList<(int From, int To, string Color)> _bands = Array.Empty<(int, int, string)>();
    private int _band = -1;

    /// <summary>Colored parts of the text, such as places with a conflict. The chosen one is stronger than the others.</summary>
    public void ShowBands(IReadOnlyList<(int From, int To, string Color)> bands, int chosen) { (_bands, _band) = (bands, chosen); InvalidateVisual(); }

    private void DrawBand(DrawingContext dc, int line, double y, double width)
    {
        for (int i = 0; i < _bands.Count; i++)
        {
            var (from, to, color) = _bands[i];
            if (line < from || line >= to) continue;
            dc.PushOpacity(i == _band ? 0.24 : 0.1);
            dc.DrawRectangle(Theme(color), null, new Rect(0, y, width, _row));
            dc.Pop();
            dc.DrawRectangle(Theme(color), null, new Rect(0, y, 3, _row));
        }
    }

    /// <summary>Lines that are not shown were clicked.</summary>
    public event Action<Git.DiffLine>? GapClicked;

    // Boxes before the parts that can be chosen

    private const double BoxRoom = 22;
    private bool _hasBoxes;
    private IReadOnlyDictionary<int, bool>? _boxes;

    /// <summary>Leaves room for the boxes, also as long as there are none, so that the text does not move.</summary>
    public bool HasBoxes { get => _hasBoxes; set { _hasBoxes = value; ForgetRows(); } }

    /// <summary>The lines that have a box, and whether it is on.</summary>
    public void ShowBoxes(IReadOnlyDictionary<int, bool>? boxes) { _boxes = boxes; InvalidateVisual(); }

    /// <summary>A box was clicked, or Space was pressed in some line.</summary>
    public event Action<int>? BoxWanted;

    private bool IsBoxAt(Point at) => _boxes != null && at.X < BoxRoom + Inset / 2 && at.Y + _bar.Value < RowCount * _row && _boxes.ContainsKey(PlaceAt(at).Line);

    /// <summary>For two views that move together.</summary>
    public event Action? Scrolled;
    public (double Down, double Across) Scroll
    {
        get => (_bar.Value, _side.Value);
        set { if (_bar.Value != value.Down) _bar.Value = value.Down; if (_side.Value != value.Across) _side.Value = value.Across; }
    }

    /// <summary>Puts a line in the upper part of the view.</summary>
    public void ScrollTo(int line)
    {
        UpdateLayout();
        double top = FirstRow(line) * _row;
        if (top < _bar.Value + _row || top > _bar.Value + ViewHeight * 0.7) _bar.Value = top - ViewHeight * 0.25;
    }

    private Git.DiffLine? DiffAt(int line) => _diff != null && line < _diff.Count ? _diff[line] : null;

    private void DrawDiffGutter(DrawingContext dc, int line, double y, double width)
    {
        if (DiffAt(line) is not { } l) return;
        if (l.Kind == Git.LineKind.Gap)
        {
            dc.DrawRectangle(Theme("BgAltRow"), null, new Rect(0, y, width, _row));
            var next = DiffAt(line + 1);
            string words = l.Hidden != null ? LocalizationService.T("Show {0} unchanged lines", l.Hidden.Count) : LocalizationService.T("line {0}|Git", next?.New ?? next?.Old ?? 0);
            var text = new FormattedText("\u22EF  " + words, LocalizationService.Culture, System.Windows.FlowDirection.LeftToRight, new Typeface(ProgramFonts.Text, FontStyles.Normal, FontWeights.Normal, FontStretches.Normal), _size - 1, Theme("TextSecondary"), _dip);
            dc.DrawText(text, new Point(_gutter, y + (_row - text.Height) / 2));
            return;
        }
        string? fill = l.Kind switch { Git.LineKind.Added => "DiffAddedBg", Git.LineKind.Removed => "DiffRemovedBg", Git.LineKind.None => "BgAltRow", _ => null };
        if (fill != null) dc.DrawRectangle(Theme(fill), null, new Rect(0, y, width, _row));
        if (_chosenRows is var (first, last) && line >= first && line < last) dc.DrawRectangle(Theme("AccentBlue"), null, new Rect(0, y, 3, _row));
        if (_boxes != null && _boxes.TryGetValue(line, out bool isOn)) GitRow.DrawBox(dc, isOn, 4, y + _row / 2, Theme(isOn ? "ButtonBg" : "BorderControl"), Theme("ButtonText"));
        double digits = _diffDigits * _cell, at = Inset + digits + (_hasBoxes ? BoxRoom : 0);
        foreach (int? number in _diffSide switch { Side.Before => new[] { l.Old }, Side.After => new[] { l.New }, _ => new[] { l.Old, l.New } })
        {
            if (number is { } n) DrawPlain(dc, n.ToString(CultureInfo.InvariantCulture), at - _cell, y, Theme("TextSecondary"), true);
            at += Inset + digits;
        }
        if (l.Kind is Git.LineKind.Added or Git.LineKind.Removed) DrawPlain(dc, l.Kind == Git.LineKind.Added ? "+" : "-", at - digits, y, Theme(l.Kind == Git.LineKind.Added ? "AccentGreen" : "AccentRed"), false);
    }

    /// <summary>What a screen reader says: the sign of every line goes first.</summary>
    private string DiffText => string.Join("\r\n", _diff!.Select((l, i) => (_boxes != null && _boxes.TryGetValue(i, out bool isOn) ? $"[{LocalizationService.T(isOn ? "chosen|Git" : "not chosen|Git")}] " : "") + (l.Kind switch { Git.LineKind.Added => "+ ", Git.LineKind.Removed => "- ", _ => "" }) + (l.Hidden != null ? LocalizationService.T("Show {0} unchanged lines", l.Hidden.Count) : l.Text)));

    // ── Cells ──

    private static bool IsWide(char c) => c >= 0x1100 && (c <= 0x115F || (c >= 0x2E80 && c <= 0xA4CF) || (c >= 0xAC00 && c <= 0xD7A3) || (c >= 0xF900 && c <= 0xFAFF) || (c >= 0xFE30 && c <= 0xFE6F) || (c >= 0xFF00 && c <= 0xFF60) || (c >= 0xFFE0 && c <= 0xFFE6) || char.IsHighSurrogate(c));

    private static int CellsOf(string s, int i, int cells)
    {
        char c = s[i];
        if (c == '\t') return TextTools.TabWidth - cells % TextTools.TabWidth;
        if (c < 0x300) return 1;
        if (char.IsLowSurrogate(c) || TextDocument.IsAttached(s, i)) return 0;
        return IsWide(c) ? 2 : 1;
    }

    private static int CellsBefore(string s, int from, int column)
    {
        int cells = 0;
        for (int i = from; i < column; i++) cells += CellsOf(s, i, cells);
        return cells;
    }

    /// <summary>The place between two letters that is nearest to a number of cells.</summary>
    private static int ColumnAt(string s, int from, int to, double wanted)
    {
        int cells = 0, i = from;
        while (i < to)
        {
            int next = i + 1, w = CellsOf(s, i, cells);
            while (next < to && CellsOf(s, next, cells + w) == 0) next++;
            if (cells + w / 2.0 > wanted) break;
            cells += w;
            i = next;
        }
        return i;
    }

    // ── Rows: a line takes several of them when it is wrapped ──

    private int[]? _starts; // first row of each line, and the number of all rows at the end; null when a line is a row
    private int _perRow = 80;
    private bool _areRowsKnown;

    private void ForgetRows() { _areRowsKnown = false; _wish = -1; InvalidateMeasure(); InvalidateVisual(); }

    private void Measure(double width)
    {
        _dip = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        _cell = Math.Max(1, Math.Round(_font.AdvanceWidths[_font.CharacterToGlyphMap['0']] * _size * _dip)) / _dip;
        _row = Math.Ceiling(_font.Height * _size * 1.18 * _dip) / _dip;
        _gutter = _diff != null ? _diffSide == Side.Both ? (_diffDigits * 2 + 2) * _cell + Inset * 3 : (_diffDigits + 2) * _cell + Inset * 2 : _numbers ? (Math.Max(3, _text.Count.ToString(CultureInfo.InvariantCulture).Length) + 1) * _cell + Inset * 2 : Inset;
        if (_diff != null && _hasBoxes) _gutter += BoxRoom;
        _gutter += PeopleWidth;
        int perRow = Math.Max(10, (int)((width - _gutter - BarSize - Inset) / _cell));
        if (_areRowsKnown && (!_wrap || perRow == _perRow)) return;
        _perRow = perRow;
        _areRowsKnown = true;
        if (_wrap)
        {
            _starts = new int[_text.Count + 1];
            for (int i = 0; i < _text.Count; i++) _starts[i + 1] = _starts[i] + RowsOf(_text[i]);
        }
        else
        {
            _starts = null;
            _widest = 0;
            for (int i = 0; i < _text.Count; i++) if (_text[i].Length * TextTools.TabWidth > _widest) _widest = Math.Max(_widest, CellsBefore(_text[i], 0, _text[i].Length));
        }
    }

    private int RowsOf(string s) => s.Length * 2 <= _perRow && s.IndexOf('\t') < 0 ? 1 : Breaks(s).Count + 1;

    /// <summary>The columns at which the second and later rows of a wrapped line begin.</summary>
    private List<int> Breaks(string s)
    {
        var breaks = new List<int>();
        int cells = 0, last = 0, good = 0;
        for (int i = 0; i < s.Length; i++)
        {
            int w = CellsOf(s, i, cells);
            if (cells + w > _perRow && i > last && s[i] != ' ') // a space at the end may stick out
            {
                int at = good > last ? good : i;
                breaks.Add(at);
                last = at;
                cells = CellsBefore(s, at, i);
                w = CellsOf(s, i, cells);
            }
            cells += w;
            // After a space or a sign a line may be broken, before an accent it may not
            if (!TextDocument.IsWord(s[i]) && i + 1 < s.Length && s[i + 1] != ' ' && CellsOf(s, i + 1, cells) > 0) good = i + 1;
        }
        return breaks;
    }

    private int RowCount => _starts?[_text.Count] ?? _text.Count;
    private int FirstRow(int line) => _starts == null ? line : _starts[Math.Min(line, _starts.Length - 1)];

    private (int Line, int Part) LineOf(int row)
    {
        row = Math.Max(0, Math.Min(RowCount - 1, row));
        if (_starts == null) return (row, 0);
        int i = Array.BinarySearch(_starts, row);
        if (i < 0) i = ~i - 1;
        return (i, row - _starts[i]);
    }

    private (int From, int To) PartOf(int line, int part)
    {
        string s = _text[line];
        if (_starts == null || _starts[line + 1] - _starts[line] == 1) return (0, s.Length);
        var b = Breaks(s);
        return (part == 0 ? 0 : b[part - 1], part < b.Count ? b[part] : s.Length);
    }

    private (int Row, int From) RowOf(Place p)
    {
        int row = FirstRow(p.Line);
        if (_starts == null || _starts[p.Line + 1] - _starts[p.Line] == 1) return (row, 0);
        int from = 0;
        foreach (int b in Breaks(_text[p.Line])) { if (b > p.Column) break; row++; from = b; }
        return (row, from);
    }

    private double XOf(int cells) => _gutter + cells * _cell - _side.Value;

    private Place PlaceAt(Point at)
    {
        int row = (int)Math.Floor((at.Y + _bar.Value) / _row);
        if (row < 0) return new Place(0, 0);
        if (row >= RowCount) return _text.End;
        var (line, part) = LineOf(row);
        var (from, to) = PartOf(line, part);
        int column = ColumnAt(_text[line], from, to, (at.X - _gutter + _side.Value) / _cell);
        if (column == to && to < _text[line].Length) column = _text.Previous(new Place(line, to)).Column; // the end of a wrapped row belongs to the next one
        return new Place(line, column);
    }

    // ── Layout ──

    protected override int VisualChildrenCount => _children.Length;
    protected override Visual GetVisualChild(int index) => _children[index];

    protected override Size MeasureOverride(Size available)
    {
        _bar.Measure(available);
        _side.Measure(available);
        return new Size(double.IsInfinity(available.Width) ? 400 : available.Width, double.IsInfinity(available.Height) ? 300 : available.Height);
    }

    protected override Size ArrangeOverride(Size size)
    {
        Measure(size.Width);
        double across = _wrap ? 0 : Math.Max(0, _gutter + (_widest + 2) * _cell + BarSize - size.Width);
        double height = Math.Max(0, size.Height - (across > 0 ? BarSize : 0));
        // The last line can be pulled up, so that there is always some space under it
        double down = Math.Max(0, Math.Ceiling(RowCount * _row + Math.Min(height / 3, _row * 4) - height));
        if (RowCount * _row <= height) down = 0;
        (_bar.Maximum, _bar.ViewportSize, _bar.LargeChange, _bar.SmallChange) = (down, height, Math.Max(_row, height - _row), _row * 3);
        (_side.Maximum, _side.ViewportSize, _side.LargeChange, _side.SmallChange) = (across, size.Width, size.Width / 2, _cell * 4);
        _bar.Visibility = down > 0 ? Visibility.Visible : Visibility.Hidden;
        _side.Visibility = across > 0 ? Visibility.Visible : Visibility.Hidden;
        _bar.Arrange(new Rect(Math.Max(0, size.Width - BarSize), 0, BarSize, height));
        _side.Arrange(new Rect(0, height, Math.Max(0, size.Width - BarSize), BarSize));
        return size;
    }

    protected override void OnDpiChanged(DpiScale oldDpi, DpiScale newDpi) { base.OnDpiChanged(oldDpi, newDpi); ForgetRows(); }

    private double ViewHeight => Math.Max(_row, ActualHeight - (_side.Visibility == Visibility.Visible ? BarSize : 0));

    /// <summary>Scrolls so that the caret can be seen.</summary>
    public void ShowCaret(bool inMiddle = false)
    {
        if (ActualHeight < 1) return;
        UpdateLayout();
        var (row, from) = RowOf(_text.Caret);
        double top = row * _row, x = CellsBefore(_text[_text.Caret.Line], from, _text.Caret.Column) * _cell;
        if (top < _bar.Value || top + _row > _bar.Value + ViewHeight)
            _bar.Value = inMiddle ? top - ViewHeight * 0.4 : top < _bar.Value ? top : top + _row - ViewHeight;
        double room = ActualWidth - _gutter - BarSize - _cell * 2;
        if (x < _side.Value) _side.Value = Math.Max(0, x - _cell * 8);
        else if (x > _side.Value + room) _side.Value = x - room + _cell * 8;
        InvalidateVisual();
    }

    // ── Changes of the text ──

    private void OnChanged(int first, int removed, int added)
    {
        _pieces.Clear();
        _hits = _same = Array.Empty<Hit>();
        _hit = -1;
        ChangeStates(first, removed, added);
        if (_areRowsKnown && removed == 1 && added == 1 && _starts == null) _widest = Math.Max(_widest, CellsBefore(_text[first], 0, _text[first].Length));
        else if (_areRowsKnown && _printed != null && _starts == null)
            // An output only grows, and is long
            for (int i = first; i < first + added; i++) _widest = Math.Max(_widest, CellsBefore(_text[i], 0, _text[i].Length));
        else if (_areRowsKnown && _starts != null && removed == added && added < 50)
        {
            // Typing in a wrapped text moves only the rows below
            int shift = 0;
            var rows = new int[added];
            for (int i = 0; i < added; i++) { rows[i] = RowsOf(_text[first + i]); }
            int next = _starts[first + added];
            for (int i = 0; i < added; i++) _starts[first + i + 1] = _starts[first + i] + rows[i];
            shift = _starts[first + added] - next;
            if (shift != 0) for (int i = first + added + 1; i < _starts.Length; i++) _starts[i] += shift;
        }
        else _areRowsKnown = false;
        InvalidateArrange();
        InvalidateVisual();
        if (!_isTold) { _isTold = true; Dispatcher.BeginInvoke(DispatcherPriority.Input, new Action(() => { _isTold = false; Edited?.Invoke(); })); }
    }
    private bool _isTold;

    // ── Colors ──

    private readonly List<SyntaxState?> _before = new() { null }; // what is open before each line, as far as it is known
    private readonly Dictionary<int, List<Piece>> _pieces = new();
    private bool _isCatchingUp;

    private bool IsColored => _colors && _language != null && !IsTooLargeForColors;

    private void ForgetStates()
    {
        _before.Clear();
        _before.Add(null);
        _pieces.Clear();
    }

    private void ChangeStates(int first, int removed, int added)
    {
        if (first >= _before.Count - 1) return;
        if (first + removed >= _before.Count) { _before.RemoveRange(first + 1, _before.Count - first - 1); return; }
        var old = _before[first + removed];
        if (removed > added) _before.RemoveRange(first + 1, removed - added);
        else if (added > removed) _before.InsertRange(first + 1, new SyntaxState?[added - removed]);
        if (_language == null) return;
        // Lines are read again until what is open at their end is the same as before the change
        for (int i = first; i < _before.Count - 1; i++)
        {
            var after = StateAfter(i);
            bool isSame = i >= first + added - 1 && Equals(after, i == first + added - 1 ? old : _before[i + 1]);
            _before[i + 1] = after;
            if (isSame) return;
            if (i - first > 3000) { _before.RemoveRange(i + 2, _before.Count - i - 2); return; }
        }
    }

    private SyntaxState? StateAfter(int line)
    {
        if (_text[line].Length > LongestColored) return null;
        if (DiffAt(line) is { Kind: Git.LineKind.Gap } gap)
        {
            // A comment can begin in the lines that are not shown
            var state = _before[line];
            foreach (string hidden in gap.Hidden ?? new()) if (hidden.Length <= LongestColored) _language!.Scan(hidden, state, out state);
            return gap.Hidden == null ? null : state;
        }
        if (_diffSide != Side.Both && DiffAt(line)?.Kind == Git.LineKind.None) return _before[line];
        _language!.Scan(_text[line], _before[line], out var after);
        return after;
    }

    private List<Piece>? PiecesOf(int line)
    {
        if (_pieces.TryGetValue(line, out var known)) return known;
        if (line >= _before.Count || _text[line].Length > LongestColored) return null;
        return _pieces[line] = _language!.Scan(_text[line], _before[line], out _);
    }

    /// <summary>Reads on to a line, but only as long as nobody notices; the rest follows while the program waits.</summary>
    private void CatchUp(int line)
    {
        line = Math.Min(line, _text.Count - 1);
        if (_before.Count > line) return;
        int start = Environment.TickCount;
        while (_before.Count <= line && Environment.TickCount - start < 25) for (int i = 0; i < 100 && _before.Count <= line; i++) _before.Add(StateAfter(_before.Count - 1));
        if (_before.Count > line || _isCatchingUp) return;
        _isCatchingUp = true;
        Dispatcher.BeginInvoke(DispatcherPriority.Background, new Action(() => { _isCatchingUp = false; InvalidateVisual(); }));
    }

    /// <summary>False in strings and comments.</summary>
    private bool IsCode(Place p)
    {
        if (!IsColored || p.Line >= _before.Count) return true;
        foreach (var piece in PiecesOf(p.Line) ?? new())
            if (piece.Start <= p.Column && p.Column < piece.Start + piece.Length) return piece.Role is not (Role.String or Role.Comment);
        return true;
    }

    // ── Drawing ──

    private readonly Dictionary<string, Brush> _brushes = new();
    private Brush Theme(string key) => _brushes.TryGetValue(key, out var b) ? b : _brushes[key] = (Brush)FindResource(key);
    private Pen Line(string key, double width) { var p = new Pen(Theme(key), width); if (p.CanFreeze) p.Freeze(); return p; }

    private static string ColorOf(Role role) => role switch
    {
        Role.Comment => "TextSecondary", Role.Keyword => "SyntaxKeyword", Role.String => "SyntaxString", Role.Number => "SyntaxNumber",
        Role.Type => "SyntaxType", Role.Function => "SyntaxFunction", Role.Error => "SyntaxError", _ => "TextPrimary"
    };

    protected override void OnRender(DrawingContext dc)
    {
        _brushes.Clear();
        double width = ActualWidth, height = ViewHeight;
        dc.DrawRectangle(Theme("BgPrimary"), null, new Rect(0, 0, width, ActualHeight));
        if (!_areRowsKnown) return;
        int first = (int)(_bar.Value / _row), last = Math.Min(RowCount - 1, (int)((_bar.Value + height) / _row));
        if (IsColored) CatchUp(LineOf(last).Line);
        var pair = _text.HasSelection ? null : EditCommands.MatchingBracket(_text, _text.Caret, IsCode);
        var (caretRow, caretFrom) = RowOf(_text.Caret);

        dc.PushClip(new RectangleGeometry(new Rect(0, 0, width, height)));
        var (line, part) = LineOf(first);
        for (int row = first; row <= last; row++)
        {
            double y = Math.Round((row * _row - _bar.Value) * _dip) / _dip;
            if (_diff != null) DrawDiffGutter(dc, line, y, width);
            else if (line == _text.Caret.Line && !_text.HasSelection && _printed == null) dc.DrawRectangle(Theme("BgAltRow"), null, new Rect(0, y, width, _row));
            if (_bands.Count > 0) DrawBand(dc, line, y, width);
            var (from, to) = PartOf(line, part);
            dc.PushClip(new RectangleGeometry(new Rect(_gutter - 2, 0, Math.Max(0, width - _gutter + 2), height)));
            DrawRow(dc, line, from, to, y, pair);
            dc.Pop();
            if (_people != null && _diff == null && (part == 0 || row == first)) DrawPerson(dc, line, row == first, y);
            if (_numbers && part == 0 && _diff == null)
                DrawPlain(dc, (line + 1).ToString(CultureInfo.InvariantCulture), _gutter - Inset * 2 - _cell, y, Theme(line == _text.Caret.Line ? "TextPrimary" : "TextSecondary"), true);
            part++;
            if (row + 1 >= FirstRow(line + 1)) { line++; part = 0; }
        }
        if (_numbers && _diff == null) dc.DrawRectangle(Theme("BorderSubtle"), null, new Rect(_gutter - Inset, 0, 1 / _dip, height));
        dc.Pop();
        DrawStrip(dc, width, height);
        DrawCaret(caretRow, caretFrom);
    }

    private void DrawRow(DrawingContext dc, int line, int from, int to, double y, (Place A, Place B)? pair)
    {
        string s = _text[line];
        // Backgrounds: other places of the word, hits, the selection
        var marks = DiffAt(line)?.Marks;
        if (marks != null) foreach (var (at, length) in marks) Band(at, at + length, DiffAt(line)!.Kind == Git.LineKind.Added ? "DiffAddedWordBg" : "DiffRemovedWordBg", null);
        int h = FirstHit(_same, line, from);
        for (; h < _same.Count && _same[h].Line == line && _same[h].Column < to; h++) Band(_same[h].Column, _same[h].Column + _same[h].Length, "SelectionIdleBg", null);
        int firstHit = FirstHit(_hits, line, from);
        for (h = firstHit; h < _hits.Count && _hits[h].Line == line && _hits[h].Column < to; h++) Band(_hits[h].Column, _hits[h].Column + _hits[h].Length, _diff != null ? "FoundBg" : "CmpDiffBg", h != _hit ? null : _diff != null ? "AccentBlue" : "AccentAmber");
        int left = -1, right = -1;
        if (_text.HasSelection && line >= _text.From.Line && line <= _text.To.Line)
        {
            left = line == _text.From.Line ? _text.From.Column : 0;
            right = line == _text.To.Line ? _text.To.Column : s.Length;
            Band(left, right, "SelectionBg", null, line < _text.To.Line && to == s.Length);
        }
        if (pair != null)
            foreach (var p in new[] { pair.Value.A, pair.Value.B })
                if (p.Line == line && p.Column >= from && p.Column < to) Band(p.Column, p.Column + 1, null, "AccentBlue");

        // Letters, in runs of one color
        var pieces = IsColored ? PiecesOf(line) : null;
        var looks = _printed != null && line < _printed.Count ? _printed[line].Looks : null;
        if (looks != null)
            for (int l = 0; l < looks.Length; l++)
                if (looks[l].Look.IsReversed) Band(looks[l].Start, l + 1 < looks.Length ? looks[l + 1].Start : s.Length, ColorOf(looks[l].Look), null);
        int piece = 0, hit = firstHit, cells = 0, start = from, startCells = 0, look = -1;
        Brush? now = null;
        bool isBold = false;
        double end = ActualWidth - _gutter + _side.Value;
        for (int i = from; i < to; i++)
        {
            Brush brush;
            while (looks != null && look + 1 < looks.Length && looks[look + 1].Start <= i) look++;
            var style = look >= 0 ? looks![look].Look : default;
            while (pieces != null && piece < pieces.Count && pieces[piece].Start + pieces[piece].Length <= i) piece++;
            while (hit < _hits.Count && _hits[hit].Line == line && _hits[hit].Column + _hits[hit].Length <= i) hit++;
            if (i >= left && i < right) brush = Theme("SelectionText");
            else if (hit < _hits.Count && _hits[hit].Line == line && _hits[hit].Column <= i) brush = Theme("TextPrimary");
            else if (marks != null && marks.Exists(m => m.Start <= i && i < m.Start + m.Length)) brush = Theme("TextPrimary");
            else if (looks != null) brush = Theme(style.IsReversed ? "BgPrimary" : ColorOf(style));
            else brush = Theme(pieces != null && piece < pieces.Count && pieces[piece].Start <= i ? ColorOf(pieces[piece].Role) : "TextPrimary");
            if (!ReferenceEquals(brush, now) || style.IsBold != isBold)
            {
                if (now != null) DrawRun(dc, s, start, i, startCells, y, now, isBold);
                (now, start, startCells, isBold) = (brush, i, cells, style.IsBold);
            }
            cells += CellsOf(s, i, cells);
            if (cells * _cell > end) { to = i + 1; break; }
        }
        if (now != null) DrawRun(dc, s, start, to, startCells, y, now, isBold);
        if (_marks) DrawMarks(dc, line, from, to, y);

        void Band(int a, int b, string? fill, string? frame, bool takesEnd = false)
        {
            a = Math.Max(a, from);
            b = Math.Min(b, to);
            if (a > b || (a == b && !takesEnd)) return;
            int x = CellsBefore(s, from, a);
            var r = new Rect(XOf(x), y, (CellsBetween(s, from, a, b, x) + (takesEnd ? 0.6 : 0)) * _cell, _row);
            if (frame != null) r.Inflate(-0.5, -0.5);
            if (r.Width > 0) dc.DrawRoundedRectangle(fill == null ? null : Theme(fill), frame == null ? null : Line(frame, 1.2), r, 2, 2);
        }
    }

    private static int CellsBetween(string s, int from, int a, int b, int before)
    {
        int cells = before;
        for (int i = a; i < b; i++) cells += CellsOf(s, i, cells);
        return cells - before;
    }

    private static int FirstHit(IReadOnlyList<Hit> hits, int line, int column)
    {
        int low = 0, high = hits.Count;
        while (low < high)
        {
            int middle = (low + high) / 2;
            if (hits[middle].Line < line || (hits[middle].Line == line && hits[middle].Column + hits[middle].Length <= column)) low = middle + 1; else high = middle;
        }
        return low;
    }

    /// <summary>Letters of one color. Those that the font does not have are drawn by the slower way of Windows, each in its cells.</summary>
    private void DrawRun(DrawingContext dc, string s, int from, int to, int cells, double y, Brush brush, bool isBold = false)
    {
        var font = isBold ? Bold : _font;
        var glyphs = new List<ushort>();
        var widths = new List<double>();
        int start = cells;
        double hidden = _side.Value - _cell * 4;
        void Flush()
        {
            if (glyphs.Count > 0)
            {
                var origin = new Point(Snap(XOf(start)), Snap(y + (_row - _font.Height * _size) / 2 + _font.Baseline * _size));
                dc.DrawGlyphRun(brush, new GlyphRun(font, 0, false, _size, (float)_dip, glyphs, origin, widths, null, null, null, null, null, null));
                glyphs = new List<ushort>();
                widths = new List<double>();
            }
            start = cells;
        }
        for (int i = from; i < to;)
        {
            int w = CellsOf(s, i, cells);
            if ((cells + w) * _cell < hidden) { cells += w; i++; start = cells; continue; }
            if (s[i] is ' ' or '\t') { Flush(); cells += w; i++; start = cells; continue; }
            bool isAlone = i + 1 >= s.Length || s[i + 1] < 0x300 || CellsOf(s, i + 1, cells + w) > 0;
            if (w == 1 && isAlone && _font.CharacterToGlyphMap.TryGetValue(s[i], out ushort glyph))
            {
                glyphs.Add(glyph);
                widths.Add(_cell);
                cells++;
                i++;
                continue;
            }
            Flush();
            int next = i + 1;
            while (next < to && CellsOf(s, next, cells + w) == 0) next++;
            string sign = char.IsControl(s[i]) ? ((char)(0x2400 + (s[i] < ' ' ? s[i] : 0x21))).ToString() : s.Substring(i, next - i);
            var text = new FormattedText(sign, LocalizationService.Culture, System.Windows.FlowDirection.LeftToRight, _typeface, _size, brush, _dip);
            dc.DrawText(text, new Point(XOf(cells) + Math.Max(0, (Math.Max(1, w) * _cell - text.Width) / 2), Snap(y + (_row - text.Height) / 2)));
            cells += w;
            i = next;
            start = cells;
        }
        Flush();
    }

    private double Snap(double v) => Math.Round(v * _dip) / _dip;

    private void DrawPlain(DrawingContext dc, string text, double x, double y, Brush brush, bool toRight)
    {
        var glyphs = text.Select(c => _font.CharacterToGlyphMap.TryGetValue(c, out ushort g) ? g : (ushort)0).ToArray();
        if (toRight) x -= (glyphs.Length - 1) * _cell;
        var origin = new Point(Snap(x), Snap(y + (_row - _font.Height * _size) / 2 + _font.Baseline * _size));
        dc.DrawGlyphRun(brush, new GlyphRun(_font, 0, false, _size, (float)_dip, glyphs, origin, Enumerable.Repeat(_cell, glyphs.Length).ToArray(), null, null, null, null, null, null));
    }

    private void DrawMarks(DrawingContext dc, int line, int from, int to, double y)
    {
        string s = _text[line];
        var brush = Theme("TextSecondary");
        var pen = Line("TextSecondary", 1);
        double middle = Snap(y + _row / 2);
        int cells = 0;
        dc.PushOpacity(0.6);
        for (int i = from; i < to; i++)
        {
            int w = CellsOf(s, i, cells);
            double x = XOf(cells);
            if (x > ActualWidth) break;
            if (x > _gutter - _cell && s[i] == ' ') dc.DrawEllipse(brush, null, new Point(x + _cell / 2, middle), 1.1, 1.1);
            else if (x > _gutter - _cell * 4 && s[i] == '\t')
            {
                double right = x + w * _cell - 3;
                dc.DrawLine(pen, new Point(x + 2, middle), new Point(right, middle));
                dc.DrawLine(pen, new Point(right - 3, middle - 3), new Point(right, middle));
                dc.DrawLine(pen, new Point(right - 3, middle + 3), new Point(right, middle));
            }
            cells += w;
        }
        if (to == s.Length && line < _text.Count - 1 && XOf(cells) is var e && e < ActualWidth)
        {
            // The sign of the Enter key
            dc.DrawLine(pen, new Point(e + _cell, middle - 4), new Point(e + _cell, middle + 1));
            dc.DrawLine(pen, new Point(e + _cell, middle + 1), new Point(e + 2, middle + 1));
            dc.DrawLine(pen, new Point(e + 2, middle + 1), new Point(e + 5, middle - 2));
            dc.DrawLine(pen, new Point(e + 2, middle + 1), new Point(e + 5, middle + 4));
        }
        dc.Pop();
    }

    /// <summary>Hits of the search next to the scroll bar.</summary>
    private void DrawStrip(DrawingContext dc, double width, double height)
    {
        double all = Math.Max(height, RowCount * _row);
        if (_diff != null)
            for (int i = 0; i < _diff.Count; i++)
            {
                if (_diff[i].Kind is not (Git.LineKind.Added or Git.LineKind.Removed)) continue;
                int end = i + 1;
                while (end < _diff.Count && _diff[end].Kind == _diff[i].Kind) end++;
                double y = Math.Round(FirstRow(i) * _row / all * (height - 4));
                dc.DrawRectangle(Theme(_diff[i].Kind == Git.LineKind.Added ? "AccentGreen" : "AccentRed"), null, new Rect(width - 4, y, 4, Math.Max(3, (end - i) * _row / all * height)));
                i = end - 1;
            }
        if (_hits.Count == 0 && _same.Count == 0) return;
        void Ticks(IReadOnlyList<Hit> hits, string color)
        {
            double before = -9;
            foreach (var h in hits)
            {
                double y = Math.Round(FirstRow(h.Line) * _row / all * (height - 4));
                if (y < before + 3) continue;
                before = y;
                dc.DrawRectangle(Theme(color), null, new Rect(width - MarkStrip + 1, y, MarkStrip - 2, 2));
            }
        }
        if (_hits.Count > 0) Ticks(_hits, "AccentAmber"); else Ticks(_same, "AccentBlue");
    }

    private void DrawCaret(int row, int from)
    {
        using var dc = _caret.RenderOpen();
        if (!IsKeyboardFocused) return;
        double x = Snap(XOf(CellsBefore(_text[_text.Caret.Line], from, _text.Caret.Column))), y = row * _row - _bar.Value;
        if (x < _gutter - 2 || y + _row > ViewHeight + _row || y < -_row) return;
        dc.PushClip(new RectangleGeometry(new Rect(0, 0, ActualWidth, ViewHeight)));
        dc.DrawRectangle(Theme("AccentBlue"), null, new Rect(x, Snap(y + 1), Math.Max(1, Math.Round(1.6 * _dip) / _dip), _row - 2));
        dc.Pop();
    }

    private void RestartBlinking() { _caret.Opacity = 1; _blink.Stop(); if (IsKeyboardFocused) _blink.Start(); }

    protected override void OnGotKeyboardFocus(KeyboardFocusChangedEventArgs e) { base.OnGotKeyboardFocus(e); RestartBlinking(); InvalidateVisual(); }
    protected override void OnLostKeyboardFocus(KeyboardFocusChangedEventArgs e) { base.OnLostKeyboardFocus(e); _blink.Stop(); InvalidateVisual(); }

    // ── Moving ──

    /// <summary>After anything that moves the caret.</summary>
    public void Settle(bool keepsWish = false, bool inMiddle = false)
    {
        if (!keepsWish) _wish = -1;
        RestartBlinking();
        ShowCaret(inMiddle);
        Moved?.Invoke();
    }

    private void Go(Place to, bool extends, bool keepsWish = false)
    {
        if (extends) _text.Select(_text.Anchor, to); else _text.MoveTo(to);
        Settle(keepsWish);
    }

    private void GoRows(int by, bool extends)
    {
        UpdateLayout();
        var (row, from) = RowOf(_text.Caret);
        if (_wish < 0) _wish = CellsBefore(_text[_text.Caret.Line], from, _text.Caret.Column);
        int to = row + by;
        if (to < 0) { Go(new Place(0, 0), extends, true); return; }
        if (to >= RowCount) { Go(_text.End, extends, true); return; }
        var (line, part) = LineOf(to);
        var (a, b) = PartOf(line, part);
        int column = ColumnAt(_text[line], a, b, _wish);
        if (column == b && b < _text[line].Length) column = _text.Previous(new Place(line, b)).Column;
        Go(new Place(line, column), extends, true);
    }

    // ── Keys ──

    private bool Edit(Action change)
    {
        if (_isReadOnly) return false;
        change();
        Settle();
        return true;
    }

    /// <summary>For commands of the menus: the same as pressing their keys.</summary>
    public void Do(Action<TextDocument> change) => Edit(() => change(_text));

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.Handled) return;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        var mods = Keyboard.Modifiers;
        bool shift = mods.HasFlag(ModifierKeys.Shift), ctrl = mods.HasFlag(ModifierKeys.Control), alt = mods.HasFlag(ModifierKeys.Alt);
        if (ctrl && alt) return; // AltGr writes letters
        if (_boxes?.Count > 0 && key == Key.Space && mods == ModifierKeys.None) { e.Handled = true; BoxWanted?.Invoke(_text.Caret.Line); return; }
        e.Handled = alt ? AltKey(key) : ctrl ? CtrlKey(key, shift) : PlainKey(key, shift);
    }

    private bool AltKey(Key key)
    {
        if (key is Key.Up or Key.Down) return Edit(() => EditCommands.MoveLines(_text, key == Key.Up ? -1 : 1));
        return false;
    }

    private bool PlainKey(Key key, bool shift)
    {
        var c = _text.Caret;
        switch (key)
        {
            case Key.Left: Go(_text.HasSelection && !shift ? _text.From : _text.Previous(c), shift); return true;
            case Key.Right: Go(_text.HasSelection && !shift ? _text.To : _text.Next(c), shift); return true;
            case Key.Up: GoRows(-1, shift); return true;
            case Key.Down: GoRows(1, shift); return true;
            case Key.PageUp: Page(-1, shift); return true;
            case Key.PageDown: Page(1, shift); return true;
            case Key.Home:
                string s = _text[c.Line];
                int lead = s.Length - s.TrimStart().Length;
                Go(new Place(c.Line, c.Column == lead ? 0 : lead), shift);
                return true;
            case Key.End: Go(new Place(c.Line, _text[c.Line].Length), shift); return true;
            case Key.Back: return Edit(() => { if (_text.HasSelection) _text.ReplaceSelection(""); else _text.Replace(BackFrom(c), c, "", 'b'); });
            case Key.Delete:
                if (shift) { Cut(); return !_isReadOnly; }
                return Edit(() => { if (_text.HasSelection) _text.ReplaceSelection(""); else _text.Replace(c, _text.Next(c), "", 'b'); });
            case Key.Insert when shift: Paste(); return !_isReadOnly;
            case Key.Enter when CommitAt(c) is { } commit: CommitWanted?.Invoke(commit); return true;
            case Key.Enter: return Edit(() => EditCommands.NewLine(_text, Indent, _language is { IndentAfter.Length: > 0 } l ? l.IndentAfter : "{[("));
            case Key.Tab: return Edit(() => { if (shift) EditCommands.Outdent(_text, Indent); else EditCommands.Indent(_text, Indent); });
            default: return false;
        }
    }

    /// <summary>One letter back, or one step of indentation when there are only spaces before the caret.</summary>
    private Place BackFrom(Place c)
    {
        string s = _text[c.Line];
        if (Indent == "\t" || c.Column == 0 || s.Substring(0, c.Column).Trim(' ').Length > 0) return _text.Previous(c);
        return new Place(c.Line, (c.Column - 1) / Indent.Length * Indent.Length);
    }

    private void Page(int by, bool shift)
    {
        int rows = Math.Max(1, (int)(ViewHeight / _row) - 1);
        _bar.Value += by * rows * _row;
        GoRows(by * rows, shift);
    }

    private bool CtrlKey(Key key, bool shift)
    {
        var c = _text.Caret;
        switch (key)
        {
            case Key.Left: Go(_text.PreviousWord(c), shift); return true;
            case Key.Right: Go(_text.NextWord(c), shift); return true;
            case Key.Up: _bar.Value -= _row; return true;
            case Key.Down: _bar.Value += _row; return true;
            case Key.Home: Go(new Place(0, 0), shift); return true;
            case Key.End: Go(_text.End, shift); return true;
            case Key.A when !shift: SelectAll(); return true;
            case Key.C or Key.Insert when !shift: Copy(); return true;
            case Key.X when !shift: Cut(); return true;
            case Key.V when !shift: Paste(); return true;
            case Key.Z: if (shift) Redo(); else Undo(); return true;
            case Key.Y when !shift: Redo(); return true;
            case Key.Back: return Edit(() => _text.Replace(_text.HasSelection ? _text.From : _text.PreviousWord(c), _text.HasSelection ? _text.To : c, ""));
            case Key.Delete: return Edit(() => _text.Replace(_text.HasSelection ? _text.From : c, _text.HasSelection ? _text.To : _text.NextWord(c), ""));
            case Key.D when !shift: Do(EditCommands.Duplicate); return true;
            case Key.K when shift: Do(EditCommands.DeleteLines); return true;
            case Key.OemQuestion or Key.Divide: ToggleComment(); return true;
            case Key.D7 when shift && InputLanguageManager.Current.CurrentInputLanguage.TwoLetterISOLanguageName == "de": ToggleComment(); return true; // where the slash is on German keyboards
            case Key.OemPlus or Key.Add: TextSize += 1; return true;
            case Key.OemMinus or Key.Subtract: TextSize -= 1; return true;
            case Key.D0 or Key.NumPad0 when !shift: TextSize = 13; return true;
            default: return false;
        }
    }

    protected override void OnTextInput(TextCompositionEventArgs e)
    {
        base.OnTextInput(e);
        if (e.Handled || _isReadOnly || e.Text.Length == 0 || e.Text[0] < ' ' || e.Text[0] == '\x7f') return;
        e.Handled = true;
        Edit(() =>
        {
            _text.ReplaceSelection(e.Text, 't');
            if (e.Text is "}" or "]" or ")") AlignBracket();
        });
    }

    /// <summary>A closing bracket that begins a line goes under the line that opens it.</summary>
    private void AlignBracket()
    {
        var c = _text.Caret;
        string before = _text[c.Line].Substring(0, c.Column - 1);
        if (before.Length == 0 || before.Trim().Length > 0 || EditCommands.MatchingBracket(_text, c, IsCode) is not { } pair || pair.B.Line == c.Line) return;
        string opening = _text[pair.B.Line], lead = opening.Substring(0, opening.Length - opening.TrimStart().Length);
        if (lead != before) _text.Do(() => { _text.Replace(new Place(c.Line, 0), new Place(c.Line, c.Column - 1), lead); _text.MoveTo(new Place(c.Line, lead.Length + 1)); });
    }

    // ── Commands ──

    public void SelectAll() { _text.Select(new Place(0, 0), _text.End); RestartBlinking(); InvalidateVisual(); Moved?.Invoke(); }
    public void Undo() => Edit(() => _text.Undo());
    public void Redo() => Edit(() => _text.Redo());
    public void ToggleComment() { if (_language != null) Do(d => EditCommands.ToggleComment(d, _language.Comment.Open, _language.Comment.Close)); }

    /// <summary>Without a selection the whole line is taken.</summary>
    public void Copy()
    {
        string text = _text.HasSelection ? _text.SelectedText : _text[_text.Caret.Line] + "\r\n";
        try { System.Windows.Clipboard.SetDataObject(text, true); }
        catch (System.Runtime.InteropServices.ExternalException) { } // another program holds the clipboard
    }

    public void Cut()
    {
        if (_isReadOnly) return;
        Copy();
        if (_text.HasSelection) Do(d => d.ReplaceSelection("")); else Do(EditCommands.DeleteLines);
    }

    public void Paste()
    {
        try { if (!_isReadOnly && System.Windows.Clipboard.GetText() is { Length: > 0 } text) Do(d => d.ReplaceSelection(text)); }
        catch (System.Runtime.InteropServices.ExternalException) { }
    }

    /// <summary>Goes to a line, counted from 1.</summary>
    public void GoToLine(int number) { _text.MoveTo(new Place(number - 1, 0)); Settle(inMiddle: true); }

    // ── Mouse ──

    private Place _pressed, _pressedTo;
    private int _clicks;

    protected override void OnMouseDown(MouseButtonEventArgs e)
    {
        base.OnMouseDown(e);
        Focus();
        var at = e.GetPosition(this);
        if (e.ChangedButton == MouseButton.Left && ClickPerson(at)) { e.Handled = true; return; }
        var p = PlaceAt(at);
        if (IsBoxAt(at) && e.ChangedButton == MouseButton.Left) { e.Handled = true; BoxWanted?.Invoke(p.Line); return; }
        if (GapAt(at) is { } gap && e.ChangedButton == MouseButton.Left) { e.Handled = true; GapClicked?.Invoke(gap); return; }
        if (e.ChangedButton == MouseButton.Right)
        {
            if (!_text.HasSelection || p < _text.From || p > _text.To) Go(p, false);
            return;
        }
        if (e.ChangedButton != MouseButton.Left) return;
        e.Handled = true;
        _clicks = _numbers && at.X < _gutter - Inset ? 3 : (e.ClickCount - 1) % 3 + 1;
        if (_clicks == 1 && Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)) (_pressed, _pressedTo) = (_text.Anchor, _text.Anchor);
        else (_pressed, _pressedTo) = Unit(p);
        CaptureMouse();
        _drag.Start();
        DragTo(at);
    }

    private Git.DiffLine? GapAt(Point at) => _diff != null && at.Y + _bar.Value < RowCount * _row && DiffAt(PlaceAt(at).Line) is { Hidden: not null } gap ? gap : null;

    /// <summary>One click takes a place, two a word, three a line.</summary>
    private (Place From, Place To) Unit(Place p) => _clicks switch
    {
        2 => _text.WordAt(p),
        3 => (new Place(p.Line, 0), p.Line + 1 < _text.Count ? new Place(p.Line + 1, 0) : new Place(p.Line, _text[p.Line].Length)),
        _ => (p, p)
    };

    private void DragTo(Point at)
    {
        if (!IsMouseCaptured) return;
        var (from, to) = Unit(PlaceAt(new Point(at.X, Math.Max(-_row, Math.Min(ViewHeight + _row, at.Y)))));
        var (anchor, caret) = from < _pressed ? (_pressedTo, from) : (_pressed, to > _pressedTo ? to : _pressedTo);
        if (_clicks == 1) (anchor, caret) = (_pressed, from);
        if (anchor == _text.Anchor && caret == _text.Caret && at.Y >= 0 && at.Y <= ViewHeight) return;
        _text.Select(anchor, caret);
        Settle();
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        PointAtPeople(e.GetPosition(this));
        Cursor = GapAt(e.GetPosition(this)) != null || e.GetPosition(this).X < PeopleWidth || IsBoxAt(e.GetPosition(this)) || _printed != null && CommitAt(PlaceAt(e.GetPosition(this))) != null ? System.Windows.Input.Cursors.Hand : _numbers && e.GetPosition(this).X < _gutter - Inset ? System.Windows.Input.Cursors.Arrow : System.Windows.Input.Cursors.IBeam;
        if (IsMouseCaptured) DragTo(e.GetPosition(this));
    }

    protected override void OnMouseUp(MouseButtonEventArgs e)
    {
        base.OnMouseUp(e);
        if (e.ChangedButton != MouseButton.Left) return;
        bool isClick = IsMouseCaptured && _clicks == 1 && !_text.HasSelection;
        ReleaseMouseCapture();
        if (isClick && CommitAt(_text.Caret) is { } commit) CommitWanted?.Invoke(commit);
    }
    protected override void OnLostMouseCapture(MouseEventArgs e) { base.OnLostMouseCapture(e); _drag.Stop(); }

    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        base.OnMouseWheel(e);
        e.Handled = true;
        if (Keyboard.Modifiers == ModifierKeys.Control) { TextSize += Math.Sign(e.Delta); return; }
        if (Keyboard.Modifiers == ModifierKeys.Shift) _side.Value -= e.Delta / 120.0 * _cell * 8;
        else _bar.Value -= e.Delta / 120.0 * _row * Math.Max(1, SystemParameters.WheelScrollLines);
    }

    // ── For screen readers ──

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed class Peer : FrameworkElementAutomationPeer, IValueProvider
    {
        private readonly CodeView _view;
        public Peer(CodeView view) : base(view) => _view = view;
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Edit;
        protected override string GetClassNameCore() => nameof(CodeView);
        public override object? GetPattern(PatternInterface pattern) => pattern == PatternInterface.Value ? this : base.GetPattern(pattern);
        public bool IsReadOnly => _view.IsReadOnly;
        public string Value => _view._diff != null ? _view.DiffText : _view._text.GetText();
        public void SetValue(string value) => _view.Do(d => d.Replace(new Place(0, 0), d.End, value));
    }
}
