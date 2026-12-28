using System;
using System.Collections.Generic;
using System.Globalization;
using System.Windows;
using System.Windows.Media;
using Brush = System.Windows.Media.Brush;
using Brushes = System.Windows.Media.Brushes;
using FontFamily = System.Windows.Media.FontFamily;
using Point = System.Windows.Point;

namespace MarGibFiles.Controls;

/// <summary>
/// Draws one-line texts as glyph runs, which skips the layout engine and is many times faster than
/// a TextBlock per cell. Text the font cannot show one-to-one (emoji, Arabic, Chinese…) goes
/// through <see cref="FormattedText"/>, so every file name is displayed correctly.
/// </summary>
internal sealed class TextPainter
{
    private const string Ellipsis = "…";
    private readonly Typeface _typeface;
    private readonly GlyphTypeface? _glyphs;

    public TextPainter(FontFamily family, FontWeight weight)
    {
        _typeface = new Typeface(family, FontStyles.Normal, weight, FontStretches.Normal);
        if (!_typeface.TryGetGlyphTypeface(out _glyphs)) _glyphs = null;
    }

    public double Measure(string text, double size, double dip)
    {
        if (_glyphs == null || !TryMap(text, out _, out var advances))
            return new FormattedText(text, Services.LocalizationService.Culture, System.Windows.FlowDirection.LeftToRight, _typeface, size, Brushes.Black, dip).WidthIncludingTrailingWhitespace;
        double width = 0;
        foreach (double a in advances) width += a * size;
        return width;
    }

    /// <summary>Draws the text on the vertical middle line and shortens it with an ellipsis when it is too long.</summary>
    public void Draw(DrawingContext dc, string text, double x, double middle, double maxWidth, double size, Brush brush, double dip, bool alignRight = false)
    {
        if (string.IsNullOrEmpty(text) || maxWidth < 4) return;

        if (_glyphs == null || !TryMap(text, out var indices, out var advances))
        {
            var ft = new FormattedText(text, Services.LocalizationService.Culture, System.Windows.FlowDirection.LeftToRight, _typeface, size, brush, dip)
            {
                MaxTextWidth = maxWidth,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
            dc.DrawText(ft, new Point(alignRight ? x + maxWidth - Math.Min(maxWidth, ft.Width) : x, Snap(middle - ft.Height / 2, dip)));
            return;
        }

        double total = 0;
        for (int i = 0; i < advances.Length; i++) { advances[i] *= size; total += advances[i]; }

        if (total > maxWidth && TryMap(Ellipsis, out var dotIndex, out var dotAdvance))
        {
            double dots = dotAdvance[0] * size, used = 0;
            int keep = 0;
            while (keep < advances.Length && used + advances[keep] <= maxWidth - dots) used += advances[keep++];
            Array.Resize(ref indices, keep + 1);
            Array.Resize(ref advances, keep + 1);
            indices[keep] = dotIndex[0];
            advances[keep] = dots;
            total = used + dots;
        }

        var origin = new Point(Snap(alignRight ? x + maxWidth - total : x, dip), Snap(middle + _glyphs.CapsHeight * size / 2, dip));
        dc.DrawGlyphRun(brush, new GlyphRun(_glyphs, 0, false, size, (float)dip, indices, origin, advances, null, null, null, null, null, null));
    }

    private static double Snap(double value, double dip) => Math.Round(value * dip) / dip;

    private bool TryMap(string text, out ushort[] indices, out double[] advances)
    {
        indices = new ushort[text.Length];
        advances = new double[text.Length];
        var map = _glyphs!.CharacterToGlyphMap;
        for (int i = 0; i < text.Length; i++)
        {
            if (!IsSimple(text[i]) || !map.TryGetValue(text[i], out ushort g)) return false;
            indices[i] = g;
            advances[i] = _glyphs.AdvanceWidths[g];
        }
        return true;
    }

    // Latin, Greek and Cyrillic need no shaping; combining marks and most other scripts do
    private static bool IsSimple(char c) =>
        c < 0x0300 || (c >= 0x0370 && c < 0x0483) || (c >= 0x048A && c < 0x0530) || (c >= 0x1E00 && c < 0x2000)
        || (c >= 0x2010 && c < 0x2028) || (c >= 0x2030 && c < 0x205F) || (c >= 0x20A0 && c < 0x20C0) || (c >= 0x2100 && c < 0x2200);
}
