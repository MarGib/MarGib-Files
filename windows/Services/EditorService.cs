using System;
using System.IO;
using System.Windows;
using MarGibFiles.Controls;
using MarGibFiles.Editing;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>What the editor remembers for the next file.</summary>
public static class EditorOptions
{
    public static bool ShowsNumbers, ShowsColors, Wraps, ShowsMarks;
    public static double TextSize = StartValues.EditorTextSize;
    public static event Action? Changed;
    public static void Tell() => Changed?.Invoke();
}

/// <summary>Opens text files, to look at them or to change them, in the same window.</summary>
public static class EditorService
{
    /// <summary>Larger files can only be looked at, and only their beginning.</summary>
    public const long LargestEdited = 50L << 20;
    public const int LargestShown = 100 << 20;

    private static bool _isLoaded;

    /// <summary>The table of languages is read when the first text is opened.</summary>
    internal static void LoadLanguages()
    {
        if (_isLoaded) return;
        _isLoaded = true;
        Syntax.Load(ReadPacked("syntax.json") ?? throw new InvalidOperationException("syntax.json is missing"));
    }

    /// <summary>Text has no zero bytes, except in UTF-16, which begins with a mark.</summary>
    public static bool IsText(string path)
    {
        try
        {
            using var file = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var bytes = new byte[Math.Min(1 << 16, file.Length)];
            int read = file.Read(bytes, 0, bytes.Length);
            return (read >= 2 && (bytes[0], bytes[1]) is (0xFF, 0xFE) or (0xFE, 0xFF)) || Array.IndexOf(bytes, (byte)0, 0, read) < 0;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
    }

    /// <summary>True when the file was saved.</summary>
    public static bool OpenEditor(Window owner, string path)
    {
        if (!IsText(path) && File.Exists(path) && new FileInfo(path).Length > 0)
        {
            DialogsService.ShowInfo(owner, Path.GetFileName(path), T("This is not a text file."), "⚠", "#F59E0B");
            return false;
        }
        return Open(owner, path, true);
    }

    /// <summary>Quick Look of a text: nothing can be changed until F4 is pressed.</summary>
    public static bool View(Window owner, string path) => Open(owner, path, false);

    private static bool Open(Window owner, string path, bool edits)
    {
        var window = new EditorWindow(owner, path, edits);
        window.ShowDialog();
        return window.WasSaved;
    }
}
