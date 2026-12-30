using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>What a panel changes on a phone. The right to do so is asked from Windows for each change anew.</summary>
internal sealed partial class PhoneInPanel
{
    private const int DaysOfBackups = 30;
    private const long LargestText = 50L << 20;
    private static string Backups => Path.Combine(PhoneTasks.Folder, "replaced");
    private static string Edits => Path.Combine(PhoneTasks.Folder, "edited");
    private string ChangesFile => Path.Combine(PhoneTasks.Folder, PhoneJournal.SumOf(_serial).Substring(0, 16) + ".changes");

    private bool _isChanging;

    /// <summary>The phone does one thing at a time, so nothing changes while a copy goes on.</summary>
    private string? WhyNoChange() =>
        !PhoneRules.ChangesPhones ? T("This version only copies from phones and changes nothing on them.")
        : _device.Length == 0 && _folder.Length == 0 ? T("Connect the phone {0}", Title)
        : IsBusy ? T("Files on the phone are being changed. The list comes back afterwards.")
        : PhoneTasks.RunningWith(_serial) != null ? T("A copy from this phone is going on. Wait until it ends.")
        : CablePhone.IsApple(_device) ? T("Files on an iPhone cannot be changed over the cable.") : null;

    /// <summary>Does the work with a connection that may change the phone, and first ends what was interrupted before.</summary>
    private async Task ChangeAsync(Action<PhoneWrite> work, CancellationToken cancel = default, Action<PhoneWrite>? prepare = null)
    {
        if (WhyNoChange() is { } why) throw new IOException(why);
        _isChanging = true;
        // Only one connection at a time
        if (_line != null) { _line = null; PhoneTasks.Release(_serial); }
        using var line = new PhoneLine(() => new CablePhone("", _serial, writes: true));
        try
        {
            await Task.Factory.StartNew(() =>
            {
                using var awake = TransferService.StayAwake();
                var write = new PhoneWrite(line, ChangesFile, Backups, cancel);
                prepare?.Invoke(write);
                write.Settle();
                work(write);
            }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
        }
        catch (PhoneException ex) { throw new IOException(Say(ex), ex); }
        finally
        {
            line.Dispose();
            await Task.Run(() => line.WaitForEnd(TimeSpan.FromSeconds(5)));
            _isChanging = false;
        }
    }

    public Task RenameAsync(FileEntryItem item, string name) => ChangeAsync(w => w.Rename(FileOf(item), name));
    public Task NewFolderAsync(string path, string name) => ChangeAsync(w => w.NewFolder(FolderOf(path), name));

    private static string Say(PhoneException ex) => ex.Message switch
    {
        PhoneReason.Gone => T("It is no longer on the phone. Refresh the panel."),
        PhoneReason.Changed => T("It has changed on the phone. Refresh the panel."),
        _ => PhoneTexts.Reason(ex.Message)
    };

    private static PhoneFile FileOf(FileEntryItem item) =>
        item.Handle is not PhoneFile file ? throw new IOException(T("It is no longer on the phone. Refresh the panel."))
        : file.IsAmbiguous ? throw new IOException(PhoneTexts.Reason("#niejednoznaczny")) : file;

    /// <summary>New things need a folder; the list of all photos and the list of storages are none.</summary>
    private string FolderOf(string path) => RealFolder(Inside(path)) is { Length: > 0 } folder && folder != Media ? folder : throw new IOException(T("Open a folder of the phone first."));

    // ── F5 and F6 to the phone ──

    public async Task<TransferJob?> SendAsync(Window owner, IReadOnlyList<FileEntryItem> items, string to, bool isMove, CopyWish? wish = null)
    {
        if (WhyNoChange() is { } why) throw new IOException(why);
        string folder = FolderOf(to);
        if (isMove && !FileSystemService.HasRecycleBin(items[0].FullPath)) throw new IOException(T("This disk has no Recycle Bin."));
        // What goes where: folders first, each with the files in it
        var (folders, files, left) = await Task.Run(() => Walk(items, folder));
        long size = files.Sum(f => f.Size), free;
        Dictionary<string, List<PhoneFile>?> there;
        try { (free, there) = await Task.Run(() => Ask((s, call) => (s.Free, folders.Concat(new[] { folder }).ToDictionary(f => f, f => { call.Beat(); return s.Browse(f); })))); }
        catch (PhoneException ex) { throw new IOException(Say(ex), ex); }
        if (free >= 0 && size > free) throw new IOException(T("Not enough space: {0} needed, {1} free.", FileEntryItem.FormatBytes(size), FileEntryItem.FormatBytes(free)));
        PhoneFile? Old(string path) => there[path.Substring(0, path.LastIndexOf('/'))]?.Find(f => f.Name.Equals(path.Substring(path.LastIndexOf('/') + 1), StringComparison.OrdinalIgnoreCase));
        var taken = files.Where(f => Old(f.To) is { IsFolder: false }).ToList();
        var answer = Taken.KeepBoth;
        if (taken.Count > 0) { if (AskAboutTaken(owner, taken.Select(f => Path.GetFileName(f.From)).ToList(), replaces: true) is not { } a) return null; answer = a; }

        var job = new TransferJob { Title = T("Upload: {0}", items.Count == 1 ? items[0].Name : items.Count.ToString()), SpeedText = "" };
        TransferService.Jobs.Insert(0, job);
        var sent = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            string now = "";
            long before = 0;
            await ChangeAsync(w =>
            {
                foreach (string f in folders.Where(f => there[f] == null)) w.NewFolder(f.Substring(0, f.LastIndexOf('/')), f.Substring(f.LastIndexOf('/') + 1));
                foreach (var f in files)
                {
                    job.PauseEvent.Wait(job.Cts.Token);
                    job.Cts.Token.ThrowIfCancellationRequested();
                    int slash = f.To.LastIndexOf('/');
                    string parent = f.To.Substring(0, slash), name = now = f.To.Substring(slash + 1);
                    var old = Old(f.To);
                    try
                    {
                        if (old != null && answer == Taken.Skip) continue;
                        bool replaces = old is { IsFolder: false } && answer == Taken.Replace;
                        if (old != null && !replaces) name = TransferService.FreeName(name, n => there[parent]!.Exists(x => x.Name.Equals(n, StringComparison.OrdinalIgnoreCase)));
                        w.Send(f.From, parent, replaces ? old!.Name : name, replaces ? old : null);
                        there[parent]?.Add(new PhoneFile { Path = parent + "/" + name, Name = name });
                        sent.Add(f.From);
                    }
                    catch (PhoneException ex) { ProblemLog.Error("phone", ex, f.From, f.To); job.Errors.Add($"{f.From}\n{Say(ex)}"); }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ProblemLog.Error("phone", ex, f.From, f.To); job.Errors.Add($"{f.From}\n{ex.Message}"); }
                    before += f.Size;
                }
            }, job.Cts.Token, w =>
            {
                long last = 0;
                w.Report = (done, all) =>
                {
                    if (Environment.TickCount - last < 200) return;
                    last = Environment.TickCount;
                    if (size > 0) job.Percent = Math.Min(100, (before + done / 2.0) * 100 / size);
                    job.DetailText = now;
                };
                w.Waiting = isWaiting => job.DetailText = isWaiting ? PhoneTexts.Missing(PhoneState.Gone) : now;
            });
            if (isMove)
            {
                // Only what is on the phone whole, and of folders only those whose files all are
                left.AddRange(files.Select(f => f.From).Where(f => !sent.Contains(f)));
                var whole = items.Where(i => !left.Exists(l => (l + "\\").StartsWith(i.FullPath.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase))).ToList();
                job.Errors.AddRange((await Task.Run(() => FileSystemService.DeleteItems(whole, forever: false))).Errors);
            }
            (job.Percent, job.DetailText, job.IsDone) = (100, T("Done"), true);
        }
        catch (OperationCanceledException) { (job.DetailText, job.IsFailed) = (T("Cancelled"), true); }
        catch (IOException ex) { ProblemLog.Error("phone", ex); job.Errors.Add(ex.Message); }
        if (job.Errors.Count > 0) (job.DetailText, job.IsDone, job.IsFailed) = ($"{T("Errors")}: {job.Errors.Count}", false, true);
        return job;
    }

    /// <summary>What has to be made and sent, and what cannot be: links to other folders.</summary>
    private static (List<string> Folders, List<(string From, string To, long Size)> Files, List<string> Left) Walk(IReadOnlyList<FileEntryItem> items, string to)
    {
        var folders = new List<string>();
        var files = new List<(string, string, long)>();
        var left = new List<string>();
        foreach (var i in items.Where(i => !i.IsParentEntry)) Add(i.FullPath.TrimEnd('\\'), i.IsDirectory, to);
        return (folders, files, left);

        void Add(string path, bool isFolder, string parent)
        {
            string target = parent + "/" + Path.GetFileName(path);
            if (!isFolder) { files.Add((path, target, new FileInfo(PhoneDisk.Long(path)).Length)); return; }
            folders.Add(target);
            foreach (var e in new DirectoryInfo(PhoneDisk.Long(path)).EnumerateFileSystemInfos())
                if (e is DirectoryInfo && (e.Attributes & FileAttributes.ReparsePoint) != 0) left.Add(Path.Combine(path, e.Name));
                else Add(Path.Combine(path, e.Name), e is DirectoryInfo, target);
        }
    }

    // ── F8 ──

    /// <summary>Deletes what the user chooses in a window that tells apart the files with a verified copy.</summary>
    public async Task<bool> DeleteAsync(Window owner, IReadOnlyList<FileEntryItem> items)
    {
        if (WhyNoChange() is { } why) throw new IOException(why);
        var chosen = items.Where(i => !i.IsParentEntry).Select(FileOf).ToList();
        bool isFull;
        try { isFull = await Task.Run(() => chosen.Any(f => f.IsFolder && Ask((s, _) => s.Browse(f.Path)) is { Count: > 0 })); }
        catch (PhoneException ex) { throw new IOException(Say(ex), ex); }
        if (isFull) throw new IOException(PhoneTexts.Reason(PhoneReason.NotEmpty));
        var journals = await Task.Run(() => PhoneTasks.Journals(_serial));
        var copies = await Task.Run(() => chosen.ToDictionary(f => f, f => journals.Select(j => (Journal: j, Entry: j.Find(f.Path))).FirstOrDefault(c => c.Entry is { State: PhoneCopyState.Copied, IsChecked: true } e && e.Is(f) && IsThere(c.Journal.Job, e))));
        var safe = chosen.Where(f => f.IsFolder || copies[f].Entry != null).ToList();
        var others = chosen.Except(safe).ToList();

        bool isAgreed = false, isCopying = false, takesOthers = false;
        var win = Ui.Dialog(owner, T("Delete from the phone"), 560);
        var delete = Ui.Danger(Ui.Button(win, "", () => { isAgreed = true; win.Close(); }));
        void Count()
        {
            int n = safe.Count + (takesOthers ? others.Count : 0);
            delete.Content = T("Delete: {0}", n.ToString("N0"));
            delete.IsEnabled = n > 0;
        }
        Count();
        var rows = new List<UIElement>();
        if (chosen.Count == 1) rows.Add(Ui.Text(chosen[0].Name, bold: true));
        if (chosen.Exists(f => !f.IsFolder))
        {
            rows.Add(Ui.Text(T("Files with a verified copy: {0}", safe.Count(f => !f.IsFolder).ToString("N0"))));
            rows.Add(Ui.Text(T("Files without a verified copy: {0}", others.Count.ToString("N0"))));
        }
        rows.Add(Ui.Note(T("A phone has no Recycle Bin over a cable. What is deleted does not come back.")));
        if (others.Count > 0)
        {
            var too = Ui.Check(T("Delete also the files without a verified copy: {0}", others.Count.ToString("N0")), false);
            too.Checked += (_, _) => { takesOthers = true; Count(); };
            too.Unchecked += (_, _) => { takesOthers = false; Count(); };
            rows.Add(too);
        }
        var cancel = Ui.Cancel(win);
        cancel.IsDefault = true;
        var first = others.Count > 0 ? Ui.Button(win, T("Copy first"), () => { isCopying = true; win.Close(); }) : null;
        if (first != null) first.HorizontalAlignment = System.Windows.HorizontalAlignment.Left;
        rows.Add(Ui.Bottom(first, cancel, delete));
        win.Content = Ui.Rows(null, rows.ToArray());
        win.ShowDialog();
        if (isCopying || !isAgreed) return isCopying;

        var errors = new List<string>();
        var used = copies.Values.Select(c => c.Journal).Where(j => j != null).Distinct().Select(j => (Journal: j, j.IsFinished, j.IsStopped)).ToList();
        try
        {
            await ChangeAsync(w =>
            {
                foreach (var f in takesOthers ? chosen : safe)
                    try
                    {
                        var (journal, entry) = copies[f];
                        if (entry != null) journal.Deleting(entry);
                        try
                        {
                            w.Delete(f);
                            if (entry != null) journal.Deleted(entry);
                        }
                        catch (PhoneException ex) when (ex.IsFinal && entry != null) { journal.Kept(entry, ex.Message); throw; }
                    }
                    catch (PhoneException ex) when (ex.IsFinal) { errors.Add($"{f.Name}\n{Say(ex)}"); }
            });
        }
        finally
        {
            // The last line of a journal says whether its copy goes on by itself, and that must stay as it was
            foreach (var (journal, wasFinished, wasStopped) in used) if (wasFinished) journal.Finish(); else if (wasStopped) journal.Stop();
        }
        if (errors.Count > 0) throw new IOException(string.Join("\n\n", errors.Take(12)));
        return false;
    }

    private static bool IsThere(PhoneJob job, PhoneEntry e)
    {
        var disk = new PhoneDisk(job.Target, job.Volume);
        try { return disk.IsHere() && disk.Look(e.Copy) is { } copy && copy.Length == e.CheckedSize && copy.LastWriteTime == e.CheckedTime; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
    }

    // ── F4 ──

    /// <summary>Edits a copy on the computer, which goes back to the phone after it was saved.</summary>
    public async Task EditAsync(Window owner, FileEntryItem item, Action<string> say)
    {
        if (WhyNoChange() is { } why) throw new IOException(why);
        var file = FileOf(item);
        if (file.Size > LargestText) throw new IOException(T("This is not a text file."));
        var (_, fetched, problem) = (await FetchAsync(new[] { item }, (_, _) => { }, default))[0];
        if (fetched == null) throw new IOException(problem);
        // Not among the previews, which disappear with the program
        string copy = Path.Combine(Edits, DateTime.Now.ToString("yyyy-MM-dd HH-mm-ss"), Path.GetFileName(fetched));
        Directory.CreateDirectory(Path.GetDirectoryName(copy)!);
        File.Copy(fetched, copy);
        File.SetAttributes(copy, FileAttributes.Normal);
        bool wasSaved = EditorService.OpenEditor(owner, copy), isSent = false;
        try
        {
            if (!wasSaved) return;
            say(T("Upload: {0}", file.Name));
            try { await SendBackAsync(); }
            catch (IOException ex) when (ex.InnerException is PhoneException { Message: PhoneReason.Changed })
            {
                if (!DialogsService.ShowConfirm(owner, file.Name, T("This file changed on the phone in the meantime. Save yours next to it?"), yes: T("Keep both"))) throw;
                var names = await Task.Run(() => Ask((s, _) => s.Browse(file.Folder))) ?? new();
                string free = TransferService.FreeName(file.Name, n => names.Exists(x => x.Name.Equals(n, StringComparison.OrdinalIgnoreCase)));
                await ChangeAsync(w => w.Send(copy, file.Folder, free));
            }
            isSent = true;
            say(T("Saved on the phone: {0}", file.Name));
        }
        catch (IOException ex) { throw new IOException(ex.Message + "\n\n" + T("Your version stayed on the computer: {0}", copy), ex); }
        finally { if (!wasSaved || isSent) try { Directory.Delete(Path.GetDirectoryName(copy)!, true); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } }

        async Task SendBackAsync()
        {
            while (true)
                try { await ChangeAsync(w => w.Send(copy, file.Folder, file.Name, file)); return; }
                catch (IOException ex) when (ex.InnerException is not PhoneException { IsFinal: true } && DialogsService.ShowConfirm(owner, file.Name, ex.Message, yes: T("Try again"))) { }
        }
    }

    /// <summary>Files that were replaced on phones, and edited ones that could not go back, are kept for a month.</summary>
    public static void ClearBackups()
    {
        try
        {
            foreach (var d in new[] { Backups, Edits }.Where(Directory.Exists).SelectMany(f => new DirectoryInfo(f).GetDirectories()).Where(d => d.CreationTime < DateTime.Now.AddDays(-DaysOfBackups))) d.Delete(true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }
}
