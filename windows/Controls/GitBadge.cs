using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Automation.Peers;
using System.Windows.Automation.Provider;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Brush = System.Windows.Media.Brush;
using Panel = System.Windows.Controls.Panel;
using Pen = System.Windows.Media.Pen;
using Point = System.Windows.Point;
using Size = System.Windows.Size;

namespace MarGibFiles.Controls;

/// <summary>Small pictures for Git, drawn with one line in the color of the text beside them.</summary>
internal static class GitShapes
{
    public static readonly Geometry Branch = Parse("M4,2.6 A1.7,1.7 0 1 0 4,6 A1.7,1.7 0 1 0 4,2.6 M4,6 V11.4 M4,11.4 A1.7,1.7 0 1 0 4,14.8 A1.7,1.7 0 1 0 4,11.4 M11,2.6 A1.7,1.7 0 1 0 11,6 A1.7,1.7 0 1 0 11,2.6 M11,6 C11,9.4 4,8 4,11.4");
    public static readonly Geometry Cloud = Parse("M4.2,12.5 H11.2 A2.9,2.9 0 0 0 11.7,6.8 A4,4 0 0 0 4,6.2 A3.2,3.2 0 0 0 4.2,12.5 Z");
    public static readonly Geometry Laptop = Parse("M3.2,4 H12.8 V10.6 H3.2 Z M1.4,13 H14.6");
    public static readonly Geometry Folder = Parse("M2,4.4 H6.4 L7.8,6 H14 V12.8 H2 Z");
    public static readonly Geometry Shield = Parse("M8,2.2 L13,4 V8 C13,11 10.8,13 8,14 C5.2,13 3,11 3,8 V4 Z M8,5.4 V8.8 M8,11 V11.1");
    public static readonly Geometry Archive = Parse("M3,3.6 H13 V13.4 H3 Z M8,3.6 V4.8 M8,6.4 V7.6 M7,9.4 H9 V11.2 H7 Z");
    public static readonly Geometry Lock = Parse("M4,7.4 H12 V13.4 H4 Z M5.6,7.4 V5.4 A2.4,2.4 0 0 1 10.4,5.4 V7.4");

    public static readonly Geometry Tag = Parse("M2.4,2.4 H8 L14,8.4 L8.4,14 L2.4,8 Z M5.4,5.4 V5.5");
    public static readonly Geometry Check = Parse("M3,8.4 L6.4,11.8 L13,4.6");
    public static readonly Geometry Fold = Parse("M4,6.4 L8,10.4 L12,6.4");
    public static readonly Geometry Unfold = Parse("M6.4,4 L10.4,8 L6.4,12");

    private static Geometry Parse(string data) { var g = Geometry.Parse(data); g.Freeze(); return g; }

    /// <param name="x">The left side of a square in the middle of the line.</param>
    public static void Draw(DrawingContext dc, Geometry shape, double x, double middle, double size, Brush brush)
    {
        double scale = size / 16;
        dc.PushTransform(new MatrixTransform(scale, 0, 0, scale, x, middle - 8.2 * scale));
        dc.DrawGeometry(null, new Pen(brush, 1.35 / scale) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round, LineJoin = PenLineJoin.Round }, shape);
        dc.Pop();
    }
}

/// <summary>
/// A small button behind the path of a panel, made of words, numbers and signs. When there is less room, the less important
/// parts go first.
/// </summary>
internal abstract class PathBadge : FrameworkElement
{
    protected const double Pad = 9, Gap = 6;
    private const double Tall = 24, Icon = 14, SwitchWidth = 28, FontSize = 12;
    private static TextPainter Regular => ProgramFonts.Regular;
    private static TextPainter Semibold => ProgramFonts.Semibold;
    private bool _isHovered;
    private int _level;

    protected PathBadge()
    {
        Visibility = Visibility.Collapsed;
        Cursor = System.Windows.Input.Cursors.Hand;
        VerticalAlignment = VerticalAlignment.Center;
        ToolTipService.SetInitialShowDelay(this, 700);
    }

    /// <summary>Clicked with the mouse or by a screen reader.</summary>
    public event EventHandler? Click;

    private bool _isActive;
    /// <summary>In the panel that commands work on it has the color of the theme.</summary>
    public bool IsActive { get => _isActive; set { if (_isActive != value) { _isActive = value; InvalidateVisual(); } } }

    /// <summary>It has something to show.</summary>
    /// <param name="about">For the tooltip and a screen reader.</param>
    protected void Appear(string about, string name)
    {
        ToolTip = about;
        System.Windows.Automation.AutomationProperties.SetName(this, name.Replace("\n", ", "));
        Visibility = Visibility.Visible;
        InvalidateMeasure();
        InvalidateVisual();
    }

    // ── Parts that fit ──

    protected sealed class Part { public string? Text; public Geometry? Shape; public bool? Switch; public bool IsDot, IsBold, IsLine; public string Color = "TextPrimary"; public double Width; }

    /// <param name="level">0 is everything, and the last level only what cannot be left out.</param>
    protected abstract List<Part> PartsOf(int level);

    private double Dip => VisualTreeHelper.GetDpi(this).PixelsPerDip;

    /// <summary>The width of each level, from the most to the least.</summary>
    public double WidthAt(int level) => Measured(level, Dip).Sum(p => p.Width + Gap) - Gap + Pad * 2;

    private List<Part> Measured(int level, double dip)
    {
        var parts = PartsOf(level);
        foreach (var p in parts) p.Width = p.Switch != null ? SwitchWidth : p.IsLine ? 1 : p.IsDot ? 8 : p.Shape != null ? Icon : (p.IsBold ? Semibold : Regular).Measure(p.Text!, FontSize, dip);
        return parts;
    }

    public const int Levels = 5;
    public int Level { get => _level; set { if (_level != value) { _level = value; InvalidateMeasure(); InvalidateVisual(); } } }

    protected override Size MeasureOverride(Size available) => new(WidthAt(_level), Tall);

    protected override void OnRender(DrawingContext dc)
    {
        double dip = Dip, middle = ActualHeight / 2, x = Pad;
        Brush Color(string key) => (Brush)FindResource(key);
        var border = new Pen(Color(_isActive || _isHovered ? "AccentBlue" : "BorderControl"), 1);
        dc.DrawRoundedRectangle(Color(_isHovered ? "BgSurfaceHover" : "BgSurface"), border, new Rect(0.5, 0.5, Math.Max(0, ActualWidth - 1), Math.Max(0, ActualHeight - 1)), Tall / 2, Tall / 2);
        foreach (var p in Measured(_level, dip))
        {
            var brush = Color(p.Color);
            if (p.Switch is { } isOn)
            {
                // The same switch as in the settings, only smaller
                dc.DrawRoundedRectangle(isOn ? Color("ButtonBg") : null, new Pen(Color(isOn ? "ButtonBg" : "TextMuted"), 1.2), new Rect(x, middle - 7, SwitchWidth, 14), 7, 7);
                dc.DrawEllipse(Color(isOn ? "ButtonText" : "TextMuted"), null, new Point(isOn ? x + SwitchWidth - 7 : x + 7, middle), 4.2, 4.2);
            }
            else if (p.IsLine) dc.DrawLine(new Pen(brush, 1), new Point(x + 0.5, middle - 7), new Point(x + 0.5, middle + 7));
            else if (p.IsDot) dc.DrawEllipse(brush, null, new Point(x + 4, middle), 4, 4);
            else if (p.Shape != null)
            {
                GitShapes.Draw(dc, p.Shape, x - 1, middle, 16, brush);
            }
            else (p.IsBold ? Semibold : Regular).Draw(dc, p.Text!, x, middle, p.Width + 1, FontSize, brush, dip);
            x += p.Width + Gap;
        }
    }

    protected override void OnMouseEnter(System.Windows.Input.MouseEventArgs e) { base.OnMouseEnter(e); _isHovered = true; InvalidateVisual(); }
    protected override void OnMouseLeave(System.Windows.Input.MouseEventArgs e) { base.OnMouseLeave(e); _isHovered = false; ToolTipService.SetIsEnabled(this, true); InvalidateVisual(); }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        e.Handled = true;
        ToolTipService.SetIsEnabled(this, false); // it would cover the menu
        double x = Pad, at = e.GetPosition(this).X;
        foreach (var p in Measured(_level, Dip))
        {
            if (p.Switch != null && at > x - Pad && at < x + p.Width + Gap / 2) { Switched(); return; }
            x += p.Width + Gap;
        }
        Click?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>The switch in it was clicked.</summary>
    protected virtual void Switched() { }
    protected virtual bool? IsSwitchedOn => null;

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed class Peer : FrameworkElementAutomationPeer, IInvokeProvider, IToggleProvider
    {
        public Peer(PathBadge owner) : base(owner) { }
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Button;
        protected override string GetClassNameCore() => Owner.GetType().Name;
        public override object? GetPattern(PatternInterface pattern) => pattern == PatternInterface.Invoke || pattern == PatternInterface.Toggle && Badge.IsSwitchedOn != null ? this : base.GetPattern(pattern);
        void IInvokeProvider.Invoke() => Owner.Dispatcher.BeginInvoke(new Action(() => Badge.Click?.Invoke(Badge, EventArgs.Empty)));
        private PathBadge Badge => (PathBadge)Owner;
        System.Windows.Automation.ToggleState IToggleProvider.ToggleState => Badge.IsSwitchedOn == true ? System.Windows.Automation.ToggleState.On : System.Windows.Automation.ToggleState.Off;
        void IToggleProvider.Toggle() => Owner.Dispatcher.BeginInvoke(new Action(() => Badge.Switched()));
    }
}

/// <summary>
/// The branch of a repository behind the path of a panel: its name, how many files have changed, what waits to be sent
/// and to be got, and where the repository lives. When there is less room, the less important parts go first.
/// </summary>
internal sealed class GitBadge : PathBadge
{
    private const int ShortestName = 8;
    private GitState? _state;
    private string _name = "";
    private int _count, _ahead, _behind;
    private bool _isKnown, _hasConflict, _isPartial;
    private Geometry? _place;
    /// <summary>Set only for an archive.</summary>
    private string? _files;

    public void Show(GitState? state)
    {
        (_state, _files) = (state, null);
        if (state == null) { Visibility = Visibility.Collapsed; return; }
        var status = state.Status;
        // Without Git there is only this to say; a click helps
        _name = GitService.IsMissing ? T("Git is not installed") : state.BranchName;
        _isKnown = status != null;
        _count = status?.Changes.Count ?? 0;
        _hasConflict = status?.Changes.Any(c => c.Sign == GitSign.Conflict) == true;
        _isPartial = status?.IsPartial == true;
        (_ahead, _behind) = status?.Distance ?? (0, 0);
        _place = state.Problem?.Reason switch
        {
            GitReason.NotTrusted => GitShapes.Shield, GitReason.NotOwner => GitShapes.Lock,
            _ => state.Address.Kind switch { ServerKind.OnlyHere => GitShapes.Laptop, ServerKind.Folder => GitShapes.Folder, _ => GitShapes.Cloud }
        };
        string about = Describe(state);
        Appear(about, "Git: " + about);
    }

    /// <summary>Which commit a panel shows; a click chooses another one.</summary>
    internal void Show(PastPlace past)
    {
        (_state, _name, _isKnown, _count, _ahead, _behind) = (null, past.Badge, false, 0, 0, 0);
        (_hasConflict, _isPartial, _place, _files) = (false, false, null, null);
        Appear($"{past.Title}\n{PastPlace.ReadOnly}", "Git: " + past.Badge);
    }

    /// <summary>What kind of archive a panel shows, how many files it has, and whether it has a password.</summary>
    internal void Show(ArchivePlace place)
    {
        int files = place.Archive?.Entries.Count(e => !e.IsFolder) ?? 0;
        (_state, _name, _isKnown, _count, _ahead, _behind) = (null, place.Badge, false, 0, 0, 0);
        (_hasConflict, _isPartial, _place, _files) = (false, false, place.Archive?.IsEncrypted == true ? GitShapes.Lock : null, place.Archive == null ? "" : T("Files: {0}", files));
        string about = place.Title + (_files.Length > 0 ? "\n" + _files : "") + (_place != null ? "\n" + T("Protected with a password") : "") + (place.Refusal is { } why ? "\n" + why : "");
        Appear(about, about);
    }

    /// <summary>"GitHub: owner/name", the name of another server, a folder, or only this computer.</summary>
    public static string PlaceOf(GitAddress address) => address.Kind switch
    {
        ServerKind.GitHub => "GitHub: " + address.Name, ServerKind.Server => address.Name, ServerKind.Folder => T("folder on a disk|Git") + ": " + address.Name, _ => T("only on this computer|Git")
    };

    private static string Describe(GitState state)
    {
        var lines = new List<string> { T("Branch: {0}", state.BranchName), PlaceOf(state.Address) };
        if (state.Problem?.Reason == GitReason.NotTrusted) lines.Add(T("This repository has its own programs. Click to decide."));
        else if (GitService.IsMissing) lines.Add(T("Git is not installed"));
        else if (state.Problem?.Reason == GitReason.NotOwner) lines.Add(T("This folder belongs to another user of the computer."));
        else if (state.Status is { } status) lines.Add(status.IsPartial ? T("Large repository") : status.Changes.Count == 0 ? T("no changes|Git") : T("Changed files: {0}", status.Changes.Count));
        var (ahead, behind) = state.Status?.Distance ?? (0, 0);
        if (ahead > 0) lines.Add(T("To push: {0}", ahead));
        if (behind > 0) lines.Add(T("To pull: {0}", behind));
        if (state.Address.Kind != ServerKind.OnlyHere) lines.Add(LastFetch(state));
        return string.Join("\n", lines);
    }

    public static string LastFetch(GitState state) => state.Place.LastFetch is not { } last ? T("The server was not asked yet") : T("Server asked: {0}", last.Date == DateTime.Today ? last.ToString("t") : last.ToString("g"));

    // ── Parts that fit ──

    /// <param name="level">0 is everything; then go: the words "no changes", the middle of the name, the place, the name.</param>
    protected override List<Part> PartsOf(int level)
    {
        string main = IsActive ? "AccentBlue" : "TextSecondary";
        var parts = new List<Part> { new() { Shape = _files != null ? GitShapes.Archive : GitShapes.Branch, Color = main } };
        if (level < 4 && _name.Length > 0) parts.Add(new Part { Text = level >= 2 ? Shortened(_name) : _name, IsBold = true, Color = IsActive ? "AccentBlue" : "TextPrimary" });
        if (_count > 0)
        {
            string color = _hasConflict ? "AccentRed" : "AccentAmber";
            parts.Add(new Part { IsDot = true, Color = color });
            if (level < 4 && !_isPartial) parts.Add(new Part { Text = _count > 9999 ? "9999+" : _count.ToString(), IsBold = true, Color = color });
        }
        if (level < 2 && _files is { Length: > 0 }) parts.Add(new Part { Text = _files, Color = "TextSecondary" });
        if (level < 4)
        {
            if (_isPartial) parts.Add(new Part { Text = level == 0 ? T("Large repository") : "…", Color = "TextSecondary" });
            else if (_isKnown && _count + _ahead + _behind == 0 && level == 0) parts.Add(new Part { Text = T("no changes|Git"), Color = "TextSecondary" });
            if (_ahead > 0) parts.Add(new Part { Text = "↑ " + _ahead, Color = main });
            if (_behind > 0) parts.Add(new Part { Text = "↓ " + _behind, Color = main });
        }
        if (level < 3 && _place != null)
        {
            parts.Add(new Part { IsLine = true, Color = "BorderControl" });
            parts.Add(new Part { Shape = _place, Color = main });
        }
        else if (_place == GitShapes.Shield || _place == GitShapes.Lock) parts.Add(new Part { Shape = _place, Color = main });
        return parts;
    }

    private static string Shortened(string name)
    {
        if (name.Length <= ShortestName + 1) return name;
        const int half = ShortestName / 2;
        return name.Substring(0, half) + "…" + name.Substring(name.Length - half);
    }
}

/// <summary>The path of a panel and the branch right behind it. The path gets shorter first, down to its last part.</summary>
public sealed class PathRow : Panel
{
    private const double Space = 6;

    /// <summary>A button beside the row that gives its place back when the name of the folder would have to be cut.</summary>
    public FrameworkElement? Companion;

    private void MakeRoom(double width)
    {
        if (Companion is not { } button || Path is not { } path) return;
        const double place = 26;
        bool isShown = button.Visibility == Visibility.Visible;
        double needed = path.LeastWidth + (Badge is { } badge ? Space + badge.WidthAt(PathBadge.Levels - 1) : 0);
        bool fits = needed <= (isShown ? width : width - place);
        if (fits != isShown) Dispatcher.BeginInvoke(new Action(() => button.Visibility = fits ? Visibility.Visible : Visibility.Collapsed));
    }

    private PathBar? Path => InternalChildren.OfType<PathBar>().FirstOrDefault();
    private PathBadge? Badge => InternalChildren.OfType<PathBadge>().FirstOrDefault(b => b.Visibility == Visibility.Visible);

    protected override Size MeasureOverride(Size available)
    {
        double width = double.IsInfinity(available.Width) ? 400 : available.Width, height = double.IsInfinity(available.Height) ? 30 : available.Height;
        foreach (UIElement child in InternalChildren) child.Measure(new Size(width, height));
        MakeRoom(width);
        if (Path is { } path && Badge is { } badge)
        {
            double all = path.DesiredSize.Width + Space, least = path.LeastWidth + Space;
            int level = all + badge.WidthAt(0) <= width ? 0 : 1;
            while (level < PathBadge.Levels - 1 && level > 0 && least + badge.WidthAt(level) > width) level++;
            badge.Level = level;
            badge.Measure(new Size(width, height));
            path.Measure(new Size(Math.Max(0, width - badge.DesiredSize.Width - Space), height)); // otherwise it would be cut instead of getting shorter
        }
        return new Size(width, height);
    }

    protected override Size ArrangeOverride(Size size)
    {
        if (Path is not { } path) return size;
        if (Badge is not { } badge) { path.Arrange(new Rect(size)); return size; }
        double wide = Math.Max(0, Math.Min(path.DesiredSize.Width, size.Width - badge.DesiredSize.Width - Space));
        path.Arrange(new Rect(0, 0, wide, size.Height));
        badge.Arrange(new Rect(wide + Space, 0, Math.Min(badge.DesiredSize.Width, Math.Max(0, size.Width - wide - Space)), size.Height));
        return size;
    }

    /// <summary>The free place behind the branch opens the field for a path, as the one behind the path does.</summary>
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        if (e.Handled) return;
        e.Handled = true;
        Path?.ClickEmpty();
    }
}
