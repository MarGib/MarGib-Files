using System.ComponentModel;
using System.IO;
using System.Security.Cryptography;
using MarGibFiles.Servers;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Websites;

/// <summary>What became of a file since it was last sent.</summary>
public enum WebState { Same, New, Changed, DeletedHere, Newer, OnlyThere, Both, DeletedHereChangedThere, DeletedThere, DeletedThereChangedHere, Differs, Unchecked }

/// <summary>Where a file would go: to the server, from it, or nowhere before the user has decided.</summary>
public enum WebWay { None, Up, Down, Both }

/// <summary>A file of a website that is not the same on both sides.</summary>
public sealed class WebRow
{
    public string Key = "", PathHere = "", PathThere = "";
    public (long Size, DateTime Time)? Here;
    public There? There;
    public WebState State;

    public WebWay Way => WayOf(State);

    /// <summary>Goes with "Send", but nothing is deleted without another question.</summary>
    public bool IsToSend => State is WebState.New or WebState.Changed;

    public static WebWay WayOf(WebState state) => state switch
    {
        WebState.New or WebState.Changed or WebState.DeletedHere => WebWay.Up,
        WebState.Newer => WebWay.Down,
        WebState.Same or WebState.OnlyThere => WebWay.None,
        _ => WebWay.Both
    };
}

/// <summary>All differences between the two folders of a website at one moment.</summary>
public sealed class WebSurvey
{
    public readonly List<WebRow> Rows = new();
    public readonly List<string> Skipped = new(), Closed = new();
    public int Same;

    /// <summary>When the server was read, in UTC; <see cref="DateTime.MinValue"/> when it was not in this run of the program.</summary>
    public DateTime CheckedAt;

    public int Count(WebWay way) => Rows.Count(r => r.Way == way);
    public int ToSend => Rows.Count(r => r.IsToSend);

    /// <summary>For the names in one folder: a folder has the sign of what is in it, and a decision comes before all else.</summary>
    public Dictionary<string, WebWay> WaysIn(string folder, bool isThere)
    {
        var ways = new Dictionary<string, WebWay>(isThere ? StringComparer.Ordinal : StringComparer.OrdinalIgnoreCase);
        string start = folder.Length == 0 ? "" : folder + "/";
        foreach (var row in Rows)
        {
            string path = isThere ? row.PathThere : row.PathHere;
            if (row.Way == WebWay.None || !path.StartsWith(start, ways.Comparer == StringComparer.Ordinal ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase)) continue;
            int end = path.IndexOf('/', start.Length);
            string name = end < 0 ? path.Substring(start.Length) : path.Substring(start.Length, end - start.Length);
            if (!ways.TryGetValue(name, out var way) || row.Way == WebWay.Both || row.Way == WebWay.Up && way == WebWay.Down) ways[name] = row.Way;
        }
        return ways;
    }
}

public static class WebCompare
{
    private const int HandsOfSftp = 8;

    public static string SumOf(string file, CancellationToken cancel = default)
    {
        using var sha = SHA256.Create();
        // Another program may be writing it or may want to delete it meanwhile
        using var from = new FileStream(SafeCopy.Long(file), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1 << 16, FileOptions.SequentialScan);
        var part = new byte[1 << 16];
        for (int n; (n = from.Read(part, 0, part.Length)) > 0;)
        {
            cancel.ThrowIfCancellationRequested();
            sha.TransformBlock(part, 0, n, null, 0);
        }
        sha.TransformFinalBlock(part, 0, 0);
        return Hex(sha.Hash);
    }

    public static string Hex(byte[] bytes) => BitConverter.ToString(bytes).Replace("-", "").ToLowerInvariant();

    // ── Here ──

    private sealed class Mine
    {
        public readonly Dictionary<string, (string Path, long Size, DateTime Time)> Files = new(StringComparer.Ordinal);
        public readonly List<string> Skipped = new(), Closed = new();
    }

    /// <exception cref="IOException">The folder is not there. Then nothing in it was deleted either.</exception>
    private static Mine LookHere(Website site, CancellationToken cancel)
    {
        if (!Directory.Exists(SafeCopy.Long(site.Here))) throw new IOException(T("The folder of the website is not there"));
        var mine = new Mine();
        var left = new Stack<string>();
        left.Push("");
        while (left.Count > 0)
        {
            cancel.ThrowIfCancellationRequested();
            string folder = left.Pop();
            List<DirectoryEntry> entries;
            try { entries = DirectoryReader.Read(site.PathHere(folder)); }
            catch (Win32Exception) when (folder.Length > 0) { if (Directory.Exists(SafeCopy.Long(site.PathHere(folder)))) mine.Closed.Add(folder); continue; }
            catch (Win32Exception ex) { throw new IOException(ex.Message, ex); }
            foreach (var e in entries)
            {
                string path = WebNames.Join(folder, e.Name);
                if (site.Skip.Has(path)) mine.Skipped.Add(path);
                else if (e.IsLink && e.IsDirectory) mine.Closed.Add(path);
                else if (e.IsDirectory) left.Push(path);
                else mine.Files[WebNames.KeyOf(path)] = (path, e.Size, e.Modified.ToUniversalTime());
            }
        }
        return mine;
    }

    // ── There ──

    /// <summary>Reads the whole folder on the server. Links are not followed.</summary>
    /// <param name="found">Gets the number of files so far.</param>
    public static WebListing LookThere(Website site, IWebsiteFiles files, Action<int> found, CancellationToken cancel)
    {
        var all = new WebListing();
        var left = new Queue<string>();
        left.Enqueue("");
        int busy = 0;
        Exception? end = null;
        bool isSftp = files is not FtpFiles;
        void Work()
        {
            while (true)
            {
                string folder;
                lock (left)
                {
                    while (left.Count == 0 && busy > 0 && end == null) Monitor.Wait(left);
                    if (end != null || left.Count == 0) return;
                    folder = left.Dequeue();
                    busy++;
                }
                List<ServerEntry>? entries = null;
                Exception? why = null;
                try
                {
                    cancel.ThrowIfCancellationRequested();
                    // Some of these servers show a link to a folder as a plain folder, and it could lead round in a circle
                    if (isSftp || folder.Length == 0 || IsItself(site.PathThere(folder))) entries = files.ListExactly(site.PathThere(folder), cancel);
                }
                catch (ServerException ex) when (folder.Length > 0 && !ex.EndsAll) { }
                catch (Exception ex) { why = ex; }
                lock (left)
                {
                    busy--;
                    if (why != null) end ??= why;
                    else if (entries == null) all.Closed.Add(folder);
                    else foreach (var e in entries) Put(folder, e);
                    found(all.Files.Count);
                    Monitor.PulseAll(left);
                }
            }
        }
        bool IsItself(string path)
        {
            try { return files.IsItself(path, cancel); }
            catch (ServerException ex) when (ex.Trouble == ServerTrouble.Unsupported) { return true; }
        }
        void Put(string folder, ServerEntry e)
        {
            string path = WebNames.Join(folder, e.Name), key = WebNames.KeyOf(path);
            if (site.Skip.Has(path)) all.Skipped.Add(path);
            else if (e.IsLink) all.Closed.Add(path);
            else if (e.IsFolder) { all.Folders[key] = path; left.Enqueue(path); }
            else all.Files[key] = (path, There.Of(e));
        }
        var hands = Enumerable.Range(0, isSftp ? HandsOfSftp : 1).Select(_ => Task.Factory.StartNew(Work, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default)).ToArray();
        Task.WaitAll(hands);
        if (end != null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(end).Throw();
        all.At = DateTime.UtcNow;
        return all;
    }

    // ── Both ──

    public static WebSurvey Survey(Website site, WebBooks books, WebListing theirs, CancellationToken cancel = default)
    {
        var mine = LookHere(site, cancel);
        var sent = books.AllSent;
        if (mine.Files.Count == 0 && sent.Count > 0) throw new IOException(T("The folder of the website is empty. Is its disk connected?"));
        Dictionary<string, (string Path, There There)> there;
        lock (theirs.Files) there = new(theirs.Files, StringComparer.Ordinal);
        var survey = new WebSurvey { CheckedAt = theirs.At };
        survey.Skipped.AddRange(mine.Skipped.Concat(theirs.Skipped).Distinct(StringComparer.Ordinal).OrderBy(p => p, StringComparer.OrdinalIgnoreCase));
        survey.Closed.AddRange(mine.Closed.Concat(theirs.Closed).Distinct(StringComparer.Ordinal));
        // Of what lies in a folder that nobody could look into nothing is known, so nothing is said
        var closed = new HashSet<string>(survey.Closed.Select(WebNames.KeyOf), StringComparer.OrdinalIgnoreCase);
        bool IsClosed(string key)
        {
            if (closed.Count == 0) return false;
            for (string at = key; at.Length > 0; at = WebNames.FolderOf(at)) if (closed.Contains(at)) return true;
            return false;
        }
        var refreshed = new List<Sent>();
        foreach (string key in new HashSet<string>(mine.Files.Keys.Concat(there.Keys).Concat(sent.Keys), StringComparer.Ordinal))
        {
            cancel.ThrowIfCancellationRequested();
            if (IsClosed(key)) continue;
            var here = mine.Files.TryGetValue(key, out var m) ? m : default((string Path, long Size, DateTime Time)?);
            var its = there.TryGetValue(key, out var t) ? t : default((string Path, There There)?);
            var last = sent.TryGetValue(key, out var s) ? s : null;
            if (last != null && site.Skip.HasWithin(last.PathHere)) continue; // since then it was left out
            var state = StateOf(here, its?.There, last);
            if (state == null) { books.Forget(key); continue; }
            if (state == WebState.Same) { survey.Same++; continue; }
            survey.Rows.Add(new WebRow
            {
                Key = key, State = state.Value, Here = here is { } h ? (h.Size, h.Time) : null, There = its?.There,
                PathHere = here?.Path ?? last?.PathHere ?? its!.Value.Path, PathThere = its?.Path ?? last?.PathThere ?? theirs.PlaceFor(here!.Value.Path)
            });
        }
        if (refreshed.Count > 0) books.Remember(refreshed);
        survey.Rows.Sort((a, b) => StringComparer.CurrentCultureIgnoreCase.Compare(a.Key, b.Key));
        return survey;

        WebState? StateOf((string Path, long Size, DateTime Time)? here, There? its, Sent? last)
        {
            if (last == null) return here == null ? WebState.OnlyThere : its == null ? WebState.New : here.Value.Size == its.Value.Size ? WebState.Unchecked : WebState.Differs;
            if (here == null && its == null) return null;
            bool isMine = here is { } h && IsChanged(h, last), isTheirs = its is { } i && !i.IsSame(last.There);
            if (here == null) return isTheirs ? WebState.DeletedHereChangedThere : WebState.DeletedHere;
            if (its == null) return isMine ? WebState.DeletedThereChangedHere : WebState.DeletedThere;
            return isMine ? isTheirs ? WebState.Both : WebState.Changed : isTheirs ? WebState.Newer : WebState.Same;
        }

        // Only the content decides: Git and copying often give a file another time
        bool IsChanged((string Path, long Size, DateTime Time) here, Sent last)
        {
            if (here.Size == last.Size && here.Time == last.Time) return false;
            if (here.Size != last.Size) return true;
            string sum;
            try { sum = SumOf(site.PathHere(here.Path), cancel); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return true; }
            if (sum != last.Sum) return true;
            refreshed.Add(new Sent { PathHere = here.Path, PathThere = last.PathThere, Size = here.Size, Time = here.Time, Sum = sum, There = last.There, At = last.At });
            return false;
        }
    }

    /// <summary>Files of the same size about which nothing is known: how many of them are small, and their size.</summary>
    public static (int Count, long Size) SmallUnchecked(WebSurvey survey)
    {
        var small = survey.Rows.Where(IsSmall).ToList();
        return (small.Count, small.Sum(r => r.There!.Value.Size));
    }

    public static bool IsSmall(WebRow row) => row.State == WebState.Unchecked && row.There!.Value.Size <= WebBooks.Text;

    /// <summary>Fetches files whose sizes are the same and compares what is in them. Equal ones leave the list.</summary>
    public static void CheckContents(Website site, WebBooks books, WebSurvey survey, IWebsiteFiles files, Func<WebRow, bool> which, Action<double> percent, CancellationToken cancel)
    {
        var rows = new System.Collections.Concurrent.ConcurrentQueue<WebRow>(survey.Rows.Where(r => r.State == WebState.Unchecked && which(r)));
        long all = Math.Max(1, rows.Sum(r => r.There!.Value.Size)), done = 0;
        var same = new List<Sent>();
        Exception? end = null;
        void Work()
        {
            while (Volatile.Read(ref end) == null && rows.TryDequeue(out var row))
                try
                {
                    cancel.ThrowIfCancellationRequested();
                    string sum;
                    using (var sha = SHA256.Create())
                    {
                        using (var to = new CryptoStream(Stream.Null, sha, CryptoStreamMode.Write))
                            files.Read(site.PathThere(row.PathThere), 0, row.There!.Value.Size, to, n => percent(Interlocked.Add(ref done, n) * 100.0 / all), cancel);
                        sum = Hex(sha.Hash);
                    }
                    if (sum != SumOf(site.PathHere(row.PathHere), cancel)) { row.State = WebState.Differs; continue; }
                    row.State = WebState.Same;
                    lock (same) same.Add(new Sent { PathHere = row.PathHere, PathThere = row.PathThere, Size = row.Here!.Value.Size, Time = row.Here.Value.Time, Sum = sum, There = row.There.Value, At = DateTime.UtcNow });
                }
                catch (ServerException ex) when (!ex.EndsAll) { } // one file that nobody may read stays unchecked
                catch (Exception ex) when (ex is UnauthorizedAccessException or IOException and not ServerException) { }
                catch (Exception ex) { Interlocked.CompareExchange(ref end, ex, null); }
        }
        Task.WaitAll(Enumerable.Range(0, files is FtpFiles ? 1 : HandsOfSftp).Select(_ => Task.Factory.StartNew(Work, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default)).ToArray());
        books.Remember(same);
        survey.Same += survey.Rows.RemoveAll(r => r.State == WebState.Same);
        if (end != null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(end).Throw();
    }
}
