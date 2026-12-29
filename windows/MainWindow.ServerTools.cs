using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using MarGibFiles.Servers;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using DataFormats = System.Windows.DataFormats;
using IDataObject = System.Windows.IDataObject;

namespace MarGibFiles;

/// <summary>Tools that need real files, for files of a server as well: these come to a temporary folder, and the results go back.</summary>
public partial class MainWindow
{
    /// <summary>More than this comes from a server only when the user agrees.</summary>
    private const long MuchToFetch = 200L << 20;

    private static bool IsOnDiskOrServer(PanelTabState tab) => tab.Place is null or ServerPlace;

    private static string NameIn(string path) => path.Substring(path.TrimEnd('/', '\\').LastIndexOfAny(new[] { '/', '\\' }) + 1).TrimEnd('/', '\\');

    private bool MayFetch(string title, long bytes) => bytes <= MuchToFetch ||
        DialogsService.ShowConfirm(this, title, T("First {0} must come from the server. Go on?", FileEntryItem.FormatBytes(bytes)), yes: T("Download"));

    /// <summary>Runs a tool on real files.</summary>
    /// <param name="target">Where the results are to be, on a disk or on a server; null when there are none.</param>
    /// <param name="tool">Gets the paths of the files, and the folder where it writes. A free name there is its own care.</param>
    private Task ToolAsync(string title, string note, IReadOnlyList<FileEntryItem> items, string? target, Func<List<string>, string, Task<string>> tool) => WorkAsync(title, note, async () =>
    {
        string bench = Path.Combine(ServerFolders.Tools, Guid.NewGuid().ToString("N")), results = Path.Combine(bench, "out");
        try
        {
            var files = items.Select(i => i.FullPath).ToList();
            if (Places.Of(files[0]) is ServerPlace from)
            {
                if (await BringAsync(title, from, items, Path.Combine(bench, "in")) is not { } brought) return "";
                files = brought;
                ShowToast(note);
                _toastTimer.Stop();
            }
            if (target == null || Places.Of(target) is not ServerPlace to) return await tool(files, target ?? "");
            Directory.CreateDirectory(results);
            string done = await tool(files, results);
            return await SendResultsAsync(to, results, target) ? done : "";
        }
        finally { await Task.Run(() => ServerFolders.Remove(bench)); }
    });

    /// <summary>What a tool has made goes to the server. Something with the same name there is asked about.</summary>
    private async Task<bool> SendResultsAsync(ServerPlace to, string results, string target)
    {
        var made = await Task.Run(() => DirectoryReader.Read(results).ConvertAll(e => new FileEntryItem { Name = e.Name, FullPath = Path.Combine(results, e.Name), IsDirectory = e.IsDirectory }));
        return made.Count == 0 || IsWhole(await to.SendAsync(this, made, target, isMove: false));
    }

    /// <summary>Shows how a copy for a tool went. A tool must not work on a part of the files.</summary>
    private bool IsWhole(TransferJob? job)
    {
        if (job == null) return false;
        if (job.Errors.Count > 0) ShowErrors(job);
        RemoveJobLater(job);
        return job is { IsFailed: false, Errors.Count: 0 };
    }

    private async Task<List<string>?> BringAsync(string title, ServerPlace from, IReadOnlyList<FileEntryItem> items, string folder)
    {
        QueueBorder.Visibility = Visibility.Visible;
        var sizes = await Ui.WaitAsync(this, title, T("Calculating folder sizes…"), cancel => items.Select(i => i.IsDirectory ? FileSystemService.SizeOfTree(i, cancel) : Math.Max(0, i.SizeBytes)).ToList());
        if (sizes == null || from is not ArchivePlace && !MayFetch(title, sizes.Sum())) return null;
        // Files of several folders, from a list of found ones, keep these folders
        var parents = items.GroupBy(i => DirectoryReader.ParentOf(i.FullPath)).ToList();
        string root = parents.Select(p => p.Key).Aggregate((a, b) =>
        {
            while (!(b + "/").StartsWith(a + "/", StringComparison.Ordinal)) a = DirectoryReader.ParentOf(a);
            return a;
        });
        var files = new List<string>();
        foreach (var parent in parents)
        {
            string to = parent.Key.Substring(root.Length).Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries).Aggregate(folder, (at, name) => Path.Combine(at, PhonePlace.SafeName(name)));
            await Task.Run(() => Directory.CreateDirectory(to));
            var before = new HashSet<string>(Directory.GetFileSystemEntries(to), StringComparer.OrdinalIgnoreCase);
            if (!IsWhole(await from.CopyAsync(this, parent.ToList(), parent.Key, to, isMove: false))) return null;
            files.AddRange(Directory.GetFileSystemEntries(to).Where(f => !before.Contains(f)));
        }
        return files.Count == 0 ? null : files;
    }

    /// <summary>The sums of files of disks and servers, in the same order. Those of a server are read once and not kept here.</summary>
    private async Task<List<FileSum>> SumsAsync(string title, IReadOnlyList<FileEntryItem> items)
    {
        var sums = new Dictionary<FileEntryItem, FileSum>();
        foreach (var group in items.GroupBy(i => Places.Of(i.FullPath) as ServerPlace))
        {
            if (group.Key is not { } place)
            {
                foreach (var item in group)
                    try { var (sha, md5) = await FileSystemService.ComputeHashesAsync(item.FullPath); sums[item] = new FileSum(item, sha, md5, null); }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { sums[item] = new FileSum(item, "", "", ex); }
                continue;
            }
            if (place is not ArchivePlace && !MayFetch(title, group.Sum(i => Math.Max(0, i.SizeBytes)))) throw new OperationCanceledException();
            QueueBorder.Visibility = Visibility.Visible;
            var job = new TransferJob { Title = title, DetailText = T("Connecting…") };
            TransferService.Jobs.Insert(0, job);
            try { foreach (var sum in await place.SumsAsync(group.ToList(), job)) sums[sum.Item] = sum; }
            finally
            {
                TransferService.Jobs.Remove(job);
                if (TransferService.Jobs.Count == 0) QueueBorder.Visibility = Visibility.Collapsed;
            }
        }
        return items.Select(i => sums[i]).ToList();
    }

    // ── Dragging and the clipboard ──

    /// <summary>Paths of servers for this program only. Other programs would need the files themselves.</summary>
    private const string ServerPathsFormat = "MarGibFiles.ServerPaths";

    /// <summary>Files of a disk for all programs, or files of servers for this one; null when there is nothing to take.</summary>
    private System.Windows.DataObject? DataOf(List<FileEntryItem> items)
    {
        var data = new System.Windows.DataObject();
        var files = items.Where(i => !i.IsRemote).Select(i => i.FullPath).ToArray();
        var remote = items.Where(i => DirectoryReader.IsAddress(i.FullPath)).Select(i => i.FullPath).ToArray();
        if (files.Length > 0) data.SetData(DataFormats.FileDrop, files);
        if (remote.Length > 0) data.SetData(ServerPathsFormat, string.Join("\n", remote.Where(p => p.IndexOf('\n') < 0)));
        return files.Length + remote.Length == 0 ? null : data;
    }

    private static bool HasFiles(IDataObject data) => data.GetDataPresent(DataFormats.FileDrop) || data.GetDataPresent(ServerPathsFormat);

    private static string[] PathsIn(IDataObject? data) => (data?.GetData(DataFormats.FileDrop) as string[] ?? Array.Empty<string>())
        .Concat((data?.GetData(ServerPathsFormat) as string ?? "").Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries)).ToArray();

    private async Task PutFromServersAsync(IEnumerable<string> paths, string dest, bool isMove)
    {
        QueueBorder.Visibility = Visibility.Visible;
        foreach (var group in paths.GroupBy(p => Places.Of(p) as ServerPlace))
        {
            if (group.Key is not { } place) continue;
            try
            {
                var items = await place.FindAsync(group.ToList());
                if (items.Count > 0) IsWhole(await place.CopyAsync(this, items, "", dest, isMove && place.WhyNot(PlaceAction.Delete) == null));
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(this, place.Title, ex.Message, "✕", "#EF4444"); }
        }
        FileSystemService.InvalidateFolderSize(dest);
    }
}
