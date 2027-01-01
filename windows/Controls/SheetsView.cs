using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using MarGibFiles.Books;
using MarGibFiles.Services;
using Cursors = System.Windows.Input.Cursors;
using MouseEventArgs = System.Windows.Input.MouseEventArgs;
using Point = System.Windows.Point;
using ScrollBar = System.Windows.Controls.Primitives.ScrollBar;

namespace MarGibFiles.Controls;

/// <summary>Pages one under another, as in a PDF reader. Only those on the screen and beside it are drawn and kept.</summary>
internal sealed class SheetsView : PagesView
{
    /// <summary>Between two pages and above the first one; on both sides of a page that fits.</summary>
    private const double Gap = 14, Side = 20;
    private const double Least = 0.4, Most = 4, Move = 0.2;
    private static readonly double[] Steps = { 0.5, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4 };

    /// <summary>A page that is a picture takes at most 48 MB. A larger one is stretched.</summary>
    private const double MostPoints = 12e6;

    /// <summary>A page that is kept: its paper, what stands on it, and what is marked.</summary>
    private sealed class Live
    {
        public readonly ContainerVisual Visual = new();
        public readonly DrawingVisual Back = new(), Front = new(), Marks = new();
        public PageSheet? Sheet;
        public PageText? Text;

        /// <summary>For which width in points of the screen it is being drawn or is ready; 0 when it has to be drawn again.</summary>
        public int Width;
        public CancellationTokenSource? Work;
        public double Scale;

        public Live()
        {
            foreach (var part in new[] { Back, Front, Marks }) Visual.Children.Add(part);
            TextOptions.SetTextHintingMode(Front, TextHintingMode.Fixed);
            RenderOptions.SetClearTypeHint(Front, ClearTypeHint.Enabled);
        }
    }

    private readonly ScrollBar _down = new() { HorizontalAlignment = System.Windows.HorizontalAlignment.Right, SmallChange = 60 };
    private readonly ScrollBar _across = new() { Orientation = System.Windows.Controls.Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Bottom, SmallChange = 40, Margin = new Thickness(0, 0, 12, 0) };
    private readonly SortedDictionary<int, Live> _live = new();

    /// <summary>Where each page begins at 100%, without the gaps, and the end of the last one.</summary>
    private double[] _tops = { 0 };
    private System.Windows.Size _usual = new(1, 1);
    private double _widest = 1, _scale = 1, _x, _y;

    /// <summary>What stays where it is when the window changes: a page, how far down in it, and the place in the window.</summary>
    private (int Page, double Part, double At) _held;

    /// <summary>How far the middle of the window is from the middle of the pages, at 100%.</summary>
    private double _aside;
    private (double From, double To, TimeSpan Begun)? _glide;
    private ((int Page, int Letter) From, (int Page, int Letter) To)? _marked;
    private (int Page, int Letter)? _begun;
    private Point _pressed, _pointer;
    private bool _isDragging, _isTicking, _isShowing;
    private Place? _found;

    public Fit Fit { get; private set; }
    public double Scale => _scale;
    public event Action? Zoomed;

    public SheetsView(PageSource source, Fit fit) : base(source)
    {
        Fit = fit;
        foreach (var bar in new[] { _down, _across })
        {
            bar.Focusable = false;
            Children.Add(bar);
        }
        _down.ValueChanged += (_, _) => { if (!_isShowing) ScrollTo(_down.Value); };
        _across.ValueChanged += (_, _) => { if (!_isShowing) { _x = _across.Value; Show(); } };
        Desk.SizeChanged += (_, _) => Arrange();
        Desk.IsManipulationEnabled = true;
        Desk.ManipulationStarting += (_, e) => (e.ManipulationContainer, e.Mode) = (Desk, ManipulationModes.Translate | ManipulationModes.Scale);
        Desk.ManipulationInertiaStarting += (_, e) => e.TranslationBehavior.DesiredDeceleration = 0.003;
        Desk.ManipulationDelta += (_, e) =>
        {
            var by = e.DeltaManipulation;
            if (Math.Abs(by.Scale.X - 1) > 0.001) ZoomTo(new Fit(Limited(_scale * by.Scale.X)), e.ManipulationOrigin);
            (_glide, _x) = (null, _x - by.Translation.X);
            ScrollTo(_y - by.Translation.Y);
        };
        Desk.ManipulationCompleted += (_, e) => { if (e.TotalManipulation.Translation.Length < 6) Click(e.ManipulationOrigin); };
    }

    public override void Leave()
    {
        foreach (var live in _live.Values) live.Work?.Cancel();
        _live.Clear();
        Desk.Parts.Clear();
        Tick(false);
    }

    /// <summary>Other pages, or the same ones in another look. What is on the screen stays until they are drawn.</summary>
    public override void SetPlan(PagePlan plan, Paper paper)
    {
        (Plan, Paper, _marked, _tops) = (plan, paper, null, new double[plan.Count + 1]);
        for (int n = 0; n < plan.Count; n++) _tops[n + 1] = _tops[n] + plan.Sizes[n].Height;
        if (plan.Count > 0)
        {
            double Middle(Func<System.Windows.Size, double> side) => plan.Sizes.Select(side).OrderBy(s => s).ElementAt(plan.Count / 2);
            (_usual, _widest) = (new(Middle(s => s.Width), Middle(s => s.Height)), plan.Sizes.Max(s => s.Width));
        }
        foreach (var live in _live.Values) (live.Width, live.Scale, live.Text) = (0, 0, null);
        Arrange();
    }

    // ── Where things are ──

    private double Fitting()
    {
        double across = Math.Max(80, Desk.ActualWidth - 2 * Side) / _usual.Width;
        double scale = Fit.Kind switch
        {
            FitKind.Exact => Fit.Scale,
            FitKind.Width => across,
            FitKind.Page => Math.Min(across, Math.Max(80, Desk.ActualHeight - 2 * Gap) / _usual.Height),
            _ => Math.Min(across, Source.IsBook ? 1.2 : 900 / _usual.Width)
        };
        return Math.Max(0.1, Math.Min(8, scale));
    }

    private double Top(int page) => _tops[Math.Max(0, Math.Min(page, Count))] * _scale + Gap * (page + 1);

    /// <summary>The page at a place from the top of everything; one in a gap belongs to the page after it.</summary>
    private int PageAt(double y)
    {
        int low = 0, high = Count;
        while (low < high)
        {
            int middle = (low + high) / 2;
            if (_tops[middle + 1] * _scale + Gap * (middle + 1) > y) high = middle; else low = middle + 1;
        }
        return Math.Max(0, Math.Min(low, Count - 1));
    }

    /// <summary>Of everything. Without a page that is wider than the window nothing has to move aside.</summary>
    private double Wide => _widest * _scale <= Desk.ActualWidth ? Desk.ActualWidth : _widest * _scale + 2 * Side;
    private double High => Top(Count);

    private double HeightOf(int page) => page < Count ? Plan.Sizes[page].Height : 1;

    private Rect PlaceOf(int page)
    {
        double wide = Whole(Plan.Sizes[page].Width * _scale);
        return new Rect(Whole((Wide - wide) / 2 - _x), Whole(Top(page) - _y), wide, PageSource.RowsOf(Plan.Sizes[page], wide * Density) / Density);
    }

    private void Arrange()
    {
        if (Count == 0 || Desk.ActualWidth < 2) return;
        double old = _scale;
        _scale = Fitting();
        _x = _aside * _scale + (Wide - Desk.ActualWidth) / 2;
        var (page, part, at) = _held;
        _y = Top(page) + part * HeightOf(page) * _scale - at;
        Show();
        if (Math.Abs(old - _scale) > 1e-6) Zoomed?.Invoke();
    }

    private void Hold(double at)
    {
        int page = PageAt(_y + at);
        _held = (page, (_y + at - Top(page)) / (HeightOf(page) * _scale), at);
    }

    private void ScrollTo(double y)
    {
        _y = y;
        Limit();
        Hold(0);
        Show();
    }

    private void Limit()
    {
        _y = Math.Max(0, Math.Min(_y, High - Desk.ActualHeight));
        _x = Math.Max(0, Math.Min(_x, Wide - Desk.ActualWidth));
        _aside = (_x - (Wide - Desk.ActualWidth) / 2) / _scale;
    }

    private void Show()
    {
        if (Count == 0 || Desk.ActualWidth < 2) return;
        Limit();
        _isShowing = true;
        foreach (var (bar, all, seen, now) in new[] { (_down, High, Desk.ActualHeight, _y), (_across, Wide, Desk.ActualWidth, _x) })
        {
            (bar.Maximum, bar.ViewportSize, bar.LargeChange, bar.Value) = (Math.Max(0, all - seen), seen, seen * 0.9, now);
            bar.Visibility = all > seen + 0.5 ? Visibility.Visible : Visibility.Collapsed;
        }
        _isShowing = false;
        Want();
        TellMoved();
    }

    // ── Pages that are kept ──

    private void Want()
    {
        double height = Desk.ActualHeight;
        int first = PageAt(_y - height * 0.6), last = PageAt(_y + height * 1.6), from = PageAt(_y), to = PageAt(_y + height);
        foreach (int far in _live.Keys.Where(n => n < first || n > last).ToList())
        {
            _live[far].Work?.Cancel();
            Desk.Parts.Remove(_live[far].Visual);
            _live.Remove(far);
        }
        // First those that are looked at
        foreach (int page in Enumerable.Range(first, last - first + 1).OrderBy(n => n < from || n > to))
        {
            if (!_live.TryGetValue(page, out var live)) Desk.Parts.Add((_live[page] = live = new Live()).Visual);
            var place = PlaceOf(page);
            live.Visual.Offset = (Vector)place.TopLeft;
            if (live.Scale != _scale) Draw(live, page, place.Size);
            int width = (int)Math.Max(1, Math.Round(place.Width * Math.Min(Density, Math.Sqrt(MostPoints / (place.Width * place.Height)))));
            if (live.Width != width) Fetch(live, page, width);
        }
    }

    private async void Fetch(Live live, int page, int width)
    {
        // Letters are the same drawing in every size
        bool isReady = live.Width != 0 && live.Sheet is { Width: 0 };
        live.Width = width;
        if (isReady) return;
        live.Work?.Cancel();
        var cancel = (live.Work = new CancellationTokenSource()).Token;
        try
        {
            var sheet = await Source.SheetAsync(page, width, cancel);
            if (cancel.IsCancellationRequested) return;
            live.Sheet = sheet;
            Draw(live, page, PlaceOf(page).Size);
            if (live.Text != null || !Source.HasText) return;
            var text = await Source.TextAsync(page, cancel);
            if (cancel.IsCancellationRequested) return;
            live.Text = text;
            DrawMarks(live, page);
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { ProblemLog.Error("pages", ex); }
    }

    private void Draw(Live live, int page, System.Windows.Size size)
    {
        live.Scale = _scale;
        bool isLying = Source.Turned % 2 != 0;
        var area = new Rect(size);
        using (var to = live.Back.RenderOpen())
        {
            DrawShadow(to, new Rect(0, 1, size.Width, size.Height), 0.16, 2.6, 8);
            (live.Sheet?.Paper ?? Paper).DrawBack(to, area, Density);
        }
        using (var to = live.Front.RenderOpen())
        {
            if (live.Sheet?.Drawing is { } drawing)
            {
                to.PushTransform(new ScaleTransform(size.Width / PageSize.Width, size.Height / PageSize.Height));
                to.DrawDrawing(drawing);
            }
            else if (live.Sheet?.Picture is { } picture)
            {
                to.PushTransform(new RotateTransform(90 * Source.Turned, size.Width / 2, size.Height / 2));
                to.DrawImage(picture, isLying ? new Rect((size.Width - size.Height) / 2, (size.Height - size.Width) / 2, size.Height, size.Width) : area);
            }
        }
        // Each point of the picture on one point of the screen, as long as both have the same size
        if (live.Sheet?.Picture is { } drawn) RenderOptions.SetBitmapScalingMode(live.Front, Math.Abs((isLying ? drawn.PixelHeight : drawn.PixelWidth) - size.Width * Density) < 1 ? BitmapScalingMode.NearestNeighbor : BitmapScalingMode.HighQuality);
        DrawMarks(live, page);
    }

    private void DrawMarks(Live live, int page)
    {
        using var to = live.Marks.RenderOpen();
        if (live.Text is not { } text) return;
        to.PushTransform(new ScaleTransform(_scale, _scale));
        void Fill(int from, int end, System.Windows.Media.Brush brush)
        {
            foreach (var band in text.Bands(from, end)) to.DrawRectangle(brush, null, band);
        }
        if (Words.Length > 0)
        {
            int? now = _found is { } place ? text.LetterAt(place) : null;
            foreach (int at in text.Find(Words)) Fill(at, at + Words.Length, Clear("AccentAmber", at == now ? 0.6 : 0.28));
        }
        if (MarkedOn(page, text.Length) is { } part) Fill(part.From, part.To, Clear("AccentBlue", 0.3));
    }

    private void RedrawMarks()
    {
        foreach (var live in _live) DrawMarks(live.Value, live.Key);
    }

    private PageText? TextOf(int page) => _live.TryGetValue(page, out var live) ? live.Text : null;

    // ── Going to a place ──

    /// <summary>The page in the middle of the window; at both ends the first and the last one.</summary>
    public override int Page => _y > 2 && _y + Desk.ActualHeight >= High - 2 ? Math.Max(0, Count - 1) : PageAt(_y + Desk.ActualHeight / 2);

    /// <summary>What stands at the top of the window, to come back to.</summary>
    public override Place? Place
    {
        get
        {
            var (page, part, at) = _held;
            if (page >= Count) return null;
            double y = part * HeightOf(page) - at / Math.Max(0.01, _scale);
            if (page == 0 && (Source.IsBook || y < 8)) return null;
            if (!Source.IsBook) return new Place(page, (int)Math.Max(0, y));
            if (y <= 60 || TextOf(page) is not { } text) return Plan.Places[page];
            // The line at the top of the window, and after the last one the next page
            if (text.LineFrom(y) is { } line && text.PlaceIn(line) is { } place) return place;
            return Plan.Places[Math.Min(page + 1, Count - 1)];
        }
    }

    /// <summary>What was found comes to the upper third, a place to the top of the window.</summary>
    public override async void Go(Goal goal)
    {
        if (goal.Place is not { } place) { Stand(goal.Page, 0, -Gap); return; }
        var plan = Plan;
        int page = plan.PageOf(place);
        if (!goal.IsHit && !Source.IsBook) { Stand(page, place.Offset, -Gap); return; }
        if (!goal.IsHit && plan.Places[page] == place) { Stand(page, 0, -Gap); return; }
        try
        {
            var text = TextOf(page) ?? await Source.TextAsync(page);
            double y = text.LetterAt(place) is { } letter ? text.PlaceOf(letter).Y : 0;
            if (plan == Plan) Stand(page, y, goal.IsHit ? -Desk.ActualHeight * 0.3 : -6);
        }
        catch (OperationCanceledException) { }
    }

    /// <param name="y">In the page at 100%.</param>
    /// <param name="more">In the window.</param>
    private void Stand(int page, double y, double more)
    {
        _glide = null;
        _held = (page, y / HeightOf(page), -more);
        Arrange();
    }

    private double Target => _glide?.To ?? _y;

    private void GlideTo(double to)
    {
        to = Math.Max(0, Math.Min(to, High - Desk.ActualHeight));
        if (!IsMoving) { ScrollTo(to); return; }
        _glide = (_y, to, TimeSpan.Zero);
        Tick(true);
    }

    /// <summary>Something moves. Nothing runs while the pages stand.</summary>
    private void Tick(bool on)
    {
        if (on == _isTicking) return;
        _isTicking = on;
        if (on) CompositionTarget.Rendering += OnFrame; else CompositionTarget.Rendering -= OnFrame;
    }

    private void OnFrame(object? sender, EventArgs e)
    {
        var now = ((RenderingEventArgs)e).RenderingTime;
        if (_glide is { } glide)
        {
            if (glide.Begun == TimeSpan.Zero) _glide = glide = (glide.From, glide.To, now);
            double part = Math.Min(1, (now - glide.Begun).TotalSeconds / Move);
            if (part >= 1) _glide = null;
            ScrollTo(glide.From + (glide.To - glide.From) * (1 - Math.Pow(1 - part, 3)));
        }
        // Text is marked beyond the edge of the window too: the pages move as long as the pointer is outside
        else if (_isDragging && (_pointer.Y < 0 ? _pointer.Y : Math.Max(0, _pointer.Y - Desk.ActualHeight)) is var beyond && beyond != 0)
        {
            ScrollTo(_y + Math.Max(-40, Math.Min(40, beyond * 0.25)));
            MarkToPointer();
        }
        Tick(_glide != null || _isDragging);
    }

    /// <summary>To the beginning of the next or the previous page.</summary>
    public override void Turn(bool forward)
    {
        double at = Target + Gap;
        int page = PageAt(at + 2);
        bool isBefore = Top(page) > at + 3, begins = isBefore || Math.Abs(Top(page) - at) < 3;
        int to = forward ? isBefore ? page : page + 1 : begins ? Math.Max(0, page - 1) : page;
        GlideTo(to >= Count ? double.MaxValue : Top(to) - Gap);
    }

    public void ByScreen(bool forward) => GlideTo(Target + Math.Max(60, Desk.ActualHeight - 48) * (forward ? 1 : -1));
    public void ByLine(bool forward) => GlideTo(Target + (forward ? 60 : -60));

    public void ToEnd(bool last)
    {
        _glide = null;
        ScrollTo(last ? double.MaxValue : 0);
    }

    // ── Zoom ──

    private static double Limited(double scale) => Math.Max(Least, Math.Min(Most, scale));

    /// <summary>What is at the point stays in its place in the window.</summary>
    private void ZoomTo(Fit fit, Point at)
    {
        _glide = null;
        Hold(at.Y);
        double x = _x + at.X - Wide / 2, old = _scale;
        Fit = fit;
        Arrange();
        _x = x * _scale / old + Wide / 2 - at.X;
        ScrollTo(_y);
        Zoomed?.Invoke();
    }

    public void SetFit(Fit fit)
    {
        // From its beginning on, a whole page shows itself
        int page = Page;
        ZoomTo(fit, new Point(Desk.ActualWidth / 2, 0));
        if (fit.Kind == FitKind.Page) Stand(page, 0, -Gap);
    }

    public void Step(bool larger)
    {
        double next = larger ? Steps.FirstOrDefault(s => s > _scale + 0.01) : Steps.LastOrDefault(s => s < _scale - 0.01);
        ZoomTo(new Fit(next > 0 ? next : larger ? Most : Least), new Point(Desk.ActualWidth / 2, Desk.ActualHeight / 2));
    }

    // ── What is found and marked ──

    public override void ShowFound(string words, Place? now)
    {
        (Words, _found) = (words, now);
        RedrawMarks();
    }

    private (int From, int To)? MarkedOn(int page, int letters)
    {
        if (_marked is not { } m) return null;
        var (from, to) = m.From.CompareTo(m.To) <= 0 ? m : (m.To, m.From);
        if (page < from.Page || page > to.Page) return null;
        var part = (From: page == from.Page ? from.Letter : 0, To: page == to.Page ? to.Letter : letters);
        return part.From < part.To ? part : null;
    }

    public bool HasMarked => _marked is { } m && m.From != m.To;

    public void Unmark()
    {
        _marked = null;
        RedrawMarks();
    }

    /// <summary>The marked text, from all its pages.</summary>
    public async Task<string> MarkedTextAsync()
    {
        if (_marked is not { } m) return "";
        var all = new StringBuilder();
        for (int page = Math.Min(m.From.Page, m.To.Page); page <= Math.Max(m.From.Page, m.To.Page); page++)
        {
            var text = TextOf(page) ?? await Source.TextAsync(page);
            if (MarkedOn(page, text.Length) is { } part) all.Append(text.Text, part.From, part.To - part.From);
        }
        return all.ToString().TrimEnd('\n').Replace("\n", Environment.NewLine);
    }

    // ── The mouse ──

    /// <summary>The page under a point of the window, and the point in the page at 100%.</summary>
    private (int Page, Point At) PointIn(Point at)
    {
        int page = PageAt(_y + at.Y);
        var place = PlaceOf(page);
        return (page, new Point((at.X - place.X) / _scale, (at.Y - place.Y) / _scale));
    }

    private (int, int)? SpotAt(Point at) => Count > 0 && PointIn(at) is var (page, inside) && TextOf(page) is { } text ? (page, text.Nearest(inside)) : null;

    private (LinkTarget, string)? LinkAt(Point at) => Count > 0 && PointIn(at) is var (page, inside) ? TextOf(page)?.Link(inside) : null;

    private void Click(Point at)
    {
        if (LinkAt(at) is { } link) Follow(link);
    }

    private void ShowPointer()
    {
        if (Count == 0) return;
        var (page, at) = PointIn(_pointer);
        Desk.Cursor = !_isDragging && LinkAt(_pointer) != null ? Cursors.Hand : _isDragging || TextOf(page)?.Has(at) == true ? Cursors.IBeam : null;
    }

    private bool IsOnBar(MouseEventArgs e) => _down.IsMouseOver || _across.IsMouseOver || e.OriginalSource != Desk;

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        if (IsOnBar(e)) return;
        e.Handled = true;
        Focus();
        _glide = null;
        _pressed = _pointer = e.GetPosition(Desk);
        // With Shift the other end stays
        bool keeps = Keyboard.Modifiers == ModifierKeys.Shift && _marked != null;
        if (!keeps) Unmark();
        if (e.ClickCount == 2 && SpotAt(_pressed) is var (page, letter) && TextOf(page) is { Length: > 0 } text)
        {
            var (from, to) = text.Word(Math.Min(letter, text.Length - 1));
            _marked = ((page, from), (page, to));
            RedrawMarks();
            return;
        }
        _begun = keeps ? _marked!.Value.From : SpotAt(_pressed);
        if (keeps) MarkToPointer();
        Desk.CaptureMouse();
    }

    private void MarkToPointer()
    {
        if (_begun is not { } from || SpotAt(new Point(_pointer.X, Math.Max(0, Math.Min(_pointer.Y, Desk.ActualHeight)))) is not { } to) return;
        _marked = (from, to);
        RedrawMarks();
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        _pointer = e.GetPosition(Desk);
        if (Desk.IsMouseCaptured && Source.HasText)
        {
            if (!_isDragging && (_pointer - _pressed).Length < 4) return;
            _isDragging = true;
            MarkToPointer();
            Tick(true);
        }
        ShowPointer();
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        if (!Desk.IsMouseCaptured) return;
        Desk.ReleaseMouseCapture();
        bool wasDragging = _isDragging;
        _isDragging = false;
        ShowPointer();
        if (!wasDragging && !HasMarked) Click(e.GetPosition(Desk));
    }

    protected override void OnPreviewMouseWheel(MouseWheelEventArgs e)
    {
        e.Handled = true;
        if (Keyboard.Modifiers == ModifierKeys.Control)
        {
            ZoomTo(new Fit(Limited(_scale * Math.Exp(e.Delta / 120.0 * 0.12))), e.GetPosition(Desk));
            return;
        }
        double by = -e.Delta / 120.0 * Math.Pow(Desk.ActualHeight, 2 / 3.0) * (SystemParameters.WheelScrollLines > 0 ? SystemParameters.WheelScrollLines / 3.0 : 3);
        if (Keyboard.Modifiers == ModifierKeys.Shift)
        {
            _x += by;
            Show();
        }
        // A touchpad moves the pages itself. A notch of a wheel would be a jump
        else if (e.Delta % 120 == 0) GlideTo(Target + by);
        else
        {
            _glide = null;
            ScrollTo(_y + by);
        }
    }

    protected override void OnDpiChanged(DpiScale oldDpi, DpiScale newDpi)
    {
        base.OnDpiChanged(oldDpi, newDpi);
        foreach (var live in _live.Values) live.Scale = 0;
        Arrange();
    }
}
