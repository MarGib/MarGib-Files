using System;
using System.Windows;
using System.Windows.Media;
using MarGibFiles.Services;

namespace MarGibFiles.Controls;

/// <summary>Moving bars and a wave of the sound that the computer is playing.</summary>
internal sealed class SpectrumView : FrameworkElement, IDisposable
{
    public enum Kind { Bars, Wave, Both }

    private const int Count = 56;
    private readonly System.Windows.Media.Brush[] _colors = MakeColors();
    private readonly System.Windows.Media.Pen _line = MakeLine();

    private readonly WasapiLoopbackService _sound = new();
    private readonly float[] _wave = new float[128], _levels = new float[Count];
    private readonly double[] _heights = new double[Count], _caps = new double[Count];

    public SpectrumView() => _sound.Start();

    public Kind Shown { get; set; }

    /// <summary>One step of the movement; without sound everything sinks to the bottom.</summary>
    public void Step(bool isPlaying)
    {
        _sound.CopySnapshot(_wave, _levels);
        for (int i = 0; i < Count; i++)
        {
            double target = isPlaying ? Math.Min(1, _levels[i]) : 0;
            _heights[i] += (target - _heights[i]) * (target > _heights[i] ? 0.65 : 0.22);
            _caps[i] = Math.Max(_heights[i], _caps[i] - 0.02);
        }
        if (!isPlaying) Array.Clear(_wave, 0, _wave.Length);
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext dc)
    {
        double width = ActualWidth, height = ActualHeight, step = width / Count;
        if (width < 1 || height < 8) return;
        var top = (System.Windows.Media.Brush)FindResource("TextPrimary");
        if (Shown != Kind.Wave)
            for (int i = 0; i < Count; i++)
            {
                double bar = 4 + _heights[i] * (height - 8), cap = 4 + _caps[i] * (height - 8);
                dc.DrawRoundedRectangle(_colors[i], null, new Rect(i * step + 1, height - bar, Math.Max(1, step - 2), bar), 1.5, 1.5);
                dc.DrawRectangle(top, null, new Rect(i * step + 1, height - cap - 3, Math.Max(1, step - 2), 2));
            }
        if (Shown == Kind.Bars) return;
        var shape = new StreamGeometry();
        using (var g = shape.Open())
            for (int i = 0; i < _wave.Length; i++)
            {
                var point = new System.Windows.Point(i * width / (_wave.Length - 1), height * (0.5 - Math.Max(-1, Math.Min(1, _wave[i] * 2.2)) * 0.44));
                if (i == 0) g.BeginFigure(point, false, false); else g.LineTo(point, true, true);
            }
        shape.Freeze();
        dc.DrawGeometry(null, _line, shape);
    }

    public void Dispose() => _sound.Dispose();

    private static T Frozen<T>(T item) where T : Freezable { item.Freeze(); return item; }

    /// <summary>From 0 to 1: a rainbow, or the way from one color of the theme to another.</summary>
    private static System.Windows.Media.Color ColorAt(double place)
    {
        if (ThemeService.BarColors() is not { } own) return ThemeService.OnBackground(Hue(place * 300));
        byte Part(byte from, byte to) => (byte)(from + (to - from) * place);
        return System.Windows.Media.Color.FromRgb(Part(own.From.R, own.To.R), Part(own.From.G, own.To.G), Part(own.From.B, own.To.B));
    }

    private static System.Windows.Media.Color Hue(double h)
    {
        byte Part(double shift) => (byte)(255 * Math.Max(0, Math.Min(1, Math.Abs((h / 60 + shift) % 6 - 3) - 1)));
        return System.Windows.Media.Color.FromRgb(Part(0), Part(4), Part(2));
    }

    private static System.Windows.Media.Brush[] MakeColors()
    {
        var all = new System.Windows.Media.Brush[Count];
        for (int i = 0; i < Count; i++)
        {
            var c = ColorAt((double)i / Count);
            all[i] = Frozen(new LinearGradientBrush(c, System.Windows.Media.Color.FromArgb(150, c.R, c.G, c.B), 90));
        }
        return all;
    }

    private static System.Windows.Media.Pen MakeLine()
    {
        var brush = new LinearGradientBrush { StartPoint = new System.Windows.Point(0, 0.5), EndPoint = new System.Windows.Point(1, 0.5) };
        for (int i = 0; i <= 6; i++) brush.GradientStops.Add(new GradientStop(ColorAt(i / 6.0), i / 6.0));
        return Frozen(new System.Windows.Media.Pen(Frozen(brush), 2.2) { LineJoin = PenLineJoin.Round });
    }
}
