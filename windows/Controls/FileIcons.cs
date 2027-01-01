using System.Collections.Generic;
using System.Windows;
using System.Windows.Media;
using Brush = System.Windows.Media.Brush;
using Brushes = System.Windows.Media.Brushes;
using Color = System.Windows.Media.Color;
using ColorConverter = System.Windows.Media.ColorConverter;
using Pen = System.Windows.Media.Pen;
using Point = System.Windows.Point;

namespace MarGibFiles.Controls;

/// <summary>Vector icons of folders and file kinds in the same style as the macOS version, drawn in a 24×24 box.</summary>
internal static class FileIcons
{
    private const string Page = "M6.5,2 H14.5 L19,6.5 V20.5 A1.5,1.5 0 0 1 17.5,22 H6.5 A1.5,1.5 0 0 1 5,20.5 V3.5 A1.5,1.5 0 0 1 6.5,2 Z";
    private const string Fold = "M14.5,2 L19,6.5 H16 A1.5,1.5 0 0 1 14.5,5 Z";
    private const string Lines = "M8.5,11 H15.5 M8.5,14 H15.5 M8.5,17 H12.5";

    private static readonly Dictionary<string, (string Top, string Bottom, string Stroke, string Fill)> Kinds = new()
    {
        ["pdf"] = ("#F87171", "#DC2626", "M8.5,17.5 H15.5", "M8.5,10 H15.5 V15 H8.5 Z"),
        ["img"] = ("#E879F9", "#A21CAF", "", "M7.2,18 L10.6,12.8 L12.7,15.8 L14,14.2 L16.8,18 Z M14.6,9.6 A1.3,1.3 0 1 1 14.59,9.6 Z"),
        ["doc"] = ("#60A5FA", "#2563EB", Lines, ""),
        ["book"] = ("#60A5FA", "#2563EB", "M12,11.2 V18 M12,11.2 C10.5,10.2 9,10 7.6,10.2 V17 C9,16.8 10.5,17 12,18 C13.5,17 15,16.8 16.4,17 V10.2 C15,10 13.5,10.2 12,11.2", ""),
        ["sheet"] = ("#4ADE80", "#16A34A", "M8.5,10.5 H15.5 V17.5 H8.5 Z M8.5,14 H15.5 M12,10.5 V17.5", ""),
        ["zip"] = ("#FDBA74", "#EA580C", "M12,9.8 L15.8,11.8 V16 L12,18 L8.2,16 V11.8 Z M8.2,11.8 L12,13.8 L15.8,11.8 M12,13.8 V18", ""),
        ["audio"] = ("#FB7185", "#E11D48", "M10.6,16.4 V10.8 L15,9.8 V15.4", "M9.2,15 A1.6,1.6 0 1 1 9.19,15 Z M13.6,14 A1.6,1.6 0 1 1 13.59,14 Z"),
        ["video"] = ("#5EEAD4", "#0891B2", "", "M9.6,10 L16,14 L9.6,18 Z"),
        ["code"] = ("#A5B4FC", "#4F46E5", "M10,11.3 L7.6,14 L10,16.7 M14,11.3 L16.4,14 L14,16.7", ""),
        ["exe"] = ("#94D4A8", "#3F8F5F", "M8,10.5 H16 V17.5 H8 Z", "M8,10.5 H16 V12.6 H8 Z"),
        ["text"] = ("#A3ACBA", "#64748B", Lines, ""),
        ["lnk"] = ("#A3ACBA", "#64748B", "M9,17 L15,11 M10.5,11 H15 V15.5", ""),
        ["other"] = ("#B4BCC8", "#7C8798", "", "")
    };

    private static readonly Dictionary<string, Drawing> Cache = new();
    private static readonly Pen GlyphPen = MakePen(Brushes.White);

    /// <summary>After the theme has changed.</summary>
    public static void Forget() => Cache.Clear();

    /// <param name="isPlain">Without the colors that the theme gives to icons, because the window has others.</param>
    public static Drawing Get(string kind, bool selected = false, bool isPlain = false)
    {
        var own = isPlain ? null : Services.ThemeService.KindColor(kind, selected);
        string key = own == null ? kind : kind + (selected ? "!" : "*");
        if (Cache.TryGetValue(key, out var ready)) return ready;
        var g = new DrawingGroup();
        using (var dc = g.Open())
        {
            dc.DrawRectangle(Brushes.Transparent, null, new Rect(0, 0, 24, 24)); // the same box whatever the shape is
            if (own is { } chosen) DrawIn(dc, kind, chosen.Icon, chosen.Drawing);
            else if (kind == "dir") DrawFolder(dc, "#7DD3FC", "#38A3E8", "#5BBCF5");
            else if (kind == "remote") DrawFolder(dc, "#C4B5FD", "#7C5CE0", "#A78BFA");
            else
            {
                var (top, bottom, stroke, fill) = Kinds.TryGetValue(kind, out var k) ? k : Kinds["other"];
                dc.DrawGeometry(Gradient(top, bottom), null, Shape(Page));
                dc.DrawGeometry(Solid("#80FFFFFF"), null, Shape(Fold));
                if (stroke.Length > 0) dc.DrawGeometry(null, GlyphPen, Shape(stroke));
                if (fill.Length > 0) dc.DrawGeometry(Brushes.White, null, Shape(fill));
            }
        }
        g.Freeze();
        return Cache[key] = g;
    }

    /// <summary>One color for the whole icon, and the background of the list for what is drawn on it.</summary>
    private static void DrawIn(DrawingContext dc, string kind, Color color, Color drawing)
    {
        string own = color.ToString(), light = drawing.ToString();
        if (kind is "dir" or "remote")
        {
            DrawFolder(dc, own, own, Color.FromArgb(190, color.R, color.G, color.B).ToString());
            return;
        }
        var (_, _, stroke, fill) = Kinds.TryGetValue(kind, out var k) ? k : Kinds["other"];
        dc.DrawGeometry(Solid(own), null, Shape(Page));
        dc.DrawGeometry(Solid(Color.FromArgb(128, drawing.R, drawing.G, drawing.B).ToString()), null, Shape(Fold));
        if (stroke.Length > 0) dc.DrawGeometry(null, MakePen(Solid(light)), Shape(stroke));
        if (fill.Length > 0) dc.DrawGeometry(Solid(light), null, Shape(fill));
    }

    /// <summary>Draws the icon into a square with the given left edge and vertical middle.</summary>
    public static void Draw(DrawingContext dc, string kind, double x, double middle, double size, bool selected = false, bool isPlain = false)
    {
        double s = size / 24;
        var m = new MatrixTransform(s, 0, 0, s, x, middle - size / 2);
        m.Freeze();
        dc.PushTransform(m);
        dc.DrawDrawing(Get(kind, selected, isPlain));
        dc.Pop();
    }

    private static void DrawFolder(DrawingContext dc, string top, string bottom, string back)
    {
        dc.DrawGeometry(Solid(back), null, Shape("M2,6 A2,2 0 0 1 4,4 H8.6 A2,2 0 0 1 10,4.6 L11.4,6 H20 A2,2 0 0 1 22,8 V12 H2 Z"));
        dc.DrawGeometry(Gradient(top, bottom), null, Shape("M2,10 A1.5,1.5 0 0 1 3.5,8.5 H20.5 A1.5,1.5 0 0 1 22,10 V18.5 A2,2 0 0 1 20,20.5 H4 A2,2 0 0 1 2,18.5 Z"));
    }

    private static Pen MakePen(Brush brush)
    {
        var p = new Pen(brush, 1.35) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round, LineJoin = PenLineJoin.Round };
        p.Freeze();
        return p;
    }

    private static Geometry Shape(string data)
    {
        var g = Geometry.Parse(data);
        if (g.CanFreeze) g.Freeze();
        return g;
    }

    private static Brush Solid(string hex)
    {
        var b = new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex));
        b.Freeze();
        return b;
    }

    private static Brush Gradient(string top, string bottom)
    {
        var b = new LinearGradientBrush((Color)ColorConverter.ConvertFromString(top), (Color)ColorConverter.ConvertFromString(bottom), new Point(0, 0), new Point(0, 1));
        b.Freeze();
        return b;
    }
}
