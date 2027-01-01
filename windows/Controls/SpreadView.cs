using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Threading;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Media.Media3D;
using MarGibFiles.Books;
using MarGibFiles.Services;
using Cursors = System.Windows.Input.Cursors;
using MouseEventArgs = System.Windows.Input.MouseEventArgs;
using Point = System.Windows.Point;

namespace MarGibFiles.Controls;

internal enum Turning { Leaf, Slide, None }

/// <summary>An open book: two pages beside each other, and leaves that turn with the keys or follow the mouse.</summary>
internal sealed class SpreadView : PagesView
{
    /// <summary>A narrower window shows one page.</summary>
    private const double Narrow = 700;

    /// <summary>A notch of the wheel turns one leaf, and the rest of its movement none.</summary>
    private static readonly TimeSpan Wheel = TimeSpan.FromMilliseconds(350);

    /// <summary>A held key turns pages faster than leaves come down. Then only the pages change.</summary>
    private static readonly TimeSpan Held = TimeSpan.FromMilliseconds(120);

    /// <summary>Nobody waits for a card that draws fewer pictures in a second.</summary>
    private const double Slowest = 15;

    /// <summary>A leaf between two places. Its corner is at X and Y, from the top of the spine.</summary>
    private struct Leaf
    {
        /// <summary>The page to the right before the leaf has turned.</summary>
        public int From;
        public double X, Y;

        /// <summary>Where the corner was when it lay.</summary>
        public double Corner;
    }

    /// <summary>A leaf on its way to one of the sides.</summary>
    private sealed class Run
    {
        public Leaf Start;
        public Point End;
        public bool IsArc;
        public TimeSpan? Begun;
        public double Seconds;
        public int Frames;
    }

    /// <summary>A leaf that the mouse holds.</summary>
    private sealed class Drag
    {
        public Leaf Leaf;
        public bool IsForward, HasMoved;

        /// <summary>There is no page on that side.</summary>
        public bool IsStuck;
        public Point Start;
        public double Last, Speed;
        public readonly Stopwatch Since = Stopwatch.StartNew();
    }

    private sealed class Live
    {
        public BitmapSource? Picture;
        public CancellationTokenSource? Work;
    }

    private readonly DrawingVisual _under = new(), _over = new(), _rolling = new();
    private readonly ContainerVisual _strip = new();
    private readonly DrawingVisual[] _slots = { new(), new(), new(), new() };
    private readonly Dictionary<int, Live> _live = new();
    private RollEffect? _roll;
    private Rect _page;
    private int _now;
    private Leaf? _leaf;
    private Run? _run;
    private Drag? _drag;
    private bool _isTicking, _isSlow, _wantsTwo;
    private Turning _turning;
    private DateTime _wheel, _turned;

    /// <summary>A turn that waits for its pages: nobody sees pages without text.</summary>
    private bool? _awaited;
    private string _drawn = "";

    public SpreadView(PageSource source, bool isTwo, Turning turning) : base(source)
    {
        (_wantsTwo, _turning) = (isTwo, turning);
        foreach (var slot in _slots)
        {
            _strip.Children.Add(slot);
            RenderOptions.SetBitmapScalingMode(slot, BitmapScalingMode.NearestNeighbor);
        }
        foreach (var part in new Visual[] { _under, _strip, _over, _rolling }) Desk.Parts.Add(part);
        Desk.SizeChanged += (_, _) => Arrange();
    }

    public override void Leave()
    {
        foreach (var live in _live.Values) live.Work?.Cancel();
        _live.Clear();
        (_roll, _rolling.Effect) = (null, null);
        Desk.Parts.Clear();
        Tick(false);
    }

    public override void SetPlan(PagePlan plan, Paper paper)
    {
        (Plan, Paper, _run, _leaf) = (plan, paper, null, null);
        // What was drawn stays on the screen until the new one is there
        RedrawPages();
        Arrange();
    }

    public void SetTurning(Turning turning) => _turning = turning;

    public void SetTwo(bool isTwo)
    {
        int page = Page;
        _wantsTwo = isTwo;
        Arrange();
        Open(page);
    }

    public override void ShowFound(string words, Place? now)
    {
        if (words == Words) return;
        Words = words;
        RedrawPages();
    }

    // ── Where the book is ──

    private bool IsTwo => _wantsTwo && Desk.ActualWidth >= Narrow;
    private int Leaves => IsTwo ? 2 : 1;

    /// <summary>The largest number of the page to the right; that page can be missing.</summary>
    private int Last => IsTwo ? Even(Math.Max(0, Count - 1)) : Math.Max(0, Count - 1);

    private static int Even(int page) => page + page % 2;

    public override int Page => IsTwo && _now > 0 ? _now - 1 : _now;
    public override int EndPage => Math.Max(0, Math.Min(_now, Count - 1));
    public override Place? Place => Page > 0 && Page < Count ? Plan.Places[Page] : null;

    /// <summary>The pair in which a page is.</summary>
    private int RightOf(int page) => Math.Min(IsTwo ? Even(page) : page, Last);

    private void Arrange()
    {
        double width = Desk.ActualWidth, height = Desk.ActualHeight;
        if (width < 2 || height < 2) return;
        double by = Math.Max(0.05, Math.Min((width - 56) / Leaves / PageSize.Width, (height - 40) / PageSize.Height));
        // A page has as many points on the screen as its picture, which begins with the width. One row more or less, and the
        // card would mix rows: small letters lose their thin parts
        double points = Math.Floor(PageSize.Width * by * Density), wide = points / Density, high = Math.Round(PageSize.Height * points / PageSize.Width) / Density;
        var old = _page;
        _page = new Rect(Whole(IsTwo ? width / 2 : (width - wide) / 2), Whole((height - high) / 2), wide, high);
        _now = RightOf(_now);
        if (old.Size != _page.Size) RedrawPages(); else Want();
        _drawn = "";
        Show();
        if (old != _page) TellMoved();
    }

    // ── Pages that are kept ──

    private void RedrawPages()
    {
        foreach (var live in _live.Values)
        {
            live.Work?.Cancel();
            live.Work = null;
        }
        Want();
    }

    /// <summary>Draws what is seen, and what is behind the next leaf in both directions. The rest is given back.</summary>
    private void Want()
    {
        if (_page.Width < 1 || Count == 0) return;
        int turned = _leaf?.From ?? _now, low = Math.Min(_now, turned) - 3, high = Math.Max(_now, turned) + 3;
        foreach (int far in _live.Keys.Where(n => n < low || n > high).ToList())
        {
            _live[far].Work?.Cancel();
            _live.Remove(far);
        }
        foreach (int page in new[] { _now, _now - 1, _now + 1, _now + 2, _now - 2, _now - 3 })
        {
            if (page < 0 || page >= Count) continue;
            if (!_live.TryGetValue(page, out var live)) _live[page] = live = new Live();
            if (live.Work == null) Fetch(live, page);
        }
    }

    private async void Fetch(Live live, int page)
    {
        var cancel = (live.Work = new CancellationTokenSource()).Token;
        try
        {
            var picture = await Source.PictureAsync(page, (int)Math.Round(_page.Width * Density), (int)Math.Round(_page.Height * Density), Words, Clear("AccentAmber", 0.4), cancel);
            if (cancel.IsCancellationRequested) return;
            live.Picture = picture;
        }
        catch (OperationCanceledException) { return; }
        catch (Exception ex)
        {
            ProblemLog.Error("pages", ex);
            live.Picture = Blank();
        }
        _drawn = "";
        Show();
        if (_awaited is not { } forward) return;
        _awaited = null;
        Turn(forward);
    }

    /// <summary>Whether the pages that are seen with this one to the right are drawn.</summary>
    private bool IsReady(int right) => Enumerable.Range(Math.Max(0, right + 1 - Leaves), Math.Min(Leaves, right + 1)).Where(n => n < Count).All(n => PictureOf(n) != null);

    private BitmapSource? PictureOf(int? page) => page is { } n && _live.TryGetValue(n, out var live) ? live.Picture : null;

    // ── Drawing ──

    private Turning Kind => _turning == Turning.Leaf && (_isSlow || !RollEffect.CanRun) ? Turning.Slide : _turning;

    private void Show()
    {
        if (_page.Width < 1 || Count == 0) return;
        // The leaf that is on its way, when there is a page behind it
        var leaf = _leaf is { } l && l.From + Leaves <= Last ? _leaf : null;
        int from = leaf?.From ?? _now;
        int? left = IsTwo && from > 0 ? from - 1 : null, right = leaf == null ? null : from + Leaves, back = leaf != null && IsTwo ? from + 1 : null;
        bool isRolling = leaf != null && Kind == Turning.Leaf;
        string now = $"{from} {leaf != null} {isRolling}";
        if (now != _drawn)
        {
            _drawn = now;
            DrawBook(from);
            // In the order in which they slide by
            int?[] order = IsTwo ? new[] { left, from, back, right } : new[] { from, right, null, null };
            for (int n = 0; n < _slots.Length; n++) DrawSlot(_slots[n], order[n], n * _page.Width);
            if (isRolling) PrepareRoll(left, right, from, back);
            (_strip.Opacity, _under.Opacity, _over.Opacity) = isRolling ? (0, 0, 0) : (1, 1, 1);
            if (!isRolling) using (_rolling.RenderOpen()) { }
        }
        double turned = leaf is { } way ? Math.Max(0, Math.Min(1, (_page.Width - way.X) / (2 * _page.Width))) : 0;
        _strip.Offset = new Vector(Whole(_page.X - (IsTwo ? _page.Width : 0) - turned * Leaves * _page.Width), _page.Y);
        _strip.Clip = new RectangleGeometry(new Rect(turned * Leaves * _page.Width, 0, Leaves * _page.Width, _page.Height));
        if (isRolling) RollTo(leaf!.Value, turned);
    }

    private void DrawSlot(DrawingVisual slot, int? page, double x)
    {
        using var to = slot.RenderOpen();
        if (page is not { } n) return;
        var area = new Rect(x, 0, _page.Width, _page.Height);
        to.DrawRectangle(Paper.Back, null, area);
        if (PictureOf(n) is { } picture) to.DrawImage(picture, area);
    }

    /// <summary>How much darker a page is at a distance from the spine, as in the shader.</summary>
    private double Fold(double x) => (Math.Exp(-x / (_page.Width * 0.045)) * 0.20 + Math.Exp(-x / (_page.Width * 0.16)) * 0.07) * (IsTwo ? 1 : 0.45);

    private (double Left, double Right) Stacks(int from)
    {
        double part = (double)from / Math.Max(1, Last);
        return (from > 0 && IsTwo ? 2 + 7 * part : 0, from < Last ? 2 + 7 * (1 - part) : 0);
    }

    /// <summary>The desk with the shadow of the book, the edges of the pages below, and the fold. The same as in page.hlsl.</summary>
    private void DrawBook(int from)
    {
        bool hasLeft = IsTwo && from > 0;
        var (left, right) = Stacks(from);
        double x0 = hasLeft ? _page.X - _page.Width : _page.X, x1 = _page.Right;
        var book = new Rect(x0, _page.Y, x1 - x0, _page.Height);
        using (var to = _under.RenderOpen())
        {
            var area = Rect.Inflate(book, 0, 4);
            to.DrawRectangle(Shade(0.17), null, area);
            DrawShadow(to, area, 0.17, 12, 48);
            foreach (var (wide, sign, edge) in new[] { (left, -1, x0), (right, 1, x1) })
                for (int n = 0; n < wide; n++)
                {
                    double gone = (n + 0.5) * 0.35;
                    var place = new Rect(sign > 0 ? edge + n : edge - n - 1, _page.Y + gone, 1, Math.Max(0, _page.Height - 2 * gone));
                    to.DrawRectangle(Paper.Back, null, place);
                    to.DrawRectangle(Edge(n % 2 == 0 ? 0.40 : 0.20), null, place);
                }
        }
        using (var to = _over.RenderOpen())
        {
            if (hasLeft) to.DrawRectangle(FoldBrush(true), null, new Rect(x0, _page.Y, _page.Width, _page.Height));
            to.DrawRectangle(FoldBrush(false), null, new Rect(_page.X, _page.Y, _page.Width, _page.Height));
        }
    }

    private static SolidColorBrush Edge(double part)
    {
        var brush = new SolidColorBrush(Colors.Gray) { Opacity = part };
        brush.Freeze();
        return brush;
    }

    private LinearGradientBrush FoldBrush(bool isLeft)
    {
        var stops = new[] { 0, 0.02, 0.045, 0.08, 0.12, 0.18, 0.26, 0.38, 0.55, 0.75, 1 }.Select(at => new GradientStop(Shade(Fold(at * _page.Width)).Color, isLeft ? 1 - at : at));
        var brush = new LinearGradientBrush(new GradientStopCollection(stops), new Point(0, 0), new Point(1, 0));
        brush.Freeze();
        return brush;
    }

    private void PrepareRoll(int? left, int? right, int front, int? back)
    {
        _rolling.Effect = _roll ??= new RollEffect();
        int?[] pages = { left, right, front, back };
        for (int n = 0; n < pages.Length; n++) _roll.SetValue(RollEffect.Pages[n], BrushOf(pages[n]));
        var (wideLeft, wideRight) = Stacks(front);
        _roll.SetValue(RollEffect.Room, new Point(Desk.ActualWidth, Desk.ActualHeight));
        _roll.SetValue(RollEffect.Origin, _page.TopLeft);
        _roll.SetValue(RollEffect.Size, new Point(_page.Width, _page.Height));
        _roll.SetValue(RollEffect.About, new Point4D(IsTwo ? 0 : 1, front > 0 ? 1 : 0, wideLeft, wideRight));
        _roll.SetValue(RollEffect.Paper, Paper.Back.Color);
        using var to = _rolling.RenderOpen();
        to.DrawRectangle(Paper.Back, null, new Rect(Desk.RenderSize));
    }

    private System.Windows.Media.Brush BrushOf(int? page)
    {
        System.Windows.Media.Brush brush = PictureOf(page) is { } picture ? new ImageBrush(picture) { Stretch = Stretch.Fill } : new ImageBrush(Blank()) { Stretch = Stretch.Fill };
        brush.Freeze();
        return brush;
    }

    private BitmapSource Blank()
    {
        var color = Paper.Back.Color;
        var blank = BitmapSource.Create(1, 1, 96, 96, PixelFormats.Bgr32, null, new[] { color.B, color.G, color.R, (byte)255 }, 4);
        blank.Freeze();
        return blank;
    }

    /// <summary>Where the cylinder stands over which the leaf rolls, when its corner is at a place.</summary>
    private void RollTo(Leaf leaf, double turned)
    {
        double wide = _page.Width, high = _page.Height;
        double radius = Math.Max(0.6, wide * 0.115 * Math.Min(1, turned * 5) * Math.Min(1, (1 - turned) * 3.2));
        double aside = wide - leaf.X, down = leaf.Corner - leaf.Y, length = Math.Max(1, Math.Sqrt(aside * aside + down * down));
        double angle = Math.Atan2(down, Math.Max(1, aside)), limit = Math.PI / 5;
        double Need(double a) => a > 0 ? high * Math.Sin(a) : 0;
        double Stand(double a) => wide * Math.Cos(a) + leaf.Corner * Math.Sin(a) - (length + Math.PI * radius) / 2;
        // A steeper leaf would come off the spine
        for (int n = 0; n < 6; n++)
        {
            angle = Math.Max(-limit, Math.Min(limit, angle));
            if (Stand(angle) >= Need(angle) || Stand(angle) < 0) break;
            limit *= 0.7;
        }
        _roll!.SetValue(RollEffect.Normal, new Point(Math.Cos(angle), Math.Sin(angle)));
        _roll.SetValue(RollEffect.Roll, new Point(Math.Max(Stand(angle), Need(angle) - Math.PI * radius / 2), radius));
    }

    // ── Turning ──

    public override void Go(Goal goal) => Open(goal.Place is { } place ? Plan.PageOf(place) : goal.Page);

    /// <summary>Opens the book at a page, without a leaf.</summary>
    private void Open(int page)
    {
        _awaited = null;
        (_run, _leaf, _now) = (null, null, RightOf(page));
        Want();
        Show();
        TellMoved();
    }

    public override void Turn(bool forward)
    {
        if (_drag != null || (forward ? _now + Leaves > Last : _now < Leaves)) return;
        int to = forward ? _now + Leaves : _now - Leaves;
        bool isHeld = DateTime.UtcNow - _turned < Held;
        if (!IsReady(to)) { _awaited = forward; return; }
        _turned = DateTime.UtcNow;
        // The next key does not wait until the leaf has come down
        if (_run != null || isHeld || !IsMoving || Kind == Turning.None) { Open(to); return; }
        double corner = _page.Height * 0.9;
        Settle(new Leaf { From = forward ? _now : to, X = forward ? _page.Width : -_page.Width, Y = corner, Corner = corner }, forward, true, Kind == Turning.Slide ? 0.26 : 0.62);
    }

    /// <summary>The leaf comes down on one of the sides.</summary>
    private void Settle(Leaf leaf, bool forward, bool isArc, double seconds)
    {
        _now = forward ? leaf.From + Leaves : leaf.From;
        _leaf = leaf;
        _run = new Run { Start = leaf, End = new Point(forward ? -_page.Width : _page.Width, leaf.Corner), IsArc = isArc, Seconds = seconds };
        Want();
        TellMoved();
        Show();
        Tick(true);
    }

    private void Tick(bool on)
    {
        if (on == _isTicking) return;
        _isTicking = on;
        if (on) CompositionTarget.Rendering += OnFrame; else CompositionTarget.Rendering -= OnFrame;
    }

    private static double Ease(double t) => t < 0.5 ? 4 * t * t * t : 1 - Math.Pow(2 - 2 * t, 3) / 2;

    private void OnFrame(object? sender, EventArgs e)
    {
        if (_run is not { } run) { Tick(false); return; }
        var now = ((RenderingEventArgs)e).RenderingTime;
        run.Begun ??= now;
        double passed = (now - run.Begun.Value).TotalSeconds, part = Math.Min(1, passed / run.Seconds);
        if (part >= 1)
        {
            if (run.Frames < Slowest * passed && Kind == Turning.Leaf) _isSlow = true;
            (_run, _leaf) = (null, null);
            Want();
            Show();
            return;
        }
        run.Frames++;
        double by = Ease(part);
        var leaf = run.Start;
        leaf.X += (run.End.X - leaf.X) * by;
        leaf.Y += (run.End.Y - leaf.Y) * by;
        if (run.IsArc) leaf.Y -= Math.Sin(Math.PI * by) * _page.Height * 0.16;
        _leaf = leaf;
        Show();
    }

    // ── The mouse ──

    private Point InBook(MouseEventArgs e) => e.GetPosition(Desk) - (Vector)_page.TopLeft;

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        e.Handled = true;
        Focus();
        if (_run != null) return;
        var at = InBook(e);
        bool forward = IsTwo ? at.X > 0 : at.X > _page.Width * 0.35;
        double corner = at.Y > _page.Height / 2 ? _page.Height : 0;
        _drag = new Drag { Leaf = new Leaf { From = forward ? _now : _now - Leaves, X = forward ? _page.Width : -_page.Width, Y = corner, Corner = corner }, IsForward = forward, IsStuck = forward ? _now + Leaves > Last : _now < Leaves, Start = at };
        Desk.CaptureMouse();
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        var at = InBook(e);
        if (_drag is not { } drag)
        {
            bool isEdge = at.Y > 0 && at.Y < _page.Height && Math.Abs(at.X) < _page.Width && Math.Abs(at.X) > _page.Width * 0.82 && (IsTwo || at.X > 0);
            Desk.Cursor = isEdge ? Cursors.Hand : null;
            return;
        }
        // The leaf follows the mouse
        var gone = at - drag.Start;
        drag.HasMoved |= Math.Abs(gone.X) > 4;
        if (!drag.HasMoved || drag.IsStuck || Kind == Turning.None) return;
        double wide = _page.Width, high = _page.Height, reach = 1.9 * wide, side = drag.IsForward ? wide : -wide;
        double place = side + gone.X * reach / Math.Max(1, drag.IsForward ? drag.Start.X + wide * 0.9 : wide * 0.9 - drag.Start.X);
        drag.Leaf.X = Math.Max(-wide, Math.Min(wide, place));
        double lift = Math.Min(high * 0.12, Math.Abs(drag.Leaf.X - side) * 0.15);
        drag.Leaf.Y = drag.Leaf.Corner + gone.Y * 0.8 - (drag.Leaf.Corner > 0 ? lift : -lift);
        drag.Speed = (gone.X - drag.Last) / Math.Max(0.001, drag.Since.Elapsed.TotalSeconds);
        drag.Last = gone.X;
        drag.Since.Restart();
        _leaf = drag.Leaf;
        Desk.Cursor = Cursors.SizeWE;
        Show();
    }

    /// <summary>Before the middle the leaf goes back, unless it was thrown.</summary>
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e) => Release(isClick: true);

    protected override void OnLostMouseCapture(MouseEventArgs e) => Release(isClick: false);

    private void Release(bool isClick)
    {
        if (_drag is not { } drag) return;
        _drag = null;
        Desk.ReleaseMouseCapture();
        Desk.Cursor = null;
        if (!drag.HasMoved || drag.IsStuck || Kind == Turning.None)
        {
            _leaf = null;
            if (isClick) Click(drag);
            return;
        }
        double speed = drag.Since.ElapsedMilliseconds < 80 ? drag.Speed : 0;
        Settle(drag.Leaf, Math.Abs(speed) > 600 ? speed < 0 : drag.Leaf.X < 0, false, 0.42);
    }

    /// <summary>A click follows a link, or turns the page.</summary>
    private async void Click(Drag drag)
    {
        double by = PageSize.Width / _page.Width;
        bool isLeft = IsTwo && drag.Start.X < 0;
        int page = isLeft ? _now - 1 : _now;
        try
        {
            var text = page >= 0 && page < Count ? await Source.TextAsync(page) : null;
            if (text?.Link(new Point((isLeft ? drag.Start.X + _page.Width : drag.Start.X) * by, drag.Start.Y * by)) is { } link) Follow(link); else Turn(drag.IsForward);
        }
        catch (OperationCanceledException) { }
    }

    protected override void OnPreviewMouseWheel(MouseWheelEventArgs e)
    {
        e.Handled = true;
        if (Math.Abs(e.Delta) < 4 || DateTime.UtcNow - _wheel < Wheel) return;
        _wheel = DateTime.UtcNow;
        Turn(e.Delta < 0);
    }

    protected override void OnDpiChanged(DpiScale oldDpi, DpiScale newDpi)
    {
        base.OnDpiChanged(oldDpi, newDpi);
        _page = default;
        Arrange();
    }
}
