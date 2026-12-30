using System.Globalization;
using System.IO;
using System.Text;

namespace MarGibFiles.Websites;

/// <summary>What is known about a file on the server.</summary>
public readonly struct There
{
    public There(long size, DateTime time, DateTime listed, int rights) => (Size, Time, Listed, Rights) = (size, time, listed, rights);

    public static There Of(Servers.ServerEntry e) => new(e.Size, e.Exact, e.Exact == DateTime.MinValue ? e.Modified : e.Listed, e.Rights);

    public readonly long Size;

    /// <summary>In UTC and to the second.</summary>
    public readonly DateTime Time;

    /// <summary>As a list showed it, by the clock of the server.</summary>
    public readonly DateTime Listed;
    public readonly int Rights;

    /// <summary>For the user.</summary>
    public DateTime Shown => Time > DateTime.MinValue ? Time.ToLocalTime() : Listed;

    /// <summary>
    /// The file was not changed since then. Each server is compared only with itself, so its clock and its zone make no
    /// difference. A list gives a file only the day when it is older than half a year.
    /// </summary>
    public bool IsSame(There other)
    {
        if (Size != other.Size) return false;
        if (Time > DateTime.MinValue && other.Time > DateTime.MinValue) return Time == other.Time;
        if (Listed == DateTime.MinValue || other.Listed == DateTime.MinValue) return true; // nothing to compare but the size
        if (Listed == other.Listed) return true;
        bool isDay = Listed.TimeOfDay == TimeSpan.Zero || other.Listed.TimeOfDay == TimeSpan.Zero;
        return isDay && Listed.Date == other.Listed.Date;
    }
}

/// <summary>A file as it was on both sides when it was last sent or fetched.</summary>
public sealed class Sent
{
    /// <summary>The path inside of the website with the letters of each side.</summary>
    public string PathHere = "", PathThere = "";
    public long Size;

    /// <summary>Of the file here, in UTC.</summary>
    public DateTime Time;

    /// <summary>SHA-256 of the content.</summary>
    public string Sum = "";
    public There There;

    /// <summary>When, in UTC.</summary>
    public DateTime At;

    /// <summary>An earlier version was put back on the server, so the file here is not sent by itself until it is changed.</summary>
    public bool IsBack;
}

public enum SentHow { AtOnce, ByHand, Back, Deleted }

/// <summary>One file in the history of sending.</summary>
public sealed class SentEvent
{
    /// <summary>The same for all files that went together.</summary>
    public long Group;
    public DateTime At;
    public SentHow How;
    public string Path = "";

    /// <summary>The sums of the contents before and after; null when there was no file, or when it is not known.</summary>
    public string? Before, After;
}

/// <summary>
/// What the program remembers about a website: how each file was when it was last sent, what stood on the server at the last
/// look, and the versions that were replaced there. All of it stays on this computer.
/// </summary>
public sealed class WebBooks
{
    /// <summary>Texts up to this size are kept as they were sent, so that differences can be seen without the server.</summary>
    public const long Text = 2 << 20;
    private const long MostKept = 500L << 20;
    private static readonly TimeSpan Kept = TimeSpan.FromDays(30);

    private readonly string _folder;
    private readonly Dictionary<string, Sent> _sent = new(StringComparer.Ordinal);
    private int _lines;

    public WebBooks(string folder)
    {
        _folder = folder;
        Directory.CreateDirectory(Versions);
        foreach (string line in Lines("record.txt"))
        {
            _lines++;
            var f = line.Split('\t');
            if (f.Length == 2 && f[0] == "-") _sent.Remove(Plain(f[1]));
            else if (f.Length >= 11)
                try
                {
                    _sent[WebNames.KeyOf(Plain(f[0]))] = new Sent
                    {
                        PathHere = Plain(f[0]), PathThere = Plain(f[1]), Size = Number(f[2]), Time = Moment(f[3]), Sum = f[4],
                        There = new There(Number(f[5]), Moment(f[6]), new DateTime(Number(f[7])), (int)Number(f[8])), At = Moment(f[9]), IsBack = f[10] == "1"
                    };
                }
                catch (Exception ex) when (ex is FormatException or OverflowException or ArgumentException) { } // written only in part
        }
        if (_lines > 2 * _sent.Count + 500) Rewrite();
    }

    public static string FolderOf(string id) => System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "websites", id);

    private string Versions => Path.Combine(_folder, "versions");

    // ── Texts ──

    private static long Number(string text) => long.Parse(text, CultureInfo.InvariantCulture);
    private static DateTime Moment(string text) => new(Number(text), DateTimeKind.Utc);

    /// <summary>Names from a server can hold anything but a slash.</summary>
    private static string Safe(string text)
    {
        if (!text.Any(c => c < ' ' || c == '%' || char.IsSurrogate(c))) return text;
        return string.Concat(text.Select(c => c < ' ' || c == '%' || char.IsSurrogate(c) ? "%" + ((int)c).ToString("x4", CultureInfo.InvariantCulture) : c.ToString()));
    }

    private static string Plain(string text)
    {
        if (text.IndexOf('%') < 0) return text;
        var to = new StringBuilder();
        for (int i = 0; i < text.Length; i++)
            if (text[i] == '%' && i + 4 < text.Length && int.TryParse(text.Substring(i + 1, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out int code)) { to.Append((char)code); i += 4; }
            else to.Append(text[i]);
        return to.ToString();
    }

    private IEnumerable<string> Lines(string name)
    {
        string path = Path.Combine(_folder, name);
        return File.Exists(path) ? File.ReadAllLines(path) : Array.Empty<string>();
    }

    private void Append(string name, string line)
    {
        // The end of the line comes first: what was cut off by a power failure stays a line of its own
        using var to = new FileStream(Path.Combine(_folder, name), FileMode.Append, FileAccess.Write, FileShare.Read);
        var bytes = Encoding.UTF8.GetBytes("\n" + line);
        to.Write(bytes, 0, bytes.Length);
    }

    private void Write(string name, IEnumerable<string> lines)
    {
        string path = Path.Combine(_folder, name), part = path + ".new";
        File.WriteAllLines(part, lines, new UTF8Encoding(false));
        if (File.Exists(path)) File.Replace(part, path, null); else File.Move(part, path);
    }

    // ── The last time ──

    private static string LineOf(Sent s) => string.Join("\t", Safe(s.PathHere), Safe(s.PathThere), s.Size, s.Time.Ticks, s.Sum, s.There.Size, s.There.Time.Ticks, s.There.Listed.Ticks, s.There.Rights, s.At.Ticks, s.IsBack ? "1" : "0");

    private void Rewrite()
    {
        Write("record.txt", _sent.Values.Select(LineOf));
        _lines = _sent.Count;
    }

    public Sent? Find(string key) { lock (_sent) return _sent.TryGetValue(key, out var sent) ? sent : null; }
    public Dictionary<string, Sent> AllSent { get { lock (_sent) return new(_sent, StringComparer.Ordinal); } }
    public DateTime LastSent { get { lock (_sent) return _sent.Count == 0 ? DateTime.MinValue : _sent.Values.Max(s => s.At); } }

    public void Remember(Sent sent)
    {
        lock (_sent)
        {
            _sent[WebNames.KeyOf(sent.PathHere)] = sent;
            _lines++;
            Append("record.txt", LineOf(sent));
        }
    }

    public void Remember(IReadOnlyCollection<Sent> many)
    {
        if (many.Count == 0) return;
        lock (_sent)
        {
            foreach (var sent in many) _sent[WebNames.KeyOf(sent.PathHere)] = sent;
            Rewrite();
        }
    }

    public void Forget(string key)
    {
        lock (_sent)
        {
            if (!_sent.Remove(key)) return;
            _lines++;
            Append("record.txt", "-\t" + Safe(key));
        }
    }

    // ── What was begun ──

    private readonly object _begun = new();

    /// <summary>A file is on its way. The note stays until it is known what became of it, also when the program ends suddenly.</summary>
    public void Begin(string part) { lock (_begun) Append("begun.txt", Safe(part)); }

    public void End(string part) { lock (_begun) Append("begun.txt", "-" + Safe(part)); }

    /// <summary>Parts that a former run of the program may have left on the server.</summary>
    public List<string> TakeBegun()
    {
        lock (_begun)
        {
            var left = new List<string>();
            foreach (string line in Lines("begun.txt")) if (line.StartsWith("-", StringComparison.Ordinal)) left.Remove(Plain(line.Substring(1))); else if (line.Length > 0) left.Add(Plain(line));
            Write("begun.txt", left.Select(Safe));
            return left;
        }
    }

    // ── What stood on the server ──

    private WebListing? _theirs;

    /// <summary>Null before the first look in this run of the program.</summary>
    public WebListing? Theirs { get => Volatile.Read(ref _theirs); set => Volatile.Write(ref _theirs, value); }

    // ── Earlier versions ──

    private readonly object _history = new();
    private string PathOf(string sum) => Path.Combine(Versions, sum);

    public bool Has(string? sum) => !string.IsNullOrEmpty(sum) && File.Exists(PathOf(sum!));
    public FileStream Open(string sum) => new(PathOf(sum), FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);

    /// <summary>Null when the version was cleared.</summary>
    public byte[]? Read(string? sum)
    {
        try { return Has(sum) ? File.ReadAllBytes(PathOf(sum!)) : null; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
    }

    /// <summary>Where a version can grow before its sum is known.</summary>
    public string NewVersion() => Path.Combine(Versions, Guid.NewGuid().ToString("N") + ".new");

    /// <summary>Takes a finished file over.</summary>
    public void Keep(string file, string sum)
    {
        lock (_history)
        {
            if (Has(sum)) File.Delete(file); else File.Move(file, PathOf(sum));
            File.SetLastWriteTimeUtc(PathOf(sum), DateTime.UtcNow); // the days are counted from now
        }
    }

    public void Note(SentEvent e)
    {
        lock (_history) Append("history.txt", string.Join("\t", e.Group, e.At.Ticks, (int)e.How, Safe(e.Path), e.Before ?? "", e.After ?? ""));
    }

    /// <summary>The newest first.</summary>
    public List<SentEvent> History()
    {
        var all = new List<SentEvent>();
        lock (_history)
            foreach (string line in Lines("history.txt"))
            {
                var f = line.Split('\t');
                if (f.Length < 6) continue;
                try { all.Add(new SentEvent { Group = Number(f[0]), At = Moment(f[1]), How = (SentHow)Number(f[2]), Path = Plain(f[3]), Before = f[4].Length > 0 ? f[4] : null, After = f[5].Length > 0 ? f[5] : null }); }
                catch (Exception ex) when (ex is FormatException or OverflowException or ArgumentException) { }
            }
        all.Reverse();
        return all;
    }

    /// <summary>What is older than a month goes, and the oldest of the rest when all of it takes too much. What was sent last stays.</summary>
    public void Tidy(bool everything = false)
    {
        HashSet<string> last;
        lock (_sent) last = new HashSet<string>(everything ? Enumerable.Empty<string>() : _sent.Values.Select(s => s.Sum));
        lock (_history)
        {
            var events = History();
            var oldest = DateTime.UtcNow - Kept;
            if (everything) Write("history.txt", Array.Empty<string>());
            else if (events.Exists(e => e.At < oldest))
            {
                Write("history.txt", Array.Empty<string>());
                foreach (var e in Enumerable.Reverse(events).Where(e => e.At >= oldest)) Note(e);
            }
            var files = new DirectoryInfo(Versions).GetFiles().Where(f => !last.Contains(f.Name)).OrderByDescending(f => f.LastWriteTimeUtc).ToList();
            long all = 0;
            foreach (var file in files)
                if (everything || file.LastWriteTimeUtc < oldest || (all += file.Length) > MostKept)
                    try { if (file.Extension != ".new" || file.LastWriteTimeUtc < DateTime.UtcNow.AddDays(-1)) file.Delete(); }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } // being read; the next time
        }
    }

    /// <summary>All that is known about a website, when the user has removed it from the list.</summary>
    public static void Erase(string id)
    {
        try { if (Directory.Exists(FolderOf(id))) Directory.Delete(FolderOf(id), true); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }
}

/// <summary>What stood in the folder on the server.</summary>
public sealed class WebListing
{
    /// <summary>By the key of the name: the path as the server writes it, and the file.</summary>
    public readonly Dictionary<string, (string Path, There There)> Files = new(StringComparer.Ordinal);

    /// <summary>Folders of the server as it writes them, by key.</summary>
    public readonly Dictionary<string, string> Folders = new(StringComparer.Ordinal);

    /// <summary>Where a new file belongs: into a folder that is there already, also when its letters are written in another way.</summary>
    public string PlaceFor(string path)
    {
        for (string at = WebNames.FolderOf(path); at.Length > 0; at = WebNames.FolderOf(at))
            lock (Files) if (Folders.TryGetValue(WebNames.KeyOf(at), out string there)) return there + path.Substring(at.Length);
        return path;
    }

    /// <summary>Links, and folders that could not be read.</summary>
    public readonly List<string> Closed = new();
    public readonly List<string> Skipped = new();

    /// <summary>When it was read, in UTC; <see cref="DateTime.MinValue"/> when it is only what was sent.</summary>
    public DateTime At;

    public static WebListing AsSent(WebBooks books)
    {
        var all = new WebListing();
        foreach (var s in books.AllSent) all.Files[s.Key] = (s.Value.PathThere, s.Value.There);
        return all;
    }

    /// <summary>With one file changed, without a new look.</summary>
    public void Set(string key, string path, There? there)
    {
        lock (Files) if (there is { } now) Files[key] = (path, now); else Files.Remove(key);
    }
}
