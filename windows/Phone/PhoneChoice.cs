using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;

namespace MarGibFiles.Phone;

public enum WantedKind { All, Photos, Films }

/// <summary>Files that are taken, counted and deleted only together.</summary>
public sealed class PhoneUnit
{
    public readonly List<PhoneFile> Files = new();
    public string Folder => Files[0].Folder;

    /// <summary>The short film of a photo does not make it a film.</summary>
    public bool IsFilm;
    public long Size;
    public DateTime Taken;
}

/// <summary>How much space is needed and there is, with a bit left for Windows.</summary>
public sealed class PhoneSpace
{
    public long Needed, Free, Reserve;
    public long Short => Math.Max(0, Needed + Reserve - Free);
    public static long ReserveOf(bool isSystemDisk) => isSystemDisk ? 10L << 30 : 1L << 30;
}

/// <summary>What the user wants to copy, out of everything on the phone.</summary>
public static class PhoneChoice
{
    /// <summary>The oldest first, so that a part that fits ends at a day that can be named.</summary>
    public static List<PhoneUnit> Units(IEnumerable<PhoneFile> files)
    {
        var units = new Dictionary<string, PhoneUnit>(StringComparer.Ordinal);
        foreach (var f in files)
        {
            string key = PhoneMedia.UnitOf(f);
            if (!units.TryGetValue(key, out var unit)) units[key] = unit = new PhoneUnit();
            unit.Files.Add(f);
            unit.Size += f.Size;
        }
        foreach (var unit in units.Values)
        {
            unit.Files.Sort((a, b) => a.Kind != b.Kind ? a.Kind.CompareTo(b.Kind) : string.CompareOrdinal(a.Path, b.Path));
            unit.Taken = unit.Files[0].Taken;
            unit.IsFilm = unit.Files[0].Kind == MediaKind.Video;
            foreach (var f in unit.Files) f.IsFilm = unit.IsFilm;
        }
        return units.Values.OrderBy(u => u.Taken).ThenBy(u => u.Files[0].Path, StringComparer.Ordinal).ToList();
    }

    public static bool Fits(PhoneUnit unit, WantedKind kind, DateTime from, DateTime to) =>
        (kind == WantedKind.All || unit.IsFilm == (kind == WantedKind.Films)) && unit.Taken >= from && unit.Taken < to;

    /// <summary>
    /// The files that a task is about, as they are on the phone now. For files taken from the panel only their folders are
    /// read, and everything in them counts, not only photos and films.
    /// </summary>
    public static List<PhoneFile> ReadFor(PhoneJob job, IEnumerable<PhoneEntry> entries, IPhoneSource source, PhoneCall call, CancellationToken cancel)
    {
        var all = new List<PhoneFile>();
        if (job.BaseFolder == null) source.List(f => { call.Beat(); all.Add(f); }, cancel);
        else
            foreach (string folder in entries.Select(e => e.Path.Substring(0, Math.Max(0, e.Path.LastIndexOf('/')))).Distinct(StringComparer.Ordinal))
            {
                cancel.ThrowIfCancellationRequested();
                call.Beat();
                if (source.Browse(folder) is { } files) all.AddRange(files.Where(f => !f.IsFolder));
            }
        return Distinct(all);
    }

    /// <summary>
    /// Phones may have several files with one name in a folder. Each gets a path of its own, always the same as long as they
    /// do not change.
    /// </summary>
    public static List<PhoneFile> Distinct(IEnumerable<PhoneFile> files)
    {
        var all = new List<PhoneFile>();
        foreach (var same in files.GroupBy(f => f.Path, StringComparer.Ordinal))
        {
            int n = 0;
            foreach (var f in same.OrderBy(f => f.Size).ThenBy(f => f.Modified).ThenBy(f => f.Id, StringComparer.Ordinal))
            {
                if (n > 0) f.Path += "\n" + n;
                all.Add(f);
                n++;
            }
            if (n > 1) foreach (var f in all.Skip(all.Count - n)) f.IsAmbiguous = true;
        }
        return all;
    }

    /// <summary>What a file takes on a disk that gives space in units of this size.</summary>
    public static long OnDisk(long size, int cluster) => (size + cluster - 1) / cluster * cluster;

    /// <summary>The oldest units that fit. There is no gap in them, so it is clear what is left for later.</summary>
    public static List<PhoneUnit> OldestThatFit(IEnumerable<PhoneUnit> units, long space, int cluster)
    {
        var chosen = new List<PhoneUnit>();
        foreach (var unit in units)
        {
            long size = unit.Files.Sum(f => OnDisk(f.Size, cluster));
            if (size > space) break;
            space -= size;
            chosen.Add(unit);
        }
        return chosen;
    }
}
