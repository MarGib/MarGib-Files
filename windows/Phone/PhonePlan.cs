using System;
using System.Collections.Generic;
using System.Linq;

namespace MarGibFiles.Phone;

/// <summary>A folder of a phone with photos or films, as a row that can be chosen.</summary>
public sealed class PhoneFolder
{
    public string Path = "";
    public bool IsChosen;
    public int Files;
    public long Size;
}

/// <summary>Everything on a phone, what the user has chosen of it, and what that means for the disk.</summary>
public sealed class PhonePlan
{
    /// <summary>What there is to copy, and what is left out because its copy is known.</summary>
    public sealed class Sum
    {
        public int Files, Photos, Films, Here, Elsewhere, TooLarge;
        public long Size, PhotosSize, FilmsSize, HereSize, ElsewhereSize, OnDisk;
        public readonly List<PhoneUnit> Units = new();
    }

    private const long LargestOnFat = (4L << 30) - 1;
    private static readonly string[] ChosenAtFirst = { "DCIM", "Pictures", "Movies" };

    private readonly Dictionary<PhoneUnit, PhoneFolder> _folderOf = new();
    private Dictionary<PhoneFile, (PhoneCopyKnown State, string Where)> _known = new();

    public readonly List<PhoneUnit> Units;
    public readonly List<PhoneFolder> Folders;
    public WantedKind Kind;
    public DateTime From = DateTime.MinValue, To = DateTime.MaxValue;

    /// <summary>Chosen one by one in the table; null when kinds, dates and folders decide.</summary>
    public HashSet<PhoneUnit>? Picked;

    /// <summary>Also what has a copy on another disk, so that there are two.</summary>
    public bool TakesElsewhere;

    public PhonePlan(IEnumerable<PhoneFile> files, bool hasManyStorages)
    {
        // A description without its photo is nothing to copy
        Units = PhoneChoice.Units(files).Where(u => u.Files[0].Kind is MediaKind.Photo or MediaKind.Video).ToList();
        var folders = new Dictionary<string, PhoneFolder>(StringComparer.Ordinal);
        foreach (var unit in Units)
        {
            string path = RowOf(unit.Folder, hasManyStorages);
            if (!folders.TryGetValue(path, out var folder))
            {
                var parts = path.Split('/');
                folders[path] = folder = new PhoneFolder { Path = path, IsChosen = ChosenAtFirst.Contains(parts[hasManyStorages && parts.Length > 1 ? 1 : 0], StringComparer.OrdinalIgnoreCase) };
            }
            _folderOf[unit] = folder;
            folder.Files += unit.Files.Count;
            folder.Size += unit.Size;
        }
        Folders = folders.Values.OrderByDescending(f => f.IsChosen).ThenByDescending(f => f.Size).ToList();
        // A camera has its own names
        if (Folders.Count > 0 && Folders.All(f => !f.IsChosen)) foreach (var f in Folders) f.IsChosen = true;
    }

    /// <summary>"Internal storage/DCIM/Camera/2026" is shown as "DCIM/Camera".</summary>
    private static string RowOf(string folder, bool hasManyStorages)
    {
        var parts = folder.Split('/');
        int first = hasManyStorages || parts.Length == 1 ? 0 : 1, top = parts.Length == 1 ? 0 : 1;
        string name = parts[top];
        int deep = name.Equals("Android", StringComparison.OrdinalIgnoreCase) ? 3 : ChosenAtFirst.Contains(name, StringComparer.OrdinalIgnoreCase) ? 2 : 1;
        return string.Join("/", parts.Skip(first).Take(top - first + deep));
    }

    public PhoneFolder FolderOf(PhoneUnit unit) => _folderOf[unit];

    /// <summary>Looks for the copies of all files. It takes long with many files, so it runs in the background and gives back what to use.</summary>
    public Dictionary<PhoneFile, (PhoneCopyKnown, string)> Look(PhoneKnown known, bool mayConvert)
    {
        var all = new Dictionary<PhoneFile, (PhoneCopyKnown, string)>();
        foreach (var unit in Units)
            foreach (var file in unit.Files) all[file] = known.Look(file, mayConvert);
        return all;
    }

    public void Use(Dictionary<PhoneFile, (PhoneCopyKnown, string)> known) => _known = known;

    public (PhoneCopyKnown State, string Where) Known(PhoneFile file) => _known.TryGetValue(file, out var known) ? known : (PhoneCopyKnown.None, "");

    /// <summary>The folders, on any disk, with copies that other tasks made.</summary>
    public HashSet<string> OtherTargets() => new(_known.Values.Where(k => k.Item1 == PhoneCopyKnown.Elsewhere).Select(k => k.Item2), StringComparer.OrdinalIgnoreCase);

    public bool IsChosen(PhoneUnit unit) => Picked != null ? Picked.Contains(unit) : _folderOf[unit].IsChosen && PhoneChoice.Fits(unit, Kind, From, To);

    public Sum Count(int cluster, bool isFat = false, WantedKind? kind = null)
    {
        var sum = new Sum();
        foreach (var unit in Units)
        {
            if (!IsChosen(unit) || kind is { } only && only != WantedKind.All && unit.IsFilm != (only == WantedKind.Films)) continue;
            bool isLeft = false;
            foreach (var f in unit.Files)
            {
                var state = Known(f).State;
                if (state is PhoneCopyKnown.Probably or PhoneCopyKnown.Copied or PhoneCopyKnown.Checked) { sum.Here++; sum.HereSize += f.Size; continue; }
                if (state == PhoneCopyKnown.Elsewhere && !TakesElsewhere) { sum.Elsewhere++; sum.ElsewhereSize += f.Size; continue; }
                if (isFat && f.Size > LargestOnFat) { sum.TooLarge++; continue; }
                isLeft = true;
                sum.Files++;
                sum.Size += f.Size;
                sum.OnDisk += PhoneChoice.OnDisk(f.Size, cluster);
                if (unit.IsFilm) { sum.Films++; sum.FilmsSize += f.Size; } else { sum.Photos++; sum.PhotosSize += f.Size; }
            }
            if (isLeft) sum.Units.Add(unit);
        }
        return sum;
    }

    /// <summary>
    /// The files for a task: of the given units, those that are not on another disk. What is already in the folder comes
    /// too, so that the report is complete and these copies can be compared.
    /// </summary>
    public IEnumerable<PhoneFile> Wanted(bool isFat, HashSet<PhoneUnit>? only = null) =>
        from unit in Units
        where IsChosen(unit)
        from file in unit.Files
        let state = Known(file).State
        where state is PhoneCopyKnown.Probably or PhoneCopyKnown.Copied or PhoneCopyKnown.Checked
            || (only == null || only.Contains(unit)) && (state != PhoneCopyKnown.Elsewhere || TakesElsewhere) && !(isFat && file.Size > LargestOnFat)
        select file;
}
