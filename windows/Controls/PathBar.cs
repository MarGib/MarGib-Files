using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Input;
using System.Windows.Media;
using Brush = System.Windows.Media.Brush;
using Brushes = System.Windows.Media.Brushes;
using Cursors = System.Windows.Input.Cursors;
using FontFamily = System.Windows.Media.FontFamily;
using MouseEventArgs = System.Windows.Input.MouseEventArgs;
using Point = System.Windows.Point;

namespace MarGibFiles.Controls;

public sealed class PathPart
{
    public PathPart(string label, string target) { Label = label; Target = target; }
    public string Label { get; }
    public string Target { get; }
    internal double Width;
    internal Rect Place;
}

/// <summary>
/// The clickable path above a file list. When it does not fit, its beginning is replaced by "…",
/// which opens the hidden parts. Drawn in one pass, because it changes with every opened folder.
/// </summary>
public sealed class PathBar : FrameworkElement
{
    private const double FontSize = 12.5, Pad = 5, Arrow = 12;
    private static readonly PathPart More = new("…", "");
    private static TextPainter? _regular, _semibold;

    private IReadOnlyList<PathPart> _parts = Array.Empty<PathPart>();
    private int _first;
    private PathPart? _hover;

    public PathBar() => ClipToBounds = true;

    /// <summary>A part of the path was clicked.</summary>
    public event EventHandler<PathPart>? PartClicked;
    /// <summary>"…" was clicked; the argument holds the parts that do not fit.</summary>
    public event EventHandler<IReadOnlyList<PathPart>>? MoreClicked;
    /// <summary>The empty place after the path was clicked.</summary>
    public event EventHandler? EmptyClicked;

    public void Show(IReadOnlyList<PathPart> parts, string fullPath)
    {
        _parts = parts;
        _hover = null;
        AutomationProperties.SetName(this, fullPath);
        InvalidateMeasure();
        InvalidateVisual();
    }

    /// <summary>Room for the last part and for "…" in place of the others.</summary>
    internal double LeastWidth { get; private set; }

    internal void ClickEmpty() => EmptyClicked?.Invoke(this, EventArgs.Empty);

    protected override System.Windows.Size MeasureOverride(System.Windows.Size available)
    {
        double total = MeasureParts(VisualTreeHelper.GetDpi(this).PixelsPerDip);
        LeastWidth = _parts.Count == 0 ? 0 : Math.Min(total, Math.Min(150, _parts[_parts.Count - 1].Width) + More.Width);
        return new System.Windows.Size(Math.Min(total, available.Width), double.IsInfinity(available.Height) ? 26 : available.Height);
    }

    private double MeasureParts(double dip)
    {
        var family = new FontFamily("Segoe UI");
        _regular ??= new TextPainter(family, FontWeights.Normal);
        _semibold ??= new TextPainter(family, FontWeights.SemiBold);
        double total = 0;
        for (int i = 0; i < _parts.Count; i++)
        {
            bool last = i == _parts.Count - 1;
            _parts[i].Width = (last ? _semibold : _regular).Measure(_parts[i].Label, FontSize, dip) + Pad * 2 + (last ? 0 : Arrow);
            total += _parts[i].Width;
        }
        More.Width = _regular.Measure(More.Label, FontSize, dip) + Pad * 2 + Arrow;
        return total;
    }

    protected override void OnRender(DrawingContext dc)
    {
        double width = ActualWidth, middle = ActualHeight / 2, dip = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        dc.DrawRectangle(Brushes.Transparent, null, new Rect(0, 0, width, ActualHeight));
        if (_parts.Count == 0 || width < 20) return;
        double total = MeasureParts(dip);
        _first = 0;
        if (total > width + 0.5)
        {
            total += More.Width;
            while (total > width && _first < _parts.Count - 1) total -= _parts[_first++].Width;
        }

        double x = 0;
        if (_first > 0) x = DrawPart(dc, More, x, middle, width, dip, false);
        foreach (var hidden in _parts.Take(_first)) hidden.Place = Rect.Empty;
        for (int i = _first; i < _parts.Count; i++) x = DrawPart(dc, _parts[i], x, middle, width, dip, i == _parts.Count - 1);
    }

    private double DrawPart(DrawingContext dc, PathPart part, double x, double middle, double width, double dip, bool last)
    {
        double textWidth = Math.Min(part.Width - (last ? 0 : Arrow), width - x);
        part.Place = new Rect(x, 0, Math.Max(0, textWidth), ActualHeight);
        bool hover = ReferenceEquals(part, _hover);
        if (hover) dc.DrawRoundedRectangle(Color("BgSurfaceHover"), null, new Rect(x, middle - 11, Math.Max(0, textWidth), 22), 5, 5);
        (last ? _semibold! : _regular!).Draw(dc, part.Label, x + Pad, middle, textWidth - Pad * 2 + 1, FontSize, Color(last || hover ? "TextPrimary" : "TextSecondary"), dip);
        x += textWidth;
        if (last) return x;
        _regular!.Draw(dc, "›", x + 3, middle, Arrow, FontSize, Color("TextMuted"), dip);
        return x + Arrow;
    }

    private Brush Color(string key) => TryFindResource(key) as Brush ?? Brushes.Gray;

    private PathPart? PartAt(Point p)
    {
        if (_first > 0 && More.Place.Contains(p)) return More;
        for (int i = _first; i < _parts.Count; i++) if (_parts[i].Place.Contains(p)) return _parts[i];
        return null;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        SetHover(PartAt(e.GetPosition(this)));
    }

    protected override void OnMouseLeave(MouseEventArgs e)
    {
        base.OnMouseLeave(e);
        SetHover(null);
    }

    private void SetHover(PathPart? part)
    {
        if (ReferenceEquals(part, _hover)) return;
        _hover = part;
        Cursor = part != null ? Cursors.Hand : Cursors.IBeam;
        InvalidateVisual();
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        e.Handled = true;
        var part = PartAt(e.GetPosition(this));
        if (part == null) ClickEmpty();
        else if (ReferenceEquals(part, More)) MoreClicked?.Invoke(this, _parts.Take(_first).ToList());
        else PartClicked?.Invoke(this, part);
    }
}
