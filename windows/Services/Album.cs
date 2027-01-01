using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using MarGibFiles.Models;

namespace MarGibFiles.Services;

/// <summary>A file in the list beside the preview.</summary>
internal sealed class AlbumEntry
{
    /// <summary>Stays the same as long as the preview is open.</summary>
    public int Id { get; set; }
    public string Path { get; set; } = "";
    public FileEntryItem Item { get; set; } = null!;

    /// <summary>The subfolder it lies in, when the files come from many folders.</summary>
    public string Folder { get; set; } = "";

    /// <summary>Somebody else has removed it while it was shown.</summary>
    public bool IsGone { get; set; }

    /// <summary>It has just got this name, and the panel may have read the folder before that.</summary>
    public bool IsFresh { get; set; }
    public string Name => Album.NameOf(Path);

    /// <summary>On a phone, on a server or in the past, so it has to come here first.</summary>
    public bool IsAway => Item.IsRemote || DirectoryReader.IsAddress(Path);
}

/// <summary>
/// The files that a preview goes through: all of one kind, in the order of the panel. The order is made once, so a file
/// that gets another name stays where it was, and "next" never leaves anything out.
/// </summary>
internal sealed class Album
{
    private readonly bool _isFlat;
    private readonly HashSet<string> _known;
    private List<AlbumEntry>? _rest;
    private int _lastId;

    /// <param name="rows">The files as the panel shows them.</param>
    /// <param name="all">Also those that a filter hides, so that they do not count as new later.</param>
    /// <param name="isFlat">The files come from many folders.</param>
    public Album(string folder, bool isFlat, IEnumerable<FileEntryItem> rows, ICollection<FileEntryItem> selected, FileEntryItem current, IEnumerable<FileEntryItem> all)
    {
        (Folder, _isFlat, Kind) = (folder, isFlat, KindOf(current));
        _known = new HashSet<string>(all.Select(i => i.FullPath), StringComparer.OrdinalIgnoreCase);
        var entries = rows.Where(Belongs).Select(EntryOf).ToList();
        var chosen = new HashSet<FileEntryItem>(selected.Where(Belongs));
        if (Kind.Length > 0 && chosen.Count > 1 && chosen.Contains(current))
        {
            _rest = entries;
            entries = entries.Where(e => chosen.Contains(e.Item)).ToList();
        }
        if (entries.All(e => e.Item != current)) entries = new List<AlbumEntry> { EntryOf(current) };
        Entries = entries;
        Now = entries.FindIndex(e => e.Item == current);
    }

    public string Folder { get; }

    /// <summary>"img", "video", "audio", "book" or "pdf". Empty when it goes through every file, and then there is no list.</summary>
    public string Kind { get; }
    public List<AlbumEntry> Entries { get; private set; }
    public int Now { get; private set; }
    public int Count => Entries.Count;
    public AlbumEntry? Current => Now >= 0 && Now < Count ? Entries[Now] : null;

    /// <summary>Only the selected files are in it.</summary>
    public bool IsPart => _rest != null;

    /// <summary>The kinds that are looked through one after another. An SVG is shown as the text that it is.</summary>
    public static string KindOf(FileEntryItem item) => !item.IsDirectory && item.FileKind is "img" or "video" or "audio" or "book" or "pdf" && !item.Extension.TrimStart('.').Equals("svg", StringComparison.OrdinalIgnoreCase) ? item.FileKind : "";

    public static string NameOf(string path) => path.Substring(path.LastIndexOfAny(new[] { '\\', '/' }) + 1);

    private bool Belongs(FileEntryItem item) => !item.IsDirectory && !item.IsParentEntry && (Kind.Length == 0 || KindOf(item) == Kind);

    private AlbumEntry EntryOf(FileEntryItem item) => new()
    {
        Id = ++_lastId, Path = item.FullPath, Item = item,
        Folder = _isFlat && item.FullPath.StartsWith(Folder, StringComparison.OrdinalIgnoreCase) && item.FullPath.Length > Folder.Length + NameOf(item.FullPath).Length
            ? item.FullPath.Substring(Folder.Length, item.FullPath.Length - Folder.Length - NameOf(item.FullPath).Length).Trim('\\', '/') : ""
    };

    public int Find(string path) => Entries.FindIndex(e => e.Path.Equals(path, StringComparison.OrdinalIgnoreCase));

    /// <summary>The place after or before the current one. There is nothing after the end.</summary>
    public int? Beside(bool forward) => forward ? Now + 1 < Count ? Now + 1 : null : Now > 0 ? Now - 1 : null;

    public void Go(int n) => Now = Math.Max(0, Math.Min(n, Count - 1));

    /// <summary>From the selected files to all of them. Those with a new name keep it.</summary>
    public void ShowAll()
    {
        if (_rest == null) return;
        var now = Current;
        var there = new HashSet<AlbumEntry>(_rest);
        // What was taken out meanwhile stays out, and what came back is not among the others
        Entries = _rest.Where(e => !_removed.Contains(e)).Concat(Entries.Where(e => !there.Contains(e))).ToList();
        _rest = null;
        Now = Math.Max(0, Entries.IndexOf(now!));
    }

    private readonly HashSet<AlbumEntry> _removed = new();

    /// <summary>The file keeps its place under its new name.</summary>
    public AlbumEntry? Rename(string from, string to)
    {
        _known.Add(to);
        if (Find(from) is not (>= 0 and var n)) return null;
        (Entries[n].Path, Entries[n].IsGone, Entries[n].IsFresh) = (to, false, true);
        return Entries[n];
    }

    /// <summary>Takes a file out. The next one is current then, or the one before it at the end.</summary>
    public AlbumEntry Remove(int n)
    {
        var entry = Entries[n];
        Entries.RemoveAt(n);
        _removed.Add(entry);
        if (n < Now || Now == Count) Now = Math.Max(0, Now - 1);
        return entry;
    }

    /// <summary>Puts a file back that was taken out, and goes to it.</summary>
    public void PutBack(int n, AlbumEntry entry)
    {
        Now = Math.Min(n, Count);
        _removed.Remove(entry);
        entry.IsFresh = true;
        Entries.Insert(Now, entry);
    }

    /// <summary>The panel has read the folder again: files that are gone leave, and new ones come to the end.</summary>
    /// <returns>True when anything changed.</returns>
    public bool Update(IEnumerable<FileEntryItem> rows, IEnumerable<FileEntryItem> all)
    {
        var there = new HashSet<string>(all.Select(i => i.FullPath), StringComparer.OrdinalIgnoreCase);
        var now = Current;
        int before = Count;
        bool isNew = false;
        foreach (var e in Entries)
        {
            bool isThere = there.Contains(e.Path), isGone = !isThere && !e.IsFresh;
            if (isThere) e.IsFresh = false;
            isNew |= e.IsGone != isGone;
            e.IsGone = isGone;
        }
        Entries.RemoveAll(e => e.IsGone && e != now);
        foreach (var item in rows)
        {
            if (!_known.Add(item.FullPath) || IsPart || !Belongs(item)) continue;
            Entries.Add(EntryOf(item));
            isNew = true;
        }
        Now = now == null ? 0 : Entries.IndexOf(now);
        return isNew || before != Count;
    }
}
