using System.IO;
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

    /// <summary>Old versions stay for a month.</summary>
    public static void ClearOld()
    {
        try { if (Directory.Exists(Replaced)) foreach (var d in new DirectoryInfo(Replaced).GetDirectories().Where(d => d.LastWriteTime < DateTime.Now.AddDays(-30))) d.Delete(true); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }
}

/// <summary>A server in a panel. A path is "sftp://user@host/folder", the same text that other programs understand.</summary>
public sealed class ServerPlace : IPlace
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

    public string Title => Server.Site.Name;
    public string Badge => Server.Site.Protocol;

    public IReadOnlyList<(string Name, string Path)> Parts(string path)
    {
        var parts = new List<(string, string)> { (Title, _id + "/") };
        string at = _id;
        foreach (string name in Inside(path).Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries)) parts.Add((name, at += "/" + name));
        return parts;
    }

    public (string Path, string Select)? Above(string path)
    {
        string inside = Trim(Inside(path));
        if (inside == "/") return null;
        int at = inside.LastIndexOf('/');
        return (_id + (at == 0 ? "/" : inside.Substring(0, at)), inside.Substring(at + 1));
    }

    public string Footer(string path) => Badge + (_free >= 0 ? " · " + T("Free {0}", FileEntryItem.FormatBytes(_free)) : "");

    // ── Lists ──

    /// <summary>The user asks for it now, so the server may be asked for a login again.</summary>
    public void MayConnect() => _why = null;

    public void Disconnect()
    {
        Server.Disconnect();
        _why = T("Not connected. Refresh the panel to connect.");
    }

    public async Task<(List<FileEntryItem> Items, string Message)> ListAsync(string path, Action<int> found, CancellationToken cancel)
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

    public Task<List<FileEntryItem>>? ListAll(string path) => null;

    /// <summary>Comes without a question up to this size.</summary>
    private const long SmallFile = 50L << 20;

    public string? AskBeforeFetching(FileEntryItem item) => item.SizeBytes <= SmallFile ? null : T("“{0}” has {1}. Download it to look at it?", item.Name, item.SizeDisplay);

    public async Task<List<(FileEntryItem Item, string? File, string? WhyNot)>> FetchAsync(IReadOnlyList<FileEntryItem> items, Action<long, long> progress, CancellationToken cancel)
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

    public string? WhyNot(PlaceAction action, FileEntryItem? item = null) => _why;

    /// <summary>What was thrown by the server, in the words of the user.</summary>
    private async Task Try(Action<IServerFiles> work, Action<IServerFiles>? again = null)
    {
        try { await Task.Run(() => Server.Do(work, again)); }
        catch (ServerException ex) { throw new IOException(Server.Say(ex), ex); }
    }

    public Task RenameAsync(FileEntryItem item, string name)
    {
        string from = Inside(item.FullPath), to = from.Substring(0, from.LastIndexOf('/') + 1) + name;
        return MoveAsync(from, to, item.IsDirectory, $"{T("Rename")}: {item.Name} → {name}");
    }

    private async Task MoveAsync(string from, string to, bool isFolder, string? title = null)
    {
        await Try(f => f.Rename(from, to), f => { if (f.Look(from) != null || f.Look(to) == null) f.Rename(from, to); });
        if (title != null) Record(title, new UndoStep { Kind = UndoStepKind.Moved, From = PathOf(from), To = PathOf(to), IsDirectory = isFolder });
    }

    public async Task NewFolderAsync(string path, string name)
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
    public async Task<bool> DeleteAsync(Window owner, IReadOnlyList<FileEntryItem> items)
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
            await Task.Run(() =>
            {
                int done = 0;
                foreach (var item in items) Delete(Inside(item.FullPath), item.Handle is ServerEntry e ? e is { IsFolder: true, IsLink: false } : item.IsDirectory);

                bool Delete(string path, bool isFolder)
                {
                    job.PauseEvent.Wait(job.Cts.Token);
                    job.Cts.Token.ThrowIfCancellationRequested();
                    try
                    {
                        bool isEmpty = true;
                        // A link is deleted itself, and what it leads to stays
                        if (isFolder) foreach (var e in Server.Do(f => f.List(path, job.Cts.Token), job.Cts.Token)) isEmpty &= Delete(path.TrimEnd('/') + "/" + e.Name, e is { IsFolder: true, IsLink: false });
                        if (!isEmpty) return false;
                        void Remove(IServerFiles f) { if (isFolder) f.DeleteFolder(path); else f.DeleteFile(path); }
                        Server.Do(Remove, f => { if (f.Look(path) != null) Remove(f); });
                        if (++done % 10 == 0) job.DetailText = $"{done} • {path}";
                        return true;
                    }
                    catch (ServerException ex) when (!ex.EndsAll) { errors.Add($"{path}\n{Server.Say(ex)}"); return false; }
                }
            });
        }
        catch (OperationCanceledException) { }
        catch (ServerException ex) { throw new IOException(Server.Say(ex), ex); }
        finally { if (isLong) TransferService.Jobs.Remove(job); }
        if (errors.Count > 0) throw new IOException(string.Join("\n\n", errors.Take(12)));
        return false;
    }

    // ── Copying ──

    public bool CopiesItself => true;

    public Task<TransferJob?> CopyAsync(Window owner, IReadOnlyList<FileEntryItem> items, string from, string to, bool isMove)
    {
        var other = Places.Of(to) as ServerPlace;
        if (other == null && Places.Of(to) != null) throw new IOException(T("Copy through a local folder."));
        // The copy works with the paths of the server, without its name
        var inside = items.Where(i => !i.IsParentEntry).Select(i => new FileEntryItem { Name = i.Name, FullPath = Inside(i.FullPath), IsDirectory = i.IsDirectory, SizeBytes = i.SizeBytes, Modified = i.Modified, Handle = i.Handle }).ToList();
        return CopyAsync(owner, Server, other?.Server, inside, other == null ? to : Trim(other.Inside(to)), isMove);
    }

    public Task<TransferJob?> SendAsync(Window owner, IReadOnlyList<FileEntryItem> items, string to, bool isMove) => CopyAsync(owner, null, Server, items, Trim(Inside(to)), isMove);

    private static async Task<TransferJob?> CopyAsync(Window owner, Server? from, Server? to, IReadOnlyList<FileEntryItem> items, string target, bool isMove)
    {
        string what = items.Count == 1 ? items[0].Name : items.Count.ToString();
        var job = new TransferJob { Title = isMove ? $"{T("Move:").TrimEnd(':')}: {what}" : from != null && to != null ? $"{T("Copy:").TrimEnd(':')}: {what}" : T(to == null ? "Download: {0}" : "Upload: {0}", what), DetailText = T("Connecting…") };
        TransferService.Jobs.Insert(0, job);
        await ServerCopy.RunAsync(job, from, to, items, target, isMove,
            (list, isRough) => owner.Dispatcher.Invoke(() => DialogsService.ShowConflicts(owner, target, list, isOnServer: to != null, isRough)),
            folder => owner.Dispatcher.Invoke(() => MayWriteStraight(owner, job.Title, folder)));
        return job;
    }

    public static bool MayWriteStraight(Window owner, string title, string folder) =>
        DialogsService.ShowConfirm(owner, title, T("The server cannot replace a file safely. Write it directly? The old version is first saved here:\n{0}", folder), yes: T("Write directly"), enterCancels: true);

    // ── Editing ──

    public async Task NewFileAsync(string path, string name)
    {
        string inside = Trim(Inside(path)).TrimEnd('/') + "/" + name;
        void Make(IServerFiles f)
        {
            if (f.Look(inside) != null) throw new ServerException(ServerTrouble.Taken);
            f.Write(inside, new MemoryStream(), 0, _ => { }, default);
            f.SetAbout(inside, ServerCopy.NewFile, DateTime.MinValue);
        }
        await Try(Make, f => { if (f.Look(inside) is not { Size: 0 }) Make(f); });
    }

    public async Task EditAsync(Window owner, FileEntryItem item, Action<string> say)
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
