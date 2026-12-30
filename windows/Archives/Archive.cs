using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using MarGibFiles.Phone;
using MarGibFiles.Services;

namespace MarGibFiles.Archives;

public enum EntryKind { File, Folder, Link, Copy, Special }

/// <summary>One file or folder of an archive.</summary>
public sealed class ArchiveEntry
{
    /// <summary>Its place in the archive; null for a folder that is only known from the names of its files.</summary>
    public int? Number;

    /// <summary>With "/" between the parts, without one at the beginning and at the end. Windows accepts every part, and no two entries have the same.</summary>
    public string Path = "";
    public EntryKind Kind;

    /// <summary>Of the unpacked file; below zero when the archive does not tell it, as with a packed single file.</summary>
    public long Size = -1;
    public DateTime? Time;
    public bool IsEncrypted;
    public uint? Crc;

    /// <summary>Of the entry with the content: for another name of an earlier file it is that file.</summary>
    internal int? Source;

    /// <summary>Windows does not accept the name as it was, so another one is used.</summary>
    public bool IsRenamed;
    public bool IsFolder => Kind == EntryKind.Folder;
    public bool HasContent => Kind is EntryKind.File or EntryKind.Copy && Source != null;
    public string Name => Path.Substring(Path.LastIndexOf('/') + 1);
}

/// <summary>Asks for a password, in the thread of the work, and waits. It gets the name of the archive or of the file in it, and whether a password was wrong. Null ends the work.</summary>
public delegate string? AskPassword(string name, bool wasWrong);

/// <summary>
/// Passwords that have worked, so an archive in an archive, or in another tab, need not ask again. They are nowhere but in memory.
/// </summary>
public sealed class ArchivePasswords
{
    private readonly List<string> _list = new();

    public bool HasAny { get { lock (_list) return _list.Count > 0; } }
    public void Clear() { lock (_list) _list.Clear(); }
    internal List<string> List() { lock (_list) return _list.ToList(); }

    /// <summary>The last one that worked comes first next time.</summary>
    internal void Worked(string password)
    {
        lock (_list)
        {
            _list.Remove(password);
            _list.Insert(0, password);
        }
    }
}

/// <summary>Goes through the known passwords, then asks.</summary>
internal sealed class ArchiveKeys
{
    private readonly ArchivePasswords _passwords;
    private readonly AskPassword _ask;
    private Queue<string> _known = new();
    private bool _wasAsked;

    public ArchiveKeys(ArchivePasswords passwords, AskPassword ask)
    {
        (_passwords, _ask) = (passwords, ask);
        Renew();
    }

    public string? Current { get; private set; }

    /// <summary>For the next file, which may have a password of its own.</summary>
    public void Renew() => (_known, _wasAsked) = (new Queue<string>(_passwords.List().Where(p => p != Current)), false); // the one in use has just failed

    public void Next(string name)
    {
        if (_known.Count > 0) { Current = _known.Dequeue(); return; }
        Current = _ask(name, _wasAsked) ?? throw new OperationCanceledException();
        _wasAsked = true;
    }

    public void Worked() { if (Current != null) _passwords.Worked(Current); }
}

/// <summary>An archive that was opened. Its list stays in memory; the file is read again for every content.</summary>
public sealed partial class Archive
{
    private readonly List<string> _parts;
    private readonly ArchivePasswords _passwords;

    /// <summary>Headers as they came, for reading the names again in another code page; empty when all are Unicode.</summary>
    private List<ArchiveHeader> _raw;
    private readonly HashSet<string> _stamps;

    /// <summary>How many entries the program that reads has counted, also those that are not shown.</summary>
    private readonly int _count;

    /// <summary>Folders that are in the archive once more.</summary>
    private readonly Dictionary<int, string> _again = new();

    private Archive(string path, List<string> parts, ArchivePasswords passwords, List<ArchiveHeader> raw) => (File, _parts, _passwords, _raw, _stamps, _count) = (path, parts, passwords, raw, Stamps(parts), raw.Count);

    public string File { get; }

    /// <summary>In the order of the archive, then folders that are only known from names.</summary>
    public List<ArchiveEntry> Entries { get; private set; } = new();

    /// <summary>"zip", "7z", "rar", "tar", "iso" and so on, or "raw" for a single packed file.</summary>
    public string Format { get; private set; } = "";

    /// <summary>How the whole was packed, as "gzip" around a TAR; empty for none.</summary>
    public string Filter { get; private set; } = "";

    /// <summary>The first part that is not there: files from the parts before it can still be read.</summary>
    public string? Missing { get; private set; }

    /// <summary>Entries with names that lead out of any folder, a known trick of harmful archives. They are never unpacked.</summary>
    public List<string> UnsafeNames { get; } = new();

    /// <summary>Names were written in an old code page, which had to be guessed.</summary>
    public bool HasOldNames => _raw.Count > 0;
    public bool IsEncrypted => Entries.Any(e => e.IsEncrypted);
    public long PackedSize => _parts.Sum(p => new FileInfo(DirectoryReader.LongPath(p)).Length);

    private static HashSet<string> Stamps(IEnumerable<string> parts) => new(parts.Select(p => new FileInfo(DirectoryReader.LongPath(p)) is { Exists: true } f ? $"{p}|{f.Length}|{f.LastWriteTimeUtc.Ticks}" : p));

    /// <summary>The file on the disk is another one now, so the numbers of the entries mean nothing any more.</summary>
    public bool HasChanged => !_stamps.SetEquals(Stamps(_parts));

    /// <summary>Any part opens the whole archive. A password is asked for only when even the names are encrypted.</summary>
    public static Archive Open(string path, ArchivePasswords passwords, AskPassword ask, Action<long, long>? progress, CancellationToken cancel)
    {
        var (parts, missing) = ArchiveFormat.PartsOf(path);
        var keys = new ArchiveKeys(passwords, ask);
        bool isAgain = false;
        while (true)
        {
            var headers = new List<ArchiveHeader>();
            using var reader = new ArchiveReader("list", parts, keys.Current, null, cancel);
            try
            {
                while (reader.Next() is var kind && kind != 'Q')
                    if (kind == 'E') headers.Add(reader.Header);
                    else if (kind == 'P') progress?.Invoke(reader.Progress.Done, reader.Progress.All);
            }
            catch (ArchiveException ex) when (ex.IsAboutPassword) { keys.Next(Path.GetFileName(path)); continue; }
            catch (ArchiveException) when (reader.WasCut && !isAgain) { isAgain = true; continue; }
            // What was found before a missing part can still be used
            catch (ArchiveException) when (reader.About.IsPartMissing && headers.Count > 0) { }
            catch (ArchiveException) when (missing != null) { throw new ArchiveException(ArchiveTrouble.PartMissing, missing); }
            keys.Worked();
            var archive = new Archive(path, parts, passwords, headers) { Format = reader.About.Format, Filter = reader.About.Filter, Missing = missing ?? (reader.About.IsPartMissing ? ArchiveFormat.NextName(parts) : null) };
            archive.ReadNames(CultureInfo.CurrentCulture);
            if (headers.All(h => Unicode(h.Name) != null)) archive._raw = new();
            return archive;
        }
    }

    /// <summary>Reads the names again as those of another language, when the guess was wrong.</summary>
    public void ReadNamesAs(CultureInfo language) { if (HasOldNames) ReadNames(language); }

    // ── Names ──

    private void ReadNames(CultureInfo language)
    {
        // One name alone could be read in several ways, so all of them choose one code page together
        var utf8 = new UTF8Encoding(false, true);
        var old = _raw.SelectMany(h => new[] { h.Name, h.Link }).Where(n => !ZipNames.IsWhole(utf8, n)).ToList();
        var page = old.Count > 0 ? ZipNames.Choose(old, language) : utf8;
        string Text(byte[] name) => ZipNames.IsWhole(utf8, name) ? utf8.GetString(name) : page.GetString(name);

        var entries = new List<ArchiveEntry>(_raw.Count);
        UnsafeNames.Clear();
        _again.Clear();
        // First names of copies; a later file wins over an earlier one with the same name
        var firsts = _raw.Any(h => h.Kind == 3) ? new Dictionary<string, (int Number, long Size)>(StringComparer.Ordinal) : null;
        // Two names can be one for Windows, and archives can repeat names
        var taken = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var folders = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var header in _raw)
        {
            string name = Format == "raw" ? ArchiveFormat.PackedName(File) : Text(header.Name);
            var kind = header.Kind < 4 ? new[] { EntryKind.File, EntryKind.Folder, EntryKind.Link, EntryKind.Copy }[header.Kind] : EntryKind.Special;
            (int Number, long Size)? first = kind == EntryKind.File ? (header.Number, header.Size) : null;
            if (kind == EntryKind.Copy && firsts!.TryGetValue(Bare(Text(header.Link)), out var known)) first = known;
            if (firsts != null && first is { } f) firsts[Bare(name)] = f;

            if (PlainPath(name) is not { } path) { UnsafeNames.Add(name); continue; }
            if (path.Length == 0) continue; // the folder itself, as in "tar c ."
            bool isRenamed = path != string.Join("/", PartsOf(name));
            if (kind == EntryKind.Folder) { if (!folders.Add(path)) { _again[header.Number] = path; continue; } }
            else path = Free(path, taken);
            entries.Add(new ArchiveEntry { Number = header.Number, Path = path, IsRenamed = isRenamed, Kind = kind, Size = first?.Size ?? -1, Time = header.Time, IsEncrypted = header.IsEncrypted, Crc = kind == EntryKind.File ? header.Crc : null, Source = first?.Number });
        }
        // Many archives name only files
        int count = entries.Count;
        for (int i = 0; i < count; i++)
            for (string path = entries[i].Path; path.LastIndexOf('/') is > 0 and var at && folders.Add(path = path.Substring(0, at));)
                entries.Add(new ArchiveEntry { Path = path, Kind = EntryKind.Folder });
        // A file cannot have the name of a folder beside it
        foreach (var e in entries.Where(e => !e.IsFolder && folders.Contains(e.Path))) e.Path = Free(e.Path, taken, folders);
        Entries = entries;
    }

    private static string Free(string path, HashSet<string> taken, HashSet<string>? folders = null)
    {
        if (folders == null && taken.Add(path)) return path;
        int dot = path.LastIndexOf('.'), end = dot > path.LastIndexOf('/') + 1 ? dot : path.Length;
        for (int n = 2; ; n++)
            if ($"{path.Substring(0, end)} ({n}){path.Substring(end)}" is var other && folders?.Contains(other) != true && taken.Add(other)) return other;
    }

    /// <summary>A name in UTF-8, or null when it is written in an old alphabet.</summary>
    internal static string? Unicode(byte[] name)
    {
        try { return new UTF8Encoding(false, true).GetString(name); }
        catch (DecoderFallbackException) { return null; }
    }

    /// <summary>A name as names of copies refer to it.</summary>
    private static string Bare(string name) => (name.StartsWith("./", StringComparison.Ordinal) ? name.Substring(2) : name).TrimStart('/');

    /// <summary>The path below the folder of the archive, in names that Windows accepts, or null for one that leads out of it.</summary>
    internal static string? PlainPath(string name)
    {
        // The beginning of a path of Windows, with a disk or a server
        bool hasDisk = name.Length > 1 && name[1] == ':' && name[0] is >= 'a' and <= 'z' or >= 'A' and <= 'Z' && (name.Length == 2 || name[2] is '/' or '\\');
        if (hasDisk || name.StartsWith(@"\\", StringComparison.Ordinal) || name.StartsWith("//", StringComparison.Ordinal) || name.IndexOf('\0') >= 0) return null;
        var parts = PartsOf(name);
        return parts.Contains("..") ? null : string.Join("/", parts.Select(PhonePlace.SafeName));
    }

    private static List<string> PartsOf(string name) => name.Split('/', '\\').Where(p => p is not ("" or ".")).ToList();

    /// <summary>The only folder at the top, when everything lies in it: unpacking needs no other one around it.</summary>
    public string? SingleFolder => Entries.Where(e => e.Path.IndexOf('/') < 0).Take(2).ToList() is { Count: 1 } top && top[0].IsFolder ? top[0].Path : null;

    // ── Contents ──

    /// <summary>How much has to be unpacked before this file comes, in archives that are packed as one piece.</summary>
    public long Before(ArchiveEntry entry) => Format is "7z" or "rar" || Format is "tar" or "cpio" && Filter is not ("" or "none") ? Entries.Where(e => e.Number < entry.Source).Sum(e => Math.Max(0, e.Size)) : 0;

    /// <summary>Reads files into memory, all in one go. Those that are larger or damaged are left out.</summary>
    /// <param name="got">False when it has enough.</param>
    public void Read(IEnumerable<ArchiveEntry> entries, long most, AskPassword ask, Func<ArchiveEntry, byte[], int, bool> got, CancellationToken cancel)
    {
        var wanted = entries.Where(e => e.HasContent && e.Size <= most).ToLookup(e => e.Source!.Value);
        var numbers = wanted.Select(g => g.Key).OrderBy(n => n).ToList();
        var keys = new ArchiveKeys(_passwords, ask);
        if (wanted.SelectMany(g => g).FirstOrDefault(e => e.IsEncrypted) is { } locked) keys.Next(locked.Path);
        for (int at = 0, lastCut = -1; at < numbers.Count;)
        {
            using var reader = new ArchiveReader("read", _parts, keys.Current, numbers.Skip(at), cancel);
            var content = new MemoryStream();
            try
            {
                while (reader.Next() is var kind && kind != 'Q')
                {
                    if (kind == 'E') content.SetLength(0);
                    else if (kind == 'D' && content.Length <= most) content.Write(reader.Body, 0, reader.Size);
                    if (kind != 'Z') continue;
                    at = numbers.BinarySearch(reader.Number);
                    if (reader.Failure is { IsAboutPassword: true } why) throw why;
                    at++;
                    if (reader.Failure != null || content.Length > most) continue;
                    foreach (var e in wanted[reader.Number]) if (!got(e, content.GetBuffer(), (int)content.Length)) return;
                    if (wanted[reader.Number].First().IsEncrypted) keys.Worked();
                }
                return;
            }
            catch (ArchiveException ex) when (ex.IsAboutPassword)
            {
                keys.Renew();
                keys.Next(at < numbers.Count ? wanted[numbers[at]].First().Path : Path.GetFileName(File));
            }
            catch (ArchiveException) when (reader.WasCut && lastCut != at) { lastCut = at; }
        }
    }

    /// <summary>Reads everything and compares the sums.</summary>
    /// <returns>What is damaged, with the reason.</returns>
    public List<(string Name, ArchiveException Why)> Test(AskPassword ask, Action<long, long> progress, CancellationToken cancel)
    {
        var names = Entries.Where(e => e.Number != null).ToDictionary(e => e.Number!.Value, e => e.Path);
        var keys = new ArchiveKeys(_passwords, ask);
        bool isAgain = false;
        while (true)
        {
            var bad = new List<(string, ArchiveException)>();
            string asked = Path.GetFileName(File);
            using var reader = new ArchiveReader("test", _parts, keys.Current, null, cancel);
            try
            {
                while (reader.Next() is var kind && kind != 'Q')
                {
                    if (kind == 'P') progress(reader.Progress.Done, reader.Progress.All);
                    if (kind != 'Z' || reader.Failure is not { } why) continue;
                    string name = names.TryGetValue(reader.Number, out string? known) ? known : "";
                    if (why.IsAboutPassword) { asked = name; throw why; }
                    bad.Add((name, why));
                }
                keys.Worked();
                return bad;
            }
            catch (ArchiveException ex) when (ex.IsAboutPassword) { keys.Next(asked); }
            catch (ArchiveException) when (reader.WasCut && !isAgain) { isAgain = true; }
            catch (ArchiveException ex) { bad.Add((Path.GetFileName(File), ex)); return bad; }
        }
    }
}
