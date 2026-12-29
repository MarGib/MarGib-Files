using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Threading;

namespace MarGibFiles.Services;

public enum DifferenceReason
{
    Missing,
    /// <summary>It is on both sides, and the newer one would replace the other.</summary>
    Newer,
    /// <summary>Of two files with one date and two sizes nobody knows which one is good.</summary>
    SameDate,
    /// <summary>A file on one side, a folder on the other.</summary>
    OtherKind,
    /// <summary>A folder on both sides, and there are differences in it.</summary>
    Inside,
    /// <summary>A folder on both sides that could not be read to the end.</summary>
    Unread
}

public sealed class FolderDifference
{
    public string Name = "";
    public DifferenceReason Reason;
    public bool IsToRight;
    public DirectoryEntry From;

    /// <summary>How many differences there are inside.</summary>
    public int Count;

    public bool CanBeCopied => Reason is DifferenceReason.Missing or DifferenceReason.Newer or DifferenceReason.SameDate;
}

/// <summary>
/// What two folders differ in, and what was left out. Folders that are on both sides are looked into, on every level, but
/// only to count what differs there. Names, sizes and dates are compared, never what is in the files.
/// </summary>
public sealed class FolderDifferences
{
    public readonly List<FolderDifference> List = new();

    /// <summary>Hidden files that differ, on any level, when they are not asked for.</summary>
    public int Hidden;

    /// <summary>Links, on any level: they are never followed.</summary>
    public int Links;

    /// <summary>There was no time for all folders. The ones without an answer are not in the list.</summary>
    public bool IsLate;

    /// <exception cref="Win32Exception">One of the two folders itself cannot be read.</exception>
    public static FolderDifferences Find(string left, string right, bool withHidden, CancellationToken cancel, TimeSpan? limit = null)
    {
        bool isRough = IsRough(left) || IsRough(right);
        var found = new FolderDifferences { _isRough = isRough };
        DateTime until = limit is { } l ? DateTime.UtcNow + l : DateTime.MaxValue;
        foreach (var (name, a, b) in Pairs(left, right))
        {
            var reason = Compare(a, b, isRough);
            if (reason == null) { if (IsLink(a, b)) found.Links++; continue; }
            bool isShown = withHidden || !(a?.IsHidden == true || b?.IsHidden == true);
            bool isToRight = a != null && (b == null || reason != DifferenceReason.Newer || a.Value.Modified >= b.Value.Modified);
            var row = new FolderDifference { Name = name, Reason = reason.Value, IsToRight = isToRight, From = (isToRight ? a : b)!.Value };
            if (reason == DifferenceReason.Inside)
            {
                bool isUnread = !found.LookInside(DirectoryReader.Slashed(left) + name, DirectoryReader.Slashed(right) + name, withHidden, isShown, until, cancel, out row.Count);
                if (found.IsLate) break;
                if (row.Count == 0 && !isUnread) continue;
                if (row.Count == 0) row.Reason = DifferenceReason.Unread;
            }
            else if (!isShown) { found.Hidden++; continue; }
            found.List.Add(row);
        }
        return found;
    }

    /// <returns>False when a folder could not be read.</returns>
    private bool LookInside(string left, string right, bool withHidden, bool isShown, DateTime until, CancellationToken cancel, out int count)
    {
        bool isRead = true;
        count = 0;
        var folders = new Stack<(string Left, string Right, bool IsShown)>();
        folders.Push((left, right, isShown));
        while (folders.Count > 0)
        {
            cancel.ThrowIfCancellationRequested();
            if (DateTime.UtcNow > until) { IsLate = true; return isRead; }
            var at = folders.Pop();
            try
            {
                foreach (var (name, a, b) in Pairs(at.Left, at.Right))
                {
                    var reason = Compare(a, b, _isRough);
                    if (reason == null) { if (IsLink(a, b)) Links++; continue; }
                    bool shown = at.IsShown && (withHidden || !(a?.IsHidden == true || b?.IsHidden == true));
                    if (reason == DifferenceReason.Inside) folders.Push((DirectoryReader.Slashed(at.Left) + name, DirectoryReader.Slashed(at.Right) + name, shown));
                    else if (shown) count++;
                    else Hidden++;
                }
            }
            catch (Win32Exception ex) when (ex.NativeErrorCode != DirectoryReader.Gone) { isRead = false; }
        }
        return isRead;
    }

    private static bool IsLink(DirectoryEntry? a, DirectoryEntry? b) => a?.IsLink == true || b?.IsLink == true;

    /// <returns>Null when there is nothing to do: both are the same, or one of them is a link.</returns>
    private static DifferenceReason? Compare(DirectoryEntry? a, DirectoryEntry? b, bool isRough)
    {
        if (IsLink(a, b)) return null;
        if (a is not { } l || b is not { } r) return DifferenceReason.Missing;
        if (l.IsDirectory != r.IsDirectory) return DifferenceReason.OtherKind;
        if (l.IsDirectory) return DifferenceReason.Inside;
        if (isRough && l.Size == r.Size) return null;
        if (!IsSameTime(l.Modified, r.Modified)) return DifferenceReason.Newer;
        return l.Size == r.Size ? null : DifferenceReason.SameDate;
    }

    private bool _isRough;

    /// <summary>FTP gives files the time of their arrival and tells it roughly, so only the size says that two are the same.</summary>
    public static bool IsRough(string folder) => folder.StartsWith("ftp", StringComparison.OrdinalIgnoreCase) && DirectoryReader.IsAddress(folder);

    /// <summary>FAT keeps the time in steps of 2 seconds.</summary>
    public static bool IsSameTime(DateTime a, DateTime b) => Math.Abs((a - b).TotalSeconds) <= 2;

    private static IEnumerable<(string Name, DirectoryEntry? Left, DirectoryEntry? Right)> Pairs(string left, string right)
    {
        var there = Entries(right).ToDictionary(e => e.Name, StringComparer.OrdinalIgnoreCase);
        foreach (var e in Entries(left))
        {
            bool isThere = there.TryGetValue(e.Name, out var other);
            if (isThere) there.Remove(e.Name);
            yield return (e.Name, e, isThere ? other : null);
        }
        foreach (var e in there.Values) yield return (e.Name, null, e);
    }

    // Windows keeps its own there. A folder in which only the case of letters makes two names cannot be told apart here
    private static IEnumerable<DirectoryEntry> Entries(string folder) => DirectoryReader.Read(folder)
        .Where(e => !(e.IsHidden && (e.Attributes & FileAttributes.System) != 0)).GroupBy(e => e.Name, StringComparer.OrdinalIgnoreCase).Select(g => g.Last());
}
