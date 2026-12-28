using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Win32;
using static MarGibFiles.Services.LocalizationService;
using Color = System.Windows.Media.Color;
using Point = System.Windows.Point;

namespace MarGibFiles.Services;

/// <summary>
/// The same seven themes as on macOS. Each one is a handful of base colors; everything else is
/// mixed from them, and every text color is moved away from its background until the contrast
/// reaches 4.5:1, so no theme can end up with dark letters on a dark surface.
/// </summary>
public static class ThemeService
{
    private const double TextContrast = 4.5;

    private sealed class Palette
    {
        public Palette(string id, bool dark, string background, string surface, string chrome, string text, string dim, string accent)
        {
            Id = id; Dark = dark;
            Background = Hex(background); Surface = Hex(surface); Chrome = Hex(chrome);
            Text = Hex(text); Dim = Hex(dim); Accent = Hex(accent);
        }
        public string Id { get; }
        public bool Dark { get; }
        public Color Background { get; }
        public Color Surface { get; }
        public Color Chrome { get; }
        public Color Text { get; }
        public Color Dim { get; }
        public Color Accent { get; }
    }

    private static readonly Palette[] Palettes =
    {
        new("light", false, "#FFFFFF", "#F3F5F8", "#ECEFF3", "#0F172A", "#475569", "#0369A1"),
        new("dark", true, "#1C1C1E", "#28282B", "#161618", "#F2F2F4", "#A6A6AD", "#4DA3FF"),
        new("ocean", true, "#0F172A", "#17233A", "#0B1222", "#E8EDF5", "#94A3BC", "#38BDF8"),
        new("dracula", true, "#282A36", "#343746", "#21222C", "#F8F8F2", "#A3AED6", "#BD93F9"),
        new("solarized", true, "#002B36", "#073B48", "#00232C", "#D3DDDD", "#93A9AE", "#2AA198"),
        new("contrast", true, "#000000", "#141414", "#000000", "#FFFFFF", "#D8D8D8", "#FFD60A")
    };

    private static readonly Dictionary<string, (string Light, string Dark)> KindColors = new()
    {
        ["Dir"] = ("#92600A", "#FBBF24"), ["Exe"] = ("#15803D", "#4ADE80"), ["Pdf"] = ("#B91C1C", "#F87171"),
        ["Img"] = ("#0369A1", "#38BDF8"), ["Doc"] = ("#1D4ED8", "#60A5FA"), ["Zip"] = ("#7E22CE", "#C084FC"),
        ["Audio"] = ("#BE185D", "#F472B6"), ["Video"] = ("#C2410C", "#FB923C"), ["Code"] = ("#0F766E", "#2DD4BF"),
        ["Lnk"] = ("#64748B", "#94A3B8")
    };

    /// <summary>In the order of the lists: like Windows, then the light ones, then the dark ones.</summary>
    public static readonly string[] LightIds = Palettes.Where(p => !p.Dark).Select(p => p.Id).ToArray();
    public static readonly string[] DarkIds = Palettes.Where(p => p.Dark).Select(p => p.Id).ToArray();
    public static readonly string[] Ids = new[] { "system" }.Concat(LightIds).Concat(DarkIds).ToArray();

    /// <summary>The chosen theme, which may be "system".</summary>
    public static string Current { get; private set; } = "ocean";
    public static bool IsDark { get; private set; } = true;
    public static event Action? Changed;

    public static string Title(string id) => id switch
    {
        "system" => T("Like Windows"),
        "light" => T("Light"),
        "dark" => T("Dark"),
        "ocean" => T("Dark Ocean"),
        "dracula" => "Dracula",
        "solarized" => "Solarized Dark",
        _ => T("High Contrast")
    };

    /// <summary>Colors every window's title bar and follows Windows when the "system" theme is chosen.</summary>
    public static void Start()
    {
        EventManager.RegisterClassHandler(typeof(Window), FrameworkElement.LoadedEvent, new RoutedEventHandler((s, _) => ColorTitleBar((Window)s)));
        SystemEvents.UserPreferenceChanged += (_, e) =>
        {
            if (e.Category == UserPreferenceCategory.General && Current == "system")
                System.Windows.Application.Current?.Dispatcher.BeginInvoke(new Action(() => Apply("system")));
        };
    }

    public static void Apply(string? id)
    {
        Current = Ids.Contains(id) ? id! : "ocean";
        var p = Find(Current);
        IsDark = p.Dark;

        var res = System.Windows.Application.Current.Resources;
        foreach (var pair in Build(p)) res[pair.Key] = Frozen(new SolidColorBrush(pair.Value));
        res["WindowBgGradient"] = Frozen(new SolidColorBrush(p.Chrome));
        res["CardBgGradient"] = Frozen(new SolidColorBrush(p.Background));

        foreach (Window w in System.Windows.Application.Current.Windows) ColorTitleBar(w);
        Changed?.Invoke();
    }

    /// <summary>Switches between the last light theme and the last dark one.</summary>
    public static void Toggle()
    {
        if (Current != "system") { if (IsDark) _lastDark = Current; else _lastLight = Current; }
        Apply(IsDark ? _lastLight : _lastDark);
    }
    private static string _lastDark = "ocean", _lastLight = "light";

    private static Palette Find(string id)
    {
        if (id == "system") id = WindowsUsesLight() ? "light" : "dark";
        return Palettes.First(x => x.Id == id);
    }

    private static bool WindowsUsesLight()
    {
        try { return Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 0) is int v && v != 0; }
        catch { return false; }
    }

    internal static Dictionary<string, Color> Build(string id) => Build(Find(id));

    /// <summary>For the small pictures of themes.</summary>
    internal static (Color Background, Color Chrome, Color Text, Color Accent) Sample(string id)
    {
        var p = Find(id);
        return (p.Background, p.Chrome, p.Text, p.Accent);
    }

    /// <summary>Background and accent of a theme, half and half.</summary>
    internal static System.Windows.Media.Brush Swatch(string id)
    {
        if (id == "system") return Controls.Symbols.Stripes("#FFFFFF", "#000000");
        var p = Find(id);
        return Controls.Symbols.Stripes(p.Background.ToString(), p.Accent.ToString());
    }

    private static Dictionary<string, Color> Build(Palette p)
    {
        Color Toward(double amount) => Mix(p.Background, p.Text, amount);
        bool strong = p.Id == "contrast";
        var hover = Mix(p.Surface, p.Text, p.Dark ? 0.10 : 0.07);
        var stripe = Toward(p.Dark ? 0.035 : 0.03);

        // The hardest background on which secondary text and links appear
        var worst = hover;
        var dim = Readable(p.Dim, worst, TextContrast);
        var accent = Readable(p.Accent, worst, TextContrast);

        // A light accent carries dark letters; a dark one is deepened until white letters are clear on it
        var selection = p.Accent;
        var selectionText = Contrast(Colors.White, selection) >= TextContrast ? Colors.White : Hex("#06121F");
        if (!p.Dark) { selection = Hex("#1D4ED8"); selectionText = Colors.White; }
        else if (Contrast(selectionText, selection) < TextContrast) selection = Readable(selection, selectionText, TextContrast);

        Color Signal(string light, string dark) => Readable(Hex(p.Dark ? dark : light), worst, TextContrast);
        Color Tint(string color, double amount) => Mix(p.Background, Hex(color), amount);

        var c = new Dictionary<string, Color>
        {
            ["BgPrimary"] = p.Background,
            ["BgCard"] = p.Chrome,
            ["BgSurface"] = p.Surface,
            ["BgSurfaceHover"] = hover,
            ["BgInput"] = p.Dark ? Mix(p.Background, Colors.Black, 0.18) : p.Background,
            ["BgAltRow"] = stripe,
            ["BgTabSelected"] = hover,
            ["BgTabHover"] = Toward(0.075),
            ["BgBadge"] = p.Surface,
            ["BgPopup"] = p.Dark ? Mix(p.Background, p.Surface, 0.5) : p.Background,
            ["BorderSubtle"] = Toward(strong ? 0.45 : p.Dark ? 0.14 : 0.14),
            ["BorderControl"] = Toward(strong ? 0.75 : p.Dark ? 0.26 : 0.28),
            ["BorderHover"] = accent,
            ["GridLineBrush"] = Toward(0.08),
            ["TextPrimary"] = p.Text,
            ["TextSecondary"] = dim,
            ["TextMuted"] = Readable(Mix(p.Dim, p.Background, 0.12), worst, TextContrast),
            ["AccentBlue"] = accent,
            ["AccentIndigo"] = Signal("#4338CA", "#A5B4FC"),
            ["AccentGreen"] = Signal("#15803D", "#4ADE80"),
            ["AccentAmber"] = Signal("#B45309", "#FBBF24"),
            ["AccentRed"] = Signal("#B91C1C", "#F87171"),
            ["SelectionBg"] = selection,
            ["SelectionText"] = selectionText,
            ["SelectionIdleBg"] = Toward(p.Dark ? 0.16 : 0.12),
            ["SizeBar"] = Mix(p.Background, p.Accent, 0.6),
            ["ButtonBg"] = Hex(strong ? "#FFD60A" : "#2563EB"),
            ["ButtonHoverBg"] = Hex(strong ? "#FFE45C" : "#1D4ED8"),
            ["ButtonText"] = strong ? Colors.Black : Colors.White,
            ["CmpUniqueBg"] = Tint("#22C55E", p.Dark ? 0.22 : 0.18),
            ["CmpNewerBg"] = Tint("#3B82F6", p.Dark ? 0.30 : 0.20),
            ["CmpDiffBg"] = Tint("#F59E0B", p.Dark ? 0.22 : 0.20)
        };
        foreach (var k in KindColors)
        {
            var bg = Tint(p.Dark ? k.Value.Dark : k.Value.Light, 0.15);
            c[$"Type{k.Key}Bg"] = bg;
            c[$"Type{k.Key}Fg"] = Readable(Hex(p.Dark ? k.Value.Dark : k.Value.Light), bg, TextContrast);
        }
        // Rows marked by comparing also carry secondary text
        foreach (string row in new[] { "CmpUniqueBg", "CmpNewerBg", "CmpDiffBg", "SelectionIdleBg" })
            for (int i = 0; i < 20 && Contrast(dim, c[row]) < TextContrast; i++) c[row] = Mix(c[row], p.Background, 0.1);
        return c;
    }

    /// <summary>Quick Look stays dark in every theme, as pictures and films look best that way.</summary>
    public static void UseDarkColors(Window window)
    {
        foreach (var pair in Build(Find(IsDark ? Current : "ocean"))) window.Resources[pair.Key] = Frozen(new SolidColorBrush(pair.Value));
    }

    /// <summary>The same color, deepened or lightened until an icon of it is clearly visible on the window background.</summary>
    public static System.Windows.Media.Brush IconBrush(System.Windows.Media.Brush brush) =>
        brush is SolidColorBrush b ? Frozen(new SolidColorBrush(Readable(b.Color, Find(Current).Chrome, 3.2))) : brush;

    // ── Color math ──

    /// <summary>Moves a color toward white or black until it is readable on the given background.</summary>
    private static Color Readable(Color color, Color background, double ratio)
    {
        var target = Luminance(background) < 0.18 ? Colors.White : Colors.Black;
        for (int i = 0; i < 40 && Contrast(color, background) < ratio; i++) color = Mix(color, target, 0.05);
        return color;
    }

    /// <summary>Contrast as defined by WCAG, from 1 to 21.</summary>
    public static double Contrast(Color a, Color b)
    {
        double la = Luminance(a), lb = Luminance(b);
        return (Math.Max(la, lb) + 0.05) / (Math.Min(la, lb) + 0.05);
    }

    private static double Luminance(Color c)
    {
        static double Channel(byte v)
        {
            double s = v / 255.0;
            return s <= 0.03928 ? s / 12.92 : Math.Pow((s + 0.055) / 1.055, 2.4);
        }
        return 0.2126 * Channel(c.R) + 0.7152 * Channel(c.G) + 0.0722 * Channel(c.B);
    }

    private static Color Mix(Color a, Color b, double amount) => Color.FromRgb(
        (byte)Math.Round(a.R + (b.R - a.R) * amount),
        (byte)Math.Round(a.G + (b.G - a.G) * amount),
        (byte)Math.Round(a.B + (b.B - a.B) * amount));

    private static Color Hex(string value) => (Color)System.Windows.Media.ColorConverter.ConvertFromString(value);

    private static T Frozen<T>(T brush) where T : Freezable
    {
        brush.Freeze();
        return brush;
    }

    // ── Title bars ──

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);

    private static void ColorTitleBar(Window window)
    {
        try
        {
            IntPtr handle = new WindowInteropHelper(window).Handle;
            if (handle == IntPtr.Zero) return;
            int dark = IsDark ? 1 : 0;
            // 20 since Windows 10 version 2004, 19 before
            if (DwmSetWindowAttribute(handle, 20, ref dark, sizeof(int)) != 0) DwmSetWindowAttribute(handle, 19, ref dark, sizeof(int));
            // Windows 11: the bar has the color of the window below it
            if (window.TryFindResource("BgCard") is SolidColorBrush back && window.TryFindResource("TextPrimary") is SolidColorBrush text)
            {
                int bar = back.Color.R | back.Color.G << 8 | back.Color.B << 16, letters = text.Color.R | text.Color.G << 8 | text.Color.B << 16;
                DwmSetWindowAttribute(handle, 35, ref bar, sizeof(int));
                DwmSetWindowAttribute(handle, 36, ref letters, sizeof(int));
            }
        }
        catch (DllNotFoundException) { }
    }
}
