using System.Collections.Generic;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Media;
using System.Windows.Shapes;
using Binding = System.Windows.Data.Binding;
using Brush = System.Windows.Media.Brush;
using Color = System.Windows.Media.Color;
using ColorConverter = System.Windows.Media.ColorConverter;
using FontFamily = System.Windows.Media.FontFamily;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using MenuItem = System.Windows.Controls.MenuItem;
using Point = System.Windows.Point;

namespace MarGibFiles.Controls;

/// <summary>Pictures of commands in the menus. They have the color of the text next to them, also when a row is highlighted.</summary>
internal static class Symbols
{
    /// <summary>The icon font of Windows 11, or the one of Windows 10, which has the same characters.</summary>
    private static readonly FontFamily Font = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    private static readonly Dictionary<string, string> Glyphs = new()
    {
        ["newTab"] = "", ["newFile"] = "", ["openSelected"] = "", ["quickLook"] = "", ["view"] = "", ["edit"] = "",
        ["copyToOther"] = "", ["moveToOther"] = "", ["rename"] = "", ["duplicate"] = "", ["tags"] = "",
        ["browseArchive"] = "", ["splitFile"] = "", ["joinFiles"] = "", ["encrypt"] = "", ["decrypt"] = "",
        ["createManifest"] = "", ["verifyManifest"] = "", ["metadata"] = "", ["exportList"] = "", ["revealInFinder"] = "",
        ["moveToTrash"] = "", ["deleteForever"] = "", ["settings"] = "", ["closeTab"] = "", ["performClose"] = "",
        ["undo"] = "", ["redo"] = "", ["cut"] = "", ["copy"] = "", ["paste"] = "", ["pasteMove"] = "", ["copyPath"] = "",
        ["selectAll"] = "", ["selectPattern"] = "", ["deselectPattern"] = "", ["invertSelection"] = "", ["focusFilter"] = "",
        ["toggleSidebar"] = "", ["toggleCommandLine"] = "", ["toggleKeyBar"] = "", ["toggleFlat"] = "", ["sort"] = "",
        ["theme"] = "", ["icons"] = "", ["language"] = "", ["refresh"] = "", ["switchToolbar"] = "", ["customizeToolbar"] = "", ["switchFullScreen"] = "",
        ["goBack"] = "", ["goForward"] = "", ["goUp"] = "", ["goHome"] = "", ["editPath"] = "", ["leftDisk"] = "", ["rightDisk"] = "",
        ["switchPanel"] = "", ["sameFolder"] = "", ["swapPanels"] = "", ["nextTab"] = "", ["previousTab"] = "",
        ["toggleAutoSync"] = "", ["diffFiles"] = "", ["findDuplicates"] = "", ["macros"] = "",
        ["connectSMB"] = "", ["disconnect"] = "", ["help"] = "", ["shortcuts"] = "", ["checkForUpdates"] = "",
        ["gitDiff"] = "\uE7B3", ["gitHistory"] = "\uE81C", ["gitPast"] = "\uE81C", ["gitProject"] = "\uE734", ["gitClone"] = "\uE896", ["gitOnlyChanged"] = "\uE8FD", ["gitFetch"] = "\uE895", ["gitPull"] = "\uE896", ["gitPush"] = "\uE898",
        ["gitOpenPage"] = "\uE774", ["gitCopyLink"] = "\uE71B", ["gitRestore"] = "\uE7A7",
        ["aboutAuthor"] = "", ["blog"] = "", ["github"] = "", ["linkedin"] = "", ["license"] = ""
    };

    /// <summary>Commands of the toolbar have the same picture in both places.</summary>
    private static readonly Dictionary<string, Geometry> Shapes = new();

    public const string Branch = "M6,3 A2.6,2.6 0 1,0 6,8.2 A2.6,2.6 0 1,0 6,3 M6,8.2 V15.8 M6,15.8 A2.6,2.6 0 1,0 6,21 A2.6,2.6 0 1,0 6,15.8 M18,3 A2.6,2.6 0 1,0 18,8.2 A2.6,2.6 0 1,0 18,3 M18,8.2 C18,13 6,11 6,15.8";

    static Symbols()
    {
        foreach (var (id, shape) in new[]
        {
            ("gitBranch", Branch), ("foldPanel", "M3,4 H21 V20 H3 Z M16,4 V20 M6.5,12 H12.5 M10,9.5 L12.5,12 L10,14.5"),
            ("pencil", "M4,20 L5,15.5 L16.5,4 L20,7.5 L8.5,19 Z M14,6.5 L17.5,10"), ("back", "M14.5,5 L7.5,12 L14.5,19"), ("forward", "M9.5,5 L16.5,12 L9.5,19"), ("toPanel", "M4,12 H15.5 M10.5,7 L15.5,12 L10.5,17 M19.5,5.5 V18.5"),
            ("list", "M4,5 H9 V10 H4 Z M4,14 H9 V19 H4 Z M12.5,7.5 H20 M12.5,16.5 H20"), ("more", "M5.5,11.6 A0.5,0.5 0 1,0 5.51,11.6 M12,11.6 A0.5,0.5 0 1,0 12.01,11.6 M18.5,11.6 A0.5,0.5 0 1,0 18.51,11.6"),
            ("share", "M6,9.5 A2.5,2.5 0 1,0 6,14.5 A2.5,2.5 0 1,0 6,9.5 M17.5,3.5 A2.5,2.5 0 1,0 17.5,8.5 A2.5,2.5 0 1,0 17.5,3.5 M17.5,15.5 A2.5,2.5 0 1,0 17.5,20.5 A2.5,2.5 0 1,0 17.5,15.5 M8.2,10.8 L15.3,7.1 M8.2,13.2 L15.3,16.9"),
            ("mail", "M3.5,6 H20.5 V18 H3.5 Z M3.5,6.5 L12,13 L20.5,6.5")
        }) Shapes[id] = Geometry.Parse(shape);
    }

    public static void Learn(string id, Geometry shape) => Shapes[id] = shape;

    public static UIElement? Of(string id, System.Windows.Controls.Control row)
    {
        if (Shapes.TryGetValue(id, out var shape))
        {
            var path = new Path
            {
                Data = shape, Width = 14, Height = 14, Stretch = Stretch.Uniform, StrokeThickness = 1.2, StrokeLineJoin = PenLineJoin.Round,
                StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round
            };
            path.SetBinding(Shape.StrokeProperty, new Binding("Foreground") { Source = row });
            return path;
        }
        return Glyphs.TryGetValue(id, out string? glyph) ? new TextBlock { Text = glyph, FontFamily = Font, FontSize = 14, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center } : null;
    }

    /// <summary>A small circle in one color, or in several side by side.</summary>
    public static Ellipse Dot(Brush fill, double size = 13)
    {
        var dot = new Ellipse { Width = size, Height = size, Fill = fill, StrokeThickness = 1 };
        dot.SetResourceReference(Shape.StrokeProperty, "BorderControl");
        return dot;
    }

    public static Brush Stripes(params string[] colors)
    {
        var stops = new GradientStopCollection();
        for (int i = 0; i < colors.Length; i++)
        {
            var color = (Color)ColorConverter.ConvertFromString(colors[i]);
            stops.Add(new GradientStop(color, (double)i / colors.Length));
            stops.Add(new GradientStop(color, (double)(i + 1) / colors.Length));
        }
        var brush = new LinearGradientBrush(stops, new Point(0, 0), new Point(1, 0));
        brush.Freeze();
        return brush;
    }
}
