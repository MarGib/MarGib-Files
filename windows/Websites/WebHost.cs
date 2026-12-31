using System.IO;
using System.Text;
using MarGibFiles.Git;
using MarGibFiles.Servers;
using MarGibFiles.Services;

namespace MarGibFiles.Websites;

/// <summary>Why nothing goes by itself until the user has looked.</summary>
public enum WebPause { None, ManyFiles, Branch, Stash, Unfinished, NoSwap, Login }

/// <summary>Why one file does not go by itself.</summary>
public enum WebHold { Emptied, Large, Conflict, NoCopy, Failed }

/// <summary>
/// One website that is open or sends its changes at once: watches the folder here, knows what the server has, and sends what
/// was saved. All of it happens on one thread of its own. The system only says that something has changed; what it was, the
/// record of the last sending decides.
/// </summary>
public sealed class WebHost : IDisposable
{
    private const int Many = 20, WhichFolder = 30_000;
    private const long LargeFile = 100 << 20;
    private static readonly TimeSpan Burst = TimeSpan.FromSeconds(2);

    /// <summary>A file has to be left alone for so long.</summary>
    public static TimeSpan Quiet = TimeSpan.FromMilliseconds(600);

    private readonly Func<bool, CancellationToken, IWebsiteFiles> _connect;
    private readonly Action<IWebsiteFiles> _release;
    private readonly CancellationTokenSource _stop = new();
    private readonly AutoResetEvent _signal = new(false);
    private readonly SemaphoreSlim _working = new(1);
    private readonly object _lock = new();
    private readonly Dictionary<string, DateTime> _events = new(StringComparer.Ordinal);
    private readonly HashSet<string> _touched = new(StringComparer.Ordinal);
    private readonly Dictionary<string, (long Size, DateTime Time)?> _old = new(StringComparer.Ordinal);
    private readonly Dictionary<string, (WebHold Why, (long Size, DateTime Time)? File)> _held = new(StringComparer.Ordinal);
    /// <summary>Files of which Windows has said nothing, and since when they are seen like this. Only for its own thread.</summary>
    private readonly Dictionary<string, ((long Size, DateTime Time)? File, DateTime Since)> _unsaid = new(StringComparer.Ordinal);
    /// <summary>What had gathered when the user let it go: it is not counted once more.</summary>
    private readonly Dictionary<string, (long Size, DateTime Time)?> _agreed = new(StringComparer.Ordinal);
    private bool _isAgreed;
    private FileSystemWatcher? _watcher;
    private string? _watched;
    private volatile bool _isDeaf;
    private readonly List<DateTime> _went = new();
    private bool _asksServer, _asksFolder = true, _isNew = true, _isOverflown;
    private DateTime _notBefore;
    private (string Head, long Stash) _git;
    private Website _site;

    /// <param name="connect">Gets whether nobody may be asked for a password.</param>
    public WebHost(Website site, WebBooks books, Func<bool, CancellationToken, IWebsiteFiles> connect, Action<IWebsiteFiles> release)
    {
        (_site, Books, _connect, _release) = (site, books, connect, release);
        CanWatch = !SafeCopy.IsFar(site.Here);
        new Thread(Live) { IsBackground = true, Name = "website" }.Start();
    }

    // ── What is shown ──

    public WebBooks Books { get; }

    /// <summary>The system tells about changes in this folder.</summary>
    public bool CanWatch { get; }

    /// <summary>Something below is different now. Called on any thread.</summary>
    public event Action? Changed;

    /// <summary>Null before the first look.</summary>
    public WebSurvey? Survey { get; private set; }

    /// <summary>The folder here cannot be read, or is empty all of a sudden.</summary>
    public string? FolderProblem { get; private set; }

    /// <summary>The last failure of the server; null while all is well.</summary>
    public Exception? ServerProblem { get; private set; }

    /// <summary>The connection was lost, and the program tries again by itself.</summary>
    public bool IsLost { get; private set; }
    public bool IsChecking { get; private set; }
    public int Sending { get; private set; }
    public WebPause Pause { get; private set; }

    /// <summary>The branches before and after, or the number of files.</summary>
    public (string From, string To, int Files) PauseAbout { get; private set; }

    /// <summary>The last file that went by itself, and when.</summary>
    public (string Path, DateTime At) Last { get; private set; }

    public Dictionary<string, WebHold> Held { get { lock (_lock) return _held.ToDictionary(h => h.Key, h => h.Value.Why); } }

    /// <summary>Saved since the program sends at once, and not on the server yet.</summary>
    public int Waiting => Site.AtOnce && Survey is { } s ? s.Rows.Count(r => r.IsToSend && !IsOld(r)) : 0;

    public Website Site
    {
        get => Volatile.Read(ref _site);
        set
        {
            var before = Site;
            Volatile.Write(ref _site, value);
            lock (_lock)
            {
                if (value.AtOnce && !before.AtOnce) _isNew = true; // what was changed before is only counted
                if (!value.AtOnce) Pause = WebPause.None;
                if (Pause == WebPause.NoSwap && value.IsDirect) Pause = WebPause.None;
            }
            Kick();
        }
    }

    /// <summary>Changes can go by themselves only when nothing is unknown, because the first of them would replace it.</summary>
    public static bool CanBeAtOnce(WebSurvey? survey) => survey is { } s && s.CheckedAt > DateTime.MinValue && !s.Rows.Exists(r => r.State is WebState.Unchecked or WebState.Differs);

    // ── What the user wants ──

    /// <summary>Reads the server again. Nobody is asked for a password.</summary>
    public void CheckServer() { lock (_lock) _asksServer = true; IsChecking = true; _signal.Set(); Changed?.Invoke(); }

    /// <summary>Reads the whole folder here again, as after the computer has slept.</summary>
    public void Kick() { lock (_lock) _asksFolder = true; _signal.Set(); }

    /// <summary>Goes on after a pause.</summary>
    /// <param name="sends">What has gathered goes too. Otherwise it is only counted.</param>
    public void Resume(bool sends)
    {
        lock (_lock)
        {
            Pause = WebPause.None;
            _git = ReadGit(Site);
            _events.Clear();
            _went.Clear();
            _isAgreed = sends;
            if (sends) _old.Clear(); else _isNew = true;
        }
        Kick();
    }

    /// <summary>Does what the user has decided, on this thread. Meanwhile nothing goes by itself.</summary>
    public void Run(List<WebTask> tasks, Action<WebWork> with, CancellationToken cancel)
    {
        using var both = CancellationTokenSource.CreateLinkedTokenSource(cancel, _stop.Token);
        _working.Wait(both.Token);
        try
        {
            using var work = NewWork(false, both.Token);
            with(work);
            work.Run(tasks);
            lock (_lock)
                foreach (var t in tasks.Where(t => t.IsDone))
                {
                    // Deleted on the server but still here: it must not go back by itself
                    if (t.Deed == WebDeed.DeleteThere && t.Row.Here != null) _old[t.Row.Key] = t.Row.Here; else _old.Remove(t.Row.Key);
                    _held.Remove(t.Row.Key);
                }
            if (ServerProblem != null || Pause == WebPause.Login) { ServerProblem = null; if (Pause == WebPause.Login) Pause = WebPause.None; }
        }
        finally
        {
            _working.Release();
            Kick();
        }
    }

    /// <summary>Reads the server on this thread, with questions for a password, and gives the differences.</summary>
    public WebSurvey Look(Action<int> found, CancellationToken cancel)
    {
        using var both = CancellationTokenSource.CreateLinkedTokenSource(cancel, _stop.Token);
        using var work = NewWork(false, both.Token);
        Books.Theirs = work.Look(found);
        ServerProblem = null;
        if (Pause == WebPause.Login) Pause = WebPause.None;
        var survey = WebCompare.Survey(Site, Books, Books.Theirs, both.Token);
        Survey = survey;
        Kick();
        return survey;
    }

    public void CheckContents(WebSurvey survey, Func<WebRow, bool> which, Action<double> percent, CancellationToken cancel)
    {
        using var both = CancellationTokenSource.CreateLinkedTokenSource(cancel, _stop.Token);
        var files = _connect(false, both.Token);
        try { WebCompare.CheckContents(Site, Books, survey, files, which, percent, both.Token); }
        finally { _release(files); Kick(); }
    }

    private WebWork NewWork(bool isQuiet, CancellationToken cancel) => new(Site, Books, c => _connect(isQuiet, c), _release, cancel);

    public void Dispose()
    {
        _stop.Cancel();
        _signal.Set();
    }

    // ── The folder ──

    private void Watch()
    {
        if (!CanWatch || _watcher != null || !Directory.Exists(Site.Here)) return;
        try
        {
            (_watched, _isDeaf) = (SafeCopy.NumberOf(Site.Here), false);
            var watcher = new FileSystemWatcher(Site.Here) { IncludeSubdirectories = true, InternalBufferSize = 64 << 10, NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite | NotifyFilters.Size };
            watcher.Changed += (_, e) => Heard(e.Name, e.ChangeType);
            watcher.Created += (_, e) => Heard(e.Name, e.ChangeType);
            watcher.Deleted += (_, e) => Heard(e.Name, e.ChangeType);
            watcher.Renamed += (_, e) => { Heard(e.OldName, e.ChangeType); Heard(e.Name, e.ChangeType); };
            watcher.Error += (_, _) => { lock (_lock) _isOverflown = true; _isDeaf = true; Kick(); };
            watcher.EnableRaisingEvents = true;
            _watcher = watcher;
            Kick(); // what has happened before it began
        }
        catch (Exception ex) when (ex is IOException or ArgumentException) { } // the folder has just gone; the next time
    }

    /// <summary>The folder was deleted, or another one stands in its place, as after a tool that makes the website anew. The watcher stays with the old one.</summary>
    private void LookWhichFolder()
    {
        if (_watcher == null || !_isDeaf && SafeCopy.NumberOf(Site.Here) == _watched) return;
        Unwatch();
        Kick();
    }

    private void Unwatch()
    {
        _watcher?.Dispose();
        _watcher = null;
    }

    private void Heard(string? name, WatcherChangeTypes what)
    {
        if (name == null) return;
        string path = name.Replace('\\', '/');
        if (Site.Skip.HasWithin(path)) return;
        lock (_lock)
        {
            string key = WebNames.KeyOf(path);
            _events[key] = DateTime.UtcNow;
            _touched.Add(key);
            // A folder comes with everything in it, and nothing more is said about that
            if (what is WatcherChangeTypes.Created or WatcherChangeTypes.Renamed) _asksFolder = true;
        }
        _signal.Set();
    }

    private bool IsOld(WebRow row) { lock (_lock) return _old.TryGetValue(row.Key, out var was) && was == row.Here; }

    // ── Its own thread ──

    private void Live()
    {
        try { Books.Tidy(); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        bool isClean = false;
        int wait = 0;
        while (!_stop.IsCancellationRequested)
        {
            _signal.WaitOne(_watcher != null && wait == Timeout.Infinite ? WhichFolder : wait);
            if (_stop.IsCancellationRequested) break;
            try
            {
                bool asksServer;
                lock (_lock) (asksServer, _asksServer) = (_asksServer, false);
                if (asksServer)
                {
                    Unwatch(); // another folder may stand in this place by now
                    AskServer(ref isClean);
                    Kick();
                }
                LookWhichFolder();
                wait = Step();
            }
            catch (OperationCanceledException) { if (!_stop.IsCancellationRequested) wait = 1000; } // the user has disconnected
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ObjectDisposedException)
            {
                ProblemLog.Error("server", ex);
                ServerProblem = ex;
                wait = 5000;
                Changed?.Invoke();
            }
        }
        Unwatch();
    }

    private void AskServer(ref bool isClean)
    {
        IsChecking = true;
        Changed?.Invoke();
        try
        {
            using var work = NewWork(true, _stop.Token);
            work.Waiting = ex => Lost(ex);
            if (!isClean) { work.Clean(); isClean = true; }
            Books.Theirs = work.Look(_ => { });
            ServerProblem = null;
            if (Pause == WebPause.Login) Pause = WebPause.None;
        }
        catch (ServerException ex) { Failed(ex); }
        finally { IsChecking = false; IsLost = false; }
        Changed?.Invoke();
    }

    private void Lost(Exception? ex)
    {
        (IsLost, ServerProblem) = (ex != null, ex);
        Changed?.Invoke();
    }

    private void Failed(ServerException ex)
    {
        ServerProblem = ex;
        // Repeating it would lock the account
        if (Site.AtOnce && ex.Trouble is ServerTrouble.NeedsLogin or ServerTrouble.WrongLogin or ServerTrouble.ChangedKey or ServerTrouble.RefusedKey) Pause = WebPause.Login;
    }

    /// <summary>Looks when it is time to. Gives how long to wait for the next one, in milliseconds.</summary>
    private int Step()
    {
        var now = DateTime.UtcNow;
        bool isAll, isReady;
        lock (_lock)
        {
            isAll = _asksFolder;
            isReady = _events.Values.Any(t => now - t >= Quiet);
            if (!isAll && !isReady) return _events.Count == 0 ? FolderProblem != null ? 5000 : Timeout.Infinite : Left(_events.Values.Min());
            if (now < _notBefore) return (int)Math.Ceiling((_notBefore - now).TotalMilliseconds);
            _asksFolder = false;
        }
        Watch();
        var site = Site;
        WebSurvey survey;
        try
        {
            survey = WebCompare.Survey(site, Books, Books.Theirs ?? WebListing.AsSent(Books), _stop.Token);
            FolderProblem = null;
        }
        catch (IOException ex)
        {
            // Its disk is gone, or it was moved. Nothing in it was deleted
            FolderProblem = ex.Message;
            Unwatch();
            lock (_lock) { _events.Clear(); _asksFolder = true; _notBefore = DateTime.UtcNow.AddSeconds(5); }
            Changed?.Invoke();
            return 5000;
        }
        // A folder in which something is written without end must not keep the processor busy
        var took = DateTime.UtcNow - now;
        _notBefore = DateTime.UtcNow + TimeSpan.FromMilliseconds(Math.Min(10_000, took.TotalMilliseconds * 5));
        lock (_lock)
        {
            if (_isNew)
            {
                _isNew = false;
                _old.Clear();
                foreach (var r in survey.Rows) _old[r.Key] = r.Here;
                _git = ReadGit(site);
            }
            if (_isAgreed)
            {
                _isAgreed = false;
                _agreed.Clear();
                foreach (var r in survey.Rows.Where(r => r.IsToSend)) _agreed[r.Key] = r.Here;
            }
            foreach (string key in _held.Keys.Where(k => !survey.Rows.Exists(r => r.Key == k && r.Here == _held[k].File)).ToList()) _held.Remove(key);
        }
        Survey = survey;
        Changed?.Invoke();
        if (site.AtOnce && Pause == WebPause.None && CanWatch && Books.AllSent.Count > 0) return SendWhatIsReady(site, survey, now);
        lock (_lock) foreach (string key in _events.Where(e => now - e.Value >= Quiet).Select(e => e.Key).ToList()) _events.Remove(key);
        return Next();
    }

    private static int Left(DateTime since) => (int)Math.Max(20, (Quiet - (DateTime.UtcNow - since)).TotalMilliseconds + 5);
    private int Next() { lock (_lock) return _asksFolder ? 0 : _events.Count > 0 ? Left(_events.Values.Min()) : Timeout.Infinite; }

    private int SendWhatIsReady(Website site, WebSurvey survey, DateTime now)
    {
        var place = GitPlace.Find(site.Here);
        if (place != null && File.Exists(Path.Combine(place.Own, "index.lock"))) { Kick(); return 300; }
        var ready = new List<WebRow>();
        bool isBusy = false, isEarly = false;
        foreach (var row in survey.Rows.Where(r => r.IsToSend && !IsOld(r)))
        {
            bool isTouched, isSaid;
            lock (_lock)
            {
                if (_held.ContainsKey(row.Key)) continue;
                // Newer than the last news about it: it was saved once more just now
                isSaid = _events.TryGetValue(row.Key, out var last) && !(row.Here?.Time > last);
                if (isSaid && now - last < Quiet) continue;
                isTouched = _touched.Contains(row.Key);
            }
            // An earlier version was put back, and this one would replace it at once
            if (!isTouched && Books.Find(row.Key) is { IsBack: true }) continue;
            // The list of the folder can be quicker than the news about a file that is being saved right now
            if (!isSaid)
            {
                if (!_unsaid.TryGetValue(row.Key, out var seen) || seen.File != row.Here) _unsaid[row.Key] = seen = (row.Here, now);
                if (now - seen.Since < Quiet) { isEarly = true; continue; }
            }
            string path = site.PathHere(row.PathHere);
            if (IsBeingWritten(path)) { _unsaid.Remove(row.Key); isBusy = true; continue; }
            if (WhyHeld(path, row) is { } why) { lock (_lock) _held[row.Key] = (why, row.Here); continue; }
            ready.Add(row);
        }
        if (ready.Count > 0 && ShouldPause(place, survey, ready)) { Changed?.Invoke(); return Timeout.Infinite; }
        lock (_lock)
        {
            _went.RemoveAll(t => now - t > Burst + Quiet);
            _went.AddRange(ready.Select(Since).OfType<DateTime>());
            foreach (string key in _events.Where(e => now - e.Value >= Quiet).Select(e => e.Key).ToList()) _events.Remove(key);
        }
        foreach (var row in ready) _unsaid.Remove(row.Key);
        if (ready.Count > 0) Send(ready);
        if (isBusy)
        {
            Kick();
            return 1000;
        }
        if (!isEarly) return Next();
        lock (_lock) _asksFolder = true;
        return (int)Quiet.TotalMilliseconds + 5;
    }

    /// <summary>When a file was saved, or first seen, as in a folder that was moved here whole. Null when it does not count.</summary>
    private DateTime? Since(WebRow row) =>
        _events.TryGetValue(row.Key, out var said) ? said
        : _unsaid.TryGetValue(row.Key, out var seen) && seen.File == row.Here && !IsOld(row) && !(_agreed.TryGetValue(row.Key, out var file) && file == row.Here) ? seen.Since : null;

    private bool ShouldPause(GitPlace? place, WebSurvey survey, List<WebRow> ready)
    {
        if (place != null)
        {
            var now = ReadGit(Site);
            var was = _git;
            if (place.Unfinished != null) return Stop(WebPause.Unfinished);
            if (now.Head != was.Head) return Stop(WebPause.Branch, NameOf(was.Head), NameOf(now.Head));
            if (now.Stash != was.Stash) return Stop(WebPause.Stash);
        }
        List<DateTime> times;
        bool isUnknown;
        lock (_lock)
        {
            (isUnknown, _isOverflown) = (_isOverflown, false);
            // Also those that are still being written, and those that went just now
            times = survey.Rows.Where(r => r.IsToSend).Select(Since).OfType<DateTime>().Concat(_went).OrderBy(t => t).ToList();
        }
        if (isUnknown && ready.Count > Many) return Stop(WebPause.ManyFiles);
        for (int i = Many; i < times.Count; i++) if (times[i] - times[i - Many] <= Burst) return Stop(WebPause.ManyFiles);
        return false;

        bool Stop(WebPause why, string from = "", string to = "")
        {
            PauseAbout = (from, to, survey.Rows.Count(r => r.IsToSend && !IsOld(r)));
            Pause = why;
            return true;
        }
        static string NameOf(string head) => GitHead.Parse(Encoding.UTF8.GetBytes(head)) is var h ? h.Branch ?? h.Commit ?? "" : "";
    }

    /// <summary>The branch, and the size of the list to which every stash is added and from which it is taken.</summary>
    private static (string Head, long Stash) ReadGit(Website site)
    {
        if (GitPlace.Find(site.Here) is not { } place) return ("", 0);
        return (GitPlace.Read(Path.Combine(place.Own, "HEAD")) is { } head ? Encoding.UTF8.GetString(head) : "", new FileInfo(Path.Combine(place.Common, "logs", "refs", "stash")) is { Exists: true } stash ? stash.Length : 0);
    }

    internal static bool IsBeingWritten(string path)
    {
        try { using (new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete, 1)) return false; }
        catch (FileNotFoundException) { return false; }
        catch (DirectoryNotFoundException) { return false; }
        catch (IOException) { return true; }
        catch (UnauthorizedAccessException) { return false; } // the sending says so
    }

    private static WebHold? WhyHeld(string path, WebRow row)
    {
        long size = row.Here!.Value.Size;
        if (size > LargeFile) return WebHold.Large;
        // An editor that has failed, or a disk that is full
        if (size == 0 && row.State == WebState.Changed && WebWork.TurnOf(row.Key) > 0) return WebHold.Emptied;
        if (size > WebBooks.Text) return null;
        try
        {
            var bytes = File.ReadAllBytes(SafeCopy.Long(path));
            if (Array.IndexOf(bytes, (byte)0) >= 0) return null;
            string text = Encoding.GetEncoding(28591).GetString(bytes);
            return text.StartsWith("<<<<<<< ", StringComparison.Ordinal) || text.IndexOf("\n<<<<<<< ", StringComparison.Ordinal) >= 0 ? WebHold.Conflict : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
    }

    private void Send(List<WebRow> ready)
    {
        _working.Wait(_stop.Token);
        Sending = ready.Count;
        Changed?.Invoke();
        var tasks = ready.Select(r => new WebTask(WebDeed.Send, r)).ToList();
        try
        {
            using var work = NewWork(true, _stop.Token);
            work.How = SentHow.AtOnce;
            work.Waiting = Lost;
            work.Finished = task =>
            {
                lock (_lock) Sending--;
                if (task.IsDone) Last = (task.Row.PathHere, DateTime.Now);
                Changed?.Invoke();
            };
            work.Run(tasks);
            ServerProblem = null;
        }
        catch (ServerException ex) { Failed(ex); }
        finally
        {
            (Sending, IsLost) = (0, false);
            _working.Release();
        }
        lock (_lock)
            foreach (var t in tasks)
                if (t.IsDone) { if (!_events.ContainsKey(t.Row.Key)) _touched.Remove(t.Row.Key); }
                else if (t.Problem is WebStopException { Why: WebStop.ChangedHere or WebStop.IsGone }) _events[t.Row.Key] = DateTime.UtcNow;
                else if (t.Problem is WebStopException { Why: WebStop.NoSwap }) Pause = WebPause.NoSwap;
                else if (t.Problem is not (null or WebStopException { Why: WebStop.ChangedThere })) _held[t.Row.Key] = (t.Problem is WebStopException { Why: WebStop.TooLarge } ? WebHold.NoCopy : WebHold.Failed, t.Row.Here);
        // Without the server every look would end the same way
        if (ServerProblem == null) Kick(); else Changed?.Invoke();
    }
}
