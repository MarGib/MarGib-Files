using System;
using System.Windows;
using System.Windows.Media;
using Brush = System.Windows.Media.Brush;
using Size = System.Windows.Size;

namespace MarGibFiles.Controls;

/// <summary>One line with a name, and paler words after it. A name that does not fit is shortened in the middle, so its end stays readable.</summary>
internal sealed class NameLine : FrameworkElement
{
    private string _name = "", _rest = "";

    /// <summary>From the bottom to the top.</summary>
    public bool IsUpright { get; set; }
    public double FontSize { get; set; } = 12.5;
    public string Color { get; set; } = "TextPrimary";
    public bool IsBold { get; set; } = true;

    public void Show(string name, string rest = "")
    {
        if ((name, rest) == (_name, _rest)) return;
        (_name, _rest) = (name, rest);
        InvalidateMeasure();
        InvalidateVisual();
    }

    private double Dip => VisualTreeHelper.GetDpi(this).PixelsPerDip;
    private TextPainter Painter => IsBold ? ProgramFonts.Semibold : ProgramFonts.Regular;
    private double Gap => _rest.Length > 0 ? 10 : 0;

    protected override Size MeasureOverride(Size available)
    {
        double dip = Dip, length = Math.Ceiling(Painter.Measure(_name, FontSize, dip) + Gap + ProgramFonts.Regular.Measure(_rest, FontSize, dip)) + 1, height = Math.Ceiling(FontSize * 1.5);
        return IsUpright ? new Size(height, Math.Min(length, available.Height)) : new Size(Math.Min(length, available.Width), height);
    }

    protected override void OnRender(DrawingContext dc)
    {
        double dip = Dip, length = IsUpright ? ActualHeight : ActualWidth, middle = (IsUpright ? ActualWidth : ActualHeight) / 2;
        dc.DrawRectangle(System.Windows.Media.Brushes.Transparent, null, new Rect(RenderSize)); // so that all of it can be clicked
        if (IsUpright)
        {
            dc.PushTransform(new TranslateTransform(0, length));
            dc.PushTransform(new RotateTransform(-90));
        }
        string name = Shortened(_name, s => Painter.Measure(s, FontSize, dip) <= length);
        double wide = Painter.Measure(name, FontSize, dip);
        Painter.Draw(dc, name, 0, middle, length, FontSize, (Brush)FindResource(Color), dip);
        if (_rest.Length > 0 && length - wide - Gap > 30) ProgramFonts.Regular.Draw(dc, _rest, wide + Gap, middle, length - wide - Gap, FontSize, (Brush)FindResource("TextSecondary"), dip);
    }

    /// <summary>The longest beginning and end that fit, with "…" between them.</summary>
    internal static string Shortened(string text, Func<string, bool> fits)
    {
        if (fits(text)) return text;
        int least = 0, most = text.Length - 1;
        while (least < most)
        {
            int keep = (least + most + 1) / 2;
            if (fits(Cut(text, keep))) least = keep; else most = keep - 1;
        }
        return Cut(text, least);
    }

    private static string Cut(string text, int keep)
    {
        int head = (keep + 1) / 2, tail = text.Length - keep / 2;
        // Both halves of an emoji stay together
        if (head > 0 && char.IsHighSurrogate(text[head - 1])) head--;
        if (tail < text.Length && char.IsLowSurrogate(text[tail])) tail++;
        return text.Substring(0, head) + "…" + text.Substring(tail);
    }
}
