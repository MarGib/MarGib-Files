using System.Windows;
using System.Windows.Media;
using MarGibFiles.Services;
using Color = System.Windows.Media.Color;
using Point = System.Windows.Point;
using Size = System.Windows.Size;

namespace MarGibFiles.Controls;

/// <summary>A tiny window in the colors of a theme. The one that follows Windows is half light, half dark.</summary>
internal sealed class ThemeSample : FrameworkElement
{
    private readonly string _id;
    public ThemeSample(string id) { _id = id; Width = 52; Height = 36; }

    protected override void OnRender(DrawingContext dc)
    {
        var all = new Rect(0, 0, ActualWidth, ActualHeight);
        dc.PushClip(new RectangleGeometry(all, 6, 6));
        if (_id == "system")
        {
            Draw(dc, "light", all);
            dc.PushClip(new RectangleGeometry(new Rect(all.Width / 2, 0, all.Width / 2, all.Height)));
            Draw(dc, "dark", all);
            dc.Pop();
        }
        else Draw(dc, _id, all);
        dc.Pop();
    }

    private static void Draw(DrawingContext dc, string id, Rect all)
    {
        const double Side = 14;
        var (background, chrome, text, accent) = ThemeService.Sample(id);
        dc.DrawRectangle(Fill(background), null, all);
        dc.DrawRectangle(Fill(chrome), null, new Rect(0, 0, Side, all.Height));
        for (int i = 0; i < 4; i++)
        {
            var brush = Fill(i == 1 ? accent : Color.FromArgb(140, text.R, text.G, text.B));
            double y = 6 + i * 7;
            dc.DrawRoundedRectangle(brush, null, new Rect(Side + 5, y, i == 1 ? 28 : 24 - i * 4, 3.5), 1.75, 1.75);
            if (i < 3) dc.DrawEllipse(brush, null, new Point(7, y + 1.75), 2, 2);
        }

        static SolidColorBrush Fill(Color c) => new(c);
    }

    protected override Size MeasureOverride(Size available) => new(Width, Height);
}
