using System.Collections.Generic;

namespace MarGibFiles.Models;

/// <summary>What somebody finds who starts the program for the first time. The same on every system: shared/start-values.json.</summary>
public static class StartValues
{
    public const string Theme = "system", ToolbarIcons = "color", Sort = "date_desc", Pattern = "*.*", Protocol = "SFTP", NewFile = "New file", NewFileExtension = ".txt", NewFolder = "New folder";
    public const bool Toolbar = true, Sidebar = true, KeyBar = true, CommandLine = true, Preview = false, Attributes = false, HiddenFiles = false, FoldersFirst = true, FolderSizes = true,
        TypingFilters = true, AskBeforeTrash = false, CheckUpdates = true, UpdateFromServer = true, UpdateFromGitHub = false, UpdateFromOwnServer = false, EditorNumbers = true, EditorColors = true, EditorWraps = false, EditorMarks = false, GitShown = true, GitIgnoredPale = true;
    public const int TooltipDelay = 400, SplitMegabytes = 10;
    public const double SpeedLimit = 0, ListTextSize = 12, EditorTextSize = 13, Volume = 0.85, Speed = 1;

    // What the settings and the player offer
    public static readonly string[] Sorts = { "date_desc", "date_asc", "name_asc", "ext_asc", "size_desc" };
    public static readonly double[] SpeedLimits = { 0, 1, 5, 10, 25, 50, 100, 200 }, Speeds = { 0.5, 0.75, 1, 1.25, 1.5, 2 };
    public static readonly int[] TooltipDelays = { 200, 400, 800, 1500 };
    public static readonly string[] Keys = { "rename", "view", "edit", "copyToOther", "moveToOther", "newFolder", "moveToTrash", "toggleSidebar", "quickLook" };

    /// <summary>
    /// Everything is saved, not only what the user chose, so a new start value would reach nobody who has the program. Once,
    /// a value that equals the earlier start value becomes the new one, and every other choice stays.
    /// </summary>
    public static void Upgrade(IDictionary<string, string> saved)
    {
        if (saved.Count == 0 || saved.ContainsKey("startValues")) return;
        foreach (var (key, from) in new[] { ("attributes", "1"), ("tooltipDelay", "1800") }) if (saved.TryGetValue(key, out var now) && now == from) saved.Remove(key);
    }
}
