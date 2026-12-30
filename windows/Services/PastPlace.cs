using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using MarGibFiles.Git;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using MarGibFiles.Servers;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>
/// A folder of a repository as it was at a commit. It is read in the same way as a server, so looking, searching, sums and
/// copying need nothing of their own; what would change something says that the past can only be read.
/// </summary>
public sealed class PastPlace : ServerPlace
{
    private readonly GitPast _past;
    private readonly GitFiles _files;

    private PastPlace(GitPast past, GitFiles files) : base(past.Key, new Server(new RemoteSite { Protocol = "SFTP", Name = past.Label, Host = past.Root }, null, _ => files.Another())) => (_past, _files) = (past, files);

    /// <summary>The last ones, because each remembers all names of its version.</summary>
    private static readonly List<PastPlace> Known = new();

    public static PastPlace? Of(string path)
    {
        if (GitPast.From(path) is not { } past) return null;
        lock (Known)
        {
            var place = Known.Find(p => p._past.Key == past.Key) ?? new PastPlace(past, new GitFiles(past));
            Known.Remove(place);
            Known.Insert(0, place);
            if (Known.Count > 6) Known.RemoveAt(6);
            return place;
        }
    }

    public GitPast Past => _past;
    public static string ReadOnly => T("A version from the past can only be read.");
    public override bool IsServer => false;
    public override string? Refusal => ReadOnly;

    /// <summary>The same folder on the disk, now.</summary>
    public string Now(string path) => Path.Combine(_past.Root, GitPast.Inside(path).Replace('/', '\\')).TrimEnd('\\') is var now && now.EndsWith(":", StringComparison.Ordinal) ? now + "\\" : now;

    /// <summary>The nearest folder on the disk when the version or its repository is gone, as after a tidying up; null while it can be read.</summary>
    public override string? Instead(string path)
    {
        if (!_files.IsGone) return null;
        string? now = Now(path);
        while (now != null && !Directory.Exists(now)) now = Path.GetDirectoryName(now);
        return now;
    }

    public override string Title => $"{NameOfRoot} @ {_past.Label}";
    private string NameOfRoot => Path.GetFileName(_past.Root.TrimEnd('\\')) is { Length: > 0 } name ? name : _past.Root;
    public override string Badge => _past.Id.Substring(0, 7);
    public override string Footer(string path) => _files.Date is { } date ? $"{T("Read only")}, {date:d}" : "";

    public override async Task<(List<FileEntryItem> Items, string Message)> ListAsync(string path, Action<int> found, CancellationToken cancel)
    {
        var up = new List<FileEntryItem>();
        if (Above(path) is { } above) up.Add(new FileEntryItem { Name = "..", FullPath = above.Path, IsRemote = true, IsDirectory = true, IsParentEntry = true });
        try
        {
            await GitService.FindProgramAsync(); // a tab from the last time comes before anything else has asked for Git
            string inside = "/" + GitPast.Inside(path);
            up.AddRange((await Task.Run(() => _files.List(inside, cancel), cancel)).Select(e => ItemOf(inside, e)));
            return (up, "");
        }
        catch (OperationCanceledException) { return (up, ""); }
        catch (GitException ex) { return (up, SayOf(ex)); }
        catch (IOException ex) { return (up, ex.Message); }
    }

    private string SayOf(GitException ex) => GitPlace.Find(_past.Root) is { } place ? GitService.TextOf(GitService.StateOf(place), ex) : ex.Message;

    // ── Looking ──

    public override string? AskBeforeFetching(FileEntryItem item) => null;

    /// <summary>What was looked at. A file has the name of its content, so an old one is never taken for another.</summary>
    private static string Looked => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "past");

    public static void ClearLooked() => ServerFolders.Remove(Looked);

    public override Task<List<(FileEntryItem Item, string? File, string? WhyNot)>> FetchAsync(IReadOnlyList<FileEntryItem> items, Action<long, long> progress, CancellationToken cancel) => Task.Run(() =>
    {
        var answers = new List<(FileEntryItem, string?, string?)>();
        foreach (var item in items)
            try { answers.Add((item, Fetch(item, progress, cancel), null)); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or GitException) { answers.Add((item, null, ex is GitException g ? SayOf(g) : Server.Say(ex))); }
        return answers;
    }, cancel);

    /// <summary>Where the files that were looked at come from. One content can stand in several versions; the last one counts.</summary>
    private static readonly System.Collections.Concurrent.ConcurrentDictionary<string, string> Origins = new(StringComparer.OrdinalIgnoreCase);
    public static string? OriginOf(string file) => Origins.TryGetValue(file, out string? path) ? path : null;

    private string Fetch(FileEntryItem item, Action<long, long> progress, CancellationToken cancel)
    {
        string inside = Inside(item.FullPath);
        string folder = Path.Combine(Looked, _files.MarkOf(inside)), file = Path.Combine(folder, PhonePlace.SafeName(item.Name));
        Origins[file] = item.FullPath;
        if (File.Exists(file)) return file;
        Directory.CreateDirectory(folder);
        string part = file + "." + Guid.NewGuid().ToString("N").Substring(0, 8) + SafeCopy.PartSuffix;
        long done = 0;
        try
        {
            using (var to = File.Create(part)) Server.Do(f => { to.SetLength(0); f.Read(inside, 0, item.SizeBytes, to, n => progress(done += n, item.SizeBytes), cancel); });
            File.Move(part, file);
        }
        catch (IOException) when (File.Exists(file)) { } // fetched twice at once
        finally { File.Delete(part); }
        return file;
    }

    // ── What cannot be done ──

    public override string? WhyNot(PlaceAction action, FileEntryItem? item = null) => action == PlaceAction.SearchText ? null : ReadOnly;
    protected override string TitleOfCopy(string what) => $"{T("Copy:").TrimEnd(':')}: {what}";
    public override Task<TransferJob?> SendAsync(Window owner, IReadOnlyList<FileEntryItem> items, string to, bool isMove, CopyWish? wish = null) => throw new IOException(ReadOnly);
    public override Task<bool> DeleteAsync(Window owner, IReadOnlyList<FileEntryItem> items) => throw new IOException(ReadOnly);
    public override Task NewFileAsync(string path, string name, byte[] content) => throw new IOException(ReadOnly);

    // ── Comparing ──

    /// <summary>Whether a file is still as it was, whatever its date is.</summary>
    public GitLikeness Compare(FileEntryItem then, FileEntryItem now, CancellationToken cancel)
    {
        if (Places.Of(now.FullPath) is PastPlace other) return _files.MarkOf(Inside(then.FullPath)) == other._files.MarkOf(other.Inside(now.FullPath)) ? GitLikeness.Same : GitLikeness.Different;
        return now.IsRemote ? GitLikeness.Different : _files.Compare(Inside(then.FullPath), now.FullPath, cancel);
    }
}

/// <summary>Reads a version of a repository in the way of a server.</summary>
internal sealed class GitFiles : IServerFiles
{
    /// <summary>After this many folders the rest is asked for at once.</summary>
    private const int FewFolders = 3;

    private readonly GitPast _past;
    private readonly All _all;
    private readonly object _reading = new();
    private GitContents? _contents;

    /// <summary>A program that waits for the next file keeps the folder of the repository from being renamed or deleted.</summary>
    private readonly System.Threading.Timer _idle;
    private const int Rest = 2000;

    /// <summary>What never changes, for all who read this version.</summary>
    private sealed class All
    {
        public readonly Dictionary<string, List<GitEntry>> Folders = new(StringComparer.Ordinal);
        public readonly Dictionary<string, GitEntry> Entries = new(StringComparer.Ordinal);
        public GitRepository? Repository;
        public GitCommit? Commit;
        public bool IsWhole;
    }

    public GitFiles(GitPast past) : this(past, new All()) { }
    private GitFiles(GitPast past, All all) => (_past, _all, _idle) = (past, all, new System.Threading.Timer(_ => LetGo()));

    /// <summary>Contents come one after another, so whoever copies gets a program of its own.</summary>
    public GitFiles Another() => new(_past, _all);

    /// <summary>The version was looked for and not found.</summary>
    public bool IsGone { get; private set; }

    public DateTime? Date => _all.Commit?.Date;
    public bool IsAlive => true;

    private GitRepository Repository()
    {
        lock (_all)
        {
            if (_all.Repository != null) return _all.Repository;
            if (GitService.Program is not { } program) throw new IOException(T("Git is not installed"));
            if (GitPlace.Find(_past.Root) is not { } place) throw Gone(T("The repository of this version is not there any more."));
            var repository = new GitRepository(place, program, GitService.Trusted);
            _all.Commit = repository.Commit(_past.Id) ?? throw Gone(T("This version is not in the repository any more."));
            IsGone = false;
            return _all.Repository = repository;
        }
    }

    private IOException Gone(string message)
    {
        IsGone = true;
        return new IOException(message);
    }

    private static string Bare(string path) => path.Trim('/');
    private static string FolderOf(string path) => path.LastIndexOf('/') is > 0 and var at ? path.Substring(0, at) : "";

    private List<GitEntry> In(string folder, CancellationToken cancel)
    {
        var repository = Repository();
        lock (_all)
        {
            if (_all.Folders.TryGetValue(folder, out var known)) return known;
            if (folder.Length > 0 && Entry(folder, cancel) is { IsSubmodule: true }) throw new IOException(T("This folder is a repository of its own, so its files are not in this version."));
            if (!_all.IsWhole && _all.Folders.Count >= FewFolders && repository.FilesAt(_past.Id, "", isDeep: true, cancel) is { } whole)
            {
                _all.Folders.Clear();
                _all.Folders[""] = new();
                foreach (var e in whole.Where(e => e.IsFolder && !e.IsSubmodule)) _all.Folders[e.Path] = new();
                foreach (var e in whole)
                {
                    _all.Entries[e.Path] = e;
                    if (_all.Folders.TryGetValue(FolderOf(e.Path), out var list)) list.Add(e);
                }
                _all.IsWhole = true;
                if (_all.Folders.TryGetValue(folder, out known)) return known;
            }
            var found = _all.IsWhole ? null : repository.FilesAt(_past.Id, folder, isDeep: false, cancel);
            if (found == null) throw new IOException(T("This folder was not in this version."));
            foreach (var e in found) _all.Entries[e.Path] = e;
            return _all.Folders[folder] = found;
        }
    }

    private GitEntry? Entry(string path, CancellationToken cancel = default)
    {
        string bare = Bare(path);
        if (bare.Length == 0) return null;
        In(FolderOf(bare), cancel);
        lock (_all) return _all.Entries.TryGetValue(bare, out var entry) ? entry : null;
    }

    private GitEntry File(string path, CancellationToken cancel = default) => Entry(path, cancel) is { IsFolder: false } file ? file : throw new ServerException(ServerTrouble.Missing);

    private ServerEntry Shown(GitEntry e) => new() { Name = e.Name, IsFolder = e.IsFolder, IsLink = e.IsLink, IsBroken = e.IsSubmodule, Size = e.Size, Modified = Date ?? DateTime.MinValue };

    /// <summary>The name of its content.</summary>
    public string MarkOf(string path) => File(path).Id;
    public GitLikeness Compare(string path, string file, CancellationToken cancel) => GitRepository.Compare(File(path, cancel), file, cancel);

    public string FullPath(string path, CancellationToken cancel = default) => "/" + Bare(path);
    public string RealPath(string path, CancellationToken cancel = default) => "/" + Bare(path);
    public string PlaceOf(string folder, CancellationToken cancel = default) => "/" + Bare(folder);
    public List<ServerEntry> List(string folder, CancellationToken cancel = default) => In(Bare(folder), cancel).ConvertAll(Shown);
    public ServerEntry? Look(string path, CancellationToken cancel = default) => Entry(path, cancel) is { } e ? Shown(e) : null;
    public long SizeOf(string path) => Entry(path) is { IsFolder: false } e ? e.Size : -1;
    public long FreeSpace(string folder) => -1;

    public void Read(string path, long from, long size, Stream to, Action<int> got, CancellationToken cancel)
    {
        var entry = File(path, cancel);
        long skip = from, left = Math.Min(size, entry.Size - from);
        bool isFirst = true, isWhole = from == 0 && size >= entry.Size;
        lock (_reading)
        {
            _idle.Change(Timeout.Infinite, Timeout.Infinite);
            try { ReadOne(); }
            finally { _idle.Change(Rest, Timeout.Infinite); }
        }

        void ReadOne()
        {
            if (_contents is { IsBroken: true }) { _contents.Dispose(); _contents = null; }
            _contents ??= Repository().Contents();
            bool isThere;
            try { isThere = _contents.Read(entry.Id, Took); }
            catch (EnoughException) { return; }
            if (!isThere) throw new IOException(T("This version is not in the repository any more."));

            void Took(byte[] bytes, int at, int count)
            {
                cancel.ThrowIfCancellationRequested();
                if (isFirst && entry.Size < 1024 && GitContents.IsLfs(bytes.Skip(at).Take(count).ToArray())) throw new IOException(T("The content is on the LFS server and not in the repository."));
                isFirst = false;
                int over = (int)Math.Min(skip, count);
                skip -= over;
                int part = (int)Math.Min(left, count - over);
                if (part > 0)
                {
                    to.Write(bytes, at + over, part);
                    left -= part;
                    got(part);
                }
                // The rest of a large file is not waited for, and the next one gets a new program
                else if (!isWhole && left == 0) throw new EnoughException();
            }
        }
    }

    private sealed class EnoughException : Exception { }

    private void LetGo() { lock (_reading) { _contents?.Dispose(); _contents = null; } }

    /// <summary>The next reading would begin anew.</summary>
    public void Dispose() => LetGo();

    private static ServerException No() => new(ServerTrouble.Denied);
    public void NewFolder(string path) => throw No();
    public void Rename(string from, string to) => throw No();
    public void DeleteFile(string path) => throw No();
    public void DeleteFolder(string path) => throw No();
    public void Write(string path, Stream from, long at, Action<int> sent, CancellationToken cancel) => throw No();
    public bool Replace(string from, string to) => throw No();
    public bool SetAbout(string path, int rights, DateTime modified) => throw No();
    public bool CopyInside(string from, string to, CancellationToken cancel) => throw No();
}
