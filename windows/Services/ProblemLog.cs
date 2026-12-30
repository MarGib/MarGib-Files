using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Diagnostics.Eventing.Reader;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using MarGibFiles.Comfort;

namespace MarGibFiles.Services;

/// <summary>
/// Remembers what went wrong, on this computer only. One thread behind everything writes; it sleeps when nothing happens. The
/// log repairs nothing and stops nothing: when it cannot be written, it is silent until the next start.
/// </summary>
public static class ProblemLog
{
    private const int InFull = 20, MostWaiting = 1000, MostLines = 60;
    private const long Largest = 512 << 10;
    private const string Marked = "MarGibFiles.Logged";
    private static readonly TimeSpan Together = TimeSpan.FromMinutes(10), Kept = TimeSpan.FromDays(30), UntilLook = TimeSpan.FromSeconds(3);

    public static string Folder { get; set; } = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "Log");
    public static bool IsOn => _run != null;

    /// <summary>The program was closed by an error the last time, and there is something to show. Called on a thread of the log.</summary>
    public static event Action? CrashFound;

    private static readonly object Gate = new(), Files = new();
    private static Run? _run;
    private static string Now => Path.Combine(Folder, "log.txt");
    private static string Old => Path.Combine(Folder, "log-old.txt");

    private sealed class Entry
    {
        public DateTime Time = DateTime.Now;
        public string Kind = "error", Area = "", Code = "", Path = "", To = "", Server = "", Text = "";
        public (string, string)[] More = Array.Empty<(string, string)>();
    }

    // ── From everywhere ──

    /// <summary>Has to be called where the error is caught, before it becomes a text. The same error is written once, wherever it passes.</summary>
    /// <param name="area">copy, move, delete, sync, undo, archive, media, preview, server, cloud, phone, git, update or other</param>
    public static void Error(string area, Exception problem, string path = "", string to = "", string server = "")
    {
        if (_run is not { } run || IsNoProblem(problem)) return;
        for (var ex = problem; ex != null; ex = ex.InnerException) if (ex.Data.Contains(Marked)) return;
        problem.Data[Marked] = true;
        run.Take(new Entry { Area = area, Code = ProblemLine.CodeOf(problem), Path = path, To = to, Server = server, Text = problem.Message });
    }

    public static void Error(string area, string code, string text = "", string path = "", string to = "", params (string, string)[] more) =>
        _run?.Take(new Entry { Area = area, Code = code, Path = path, To = to, Text = text, More = more });

    /// <summary>What the user has wanted, or is asked about anyway.</summary>
    private static bool IsNoProblem(Exception problem)
    {
        for (var ex = problem; ex != null; ex = ex.InnerException)
            if (ex is OperationCanceledException or NameTakenException or Archives.ArchiveException { IsAboutPassword: true } or Servers.ServerException { Trouble: Servers.ServerTrouble.WrongLogin or Servers.ServerTrouble.NeedsLogin or Servers.ServerTrouble.Taken }) return true;
        return false;
    }

    /// <summary>Work with files begins, and it ends when the result is disposed. After a crash the log tells in the middle of what it was.</summary>
    public static IDisposable? Doing(string area)
    {
        if (_run is not { } run) return null;
        run.Take(new Entry { Kind = "+", Area = area });
        return new Work(() => run.Take(new Entry { Kind = "-", Area = area }));
    }

    private sealed class Work : IDisposable
    {
        private Action? _ends;
        public Work(Action ends) => _ends = ends;
        public void Dispose() => Interlocked.Exchange(ref _ends, null)?.Invoke();
    }

    public static void Start(string version)
    {
        lock (Gate)
        {
            if (_run != null) return;
            _run = new Run(version);
        }
        AppDomain.CurrentDomain.UnhandledException -= OnCrash;
        AppDomain.CurrentDomain.UnhandledException += OnCrash;
    }

    /// <summary>The program ends, or the user wants no log. It waits only for a moment.</summary>
    public static void End()
    {
        Run? run;
        lock (Gate) (run, _run) = (_run, null);
        run?.End();
    }

    // ── A crash ──

    private static string CrashFile(string process) => Path.Combine(Folder, $"crash-{process}.txt");

    private static void OnCrash(object sender, UnhandledExceptionEventArgs e)
    {
        if (_run == null || e.ExceptionObject is not Exception problem) return;
        try
        {
            var lines = new List<string>();
            for (var ex = problem; ex != null; ex = ex.InnerException)
            {
                lines.Add($"{ex.GetType().FullName}:0x{ex.HResult:X8}");
                lines.AddRange((ex.StackTrace ?? "").Split('\n').Select(l => l.Trim()).Where(l => l.Length > 0));
            }
            string text = ProblemLine.Of(DateTime.Now, "crash", "app", new[] { ("code", ProblemLine.CodeOf(problem)), ("msg", problem.Message) });
            File.WriteAllText(CrashFile(Process.GetCurrentProcess().Id.ToString()), text + "\n" + string.Concat(lines.Take(MostLines).Select(l => "    " + l + "\n")));
        }
        catch (Exception) { } // the program is ending for another reason
    }

    // ── The window ──

    /// <summary>All that is known, the oldest first.</summary>
    public static string Read()
    {
        string waiting = _run?.Settle() ?? "";
        lock (Files) return TextOf(Old) + TextOf(Now) + waiting;
    }

    private static string TextOf(string file)
    {
        try
        {
            using var from = new StreamReader(new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete), Encoding.UTF8);
            return from.ReadToEnd();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return ""; }
    }

    public static void Clear()
    {
        _run?.Settle(forgets: true);
        lock (Files)
        {
            TryDelete(Old);
            TryDelete(Now);
            foreach (string file in In("crash-*.txt").Concat(In("running-*"))) TryDelete(file); // that of a running program is held
        }
    }

    private static string[] In(string pattern)
    {
        try { return Directory.GetFiles(Folder, pattern); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return Array.Empty<string>(); }
    }

    private static void TryDelete(string file)
    {
        try { File.Delete(file); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    // ── The thread ──

    private sealed class Run
    {
        private readonly object _gate = new();
        private readonly Queue<Entry> _waiting = new();
        private readonly Dictionary<(string Area, string Code), (DateTime Since, int Count)> _counts = new();
        private readonly Dictionary<(string Area, string Code), int> _over = new();
        private readonly Dictionary<string, string> _disks = new(StringComparer.OrdinalIgnoreCase);
        private readonly List<(string File, DateTime Since, string Process, string Doing)> _unknown = new();
        private readonly string _version;
        private readonly Thread _thread;
        private FileStream? _running;
        private DateTime _look = DateTime.MaxValue;
        private bool _ends, _isBusy = true, _isBroken;

        public Run(string version)
        {
            _version = version;
            _thread = new Thread(Go) { IsBackground = true, Name = "Problem log", Priority = ThreadPriority.BelowNormal };
            _thread.Start();
        }

        public void Take(Entry entry)
        {
            lock (_gate)
            {
                if (_isBroken || _ends) return;
                if (_waiting.Count >= MostWaiting && entry.Kind == "error") { _over.TryGetValue((entry.Area, entry.Code), out int n); _over[(entry.Area, entry.Code)] = n + 1; return; }
                _waiting.Enqueue(entry);
                Monitor.PulseAll(_gate);
            }
        }

        public void End()
        {
            lock (_gate) { _ends = true; Monitor.PulseAll(_gate); }
            _thread.Join(300);
        }

        /// <summary>Waits until everything so far is written, but not long.</summary>
        /// <returns>What was only counted until now.</returns>
        public string Settle(bool forgets = false)
        {
            lock (_gate)
            {
                var until = Stopwatch.StartNew();
                while ((_isBusy || _waiting.Count > 0) && !_isBroken && until.ElapsedMilliseconds < 1000) Monitor.Wait(_gate, 50);
                if (forgets) _counts.Clear();
                return string.Concat(_counts.Where(c => c.Value.Count > InFull).Select(c => MoreOf(c.Key, c.Value.Count)));
            }
        }

        private static string MoreOf((string Area, string Code) key, int count) => ProblemLine.Of(DateTime.Now, "more", key.Area, new[] { ("code", key.Code), ("count", (count - InFull).ToString()) }) + "\n";

        private void Go()
        {
            try
            {
                Begin();
                while (true)
                {
                    Entry[] all;
                    bool isLast; // asked once: what comes after it belongs to the next round
                    var text = new StringBuilder();
                    lock (_gate)
                    {
                        _isBusy = false;
                        Monitor.PulseAll(_gate);
                        while (_waiting.Count == 0 && !_ends && WaitTime() is var wait && wait != TimeSpan.Zero) Monitor.Wait(_gate, wait);
                        _isBusy = true;
                        isLast = _ends;
                        all = _waiting.ToArray();
                        _waiting.Clear();
                        foreach (var e in all) if (e.Kind == "error" && !Counts(e, text)) e.Kind = "";
                        foreach (var o in _over) _counts[o.Key] = _counts.TryGetValue(o.Key, out var c) ? (c.Since, c.Count + o.Value) : (DateTime.UtcNow, InFull + o.Value);
                        _over.Clear();
                        foreach (var c in _counts.Where(c => isLast || DateTime.UtcNow - c.Value.Since >= Together).ToList()) Tell(c.Key, text);
                    }
                    foreach (var e in all)
                        if (e.Kind == "error") text.Append(LineOf(e)).Append('\n');
                        else if (e.Kind.Length > 0) Note(e.Kind + e.Area);
                    if (DateTime.UtcNow >= _look) { _look = DateTime.MaxValue; LookInWindows(text); }
                    if (isLast) text.Append(ProblemLine.Of(DateTime.Now, "end", "app", Array.Empty<(string, string)>())).Append('\n');
                    Write(text.ToString());
                    if (!isLast) continue;
                    _running?.Dispose();
                    TryDelete(RunningFile);
                    return;
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException or System.Security.SecurityException)
            {
                // A full disk, or a folder that nobody may write to
                lock (_gate) { _isBroken = true; _waiting.Clear(); Monitor.PulseAll(_gate); }
                _running?.Dispose();
                TryDelete(RunningFile);
            }
        }

        private TimeSpan WaitTime()
        {
            var next = _counts.Count == 0 ? DateTime.MaxValue : _counts.Values.Min(c => c.Since) + Together;
            if (_look < next) next = _look;
            if (next == DateTime.MaxValue) return Timeout.InfiniteTimeSpan;
            var wait = next - DateTime.UtcNow;
            return wait > TimeSpan.Zero ? wait : TimeSpan.Zero;
        }

        /// <summary>The first ones of a kind are written, and the others only counted, so that a folder with 10 000 errors does not push out everything else.</summary>
        private bool Counts(Entry e, StringBuilder text)
        {
            var key = (e.Area, e.Code);
            if (_counts.TryGetValue(key, out var c) && DateTime.UtcNow - c.Since >= Together) { Tell(key, text); c = default; }
            if (c.Count == 0) c.Since = DateTime.UtcNow;
            _counts[key] = (c.Since, c.Count + 1);
            return c.Count < InFull;
        }

        private void Tell((string, string) key, StringBuilder text)
        {
            if (_counts[key].Count > InFull) text.Append(MoreOf(key, _counts[key].Count));
            _counts.Remove(key);
        }

        private string LineOf(Entry e)
        {
            var fields = new List<(string, string)> { ("code", e.Code) };
            if (e.Path.Length > 0) fields.Add(("path", ArchivePlace.Shown(e.Path)));
            if (e.To.Length > 0) fields.Add(("to", ArchivePlace.Shown(e.To)));
            if (e.Server.Length > 0) fields.Add(("server", e.Server));
            if (e.Text.Length > 0) fields.Add(("msg", e.Text));
            if (DiskOf(e.To.Length > 0 ? e.To : e.Path) is { Length: > 0 } disk) fields.Add(("disk", disk));
            fields.AddRange(e.More);
            return ProblemLine.Of(e.Time, e.Kind, e.Area, fields);
        }

        private string DiskOf(string path)
        {
            if (path.Length < 3 || path[1] != ':' || path[2] != '\\') return "";
            string root = path.Substring(0, 3);
            if (_disks.TryGetValue(root, out string known)) return known;
            try { known = new DriveInfo(root) is { IsReady: true } d ? d.DriveFormat : ""; }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { known = ""; }
            return _disks[root] = known;
        }

        private static void Write(string text)
        {
            if (text.Length == 0) return;
            var bytes = Encoding.UTF8.GetBytes(text);
            lock (Files)
            {
                Directory.CreateDirectory(Folder);
                if (new FileInfo(Now) is { Exists: true } now && now.Length + bytes.Length > Largest) { File.Delete(Old); File.Move(Now, Old); }
                using var to = new FileStream(Now, FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
                to.Write(bytes, 0, bytes.Length);
            }
        }

        // ── How it ended the last time ──

        private static string RunningFile => Path.Combine(Folder, "running-" + Process.GetCurrentProcess().Id);

        private void Note(string line)
        {
            var bytes = Encoding.UTF8.GetBytes(line + "\n");
            _running!.Write(bytes, 0, bytes.Length);
            _running.Flush();
        }

        private void Begin()
        {
            Directory.CreateDirectory(Folder);
            foreach (string file in new[] { Now, Old }) if (File.Exists(file) && DateTime.UtcNow - File.GetLastWriteTimeUtc(file) > Kept) TryDelete(file);
            string previous = "";
            var text = new StringBuilder();
            foreach (string file in In("running-*"))
            {
                string process = Path.GetFileName(file).Substring("running-".Length), all;
                // Held by a program that still works, as the old version is during an update
                try { using var from = new StreamReader(new FileStream(file, FileMode.Open, FileAccess.ReadWrite, FileShare.None)); all = from.ReadToEnd(); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { continue; }
                var lines = all.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries);
                var doing = new List<string>();
                foreach (string l in lines.Skip(1)) if (l[0] == '+') doing.Add(l.Substring(1)); else if (l[0] == '-') doing.Remove(l.Substring(1));
                string fields = doing.Count > 0 ? " doing=" + doing.Last() : "", crash = CrashFile(process);
                if (File.Exists(crash))
                {
                    previous = "crash";
                    var parts = TextOf(crash).Split(new[] { '\n' }, 2);
                    text.Append(parts[0]).Append(fields).Append('\n').Append(parts.Length > 1 ? parts[1] : "");
                    TryDelete(crash);
                }
                else
                {
                    if (previous.Length == 0) previous = "unknown";
                    var since = lines.Length > 0 && DateTime.TryParse(lines[0], CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out var t) ? t : File.GetCreationTimeUtc(file);
                    _unknown.Add((file, since, process, fields));
                }
                TryDelete(file);
            }
            foreach (string crash in In("crash-*.txt")) if (DateTime.UtcNow - File.GetLastWriteTimeUtc(crash) > Kept) TryDelete(crash);
            _running = new FileStream(RunningFile, FileMode.Create, FileAccess.Write, FileShare.Read);
            Note(DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture));
            var start = new List<(string, string)> { ("version", _version), ("system", WindowsVersion) };
            if (previous.Length > 0) start.Add(("previous", previous));
            Write(text + ProblemLine.Of(DateTime.Now, "start", "app", start) + "\n");
            if (_unknown.Count > 0) _look = DateTime.UtcNow + UntilLook;
            if (previous == "crash") CrashFound?.Invoke();
        }

        /// <summary>An error in a codec or a driver ends the program before it can write anything. Only Windows knows of it then.</summary>
        private void LookInWindows(StringBuilder text)
        {
            bool isFound = false;
            string program = Path.GetFileName(Process.GetCurrentProcess().MainModule.FileName);
            foreach (var (_, since, process, doing) in _unknown)
                try
                {
                    string query = $"*[System[Provider[@Name='Application Error' or @Name='Application Hang'] and (EventID=1000 or EventID=1002) and TimeCreated[@SystemTime>='{since:yyyy-MM-ddTHH:mm:ss.000Z}']]]";
                    using var reader = new EventLogReader(new EventLogQuery("Application", PathType.LogName, query));
                    for (var e = reader.ReadEvent(); e != null; e = reader.ReadEvent())
                        using (e)
                        {
                            var told = e.Properties.Select(p => p.Value?.ToString() ?? "").ToList();
                            bool isHang = e.Id == 1002;
                            if (told.Count < 9 && !isHang || told.Count < 3 || !told[0].Equals(program, StringComparison.OrdinalIgnoreCase) || !IsProcess(told[isHang ? 2 : 8], process)) continue;
                            var fields = isHang ? new[] { ("code", "hang") } : new[] { ("code", "0x" + told[6]), ("at", told[3] + "+0x" + told[7]) };
                            text.Append(ProblemLine.Of(e.TimeCreated ?? DateTime.Now, "crash", "app", fields)).Append(doing).Append('\n');
                            isFound = true;
                        }
                }
                catch (Exception ex) when (ex is EventLogException or UnauthorizedAccessException or InvalidOperationException) { } // nothing more is known
            _unknown.Clear();
            if (isFound) CrashFound?.Invoke();
        }

        /// <summary>Some versions of Windows write the number of a process as others do, and some in sixteens.</summary>
        private static bool IsProcess(string told, string process) => told == process || int.TryParse(told.StartsWith("0x", StringComparison.OrdinalIgnoreCase) ? told.Substring(2) : told, NumberStyles.HexNumber, null, out int number) && number.ToString() == process;
    }

    // ── What the program runs on ──

    private static object? InRegistry(string name) => Microsoft.Win32.Registry.GetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion", name, null);
    private static string WindowsVersion => $"10.0.{InRegistry("CurrentBuild")}.{InRegistry("UBR")}";

    /// <summary>The first lines of what is shown and saved. Neither the computer nor the user is named.</summary>
    /// <param name="looks">Language, theme and screens, from the windows.</param>
    public static string Header(string version, string looks)
    {
        string windows = int.TryParse(InRegistry("CurrentBuild") as string, out int build) && build >= 22000 ? "11" : "10";
        string net = Microsoft.Win32.Registry.GetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full", "Release", null)?.ToString() ?? "?";
        return $"MarGib Files {version}, problem log saved {DateTime.Now.ToString("yyyy-MM-dd HH:mm zzz", CultureInfo.InvariantCulture)}\nSystem: Windows {windows} {InRegistry("DisplayVersion")}, {WindowsVersion}, {Environment.GetEnvironmentVariable("PROCESSOR_ARCHITECTURE")}, .NET Framework 4.8 ({net})\n{looks}\n\n";
    }
}
