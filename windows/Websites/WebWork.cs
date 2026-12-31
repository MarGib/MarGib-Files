using System.IO;
using System.Security.Cryptography;
using MarGibFiles.Servers;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Websites;

/// <summary>Why a file has to wait for the user. Nothing was changed then.</summary>
public enum WebStop { ChangedThere, ChangedHere, TooLarge, NoSwap, IsLink, BadName, IsGone }

public sealed class WebStopException : IOException
{
    public WebStopException(WebStop why) : base(why.ToString()) => Why = why;
    public WebStop Why { get; }
}

public enum WebDeed { Send, Fetch, DeleteThere, DeleteHere, PutBack }

/// <summary>One file and what is to be done with it.</summary>
public sealed class WebTask
{
    public WebTask(WebDeed deed, WebRow row) => (Deed, Row) = (deed, row);

    public readonly WebDeed Deed;

    /// <summary>How both sides looked when the user decided. Whatever is different now stops the file.</summary>
    public readonly WebRow Row;

    /// <summary>The version that is put back.</summary>
    public string? Sum;

    /// <summary>The user knows that no earlier version of this large file will stay.</summary>
    public bool WithoutCopy;
    public Exception? Problem;
    public bool IsDone;

    /// <summary>Done, but the rights of the file may be others now.</summary>
    public bool HasOtherRights;
    public long Size => Deed == WebDeed.Fetch ? Row.There?.Size ?? 0 : Deed == WebDeed.Send ? Row.Here?.Size ?? 0 : 0;
}

/// <summary>
/// Carries files of a website to the server and back. A file is replaced only when it is still the one that was seen, when its
/// earlier version is kept on this computer, and when the new one has arrived whole. After a lost connection each file begins
/// with that question again.
/// </summary>
public sealed class WebWork : IDisposable
{
    public const long MostWithCopy = 20 << 20;
    private const long Large = 5 << 20;
    private const int NewFile = 0x1A4, NewFolder = 0x1ED; // 644 and 755

    /// <summary>Seconds before each further attempt; the last one repeats.</summary>
    public static int[] Waits = { 2, 5, 15, 30, 60 };

    private readonly Website _site;
    private readonly WebBooks _books;
    private readonly Func<CancellationToken, IWebsiteFiles> _connect;
    private readonly Action<IWebsiteFiles> _release;
    private readonly CancellationToken _cancel;
    private readonly HashSet<string> _folders = new(StringComparer.Ordinal);
    private readonly object _line = new();
    private readonly long _group = DateTime.UtcNow.Ticks;
    private IWebsiteFiles? _files;

    public WebWork(Website site, WebBooks books, Func<CancellationToken, IWebsiteFiles> connect, Action<IWebsiteFiles> release, CancellationToken cancel) => (_site, _books, _connect, _release, _cancel) = (site, books, connect, release, cancel);

    /// <summary>The connection was lost and is made again; null when it works.</summary>
    public Action<Exception?>? Waiting;

    /// <summary>More bytes of files; below zero when some of them have to go again.</summary>
    public Action<long>? Moved;
    public Action<WebTask>? Finished;
    public SentHow How = SentHow.ByHand;

    // ── Connection ──

    private IWebsiteFiles Files
    {
        get
        {
            lock (_line)
            {
                if (_files is { IsAlive: true }) return _files;
                Drop();
                return _files = _connect(_cancel);
            }
        }
    }

    private void Drop()
    {
        if (_files != null) _release(_files);
        _files = null;
    }

    public void Dispose() { lock (_line) Drop(); }

    /// <summary>Does it from its beginning until the connection holds. A refused login is never repeated, because servers lock such addresses out.</summary>
    public T Do<T>(Func<IWebsiteFiles, T> work)
    {
        for (int attempt = 0; ; attempt++)
        {
            _cancel.ThrowIfCancellationRequested();
            IWebsiteFiles? files = null;
            try
            {
                files = Files;
                T done = work(files);
                if (attempt > 0) Waiting?.Invoke(null);
                return done;
            }
            catch (ServerException ex) when (ex.Trouble is ServerTrouble.Lost or ServerTrouble.NoAnswer)
            {
                _cancel.ThrowIfCancellationRequested();
                lock (_line) if (ReferenceEquals(files, _files)) Drop();
                Waiting?.Invoke(ex);
                _cancel.WaitHandle.WaitOne(TimeSpan.FromSeconds(Waits[Math.Min(attempt, Waits.Length - 1)]));
            }
        }
    }

    public WebListing Look(Action<int> found) => Do(f => WebCompare.LookThere(_site, f, found, _cancel));

    /// <summary>Removes what an interrupted run of the program has left on the server, and only what is in its own notes.</summary>
    public void Clean()
    {
        foreach (string part in _books.TakeBegun())
            try
            {
                Do(f => { f.DeleteFile(part); return true; });
                _books.End(part);
            }
            catch (ServerException ex) when (ex.Trouble == ServerTrouble.Missing) { _books.End(part); }
            catch (ServerException ex) when (!ex.EndsAll) { } // the next time
    }

    // ── Many files ──

    /// <summary>What a page needs goes before the page.</summary>
    public static int TurnOf(string path)
    {
        string name = WebNames.NameOf(path).ToLowerInvariant(), end = name.LastIndexOf('.') is >= 0 and var dot ? name.Substring(dot) : "";
        return end is ".html" or ".htm" or ".xhtml" or ".php" or ".phtml" || name == ".htaccess" ? 2 : end is ".css" or ".js" or ".mjs" or ".map" ? 1 : 0;
    }

    /// <summary>Does all of it. A file that cannot go says why in its task, and the others go on.</summary>
    /// <exception cref="ServerException">The server lets nobody in any more.</exception>
    public void Run(IEnumerable<WebTask> tasks)
    {
        int hands = Do(f => f is FtpFiles ? 1 : 4);
        // Deleting comes last: a page may still name the file before it is replaced
        foreach (var turn in tasks.GroupBy(t => t.Deed is WebDeed.DeleteThere or WebDeed.DeleteHere ? 3 : TurnOf(t.Row.Key)).OrderBy(g => g.Key))
        {
            var left = new System.Collections.Concurrent.ConcurrentQueue<WebTask>(turn);
            Exception? end = null;
            void Work()
            {
                while (Volatile.Read(ref end) == null && left.TryDequeue(out var task))
                    try
                    {
                        task.Problem = null;
                        One(task);
                        task.IsDone = true;
                        Finished?.Invoke(task);
                    }
                    catch (Exception ex) when (ex is not OperationCanceledException && ex is not ServerException { EndsAll: true } && ex is IOException or UnauthorizedAccessException or NotSupportedException or ArgumentException)
                    {
                        if (ex is not WebStopException) ProblemLog.Error("copy", ex, task.Row.PathHere);
                        task.Problem = ex;
                        Finished?.Invoke(task);
                    }
                    catch (Exception ex) { Interlocked.CompareExchange(ref end, ex, null); }
            }
            Task.WaitAll(Enumerable.Range(0, Math.Min(hands, left.Count)).Select(_ => Task.Factory.StartNew(Work, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default)).ToArray());
            if (end != null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(end).Throw();
        }
    }

    private void One(WebTask task)
    {
        switch (task.Deed)
        {
            case WebDeed.Send: Send(task, _site.PathHere(task.Row.PathHere)); break;
            case WebDeed.PutBack: Send(task, null); break;
            case WebDeed.Fetch: Fetch(task); break;
            case WebDeed.DeleteThere: DeleteThere(task); break;
            case WebDeed.DeleteHere: DeleteHere(task); break;
        }
    }

    // ── One file ──

    private static bool IsSame(There? a, There? b) => a is { } x ? b is { } y && x.IsSame(y) : b == null;

    private There? CheckThere(IWebsiteFiles f, WebTask task)
    {
        var entry = f.LookExactly(_site.PathThere(task.Row.PathThere), _cancel);
        if (entry is { IsLink: true }) throw new WebStopException(WebStop.IsLink);
        if (entry is { IsFolder: true }) throw new WebStopException(WebStop.ChangedThere);
        var its = entry == null ? default(There?) : There.Of(entry);
        if (IsSame(its, task.Row.There)) return its;
        _books.Theirs?.Set(task.Row.Key, task.Row.PathThere, its); // from now on everybody sees it
        throw new WebStopException(WebStop.ChangedThere);
    }

    private static (long Size, DateTime Time)? LookHere(string path) => new FileInfo(SafeCopy.Long(path)) is { Exists: true } file ? (file.Length, file.LastWriteTimeUtc) : null;

    /// <summary>The sum of what stands on the server now, whose content is on this computer afterwards. Null when nothing does.</summary>
    private string? Keep(IWebsiteFiles f, WebTask task, There? its)
    {
        if (its is not { } there) return null;
        if (_books.Find(task.Row.Key) is { } last && there.IsSame(last.There) && _books.Has(last.Sum)) return last.Sum;
        if (task.WithoutCopy) return null;
        if (there.Size > MostWithCopy) throw new WebStopException(WebStop.TooLarge);
        string file = _books.NewVersion(), sum;
        try
        {
            using (var sha = SHA256.Create())
            {
                using (var to = new FileStream(file, FileMode.CreateNew, FileAccess.Write))
                using (var both = new CryptoStream(to, sha, CryptoStreamMode.Write))
                {
                    f.Read(_site.PathThere(task.Row.PathThere), 0, there.Size, both, _ => { }, _cancel);
                    both.FlushFinalBlock();
                    to.Flush(true);
                    if (to.Length != there.Size) throw new WebStopException(WebStop.ChangedThere);
                }
                sum = WebCompare.Hex(sha.Hash);
            }
            _books.Keep(file, sum);
            return sum;
        }
        finally { if (File.Exists(file)) File.Delete(file); }
    }

    private void MakeFolders(IWebsiteFiles f, string folder)
    {
        if (folder.Length == 0) return;
        lock (_folders)
        {
            if (_folders.Contains(folder)) return;
            string path = _site.PathThere(folder);
            if (f.LookExactly(path, _cancel) == null)
            {
                MakeFolders(f, WebNames.FolderOf(folder));
                try
                {
                    f.NewFolder(path);
                    f.SetRights(path, NewFolder);
                }
                catch (ServerException ex) when (!ex.EndsAll && f.LookExactly(path, _cancel) is { IsFolder: true }) { } // somebody was quicker
            }
            _folders.Add(folder);
            if (_books.Theirs is { } all) lock (all.Files) all.Folders[WebNames.KeyOf(folder)] = folder;
        }
    }

    /// <summary>Counts the sum of what goes by, once for each byte, and keeps short texts.</summary>
    private sealed class Passing : Stream
    {
        private readonly Stream _from;
        private readonly SHA256 _sha = SHA256.Create();
        private readonly MemoryStream? _text;
        private long _counted;

        public Passing(Stream from)
        {
            _from = from;
            if (from.Length <= WebBooks.Text) _text = new MemoryStream((int)from.Length);
        }

        /// <summary>The sum, and the content when it is a short text.</summary>
        public (string Sum, byte[]? Text) End()
        {
            _sha.TransformFinalBlock(Array.Empty<byte>(), 0, 0);
            var text = _text?.ToArray();
            return (WebCompare.Hex(_sha.Hash), text == null || Array.IndexOf(text, (byte)0) >= 0 ? null : text);
        }

        public override int Read(byte[] buffer, int offset, int count)
        {
            long at = _from.Position;
            int n = _from.Read(buffer, offset, count), known = (int)Math.Max(0, Math.Min(n, _counted - at));
            if (n > known)
            {
                _sha.TransformBlock(buffer, offset + known, n - known, null, 0);
                _text?.Write(buffer, offset + known, n - known);
                _counted = at + n;
            }
            return n;
        }

        public override long Position { get => _from.Position; set => _from.Position = value; }
        public override long Length => _from.Length;
        public override bool CanRead => true;
        public override bool CanSeek => true;
        public override bool CanWrite => false;
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => _from.Seek(offset, origin);
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        protected override void Dispose(bool isAll) { if (isAll) { _from.Dispose(); _sha.Dispose(); } }
    }

    /// <param name="path">Null for a version from the history.</param>
    private void Send(WebTask task, string? path)
    {
        var row = task.Row;
        string to = _site.PathThere(row.PathThere);
        (long Size, DateTime Time)? here = path == null ? null : LookHere(path) ?? throw new WebStopException(WebStop.IsGone);
        // Files go in a group. While this one waited for its turn, it may have been saved again, and then its rest begins anew
        bool isByItself = path != null && How == SentHow.AtOnce;
        if (isByItself && (here != row.Here || WebHost.IsBeingWritten(path!))) throw new WebStopException(WebStop.ChangedHere);
        if (path == null && !_books.Has(task.Sum)) throw new WebStopException(WebStop.IsGone);
        using var from = new Passing(path == null ? _books.Open(task.Sum!) : new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1 << 16, FileOptions.SequentialScan));
        long size = from.Length, sent = 0;
        string? part = null, before = null;
        bool isKept = false, isSwapping = false, isDirect = false;
        void Got(int n) { sent += n; Moved?.Invoke(n); }
        void CheckHere() { if (path != null && (LookHere(path) != here || here!.Value.Size != size || isByItself && WebHost.IsBeingWritten(path))) throw new WebStopException(WebStop.ChangedHere); }
        try
        {
            var there = Do(f =>
            {
                // The answer to the last step was lost: when the part is gone, it stands in its place
                if (isSwapping && f.LookExactly(part!, _cancel) == null && f.LookExactly(to, _cancel) is { } arrived && arrived.Size == size) return Record(f);
                isSwapping = false;
                var its = isDirect ? row.There : CheckThere(f, task); // half of it may be there, written by this program
                if (!isKept) { before = Keep(f, task, its); isKept = true; }
                int rights = its is { Rights: >= 0 } old ? old.Rights : f is FtpFiles ? -1 : NewFile;
                var time = path == null ? DateTime.Now : here!.Value.Time.ToLocalTime();
                if (its != null && _site.IsDirect) return Straight();
                if (its == null) MakeFolders(f, WebNames.FolderOf(row.PathThere));

                long at = part != null && size > Large ? Math.Max(0, Math.Min(sent, f.SizeOf(part))) : 0;
                if (part != null && at == 0) Remove(f, part);
                if (part == null || at == 0)
                {
                    part = _site.PathThere(WebNames.Join(WebNames.FolderOf(row.PathThere), $".mg-{Guid.NewGuid().ToString("N").Substring(0, 16)}.part"));
                    _books.Begin(part);
                }
                Moved?.Invoke(at - sent);
                from.Position = sent = at;
                try { f.Write(part, from, at, Got, _cancel); }
                catch (ServerException ex) when (its != null && ex.Trouble == ServerTrouble.Denied) { _books.End(part); part = null; throw new WebStopException(WebStop.NoSwap); }
                if (f.SizeOf(part) is >= 0 and var arrivedSize && arrivedSize != size || sent != size) throw new ServerException(ServerTrouble.Lost);
                CheckHere();
                task.HasOtherRights = !f.SetAbout(part, rights, time) && its != null;
                CheckThere(f, task); // a large file was on its way for long
                isSwapping = true;
                if (its == null)
                    try { f.Rename(part, to); }
                    catch (ServerException ex) when (ex.Trouble == ServerTrouble.Taken) { isSwapping = false; throw new WebStopException(WebStop.ChangedThere); }
                else if (!f.Replace(part, to)) { isSwapping = false; throw new WebStopException(WebStop.NoSwap); }
                return Record(f);

                There Straight()
                {
                    isDirect = true;
                    Moved?.Invoke(-sent);
                    from.Position = sent = 0;
                    f.WriteOver(to, from, Got, _cancel);
                    if (f.SizeOf(to) is >= 0 and var now && now != size || sent != size) throw new ServerException(ServerTrouble.Lost);
                    f.SetAbout(to, -1, time); // the rights are still those of the old file
                    return Record(f);
                }
            });
            if (part != null) _books.End(part);
            part = null;
            var (sum, text) = from.End();
            if (text != null && !_books.Has(sum))
            {
                string file = _books.NewVersion();
                File.WriteAllBytes(file, text);
                _books.Keep(file, sum);
            }
            _books.Remember(new Sent { PathHere = row.PathHere, PathThere = row.PathThere, Size = size, Time = here?.Time ?? new DateTime(0, DateTimeKind.Utc), Sum = sum, There = there, At = DateTime.UtcNow, IsBack = path == null });
            _books.Theirs?.Set(row.Key, row.PathThere, there);
            _books.Note(new SentEvent { Group = _group, At = DateTime.UtcNow, How = path == null ? SentHow.Back : How, Path = row.PathThere, Before = before, After = sum });
            if (isDirect) CheckHere(); // saved again meanwhile, so it has to go once more
        }
        catch
        {
            if (part != null) Tidy(part);
            throw;
        }

        There Record(IWebsiteFiles f) => f.LookExactly(to, _cancel) is { } e && e.Size == size ? There.Of(e) : throw new WebStopException(WebStop.ChangedThere);
    }

    private void Remove(IWebsiteFiles f, string part)
    {
        try { f.DeleteFile(part); _books.End(part); }
        catch (ServerException ex) when (ex.Trouble == ServerTrouble.Missing) { _books.End(part); }
        catch (ServerException ex) when (!ex.EndsAll) { } // the note stays, and it goes the next time
    }

    /// <summary>Only over a connection that still works. Otherwise the note stays for the next time.</summary>
    private void Tidy(string part)
    {
        IWebsiteFiles? files;
        lock (_line) files = _files is { IsAlive: true } ? _files : null;
        if (files == null) return;
        try { Remove(files, part); }
        catch (Exception ex) when (ex is IOException or OperationCanceledException or ObjectDisposedException) { }
    }

    /// <summary>The path here of something that is only on the server.</summary>
    /// <exception cref="WebStopException">Windows cannot have a file with such a name.</exception>
    private string PlaceHere(string inside)
    {
        if (inside.Split('/').Any(p => p.Length == 0 || p is "." or ".." || Phone.PhonePlace.SafeName(p) != p && Phone.PhonePlace.SafeName(p) != WebNames.KeyOf(p))) throw new WebStopException(WebStop.BadName);
        return _site.PathHere(inside);
    }

    private void Fetch(WebTask task)
    {
        var row = task.Row;
        string to = PlaceHere(row.PathHere), folder = Path.GetDirectoryName(to)!, part = to + SafeCopy.PartSuffix;
        void CheckHere() { if (LookHere(to) != row.Here || Directory.Exists(SafeCopy.Long(to))) throw new WebStopException(WebStop.ChangedHere); }
        CheckHere();
        if (!Directory.Exists(SafeCopy.Long(_site.Here))) throw new IOException(T("The folder of the website is not there"));
        Directory.CreateDirectory(SafeCopy.Long(folder));
        try
        {
            string sum = "";
            var there = Do(f =>
            {
                var its = CheckThere(f, task) ?? throw new WebStopException(WebStop.ChangedThere);
                long got = 0;
                try
                {
                    using var sha = SHA256.Create();
                    using (var file = new FileStream(SafeCopy.Long(part), FileMode.Create, FileAccess.Write))
                    using (var both = new CryptoStream(file, sha, CryptoStreamMode.Write))
                    {
                        f.Read(_site.PathThere(row.PathThere), 0, its.Size, both, n => { got += n; Moved?.Invoke(n); }, _cancel);
                        both.FlushFinalBlock();
                        file.Flush(true);
                        if (file.Length != its.Size) throw new WebStopException(WebStop.ChangedThere);
                    }
                    sum = WebCompare.Hex(sha.Hash);
                }
                catch { Moved?.Invoke(-got); throw; }
                CheckThere(f, task);
                return its;
            });
            if (there.Shown > new DateTime(1980, 1, 1)) File.SetLastWriteTime(SafeCopy.Long(part), there.Shown);
            CheckHere();
            Discard(to);
            SafeCopy.Rename(part, to);
            if (there.Size <= WebBooks.Text && !_books.Has(sum) && File.ReadAllBytes(SafeCopy.Long(to)) is var bytes && Array.IndexOf(bytes, (byte)0) < 0)
            {
                string file = _books.NewVersion();
                File.WriteAllBytes(file, bytes);
                _books.Keep(file, sum);
            }
            _books.Remember(new Sent { PathHere = row.PathHere, PathThere = row.PathThere, Size = there.Size, Time = LookHere(to)?.Time ?? default, Sum = sum, There = there, At = DateTime.UtcNow });
        }
        finally { try { File.Delete(SafeCopy.Long(part)); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } }
    }

    /// <summary>To the Recycle Bin, and where the disk has none, to the folder with replaced files.</summary>
    private static void Discard(string path)
    {
        if (!File.Exists(SafeCopy.Long(path)) || SafeCopy.MoveToRecycleBin(path)) return;
        string folder = Path.Combine(ServerFolders.Replaced, DateTime.Now.ToString("yyyy-MM-dd HH-mm-ss"));
        Directory.CreateDirectory(folder);
        File.Copy(SafeCopy.Long(path), SafeCopy.Long(TransferService.FreeName(Path.Combine(folder, Path.GetFileName(path)))));
        File.Delete(SafeCopy.Long(path));
    }

    private void DeleteHere(WebTask task)
    {
        string path = PlaceHere(task.Row.PathHere);
        Do(f => CheckThere(f, task));
        if (LookHere(path) != task.Row.Here) throw new WebStopException(WebStop.ChangedHere);
        Discard(path);
        _books.Forget(task.Row.Key);
    }

    private void DeleteThere(WebTask task)
    {
        string path = _site.PathThere(task.Row.PathThere);
        if (LookHere(_site.PathHere(task.Row.PathHere)) != task.Row.Here) throw new WebStopException(WebStop.ChangedHere);
        string? before = null;
        bool isDeleting = false;
        Do(f =>
        {
            if (isDeleting && f.LookExactly(path, _cancel) == null) return true;
            isDeleting = false;
            before = Keep(f, task, CheckThere(f, task) ?? throw new WebStopException(WebStop.ChangedThere));
            isDeleting = true;
            f.DeleteFile(path);
            return true;
        });
        _books.Forget(task.Row.Key);
        _books.Theirs?.Set(task.Row.Key, task.Row.PathThere, null);
        _books.Note(new SentEvent { Group = _group, At = DateTime.UtcNow, How = SentHow.Deleted, Path = task.Row.PathThere, Before = before });
    }
}
