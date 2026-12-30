using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Threading;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>A copy from a phone that goes on in the background. Everything here is used from the thread of the window.</summary>
public sealed class PhoneTask
{
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromMilliseconds(250) };
    private volatile PhoneProgress _last = new();
    private CancellationTokenSource? _cancel;
    private PhoneCopy? _copy;
    private IDisposable? _work;

    public PhoneJournal Journal { get; }
    public PhoneJob Job => Journal.Job;

    /// <summary>The folder with the copies, on whatever letter its disk is now.</summary>
    public string Target { get; private set; }

    /// <summary>The row in the list of all transfers.</summary>
    public TransferJob Row { get; } = new() { Operation = "Phone" };
    public PhoneProgress Now => _last;
    public bool IsRunning => _cancel != null;
    public bool IsPaused { get; private set; }

    /// <summary>Null as long as it goes on.</summary>
    public PhoneEnd? End { get; private set; }

    /// <summary>Whether the copies were compared after they had arrived.</summary>
    public bool IsChecked { get; private set; }

    /// <summary>Files that leave the phone afterwards, when their copies are verified and the user agrees.</summary>
    public bool IsMove { get; set; }

    private readonly TaskCompletionSource<bool> _ended = new();

    /// <summary>Completes when the task has ended for the first time.</summary>
    public Task Ended => _ended.Task;

    /// <summary>Something is different than a moment ago.</summary>
    public event Action? Changed;

    public PhoneTask(PhoneJournal journal)
    {
        Journal = journal;
        Target = Job.Target;
        Row.Title = T("Photos: {0} → {1}", Job.PhoneName, Path.GetFileName(Job.Target.TrimEnd('\\')) is { Length: > 0 } name ? name : Job.Target);
        _timer.Tick += (_, _) => Look();
    }

    public void Start()
    {
        if (IsRunning) return;
        Row.IsDone = Row.IsFailed = IsPaused = Row.IsPaused = false;
        End = null;
        _cancel = new CancellationTokenSource();
        _last = new PhoneProgress { Step = PhoneStep.Listing };
        Journal.GoOn();
        var cancel = _cancel.Token;
        var line = PhoneTasks.LineOf(Job);
        var disk = new PhoneDisk(Job.Target, Job.Volume);
        var copy = _copy = new PhoneCopy(line, disk, Journal, PhoneTasks.Journals(Job.Serial).Where(j => j != Journal).ToList(), cancel) { Compares = Compares, Reserve = PhoneTasks.ReserveOf(disk) / 2 };
        var running = Task.Factory.StartNew(() =>
        {
            IDisposable? awake = null;
            // The computer may sleep while nobody is there to connect the phone or the disk
            using var doing = ProblemLog.Doing("phone");
            copy.Report = p =>
            {
                if (p.Step is PhoneStep.WaitingForPhone or PhoneStep.WaitingForDisk && _last.Step != p.Step) ProblemLog.Error("phone", "phone:" + p.Step, to: Job.Target);
                _last = p;
                if (p.Step is PhoneStep.WaitingForPhone or PhoneStep.WaitingForDisk) { awake?.Dispose(); awake = null; }
                else awake ??= TransferService.StayAwake();
            };
            try { return copy.Run(); }
            finally { awake?.Dispose(); }
        }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
        _timer.Start();
        running.ContinueWith(t =>
        {
            Target = disk.Target;
            Finish(t.IsFaulted ? PhoneEnd.DiskFails : t.Result);
        }, TaskScheduler.FromCurrentSynchronizationContext());
        Look();
    }

    /// <summary>Files that could not be copied.</summary>
    public int Missed => Journal.Entries.Count(e => e.State == PhoneCopyState.Missed);

    private void Finish(PhoneEnd end)
    {
        IsChecked = end == PhoneEnd.Done && _copy!.Checks;
        (_cancel, _copy) = (null, null);
        _timer.Stop();
        _work?.Dispose();
        _work = null;
        PhoneTasks.Release(Job);
        if (IsPaused && end == PhoneEnd.Cancelled)
        {
            Row.IsPaused = true;
            Row.DetailText = T("Paused");
            _timer.Start(); // it goes on when the button in the list is pressed
        }
        else
        {
            End = end;
            if (end is not (PhoneEnd.Done or PhoneEnd.Cancelled)) ProblemLog.Error("phone", "phone:" + end, to: Job.Target);
            Row.Percent = end == PhoneEnd.Done ? 100 : Row.Percent;
            Row.SpeedText = "";
            Row.DetailText = PhoneTexts.EndOf(this);
            if (end == PhoneEnd.Done && Missed == 0) Row.IsDone = true; else Row.IsFailed = true;
            _ended.TrySetResult(true);
            if (Job.BaseFolder != null) PhoneTasks.TellEnded(this);
        }
        Changed?.Invoke();
    }

    /// <summary>A few times in a second, however fast the copy goes.</summary>
    private void Look()
    {
        if (IsCleaning) return;
        if (Row.Cts.IsCancellationRequested && End == null) { Stop(); if (!IsRunning) Finish(PhoneEnd.Cancelled); return; }
        if (!IsRunning) { if (IsPaused && !Row.IsPaused) Start(); return; }
        if (Row.IsPaused && !IsPaused) { Pause(); return; }
        var p = _last;
        bool isWaiting = p.Step is PhoneStep.WaitingForPhone or PhoneStep.WaitingForDisk;
        // An update of the program may be installed while the copy waits; it goes on afterwards
        if (isWaiting) { _work?.Dispose(); _work = null; }
        else _work ??= FileWorkGate.TryEnter();
        if (p.Bytes > 0) Row.Percent = Math.Min(100, p.BytesDone * 100.0 / p.Bytes);
        Row.SpeedText = p.Speed > 0 && !isWaiting ? $"{p.Speed / 1048576:0.0} MB/s" : "";
        Row.DetailText = PhoneTexts.StepOf(p);
        Changed?.Invoke();
    }

    /// <summary>Stops for a while; it also goes on by itself after a new start of the program.</summary>
    public void Pause()
    {
        IsPaused = Row.IsPaused = true;
        _cancel?.Cancel();
    }

    public void GoOn()
    {
        Row.IsPaused = false;
        Start();
    }

    /// <summary>Ends the task. What was copied stays, and it goes on only when the user asks for it.</summary>
    public void Stop()
    {
        IsPaused = false;
        Journal.Stop();
        _cancel?.Cancel();
        if (!IsRunning && End == null) Finish(PhoneEnd.Cancelled);
    }

    // ── Freeing the phone ──

    /// <summary>Files that may be deleted from the phone if the user agrees, as far as it is known without asking the phone.</summary>
    public HashSet<string> MayBeDeleted()
    {
        bool isLocal = new PhoneDisk(Target, Job.Volume).IsLocal;
        var good = new HashSet<string>(StringComparer.Ordinal);
        if (!PhoneRules.ChangesPhones) return good;
        foreach (var unit in PhoneChoice.Units(Journal.Entries.Where(e => !e.IsDeleted).Select(e => new PhoneFile { Path = e.Path, Name = e.Path.Substring(e.Path.LastIndexOf('/') + 1).Split('\n')[0], Size = e.Size })))
            if (unit.Files.All(f => PhoneRules.MayDelete(PhoneClean.FactsOf(Journal.Find(f.Path), Job.Route, isLocal)) == PhoneRules.Allowed)) good.UnionWith(unit.Files.Select(f => f.Path));
        return good;
    }

    /// <summary>The last deleting, whether it goes on or has ended.</summary>
    public PhoneClean? Clean { get; private set; }
    public PhoneCleanEnd? CleanEnd { get; private set; }
    public (int Done, int All) CleanStep { get; private set; }
    public bool IsCleaning { get; private set; }
    private CancellationTokenSource? _cleanCancel;

    /// <param name="confirmed">Exactly what the user has agreed to, this time.</param>
    public async Task DeleteAsync(HashSet<string> confirmed)
    {
        if (IsRunning || IsCleaning) return;
        using var work = FileWorkGate.TryEnter();
        if (work == null) return;
        IsCleaning = true;
        (CleanEnd, CleanStep) = (null, (0, confirmed.Count));
        var cancel = _cleanCancel = new CancellationTokenSource();
        // A connection of its own that may delete, for this time only
        var line = new PhoneLine(() => new CablePhone("", Job.Serial, writes: true));
        var disk = new PhoneDisk(Target, Job.Volume);
        Clean = new PhoneClean(line, disk, Journal, disk.IsLocal, cancel.Token) { Report = (done, all) => CleanStep = (done, all) };
        _timer.Tick += Tell;
        _timer.Start();
        try
        {
            CleanEnd = await Task.Factory.StartNew(() =>
            {
                using var awake = TransferService.StayAwake();
                return Clean.Run(confirmed);
            }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
        }
        finally
        {
            _timer.Tick -= Tell;
            _timer.Stop();
            line.Dispose();
            IsCleaning = false;
        }
        Changed?.Invoke();

        void Tell(object? sender, EventArgs e) => Changed?.Invoke();
    }

    public void StopDeleting() => _cleanCancel?.Cancel();

    /// <summary>Files that were in the folder before are compared with the phone too, the next time that the task runs.</summary>
    public bool Compares { get; set; }

    public void SkipChecks() { if (_copy != null) _copy.Checks = false; }
}

/// <summary>All copies from phones, those of earlier days too.</summary>
public static class PhoneTasks
{
    internal static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "phone");
    private static readonly Dictionary<string, PhoneJournal> Loaded = new(StringComparer.OrdinalIgnoreCase);
    private static readonly Dictionary<string, (PhoneLine Line, int Users)> Lines = new(StringComparer.Ordinal);

    public static List<PhoneTask> All { get; } = new();
    public static event Action<PhoneTask>? Started;

    /// <summary>A copy that was started from a panel has ended.</summary>
    public static event Action<PhoneTask>? PanelTaskEnded;
    internal static void TellEnded(PhoneTask task) => PanelTaskEnded?.Invoke(task);

    public static PhoneTask? RunningWith(string serial) => All.LastOrDefault(t => t.Job.Serial == serial && (t.IsRunning || t.IsPaused));
    public static bool IsAnyRunning => All.Any(t => t.IsRunning);

    // ── The line to a phone, one for all who need it ──

    private static IPhoneSource Connect(string serial, string folder) => folder.Length > 0 ? new FolderPhone(folder) : new CablePhone("", serial);

    internal static PhoneLine LineOf(string serial, string folder)
    {
        lock (Lines)
        {
            var (line, users) = Lines.TryGetValue(serial, out var known) ? known : (new PhoneLine(() => Connect(serial, folder)), 0);
            Lines[serial] = (line, users + 1);
            return line;
        }
    }

    internal static PhoneLine LineOf(PhoneJob job) => LineOf(job.Serial, job.SourceFolder);
    internal static void Release(PhoneJob job) => Release(job.Serial);

    internal static void Release(string serial)
    {
        lock (Lines)
        {
            if (!Lines.TryGetValue(serial, out var known)) return;
            if (known.Users > 1) { Lines[serial] = (known.Line, known.Users - 1); return; }
            Lines.Remove(serial);
            known.Line.Dispose();
        }
    }

    public static long ReserveOf(PhoneDisk disk) =>
        PhoneSpace.ReserveOf(string.Equals(Path.GetPathRoot(disk.Target), Path.GetPathRoot(Environment.SystemDirectory), StringComparison.OrdinalIgnoreCase));

    // ── Journals ──

    /// <summary>All tasks with a phone. Reading them for the first time takes a moment, so it is done in the background.</summary>
    public static List<PhoneJournal> Journals(string serial)
    {
        lock (Loaded)
        {
            if (Directory.Exists(Folder))
                foreach (string path in Directory.GetFiles(Folder, "*.jsonl").Where(p => !Loaded.ContainsKey(p)))
                    try { if (PhoneJournal.Load(path) is { } journal) Loaded[path] = journal; }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            return Loaded.Values.Where(j => j.Job.Serial == serial).OrderByDescending(j => j.Job.Created).ToList();
        }
    }

    public static PhoneTask Begin(PhoneJob job, IEnumerable<PhoneFile> files)
    {
        job.Id = DateTime.Now.ToString("yyyyMMdd-HHmmss") + "-" + Guid.NewGuid().ToString("N").Substring(0, 6);
        job.Created = DateTime.Now;
        PhoneJournal journal;
        lock (Loaded)
        {
            journal = PhoneJournal.Create(Folder, job);
            Loaded[journal.FilePath] = journal;
        }
        journal.Want(files);
        return Begin(journal);
    }

    public static PhoneTask Begin(PhoneJournal journal)
    {
        var task = All.FirstOrDefault(t => t.Journal == journal);
        if (task == null) All.Add(task = new PhoneTask(journal));
        if (!TransferService.Jobs.Contains(task.Row)) TransferService.Jobs.Insert(0, task.Row);
        task.Start();
        Started?.Invoke(task);
        return task;
    }

    /// <summary>The journal ends with a line that says so when the task was finished or stopped, so the rest need not be read.</summary>
    private static bool IsUnfinished(string path)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        file.Position = Math.Max(0, file.Length - 200);
        string end = new StreamReader(file, Encoding.UTF8).ReadToEnd().TrimEnd('\n');
        string last = end.Substring(end.LastIndexOf('\n') + 1);
        return file.Length > 0 && !last.StartsWith("{\"do\":\"finish\"", StringComparison.Ordinal) && !last.StartsWith("{\"do\":\"stop\"", StringComparison.Ordinal);
    }

    private static bool _isLooking;

    /// <summary>
    /// Goes on with what a closed program or a switched off computer has interrupted, as soon as the same phone and the same
    /// disk are there.
    /// </summary>
    public static async Task ResumeAsync()
    {
        if (_isLooking) return;
        _isLooking = true;
        try
        {
            var ready = await Task.Run(() =>
            {
                var found = new List<PhoneJournal>();
                if (!Directory.Exists(Folder)) return found;
                foreach (string path in Directory.GetFiles(Folder, "*.jsonl"))
                    try
                    {
                        PhoneJournal? journal;
                        lock (Loaded)
                        {
                            if (Loaded.ContainsKey(path) || !IsUnfinished(path)) continue;
                            if ((journal = PhoneJournal.Load(path)) == null) continue;
                            if (new PhoneDisk(journal.Job.Target, journal.Job.Volume).IsHere() && IsConnected(journal.Job)) { Loaded[path] = journal; found.Add(journal); }
                            else journal.Dispose();
                        }
                    }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
                return found;
            });
            foreach (var journal in ready) Begin(journal);
        }
        finally { _isLooking = false; }
    }

    private static bool IsConnected(PhoneJob job)
    {
        try
        {
            using var source = Connect(job.Serial, job.SourceFolder);
            return source.Serial == job.Serial && source.Look() == PhoneState.Ready;
        }
        catch (PhoneException) { return false; }
    }

    /// <summary>After a disk was taken out. What was read from it before is not known any more.</summary>
    public static void ForgetChecks()
    {
        List<PhoneJournal> all;
        lock (Loaded) all = Loaded.Values.ToList();
        foreach (var j in all.Where(j => j.Entries.Any(e => e.IsCheckedNow) && !new PhoneDisk(j.Job.Target, j.Job.Volume).IsHere())) j.ForgetChecks();
    }

    /// <summary>Before the program ends: the phone finishes the piece that it is sending now.</summary>
    public static void Close()
    {
        List<PhoneLine> lines;
        lock (Lines) lines = Lines.Values.Select(l => l.Line).ToList();
        foreach (var line in lines) line.Dispose();
        foreach (var line in lines) line.WaitForEnd(TimeSpan.FromSeconds(2));
    }
}

/// <summary>Sentences about phones.</summary>
internal static class PhoneTexts
{
    public static string Size(long bytes) => FileEntryItem.FormatBytes(bytes);

    public static string Left(TimeSpan? left)
    {
        if (left is not { } t) return "";
        string time = t.TotalMinutes < 1 ? T("less than a minute") : t.TotalMinutes < 60 ? $"{Math.Ceiling(t.TotalMinutes):0} min" : $"{(int)t.TotalHours} h {t.Minutes} min";
        return T("about {0} left", time);
    }

    public static string CountOf(PhoneProgress p) => $"{T("files: {0} of {1}", p.FilesDone.ToString("N0"), p.Files.ToString("N0"))}  •  {Size(p.BytesDone)} / {Size(p.Bytes)}";

    public static string StepOf(PhoneProgress p) => p.Step switch
    {
        PhoneStep.Listing => T("Reading the list of photos…"),
        PhoneStep.WaitingForPhone => Missing(p.Missing),
        PhoneStep.WaitingForDisk => T("The disk with the copies is not there. Connect it and copying continues by itself."),
        PhoneStep.Checking => $"{T("Verifying the copy")}  •  {CountOf(p)}  •  {Left(p.Left)}".TrimEnd(' ', '•'),
        _ => $"{CountOf(p)}  •  {Left(p.Left)}".TrimEnd(' ', '•')
    };

    public static string Missing(PhoneState state) => state switch
    {
        PhoneState.Stuck => T("The phone has stopped answering. Unplug the cable, wait 5 seconds and plug it in again. Nothing is lost."),
        PhoneState.Charging => T("The phone is charging but not sharing its files. Unlock it, tap the USB message and choose “File transfer”."),
        PhoneState.Locked => T("Unlock the phone and tap “Trust” if it asks."),
        PhoneState.Busy => T("Another program is using the phone. Close Photos, Smart Switch or an Explorer window with the phone."),
        _ => T("The phone was disconnected. Plug it in and copying continues by itself.")
    };

    public static string EndOf(PhoneTask task) => task.End switch
    {
        PhoneEnd.Cancelled => T("Cancelled"),
        PhoneEnd.Full => T("The disk is full. What was copied stays."),
        PhoneEnd.DiskLies => T("The disk does not store files correctly. Do not delete anything from the phone and choose another disk."),
        PhoneEnd.DiskFails => T("Nothing can be saved on the disk now. Check its cable and whether it is protected against writing. What was copied stays."),
        _ => task.Missed > 0 ? T("Not copied: {0}", task.Missed.ToString("N0")) : T("Done")
    };

    /// <summary>Why a file was not copied, or was not deleted.</summary>
    public static string Reason(string reason) => reason switch
    {
        PhoneReason.Silent => T("The phone did not answer."),
        PhoneReason.Busy => T("Another program is reading from the phone now."),
        PhoneReason.Ended => T("The phone did not send the file to the end."),
        PhoneReason.Size => T("The phone sent more than the size of the file."),
        PhoneReason.Cloud => T("The phone has no content for this file. The original is probably only in iCloud."),
        PhoneReason.Gone => T("The phone does not show this file any more. “Retry failed” looks for it again."),
        PhoneReason.Changed => T("The file changed on the phone during copying."),
        PhoneReason.Different => T("The file was different in every reading."),
        PhoneReason.Away => T("The phone was not connected."),
        PhoneReason.Taken => T("Something with this name is already there."),
        PhoneReason.Full => T("There is not enough space on the phone."),
        PhoneReason.Refused => T("The phone refused this change. What was there is still there."),
        PhoneReason.NotEmpty => T("There is something in this folder. Open it and select the files."),
        "#telefon-zmieniony" => T("It changed on the phone after copying."),
        "#kopia-zmieniona" or "#kopia-inna" => T("The copy on the disk has changed."),
        "#kopia-niesprawdzona" => T("The copy was not verified."),
        "#niejednoznaczny" => T("The phone has several files with this name."),
        "#para" => T("A file that belongs to it has no verified copy."),
        "#odmowa" => T("The phone refused to delete it."),
        "#przerwane" => T("Deleting was interrupted, and the file is still there."),
        _ when reason.StartsWith("#", StringComparison.Ordinal) => T("There is no verified copy."),
        _ => reason
    };
}
