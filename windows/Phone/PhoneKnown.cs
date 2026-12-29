using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace MarGibFiles.Phone;

/// <summary>What is known about the copy of a file before anything is copied.</summary>
public enum PhoneCopyKnown
{
    None,
    /// <summary>A file with the same name and size is in the target folder. Nobody has compared them.</summary>
    Probably,
    /// <summary>This program copied it to the target folder and has its sums.</summary>
    Copied,
    /// <summary>The same, and the copy was read from the disk again.</summary>
    Checked,
    /// <summary>The copy is on another disk.</summary>
    Elsewhere
}

/// <summary>Finds copies: in the journals of other tasks with the same phone, and in the target folder by names and sizes.</summary>
public sealed class PhoneKnown
{
    private sealed class There { public string Place = ""; public long Size; public DateTime Modified; }

    private readonly Dictionary<string, List<There>> _there = new(StringComparer.Ordinal);
    private readonly Dictionary<string, There> _places = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> _taken = new(StringComparer.OrdinalIgnoreCase);
    private readonly IReadOnlyList<PhoneJournal> _journals;
    private readonly string _volume, _target;

    public PhoneKnown(PhoneDisk disk, IReadOnlyList<PhoneJournal> journals)
    {
        (_journals, _volume, _target) = (journals, disk.Volume, disk.Target);
        foreach (var (place, name, size, modified) in disk.Files())
        {
            var one = new There { Place = place, Size = size, Modified = modified };
            _places[place] = one;
            Add(PhonePlace.KeyOf(name), one);
            if (PhonePlace.KeyWithoutNumber(name) is { } key) Add(key, one);
        }

        void Add(string key, There one)
        {
            if (!_there.TryGetValue(key, out var list)) _there[key] = list = new List<There>();
            list.Add(one);
        }
    }

    /// <summary>The place already belongs to another file of the phone.</summary>
    public bool IsTaken(string place) => _taken.Contains(place);
    public void Take(string place) => _taken.Add(place);
    public void Free(string place) => _taken.Remove(place);

    private static bool IsCopy(PhoneEntry? e, PhoneFile file) => e is { State: PhoneCopyState.Copied, IsDeleted: false } && e.Is(file);

    private bool IsHere(PhoneJob job) => job.Volume == _volume && PhoneDisk.IsSameFolder(job.Target, _target);

    /// <summary>
    /// The same file, copied to the same folder by another task that has its sums. Something is in the place of the copy, and
    /// <see cref="IsUntouched"/> tells whether it still looks like the copy.
    /// </summary>
    public PhoneEntry? FromJournals(PhoneFile file) =>
        _journals.Where(j => IsHere(j.Job)).Select(j => j.Find(file.Path)).FirstOrDefault(e => IsCopy(e, file) && _places.ContainsKey(e!.Copy));

    public bool IsUntouched(PhoneEntry e) => _places.TryGetValue(e.Copy, out var there) && e.Fits(there.Size, there.Modified);

    /// <summary>
    /// A file with the same name and size, anywhere in the folder. It is probably the copy, and to be sure both would have to
    /// be read. Only an iPhone gets away with another size, because it converts photos on the way.
    /// </summary>
    public string? Present(PhoneFile file, bool mayConvert)
    {
        if (!_there.TryGetValue(PhonePlace.KeyOf(PhonePlace.SafeName(file.Name)), out var all)) return null;
        bool IsSameTime(There t) => Math.Abs((t.Modified - file.Modified).TotalSeconds) <= 2;
        var one = all.Where(t => !_taken.Contains(t.Place)).OrderByDescending(IsSameTime)
            .FirstOrDefault(t => t.Size == file.Size && (IsSameTime(t) || !PhoneMedia.HasFixedSize(file.Name)) || mayConvert && file.Kind == MediaKind.Photo && IsSameTime(t));
        if (one == null) return null;
        _taken.Add(one.Place);
        return one.Place;
    }

    /// <summary>For the window that shows what there is to copy. The path of the other disk comes with <see cref="PhoneCopyKnown.Elsewhere"/>.</summary>
    public (PhoneCopyKnown State, string Where) Look(PhoneFile file, bool mayConvert)
    {
        if (FromJournals(file) is { } copied)
        {
            // Another photo may be there now. The sums are compared before anything comes from the phone
            if (!IsUntouched(copied)) return (PhoneCopyKnown.None, "");
            Take(copied.Copy);
            return (copied.IsChecked ? PhoneCopyKnown.Checked : PhoneCopyKnown.Copied, "");
        }
        if (Present(file, mayConvert) != null) return (PhoneCopyKnown.Probably, "");
        foreach (var journal in _journals)
            if (!IsHere(journal.Job) && IsCopy(journal.Find(file.Path), file)) return (PhoneCopyKnown.Elsewhere, journal.Job.Target);
        return (PhoneCopyKnown.None, "");
    }
}
