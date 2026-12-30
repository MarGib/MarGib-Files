using System.IO;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO.Pipes;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using MarGibFiles.Servers;
using static MarGibFiles.Services.DialogsService;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>
/// Copies and moves between a disk and a server, between two servers, and inside one. A file arrives under another name and
/// gets the right one when it is whole. A file that fails does not stop the others. A lost connection comes back by itself,
/// and large files go on from where they stopped.
/// </summary>
public sealed class ServerCopy
{
    /// <summary>Seconds before each new try to connect. After the last one the job waits for the user.</summary>
    public static int[] Waits = { 2, 5, 15, 30 };
    private const long Large = 5L << 20;
    private const int TriesOfAFile = 4;
    public const int NewFile = 420; // rw-r--r--

    private readonly TransferJob _job;
    private readonly Line? _from, _to;
    private readonly bool _isMove;
    private readonly Func<List<Conflict>, bool, ConflictResolution> _ask;
    private readonly Func<string, bool> _mayWriteStraight;
    private readonly UndoAction _undo;
    private CopyWish? _wish;
    private readonly CancellationTokenSource _stop;
    private readonly Stopwatch _clock = Stopwatch.StartNew();
    private readonly Pace _pace = new(() => TransferService.SpeedLimitMbps);
    private readonly object _count = new();
    private readonly HashSet<string> _failed = new();
    private readonly Dictionary<string, Dictionary<string, ServerEntry>?> _there = new();
    private readonly HashSet<string> _made;
    private long _total, _done, _lastReport = -1000;
    private int _files, _finished;
    private bool? _isStraight;

    private sealed class Step
    {
        public string From = "", To = "", Item = "";
        public ServerEntry Source = new();
        public ServerEntry? Old;
        public bool IsFolder, Replaces, IsDone;

        /// <summary>A folder that only gets another path.</summary>
        public bool IsWhole;
    }

    /// <param name="from">Null for a disk, and the same with <paramref name="to"/>.</param>
    /// <param name="ask">Gets all files that are already there, once, and whether their dates are too rough to compare.</param>
    /// <param name="mayWriteStraight">Asked once, with the folder where the old versions will lie, when a server cannot put a new file safely in place of the old one.</param>
    private ServerCopy(TransferJob job, Server? from, Server? to, bool isMove, Func<List<Conflict>, bool, ConflictResolution> ask, Func<string, bool> mayWriteStraight)
    {
        (_job, _isMove, _ask, _mayWriteStraight) = (job, isMove, ask, mayWriteStraight);
        _stop = CancellationTokenSource.CreateLinkedTokenSource(job.Cts.Token, from?.Closing ?? default, to?.Closing ?? default);
        if (from != null) _from = new Line(this, from);
        if (to != null) _to = from == to ? _from : new Line(this, to);
        _made = new HashSet<string>(to == null ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal);
        _undo = new UndoAction { Title = job.Title };
    }

    private readonly ConcurrentDictionary<(string From, string To), Lazy<bool>> _ways = new();

    private bool IsInside => _from == _to;
    private CancellationToken Cancel => _stop.Token;

    /// <param name="items">With paths of the disk, or with paths on the server that begin with a slash.</param>
    public static Task RunAsync(TransferJob job, Server? from, Server? to, IReadOnlyList<FileEntryItem> items, string target, bool isMove, Func<List<Conflict>, bool, ConflictResolution> ask, Func<string, bool> mayWriteStraight, CopyWish? wish = null) => Task.Factory.StartNew(() =>
    {
        using var awake = TransferService.StayAwake();
        using var doing = ProblemLog.Doing(isMove ? "move" : "copy");
        var copy = new ServerCopy(job, from, to, isMove, ask, mayWriteStraight) { _wish = wish };
        try
        {
            void Waits() => job.DetailText = T("Waiting for the server…");
            using var first = from?.WaitForCopy(Waits, copy.Cancel);
            using var second = to != null && to != from ? to.WaitForCopy(Waits, copy.Cancel) : null;
            copy.Run(items, target);
        }
        catch (OperationCanceledException)
        {
            job.DetailText = T("Cancelled");
            job.IsFailed = true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            ProblemLog.Error(isMove ? "move" : "copy", ex, items[0].FullPath, target, (from ?? to)!.Address);
            string text = (from ?? to)!.Say(ex);
            job.Errors.Add(text);
            job.DetailText = text.Replace('\n', ' ');
            job.IsFailed = true;
        }
        finally
        {
            copy._from?.Dispose();
            copy._to?.Dispose();
            if (copy._undo.Steps.Count > 0) HistoryService.Record(copy._undo);
        }
    }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);

    // ── A connection that comes back ──

    private sealed class Line : IDisposable
    {
        private readonly ServerCopy _copy;
        private readonly object _gate = new();
        private IServerFiles? _files;
        public readonly Server Server;

        public Line(ServerCopy copy, Server server) => (_copy, Server) = (copy, server);

        public IServerFiles Files
        {
            get
            {
                lock (_gate)
                {
                    _copy.Cancel.ThrowIfCancellationRequested();
                    return _files ??= Server.ForCopying(_copy.Cancel);
                }
            }
        }

        /// <param name="again">What to do after the connection was lost, when it is something else than at first.</param>
        public T Do<T>(Func<IServerFiles, T> work, Func<IServerFiles, T>? again = null)
        {
            for (int attempt = 1; ; attempt++)
            {
                var files = Files;
                try { return attempt == 1 ? work(files) : (again ?? work)(files); }
                catch (ServerException ex) when (attempt < TriesOfAFile && ex.Trouble is ServerTrouble.Lost or ServerTrouble.NoAnswer) { Renew(files, ex); }
            }
        }

        public void Do(Action<IServerFiles> work, Action<IServerFiles>? again = null) => Do(f => { work(f); return true; }, again == null ? null : f => { again(f); return true; });

        /// <summary>Many files go at once, and the first of them that notices the loss connects for all.</summary>
        public void Renew(IServerFiles lost, Exception why)
        {
            lock (_gate)
            {
                _copy.Cancel.ThrowIfCancellationRequested();
                if (_files != lost) return;
                Server.Release(lost);
                _files = null;
                for (int i = 0; ; i++)
                {
                    string text = Server.Say(why).Split('\n')[0];
                    if (i == Waits.Length)
                    {
                        i = 0;
                        _copy._job.LastProblem = Server.Say(why);
                        _copy._job.IsPaused = true;
                        _copy._job.DetailText = text;
                        _copy._job.PauseEvent.Wait(_copy.Cancel);
                    }
                    else
                    {
                        _copy._job.DetailText = text + " " + T("Connecting again…");
                        if (_copy.Cancel.WaitHandle.WaitOne(Waits[i] * 1000)) _copy.Cancel.ThrowIfCancellationRequested();
                    }
                    try { _files = Server.ForCopying(_copy.Cancel); return; }
                    catch (ServerException ex) when (ex.Trouble is ServerTrouble.Lost or ServerTrouble.NoAnswer) { why = ex; }
                }
            }
        }

        public void Dispose() { if (_files != null) Server.Release(_files); _files = null; }
    }

    // ── What there is ──

    private static List<ServerEntry> OnDisk(string folder) => DirectoryReader.Read(folder).ConvertAll(e => new ServerEntry { Name = e.Name, IsFolder = e.IsDirectory, IsLink = e.IsLink && e.IsDirectory, Size = e.Size, Modified = e.Modified });

    private static string Join(Line? side, string folder, string name) => side == null ? Path.Combine(folder, name) : folder.TrimEnd('/') + "/" + name;
    private static string FolderOf(Line? side, string path) => side == null ? Path.GetDirectoryName(path)! : path.LastIndexOf('/') is > 0 and var at ? path.Substring(0, at) : "/";
    private static string NameOf(string path) => path.Substring(path.LastIndexOfAny(new[] { '/', '\\' }) + 1);

    /// <summary>What stands in a folder of the target, and null when there is no such folder yet.</summary>
    private Dictionary<string, ServerEntry>? There(string folder)
    {
        if (_there.TryGetValue(folder, out var known)) return known;
        List<ServerEntry>? found = null;
        if (_to == null) { if (Directory.Exists(SafeCopy.Long(folder))) found = OnDisk(folder); }
        else
            try { found = _to.Do(f => f.List(folder, Cancel)); }
            catch (ServerException ex) when (!ex.EndsAll) { }
        if (found == null) return _there[folder] = null;
        var names = new Dictionary<string, ServerEntry>(_made.Comparer);
        foreach (var e in found) names[e.Name] = e;
        return _there[folder] = names;
    }

    private ServerEntry? OldAt(string path) => There(FolderOf(_to, path)) is { } names && names.TryGetValue(NameOf(path), out var old) ? old : null;

    /// <summary>"page.html" becomes "page (1).html", or the next number that is free.</summary>
    private string Free(string path)
    {
        string folder = FolderOf(_to, path), name = NameOf(path);
        int dot = name.LastIndexOf('.');
        string stem = dot > 0 ? name.Substring(0, dot) : name, end = dot > 0 ? name.Substring(dot) : "";
        for (int n = 1; ; n++)
            if (Join(_to, folder, $"{stem} ({n}){end}") is var free && !_made.Contains(free) && OldAt(free) == null) return free;
    }

    // ── The plan ──

    private void Run(IReadOnlyList<FileEntryItem> items, string target)
    {
        _job.DetailText = T("Connecting…");
        List<Step> steps = new(), missing = new();
        string existing = target;
        if (There(target) == null)
        {
            if (_wish == null) throw new IOException(T("The folder is no longer there: {0}", target));
            for (; There(existing) == null && NameOf(existing).Length > 0 && FolderOf(_to, existing) is { } above; existing = above) missing.Insert(0, new Step { From = existing, To = existing, IsFolder = true });
        }
        int number = 0;
        foreach (var item in items.Where(i => !i.IsParentEntry)) Plan(item, target, _wish?.Names?[number++], steps);
        if (_wish?.Only != null) LeaveEmptyFolders(steps);
        if (steps.Count > 0) steps.InsertRange(0, missing);
        steps = Settle(steps);
        _files = steps.Count(s => !s.IsFolder);
        _total = Math.Max(1, steps.Sum(s => s.Source.Size));
        CheckSpace(existing);

        // Folders first, each level at once
        foreach (var level in steps.Where(s => s.IsFolder).GroupBy(s => s.To.Count(c => c is '/' or '\\')).OrderBy(g => g.Key)) Each(new[] { new ConcurrentQueue<Step>(level) }, MakeFolder);
        // Large files one after another, and beside them many small ones, for which a server with a slow answer has time
        var files = steps.Where(s => !s.IsFolder).ToLookup(s => s.Source.Size > Large);
        Each(new[] { new ConcurrentQueue<Step>(files[true]), new ConcurrentQueue<Step>(files[false]) }, Transfer);
        if (_isMove) RemoveSources(items, steps);

        _job.Percent = 100;
        _job.SpeedText = "";
        string count = $"{_finished}/{_files} • {FileEntryItem.FormatBytes(_done)}";
        _job.DetailText = _job.Errors.Count == 0 ? $"{T("Done")} • {count}" : T("Errors: {0}. {1}", _job.Errors.Count, count);
        _job.IsDone = true;
    }

    private void Plan(FileEntryItem item, string target, string? newName, List<Step> steps)
    {
        string source = item.FullPath.TrimEnd('\\'), name = newName ?? NameOf(source), to = Join(_to, target, _to == null ? PhonePlace.SafeName(name) : name);
        bool isSame = IsInside && source == to;
        if (isSame && _isMove) return;
        if (item.IsDirectory && IsInside && !isSame && (to + "/").StartsWith(source + "/", StringComparison.Ordinal)) throw new IOException(T("A folder cannot be put inside itself."));
        var about = item.Handle as ServerEntry ?? new ServerEntry { Name = name, IsFolder = item.IsDirectory, Size = item.IsDirectory ? 0 : _from == null ? new FileInfo(SafeCopy.Long(source)).Length : item.SizeBytes, Modified = item.Modified };
        if (_from == null && !item.IsDirectory) about.Modified = File.GetLastWriteTime(SafeCopy.Long(source));
        if (_from == null && item.IsDirectory && (new DirectoryInfo(SafeCopy.Long(source)).Attributes & FileAttributes.ReparsePoint) != 0) about.IsLink = true;
        // Files and folders with one name from different places stay apart. A folder never takes the place of a file
        if (isSame || _made.Contains(to) || OldAt(to) is { } old && old.IsFolder != about.IsFolder) to = Free(to);
        if (IsInside && _isMove && _wish?.Only == null && about.IsFolder && OldAt(to) == null && _made.Add(to)) { steps.Add(new Step { From = source, To = to, Item = item.FullPath, Source = about, IsFolder = true, IsWhole = true }); return; }

        var stack = new Stack<(string From, string To, ServerEntry About)>();
        stack.Push((source, to, about));
        while (stack.Count > 0)
        {
            Cancel.ThrowIfCancellationRequested();
            var (from, there, e) = stack.Pop();
            if (e.IsFolder && !e.IsLink && _from != null && (_isMove || !_from.Server.IsSftp))
                try { e.IsLink = !_from.Do(f => f.IsItself(from, Cancel)); }
                catch (ServerException ex) when (!ex.EndsAll)
                {
                    // Without the answer a move could empty another folder. A copy changes nothing there
                    if (_isMove) { Log(ex, from); Fail(item.FullPath, $"{from}\n{Say(ex)}"); continue; }
                }
            if (e.IsFolder && e.IsLink)
            {
                // What a link points to stays where it is; following it could copy the same files without end
                Fail(item.FullPath, $"{from}\n{T("Link to a folder, skipped.")}");
                continue;
            }
            if (_made.Contains(there) || OldAt(there) is { } other && other.IsFolder != e.IsFolder) there = Free(there);
            // Its files would stay, but an empty folder in it would be tidied away
            if (e.IsFolder && _isMove && OldAt(there) != null && IsOneFolder(from, there)) { Fail(item.FullPath, $"{from}\n{T("Both panels show the same folder.")}"); continue; }
            _made.Add(there);
            steps.Add(new Step { From = from, To = there, Item = item.FullPath, Source = e, IsFolder = e.IsFolder, Old = OldAt(there) });
            if (!e.IsFolder) continue;
            List<ServerEntry> children;
            try { children = _from == null ? OnDisk(from) : _from.Do(f => f.List(from, Cancel)); }
            catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or IOException and not ServerException { EndsAll: true }) { Log(ex, from); Fail(item.FullPath, $"{from}\n{Say(ex)}"); continue; }
            // Otherwise the names in a folder that is still to be made would be asked for
            if (OldAt(there) == null) _there[there] = null;
            foreach (var child in children.Where(c => c.IsFolder || _wish?.Takes(c.Name, c.Size, c.Modified) != false)) stack.Push((Join(_from, from, child.Name), Join(_to, there, _to == null ? PhonePlace.SafeName(child.Name) : child.Name), child));
        }
    }

    /// <summary>With a pattern only folders on the way to a file are made.</summary>
    private void LeaveEmptyFolders(List<Step> steps)
    {
        var needed = new HashSet<string>(_made.Comparer);
        foreach (var s in steps.Where(s => !s.IsFolder))
            for (string at = FolderOf(_to, s.To); needed.Add(at) && NameOf(at).Length > 0 && FolderOf(_to, at) is { } above; at = above) { }
        steps.RemoveAll(s => s.IsFolder && !needed.Contains(s.To));
    }

    /// <summary>One question about everything that is already there, before anything is touched.</summary>
    private List<Step> Settle(List<Step> steps)
    {
        var taken = steps.Where(s => s is { IsFolder: false, Old: not null }).ToList();
        if (taken.Count == 0) return steps;
        bool isRough = new[] { _from, _to }.Any(l => l is { Server.IsSftp: false });
        var conflicts = taken.ConvertAll(s => new Conflict(NameOf(s.To), s.To, s.Source.Size, s.Old!.Size, s.Source.Modified, s.Old.Modified));
        var answer = _ask(conflicts, isRough);
        if (answer == ConflictResolution.Cancel) throw new OperationCanceledException();
        var left = new HashSet<Step>();
        foreach (var (s, way) in taken.Zip(conflicts, (s, c) => (s, c.Means(answer))))
            if (way == ConflictResolution.KeepBoth) { s.To = Free(s.To); s.Old = null; _made.Add(s.To); }
            else if (way == ConflictResolution.Skip) { _failed.Add(s.Item); left.Add(s); }
            else s.Replaces = true;
        return steps.FindAll(s => !left.Contains(s));
    }

    private void CheckSpace(string target)
    {
        if (IsInside && _isMove) return;
        long free = -1;
        if (_to != null) free = _to.Do(f => f.FreeSpace(target));
        else if (Path.GetPathRoot(target) is { } root && !root.StartsWith(@"\\", StringComparison.Ordinal)) free = new DriveInfo(root).AvailableFreeSpace;
        if (free >= 0 && free < _total) throw new IOException(T("Not enough space: {0} needed, {1} free.", FileEntryItem.FormatBytes(_total), FileEntryItem.FormatBytes(free)));
    }

    // ── The work ──

    /// <summary>Takes from the queues with many hands, of which only the first takes from the first of several.</summary>
    private void Each(ConcurrentQueue<Step>[] queues, Action<Step> work)
    {
        if (queues.All(q => q.IsEmpty)) return;
        int hands = Math.Min(queues.Sum(q => q.Count), new[] { _from, _to }.Any(l => l is { Server.IsSftp: false }) ? 2 : 24);
        Exception? end = null;
        void Take(int hand)
        {
            foreach (var queue in hand > 0 && queues.Length > 1 ? queues.Skip(1) : queues)
                while (!Cancel.IsCancellationRequested && queue.TryDequeue(out var step))
                    try
                    {
                        _job.PauseEvent.Wait(Cancel);
                        work(step);
                        step.IsDone = true;
                    }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException && ex is not ServerException { EndsAll: true, Trouble: not (ServerTrouble.Lost or ServerTrouble.NoAnswer) })
                    {
                        Log(ex, step.From, step.To);
                        Fail(step.Item, $"{step.From}\n{Say(ex)}");
                    }
                    catch (Exception ex)
                    {
                        // Every further file would fail as well
                        if (Interlocked.CompareExchange(ref end, ex, null) == null) _stop.Cancel();
                    }
        }
        Task.WaitAll(Enumerable.Range(0, hands).Select(i => Task.Factory.StartNew(() => Take(i), CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default)).ToArray());
        if (end != null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(end).Throw();
        Cancel.ThrowIfCancellationRequested();
    }

    private string Say(Exception ex) => (_to ?? _from)!.Server.Say(ex);
    private void Log(Exception ex, string from, string to = "") => ProblemLog.Error(_isMove ? "move" : "copy", ex, from, to, (_to ?? _from)!.Server.Address);

    private void Fail(string item, string text) { lock (_count) { _job.Errors.Add(text); _failed.Add(item); } }
    private void Undoes(UndoStepKind kind, string from, string to, bool isFolder = false, bool hasReplaced = false) { lock (_count) _undo.Steps.Add(new UndoStep { Kind = kind, From = from, To = to, IsDirectory = isFolder, HasReplaced = hasReplaced }); }

    private void MakeFolder(Step s)
    {
        if (s.IsWhole) { MoveInside(s); return; }
        if (s.Old != null) return;
        if (_to != null) _to.Do(f => f.NewFolder(s.To), f => { if (f.Look(s.To) == null) f.NewFolder(s.To); });
        else
        {
            Directory.CreateDirectory(SafeCopy.Long(s.To));
            Undoes(UndoStepKind.CreatedFolder, "", s.To, true);
        }
    }

    private void Transfer(Step s)
    {
        long before = 0;
        void Got(long bytes)
        {
            _job.PauseEvent.Wait(Cancel);
            Interlocked.Add(ref before, bytes);
            Add(bytes, NameOf(s.From));
            _pace.Wait(bytes, Cancel);
        }
        if (s.Replaces && IsOneFile(s)) throw new IOException(T("Both panels show the same folder."));
        try
        {
            if (IsInside && _isMove) MoveInside(s);
            else if (_to == null) Download(s, Got);
            else Send(s, Got);
        }
        catch { Add(-before, ""); throw; }
        if (_isMove && _from != null && !IsInside) _from.Do(f => f.DeleteFile(s.From), f => { if (f.Look(s.From) != null) f.DeleteFile(s.From); });
        lock (_count) _job.Finished = ++_finished;
        Add(s.Source.Size - before, NameOf(s.From));
    }

    /// <summary>On another way the target can be the file itself. A move would delete it, and writing straight into it would empty it.</summary>
    private bool IsOneFile(Step s)
    {
        if (NameOf(s.From) == NameOf(s.To) && IsOneFolder(FolderOf(_from, s.From), FolderOf(_to, s.To))) return true;
        if (!_isMove || _from == null || _to == null || !_from.Server.Site.Host.Equals(_to.Server.Site.Host, StringComparison.OrdinalIgnoreCase)) return false;
        // The file and a link to it
        string Real(Line side, string path) => side.Do(f => f.RealPath(f.PlaceOf(FolderOf(side, path), Cancel).TrimEnd('/') + "/" + NameOf(path), Cancel));
        return Real(_from, s.From) == Real(_to, s.To);
    }

    private bool IsOneFolder(string from, string to) => _ways.GetOrAdd((from, to), _ => new Lazy<bool>(() => SameFolder.Is(Side(_from), from, Side(_to), to))).Value;

    private static SameFolder.Side? Side(Line? line) => line == null ? null : question => line.Do(question);

    private void Add(long bytes, string name)
    {
        lock (_count)
        {
            _done += bytes;
            if (name.Length == 0 || _clock.ElapsedMilliseconds - _lastReport < 100) return;
            _lastReport = _clock.ElapsedMilliseconds;
            _job.Percent = Math.Min(100, _done * 100.0 / _total);
            _job.SpeedText = $"{_done / Math.Max(0.1, _clock.Elapsed.TotalSeconds) / 1048576:0.0} MB/s";
            _job.DetailText = $"{_finished}/{_files} • {FileEntryItem.FormatBytes(_done)} / {FileEntryItem.FormatBytes(_total)} • {name}";
        }
    }

    private static readonly IOException Cut = new(T("The connection ended before the whole file arrived."));

    private void Download(Step s, Action<long> got)
    {
        string part = s.To + SafeCopy.PartSuffix;
        try
        {
            using (var to = new FileStream(SafeCopy.Long(part), FileMode.Create, FileAccess.Write))
            {
                void Read(IServerFiles f) => f.Read(s.From, to.Position, s.Source.Size, to, n => got(n), Cancel);
                _from!.Do(Read, f =>
                {
                    // Goes on in the middle only when it is worth it and the file is still the same one
                    if (to.Length <= Large || f.SizeOf(s.From) != s.Source.Size || s.Source.Modified != (f.Look(s.From)?.Modified ?? default) && _from.Server.IsSftp && !s.Source.IsLink)
                    {
                        got(-to.Length);
                        to.SetLength(0);
                    }
                    Read(f);
                });
                if (to.Length != s.Source.Size && to.Length != _from.Do(f => f.SizeOf(s.From))) throw Cut;
                to.Flush(_isMove); // the original is deleted afterwards
            }
            if (s.Source.Modified > DateTime.MinValue) File.SetLastWriteTime(SafeCopy.Long(part), s.Source.Modified);
            bool isSaved = false;
            if (s.Replaces)
            {
                isSaved = SafeCopy.MoveToRecycleBin(s.To);
                if (File.Exists(SafeCopy.Long(s.To))) File.Delete(SafeCopy.Long(s.To));
            }
            SafeCopy.Rename(part, s.To);
            Undoes(UndoStepKind.Created, "", s.To, hasReplaced: isSaved);
        }
        catch
        {
            try { File.Delete(SafeCopy.Long(part)); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            throw;
        }
    }

    /// <summary>To a server, from a disk or another place on a server.</summary>
    private void Send(Step s, Action<long> got)
    {
        // A new file put in place of a link would leave the real one as it was
        string real = s.Old is { IsLink: true, IsBroken: false } ? _to!.Do(f => f.RealPath(s.To)) : s.To;
        var old = !s.Replaces ? null : real == s.To ? s.Old : _to!.Do(f => f.Look(real)) ?? s.Old;
        string NewPart() => Join(_to, FolderOf(_to, real), $".mg-{Guid.NewGuid().ToString("N").Substring(0, 16)}.part");
        string part = NewPart();
        try
        {
            if (_from == null) SendFromDisk(s, got, NewPart, ref part);
            else if (!IsInside || !CopyThere(s, part)) Carry(s, got, NewPart, ref part);
            Cancel.ThrowIfCancellationRequested();
            string whole = part;
            int rights = old is { Rights: >= 0 } ? old.Rights : _to!.Server.IsSftp ? NewFile : -1;
            bool hasRights = _to!.Do(f => f.SetAbout(whole, rights, s.Source.Modified));
            if (!s.Replaces) _to.Do(f => f.Rename(whole, real), f => { if (f.Look(whole) != null) f.Rename(whole, real); });
            else if (!_to.Do(f => f.Replace(whole, real), f => f.Look(whole) == null || f.Replace(whole, real))) PutStraight(whole, real);
            if (!hasRights && s.Replaces) Fail("", $"{s.To}\n{T("The file was replaced, but its permissions on the server may be different now.")}");
        }
        catch
        {
            Tidy(part);
            throw;
        }
    }

    /// <summary>The server may still be busy with the file. When it cannot be reached at all, the part stays there.</summary>
    private void Tidy(string part)
    {
        for (int attempt = 0; attempt < 6; attempt++)
            try
            {
                using var stop = new CancellationTokenSource(5000);
                _to!.Server.Do(f => { f.DeleteFile(part); return true; }, stop.Token);
                return;
            }
            catch (ServerException ex) when (ex.EndsAll || ex.Trouble == ServerTrouble.Missing) { return; }
            catch (ServerException) { Thread.Sleep(700); }
            catch (Exception ex) when (ex is IOException or OperationCanceledException or ObjectDisposedException) { return; }
    }

    private void SendFromDisk(Step s, Action<long> got, Func<string> newPart, ref string part)
    {
        using var from = new FileStream(SafeCopy.Long(s.From), FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16, FileOptions.SequentialScan);
        string now = part;
        long sent = 0;
        void Write(IServerFiles f) => f.Write(now, from, sent, n => { sent += n; got(n); }, Cancel);
        try
        {
            _to!.Do(Write, f =>
            {
                // How much the server really has. Beyond what it has confirmed there may be holes
                long there = sent > Large ? Math.Min(sent, f.SizeOf(now)) : 0;
                there = Math.Max(0, there);
                got(there - sent);
                if (there == 0) { try { f.DeleteFile(now); } catch (ServerException ex) when (!ex.EndsAll) { } now = newPart(); }
                from.Position = sent = there;
                Write(f);
            });
            if (_to.Do(f => f.SizeOf(now)) is >= 0 and var size && size != from.Length) throw Cut;
        }
        finally { part = now; }
    }

    private bool CopyThere(Step s, string part) => _to!.Do(f => f.CopyInside(s.From, part, Cancel), f => { if (f.Look(part) != null) f.DeleteFile(part); return f.CopyInside(s.From, part, Cancel); });

    /// <summary>From one server to another through the memory of this computer. After a loss the file starts anew.</summary>
    private void Carry(Step s, Action<long> got, Func<string> newPart, ref string part)
    {
        for (int attempt = 1; ; attempt++)
        {
            IServerFiles source = _from!.Files, target = _to!.Files;
            string now = part;
            long sent = 0;
            Exception? why = null;
            using (var stop = CancellationTokenSource.CreateLinkedTokenSource(Cancel))
            using (var into = new AnonymousPipeServerStream(PipeDirection.Out, HandleInheritability.None, 1 << 20))
            using (var outOf = new AnonymousPipeClientStream(PipeDirection.In, into.ClientSafePipeHandle))
            {
                var reading = Task.Factory.StartNew(() =>
                {
                    try { source.Read(s.From, 0, s.Source.Size, into, _ => { }, stop.Token); return null; }
                    catch (Exception ex) { return ex; }
                    finally { into.Dispose(); }
                }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
                try { target.Write(now, outOf, 0, n => { sent += n; got(n); }, Cancel); }
                catch (Exception ex) { why = ex; }
                stop.Cancel();
                outOf.Dispose();
                var other = reading.Result;
                if (why == null || other is ServerException && why is not ServerException) why = other ?? why;
            }
            Cancel.ThrowIfCancellationRequested();
            if (why == null)
            {
                if (sent != s.Source.Size && sent != _from.Do(f => f.SizeOf(s.From))) throw Cut;
                if (_to.Do(f => f.SizeOf(now)) is >= 0 and var size && size != sent) throw Cut;
                return;
            }
            got(-sent);
            if (attempt == TriesOfAFile || why is not ServerException { Trouble: ServerTrouble.Lost or ServerTrouble.NoAnswer }) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(why).Throw();
            if (!source.IsAlive || !_from.Server.IsSftp) _from.Renew(source, why!);
            if (!target.IsAlive || !_to.Server.IsSftp) _to.Renew(target, why!);
            Tidy(now);
            part = newPart();
        }
    }

    private void MoveInside(Step s)
    {
        if (!s.Replaces) _to!.Do(f => f.Rename(s.From, s.To), f => { if (f.Look(s.From) != null) f.Rename(s.From, s.To); });
        else if (!_to!.Do(f => f.Replace(s.From, s.To), f => f.Look(s.From) == null || f.Replace(s.From, s.To))) PutStraight(s.From, s.To);
        if (!s.Replaces) Undoes(UndoStepKind.Moved, _to!.Server.PathOf(s.From), _to!.Server.PathOf(s.To), s.IsFolder);
    }

    /// <summary>The way of servers that cannot put one file in place of another: the old one goes first, and stays on this computer.</summary>
    private void PutStraight(string part, string to)
    {
        string folder = Path.Combine(ServerFolders.Replaced, DateTime.Now.ToString("yyyy-MM-dd HH-mm-ss"));
        lock (_ask) if (!(_isStraight ??= _mayWriteStraight(folder))) throw new IOException(T("The server cannot replace a file safely. The old one was left as it was."));
        Directory.CreateDirectory(folder);
        string backup = Path.Combine(folder, PhonePlace.SafeName(NameOf(to)));
        if (File.Exists(backup)) backup = TransferService.FreeName(backup);
        _to!.Do(f =>
        {
            using var stream = new FileStream(backup, FileMode.Create, FileAccess.Write);
            f.Read(to, 0, long.MaxValue, stream, _ => { }, Cancel);
            stream.Flush(true);
            if (f.SizeOf(to) is >= 0 and var size && size != stream.Length) throw Cut;
        });
        _to.Do(f => f.DeleteFile(to), f => { if (f.Look(to) != null) f.DeleteFile(to); });
        _to.Do(f => f.Rename(part, to), f => { if (f.Look(part) != null) f.Rename(part, to); });
    }

    /// <summary>What is left of a move: files of the disk go to the Recycle Bin, and folders of a server when nothing is in them any more.</summary>
    private void RemoveSources(IReadOnlyList<FileEntryItem> items, List<Step> steps)
    {
        if (_from == null)
        {
            // Only what is on the server whole, and of folders only those of which nothing is missing
            var whole = _wish?.Only != null ? steps.Where(s => s is { IsFolder: false, IsDone: true }).Select(s => new FileEntryItem { Name = NameOf(s.From), FullPath = s.From }).ToList() : items.Where(i => !_failed.Contains(i.FullPath)).ToList();
            if (whole.Count > 0) _job.Errors.AddRange(FileSystemService.DeleteItems(whole, forever: !FileSystemService.HasRecycleBin(whole[0].FullPath)).Errors);
            return;
        }
        if (_wish?.Only != null) return; // files that nobody wanted stay in the folders
        foreach (var s in steps.Where(s => s is { IsFolder: true, IsWhole: false }).OrderByDescending(s => s.From.Length))
            try { _from.Do(f => f.DeleteFolder(s.From), f => { if (f.Look(s.From) != null) f.DeleteFolder(s.From); }); }
            catch (ServerException ex) when (!ex.EndsAll) { Log(ex, s.From); if (!_failed.Contains(s.Item)) Fail(s.Item, $"{s.From}\n{Say(ex)}"); }
    }
}
