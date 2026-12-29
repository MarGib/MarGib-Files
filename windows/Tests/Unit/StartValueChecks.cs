using System.Web.Script.Serialization;
using MarGibFiles.Models;

namespace MarGibFiles.Tests;

/// <summary>The start values are the same as on the other systems.</summary>
internal static class StartValueChecks
{
    private static Dictionary<string, object> Shared => (Dictionary<string, object>)new JavaScriptSerializer().DeserializeObject(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "shared", "start-values.json")));

    // Places, folders and the window are only in the code that makes them, so they are looked for there
    private static readonly HashSet<string> Elsewhere = new() { "windowWidth", "windowHeight", "leftFolder", "rightFolder", "activePanel", "tabsPerPanel", "sidebarPlaces" };

    private static readonly Dictionary<string, (object Value, Array? Choices)> Ours = new()
    {
        ["theme"] = (StartValues.Theme, null), ["toolbarIcons"] = (StartValues.ToolbarIcons, null), ["toolbarShown"] = (StartValues.Toolbar, null), ["sidebarShown"] = (StartValues.Sidebar, null),
        ["keyBarShown"] = (StartValues.KeyBar, null), ["commandLineShown"] = (StartValues.CommandLine, null), ["previewShown"] = (StartValues.Preview, null), ["attributesShown"] = (StartValues.Attributes, null),
        ["hiddenFilesShown"] = (StartValues.HiddenFiles, null), ["foldersFirst"] = (StartValues.FoldersFirst, null), ["folderSizes"] = (StartValues.FolderSizes, null), ["typingFilters"] = (StartValues.TypingFilters, null),
        ["sort"] = (StartValues.Sort, StartValues.Sorts), ["askBeforeTrash"] = (StartValues.AskBeforeTrash, null), ["speedLimit"] = (StartValues.SpeedLimit, StartValues.SpeedLimits),
        ["tooltipDelay"] = (StartValues.TooltipDelay, StartValues.TooltipDelays), ["checkUpdates"] = (StartValues.CheckUpdates, null), ["listTextSize"] = (StartValues.ListTextSize, null),
        ["editorNumbers"] = (StartValues.EditorNumbers, null), ["editorColors"] = (StartValues.EditorColors, null), ["editorWrap"] = (StartValues.EditorWraps, null), ["editorMarks"] = (StartValues.EditorMarks, null),
        ["editorTextSize"] = (StartValues.EditorTextSize, null), ["playerVolume"] = (StartValues.Volume, null), ["playerSpeed"] = (StartValues.Speed, StartValues.Speeds), ["keyBar"] = (StartValues.Keys, null),
        ["newFileName"] = (StartValues.NewFile + StartValues.NewFileExtension, null), ["newFolderName"] = (StartValues.NewFolder, null), ["selectPattern"] = (StartValues.Pattern, null),
        ["splitSizeMB"] = (StartValues.SplitMegabytes, null), ["serverProtocol"] = (StartValues.Protocol, null)
    };

    private static string Text(object value) => value switch
    {
        Dictionary<string, object> d => string.Concat(d.Values), // the text and the extension
        Array a => string.Join(",", a.Cast<object>().Select(Text)),
        IFormattable n => n.ToString(null, System.Globalization.CultureInfo.InvariantCulture),
        _ => value.ToString()
    };

    public static void AreTheSameOnEverySystem()
    {
        foreach (Dictionary<string, object> v in (object[])Shared["values"])
        {
            string id = (string)v["id"];
            if (Elsewhere.Contains(id) || v.ContainsKey("since")) continue;
            Check.True(Ours.ContainsKey(id), $"nothing is known about {id}");
            var (value, choices) = Ours[id];
            Check.Same(Text(v.TryGetValue("value", out var all) ? all : ((Dictionary<string, object>)v["perSystem"])["windows"]), Text(value), id);
            if (choices != null) Check.Same(Text(v["choices"]), Text(choices), id + ", choices,");
        }
    }

    public static void NewButtonsFindTheirPlace()
    {
        string[] first = { "a", "b", "c", "d" };
        Check.Same("a b c d", string.Join(" ", ButtonOrder.Of(first, new[] { "" })));
        // The settings of a version without b, turned round, with a button that is no more and one named twice
        Check.Same("d c a b", string.Join(" ", ButtonOrder.Of(first, new[] { "d", "c", "a", "gone", "d" })));
        Check.Same("a d c b", string.Join(" ", ButtonOrder.Of(first, new[] { "d", "c", "b" })), "the first button is new");
    }

    public static void OldStartValuesChangeOnce()
    {
        var saved = new Dictionary<string, string> { ["attributes"] = "1", ["tooltipDelay"] = "1800", ["hidden"] = "1" };
        StartValues.Upgrade(saved);
        Check.Same("hidden", string.Join(",", saved.Keys));
        var chosen = new Dictionary<string, string> { ["attributes"] = "0", ["tooltipDelay"] = "3000" };
        StartValues.Upgrade(chosen);
        Check.Same("0 3000", chosen["attributes"] + " " + chosen["tooltipDelay"]);
        var later = new Dictionary<string, string> { ["startValues"] = "1", ["attributes"] = "1", ["tooltipDelay"] = "1800" };
        StartValues.Upgrade(later);
        Check.Same("1 1800", later["attributes"] + " " + later["tooltipDelay"], "chosen after the change");
        var changes = ((object[])((Dictionary<string, object>)Shared["upgrade"])["changes"]).Cast<Dictionary<string, object>>().Where(c => (string)c["system"] == "windows").Select(c => c["id"] + "=" + Text(c["from"]));
        Check.Same("attributesShown=True tooltipDelay=1800", string.Join(" ", changes), "the shared list");
    }
}
