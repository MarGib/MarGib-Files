using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>Copying and moving in the background, with progress, pause and undo. One bad file does not stop the rest.</summary>
public static class TransferService
{
    public static ObservableCollection<TransferJob> Jobs { get; } = new();

    /// <summary>Whether a copy or a move that has not ended works on this file.</summary>
    public static bool Uses(string path) => Jobs.Any(j => !j.IsDone && !j.IsFailed && j.Sources.Contains(path, StringComparer.OrdinalIgnoreCase));

    public static double SpeedLimitMbps { get; set; } = 0; // 0 = unlimited

    private static readonly ConcurrentDictionary<string, SemaphoreSlim> DriveLocks = new(StringComparer.OrdinalIgnoreCase);

    private const uint ES_CONTINUOUS = 0x80000000;
    private const uint ES_SYSTEM_REQUIRED = 0x00000001;

    [DllImport("kernel32.dll")]
    private static extern uint SetThreadExecutionState(uint flags);

    /// <summary>The computer does not fall asleep until the result is disposed, which has to happen on the same thread.</summary>
    public static IDisposable StayAwake()
    {
        SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED);
        return new Awake();
    }

    private sealed class Awake : IDisposable
    {
        public void Dispose() => SetThreadExecutionState(ES_CONTINUOUS);
    }

    /// <summary>One file or folder to transfer and the exact path it should get.</summary>
    public sealed class Source
    {
        public Source(string path, string target, bool isDirectory) { Path = path; Target = target; IsDirectory = isDirectory; }
        public string Path { get; }
        public string Target { get; }
        public bool IsDirectory { get; }
    }

    private sealed class Step
    {
        public string From = "", To = "";
        public long Size;
        public bool IsFolder;
        public bool IsWholeTree; // the folder moves as one, its contents are not listed
    }

    public static Task RunLocalCopyOrMoveAsync(
        List<FileEntryItem> items,
        string destFolder,
        bool isMove,
        Action<TransferJob> onJobAdded,
        Action onCompleted,
        Func<List<Conflict>, DialogsService.ConflictResolution>? onConflict = null)
    {
        var sources = items.Where(i => !i.IsParentEntry && !i.IsRemote)
            .Select(i => new Source(i.FullPath, Path.Combine(destFolder, Path.GetFileName(i.FullPath.TrimEnd('\\'))), i.IsDirectory)).ToList();
        return RunAsync(sources, destFolder, isMove, onJobAdded, onCompleted, onConflict);
    }

    /// <param name="onConflict">Asked once about all targets that exist; without it existing files are replaced through the Recycle Bin.</param>
    public static Task RunAsync(
        List<Source> sources,
        string destFolder,
        bool isMove,
        Action<TransferJob> onJobAdded,
        Action onCompleted,
        Func<List<Conflict>, DialogsService.ConflictResolution>? onConflict = null,
        CopyWish? wish = null)
    {
        if (sources.Count == 0) return Task.CompletedTask;
        string verb = isMove
            ? Bare(T("Move:"))
            : Bare(T("Copy:"));
        string what = sources.Count == 1 ? Path.GetFileName(sources[0].Path) : sources.Count.ToString();
        string where = Path.GetFileName(destFolder.TrimEnd('\\')) is { Length: > 0 } n ? n : destFolder;
        var job = new TransferJob { Operation = isMove ? "Move" : "Copy", Title = $"{verb}: {what} → {where}", Sources = sources.ConvertAll(s => s.Path) };
        onJobAdded(job);

        // Its own thread: the request to stay awake belongs to a thread, and a long copy should not hold one of the pool
        return Task.Factory.StartNew(() =>
        {
            using var awake = StayAwake();
            using var doing = ProblemLog.Doing(isMove ? "move" : "copy");
            try { new Runner(job, sources, destFolder, isMove, onConflict, wish).Run(); }
            catch (OperationCanceledException)
            {
                job.DetailText = T("Cancelled");
                job.IsFailed = true;
            }
            catch (Exception ex)
            {
                ProblemLog.Error(isMove ? "move" : "copy", ex, sources[0].Path, destFolder);
                job.Errors.Add(ex.Message);
                job.DetailText = ex.Message;
                job.IsFailed = true;
            }
            finally { onCompleted(); }
        }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
    }

    private sealed class Runner
    {
        private readonly TransferJob _job;
        private readonly List<Source> _sources;
        private readonly string _dest;
        private readonly bool _isMove;
        private readonly Func<List<Conflict>, DialogsService.ConflictResolution>? _onConflict;
        private readonly UndoAction _undo;
        private readonly Stopwatch _clock = new();
        private readonly Pace _pace = new(() => SpeedLimitMbps);
        private readonly CopyWish? _wish;
        private Dictionary<string, DialogsService.ConflictResolution>? _decided; // for the files that were there when it was asked
        private readonly List<string> _entered = new(); // folders whose files go one by one
        private long _total, _done, _lastReport;
        private int _files, _filesDone;

        /// <summary>
        /// What this job itself has put there. Files with one name can come from different folders, and none of them may
        /// replace another, whatever was answered about the files that were there before.
        /// </summary>
        private readonly HashSet<string> _made = new(StringComparer.OrdinalIgnoreCase);

        public Runner(TransferJob job, List<Source> sources, string dest, bool isMove, Func<List<Conflict>, DialogsService.ConflictResolution>? onConflict, CopyWish? wish)
        {
            _job = job; _sources = sources; _dest = dest; _isMove = isMove; _onConflict = onConflict; _wish = wish;
            _undo = new UndoAction { Title = job.Title };
        }

        public void Run()
        {
            using var turn = WaitForDrive();
            var steps = new List<Step>();
            foreach (var s in _sources) Plan(s, steps);
            if (_wish?.Only != null) LeaveEmptyFolders(steps);
            if (steps.Count > 0 && !Directory.Exists(SafeCopy.Long(_dest))) AddMissing(steps);
            _files = steps.Count(s => !s.IsFolder);
            _total = Math.Max(1, steps.Sum(s => s.Size));
            CheckSpace(steps);
            if (_onConflict != null) AskAboutConflicts(steps);

            _clock.Start();
            foreach (var step in steps)
            {
                _job.Cts.Token.ThrowIfCancellationRequested();
                _job.PauseEvent.Wait(_job.Cts.Token);
                try
                {
                    Do(step);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or Win32Exception or NotSupportedException or ArgumentException)
                {
                    ProblemLog.Error(_isMove ? "move" : "copy", ex, step.From, step.To);
                    _job.Errors.Add($"{step.From}\n{ex.Message}");
                }
            }

            if (_isMove) _entered.ForEach(RemoveEmptyFolders);
            if (_undo.Steps.Count > 0) HistoryService.Record(_undo);
            _job.UndoId = _undo.Id;

            _job.Percent = 100;
            string count = $"{_filesDone}/{_files} • {FileEntryItem.FormatBytes(_done)}";
            _job.SpeedText = "";
            _job.DetailText = _job.Errors.Count == 0
                ? $"{T("Done")} • {count}"
                : $"{T("Errors")}: {_job.Errors.Count} • {count}";
            _job.IsDone = true;
        }

        /// <summary>The folders that the target still needs.</summary>
        private void AddMissing(List<Step> steps)
        {
            if (File.Exists(SafeCopy.Long(_dest))) throw new IOException(T("This is a file, not a folder."));
            for (string? at = _dest.TrimEnd('\\'); at != null && !Directory.Exists(SafeCopy.Long(at)); at = Path.GetDirectoryName(at)) steps.Insert(0, new Step { From = at, To = at, IsFolder = true });
        }

        /// <summary>With a pattern only folders on the way to a file are made.</summary>
        private static void LeaveEmptyFolders(List<Step> steps)
        {
            var needed = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var s in steps.Where(s => !s.IsFolder))
                for (string? at = Path.GetDirectoryName(s.To); at != null && needed.Add(at); at = Path.GetDirectoryName(at)) { }
            steps.RemoveAll(s => s.IsFolder && !needed.Contains(s.To));
        }

        /// <summary>Lists what has to be done before anything is touched.</summary>
        private void Plan(Source s, List<Step> steps)
        {
            if (!s.IsDirectory)
            {
                steps.Add(new Step { From = s.Path, To = s.Target, Size = SizeOf(s.Path) });
                return;
            }

            string inside = Path.GetFullPath(s.Path).TrimEnd('\\') + "\\";
            if ((Path.GetFullPath(s.Target).TrimEnd('\\') + "\\").StartsWith(inside, StringComparison.OrdinalIgnoreCase) && !Same(s.Path, s.Target))
                throw new IOException(T("A folder cannot be put inside itself."));

            string target = s.Target;
            if (Same(s.Path, target))
            {
                if (_isMove) return;
                target = FreeName(target);
            }
            // Folders with one name from different places stay apart, as files do
            if (_made.Contains(target)) target = FreeName(target, _made.Contains);
            bool isNew = _made.Add(target);
            // On the same disk a folder that is not there yet only gets a new path
            if (_isMove && _wish?.Only == null && SameDisk(s.Path, target) && !Directory.Exists(target) && !File.Exists(target) && isNew)
            {
                steps.Add(new Step { From = s.Path, To = target, IsFolder = true, IsWholeTree = true });
                return;
            }

            // The same folder on another way: all its files are there, and tidying up after a move would take its empty folders
            if (Directory.Exists(SafeCopy.Long(target)) && SafeCopy.IsSame(s.Path, target)) { _job.Errors.Add($"{s.Path}\n{T("Both panels show the same folder.")}"); return; }

            // Its files belong to the place it leads to. Moving them would empty a folder that nobody has chosen
            if (_isMove && SafeCopy.IsLink(s.Path)) { _job.Errors.Add($"{s.Path}\n{T("Link to a folder, skipped.")}"); return; }

            var stack = new Stack<(string From, string To)>();
            stack.Push((s.Path, target));
            if (_wish?.Only == null) _entered.Add(s.Path); // otherwise files that nobody wanted stay there
            while (stack.Count > 0)
            {
                _job.Cts.Token.ThrowIfCancellationRequested();
                var (from, to) = stack.Pop();
                steps.Add(new Step { From = from, To = to, IsFolder = true });
                List<DirectoryEntry> entries;
                try { entries = DirectoryReader.Read(from); }
                catch (Win32Exception ex) { ProblemLog.Error(_isMove ? "move" : "copy", ex, from); _job.Errors.Add($"{from}\n{ex.Message}"); continue; }
                foreach (var e in entries)
                {
                    string child = Path.Combine(from, e.Name), childTarget = Path.Combine(to, e.Name);
                    if (e.IsLink && e.IsDirectory)
                    {
                        // What a link points to stays where it is; following it could copy the same files without end
                        _job.Errors.Add($"{child}\n{T("Link to a folder, skipped.")}");
                    }
                    else if (e.IsDirectory) stack.Push((child, childTarget));
                    else if (_wish?.Takes(e.Name, e.Size, e.Modified) != false) steps.Add(new Step { From = child, To = childTarget, Size = e.Size });
                }
            }
        }

        private void CheckSpace(List<Step> steps)
        {
            long needed = steps.Where(s => !(_isMove && SameDisk(s.From, s.To))).Sum(s => s.Size);
            if (needed == 0) return;
            try
            {
                string root = Path.GetPathRoot(_dest) ?? "";
                if (root.StartsWith(@"\\", StringComparison.Ordinal)) return; // a server does not tell
                long free = new DriveInfo(root).AvailableFreeSpace;
                if (needed <= free) return;
                string need = FileEntryItem.FormatBytes(needed), have = FileEntryItem.FormatBytes(free);
                throw new InvalidOperationException(T("Not enough space on {0}: {1} needed, {2} free. Nothing was copied.", root, need, have));
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { }
        }

        private void Do(Step step)
        {
            string from = step.From, to = step.To;
            if (step.IsFolder)
            {
                if (step.IsWholeTree)
                {
                    SafeCopy.Rename(from, to);
                    _undo.Steps.Add(new UndoStep { Kind = UndoStepKind.Moved, From = from, To = to, IsDirectory = true });
                    return;
                }
                if (!Directory.Exists(SafeCopy.Long(to)))
                {
                    Directory.CreateDirectory(SafeCopy.Long(to));
                    _undo.Steps.Add(new UndoStep { Kind = UndoStepKind.CreatedFolder, To = to, IsDirectory = true });
                }
                return;
            }

            bool replace = false;
            if (Same(from, to))
            {
                if (_isMove) { Finish(step.Size, from); return; }
                to = FreeName(to);
            }
            else if (_made.Contains(to) && File.Exists(SafeCopy.Long(to))) to = FreeName(to);
            else if (File.Exists(SafeCopy.Long(to)) || _decided != null && Directory.Exists(SafeCopy.Long(to)))
            {
                // Through a link or another letter of a disk the target can be the file itself, and replacing would delete it
                if (SafeCopy.IsSame(from, to)) throw new IOException(T("Both panels show the same folder."));
                // A file that came after the question is not replaced by an answer that was not about it
                switch (_decided == null ? DialogsService.ConflictResolution.Replace : _decided.TryGetValue(to, out var decided) ? decided : DialogsService.ConflictResolution.KeepBoth)
                {
                    case DialogsService.ConflictResolution.Skip:
                        Finish(step.Size, from);
                        return;
                    case DialogsService.ConflictResolution.KeepBoth: to = FreeName(to); break;
                    default: replace = true; break;
                }
            }

            string name = Path.GetFileName(from);
            long before = _done;
            bool isSaved = false;
            _made.Add(to);
            if (_isMove && SameDisk(from, to))
            {
                if (replace) isSaved = SafeCopy.MoveToRecycleBin(to);
                if (File.Exists(SafeCopy.Long(to))) SafeCopy.Move(from, to, replace: true, null, _job.Cts.Token);
                else SafeCopy.Rename(from, to);
            }
            else
            {
                void Progress(long bytes)
                {
                    _job.PauseEvent.Wait(_job.Cts.Token);
                    long more = before + bytes - _done;
                    _done += more;
                    _pace.Wait(more, _job.Cts.Token);
                    Report(name, false);
                }
                try
                {
                    if (_isMove) isSaved = SafeCopy.Move(from, to, replace, Progress, _job.Cts.Token);
                    else isSaved = SafeCopy.Copy(from, to, replace, verify: false, Progress, _job.Cts.Token);
                }
                catch { _done = before; throw; }
            }
            _undo.Steps.Add(new UndoStep { Kind = _isMove ? UndoStepKind.Moved : UndoStepKind.Created, From = from, To = to, HasReplaced = isSaved });
            _done = before;
            Finish(step.Size, from);
        }

        /// <summary>One question about everything that is already there, before anything is touched. Each folder is read once.</summary>
        private void AskAboutConflicts(List<Step> steps)
        {
            _job.DetailText = T("Looking for files with the same names…");
            var found = new List<Conflict>();
            string root = _dest.TrimEnd('\\') + "\\";
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var group in steps.Where(s => !Same(s.From, s.To)).GroupBy(s => Path.GetDirectoryName(s.To) ?? "", StringComparer.OrdinalIgnoreCase))
            {
                _job.Cts.Token.ThrowIfCancellationRequested();
                if (!Directory.Exists(SafeCopy.Long(group.Key))) continue;
                var there = DirectoryReader.TryRead(group.Key).GroupBy(e => e.Name, StringComparer.OrdinalIgnoreCase).ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);
                foreach (var step in group)
                {
                    // Two folders become one, and that is no conflict
                    if (!there.TryGetValue(Path.GetFileName(step.To), out var old) || step.IsFolder && old.IsDirectory || !seen.Add(step.To)) continue;
                    found.Add(new Conflict(step.To.StartsWith(root, StringComparison.OrdinalIgnoreCase) ? step.To.Substring(root.Length) : old.Name, step.To, step.Size, old.Size, File.GetLastWriteTime(SafeCopy.Long(step.From)), old.Modified,
                        step.From, step.IsFolder != old.IsDirectory, step.IsFolder));
                }
            }
            _decided = new(StringComparer.OrdinalIgnoreCase);
            if (found.Count == 0) return;
            var answer = _onConflict!(found);
            if (answer == DialogsService.ConflictResolution.Cancel)
            {
                _job.Cts.Cancel();
                throw new OperationCanceledException();
            }
            foreach (var c in found) _decided[c.To] = c.Means(answer);
            // A folder that cannot take the place of a file goes with all that is in it
            foreach (var folder in steps.Where(s => s.IsFolder && _decided.ContainsKey(s.To)).ToList())
            {
                string old = folder.To, inside = old + "\\";
                bool isLeft = _decided[old] == DialogsService.ConflictResolution.Skip;
                // Tidying up would take the empty folders of what stays
                if (isLeft) _entered.RemoveAll(e => Same(e, folder.From) || folder.From.StartsWith(e.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase));
                string free = isLeft ? "" : FreeName(old);
                foreach (var step in steps.Where(s => s == folder || s.To.StartsWith(inside, StringComparison.OrdinalIgnoreCase)).ToList())
                    if (isLeft) steps.Remove(step); else step.To = free + step.To.Substring(old.Length);
            }
            _files = steps.Count(s => !s.IsFolder);
            _total = Math.Max(1, steps.Sum(s => s.Size));
        }

        private void Finish(long size, string path)
        {
            _done += size;
            _filesDone++;
            Report(Path.GetFileName(path), _filesDone == _files);
        }

        private void Report(string name, bool now)
        {
            long ms = _clock.ElapsedMilliseconds;
            if (!now && ms - _lastReport < 100) return;
            _lastReport = ms;
            double speed = _done / Math.Max(0.1, _clock.Elapsed.TotalSeconds);
            string left = "";
            if (speed > 1024 && _total > _done && ms > 1500)
            {
                var t = TimeSpan.FromSeconds((_total - _done) / speed);
                left = t.TotalHours >= 1 ? $" • {(int)t.TotalHours}:{t.Minutes:00}:{t.Seconds:00}" : $" • {t.Minutes}:{t.Seconds:00}";
            }
            _job.Percent = Math.Min(100, _done * 100.0 / _total);
            _job.SpeedText = $"{speed / (1024.0 * 1024.0):0.0} MB/s";
            _job.DetailText = $"{_filesDone}/{_files} • {FileEntryItem.FormatBytes(_done)} / {FileEntryItem.FormatBytes(_total)}{left} • {name}";
        }

        /// <summary>Jobs that write to the same slow disk go one after another, which is faster for all of them.</summary>
        private IDisposable? WaitForDrive()
        {
            string root = Path.GetPathRoot(_dest) ?? "";
            bool slow = root.StartsWith(@"\\", StringComparison.Ordinal);
            try { slow |= !slow && new DriveInfo(root).DriveType is DriveType.Removable or DriveType.Network or DriveType.CDRom; }
            catch (ArgumentException) { }
            if (!slow) return null;
            var gate = DriveLocks.GetOrAdd(root, _ => new SemaphoreSlim(1, 1));
            if (!gate.Wait(0))
            {
                _job.DetailText = T("Waiting for") + $" {root}";
                gate.Wait(_job.Cts.Token);
            }
            return new Turn(gate);
        }

        private sealed class Turn : IDisposable
        {
            private readonly SemaphoreSlim _gate;
            public Turn(SemaphoreSlim gate) => _gate = gate;
            public void Dispose() => _gate.Release();
        }

        private static void RemoveEmptyFolders(string folder)
        {
            try
            {
                if (!Directory.Exists(SafeCopy.Long(folder))) return;
                foreach (var e in DirectoryReader.TryRead(folder))
                    if (e.IsDirectory && !e.IsLink) RemoveEmptyFolders(Path.Combine(folder, e.Name));
                Directory.Delete(SafeCopy.Long(folder), recursive: false); // refuses when something is still inside
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }

        private static long SizeOf(string path)
        {
            try { return new FileInfo(SafeCopy.Long(path)).Length; }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return 0; }
        }

        private static bool Same(string a, string b) => string.Equals(a.TrimEnd('\\'), b.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);

        private static bool SameDisk(string a, string b) =>
            string.Equals(Path.GetPathRoot(a), Path.GetPathRoot(b), StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>"report.pdf" becomes "report (1).pdf", or the next number that is free.</summary>
    public static string FreeName(string path, Func<string, bool>? isTaken = null)
    {
        string folder = Path.GetDirectoryName(path) ?? "", stem = Path.GetFileNameWithoutExtension(path), ext = Path.GetExtension(path);
        for (int n = 1; ; n++)
        {
            string candidate = Path.Combine(folder, $"{stem} ({n}){ext}");
            if (isTaken?.Invoke(candidate) != true && !File.Exists(SafeCopy.Long(candidate)) && !Directory.Exists(SafeCopy.Long(candidate))) return candidate;
        }
    }
}
