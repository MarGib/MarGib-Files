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
        ["copyTo"] = "\uE7C3", ["copyToOther"] = "", ["moveToOther"] = "", ["rename"] = "", ["duplicate"] = "", ["tags"] = "",
        ["browseArchive"] = "", ["splitFile"] = "", ["joinFiles"] = "", ["encrypt"] = "", ["decrypt"] = "",
        ["createManifest"] = "", ["verifyManifest"] = "", ["metadata"] = "", ["exportList"] = "", ["revealInFinder"] = "",
        ["moveToTrash"] = "", ["deleteForever"] = "", ["settings"] = "", ["closeTab"] = "", ["performClose"] = "",
        ["undo"] = "", ["redo"] = "", ["cut"] = "", ["copy"] = "", ["paste"] = "", ["pasteMove"] = "", ["copyPath"] = "",
        ["openWith"] = "\uE7AC", ["properties"] = "\uE9D5", ["selectType"] = "\uE762", ["deselectType"] = "\uE8E6", ["restoreSelection"] = "\uE7A7", ["selectAll"] = "", ["selectPattern"] = "", ["deselectPattern"] = "", ["invertSelection"] = "", ["focusFilter"] = "",
        ["toggleSidebar"] = "", ["toggleCommandLine"] = "", ["toggleKeyBar"] = "", ["toggleFlat"] = "", ["sort"] = "",
        ["theme"] = "", ["icons"] = "", ["language"] = "", ["refresh"] = "", ["switchToolbar"] = "", ["customizeToolbar"] = "", ["switchFullScreen"] = "",
        ["goBack"] = "", ["goForward"] = "", ["goUp"] = "", ["goTo"] = "\uE721", ["recentFolders"] = "\uE81C", ["goHome"] = "", ["editPath"] = "", ["leftDisk"] = "", ["rightDisk"] = "",
        ["switchPanel"] = "", ["sameFolder"] = "", ["swapPanels"] = "", ["nextTab"] = "", ["previousTab"] = "",
        ["toggleAutoSync"] = "", ["diffFiles"] = "", ["findDuplicates"] = "", ["macros"] = "",
        ["connectSMB"] = "", ["disconnect"] = "", ["help"] = "", ["commander"] = "\uE8AB", ["problemLog"] = "\uE9F9", ["shortcuts"] = "", ["checkForUpdates"] = "",
        ["gitDiff"] = "\uE7B3", ["gitHistory"] = "\uE81C", ["gitPast"] = "\uE81C", ["gitProject"] = "\uE734", ["gitClone"] = "\uE896", ["gitOnlyChanged"] = "\uE8FD", ["gitFetch"] = "\uE895", ["gitPull"] = "\uE896", ["gitPush"] = "\uE898",
        ["gitOpenPage"] = "\uE774", ["gitCopyLink"] = "\uE71B", ["gitRestore"] = "\uE7A7",
        ["siteSave"] = "\uE713", ["siteTogether"] = "\uE8AB", ["siteHistory"] = "\uE81C", ["openWebsite"] = "\uE8A7", ["terminalThere"] = "\uE756", ["rights"] = "\uE72E",
        ["aboutAuthor"] = "", ["blog"] = "", ["page"] = "\uE774", ["linkedin"] = "", ["license"] = ""
    };

    /// <summary>Commands of the toolbar have the same picture in both places.</summary>
    private static readonly Dictionary<string, Geometry> Shapes = new();

    public const string Branch = "M6,3 A2.6,2.6 0 1,0 6,8.2 A2.6,2.6 0 1,0 6,3 M6,8.2 V15.8 M6,15.8 A2.6,2.6 0 1,0 6,21 A2.6,2.6 0 1,0 6,15.8 M18,3 A2.6,2.6 0 1,0 18,8.2 A2.6,2.6 0 1,0 18,3 M18,8.2 C18,13 6,11 6,15.8";

    static Symbols()
    {
        foreach (var (id, shape) in new[]
        {
            ("gitBranch", Branch), ("disk", MainWindow.IconDisk), ("cloud", MainWindow.IconCloud), ("backup", MainWindow.IconBackup), ("network", MainWindow.IconNetwork), ("folder", "M3,6.5 A1.5,1.5 0 0,1 4.5,5 H9.5 L11.5,7.5 H19.5 A1.5,1.5 0 0,1 21,9 V17.5 A1.5,1.5 0 0,1 19.5,19 H4.5 A1.5,1.5 0 0,1 3,17.5 Z"), ("foldPanel", "M3,4 H21 V20 H3 Z M16,4 V20 M6.5,12 H12.5 M10,9.5 L12.5,12 L10,14.5"),
            ("pencil", "M4,20 L5,15.5 L16.5,4 L20,7.5 L8.5,19 Z M14,6.5 L17.5,10"), ("back", "M14.5,5 L7.5,12 L14.5,19"), ("forward", "M9.5,5 L16.5,12 L9.5,19"), ("toPanel", "M4,12 H15.5 M10.5,7 L15.5,12 L10.5,17 M19.5,5.5 V18.5"),
            ("list", "M4,5 H9 V10 H4 Z M4,14 H9 V19 H4 Z M12.5,7.5 H20 M12.5,16.5 H20"), ("more", "M5.5,11.6 A0.5,0.5 0 1,0 5.51,11.6 M12,11.6 A0.5,0.5 0 1,0 12.01,11.6 M18.5,11.6 A0.5,0.5 0 1,0 18.51,11.6"),
            ("share", "M6,9.5 A2.5,2.5 0 1,0 6,14.5 A2.5,2.5 0 1,0 6,9.5 M17.5,3.5 A2.5,2.5 0 1,0 17.5,8.5 A2.5,2.5 0 1,0 17.5,3.5 M17.5,15.5 A2.5,2.5 0 1,0 17.5,20.5 A2.5,2.5 0 1,0 17.5,15.5 M8.2,10.8 L15.3,7.1 M8.2,13.2 L15.3,16.9"),
            ("chat", "M4,4.5 H20 V16.5 H10.5 L6,20.5 V16.5 H4 Z"), ("web", "M12,3 A9,9 0 1,0 12.01,3 Z M3,12 H21 M12,3 C8,7.5 8,16.5 12,21 M12,3 C16,7.5 16,16.5 12,21"), ("notes", "M4.5,4 H19.5 V14 L14,20 H4.5 Z M19.5,14 H14 V20"),
            ("bluetooth", "M7,7.5 L17,16.5 L12,21 V3 L17,7.5 L7,16.5"), ("placeMark", "M12,21 C8,16.2 6,13 6,9.8 A6,6 0 0,1 18,9.8 C18,13 16,16.2 12,21 Z M12,7.7 A2.1,2.1 0 1,0 12.01,7.7"), ("check", "M5,12.5 L10,17.5 L19.5,7"),
            ("grip", "M9,6 V6.2 M15,6 V6.2 M9,12 V12.2 M15,12 V12.2 M9,18 V18.2 M15,18 V18.2"), ("star", "M12,4.5 L14.3,9.4 L19.6,10 L15.6,13.6 L16.8,18.9 L12,16.2 L7.2,18.9 L8.4,13.6 L4.4,10 L9.7,9.4 Z"), ("window", "M3.5,5 H20.5 V19 H3.5 Z M3.5,9 H20.5"),
            ("viewPages", "M7,2.5 H17 V10 H7 Z M7,14 H17 V21.5 H7 Z"), ("viewBook", "M12,6.5 C9.5,4.6 6,4.3 2.5,5 V18.5 C6,17.8 9.5,18.1 12,20 C14.5,18.1 18,17.8 21.5,18.5 V5 C18,4.3 14.5,4.6 12,6.5 Z M12,6.5 V20"),
            ("contents", "M9,6 H20.5 M9,12 H20.5 M9,18 H20.5 M4,6 H4.1 M4,12 H4.1 M4,18 H4.1"), ("find", "M10.5,3 A7.5,7.5 0 1,0 10.5,18 A7.5,7.5 0 1,0 10.5,3 M16,16 L21,21"), ("bookmark", "M7,3.5 H17 V20.5 L12,16.5 L7,20.5 Z"),
            ("turnRight", "M19.5,12 A7.5,7.5 0 1,1 16.5,6 M17,2 V6.5 H12.5"), ("fitWidth", "M3.5,4.5 V19.5 M20.5,4.5 V19.5 M6.5,12 H17.5 M9.5,9 L6.5,12 L9.5,15 M14.5,9 L17.5,12 L14.5,15"),
            ("fitPage", "M6,2.5 H18 V21.5 H6 Z M12,6.5 V17.5 M9.5,9 L12,6.5 L14.5,9 M9.5,15 L12,17.5 L14.5,15"), ("lock", "M6,11 H18 V20.5 H6 Z M8.5,11 V7.5 A3.5,3.5 0 0,1 15.5,7.5 V11"), ("plus", "M12,5.5 V18.5 M5.5,12 H18.5"), ("minus", "M5.5,12 H18.5"),
            ("sideList", "M3,4 H21 A2,2 0 0,1 23,6 V18 A2,2 0 0,1 21,20 H3 A2,2 0 0,1 1,18 V6 A2,2 0 0,1 3,4 Z M15,4 V20"),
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
