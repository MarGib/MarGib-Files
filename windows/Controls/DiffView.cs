using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using MarGibFiles.Editing;
using MarGibFiles.Git;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Image = System.Windows.Controls.Image;

namespace MarGibFiles.Controls;

/// <summary>Two versions of a file: in one column or side by side, with equal lines folded. Pictures stand next to each other.</summary>
internal sealed class DiffView : Grid
{
    private readonly CodeView _one, _before, _after;
    private readonly Grid _sides = new();
    private readonly TextBlock _message = Ui.Note("");
    private readonly Grid _pictures = new() { Margin = new Thickness(10) };
    private readonly HashSet<int> _opened = new();
    private readonly List<(int From, int To)> _places = new();
    private GitComparison? _comparison;
    private GitPair? _pair;
    private GitDiff? _large;
    private List<DiffLine> _lines = new();
    private string _name = "";
    private bool _isSideBySide, _ignoresSpace, _isMoving;
    private int _load, _place = -1;

    public DiffView()
    {
        CodeView View()
        {
            var view = new CodeView { ShowsColors = EditorOptions.ShowsColors, TextSize = EditorOptions.TextSize };
            view.GapClicked += Open;
            view.BoxWanted += line => { if (_boxes.Count > 0) PartToggled?.Invoke(_boxes.Last(b => b.Line <= line || b.Line == _boxes[0].Line).Part); };
            view.TextSizeChanged += () => { foreach (var other in new[] { _one, _before, _after }) if (other != null && other != view) other.TextSize = view.TextSize; };
            return view;
        }
        (_one, _before, _after) = (View(), View(), View());
        foreach (var width in new[] { new GridLength(1, GridUnitType.Star), new GridLength(1), new GridLength(1, GridUnitType.Star) }) _sides.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
        var line = new Border();
        line.SetResourceReference(Border.BackgroundProperty, "BorderSubtle");
        foreach (var (part, column) in new (UIElement, int)[] { (_before, 0), (line, 1), (_after, 2) }) { SetColumn(part, column); _sides.Children.Add(part); }
        foreach (var (view, other) in new[] { (_before, _after), (_after, _before) })
            view.Scrolled += () =>
            {
                if (_isMoving) return;
                _isMoving = true;
                other.Scroll = view.Scroll;
                _isMoving = false;
            };
        _message.Margin = new Thickness(12, 14, 12, 0);
        foreach (UIElement part in new UIElement[] { _one, _sides, _pictures, _message }) Children.Add(part);
        Clear("");
    }

    /// <summary>Another file, or the same one in another form, is on the screen.</summary>
    public event Action? Changed;

    // ── Parts that can be chosen ──

    private List<(int Line, int Part)> _boxes = new();
    private Func<int, bool>? _isChosen;

    /// <summary>How many parts could be chosen one by one.</summary>
    public int Parts => _comparison?.Starts().Count ?? 0;

    /// <summary>Leaves room for boxes before the parts, which come with <see cref="ShowParts"/>. Only for one column.</summary>
    public bool HasBoxes { set => _one.HasBoxes = value; }

    /// <summary>The number of a part whose box was clicked.</summary>
    public event Action<int>? PartToggled;

    /// <summary>Puts a box before every part; null takes them away.</summary>
    public void ShowParts(Func<int, bool>? isChosen)
    {
        _isChosen = isChosen;
        _boxes.Clear();
        if (isChosen != null && !_isSideBySide && _comparison is { } comparison)
        {
            // Lines can be hidden or opened since the last time
            var starts = comparison.Starts();
            for (int i = 0; i < _lines.Count && _boxes.Count < starts.Count; i++)
                if (starts[_boxes.Count] is var (old, now) && (old != null ? _lines[i].Kind == LineKind.Removed && _lines[i].Old == old : _lines[i].Kind == LineKind.Added && _lines[i].New == now)) _boxes.Add((i, _boxes.Count));
        }
        _one.ShowBoxes(_boxes.Count > 0 ? _boxes.ToDictionary(b => b.Line, b => isChosen!(b.Part)) : null);
    }

    public int Added { get; private set; }
    public int Removed { get; private set; }

    /// <summary>The number of places that differ, and the one that is looked at, from 0; -1 before the first.</summary>
    public int Places => _places.Count;
    public int Place => _place;

    public bool IsSideBySide
    {
        get => _isSideBySide;
        set { if (_isSideBySide == value) return; _isSideBySide = value; Draw(true); }
    }

    public bool IgnoresSpace
    {
        get => _ignoresSpace;
        set { if (_ignoresSpace == value) return; _ignoresSpace = value; _ = CompareAsync(++_load); }
    }

    public void Clear(string message)
    {
        _load++;
        (_comparison, _pair, _large) = (null, null, null);
        ShowParts(null);
        (Added, Removed) = (0, 0);
        _places.Clear();
        _place = -1;
        Say(message);
    }

    private void Say(string message)
    {
        _one.Visibility = _sides.Visibility = _pictures.Visibility = Visibility.Collapsed;
        _message.Visibility = Visibility.Visible;
        _message.Text = message;
        Changed?.Invoke();
    }

    /// <param name="read">Works in the background.</param>
    /// <param name="readLarge">Used instead when the file is too large to be read whole.</param>
    public async Task ShowAsync(GitChange file, Func<GitPair> read, Func<GitDiff> readLarge)
    {
        int load = ++_load;
        bool isSame = _name == file.Path;
        try
        {
            GitDiff? large = null;
            var pair = await Task.Run(() =>
            {
                var both = read();
                if (both.IsTooLarge) large = readLarge();
                return both;
            });
            if (load != _load) return;
            // Nothing is drawn anew, so that the cursor stays where it is
            if (isSame && large == null && _large == null && _pair != null && Same(_pair.Before, pair.Before) && Same(_pair.After, pair.After)) return;
            if (!isSame) ShowParts(null);
            (_name, _pair, _large, _comparison) = (file.Path, pair, large, null);
            if (!isSame) _opened.Clear();
            if (file.IsFolder) { Clear(T("a repository of its own|Git")); return; }
            await CompareAsync(load, isSame);
        }
        catch (Exception ex) when (ex is GitException or IOException or UnauthorizedAccessException) { if (load == _load) Clear(ex.Message); }
    }

    private async Task CompareAsync(int load, bool keepsPlace = false)
    {
        if (_pair is not { } pair) return;
        bool ignoresSpace = _ignoresSpace;
        if (_large == null && !pair.IsBinary)
        {
            var comparison = await Task.Run(() => new GitComparison(TextOf(pair.Before), TextOf(pair.After), ignoresSpace));
            if (load != _load) return;
            _comparison = comparison;
        }
        Draw(keepsPlace);
    }

    private static bool Same(byte[]? a, byte[]? b) => a == null || b == null ? a == b : a.Length == b.Length && a.SequenceEqual(b);

    private static string TextOf(byte[]? bytes) => bytes == null ? "" : TextFiles.Decode(bytes, bytes.Length).Text;

    private void Draw(bool keepsPlace)
    {
        _places.Clear();
        int place = keepsPlace ? _place : -1;
        _place = -1;
        (Added, Removed) = (0, 0);
        if (_pair is not { } pair) return;
        if (_large is { IsBinary: false } large)
        {
            (Added, Removed) = (large.Lines.Count(l => l.Kind == LineKind.Added), large.Lines.Count(l => l.Kind == LineKind.Removed));
            Show(large.Lines, null, large.IsCut, keepsPlace);
        }
        else if (_comparison is not { } comparison) { DrawPictures(pair); return; }
        else
        {
            (Added, Removed) = (comparison.Added, comparison.Removed);
            if (Added + Removed == 0) { Say(T(comparison.AreOnlyEndsDifferent ? "Only the ends of lines differ." : "There are no changed lines.")); return; }
            if (_isSideBySide) { var (before, after) = comparison.SideBySide(_opened); Show(before, after, false, keepsPlace); }
            else Show(comparison.InOneColumn(_opened), null, false, keepsPlace);
        }
        ShowParts(_isChosen);
        if (place >= 0 && place < _places.Count) { _place = place; Choose(false); }
        Changed?.Invoke();
    }

    private void Show(List<DiffLine> lines, List<DiffLine>? after, bool isCut, bool keepsPlace)
    {
        _message.Visibility = _pictures.Visibility = Visibility.Collapsed;
        _lines = lines;
        (_one.Visibility, _sides.Visibility) = after == null ? (Visibility.Visible, Visibility.Collapsed) : (Visibility.Collapsed, Visibility.Visible);
        string file = _name.Substring(_name.LastIndexOf('/') + 1);
        var grammar = Syntax.Detect(file, (after ?? lines).Find(l => l.Hidden == null && l.Text.Length > 0)?.Text ?? "");
        foreach (var (view, shown, side) in after == null ? new[] { (_one, lines, CodeView.Side.Both) } : new[] { (_before, lines, CodeView.Side.Before), (_after, after, CodeView.Side.After) })
        {
            var scroll = view.Scroll;
            view.ShowDiff(shown, grammar, side, isCut);
            AutomationProperties.SetName(view, side switch { CodeView.Side.Before => $"{file}, {T("Before|versions")}", CodeView.Side.After => $"{file}, {T("After|versions")}", _ => file });
            if (!keepsPlace) continue;
            view.UpdateLayout();
            view.Scroll = scroll;
        }
        static bool Differs(DiffLine l) => l.Kind is LineKind.Added or LineKind.Removed or LineKind.None;
        for (int i = 0; i < lines.Count; i++)
        {
            bool DiffersAt(int k) => Differs(lines[k]) || after != null && Differs(after[k]);
            if (!DiffersAt(i)) continue;
            int from = i;
            while (i < lines.Count && DiffersAt(i)) i++;
            _places.Add((from, i));
        }
    }

    private void Open(DiffLine gap)
    {
        _opened.Add(gap.Fold);
        Draw(true);
    }

    // ── From one place to the next ──

    /// <summary>False when there is no further place in this file.</summary>
    public bool Step(int by)
    {
        int next = _place < 0 ? by > 0 ? 0 : _places.Count - 1 : _place + by;
        if (next < 0 || next >= _places.Count) return false;
        _place = next;
        Choose(true);
        Changed?.Invoke();
        return true;
    }

    private void Choose(bool scrolls)
    {
        var (from, to) = _places[_place];
        foreach (var view in _sides.Visibility == Visibility.Visible ? new[] { _before, _after } : new[] { _one })
        {
            view.ChooseRows(from, to);
            if (scrolls) view.ScrollTo(from);
        }
    }

    // ── Searching ──

    private List<(CodeView View, Hit Hit)> _hits = new();
    private int _hit = -1;

    /// <summary>Looks for a text in what is shown. Gives back the place and the number of hits.</summary>
    /// <param name="by">0 for a new search, 1 and -1 for the next and the previous hit.</param>
    public (int At, int Count) Find(string text, int by)
    {
        var views = _sides.Visibility == Visibility.Visible ? new[] { _before, _after } : new[] { _one };
        if (by == 0 || _hits.Count > 0 && _hits.All(h => !views.Contains(h.View)))
        {
            _hits.Clear();
            _hit = -1;
            if (text.Length > 0)
            {
                var search = new Editing.TextSearch(text, false, false, false);
                _hits = views.SelectMany(v => search.FindAll(v.Document.Lines(0, v.Document.Count)).Select(h => (v, h))).OrderBy(h => h.h.Line).ThenBy(h => h.v == _after).ToList();
            }
            by = 1;
        }
        if (_hits.Count > 0) _hit = ((_hit + by) % _hits.Count + _hits.Count) % _hits.Count;
        foreach (var view in views)
        {
            var own = _hits.Where(h => h.View == view).Select(h => h.Hit).ToList();
            view.ShowHits(own, _hit >= 0 && _hits[_hit].View == view ? own.IndexOf(_hits[_hit].Hit) : -1);
        }
        if (_hit >= 0) _hits[_hit].View.ScrollTo(_hits[_hit].Hit.Line);
        return (_hit + 1, _hits.Count);
    }

    // ── What is not text ──

    private void DrawPictures(GitPair pair)
    {
        string sizes = T("Size before: {0}, now: {1}", FileEntryItem.FormatBytes(pair.SizeBefore), FileEntryItem.FormatBytes(pair.SizeAfter));
        var pictures = new[] { PictureOf(pair.Before), PictureOf(pair.After) };
        if (pictures.All(p => p == null)) { Say(T("This is not a text file.") + "\n" + sizes); return; }
        _pictures.Children.Clear();
        _pictures.ColumnDefinitions.Clear();
        foreach (var (picture, title, size, isMissing) in new[] { (pictures[0], T("Before|versions"), pair.SizeBefore, pair.Before == null), (pictures[1], T("After|versions"), pair.SizeAfter, pair.After == null) })
        {
            // A new picture or a deleted one takes the whole place
            if (isMissing) continue;
            _pictures.ColumnDefinitions.Add(new ColumnDefinition());
            var words = Ui.Note(picture == null ? title : $"{title}   •   {picture.PixelWidth} × {picture.PixelHeight}   •   {FileEntryItem.FormatBytes(size)}");
            words.HorizontalAlignment = HorizontalAlignment.Center;
            words.Margin = new Thickness(0, 8, 0, 0);
            var both = new DockPanel { Margin = new Thickness(6) };
            DockPanel.SetDock(words, Dock.Bottom);
            both.Children.Add(words);
            var image = new Image { Source = picture, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly };
            AutomationProperties.SetName(image, words.Text);
            both.Children.Add(image);
            SetColumn(both, _pictures.ColumnDefinitions.Count - 1);
            _pictures.Children.Add(both);
        }
        _one.Visibility = _sides.Visibility = _message.Visibility = Visibility.Collapsed;
        _pictures.Visibility = Visibility.Visible;
        Changed?.Invoke();
    }

    internal static BitmapSource? PictureOf(byte[]? bytes)
    {
        if (bytes == null || bytes.Length == 0) return null;
        try
        {
            var picture = new BitmapImage();
            picture.BeginInit();
            picture.CacheOption = BitmapCacheOption.OnLoad;
            picture.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
            picture.StreamSource = new MemoryStream(bytes);
            picture.EndInit();
            picture.Freeze();
            return picture;
        }
        catch (Exception ex) when (ex is NotSupportedException or FileFormatException or IOException or ArgumentException or System.Runtime.InteropServices.COMException or OverflowException) { return null; }
    }
}
