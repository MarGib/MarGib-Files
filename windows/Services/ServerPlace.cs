using System.IO;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using System.Windows;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using MarGibFiles.Servers;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>What stays on this computer of files from servers.</summary>
public static class ServerFolders
{
    private static string Base => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "servers");

    /// <summary>Old versions of files that a server could not replace safely.</summary>
    public static string Replaced => Path.Combine(Base, "replaced");

    /// <summary>Files that are looked at, edited or open in another program.</summary>
    public static string Opened => Path.Combine(Base, "opened");

    /// <summary>Files that a tool works on now.</summary>
    public static string Tools => Path.Combine(Base, "tools");

    public static void Remove(string folder)
    {
        try
        {
            var all = new DirectoryInfo(SafeCopy.Long(folder));
            if (!all.Exists) return;
            // What was opened in another program only to be read is protected
            foreach (var f in all.GetFiles("*", SearchOption.AllDirectories)) if (f.IsReadOnly) f.IsReadOnly = false;
            all.Delete(true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } // in use; ClearOld comes back to it
    }

    /// <summary>Old versions stay for a month, and what a tool left when the program ended suddenly for a day.</summary>
    public static void ClearOld()
    {
        try { if (Directory.Exists(Tools)) foreach (var d in new DirectoryInfo(Tools).GetDirectories().Where(d => d.LastWriteTime < DateTime.Now.AddDays(-1))) Remove(d.FullName); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        try { if (Directory.Exists(Replaced)) foreach (var d in new DirectoryInfo(Replaced).GetDirectories().Where(d => d.LastWriteTime < DateTime.Now.AddDays(-30))) d.Delete(true); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }
}

/// <summary>The sums of one file, or why it has none.</summary>
public sealed class FileSum
{
    public FileSum(FileEntryItem item, string sha256, string md5, Exception? problem) => (Item, Sha256, Md5, Problem) = (item, sha256, md5, problem);
    public FileEntryItem Item { get; }
    public string Sha256 { get; }
    public string Md5 { get; }
    public Exception? Problem { get; }
}

/// <summary>A server in a panel. A path is "sftp://user@host/folder", the same text that other programs understand.</summary>
public class ServerPlace : IPlace
{
    private readonly string _id;
    private long _free = -1;

    /// <summary>After a refusal, or when the user gave up, only the user starts the next try, and not a refreshed panel.</summary>
    private string? _why;

    public ServerPlace(string id, Server server) => (_id, Server, Home) = (id, server, id + "/");

    public Server Server { get; }

    // ── Paths ──

    private static readonly Regex Address = new(@"^(sftp|ftps?)://(?:([^@/]*)@)?(\[[^\]/]+\]|[^:/]+)(?::(\d{1,5}))?(?=/|$)", RegexOptions.IgnoreCase | RegexOptions.Compiled);

    /// <summary>What a path says about its server, and null when it leads to something else.</summary>
    public static RemoteSite? SiteOf(string path)
    {
        if (path.IndexOf("://", StringComparison.Ordinal) is not (3 or 4) || Address.Match(path) is not { Success: true } m) return null;
        string protocol = m.Groups[1].Value.ToUpperInvariant(), host = m.Groups[3].Value.Trim('[', ']');
        // A name that begins with a dash would be an option of ssh
        if (host.StartsWith("-", StringComparison.Ordinal) || host.Any(char.IsWhiteSpace)) return null;
        int port = m.Groups[4].Success ? int.Parse(m.Groups[4].Value) : Server.PortOf(protocol);
        return port is < 1 or > 65535 ? null : new RemoteSite { Protocol = protocol, Name = host, Host = host, Port = port, Username = Uri.UnescapeDataString(m.Groups[2].Value), RemotePath = path.Substring(m.Length) };
    }

    public static bool IsPath(string path) => SiteOf(path) != null;

    public string PathOf(string inside) => _id + (inside.StartsWith("/", StringComparison.Ordinal) ? "" : "/") + inside;
    public string Inside(string path) => path.Length > _id.Length ? path.Substring(_id.Length) : "/";
    private static string Trim(string inside) => inside.Length > 1 ? inside.TrimEnd('/') is { Length: > 0 } text ? text : "/" : inside;

    /// <summary>The folder where the user has begun.</summary>
    public string Home { get; set; } = "";

    public virtual string Title => Server.Site.Name;
    public virtual string Badge => Server.Site.Protocol;

    public virtual IReadOnlyList<(string Name, string Path)> Parts(string path)
    {
        var parts = new List<(string, string)> { (Title, _id + "/") };
        string at = _id;
        foreach (string name in Inside(path).Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries)) parts.Add((name, at += "/" + name));
        return parts;
    }

    public virtual (string Path, string Select)? Above(string path)
    {
        string inside = Trim(Inside(path));
        if (inside == "/") return null;
        int at = inside.LastIndexOf('/');
        return (_id + (at == 0 ? "/" : inside.Substring(0, at)), inside.Substring(at + 1));
    }

    public virtual string Footer(string path) => Badge + (_free >= 0 ? " · " + T("Free {0}", FileEntryItem.FormatBytes(_free)) : "");

    /// <summary>Not a folder of the past or an archive, which are read in the same way.</summary>
    public virtual bool IsServer => true;

    /// <summary>Why nothing can be changed here; null on a real server, which decides by itself.</summary>
    public virtual string? Refusal => null;

    /// <summary>Where to go when the place is not there any more; null while it can be read.</summary>
    public virtual string? Instead(string path) => null;

    // ── Lists ──

    /// <summary>There is no connection, and the place does not try to get one by itself.</summary>
    public bool IsAway => _why != null;

    /// <summary>The user asks for it now, so the server may be asked for a login again.</summary>
    public void MayConnect() => _why = null;

    public void Disconnect()
    {
        Server.Disconnect();
        _why = T("Not connected. Refresh the panel to connect.");
    }

    public virtual async Task<(List<FileEntryItem> Items, string Message)> ListAsync(string path, Action<int> found, CancellationToken cancel)
    {
        if (_why != null) return (new(), _why);
        try
        {
            string inside = Trim(Inside(path));
            var entries = await Task.Run(() => Server.Do(f =>
            {
                var all = f.List(inside, cancel);
                _free = f.FreeSpace(inside);
                return all;
            }, cancel), cancel);
            var items = entries.ConvertAll(e => ItemOf(inside, e));
            if (Above(path) is { } above) items.Insert(0, new FileEntryItem { Name = "..", FullPath = above.Path, IsRemote = true, IsDirectory = true, IsParentEntry = true });
            return (items, "");
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested) { return (new(), ""); } // the panel shows something else already
        catch (Exception ex) when (ex is OperationCanceledException or IOException)
        {
            string why = Server.Say(ex);
            if (ex is ServerException { Trouble: ServerTrouble.Missing }) return (new(), T("This folder is no longer on the server."));
            if (ex is ServerException { EndsAll: false }) return (new(), why);
            return (new(), _why = (why.Length > 0 ? why + "\n\n" : "") + T("Not connected. Refresh the panel to connect."));
        }
    }

    public FileEntryItem ItemOf(string folder, ServerEntry e) => new()
    {
        Name = e.Name, FullPath = PathOf(folder.TrimEnd('/') + "/" + e.Name), IsRemote = true, IsDirectory = e.IsFolder, SizeBytes = e.IsFolder ? -1 : e.Size, Modified = e.Modified,
        IsHidden = e.Name.StartsWith(".", StringComparison.Ordinal), AttributesText = e.IsBroken ? "!" : e.IsLink ? "→" : "",
        Extension = e.IsFolder ? "" : Path.GetExtension(PhonePlace.SafeName(e.Name)).TrimStart('.').ToLowerInvariant(), Handle = e
    };

    /// <summary>For searching, sizes and comparing, which walk through folders of a disk in the same way.</summary>
    public static List<DirectoryEntry> Read(string path)
    {
        if (Places.Of(path) is not ServerPlace place) return new();
        try
        {
            return place.Server.Do(f => f.List(Trim(place.Inside(path)))).ConvertAll(e => new DirectoryEntry(e.Name,
                (e.IsFolder ? FileAttributes.Directory : 0) | (e.IsLink ? FileAttributes.ReparsePoint : 0) | (e.Name.StartsWith(".", StringComparison.Ordinal) ? FileAttributes.Hidden : 0),
                e.Size, e.Modified > DateTime.FromFileTime(0) ? e.Modified.ToFileTime() : 0));
        }
        catch (Exception ex) when (ex is IOException or OperationCanceledException) { throw new System.ComponentModel.Win32Exception(ex is ServerException { EndsAll: false } ? 0 : DirectoryReader.Gone, place.Server.Say(ex)); }
    }

    /// <summary>The same as <see cref="Read"/> gives, as a row of the list. That it is a link must not get lost, or deleting would enter it.</summary>
    public static FileEntryItem ItemOf(in DirectoryEntry e, string path)
    {
        var place = (ServerPlace)Places.Of(path)!;
        string inside = place.Inside(path);
        return place.ItemOf(inside.Substring(0, inside.LastIndexOf('/') + 1), new ServerEntry { Name = e.Name, Size = e.Size, Modified = e.Modified, IsFolder = e.IsDirectory, IsLink = e.IsLink });
    }

    public byte[] Bytes(string path, long most)
    {
        var to = new MemoryStream();
        Server.Do(f =>
        {
            to.SetLength(0);
            long size = f.SizeOf(Inside(path));
            if (size > most) throw new ServerException(ServerTrouble.Unsupported); // a link to something large
            f.Read(Inside(path), 0, Math.Max(0, size), to, _ => { }, default);
        });
        return to.ToArray();
    }

    /// <summary>A short text, such as a list of sums.</summary>
    public string Text(FileEntryItem item)
    {
        try
        {
            var all = Bytes(item.FullPath, 20 << 20);
            return TextFiles.Decode(all, all.Length).Text;
        }
        catch (ServerException ex) { throw new IOException(Server.Say(ex), ex); }
    }

    /// <summary>Reads whole files, but keeps nothing of them here. They come over a connection of their own, so the panel stays quick.</summary>
    public Task<List<FileSum>> SumsAsync(IReadOnlyList<FileEntryItem> items, TransferJob job) => Task.Run(() =>
    {
        var sums = new List<FileSum>();
        long all = Math.Max(1, items.Sum(i => Math.Max(0, i.SizeBytes))), done = 0;
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(job.Cts.Token, Server.Closing);
        using var turn = Server.WaitForCopy(() => job.DetailText = T("Waiting for the server…"), stop.Token);
        IServerFiles? files = null;
        try
        {
            foreach (var item in items)
            {
                job.DetailText = item.Name;
                for (int attempt = 1; ; attempt++)
                    try { sums.Add(SumOf(files ??= Server.ForCopying(stop.Token), item)); break; }
                    catch (ServerException ex) when (attempt == 1 && ex.Trouble is ServerTrouble.Lost or ServerTrouble.NoAnswer) { if (files != null) Server.Release(files); files = null; }
                    catch (ServerException ex) when (!ex.EndsAll) { sums.Add(new FileSum(item, "", "", new IOException(Server.Say(ex), ex))); break; }
            }
        }
        catch (ServerException ex) { throw new IOException(Server.Say(ex), ex); }
        finally { if (files != null) Server.Release(files); }
        return sums;

        FileSum SumOf(IServerFiles from, FileEntryItem item)
        {
            using var sha = SHA256.Create();
            using var md5 = MD5.Create();
            long size = from.SizeOf(Inside(item.FullPath)), before = done;
            using (var to = new CryptoStream(new CryptoStream(Stream.Null, sha, CryptoStreamMode.Write), md5, CryptoStreamMode.Write))
                from.Read(Inside(item.FullPath), 0, size < 0 ? item.SizeBytes : size, to, n =>
                {
                    job.PauseEvent.Wait(stop.Token);
                    stop.Token.ThrowIfCancellationRequested();
                    job.Percent = Math.Min(100, (done += n) * 100.0 / all);
                }, stop.Token);
            done = before + Math.Max(0, item.SizeBytes);
            return new FileSum(item, FileSystemService.Hex(sha.Hash), FileSystemService.Hex(md5.Hash), null);
        }
    });

    /// <summary>The files and folders at these paths. Those that are gone are left out.</summary>
    public Task<List<FileEntryItem>> FindAsync(IReadOnlyList<string> paths) => Task.Run(() =>
    {
        var found = new List<FileEntryItem>();
        try
        {
            foreach (var group in paths.Select(p => Inside(p).TrimEnd('/')).GroupBy(p => p.Substring(0, p.LastIndexOf('/') + 1)))
            {
                var names = new HashSet<string>(group.Select(p => p.Substring(group.Key.Length)), StringComparer.Ordinal);
                found.AddRange(Server.Do(f => f.List(Trim(group.Key))).Where(e => names.Contains(e.Name)).Select(e => ItemOf(group.Key, e)));
            }
        }
        catch (ServerException ex) { throw new IOException(Server.Say(ex), ex); }
        return found;
    });

    public Task<List<FileEntryItem>>? ListAll(string path) => null;

    /// <summary>Comes without a question up to this size.</summary>
    private const long SmallFile = 50L << 20;

    public virtual string? AskBeforeFetching(FileEntryItem item) => item.SizeBytes <= SmallFile ? null : T("“{0}” has {1}. Download it to look at it?", item.Name, item.SizeDisplay);

    public virtual async Task<List<(FileEntryItem Item, string? File, string? WhyNot)>> FetchAsync(IReadOnlyList<FileEntryItem> items, Action<long, long> progress, CancellationToken cancel)
    {
        var answers = new List<(FileEntryItem, string?, string?)>();
        foreach (var item in items)
            try { answers.Add((item, (await DraftOf(item, progress, cancel)).File, null)); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { answers.Add((item, null, Server.Say(ex))); }
        return answers;
    }

    public Task<ServerDraft> DraftOf(FileEntryItem item, Action<long, long> progress, CancellationToken cancel) => Task.Run(() => ServerDraft.Fetch(this, Inside(item.FullPath), progress, cancel), cancel);

    public async Task<byte[]?> StartOfAsync(FileEntryItem item, int size, CancellationToken cancel)
    {
        var to = new MemoryStream();
        await Task.Run(() => Server.Do(f =>
        {
            to.SetLength(0);
            f.Read(Inside(item.FullPath), 0, Math.Min(size, item.SizeBytes), to, _ => { }, cancel);
            return true;
        }, cancel), cancel);
        return to.ToArray();
    }

    // ── Changes ──

    public virtual string? WhyNot(PlaceAction action, FileEntryItem? item = null) => _why;

    /// <summary>What was thrown by the server, in the words of the user.</summary>
    private async Task Try(Action<IServerFiles> work, Action<IServerFiles>? again = null)
    {
        try { await Task.Run(() => Server.Do(work, again)); }
        catch (ServerException ex) { throw new IOException(Server.Say(ex), ex); }
    }

    public virtual Task RenameAsync(FileEntryItem item, string name)
    {
        string from = Inside(item.FullPath), to = from.Substring(0, from.LastIndexOf('/') + 1) + name;
        return MoveAsync(from, to, item.IsDirectory, $"{T("Rename")}: {item.Name} → {name}");
    }

    /// <summary>Names that swap among the files go through a temporary one.</summary>
    public virtual async Task<(int Renamed, List<string> Errors)> RenameManyAsync(IReadOnlyList<(FileEntryItem Item, string NewName)> plan)
    {
        var action = new UndoAction { Title = $"{T("Rename")}: {plan.Count}" };
        var errors = new List<string>();
        var later = new List<(string Middle, string From, string To, bool IsFolder)>();
        var leaving = new HashSet<string>(plan.Select(p => Inside(p.Item.FullPath)), StringComparer.Ordinal);
        int renamed = 0;
        async Task<bool> Rename(string from, string to, bool isFolder)
        {
            try { await MoveAsync(from, to, isFolder); }
            catch (IOException ex) { ProblemLog.Error("move", ex, from, to, Server.Address); errors.Add($"{from}\n{ex.Message}"); return false; }
            action.Steps.Add(new UndoStep { Kind = UndoStepKind.Moved, From = PathOf(from), To = PathOf(to), IsDirectory = isFolder });
            return true;
        }
        foreach (var (item, name) in plan)
        {
            string from = Inside(item.FullPath), to = from.Substring(0, from.LastIndexOf('/') + 1) + name;
            if (!leaving.Contains(to)) { if (await Rename(from, to, item.IsDirectory)) renamed++; continue; }
            string middle = from + "." + Guid.NewGuid().ToString("N").Substring(0, 8);
            if (await Rename(from, middle, item.IsDirectory)) later.Add((middle, from, to, item.IsDirectory));
        }
        foreach (var (middle, from, to, isFolder) in later)
            if (await Rename(middle, to, isFolder)) renamed++; else await Rename(middle, from, isFolder);
        if (action.Steps.Count > 0) HistoryService.Record(action);
        return (renamed, errors);
    }

    private async Task MoveAsync(string from, string to, bool isFolder, string? title = null)
    {
        await Try(f => f.Rename(from, to), f => { if (f.Look(from) != null || f.Look(to) == null) f.Rename(from, to); });
        if (title != null) Record(title, new UndoStep { Kind = UndoStepKind.Moved, From = PathOf(from), To = PathOf(to), IsDirectory = isFolder });
    }

    public virtual async Task NewFolderAsync(string path, string name)
    {
        string inside = Trim(Inside(path)).TrimEnd('/') + "/" + name;
        await Try(f => f.NewFolder(inside), f => { if (f.Look(inside) is not { IsFolder: true }) f.NewFolder(inside); });
        Record($"{T("New folder")}: {name}", new UndoStep { Kind = UndoStepKind.Created, To = PathOf(inside), IsDirectory = true });
    }

    private static void Record(string title, UndoStep step)
    {
        var action = new UndoAction { Title = title };
        action.Steps.Add(step);
        HistoryService.Record(action);
    }

    /// <summary>One step of undo or redo. Only names and empty folders come back; nothing is deleted that has something in it.</summary>
    public void Repeat(UndoStep step, bool isUndo)
    {
        string from = Inside(step.From), to = Inside(step.To);
        Task work = step.Kind == UndoStepKind.Moved ? isUndo ? MoveAsync(to, from, step.IsDirectory) : MoveAsync(from, to, step.IsDirectory)
            : step is { Kind: UndoStepKind.Created, IsDirectory: true } ? Try(f => { if (isUndo) f.DeleteFolder(to); else f.NewFolder(to); })
            : throw new IOException(T("This cannot be undone on a server."));
        work.GetAwaiter().GetResult();
    }

    /// <summary>A server has no Recycle Bin, so it always asks.</summary>
    public virtual async Task<bool> DeleteAsync(Window owner, IReadOnlyList<FileEntryItem> items)
    {
        string what = items.Count == 1 ? $"„{items[0].Name}”" : items.Count.ToString();
        if (!DialogsService.ShowConfirm(owner, T("Delete"), T("Delete permanently: {0}?\nThis cannot be undone.", what) + "\n\n" + T("A server has no Recycle Bin."), isDanger: true)) return false;
        var errors = new List<string>();
        using var cancel = new CancellationTokenSource();
        var job = new TransferJob { Title = $"{T("Delete")}: {what}", SpeedText = "", DetailText = "" };
        // A folder can hold thousands of files, and each of them is a question to the server
        bool isLong = items.Count > 1 || items[0].IsDirectory;
        if (isLong) TransferService.Jobs.Insert(0, job);
        try
        {
            await Task.Run(() => Delete(Server, items.Select(i => (Inside(i.FullPath), i.Handle is ServerEntry e ? e is { IsFolder: true, IsLink: false } : i.IsDirectory)), job, errors));
        }
        catch (OperationCanceledException) { }
        catch (ServerException ex) { ProblemLog.Error("delete", ex, server: Server.Address); throw new IOException(Server.Say(ex), ex); }
        finally { if (isLong) TransferService.Jobs.Remove(job); }
        if (errors.Count > 0) throw new IOException(string.Join("\n\n", errors.Take(12)));
        return false;
    }

    /// <summary>A link is deleted itself, and what it leads to stays.</summary>
    public static void Delete(Server server, IEnumerable<(string Path, bool IsFolder)> items, TransferJob job, List<string> errors)
    {
        int done = 0;
        using var doing = ProblemLog.Doing("delete");
        foreach (var (path, isFolder) in items) Delete(path, isFolder);

        bool Delete(string path, bool isFolder)
        {
            job.PauseEvent.Wait(job.Cts.Token);
            job.Cts.Token.ThrowIfCancellationRequested();
            try
            {
                bool isEmpty = true;
                if (isFolder && !server.Do(f => f.IsItself(path, job.Cts.Token), job.Cts.Token)) { errors.Add($"{path}\n{T("Link to a folder, skipped.")}"); return false; }
                if (isFolder) foreach (var e in server.Do(f => f.List(path, job.Cts.Token), job.Cts.Token)) isEmpty &= Delete(path.TrimEnd('/') + "/" + e.Name, e is { IsFolder: true, IsLink: false });
                if (!isEmpty) return false;
                void Remove(IServerFiles f) { if (isFolder) f.DeleteFolder(path); else f.DeleteFile(path); }
                server.Do(Remove, f => { if (f.Look(path) != null) Remove(f); });
                if (++done % 10 == 0) job.DetailText = $"{done} • {path}";
                return true;
            }
            catch (ServerException ex) when (!ex.EndsAll) { ProblemLog.Error("delete", ex, path, server: server.Address); errors.Add($"{path}\n{server.Say(ex)}"); return false; }
        }
    }

    // ── Copying ──

    public bool CopiesItself => true;
    public bool TakesWishes => true;

    public virtual Task<TransferJob?> CopyAsync(Window owner, IReadOnlyList<FileEntryItem> items, string from, string to, bool isMove, CopyWish? wish = null)
    {
        var other = Places.Of(to) as ServerPlace;
        if (other == null && Places.Of(to) != null) throw new IOException(T("Copy through a local folder."));
        // The copy works with the paths of the server, without its name
        var inside = items.Where(i => !i.IsParentEntry).Select(i => new FileEntryItem { Name = i.Name, FullPath = Inside(i.FullPath), IsDirectory = i.IsDirectory, SizeBytes = i.SizeBytes, Modified = i.Modified, Handle = i.Handle }).ToList();
        return CopyAsync(owner, Server, other?.Server, inside, other == null ? to : Trim(other.Inside(to)), isMove, title: other == null && !isMove ? TitleOfCopy(inside.Count == 1 ? inside[0].Name : inside.Count.ToString()) : null, wish: wish);
    }

    protected virtual string TitleOfCopy(string what) => T("Download: {0}", what);

    /// <summary>For synchronizing, where the user has already chosen each file.</summary>
    public static Task<TransferJob?> ReplaceAsync(Window owner, IReadOnlyList<FileEntryItem> items, string to)
    {
        var (from, there) = (Places.Of(items[0].FullPath) as ServerPlace, Places.Of(to) as ServerPlace);
        if (from != null) items = items.Select(i => new FileEntryItem { Name = i.Name, FullPath = from.Inside(i.FullPath), IsDirectory = i.IsDirectory, SizeBytes = i.SizeBytes, Modified = i.Modified, Handle = i.Handle }).ToList();
        return CopyAsync(owner, from?.Server, there?.Server, items, there == null ? to : Trim(there.Inside(to)), isMove: false, replaces: true);
    }

    public virtual Task<TransferJob?> SendAsync(Window owner, IReadOnlyList<FileEntryItem> items, string to, bool isMove, CopyWish? wish = null) => CopyAsync(owner, null, Server, items, Trim(Inside(to)), isMove, wish: wish);

    private static async Task<TransferJob?> CopyAsync(Window owner, Server? from, Server? to, IReadOnlyList<FileEntryItem> items, string target, bool isMove, bool replaces = false, string? title = null, CopyWish? wish = null)
    {
        string what = items.Count == 1 ? items[0].Name : items.Count.ToString();
        var job = new TransferJob { Title = title ?? (isMove ? $"{T("Move:").TrimEnd(':')}: {what}" : from != null && to != null ? $"{T("Copy:").TrimEnd(':')}: {what}" : T(to == null ? "Download: {0}" : "Upload: {0}", what)), DetailText = T("Connecting…") };
        TransferService.Jobs.Insert(0, job);
        await ServerCopy.RunAsync(job, from, to, items, target, isMove,
            (list, isRough) => replaces ? DialogsService.ConflictResolution.Replace : wish?.Answer ?? owner.Dispatcher.Invoke(() => ConflictWindow.Ask(owner, target, list, isOnServer: to != null, isRough)),
            folder => owner.Dispatcher.Invoke(() => MayWriteStraight(owner, job.Title, folder)), wish);
        return job;
    }

    public static bool MayWriteStraight(Window owner, string title, string folder) =>
        DialogsService.ShowConfirm(owner, title, T("The server cannot replace a file safely. Write it directly? The old version is first saved here:\n{0}", folder), yes: T("Write directly"), enterCancels: true);

    // ── Editing ──

    public Task NewFileAsync(string path, string name) => NewFileAsync(path, name, Array.Empty<byte>());

    public virtual async Task NewFileAsync(string path, string name, byte[] content)
    {
        string inside = Trim(Inside(path)).TrimEnd('/') + "/" + name;
        void Make(IServerFiles f)
        {
            if (f.Look(inside) != null) throw new ServerException(ServerTrouble.Taken);
            f.Write(inside, new MemoryStream(content), 0, _ => { }, default);
            f.SetAbout(inside, ServerCopy.NewFile, DateTime.MinValue);
        }
        await Try(Make, f => { if (f.Look(inside) is not { } there || there.Size != content.Length) Make(f); });
    }

    public virtual async Task EditAsync(Window owner, FileEntryItem item, Action<string> say)
    {
        if (item.SizeBytes > EditorService.LargestEdited) throw new IOException(T("Texts larger than {0} cannot be edited on a server.", FileEntryItem.FormatBytes(EditorService.LargestEdited)));
        ServerDraft? draft;
        try { draft = await Ui.WaitAsync(owner, T("Edit Text"), T("Fetching {0}…", item.Name), stop => ServerDraft.Fetch(this, Inside(item.FullPath), (_, _) => { }, stop)); }
        catch (OperationCanceledException) { return; }
        catch (ServerException ex) { throw new IOException(Server.Say(ex), ex); }
        if (draft == null) return;
        draft.IsEdited = true;
        try { EditorService.OpenEditor(owner, draft.File, draft.SendAsync, T("{0} on {1}", draft.Name, Title)); }
        finally { draft.IsEdited = false; }
    }
}
