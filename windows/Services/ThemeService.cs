using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using SystemColors = System.Windows.SystemColors;
using Microsoft.Win32;
using static MarGibFiles.Services.LocalizationService;
using Color = System.Windows.Media.Color;
using Point = System.Windows.Point;

namespace MarGibFiles.Services;

/// <summary>
/// The same themes as on macOS. The older ones are a handful of base colors; everything else is mixed
/// from them, and every text color is moved away from its background until the contrast reaches 4.5:1.
/// The newer ones have their colors chosen one by one, the same on both systems, and use them as they are.
/// Every build measures the contrast in all of them.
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
        /// <summary>A button and what is chosen, where they are not blue.</summary>
        public Color? Button { get; set; }
        /// <summary>Colors that are used as they are, instead of being mixed from the base ones.</summary>
        public Dictionary<string, string>? Exact { get; set; }
    }

    private static readonly Palette[] Palettes =
    {
        new("light", false, "#FFFFFF", "#F3F5F8", "#ECEFF3", "#0F172A", "#475569", "#0369A1"),
        new("samurai", false, "#C9CDD2", "#BBC1C8", "#B5BBC3", "#141C2C", "#37415A", "#8C1C24")
        {
            Exact = new()
            {
                ["Stripe"] = "#C1C6CC", ["Hover"] = "#BEC2C8", ["Selection"] = "#22355C", ["SelectionText"] = "#FFFFFF", ["SelectionIdle"] = "#B7BBC1", ["Border"] = "#969BA4",
                ["Good"] = "#225238", ["Info"] = "#22437A", ["Warn"] = "#6A400A", ["Bad"] = "#8C1C24", ["CmpUnique"] = "#ABCCBA", ["CmpNewer"] = "#AABDD9", ["CmpDiff"] = "#D4C2A8",
                ["Dir"] = "#8C1C24", ["Exe"] = "#5A4630", ["Img"] = "#573868", ["Pdf"] = "#8E1B24", ["Doc"] = "#22437A", ["Sheet"] = "#225238",
                ["Zip"] = "#6A400A", ["Audio"] = "#7D2C54", ["Video"] = "#1A515D", ["Code"] = "#2B3F86", ["Lnk"] = "#434A57"
            }
        },
        new("bamboo", false, "#C9CDD2", "#BBC1C8", "#B5BBC3", "#14211C", "#36483F", "#1D5436")
        {
            Exact = new()
            {
                ["Stripe"] = "#C1C6CC", ["Hover"] = "#BEC3C7", ["Selection"] = "#1F4D35", ["SelectionText"] = "#FFFFFF", ["SelectionIdle"] = "#B7BCC0", ["Border"] = "#969D9F",
                ["Good"] = "#1D5436", ["Info"] = "#22437A", ["Warn"] = "#65430C", ["Bad"] = "#862923", ["CmpUnique"] = "#ABCCBA", ["CmpNewer"] = "#AABDD9", ["CmpDiff"] = "#D4C2A8",
                ["Dir"] = "#1D5436", ["Exe"] = "#56482B", ["Img"] = "#4F3E69", ["Pdf"] = "#862923", ["Doc"] = "#22437A", ["Sheet"] = "#365111",
                ["Zip"] = "#65430C", ["Audio"] = "#74334F", ["Video"] = "#145154", ["Code"] = "#2A4580", ["Lnk"] = "#434C48"
            }
        },
        new("sakura", false, "#F6E8EC", "#EBD5DD", "#E7CFD8", "#3A1A2C", "#6C475B", "#A33057")
        {
            Exact = new()
            {
                ["Stripe"] = "#F0DEE4", ["Hover"] = "#EBDCE0", ["Selection"] = "#7B2B50", ["SelectionText"] = "#FFFFFF", ["SelectionIdle"] = "#E3D3D9", ["Border"] = "#C1AEB6",
                ["Good"] = "#2D6546", ["Info"] = "#35568F", ["Warn"] = "#8A4B0C", ["Bad"] = "#A3222E", ["CmpUnique"] = "#CFE1CF", ["CmpNewer"] = "#CED3EE", ["CmpDiff"] = "#F8D7BD",
                ["Dir"] = "#A33057", ["Exe"] = "#74503A", ["Img"] = "#7A3B92", ["Pdf"] = "#A3222E", ["Doc"] = "#35568F", ["Sheet"] = "#2D6546",
                ["Zip"] = "#8A4B0C", ["Audio"] = "#A12D66", ["Video"] = "#1D646E", ["Code"] = "#54489C", ["Lnk"] = "#675760"
            }
        },
        new("sepia", false, "#F5F1E7", "#E6E0D1", "#E2DBCB", "#1F1D19", "#5C574C", "#9D4629")
        {
            Exact = new()
            {
                ["Stripe"] = "#EDE8DB", ["Hover"] = "#E8E4DB", ["Selection"] = "#9C4526", ["SelectionText"] = "#FFFFFF", ["SelectionIdle"] = "#E0DCD2", ["Border"] = "#B9B6AD",
                ["Good"] = "#46632F", ["Info"] = "#3A5A78", ["Warn"] = "#7E500C", ["Bad"] = "#98291F", ["CmpUnique"] = "#CEE9CB", ["CmpNewer"] = "#CDDAEA", ["CmpDiff"] = "#F7DFB9",
                ["Dir"] = "#9D4629", ["Exe"] = "#6B5540", ["Img"] = "#74476B", ["Pdf"] = "#98291F", ["Doc"] = "#3A5A78", ["Sheet"] = "#46632F",
                ["Zip"] = "#7E500C", ["Audio"] = "#8F3B52", ["Video"] = "#2A6260", ["Code"] = "#47558A", ["Lnk"] = "#5F5A4F"
            }
        },
        new("fjord", false, "#E7EFF5", "#D2DFE9", "#C9D8E4", "#10273A", "#41566A", "#17608C")
        {
            Exact = new()
            {
                ["Stripe"] = "#DCE7EF", ["Hover"] = "#DAE3EA", ["Selection"] = "#1B4B6E", ["SelectionText"] = "#FFFFFF", ["SelectionIdle"] = "#D2DBE2", ["Border"] = "#ABB7C1",
                ["Good"] = "#1E6650", ["Info"] = "#1D5796", ["Warn"] = "#7C4E08", ["Bad"] = "#9C2A34", ["CmpUnique"] = "#C3E7D6", ["CmpNewer"] = "#C2D8F5", ["CmpDiff"] = "#ECDDC4",
                ["Dir"] = "#17608C", ["Exe"] = "#5E5140", ["Img"] = "#64468F", ["Pdf"] = "#9C2A34", ["Doc"] = "#1D5796", ["Sheet"] = "#1E6650",
                ["Zip"] = "#7C4E08", ["Audio"] = "#8B3568", ["Video"] = "#0E6672", ["Code"] = "#3A4DA0", ["Lnk"] = "#4E5C69"
            }
        },
        new("lavender", false, "#F1ECFA", "#DFD6F0", "#DACFEC", "#271B44", "#584A7A", "#6A42B8")
        {
            Exact = new()
            {
                ["Stripe"] = "#E8E1F5", ["Hover"] = "#E5DFEF", ["Selection"] = "#523399", ["SelectionText"] = "#FFFFFF", ["SelectionIdle"] = "#DDD7E8", ["Border"] = "#B8B1C7",
                ["Good"] = "#276446", ["Info"] = "#3454A6", ["Warn"] = "#824A0C", ["Bad"] = "#9E2647", ["CmpUnique"] = "#CBE5DA", ["CmpNewer"] = "#CAD6F9", ["CmpDiff"] = "#F4DBC8",
                ["Dir"] = "#6A42B8", ["Exe"] = "#6A4B45", ["Img"] = "#8A2F96", ["Pdf"] = "#9E2647", ["Doc"] = "#3454A6", ["Sheet"] = "#276446",
                ["Zip"] = "#824A0C", ["Audio"] = "#9D2B6F", ["Video"] = "#1A6076", ["Code"] = "#454CAE", ["Lnk"] = "#5D5670"
            }
        },
        new("dark", true, "#1C1C1E", "#28282B", "#161618", "#F2F2F4", "#A6A6AD", "#4DA3FF"),
        new("ocean", true, "#0F172A", "#17233A", "#0B1222", "#E8EDF5", "#94A3BC", "#38BDF8"),
        new("dracula", true, "#282A36", "#343746", "#21222C", "#F8F8F2", "#A3AED6", "#BD93F9"),
        new("solarized", true, "#002B36", "#073B48", "#00232C", "#D3DDDD", "#93A9AE", "#2AA198"),
        new("contrast", true, "#000000", "#141414", "#000000", "#FFFFFF", "#D8D8D8", "#FFD60A"),
        new("matrix", true, "#030B06", "#0C2112", "#010502", "#6DF58C", "#48B867", "#00FF41")
        {
            Exact = new()
            {
                ["Stripe"] = "#07150B", ["Hover"] = "#0E2213", ["Selection"] = "#00B43C", ["SelectionText"] = "#000000", ["SelectionIdle"] = "#14301B", ["Border"] = "#214D2C",
                ["Good"] = "#00FF41", ["Info"] = "#5CC8FF", ["Warn"] = "#FFB52E", ["Bad"] = "#FF7A6B", ["CmpUnique"] = "#023C12", ["CmpNewer"] = "#153138", ["CmpDiff"] = "#352D0E",
                ["Dir"] = "#00E63A", ["Exe"] = "#B6E36A", ["Img"] = "#7DF0C0", ["Pdf"] = "#FF8F7A", ["Doc"] = "#7CE0A0", ["Sheet"] = "#3DDC6A",
                ["Zip"] = "#D8E04A", ["Audio"] = "#9CF59C", ["Video"] = "#3FE0C8", ["Code"] = "#00FF9C", ["Lnk"] = "#5FB878"
            }
        },
        new("orange", true, "#0D0703", "#23140A", "#060301", "#FFB866", "#CF8947", "#FF8A1F")
        {
            Exact = new()
            {
                ["Stripe"] = "#170D06", ["Hover"] = "#25190D", ["Selection"] = "#EE7F1C", ["SelectionText"] = "#000000", ["SelectionIdle"] = "#342313", ["Border"] = "#51391F",
                ["Good"] = "#9BD45A", ["Info"] = "#6FC3FF", ["Warn"] = "#FFC23D", ["Bad"] = "#FF7466", ["CmpUnique"] = "#293014", ["CmpNewer"] = "#212D35", ["CmpDiff"] = "#3D2C0F",
                ["Dir"] = "#FF8A1F", ["Exe"] = "#D9A679", ["Img"] = "#FF9E80", ["Pdf"] = "#FF7466", ["Doc"] = "#FFCB8F", ["Sheet"] = "#C6C94F",
                ["Zip"] = "#FFC23D", ["Audio"] = "#FF9A9A", ["Video"] = "#E8C08A", ["Code"] = "#FFA64D", ["Lnk"] = "#B98F69"
            }
        },
        new("sahara", false, "#D8B992", "#E2CAA8", "#CAA980", "#251A10", "#483420", "#0C464E")
        {
            Exact = new()
            {
                ["Stripe"] = "#D0B088", ["Hover"] = "#CDAF8A", ["Selection"] = "#0E4A52", ["SelectionText"] = "#FFFFFF", ["SelectionIdle"] = "#C6A985", ["Border"] = "#A68C6E",
                ["Good"] = "#2D481A", ["Info"] = "#253E76", ["Warn"] = "#5C3A06", ["Bad"] = "#7A2030", ["CmpUnique"] = "#B7BC87", ["CmpNewer"] = "#B6ADA6", ["CmpDiff"] = "#E0B275",
                ["Dir"] = "#0C464E", ["Exe"] = "#523A1E", ["Img"] = "#5A2C58", ["Pdf"] = "#7A2030", ["Doc"] = "#26407A", ["Sheet"] = "#2F4C1C",
                ["Zip"] = "#5F3A05", ["Audio"] = "#74264A", ["Video"] = "#0E4D48", ["Code"] = "#34357E", ["Lnk"] = "#443F34"
            }
        }
    };

    private static readonly Dictionary<string, (string Light, string Dark)> KindColors = new()
    {
        ["Dir"] = ("#92600A", "#FBBF24"), ["Exe"] = ("#15803D", "#4ADE80"), ["Pdf"] = ("#B91C1C", "#F87171"),
        ["Img"] = ("#0369A1", "#38BDF8"), ["Doc"] = ("#1D4ED8", "#60A5FA"), ["Zip"] = ("#7E22CE", "#C084FC"),
        ["Audio"] = ("#BE185D", "#F472B6"), ["Video"] = ("#C2410C", "#FB923C"), ["Code"] = ("#0F766E", "#2DD4BF"),
        ["Lnk"] = ("#64748B", "#94A3B8")
    };

    /// <summary>In the order of the lists: like Windows, the light ones, the dark ones, and at the end those in between, which work like light ones.</summary>
    /// <summary>Colors of code: words of the language, strings, numbers, types, functions and names, mistakes. In every theme all of them differ from one another.</summary>
    private static readonly Dictionary<string, (string Keyword, string String, string Number, string Type, string Function, string Error)> CodeColors = new()
    {
        ["light"] = ("#9B2393", "#1C6B2E", "#9A4A00", "#1F5FB4", "#4A4AA8", "#B3261E"),
        ["samurai"] = ("#8C1C24", "#225238", "#6A400A", "#573868", "#2B3F86", "#7D2C54"),
        ["bamboo"] = ("#1D5436", "#56482B", "#763900", "#22437A", "#4F3E69", "#862923"),
        ["sakura"] = ("#A33057", "#2D6546", "#74503A", "#35568F", "#54489C", "#94410A"),
        ["sepia"] = ("#9D4629", "#46632F", "#7E500C", "#2A6260", "#47558A", "#8F3B52"),
        ["fjord"] = ("#17608C", "#1E6650", "#7C4E08", "#64468F", "#3A4DA0", "#9C2A34"),
        ["lavender"] = ("#6A42B8", "#276446", "#824A0C", "#1A6076", "#454CAE", "#9E2647"),
        ["dark"] = ("#FF7AB2", "#7FD88F", "#FFB55A", "#6CC7F5", "#B9A5FF", "#FF8A80"),
        ["ocean"] = ("#38BDF8", "#7EE2A8", "#FBBF6B", "#C4B5FD", "#F9A8D4", "#FF8F8F"),
        ["dracula"] = ("#FF79C6", "#F1FA8C", "#BD93F9", "#8BE9FD", "#50FA7B", "#FF8A8A"),
        ["solarized"] = ("#A5B825", "#3FBFB2", "#E08A5A", "#5FB0E8", "#D9A92B", "#F0837F"),
        ["contrast"] = ("#FFD60A", "#5CFF7A", "#FFA94D", "#6FD3FF", "#E0A6FF", "#FF8A80"),
        ["matrix"] = ("#00FF41", "#B6E36A", "#FFB52E", "#5CC8FF", "#7CE0A0", "#FF7A6B"),
        ["orange"] = ("#FF8A1F", "#9BD45A", "#C6C94F", "#6FC3FF", "#FF9E80", "#FF7466"),
        ["sahara"] = ("#0C464E", "#2D481A", "#6E2A08", "#253E76", "#5A2C58", "#7A2030")
    };

    private static Dictionary<string, Color> WithCode(Palette p, Dictionary<string, Color> c)
    {
        var code = CodeColors[CodeColors.ContainsKey(p.Id) ? p.Id : p.Dark ? "dark" : "light"];
        c["SyntaxKeyword"] = Hex(code.Keyword);
        c["SyntaxString"] = Hex(code.String);
        c["SyntaxNumber"] = Hex(code.Number);
        c["SyntaxType"] = Hex(code.Type);
        c["SyntaxFunction"] = Hex(code.Function);
        c["SyntaxError"] = Hex(code.Error);
        // The same amounts of color on all three systems, measured so that every text on them stays clear
        foreach (var (row, color, amount) in new[]
        {
            ("DiffAddedBg", "AccentGreen", 0.10), ("DiffRemovedBg", "AccentRed", 0.10), ("DiffAddedWordBg", "AccentGreen", 0.28), ("DiffRemovedWordBg", "AccentRed", 0.28),
            ("FoundBg", "AccentAmber", 0.35), ("ChosenBg", "AccentBlue", 0.10)
        }) c[row] = Mix(c["BgPrimary"], c[color], amount);
        // The colors of code were chosen for the themes. On the page of a book they are deepened as much as it needs
        if (!CodeColors.ContainsKey(p.Id))
            foreach (string part in LaneColors) foreach (string row in new[] { "DiffAddedBg", "DiffRemovedBg", "ChosenBg" }) c[part] = Readable(c[part], c[row], TextContrast);
        return c;
    }

    /// <summary>Six colors for the lanes of a graph and for people. The first one belongs to the present branch.</summary>
    public static readonly string[] LaneColors = { "SyntaxFunction", "SyntaxString", "SyntaxType", "SyntaxNumber", "SyntaxKeyword", "SyntaxError" };

    public static readonly string[] MiddleIds = { "sahara" };
    public static readonly string[] LightIds = Palettes.Where(p => !p.Dark && !MiddleIds.Contains(p.Id)).Select(p => p.Id).ToArray();
    public static readonly string[] DarkIds = Palettes.Where(p => p.Dark).Select(p => p.Id).ToArray();
    public static readonly string[] Ids = new[] { "system" }.Concat(LightIds).Concat(DarkIds).Concat(MiddleIds).ToArray();

    /// <summary>The chosen theme, which may be "system".</summary>
    public static string Current { get; private set; } = "ocean";
    public static bool IsDark { get; private set; } = true;
    public static event Action? Changed;

    public static string Title(string id) => id switch
    {
        "system" => T("Like the system"),
        "light" => T("Light"),
        "dark" => T("Dark"),
        "ocean" => T("Dark Ocean"),
        "dracula" => "Dracula",
        "solarized" => "Solarized Dark",
        "samurai" => T("Samurai"),
        "bamboo" => T("Bamboo"),
        "sakura" => T("Sakura"),
        "sepia" => T("Sepia"),
        "fjord" => T("Fjord"),
        "lavender" => T("Lavender"),
        "sahara" => T("Sahara"),
        "matrix" => "Matrix",
        "orange" => "Orange",
        _ => T("High Contrast")
    };

    /// <summary>Colors every window's title bar and follows Windows when the "system" theme is chosen.</summary>
    public static void Start()
    {
        // Menus and tips are windows of their own
        EventManager.RegisterClassHandler(typeof(System.Windows.Controls.ContextMenu), System.Windows.Controls.ContextMenu.OpenedEvent, new RoutedEventHandler((s, _) => DressLike(((System.Windows.Controls.ContextMenu)s).PlacementTarget, (FrameworkElement)s)));
        EventManager.RegisterClassHandler(typeof(System.Windows.Controls.ToolTip), System.Windows.Controls.ToolTip.OpenedEvent, new RoutedEventHandler((s, _) => DressLike(((System.Windows.Controls.ToolTip)s).PlacementTarget, (FrameworkElement)s)));
        EventManager.RegisterClassHandler(typeof(Window), FrameworkElement.LoadedEvent, new RoutedEventHandler((s, _) => { ColorTitleBar((Window)s); Controls.ProgramFonts.Speak((Window)s); }));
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
        Controls.FileIcons.Forget();

        Fill(System.Windows.Application.Current.Resources, p);
        foreach (Window w in System.Windows.Application.Current.Windows) ColorTitleBar(w);
        Changed?.Invoke();
    }

    private static void Fill(ResourceDictionary res, Palette p)
    {
        foreach (var pair in Build(p)) res[pair.Key] = Frozen(new SolidColorBrush(pair.Value));
        res["WindowBgGradient"] = Frozen(new SolidColorBrush(p.Chrome));
        res["CardBgGradient"] = Frozen(new SolidColorBrush(p.Background));
        // Parts drawn by Windows itself, such as the corner between two scroll bars, take the colors of the theme too
        foreach (var (key, name) in new (ResourceKey, string)[]
        {
            (SystemColors.ControlBrushKey, "BgPrimary"), (SystemColors.WindowBrushKey, "BgPrimary"), (SystemColors.ControlTextBrushKey, "TextPrimary"), (SystemColors.WindowTextBrushKey, "TextPrimary"),
            (SystemColors.GrayTextBrushKey, "TextSecondary"), (SystemColors.HighlightBrushKey, "SelectionBg"), (SystemColors.HighlightTextBrushKey, "SelectionText"),
            (SystemColors.InactiveSelectionHighlightBrushKey, "SelectionIdleBg"), (SystemColors.InactiveSelectionHighlightTextBrushKey, "TextPrimary"), (SystemColors.HotTrackBrushKey, "AccentBlue")
        }) res[key] = res[name];
    }

    // ── A window in the colors of a book ──

    /// <summary>Colors of a window that has others than the program.</summary>
    private sealed class Dressing : ResourceDictionary
    {
        public Dressing(Books.Paper paper)
        {
            Paper = paper;
            Fill(this, PaletteOf(paper));
        }
        public Books.Paper Paper { get; }
    }

    /// <summary>The window of a white page is the light theme. Others are mixed from the page, its letters and its links.</summary>
    private static Palette PaletteOf(Books.Paper paper)
    {
        if (paper == Books.Paper.White) return Find("light");
        Color back = paper.Back.Color, text = paper.Text.Color, link = paper.Link.Color;
        string Name(double part) => Mix(back, text, part).ToString();
        return new($"page-{paper.Id}", paper.IsDark, back.ToString(), Name(paper.IsDark ? 0.11 : 0.05), Name(paper.IsDark ? 0.05 : 0.08), text.ToString(), paper.Dim.Color.ToString(), link.ToString()) { Button = link };
    }

    private static Dressing? DressingOf(FrameworkElement element) => element.Resources.MergedDictionaries.OfType<Dressing>().FirstOrDefault();

    /// <summary>Gives a window the colors of a page, or its usual ones.</summary>
    internal static void Dress(Window window, Books.Paper? paper)
    {
        if (DressingOf(window)?.Paper == paper) return;
        Put(window, paper == null ? null : new Dressing(paper));
        ColorFields(window);
        ColorTitleBar(window);
    }

    /// <summary>For what opens above a window: a menu, a tip, a panel.</summary>
    internal static void DressLike(DependencyObject? from, FrameworkElement to)
    {
        var window = from == null ? null : from as Window ?? Window.GetWindow(from);
        Put(to, window == null ? null : DressingOf(window));
    }

    internal static bool IsDressed(FrameworkElement element) => Window.GetWindow(element) is { } window && DressingOf(window) != null;

    private static void Put(FrameworkElement element, Dressing? next)
    {
        var old = DressingOf(element);
        if (old == next) return;
        var all = element.Resources.MergedDictionaries;
        if (old == null) all.Add(next!);
        else if (next == null) all.Remove(old);
        else all[all.IndexOf(old)] = next;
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

    internal static Dictionary<string, Color> Build(string id) => Build(Array.Find(Books.Paper.All, p => $"page-{p.Id}" == id) is { } paper ? PaletteOf(paper) : Find(id));

    /// <summary>The colors of windows with a book, to be measured together with the themes.</summary>
    internal static readonly string[] PageIds = Books.Paper.All.Select(p => $"page-{p.Id}").ToArray();

    private static Dictionary<string, Color> Build(Palette p) => WithCode(p, p.Exact != null ? BuildExact(p, p.Exact) : BuildMixed(p));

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

    private static Dictionary<string, Color> BuildExact(Palette p, Dictionary<string, string> exact)
    {
        Color Own(string name) => Hex(exact[name]);
        var texts = new[] { p.Text, p.Dim, p.Accent, Own("Good"), Own("Info"), Own("Warn"), Own("Bad") };
        // A button that is pointed at differs as much as the texts on it allow
        var pointed = p.Surface;
        for (double amount = 0.12; amount > 0; amount -= 0.01)
        {
            pointed = Mix(p.Surface, p.Text, amount);
            if (texts.All(t => Contrast(t, pointed) >= TextContrast)) break;
        }
        var c = new Dictionary<string, Color>
        {
            ["BgPrimary"] = p.Background, ["BgPopup"] = p.Background, ["BgCard"] = p.Chrome, ["BgSurface"] = p.Surface, ["BgBadge"] = p.Surface,
            ["BgSurfaceHover"] = pointed, ["BgTabSelected"] = pointed, ["BgTabHover"] = Own("Hover"), ["BgAltRow"] = Own("Stripe"),
            ["BgInput"] = p.Background,
            // On the darker bars of light themes a lighter color stands out, and texts on it are even clearer
            ["ChromeHover"] = p.Dark ? pointed : Mix(p.Chrome, Colors.White, 0.45),
            ["BorderSubtle"] = Own("Border"), ["BorderControl"] = Own("Border"), ["BorderHover"] = p.Accent, ["GridLineBrush"] = Mix(p.Background, Own("Border"), 0.5),
            ["TextPrimary"] = p.Text, ["TextSecondary"] = p.Dim, ["TextMuted"] = p.Dim,
            ["AccentBlue"] = p.Accent, ["AccentIndigo"] = Own("Info"), ["AccentGreen"] = Own("Good"), ["AccentAmber"] = Own("Warn"), ["AccentRed"] = Own("Bad"),
            ["SelectionBg"] = Own("Selection"), ["SelectionText"] = Own("SelectionText"), ["SelectionIdleBg"] = Own("SelectionIdle"),
            ["SizeBar"] = Mix(p.Background, p.Accent, 0.6),
            ["ButtonBg"] = Own("Selection"), ["ButtonHoverBg"] = Mix(Own("Selection"), p.Dark ? Colors.White : Colors.Black, 0.14), ["ButtonText"] = Own("SelectionText"),
            ["DangerBg"] = Own("Bad"), ["DangerText"] = p.Dark ? Colors.Black : Colors.White,
            ["CmpUniqueBg"] = Own("CmpUnique"), ["CmpNewerBg"] = Own("CmpNewer"), ["CmpDiffBg"] = Own("CmpDiff")
        };
        foreach (string kind in KindColors.Keys)
        {
            c[$"Type{kind}Fg"] = Own(kind);
            c[$"Type{kind}Bg"] = Mix(p.Background, Own(kind), 0.08);
        }
        return c;
    }

    /// <summary>The color of icons of a file kind and of the drawing on them, in themes that choose it.</summary>
    /// <param name="selected">On a selected row icons have the color of its text, because folders have nearly the color of the row.</param>
    internal static (Color Icon, Color Drawing)? KindColor(string kind, bool selected)
    {
        var p = Find(Current);
        if (p.Exact == null) return null;
        if (selected) return (Hex(p.Exact["SelectionText"]), Hex(p.Exact["Selection"]));
        string name = kind switch { "dir" or "remote" => "Dir", "text" or "other" or "lnk" => "Lnk", "book" => "Doc", _ => char.ToUpperInvariant(kind[0]) + kind.Substring(1) };
        return (Hex(p.Exact[name]), p.Background);
    }

    private static Dictionary<string, Color> BuildMixed(Palette p)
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
        if (p.Button is { } own) selectionText = p.Dark ? Hex("#06121F") : Colors.White;
        else if (!p.Dark) { selection = Hex("#1D4ED8"); selectionText = Colors.White; }
        else if (Contrast(selectionText, selection) < TextContrast) selection = Readable(selection, selectionText, TextContrast);

        Color Signal(string light, string dark) => Readable(Hex(p.Dark ? dark : light), worst, TextContrast);
        Color Tint(string color, double amount) => Mix(p.Background, Hex(color), amount);

        var c = new Dictionary<string, Color>
        {
            ["BgPrimary"] = p.Background,
            ["BgCard"] = p.Chrome,
            ["BgSurface"] = p.Surface,
            ["BgSurfaceHover"] = hover,
            ["ChromeHover"] = hover,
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
            ["ButtonBg"] = p.Button ?? Hex(strong ? "#FFD60A" : "#2563EB"),
            ["ButtonHoverBg"] = p.Button is { } button ? Mix(button, p.Dark ? Colors.White : Colors.Black, 0.14) : Hex(strong ? "#FFE45C" : "#1D4ED8"),
            ["ButtonText"] = p.Button != null ? selectionText : strong ? Colors.Black : Colors.White,
            ["DangerBg"] = Hex("#C81E1E"),
            ["DangerText"] = Colors.White,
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

    /// <summary>A dialog has the background of the lists, so its text fields take the color of buttons to stand out.</summary>
    public static void UseDialogColors(Window window)
    {
        void Use() => ColorFields(window);
        Use();
        Changed += Use;
        window.Closed += (_, _) => Changed -= Use;
    }

    private static void ColorFields(Window window)
    {
        var p = Find(Current);
        if (p.Exact != null && DressingOf(window) == null) window.Resources["BgInput"] = Frozen(new SolidColorBrush(p.Surface)); else window.Resources.Remove("BgInput");
    }

    /// <summary>The usual color, or a deeper one where it would be hard to see on the background of the lists.</summary>
    internal static Color OnBackground(Color color) => Readable(color, Find(Current).Background, 2.4);

    /// <summary>A color laid thinly on the background of the lists.</summary>
    internal static Color OverBackground(Color color, double strength) => Mix(Find(Current).Background, color, strength);

    /// <summary>Two colors for moving bars in themes that choose their colors; the others have a rainbow.</summary>
    internal static (Color From, Color To)? BarColors() => Find(Current) is { Exact: { } exact } p ? (p.Accent, Hex(exact["Info"])) : null;

    /// <summary>The same color, deepened or lightened until an icon of it is clearly visible on the window background.</summary>
    public static System.Windows.Media.Brush IconBrush(System.Windows.Media.Brush brush) =>
        brush is SolidColorBrush b ? Frozen(new SolidColorBrush(Readable(b.Color, Find(Current).Chrome, 3.2))) : brush;

    /// <summary>The color of a text, deepened or lightened until it can be read on a colored row.</summary>
    internal static System.Windows.Media.Brush ReadableOn(System.Windows.Media.Brush text, System.Windows.Media.Brush row) =>
        text is SolidColorBrush t && row is SolidColorBrush r ? Frozen(new SolidColorBrush(Readable(t.Color, r.Color, TextContrast))) : text;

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
            int dark = DressingOf(window)?.Paper.IsDark ?? IsDark ? 1 : 0;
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
