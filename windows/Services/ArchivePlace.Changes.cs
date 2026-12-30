using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using MarGibFiles.Archives;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using static MarGibFiles.Services.DialogsService;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>Changes in a ZIP from the panel. Each one is written in one go, and undo brings the whole archive back.</summary>
public sealed partial class ArchivePlace
{
    private static string FolderOf(string path) => path.LastIndexOf('/') is > 0 and var at ? path.Substring(0, at) : "";
    private static string Join(string folder, string name) => folder.Length > 0 ? folder + "/" + name : name;
    private string PathIn(FileEntryItem item) => Inside(item.FullPath).Trim('/');

    /// <summary>The archive, opened to be changed. Throws the reason when it can only be read.</summary>
    private async Task<Archive> ToChangeAsync()
    {
        try
        {
            var archive = await OpenAsync(default);
            return Refusal is { } why ? throw new IOException(why) : archive;
        }
        catch (ArchiveException ex) { throw new IOException(Say(ex), ex); }
        catch (OperationCanceledException ex) { throw new IOException(T("The archive is protected with a password. Refresh the panel to enter it."), ex); }
    }

    /// <summary>Writes the change, with a row of its own that tells how far it is.</summary>
    /// <returns>What was left out, and a beginning for undo; null after "Cancel".</returns>
    private async Task<(List<(string Name, Exception? Why)> Skipped, UndoAction Action)?> WriteAsync(string title, ArchivePlan plan, TransferJob? row = null)
    {
        var job = row ?? new TransferJob { Title = title, SpeedText = "" };
        job.DetailText = T("Writing the archive…");
        if (row == null) TransferService.Jobs.Insert(0, job);
        var skipped = new List<(string, Exception?)>();
        var clock = Stopwatch.StartNew();
        long told = -100;
        try
        {
            string id = await Task.Run(() => _files.Change(plan, skipped, (now, all, file) =>
            {
                job.PauseEvent.Wait(job.Cts.Token);
                if (clock.ElapsedMilliseconds - told < 100) return;
                told = clock.ElapsedMilliseconds;
                job.Percent = Math.Min(100, now * 100.0 / Math.Max(1, all));
                job.DetailText = file == null ? T("Checking…") : $"{FileEntryItem.FormatBytes(now)} / {FileEntryItem.FormatBytes(all)} • {Path.GetFileName(file)}";
            }, job.Cts.Token));
            return (skipped, new UndoAction { Title = title, Steps = { new UndoStep { Kind = UndoStepKind.Swapped, To = File, From = id } } });
        }
        catch (OperationCanceledException) { return null; }
        catch (ArchiveException ex) { throw new IOException(Say(ex), ex); }
        finally { if (row == null) TransferService.Jobs.Remove(job); }
    }

    private async Task DoAsync(string title, ArchivePlan plan)
    {
        await ToChangeAsync();
        if (await WriteAsync(title, plan) is not var (skipped, action)) return;
        HistoryService.Record(action);
        if (skipped.Count > 0) throw new IOException(SaySkipped(skipped[0]));
    }

    private static string SaySkipped((string Name, Exception? Why) one) => one.Why == null ? T("{0} is a link to a folder and was skipped.", one.Name) : $"{one.Name}\n{Say(one.Why)}";

    // ── One change ──

    public override Task RenameAsync(FileEntryItem item, string name) => RenameAsync(new[] { (item, name) }, $"{T("Rename")}: {item.Name} → {name}");

    public override async Task<(int Renamed, List<string> Errors)> RenameManyAsync(IReadOnlyList<(FileEntryItem Item, string NewName)> names)
    {
        await RenameAsync(names, $"{T("Rename")}: {names.Count}");
        return (names.Count, new());
    }

    private Task RenameAsync(IReadOnlyList<(FileEntryItem Item, string Name)> names, string title)
    {
        var plan = new ArchivePlan();
        foreach (var (item, name) in names) plan.Rename[PathIn(item)] = Join(FolderOf(PathIn(item)), name);
        return DoAsync(title, plan);
    }

    public override Task NewFolderAsync(string path, string name)
    {
        var plan = new ArchivePlan();
        plan.Folders.Add(Join(Inside(path).Trim('/'), name));
        return DoAsync($"{T("New folder")}: {name}", plan);
    }

    public override async Task NewFileAsync(string path, string name, byte[] content)
    {
        string inside = Join(Inside(path).Trim('/'), name);
        await ToChangeAsync();
        if (_files.Find(inside) != null) throw new IOException(T("“{0}” already exists.", name));
        await PutAsync($"{T("New file")}: {name}", inside, async file => await Task.Run(() => System.IO.File.WriteAllBytes(file, content)));
    }

    /// <summary>One file that is made for the archive and goes into it.</summary>
    private async Task PutAsync(string title, string inside, Func<string, Task> make)
    {
        string bench = Path.Combine(ServerFolders.Tools, Guid.NewGuid().ToString("N")), file = Path.Combine(bench, NameIn(inside));
        try
        {
            Directory.CreateDirectory(bench);
            await make(file);
            var about = new FileInfo(SafeCopy.Long(file));
            var plan = new ArchivePlan();
            plan.Add.Add(new PackItem { Path = file, Name = inside, Size = about.Length, Time = about.LastWriteTimeUtc });
            await DoAsync(title, plan);
        }
        finally { await Task.Run(() => ServerFolders.Remove(bench)); }
    }

    public override async Task<bool> DeleteAsync(Window owner, IReadOnlyList<FileEntryItem> items)
    {
        await ToChangeAsync();
        string what = items.Count == 1 ? $"„{items[0].Name}”" : items.Count.ToString();
        if (!ShowConfirm(owner, T("Delete"), T("Remove from the archive: {0}?\nThis can be undone as long as the archive is open.", what), yes: T("Delete"))) return false;
        var plan = new ArchivePlan();
        plan.Remove.UnionWith(items.Where(i => !i.IsParentEntry).Select(PathIn));
        await DoAsync($"{T("Delete")}: {what}", plan);
        return false;
    }

    /// <summary>Edits a copy. Every save goes into the archive, unless somebody has changed the file there meanwhile.</summary>
    public override async Task EditAsync(Window owner, FileEntryItem item, Action<string> say)
    {
        string inside = PathIn(item), bench = Path.Combine(ServerFolders.Tools, Guid.NewGuid().ToString("N")), file = Path.Combine(bench, NameIn(inside));
        if (item.SizeBytes > EditorService.LargestEdited) throw new IOException(T("Texts larger than {0} cannot be edited in an archive.", FileEntryItem.FormatBytes(EditorService.LargestEdited)));
        await ToChangeAsync();
        string? from;
        try { from = await Ui.WaitAsync(owner, T("Edit Text"), T("Fetching {0}…", item.Name), stop => _files.Bring(new[] { inside }, (_, _) => { }, stop)[0] is var (copy, why) && copy != null ? copy : throw why!); }
        catch (OperationCanceledException) { return; }
        catch (ArchiveException ex) { throw new IOException(Say(ex), ex); }
        if (from == null) return;
        (long, uint?, DateTime?)? State() => _files.Find(inside) is { } e ? (e.Size, e.Crc, e.Time) : null;
        var known = State();
        try
        {
            await Task.Run(() =>
            {
                Directory.CreateDirectory(bench);
                System.IO.File.Copy(SafeCopy.Long(from), SafeCopy.Long(file));
                System.IO.File.SetAttributes(SafeCopy.Long(file), FileAttributes.Normal);
            });
            EditorService.OpenEditor(owner, file, async window =>
            {
                await ToChangeAsync();
                if (State() != known) throw new IOException(Say(new ArchiveException(ArchiveTrouble.ChangedMeanwhile)));
                // The editor may go on while this version is packed
                await PutAsync($"{T("Edit")}: {item.Name}", inside, to => Task.Run(() => System.IO.File.Copy(SafeCopy.Long(file), SafeCopy.Long(to))));
                known = State();
            }, T("{0} in {1}", item.Name, Title));
        }
        finally { await Task.Run(() => ServerFolders.Remove(bench)); }
    }

    // ── Into the archive ──

    public override async Task<TransferJob?> SendAsync(Window owner, IReadOnlyList<FileEntryItem> items, string to, bool isMove, CopyWish? wish = null)
    {
        await ToChangeAsync();
        string folder = Inside(to).Trim('/');
        // An archive cannot be a part of itself
        if (items.FirstOrDefault(i => i.FullPath.Equals(File, StringComparison.OrdinalIgnoreCase)) is { } itself) throw new IOException(T("“{0}” cannot be put into itself.", itself.Name));
        var chosen = items.Select((item, i) => (Path: item.FullPath.TrimEnd('\\'), Name: Join(folder, (wish?.Names?[i] ?? NameIn(item.FullPath.TrimEnd('\\'))).TrimEnd(':').Replace('\\', '/')))).ToList();
        string what = items.Count == 1 ? items[0].Name : items.Count.ToString();
        var job = new TransferJob { Title = $"{T(isMove ? "Move:" : "Copy:").TrimEnd(':')}: {what}", DetailText = T("Opening…"), SpeedText = "" };
        TransferService.Jobs.Insert(0, job);
        bool isKept = false;
        try
        {
            var skipped = new List<(string Name, Exception? Why)>();
            var plan = new ArchivePlan { Add = await Task.Run(() => ArchivePack.Collect(chosen, File, skipped, job.Cts.Token)) };
            if (wish?.Only != null) plan.Add.RemoveAll(i => i.IsFolder || !wish.Takes(Path.GetFileName(i.Path), i.Size, i.Time.ToLocalTime()));
            if (!Settle(owner, to, plan, wish?.Answer)) return null;
            UndoAction? action = null;
            if (plan.Add.Count > 0)
            {
                if (await WriteAsync(job.Title, plan, job) is not var (unread, begun)) return null;
                skipped.AddRange(unread);
                action = begun;
                if (isMove) await RemoveOriginalsAsync(wish?.Only == null ? chosen.ConvertAll(c => c.Path) : plan.Add.ConvertAll(i => i.Path), plan.Add, action, job);
                HistoryService.Record(action);
            }
            job.Errors.InsertRange(0, skipped.Select(SaySkipped));
            job.Finished = plan.Add.Count(i => !i.IsFolder);
            (job.IsDone, job.Percent, job.DetailText, job.UndoId) = (true, 100, job.Finished.ToString(), action?.Id ?? 0);
            isKept = true;
            return job;
        }
        catch (OperationCanceledException) { return null; }
        finally { if (!isKept) TransferService.Jobs.Remove(job); }
    }

    /// <summary>After a move: what is in the archive as a whole, and has not changed since then, goes to the Recycle Bin.</summary>
    private async Task RemoveOriginalsAsync(List<string> chosen, List<PackItem> copied, UndoAction action, TransferJob job)
    {
        var known = copied.ToDictionary(i => i.Path, StringComparer.OrdinalIgnoreCase);
        bool hasNoBin = false;
        var done = await Task.Run(() =>
        {
            var whole = new List<FileEntryItem>();
            foreach (string path in chosen)
            {
                var lost = new List<(string, Exception?)>();
                var now = ArchivePack.Collect(new[] { (path, "") }, "", lost, default);
                if (lost.Count > 0 || now.Count == 0 || !now.TrueForAll(i => known.TryGetValue(i.Path, out var then) && (i.IsFolder || then.Size == i.Size && then.Time == i.Time))) continue;
                if (FileSystemService.HasRecycleBin(path)) whole.Add(new FileEntryItem { Name = Path.GetFileName(path), FullPath = path, IsDirectory = now[0].IsFolder });
                else hasNoBin = true;
            }
            return FileSystemService.DeleteItems(whole, forever: false);
        });
        foreach (var item in done.Deleted) action.Steps.Add(new UndoStep { Kind = UndoStepKind.Trashed, From = item.FullPath, IsDirectory = item.IsDirectory });
        job.Errors.AddRange(done.Errors);
        if (hasNoBin) job.Errors.Add(T("It is in the archive now, and stays here too, because this disk has no Recycle Bin."));
    }

    /// <summary>One question about everything that is there already. False when the user gave up.</summary>
    private bool Settle(Window owner, string to, ArchivePlan plan, ConflictResolution? given)
    {
        var clashes = new List<(PackItem Item, Conflict Conflict)>();
        string blocked = "/";
        foreach (var item in plan.Add)
        {
            if (item.Name.StartsWith(blocked, StringComparison.OrdinalIgnoreCase) || _files.Find(item.Name) is not { } old || old.IsFolder && item.IsFolder) continue;
            clashes.Add((item, ConflictOf(item.Name, to, item.Size, item.Time.ToLocalTime(), item.IsFolder, old)));
            if (item.IsFolder) blocked = item.Name + "/";
        }
        var answer = clashes.Count == 0 ? ConflictResolution.Replace : given ?? ConflictWindow.Ask(owner, to, clashes.ConvertAll(c => c.Conflict));
        if (answer == ConflictResolution.Cancel) return false;

        List<PackItem> With(PackItem item) => !item.IsFolder ? new() { item } : plan.Add.FindAll(i => i == item || i.Of == item.Of && i.Path.StartsWith(item.Path + "\\", StringComparison.OrdinalIgnoreCase));
        var left = new HashSet<PackItem>();
        var names = new HashSet<string>(plan.Add.Select(i => i.Name), StringComparer.OrdinalIgnoreCase);
        void Free(PackItem item)
        {
            string old = item.Name, name = FreeName(old, names);
            foreach (var i in With(item)) names.Add(i.Name = name + i.Name.Substring(old.Length));
        }
        foreach (var (item, conflict) in clashes)
            switch (conflict.Means(answer))
            {
                case ConflictResolution.Skip: left.UnionWith(With(item)); break;
                case ConflictResolution.KeepBoth: Free(item); break;
            }
        if (left.Count > 0) plan.Add.RemoveAll(left.Contains);
        // Files of one name from two folders, as from a list of found ones
        var seen = new Dictionary<string, PackItem>(StringComparer.OrdinalIgnoreCase);
        foreach (var item in plan.Add)
            if (!seen.TryGetValue(item.Name, out var first)) seen[item.Name] = item;
            else if (!first.IsFolder || !item.IsFolder) { Free(item); seen[item.Name] = item; }
        return true;
    }

    private Conflict ConflictOf(string name, string to, long size, DateTime time, bool isFolder, ArchiveEntry old)
    {
        string folder = Inside(to).Trim('/');
        return new Conflict((folder.Length > 0 ? name.Substring(folder.Length + 1) : name).Replace('/', '\\'), PathOf(name), size, old.Size, time, old.Time ?? DateTime.MinValue, isMixed: isFolder != old.IsFolder, isFolder: isFolder);
    }

    private string FreeName(string path, HashSet<string> names) => TransferService.FreeName(path, p => p.Replace('\\', '/') is var n && (names.Contains(n) || _files.Find(n) != null)).Replace('\\', '/');

    // ── Out of the archive, and within it ──

    public override async Task<TransferJob?> CopyAsync(Window owner, IReadOnlyList<FileEntryItem> items, string from, string to, bool isMove, CopyWish? wish = null)
    {
        var paths = items.Where(i => !i.IsParentEntry).Select(PathIn).ToList();
        if (Places.Of(to) == this)
        {
            string folder = Inside(to).Trim('/');
            if (paths.Find(p => (folder + "/").StartsWith(p + "/", StringComparison.OrdinalIgnoreCase)) is { } outer) throw new IOException(T("“{0}” cannot be put into itself.", NameIn(outer)));
            if (isMove) { await MoveInsideAsync(owner, paths, to, wish); return null; }
            // A second copy beside the first one
            if (wish?.Answer == null && wish?.Names == null && paths.TrueForAll(p => FolderOf(p).Equals(folder, StringComparison.OrdinalIgnoreCase))) wish = new CopyWish { Names = paths.ConvertAll(p => NameIn(FreeName(p, new()))), Only = wish?.Only };
        }
        if (!isMove) return await UnpackAsync(owner, paths, to, wish: wish);

        await ToChangeAsync();
        var taken = new Taken();
        if (await UnpackAsync(owner, paths, to, wish: wish, taken: taken) is not { } job) return null;
        if (job.IsFailed || !taken.IsWhole) { job.Errors.Add(T("Not everything was copied, so nothing was removed from the archive.")); return job; }
        var plan = new ArchivePlan();
        plan.Remove.UnionWith(wish?.Only == null ? paths : taken.Files);
        if (plan.Remove.Count == 0) return job;
        if (await WriteAsync(job.Title, plan) is var (_, action)) HistoryService.Record(action);
        return job;
    }

    /// <summary>What came out of the archive.</summary>
    private sealed class Taken
    {
        public bool IsWhole;
        public List<string> Files = new();
    }

    /// <summary>Only names change. Folders with the same name become one.</summary>
    private async Task MoveInsideAsync(Window owner, List<string> paths, string to, CopyWish? wish)
    {
        var archive = await ToChangeAsync();
        string folder = Inside(to).Trim('/');
        var plan = new ArchivePlan();
        var clashes = new List<(string From, string To, Conflict Conflict)>();
        var joined = new List<string>();
        void Go(ArchiveEntry e, string target)
        {
            if (target == e.Path) return;
            var old = _files.Find(target);
            if (old == null || old == e) plan.Rename[e.Path] = target;
            else if (!old.IsFolder || !e.IsFolder) clashes.Add((e.Path, target, ConflictOf(target, to, e.Size, e.Time ?? DateTime.MinValue, e.IsFolder, old)));
            else
            {
                joined.Add(e.Path);
                foreach (var inner in _files.In(e.Path)) Go(inner, target + "/" + inner.Name);
            }
        }
        if (wish?.Only != null) foreach (var (entry, path) in Chosen(archive, paths, wish)) Go(entry, Join(folder, path));
        else for (int i = 0; i < paths.Count; i++) if (_files.Find(paths[i]) is { } e) Go(e, Join(folder, wish?.Names?[i] ?? e.Name));

        var answer = clashes.Count == 0 ? ConflictResolution.Replace : wish?.Answer ?? ConflictWindow.Ask(owner, to, clashes.ConvertAll(c => c.Conflict));
        if (answer == ConflictResolution.Cancel) return;
        var names = new HashSet<string>(plan.Rename.Values, StringComparer.OrdinalIgnoreCase);
        bool isSomethingLeft = false;
        foreach (var (path, target, conflict) in clashes)
        {
            var way = conflict.Means(answer);
            if (way == ConflictResolution.Skip) { isSomethingLeft = true; continue; }
            if (way == ConflictResolution.Replace) plan.Remove.Add(target);
            names.Add(plan.Rename[path] = way == ConflictResolution.Replace ? target : FreeName(target, names));
        }
        // Files of one name from two folders
        foreach (var twins in plan.Rename.GroupBy(r => r.Value, r => r.Key, StringComparer.OrdinalIgnoreCase).Where(g => g.Count() > 1).ToList())
            foreach (string path in twins.Skip(1)) names.Add(plan.Rename[path] = FreeName(twins.Key, names));
        if (!isSomethingLeft) plan.Remove.UnionWith(joined);
        if (plan.Rename.Count + plan.Remove.Count == 0) return;
        await DoAsync($"{T("Move:").TrimEnd(':')}: {(paths.Count == 1 ? NameIn(paths[0]) : paths.Count.ToString())}", plan);
    }

    // ── Searching ──

    /// <summary>Files that hold a text. They are read in one go, in the order in which they lie in the archive.</summary>
    public void Search(IReadOnlyList<string> paths, string text, long most, Func<string, bool> found, CancellationToken cancel) =>
        _files.Read(paths, most, (path, bytes, size) => TextFiles.Decode(bytes, size).Text.IndexOf(text, StringComparison.OrdinalIgnoreCase) < 0 || found(path), cancel);
}
