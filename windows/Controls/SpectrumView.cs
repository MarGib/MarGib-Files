using System;
using System.Windows;
using System.Windows.Media;
using MarGibFiles.Services;
using Brush = System.Windows.Media.Brush;
using Color = System.Windows.Media.Color;
using Point = System.Windows.Point;

namespace MarGibFiles.Controls;

/// <summary>Moving bars and a wave of the sound that the computer is playing.</summary>
internal sealed class SpectrumView : FrameworkElement, IDisposable
{
    public enum Kind { Bars, Wave, Both }

    private const int Count = SpectrumMeter.Bands, WavePoints = 128;

    private readonly WasapiLoopbackService _sound = new();
    private readonly SpectrumMeter _meter = new();
    private readonly float[] _samples = new float[SpectrumMeter.Window], _wave = new float[WavePoints];
    // Drawn directly: asking for a new layout sixty times a second costs ten times as much as the bars themselves
    private readonly DrawingVisual _picture = new();
    // Uses every color all the time. Without it Windows forgets the colors after each picture and prepares them again for the next
    private readonly DrawingVisual _colors = new() { Opacity = 0.004 };
    private Brush[]? _bars;
    private System.Windows.Media.Pen? _line;
    private double _barsHeight;
    private TimeSpan _last;
    private bool _isMoving, _isPlaying, _isListening;

    public SpectrumView()
    {
        AddVisualChild(_picture);
        AddVisualChild(_colors);
        ThemeService.Changed += ForgetColors;
        Unloaded += (_, _) => Stop();
    }

    private Kind _shown;
    public Kind Shown { get => _shown; set { _shown = value; Draw(); } }

    /// <summary>The volume of the player; the bars show the sound as it is in the file.</summary>
    public double Volume { get; set; } = 1;

    /// <summary>Without sound everything sinks to the bottom, and then no more pictures are made.</summary>
    public bool IsPlaying
    {
        get => _isPlaying;
        set
        {
            _isPlaying = value;
            if (!value || _isMoving) return;
            if (!_isListening) _sound.Start();
            _isListening = true;
            _isMoving = true;
            _last = default;
            CompositionTarget.Rendering += OnPicture;
        }
    }

    private void Stop()
    {
        if (!_isMoving) return;
        _isMoving = false;
        CompositionTarget.Rendering -= OnPicture;
    }

    private void OnPicture(object? sender, EventArgs e)
    {
        var now = ((RenderingEventArgs)e).RenderingTime;
        double seconds = _last == default ? 1 / 60.0 : (now - _last).TotalSeconds;
        if (Window.GetWindow(this) is { WindowState: WindowState.Minimized }) return;
        if (seconds < 1 / 75.0) return; // screens with 120 pictures per second do not need twice the work
        _last = now;
        bool hears = _isPlaying && Volume > 0.01 && _sound.Read(_samples);
        double gain = 1 / Math.Max(0.01, Volume);
        _meter.Step(hears ? _samples : null, _sound.Rate, seconds, gain);
        for (int i = 0; i < WavePoints; i++) _wave[i] = hears ? (float)(_samples[SpectrumMeter.Window - WavePoints * 4 + i * 4] * gain) : 0;
        Draw();
        if (!_isPlaying && _meter.IsAtRest) Stop();
    }

    protected override int VisualChildrenCount => 2;
    protected override Visual GetVisualChild(int index) => index == 0 ? _colors : _picture;
    protected override void OnRenderSizeChanged(SizeChangedInfo info) { base.OnRenderSizeChanged(info); Draw(); }

    private void Draw()
    {
        using var dc = _picture.RenderOpen();
        double width = ActualWidth, height = ActualHeight, step = width / Count;
        if (width < 1 || height < 8) return;
        if (_bars == null || _barsHeight != height) MakeColors(height);
        var top = (Brush)FindResource("TextPrimary");
        if (Shown != Kind.Wave)
            for (int i = 0; i < Count; i++)
            {
                double bar = 3 + _meter.Heights[i] * (height - 8), cap = 3 + _meter.Caps[i] * (height - 8);
                dc.DrawRoundedRectangle(_bars![i], null, new Rect(i * step + 1, height - bar, Math.Max(1, step - 2), bar), 1.5, 1.5);
                dc.DrawRectangle(top, null, new Rect(i * step + 1, height - cap - 3, Math.Max(1, step - 2), 2));
            }
        if (Shown == Kind.Bars) return;
        var shape = new StreamGeometry();
        using (var g = shape.Open())
            for (int i = 0; i < WavePoints; i++)
            {
                var point = new Point(i * width / (WavePoints - 1), height * (0.5 - Math.Max(-1, Math.Min(1, _wave[i] * 1.4)) * 0.44));
                if (i == 0) g.BeginFigure(point, false, false); else g.LineTo(point, true, true);
            }
        shape.Freeze();
        dc.DrawGeometry(null, _line, shape);
    }

    public void Dispose()
    {
        Stop();
        ThemeService.Changed -= ForgetColors;
        _sound.Dispose();
    }

    // ── Colors ──

    private void ForgetColors() { _bars = null; Draw(); }

    /// <summary>Quiet at the bottom and full at the top of the window, so a bar gains color as it rises.</summary>
    private void MakeColors(double height)
    {
        _barsHeight = height;
        _bars = new Brush[Count];
        for (int i = 0; i < Count; i++)
        {
            var c = ColorAt((double)i / Count);
            var brush = new LinearGradientBrush { MappingMode = BrushMappingMode.Absolute, StartPoint = new Point(0, height), EndPoint = new Point(0, 0) };
            brush.GradientStops.Add(new GradientStop(ThemeService.OverBackground(c, 0.30), 0));
            brush.GradientStops.Add(new GradientStop(ThemeService.OverBackground(c, 0.62), 0.45));
            brush.GradientStops.Add(new GradientStop(c, 0.85));
            brush.Freeze();
            _bars[i] = brush;
        }
        var line = new LinearGradientBrush { StartPoint = new Point(0, 0.5), EndPoint = new Point(1, 0.5) };
        for (int i = 0; i <= 6; i++) line.GradientStops.Add(new GradientStop(ColorAt(i / 6.0), i / 6.0));
        _line = new System.Windows.Media.Pen(line, 2.2) { LineJoin = PenLineJoin.Round };
        _line.Freeze();
        using var dc = _colors.RenderOpen();
        foreach (var brush in _bars) dc.DrawRectangle(brush, null, new Rect(0, 0, 1, 1));
        dc.DrawLine(_line, default, new Point(1, 0));
    }

    /// <summary>From 0 to 1: a rainbow, or the way from one color of the theme to another.</summary>
    private static Color ColorAt(double place)
    {
        if (ThemeService.BarColors() is not { } own) return ThemeService.OnBackground(Hue(place * 300));
        byte Part(byte from, byte to) => (byte)(from + (to - from) * place);
        return Color.FromRgb(Part(own.From.R, own.To.R), Part(own.From.G, own.To.G), Part(own.From.B, own.To.B));
    }

    private static Color Hue(double h)
    {
        byte Part(double shift) => (byte)(255 * Math.Max(0, Math.Min(1, Math.Abs((h / 60 + shift) % 6 - 3) - 1)));
        return Color.FromRgb(Part(0), Part(4), Part(2));
    }
}
