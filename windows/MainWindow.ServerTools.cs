using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using MarGibFiles.Servers;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using DragAction = System.Windows.DragAction;
using DragDropEffects = System.Windows.DragDropEffects;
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

    /// <summary>All paths, for this program only, when some of them are of servers or archives.</summary>
    private const string ServerPathsFormat = "MarGibFiles.ServerPaths";

    /// <summary>Files for all programs; null when there is nothing to take. Those of an archive or a server are made when another program takes them.</summary>
    private IDataObject? DataOf(List<FileEntryItem> items, bool cut = false)
    {
        var data = new System.Windows.DataObject();
        var files = items.Where(i => !i.IsRemote).Select(i => i.FullPath).ToArray();
        var remote = items.Where(i => DirectoryReader.IsAddress(i.FullPath)).ToList();
        if (files.Length + remote.Count == 0) return null;
        if (remote.Count > 0) data.SetData(ServerPathsFormat, string.Join("\n", files.Concat(remote.Select(i => i.FullPath)).Where(p => p.IndexOf('\n') < 0)));
        // Another program could copy them, but not remove them afterwards
        if (!cut && files.Length == 0 && Places.Of(remote[0].FullPath) is ServerPlace place && remote.TrueForAll(i => Places.Of(i.FullPath) == place))
        {
            data.SetData(CopyService.EffectFormat, new MemoryStream(BitConverter.GetBytes((int)DragDropEffects.Copy)));
            return new FilesOnDemand(data, remote, async folder =>
            {
                try { return await BringAsync(T("Copy"), place, remote, folder); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(this, place.Title, ex.Message, "✕", "#EF4444"); return null; }
            });
        }
        if (files.Length > 0) data.SetData(DataFormats.FileDrop, files);
        return data;
    }

    /// <summary>The user has let go of files that another program will take: now they are made.</summary>
    private static void OnDragGoesOn(System.Windows.QueryContinueDragEventArgs e, FilesOnDemand files, DragDropEffects last)
    {
        if (e.EscapePressed || (e.KeyStates & (DragDropKeyStates.LeftMouseButton | DragDropKeyStates.RightMouseButton)) != 0 || last == DragDropEffects.None || IsOverThisProgram()) return;
        Mouse.Capture(null);
        ReleaseCapture();
        if (files.Make()) return;
        (e.Action, e.Handled) = (DragAction.Cancel, true);
    }

    private static bool IsOverThisProgram()
    {
        GetCursorPos(out var at);
        GetWindowThreadProcessId(WindowFromPoint(at), out int id);
        return id == Process.GetCurrentProcess().Id;
    }

    private struct ScreenPoint { public int X, Y; }
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out ScreenPoint at);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(ScreenPoint at);
    [DllImport("user32.dll")] private static extern int GetWindowThreadProcessId(IntPtr window, out int process);
    [DllImport("user32.dll")] private static extern bool ReleaseCapture();

    private static bool HasFiles(IDataObject data) => data.GetDataPresent(DataFormats.FileDrop) || data.GetDataPresent(ServerPathsFormat);

    private static string[] PathsIn(IDataObject? data) => data?.GetData(ServerPathsFormat) is string all ? all.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries)
        : data?.GetData(DataFormats.FileDrop) as string[] ?? Array.Empty<string>();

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
        FileSystemService.ForgetSizesIn(dest);
    }
}
