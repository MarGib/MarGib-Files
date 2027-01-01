using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Automation.Peers;
using System.Windows.Media;
using MarGibFiles.Books;

namespace MarGibFiles.Controls;

internal enum FitKind { Auto, Width, Page, Exact }

/// <summary>How large the pages are. Auto is a comfortable width that never leaves the window.</summary>
internal readonly struct Fit : IEquatable<Fit>
{
    public readonly FitKind Kind;
    public readonly double Scale;
    public Fit(FitKind kind) => (Kind, Scale) = (kind, 0);
    public Fit(double scale) => (Kind, Scale) = (FitKind.Exact, scale);
    public bool Equals(Fit other) => Kind == other.Kind && Scale == other.Scale;

    public override string ToString() => Kind == FitKind.Exact ? Scale.ToString("0.###", CultureInfo.InvariantCulture) : Kind.ToString().ToLowerInvariant();

    public static Fit Read(string? text) => text switch
    {
        "width" => new(FitKind.Width),
        "page" => new(FitKind.Page),
        _ => double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out double scale) && scale is >= 0.1 and <= 8 ? new(scale) : new(FitKind.Auto)
    };
}

/// <summary>Where to go: a page, or a place in the text. A place that was found by its words is shown with the text above it.</summary>
internal readonly struct Goal
{
    public readonly int Page;
    public readonly Place? Place;
    public readonly bool IsHit;
    private Goal(int page, Place? place, bool isHit) => (Page, Place, IsHit) = (page, place, isHit);

    public static Goal To(int page) => new(page, null, false);

    /// <param name="place">None is the cover.</param>
    public static Goal To(Place? place, bool isHit = false) => new(0, place, isHit);
}

/// <summary>What shows the pages of a book or a PDF file.</summary>
internal abstract class PagesView : System.Windows.Controls.Grid
{
    /// <summary>A surface that draws itself from ready parts. It takes the mouse also where nothing is drawn.</summary>
    protected sealed class Surface : FrameworkElement
    {
        public readonly VisualCollection Parts;
        public Surface()
        {
            Parts = new VisualCollection(this);
            (ClipToBounds, Focusable) = (true, false);
        }
        protected override int VisualChildrenCount => Parts.Count;
        protected override Visual GetVisualChild(int index) => Parts[index];
        protected override void OnRender(DrawingContext to) => to.DrawRectangle(System.Windows.Media.Brushes.Transparent, null, new Rect(RenderSize));
    }

    private sealed class Peer : FrameworkElementAutomationPeer
    {
        public Peer(PagesView owner) : base(owner) { }
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Document;
        protected override string GetClassNameCore() => "Pages";
        protected override bool IsControlElementCore() => true;
        protected override bool IsContentElementCore() => true;
        // What is inside are only pictures
        protected override List<AutomationPeer> GetChildrenCore() => new();
    }

    protected readonly Surface Desk = new();
    protected readonly PageSource Source;
    protected PagePlan Plan = new();
    protected Paper Paper = Paper.White;

    /// <summary>Words that are marked on the pages, as <see cref="BookSearch"/> writes them.</summary>
    protected string Words = "";

    /// <summary>Another page is seen, or the same one at another place.</summary>
    public event Action? Moved;

    /// <summary>A link was clicked, and these are its words.</summary>
    public event Action<LinkTarget, string>? Followed;

    protected PagesView(PageSource source)
    {
        Source = source;
        (Focusable, FocusVisualStyle) = (true, null);
        Children.Add(Desk);
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);
    protected void TellMoved() => Moved?.Invoke();
    protected void Follow((LinkTarget Target, string Words) link) => Followed?.Invoke(link.Target, link.Words);

    /// <summary>The first and the last page that is seen.</summary>
    public abstract int Page { get; }
    public virtual int EndPage => Page;

    /// <summary>Where the reader is in the text. None is the cover.</summary>
    public abstract Place? Place { get; }
    public abstract void SetPlan(PagePlan plan, Paper paper);
    public abstract void Go(Goal goal);
    public abstract void Turn(bool forward);

    /// <summary>The key is still down from before. Time between two of its signals would tell it wrongly on a slow screen.</summary>
    public bool IsHeld;
    public abstract void ShowFound(string words, Place? now);

    /// <summary>Gives back what is kept in memory.</summary>
    public abstract void Leave();

    protected int Count => Plan.Count;
    protected double Density => VisualTreeHelper.GetDpi(this).DpiScaleX;

    /// <summary>To a whole point of the screen, otherwise letters are blurred.</summary>
    protected double Whole(double length) => Math.Round(length * Density) / Density;

    protected static bool IsMoving => SystemParameters.ClientAreaAnimation;

    /// <summary>A color of the theme that is see-through.</summary>
    protected SolidColorBrush Clear(string name, double opacity)
    {
        var brush = new SolidColorBrush((FindResource(name) as SolidColorBrush)?.Color ?? default) { Opacity = opacity };
        brush.Freeze();
        return brush;
    }

    private static readonly SolidColorBrush[] Shades = Enumerable.Range(0, 256).Select(n => { var b = new SolidColorBrush(System.Windows.Media.Color.FromArgb((byte)n, 0, 0, 0)); b.Freeze(); return b; }).ToArray();
    protected static SolidColorBrush Shade(double opacity) => Shades[(int)Math.Round(255 * Math.Max(0, Math.Min(1, opacity)))];

    /// <summary>A shadow that grows weaker with the distance from the edge.</summary>
    protected static void DrawShadow(DrawingContext to, Rect area, double opacity, double reach, double wide)
    {
        for (int n = 0; n < wide; n++)
        {
            var pen = new System.Windows.Media.Pen(Shade(opacity * Math.Exp(-(n + 0.5) / reach)), 1);
            pen.Freeze();
            to.DrawRoundedRectangle(null, pen, Rect.Inflate(area, n + 0.5, n + 0.5), n + 0.5, n + 0.5);
        }
    }
}
