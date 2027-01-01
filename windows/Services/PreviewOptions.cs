using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using System.Windows;
using MarGibFiles.Models;

namespace MarGibFiles.Services;

/// <summary>What the preview remembers.</summary>
internal static class PreviewOptions
{
    public static bool PhotoList = true, FilmList = true, MusicList = true, BookList = true, PlayNext;

    /// <summary>Whether the list is shown beside files of a kind.</summary>
    public static bool HasList(string kind) => kind switch { "img" => PhotoList, "video" => FilmList, "book" or "pdf" => BookList, _ => MusicList };

    public static void SetList(string kind, bool on)
    {
        if (kind == "img") PhotoList = on;
        else if (kind == "video") FilmList = on;
        else if (kind is "book" or "pdf") BookList = on;
        else MusicList = on;
    }
}

/// <summary>The files that a preview was opened from.</summary>
internal sealed class PreviewFiles
{
    public string Folder = "";
    public bool IsFlat;
    public IReadOnlyList<FileEntryItem> Rows = Array.Empty<FileEntryItem>(), All = Array.Empty<FileEntryItem>();
    public ICollection<FileEntryItem> Selected = Array.Empty<FileEntryItem>();
    public FileEntryItem Current = null!;

    /// <summary>The cursor follows the file on the screen.</summary>
    public Action<AlbumEntry> PointTo = _ => { };

    /// <summary>The same list as it is now, or null when something else is shown there.</summary>
    public Func<(IReadOnlyList<FileEntryItem> Rows, IReadOnlyList<FileEntryItem> All)?> Now = () => null;
}

/// <summary>What a preview needs from the main window.</summary>
internal interface IPreviewHost
{
    /// <summary>Where the file is on this computer; null when it could not come here.</summary>
    Task<string?> FetchAsync(Window window, FileEntryItem item);

    /// <summary>Where files go from the preview: the folder of the other panel. Null when it does not take them.</summary>
    string? OtherFolder { get; }
    bool AsksBeforeTrash { get; }

    /// <summary>Copies or moves with the queue of the panels.</summary>
    Task<TransferJob?> CarryAsync(List<string> files, string folder, bool isMove);
    Task RefreshAsync();

    /// <summary>A panel shows a folder again, or another one.</summary>
    event Action? FolderShown;
}
