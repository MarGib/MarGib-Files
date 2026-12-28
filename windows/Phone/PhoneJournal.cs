using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;

namespace MarGibFiles.Phone;

/// <summary>How the folder with the copies is divided.</summary>
public enum PhoneLayout
{
    YearAndMonth, Month, Year, AsOnPhone, Flat,
    /// <summary>As in the panel: the folders below <see cref="PhoneJob.BaseFolder"/>.</summary>
    FromPanel
}

/// <summary>One task: from which phone, to which disk, in which order. It does not change after the beginning.</summary>
public sealed class PhoneJob
{
    public string Id = "", Serial = "", PhoneName = "", Volume = "", Target = "";
    public PhoneLayout Layout;

    /// <summary>Set when the photos come from a memory card or a folder, and not from a phone on a cable.</summary>
    public string SourceFolder = "";

    /// <summary>The way the files came, which also decides whether they can be deleted afterwards.</summary>
    public PhoneRoute Route = PhoneRoute.Folder;

    /// <summary>The folder of the phone that was shown in the panel when files were copied from there, and null for the window that puts photos in order.</summary>
    public string? BaseFolder;

    /// <summary>Photos and videos in folders of their own, with these names; empty when they stay together.</summary>
    public string PhotosFolder = "", VideosFolder = "";

    /// <summary>The name of the folder for files without a date.</summary>
    public string NoDateFolder = "";
    public bool KeepsDuplicates;
    public DateTime Created;
}

public enum PhoneCopyState
{
    /// <summary>Chosen, and nothing more.</summary>
    None,
    /// <summary>A part of it is on the disk.</summary>
    Begun,
    /// <summary>The whole file came from the phone, and its sums are known.</summary>
    Copied,
    /// <summary>A file with the same name and size was in the folder before. Nobody has compared them.</summary>
    Present,
    Missed
}

/// <summary>What is known about one file of a phone.</summary>
public sealed class PhoneEntry
{
    public string Path = "";
    public long Size;
    public DateTime Modified;
    public PhoneCopyState State;

    /// <summary>The place of the copy, from the target folder.</summary>
    public string Copy = "";

    /// <summary>SHA-256 of every piece of 8 MiB, of the bytes as they came from the phone.</summary>
    public readonly List<string> Pieces = new();
    public string Hash = "";
    public string Reason = "";

    /// <summary>When it was taken, as the file itself says.</summary>
    public DateTime Taken;

    /// <summary>The phone has converted it on the way, so the original is only there.</summary>
    public bool IsConverted;

    /// <summary>The path of another file on the phone with the same content, whose copy stands for both.</summary>
    public string SameAs = "";

    /// <summary>The copy was read from the disk again and is the same. Its size and date at that time.</summary>
    public bool IsChecked;
    public long CheckedSize;
    public DateTime CheckedTime;

    /// <summary>The disk itself was read, and not what Windows kept in the memory, and the name is written there too.</summary>
    public bool WasReadFromDisk;
    public bool IsDeleting, IsDeleted;

    /// <summary>The number of the copy in the order in which they were made.</summary>
    public int Order;

    /// <summary>
    /// The same, but known only to the program that runs now: the bytes came from the phone, and the copy was read, since it
    /// started and since its disk was connected.
    /// </summary>
    public bool IsCopiedNow, IsCheckedNow;

    public bool Is(PhoneFile file) => Path == file.Path && Size == file.Size && Modified == file.Modified;

    /// <summary>
    /// A file in the place of the copy has the size and the date that the copy had. Another photo can have the same name and
    /// size, and when only the date is different, the content has to be compared.
    /// </summary>
    public bool Fits(long size, DateTime time) =>
        (IsChecked ? size == CheckedSize : IsConverted || size == Size) && (IsChecked ? Math.Abs((time - CheckedTime).TotalSeconds) <= 2 : Math.Abs((time - Modified).TotalSeconds) <= 2);
}

/// <summary>
/// Everything that was done in a task, line by line. Lines are only added, so nothing that was written can be lost, and a
/// line that was cut by a power failure is passed over.
/// </summary>
public sealed class PhoneJournal : IDisposable
{
    public const int Piece = 8 << 20;

    private readonly FileStream _file;
    private readonly object _writing = new();
    private readonly Dictionary<string, PhoneEntry> _entries = new(StringComparer.Ordinal);
    private readonly List<PhoneEntry> _order = new();
    private readonly System.Diagnostics.Stopwatch _sinceFlush = System.Diagnostics.Stopwatch.StartNew();

    private int _copies;

    /// <summary>Lines are written now, and not read from an earlier time.</summary>
    private bool _isLive;

    public readonly string FilePath;
    public PhoneJob Job { get; private set; } = new();

    /// <summary>In the order in which they were chosen.</summary>
    public List<PhoneEntry> Entries { get { lock (_entries) return _order.ToList(); } }

    /// <summary>The user has ended the task; it does not go on by itself.</summary>
    public bool IsStopped { get; private set; }
    public bool IsFinished { get; private set; }

    private PhoneJournal(string path, FileMode mode)
    {
        FilePath = path;
        _file = PhoneDisk.WhenFree(() => new FileStream(path, mode, FileAccess.ReadWrite, FileShare.Read));
    }

    public static PhoneJournal Create(string folder, PhoneJob job)
    {
        Directory.CreateDirectory(folder);
        var journal = new PhoneJournal(System.IO.Path.Combine(folder, job.Id + ".jsonl"), FileMode.CreateNew) { Job = job, _isLive = true };
        journal.Add(true, ("do", "job"), ("id", job.Id), ("serial", job.Serial), ("phone", job.PhoneName), ("volume", job.Volume), ("target", job.Target), ("folder", job.SourceFolder), ("route", job.Route.ToString()), ("layout", job.Layout.ToString()),
            ("photos", job.PhotosFolder), ("videos", job.VideosFolder), ("nodate", job.NoDateFolder), ("base", job.BaseFolder), ("duplicates", job.KeepsDuplicates), ("created", job.Created.Ticks));
        return journal;
    }

    /// <summary>Null when the first line, which describes the task, is not there.</summary>
    public static PhoneJournal? Load(string path)
    {
        var journal = new PhoneJournal(path, FileMode.Open);
        try
        {
            var bytes = new byte[journal._file.Length];
            for (int n, at = 0; (n = journal._file.Read(bytes, at, bytes.Length - at)) > 0;) at += n;
            int whole = 0;
            for (int from = 0; from < bytes.Length;)
            {
                int end = Array.IndexOf(bytes, (byte)'\n', from);
                if (end < 0) break;
                if (JsonLine.Read(Encoding.UTF8.GetString(bytes, from, end - from)) is { } line) journal.Take(line);
                from = whole = end + 1;
            }
            // The rest of a cut line would spoil the next one
            journal._file.SetLength(whole);
            journal._file.Position = whole;
            journal._isLive = true;
            if (journal.Job.Id.Length > 0) return journal;
        }
        catch { journal.Dispose(); throw; }
        journal.Dispose();
        return null;
    }

    private static string Text(Dictionary<string, object> line, string key) => line.TryGetValue(key, out var v) && v is string s ? s : "";
    private static long Number(Dictionary<string, object> line, string key) => line.TryGetValue(key, out var v) && v is long n ? n : 0;

    private void Take(Dictionary<string, object> line)
    {
        string what = Text(line, "do");
        if (what == "job")
        {
            Job = new PhoneJob
            {
                Id = Text(line, "id"), Serial = Text(line, "serial"), PhoneName = Text(line, "phone"), Volume = Text(line, "volume"), Target = Text(line, "target"), SourceFolder = Text(line, "folder"), Route = Enum.TryParse(Text(line, "route"), out PhoneRoute route) ? route : PhoneRoute.Folder,
                Layout = Enum.TryParse(Text(line, "layout"), out PhoneLayout layout) ? layout : PhoneLayout.YearAndMonth, PhotosFolder = Text(line, "photos"), VideosFolder = Text(line, "videos"),
                NoDateFolder = Text(line, "nodate"), BaseFolder = line.TryGetValue("base", out var b) ? b as string : null, KeepsDuplicates = line.TryGetValue("duplicates", out var d) && d is true, Created = new DateTime(Number(line, "created"))
            };
            return;
        }
        if (what is "stop" or "finish" or "go") { (IsStopped, IsFinished) = (what == "stop", what == "finish"); return; }
        string path = Text(line, "path");
        if (path.Length == 0) return;
        if (!_entries.TryGetValue(path, out var e))
        {
            if (what is not ("want" or "begin")) return;
            _entries[path] = e = new PhoneEntry { Path = path };
            _order.Add(e);
        }
        switch (what)
        {
            case "want" or "begin":
                (e.Size, e.Modified, e.State) = (Number(line, "size"), new DateTime(Number(line, "time")), what == "want" ? PhoneCopyState.None : PhoneCopyState.Begun);
                (e.Copy, e.Hash, e.SameAs, e.Reason, e.IsChecked, e.IsConverted, e.IsDeleting) = ("", "", "", "", false, false, false);
                e.Pieces.Clear();
                e.IsCheckedNow = e.IsCopiedNow = e.IsDeleted = false;
                break;
            case "naming": e.Copy = Text(line, "copy"); break;
            case "piece":
                int at = (int)Number(line, "n");
                if (at > e.Pieces.Count) break; // a line before it is missing
                e.Pieces.RemoveRange(at, e.Pieces.Count - at);
                e.Pieces.Add(Text(line, "sha"));
                break;
            case "copied":
                (e.State, e.Copy, e.Hash, e.SameAs, e.IsChecked, e.Reason) = (PhoneCopyState.Copied, Text(line, "copy"), Text(line, "sha"), Text(line, "same"), false, "");
                e.IsCheckedNow = false;
                e.Order = ++_copies;
                e.IsCopiedNow = _isLive && !line.ContainsKey("known");
                (e.Taken, e.IsConverted) = (new DateTime(Number(line, "taken")), line.TryGetValue("converted", out var c) && c is true);
                break;
            case "present": (e.State, e.Copy) = (PhoneCopyState.Present, Text(line, "copy")); break;
            case "missed": (e.State, e.Reason) = (PhoneCopyState.Missed, Text(line, "why")); break;
            case "checked":
                (e.IsChecked, e.CheckedSize, e.CheckedTime) = (true, Number(line, "size"), new DateTime(Number(line, "time")));
                e.IsCheckedNow = _isLive;
                e.WasReadFromDisk = line.TryGetValue("direct", out var direct) && direct is true;
                break;
            case "different": e.IsChecked = e.IsCheckedNow = false; break;
            case "deleting": e.IsDeleting = true; break;
            case "deleted": (e.IsDeleting, e.IsDeleted) = (false, true); break;
            case "kept": (e.IsDeleting, e.Reason) = (false, Text(line, "why")); break;
        }
    }

    private void Add(bool toDisk, params (string, object?)[] fields)
    {
        string text = JsonLine.Write(fields);
        var bytes = Encoding.UTF8.GetBytes(text + "\n");
        lock (_writing)
        {
            _file.Write(bytes, 0, bytes.Length);
            Flush(toDisk);
        }
        // Read back the way a restart would, so both can never differ
        if (JsonLine.Read(text) is { } line && Text(line, "do") != "job") lock (_entries) Take(line);
    }

    /// <summary>
    /// Every line is given to Windows at once, so it survives the end of the program. The disk itself is asked less often,
    /// because that takes long: after a power cut the last lines may be missing, and then a little is copied again.
    /// </summary>
    private void Flush(bool toDisk)
    {
        toDisk |= _sinceFlush.ElapsedMilliseconds > 3000;
        _file.Flush(toDisk);
        if (toDisk) _sinceFlush.Restart();
    }

    /// <summary>The files that the user has chosen.</summary>
    public void Want(IEnumerable<PhoneFile> files)
    {
        var text = new StringBuilder();
        foreach (var f in files) text.Append(JsonLine.Write(("do", "want"), ("path", f.Path), ("size", f.Size), ("time", f.Modified.Ticks))).Append('\n');
        var bytes = Encoding.UTF8.GetBytes(text.ToString());
        lock (_writing)
        {
            _file.Write(bytes, 0, bytes.Length);
            Flush(true);
        }
        lock (_entries) foreach (string line in text.ToString().Split('\n')) if (JsonLine.Read(line) is { } fields) Take(fields);
    }

    public PhoneEntry? Find(string path) { lock (_entries) return _entries.TryGetValue(path, out var e) ? e : null; }

    public void Begin(PhoneFile file) => Add(false, ("do", "begin"), ("path", file.Path), ("size", file.Size), ("time", file.Modified.Ticks));

    /// <summary>Only after the bytes themselves are on the disk.</summary>
    public void AddPieces(string path, int first, IEnumerable<string> sums)
    {
        foreach (string sum in sums) Add(false, ("do", "piece"), ("path", path), ("n", first++), ("sha", sum));
    }

    /// <summary>Written before the file gets its name, so that a file that has it is found after a sudden end.</summary>
    public void Naming(PhoneFile file, string copy) => Add(false, ("do", "naming"), ("path", file.Path), ("copy", copy));

    public void Copied(PhoneFile file, string copy, string hash, DateTime taken, string sameAs = "", bool isConverted = false, bool isKnown = false) =>
        Add(false, ("do", "copied"), ("known", isKnown ? true : null), ("path", file.Path), ("copy", copy), ("sha", hash), ("taken", taken.Ticks), ("same", sameAs.Length > 0 ? sameAs : null), ("converted", isConverted ? true : null));

    /// <summary>The disk was away, so nobody knows what happened to the copies.</summary>
    public void ForgetChecks() { foreach (var e in Entries) e.IsCheckedNow = false; }

    /// <summary>What another task knows about the same file, with its sums.</summary>
    public void TakeOver(PhoneFile file, PhoneEntry known)
    {
        Begin(file);
        AddPieces(file.Path, 0, known.Pieces.ToList());
        Copied(file, known.Copy, known.Hash, known.Taken, isConverted: known.IsConverted, isKnown: true);
    }

    public void Present(PhoneFile file, string copy)
    {
        Begin(file);
        Add(false, ("do", "present"), ("path", file.Path), ("copy", copy));
    }

    public void Missed(PhoneFile file, string why)
    {
        if (Find(file.Path) == null) Begin(file);
        Add(true, ("do", "missed"), ("path", file.Path), ("why", why));
    }

    public void Checked(PhoneEntry entry, long size, DateTime time, bool isDirect) => Add(false, ("do", "checked"), ("path", entry.Path), ("size", size), ("time", time.Ticks), ("direct", isDirect));
    public void Different(PhoneEntry entry) => Add(true, ("do", "different"), ("path", entry.Path));
    public void Deleting(PhoneEntry entry) => Add(true, ("do", "deleting"), ("path", entry.Path));
    public void Deleted(PhoneEntry entry) => Add(true, ("do", "deleted"), ("path", entry.Path));
    public void Kept(PhoneEntry entry, string why) => Add(true, ("do", "kept"), ("path", entry.Path), ("why", why));

    /// <summary>What Windows said when the disk failed; only for somebody who looks for the cause.</summary>
    public void Error(string text) => Add(true, ("do", "error"), ("why", text));
    public void Stop() => Add(true, ("do", "stop"));
    public void Finish() => Add(true, ("do", "finish"));
    public void GoOn() => Add(true, ("do", "go"));

    /// <summary>One sum for a file: of the sums of its pieces and its size.</summary>
    public static string HashOf(IEnumerable<string> pieces, long size)
    {
        return SumOf(string.Concat(pieces) + ":" + size);
    }

    public static string SumOf(string text)
    {
        using var sha = SHA256.Create();
        return Hex(sha.ComputeHash(Encoding.UTF8.GetBytes(text)));
    }

    public static string Hex(byte[] bytes) => string.Concat(bytes.Select(b => b.ToString("x2")));

    public void Dispose() => _file.Dispose();
}
