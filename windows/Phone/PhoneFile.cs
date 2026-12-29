using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading;

namespace MarGibFiles.Phone;

/// <summary>The way to a phone. Only the first two are good enough to delete anything afterwards.</summary>
public enum PhoneRoute
{
    /// <summary>Android with a cable and "File transfer".</summary>
    Cable,
    /// <summary>A phone or camera with a cable that shows only pictures.</summary>
    CableImages,
    IPhone,
    /// <summary>Phone Link of Windows. It goes over the network.</summary>
    CrossDevice,
    /// <summary>A memory card, a disk or any folder.</summary>
    Folder
}

/// <summary>What the user has to do before a phone can be read.</summary>
public enum PhoneState
{
    Ready, Gone, Charging, Locked, Busy,
    /// <summary>It was ready and answers no more. Only taking the cable out and putting it in again helps.</summary>
    Stuck
}

public enum MediaKind
{
    Photo,
    Video,
    /// <summary>A small file that belongs to a photo, with its changes or its description.</summary>
    Side,
    Other
}

/// <summary>A file on a phone.</summary>
public sealed class PhoneFile
{
    /// <summary>The place on the phone. It stays the same after the cable is plugged in again, unlike the numbers that phones give.</summary>
    public string Path = "";
    public string Id = "";
    public string Name = "";
    public long Size;
    public DateTime Modified;
    public bool IsFolder;

    /// <summary>A film of its own, and not the short one that belongs to a photo.</summary>
    public bool IsFilm;

    /// <summary>The phone has more than one file with this path, so it is not certain which one an answer is about.</summary>
    public bool IsAmbiguous;

    public MediaKind Kind => PhoneMedia.KindOf(Name);
    public string Folder => Path.LastIndexOf('/') is >= 0 and var at ? Path.Substring(0, at) : "";

    /// <summary>When it was taken, as far as the name or the phone tell it. What the file itself says is known only after it was copied.</summary>
    public DateTime Taken => PhoneMedia.DateInName(Name) ?? (PhoneMedia.IsPossible(Modified) ? Modified : DateTime.MinValue);
}

public static class PhoneMedia
{
    private static readonly HashSet<string>
        Photos = new(StringComparer.OrdinalIgnoreCase) { ".jpg", ".jpeg", ".png", ".gif", ".heic", ".heif", ".webp", ".avif", ".tif", ".tiff", ".bmp", ".raw", ".cr2", ".cr3", ".nef", ".arw", ".dng", ".orf", ".rw2", ".raf" },
        Videos = new(StringComparer.OrdinalIgnoreCase) { ".mp4", ".mov", ".m4v", ".3gp", ".avi", ".mkv", ".mts", ".m2ts", ".webm" },
        Sides = new(StringComparer.OrdinalIgnoreCase) { ".aae", ".xmp" };

    public static MediaKind KindOf(string name)
    {
        int dot = name.LastIndexOf('.');
        string end = dot < 0 ? "" : name.Substring(dot);
        return Photos.Contains(end) ? MediaKind.Photo : Videos.Contains(end) ? MediaKind.Video : Sides.Contains(end) ? MediaKind.Side : MediaKind.Other;
    }

    /// <summary>Different photos of one camera have the same size, so the size says nothing.</summary>
    public static bool HasFixedSize(string name) => name.Substring(Math.Max(0, name.LastIndexOf('.'))).ToLowerInvariant() is ".raw" or ".arw" or ".nef" or ".cr2" or ".dng" or ".orf" or ".rw2" or ".raf" or ".bmp" or ".tif" or ".tiff";

    public static bool IsPossible(DateTime date) => date.Year >= 1990 && date < DateTime.Now.AddDays(1);

    // 20260714_101512, IMG-20260714-WA0001, Screenshot_2026-07-14-10-15-12
    private static readonly Regex Dates = new(@"(?<!\d)(199\d|20\d\d)[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\d|3[01])(?:[-_. T]?([01]\d|2[0-3])[-_.]?([0-5]\d)[-_.]?([0-5]\d))?(?!\d{5})", RegexOptions.Compiled | RegexOptions.CultureInvariant);

    public static DateTime? DateInName(string name)
    {
        if (Dates.Match(name) is not { Success: true } m) return null;
        int Part(int group) => m.Groups[group].Success ? int.Parse(m.Groups[group].Value, CultureInfo.InvariantCulture) : 0;
        if (Part(3) > DateTime.DaysInMonth(Part(1), Part(2))) return null;
        var date = new DateTime(Part(1), Part(2), Part(3), Part(4), Part(5), Part(6), DateTimeKind.Local);
        return IsPossible(date) ? date : null;
    }

    /// <summary>
    /// Files that belong together: a photo with its short film, its raw data or its changes. They are chosen, counted and
    /// deleted only as a whole. An iPhone names a changed photo "IMG_E1234".
    /// </summary>
    public static string UnitOf(PhoneFile file)
    {
        string stem = file.Name.LastIndexOf('.') is > 0 and var dot ? file.Name.Substring(0, dot) : file.Name;
        // "IMG_1234.HEIC.aae" and "IMG_1234.jpg.xmp" belong to the photo too
        if (file.Kind == MediaKind.Side && KindOf(stem) is MediaKind.Photo or MediaKind.Video) stem = stem.Substring(0, stem.LastIndexOf('.'));
        var edited = Regex.Match(stem, @"^([A-Za-z]{3}_)E(\d{4})$");
        if (edited.Success) stem = edited.Groups[1].Value + edited.Groups[2].Value;
        return file.Folder + "/" + stem.ToUpperInvariant();
    }
}

/// <summary>Trouble with the phone, and not with the disk of the computer.</summary>
public sealed class PhoneException : IOException
{
    public PhoneException(string message, Exception? inner = null) : base(message, inner) { }

    /// <summary>The file itself is not there any more, or cannot be read whatever is tried.</summary>
    public bool IsFinal;
}

/// <summary>A connection with a phone. All its methods but one are called from one thread, one after another.</summary>
public interface IPhoneSource : IDisposable
{
    string Name { get; }

    /// <summary>The same for the phone after every connection.</summary>
    string Serial { get; }
    PhoneRoute Route { get; }

    /// <summary>An iPhone that converts photos tells the size before the conversion.</summary>
    bool MayConvert { get; }

    /// <summary>
    /// Any part of a file can be read with one short question. Without this a file has to be read to its end, because many
    /// phones hang when somebody goes away in the middle.
    /// </summary>
    bool GivesParts { get; }

    PhoneState Look();

    /// <summary>All files that can be copied, told one after another. Folders of programs and thumbnails are left out.</summary>
    void List(Action<PhoneFile> found, CancellationToken cancel);

    /// <summary>
    /// Everything in one folder, also files of other kinds and hidden ones. An empty path gives the storages. Null when there
    /// is no such folder.
    /// </summary>
    List<PhoneFile>? Browse(string path);

    /// <summary>The content from a place, or from the beginning (<paramref name="begins"/> is 0) when the phone cannot do that.</summary>
    Stream Open(PhoneFile file, long from, out long begins);

    /// <summary>What the phone says about a file now, and null when it is not there any more.</summary>
    PhoneFile? Stat(PhoneFile file);

    /// <summary>The connection was made for changes, and the phone lets files be deleted.</summary>
    bool MayDelete { get; }

    /// <summary>Deletes one file. <see cref="PhoneClean"/> uses it after it has asked <see cref="PhoneRules"/>, and <see cref="PhoneWrite"/> when the user chose it.</summary>
    void Delete(PhoneFile file);

    /// <summary>Makes a file and fills it with all the bytes that <paramref name="read"/> gives. An error there leaves the phone usable.</summary>
    void Send(string folder, string name, DateTime modified, long size, Func<byte[], int> read);
    void Rename(PhoneFile file, string name);
    void NewFolder(string parent, string name);

    /// <summary>Free space in all storages, and -1 when the phone does not tell.</summary>
    long Free { get; }

    /// <summary>Ends a call that waits for the phone. The only method that may be called at the same time as another.</summary>
    void Interrupt();
}
