using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualBasic.FileIO;
using MarGibFiles.Models;

namespace MarGibFiles.Services;

public static class TransferService
{
    public static ObservableCollection<TransferJob> Jobs { get; } = new();
    public static int BufferSizeKb { get; set; } = 256;
    public static double SpeedLimitMbps { get; set; } = 0; // 0 = unlimited

    private static int _activeTransfers = 0;
    private static readonly ConcurrentDictionary<string, SemaphoreSlim> DriveLocks = new(StringComparer.OrdinalIgnoreCase);

    private const uint ES_CONTINUOUS = 0x80000000;
    private const uint ES_SYSTEM_REQUIRED = 0x00000001;

    [DllImport("kernel32.dll", CharSet = CharSet.Auto, SetLastError = true)]
    private static extern uint SetThreadExecutionState(uint esFlags);

    private static void AcquireSleepGuard()
    {
        if (Interlocked.Increment(ref _activeTransfers) == 1)
        {
            try { SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED); } catch { }
        }
    }

    private static void ReleaseSleepGuard()
    {
        if (Interlocked.Decrement(ref _activeTransfers) <= 0)
        {
            Interlocked.Exchange(ref _activeTransfers, 0);
            try { SetThreadExecutionState(ES_CONTINUOUS); } catch { }
        }
    }

    private static bool IsSlowDrive(string path)
    {
        try
        {
            string? root = Path.GetPathRoot(path);
            if (string.IsNullOrEmpty(root)) return false;
            var di = new DriveInfo(root);
            return di.DriveType == DriveType.Removable || di.DriveType == DriveType.Network || di.DriveType == DriveType.CDRom;
        }
        catch { return false; }
    }

    public static Task RunLocalCopyOrMoveAsync(
        List<FileEntryItem> items,
        string destFolder,
        bool isMove,
        Action<TransferJob> onJobAdded,
        Action onCompleted,
        Func<string, string, (DialogsService.ConflictResolution Action, bool ApplyAll)>? onConflict = null)
    {
        var valid = items.Where(i => !i.IsParentEntry && !i.IsRemote).ToList();
        if (valid.Count == 0 || !Directory.Exists(destFolder)) return Task.CompletedTask;

        var job = new TransferJob
        {
            Operation = isMove ? "Move" : "Copy",
            Title = $"{(isMove ? "Move" : "Copy")} {valid.Count} item(s) → {Path.GetFileName(destFolder.TrimEnd('\\'))}"
        };
        onJobAdded(job);

        return Task.Run(() =>
        {
            AcquireSleepGuard();
            SemaphoreSlim? driveGate = null;
            bool lockTaken = false;
            var undoAction = new UndoAction { Title = job.Title };

            try
            {
                if (IsSlowDrive(destFolder))
                {
                    string root = Path.GetPathRoot(destFolder) ?? destFolder;
                    driveGate = DriveLocks.GetOrAdd(root, _ => new SemaphoreSlim(1, 1));
                    if (!driveGate.Wait(0))
                    {
                        job.DetailText = $"Queued ({root})…";
                        driveGate.Wait(job.Cts.Token);
                    }
                    lockTaken = true;
                }

                var filePairs = new List<(string Src, string Dst, long Size)>();
                long totalBytes = 0;

                foreach (var it in valid)
                {
                    if (it.IsDirectory)
                    {
                        string targetRoot = Path.Combine(destFolder, it.Name);
                        try
                        {
                            foreach (var src in Directory.EnumerateFiles(it.FullPath, "*", System.IO.SearchOption.AllDirectories))
                            {
                                string rel = src.Substring(it.FullPath.Length).TrimStart('\\');
                                long len = 0;
                                try { len = new FileInfo(src).Length; } catch { }
                                filePairs.Add((src, Path.Combine(targetRoot, rel), len));
                                totalBytes += len;
                            }
                        }
                        catch { }
                    }
                    else
                    {
                        filePairs.Add((it.FullPath, Path.Combine(destFolder, it.Name), it.SizeBytes));
                        totalBytes += it.SizeBytes;
                    }
                }

                if (totalBytes <= 0) totalBytes = 1;
                long doneBytes = 0;
                int doneFiles = 0;
                int totalFiles = filePairs.Count;
                long lastUiMs = 0;
                var sw = Stopwatch.StartNew();
                byte[] buf = new byte[Math.Max(64, BufferSizeKb) * 1024];
                string destRootFull = Path.GetFullPath(destFolder).TrimEnd('\\') + "\\";

                DialogsService.ConflictResolution? remembered = null;

                foreach (var (src, dst, size) in filePairs)
                {
                    if (job.Cts.IsCancellationRequested)
                    {
                        job.DetailText = "Cancelled";
                        job.IsFailed = true;
                        break;
                    }

                    string srcFull = Path.GetFullPath(src);
                    if (destRootFull.StartsWith(srcFull.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase))
                        continue;

                    Directory.CreateDirectory(Path.GetDirectoryName(dst)!);
                    string targetPath = dst;
                    if (src.Equals(dst, StringComparison.OrdinalIgnoreCase))
                    {
                        targetPath = MakeUniqueName(dst);
                    }
                    else if (File.Exists(targetPath) && onConflict != null)
                    {
                        DialogsService.ConflictResolution choice;
                        if (remembered.HasValue)
                        {
                            choice = remembered.Value;
                        }
                        else
                        {
                            var res = onConflict(src, targetPath);
                            choice = res.Action;
                            if (res.ApplyAll && choice != DialogsService.ConflictResolution.Cancel)
                                remembered = choice;
                        }

                        if (choice == DialogsService.ConflictResolution.Cancel)
                        {
                            job.Cts.Cancel();
                            job.DetailText = "Cancelled";
                            job.IsFailed = true;
                            break;
                        }
                        if (choice == DialogsService.ConflictResolution.Skip)
                        {
                            doneBytes += size;
                            doneFiles++;
                            UpdateJob(job, doneBytes, totalBytes, doneFiles, totalFiles, sw, Path.GetFileName(src));
                            continue;
                        }
                        if (choice == DialogsService.ConflictResolution.ReplaceOlder)
                        {
                            if (File.GetLastWriteTime(src) <= File.GetLastWriteTime(targetPath))
                            {
                                doneBytes += size;
                                doneFiles++;
                                UpdateJob(job, doneBytes, totalBytes, doneFiles, totalFiles, sw, Path.GetFileName(src));
                                continue;
                            }
                            TrySendToRecycleBin(targetPath);
                        }
                        else if (choice == DialogsService.ConflictResolution.KeepBoth)
                        {
                            targetPath = MakeUniqueName(dst);
                        }
                        else if (choice == DialogsService.ConflictResolution.Replace)
                        {
                            TrySendToRecycleBin(targetPath);
                        }
                    }

                    if (isMove && string.Equals(Path.GetPathRoot(src), Path.GetPathRoot(targetPath), StringComparison.OrdinalIgnoreCase) && !File.Exists(targetPath))
                    {
                        File.Move(src, targetPath);
                        undoAction.Steps.Add(new UndoStep { Kind = UndoStepKind.Moved, From = src, To = targetPath, IsDirectory = false });
                        doneBytes += size;
                        doneFiles++;
                        UpdateJob(job, doneBytes, totalBytes, doneFiles, totalFiles, sw, Path.GetFileName(src));
                        continue;
                    }

                    using (var inStream = new FileStream(src, FileMode.Open, FileAccess.Read, FileShare.Read))
                    using (var outStream = new FileStream(targetPath, FileMode.Create, FileAccess.Write, FileShare.None))
                    {
                        int read;
                        while ((read = inStream.Read(buf, 0, buf.Length)) > 0)
                        {
                            job.PauseEvent.Wait(job.Cts.Token);
                            if (job.Cts.IsCancellationRequested) break;
                            outStream.Write(buf, 0, read);
                            doneBytes += read;
                            if (SpeedLimitMbps > 0)
                            {
                                double expectedMs = (doneBytes / (1024.0 * 1024.0)) / SpeedLimitMbps * 1000.0;
                                double lag = expectedMs - sw.ElapsedMilliseconds;
                                if (lag > 10) Thread.Sleep((int)Math.Min(250, lag));
                            }
                            if (sw.ElapsedMilliseconds - lastUiMs >= 80)
                            {
                                lastUiMs = sw.ElapsedMilliseconds;
                                UpdateJob(job, doneBytes, totalBytes, doneFiles, totalFiles, sw, Path.GetFileName(src));
                            }
                        }
                    }

                    if (job.Cts.IsCancellationRequested)
                    {
                        try { if (File.Exists(targetPath)) File.Delete(targetPath); } catch { }
                        break;
                    }

                    if (isMove)
                    {
                        try { File.Delete(src); } catch { }
                        undoAction.Steps.Add(new UndoStep { Kind = UndoStepKind.Moved, From = src, To = targetPath, IsDirectory = false });
                    }
                    else
                    {
                        undoAction.Steps.Add(new UndoStep { Kind = UndoStepKind.Created, To = targetPath, IsDirectory = false });
                    }
                    doneFiles++;
                }

                if (!job.Cts.IsCancellationRequested && isMove)
                {
                    foreach (var d in valid.Where(v => v.IsDirectory))
                    {
                        try { if (Directory.Exists(d.FullPath) && !Directory.EnumerateFileSystemEntries(d.FullPath).Any()) Directory.Delete(d.FullPath, true); } catch { }
                    }
                }

                if (!job.Cts.IsCancellationRequested)
                {
                    job.Percent = 100;
                    job.DetailText = $"Done • {doneFiles}/{totalFiles} ({FileEntryItem.FormatBytes(doneBytes)})";
                    job.IsDone = true;
                    if (undoAction.Steps.Count > 0) HistoryService.Record(undoAction);
                }
            }
            catch (OperationCanceledException)
            {
                job.DetailText = "Cancelled";
                job.IsFailed = true;
            }
            catch (Exception ex)
            {
                job.DetailText = ex.Message;
                job.IsFailed = true;
            }
            finally
            {
                if (lockTaken && driveGate != null) driveGate.Release();
                ReleaseSleepGuard();
                onCompleted();
            }
        });
    }

    private static string MakeUniqueName(string path)
    {
        string dir = Path.GetDirectoryName(path) ?? "";
        string stem = Path.GetFileNameWithoutExtension(path);
        string ext = Path.GetExtension(path);
        int n = 1;
        string candidate;
        do { candidate = Path.Combine(dir, $"{stem} ({n++}){ext}"); } while (File.Exists(candidate));
        return candidate;
    }

    private static void TrySendToRecycleBin(string path)
    {
        try
        {
            if (File.Exists(path))
                FileSystem.DeleteFile(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
        }
        catch { }
    }

    private static void UpdateJob(TransferJob job, long done, long total, int doneFiles, int totalFiles, Stopwatch sw, string curName)
    {
        double sec = Math.Max(0.1, sw.Elapsed.TotalSeconds);
        double bytesPerSec = done / sec;
        double mbps = bytesPerSec / (1024.0 * 1024.0);
        string eta = "";
        if (bytesPerSec > 1024 && total > done)
        {
            var rem = TimeSpan.FromSeconds((total - done) / bytesPerSec);
            eta = rem.TotalHours >= 1 ? $" • ETA {(int)rem.TotalHours}h {rem.Minutes:00}m" : $" • ETA {rem.Minutes:00}:{rem.Seconds:00}";
        }
        job.Percent = Math.Min(100, (done * 100.0) / total);
        job.SpeedText = $"{mbps:0.0} MB/s";
        job.DetailText = $"{doneFiles}/{totalFiles} • {FileEntryItem.FormatBytes(done)} / {FileEntryItem.FormatBytes(total)}{eta} • {curName}";
    }
}
