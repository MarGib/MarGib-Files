using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Threading;
using MarGibFiles.Backups;
using MarGibFiles.Websites;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>What one cloud has to say, in a word, with the color of it and an explanation.</summary>
public readonly struct BackupStanding
{
    public BackupStanding(string word, string color, string sign, string about) => (Word, Color, Sign, About) = (word, color, sign, about);
    public readonly string Word, Color, Sign, About;
    public bool IsBad => Color == "AccentRed";
}

/// <summary>Files on their way into the clouds.</summary>
public sealed class BackupRun
{
    public BackupRun(List<BackupTask> tasks) => (Tasks, All) = (tasks, Math.Max(1, tasks.Sum(t => t.Size)));
    public readonly List<BackupTask> Tasks;
    public readonly long All;
    public readonly CancellationTokenSource Stop = new();
    public readonly ManualResetEventSlim Goes = new(true);
    public BackupCopy? Copy;
    public long Moved;
    public int Finished;
    public string Name = "";
    public int Left => Tasks.Count - Finished;
}

/// <summary>A backup that the program works with. Used only on the thread of the windows.</summary>
public sealed class BackupState
{
    private static readonly int[] Asks = { 5, 15, 60, 300 };

    /// <summary>Whoever works with the records of this backup holds it.</summary>
    private readonly SemaphoreSlim _busy = new(1);
    private CancellationTokenSource? _looking;
    private Encryption.Key? _key;
    private BackupEyes? _eyes;
    private bool _isToldSoon;
    private int _asking, _found;

    public BackupState(Backup plan)
    {
        Plan = plan;
        Diary = new BackupDiary(plan.OwnMemory);
        Left = new int[plan.Targets.Count];
        Watch();
    }

    public Backup Plan { get; private set; }
    public BackupDiary Diary { get; }
    public BackupSurvey? Survey { get; private set; }
    public BackupRun? Run { get; private set; }

    /// <summary>Files that the program of each cloud has not sent yet.</summary>
    public int[] Left { get; private set; }

    /// <summary>Why the last look has failed.</summary>
    public string Problem { get; private set; } = "";
    public DateTime Tried;

    /// <summary>Nobody is asked for the password twice by itself.</summary>
    public bool HasAsked;

    /// <summary>Kept only as long as the program runs.</summary>
    public string? Password { get; private set; }
    public bool IsLocked => Plan.IsEncrypted && _key == null;
    public bool IsLooking => _looking != null;
    public string LookText => _found > 0 ? T("Comparing with the clouds…") + " " + T("files: {0}", _found.ToString("N0")) : T("Comparing with the clouds…");
    public DateTime LastChange => _eyes?.LastChange ?? DateTime.MinValue;

    /// <summary>Something is different now.</summary>
    public event Action? Changed;
    public void Tell() => Changed?.Invoke();

    private void TellSoon()
    {
        if (_isToldSoon) return;
        _isToldSoon = true;
        System.Windows.Application.Current?.Dispatcher.BeginInvoke(new Action(async () =>
        {
            await Task.Delay(150);
            _isToldSoon = false;
            Changed?.Invoke();
        }));
    }

    // ── Its life ──

    private void Watch()
    {
        _eyes?.Dispose();
        _eyes = Plan is { When: BackupWhen.AfterChanges, IsApproved: true, IsPaused: false } ? new BackupEyes(Plan) : null;
    }

    public void Use(Backup plan)
    {
        var old = Plan;
        Plan = plan;
        if (old.Salt != plan.Salt) (_key, Password) = (null, null);
        if (!old.IsSameWork(plan)) (Survey, Left) = (null, new int[plan.Targets.Count]);
        Watch();
        Changed?.Invoke();
    }

    public void SetKey(Encryption.Key key, string password) => (_key, Password) = (key, password);

    /// <summary>The program ends, or the backup leaves the list.</summary>
    public void Stop()
    {
        _asking++;
        _eyes?.Dispose();
        _looking?.Cancel();
        if (Run is { } run) { run.Goes.Set(); if (run.Copy != null) run.Copy.Ends = true; }
    }

    // ── Work with the records ──

    /// <summary>Does something with the records of all clouds when nobody else does, on a thread of its own.</summary>
    /// <param name="isQuiet">Behind everything else that the computer does.</param>
    public async Task<T> DoAsync<T>(Func<Backup, List<WebBooks>, T> work, bool isQuiet = false)
    {
        await _busy.WaitAsync();
        try
        {
            var plan = Plan;
            return await Task.Factory.StartNew(() =>
            {
                if (isQuiet) SetThreadPriority(GetCurrentThread(), BackgroundBegin);
                try { return work(plan, plan.Targets.Select(t => new WebBooks(plan.MemoryOf(t))).ToList()); }
                finally { if (isQuiet) SetThreadPriority(GetCurrentThread(), BackgroundEnd); }
            }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
        }
        finally { _busy.Release(); }
    }

    private const int BackgroundBegin = 0x10000, BackgroundEnd = 0x20000;
    [DllImport("kernel32.dll")] private static extern IntPtr GetCurrentThread();
    [DllImport("kernel32.dll")] private static extern bool SetThreadPriority(IntPtr thread, int priority);

    public void CancelLook() => _looking?.Cancel();

    /// <summary>Looks what differs. Nothing is changed by it.</summary>
    /// <returns>Null when it was stopped or did not work.</returns>
    public async Task<BackupSurvey?> LookAsync(bool isQuiet = false)
    {
        if (IsLooking || Run != null) return null;
        var stop = _looking = new CancellationTokenSource();
        (Problem, _found) = ("", 0);
        Changed?.Invoke();
        try
        {
            Survey = await DoAsync((plan, books) =>
            {
                BackupCopy.Repair(plan, books);
                return BackupLook.Survey(plan, books, n => { _found = n; TellSoon(); }, stop.Token);
            }, isQuiet);
            // What was confirmed once does not hold for a file that is gone
            var gone = Plan.Targets.Where((t, i) => Survey.Missing.ElementAtOrDefault(i) > 0 && Diary.Of(t).IsSent).ToList();
            foreach (var target in gone) Diary.Of(target).IsSent = false;
            if (gone.Count > 0) Diary.Save();
            return Survey;
        }
        catch (OperationCanceledException) { return null; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Problem = ex.Message; return null; }
        finally
        {
            _looking = null;
            Changed?.Invoke();
        }
    }

    /// <summary>What would be copied without a question.</summary>
    public static List<BackupTask> TasksOf(BackupSurvey survey) => survey.Rows.SelectMany(r => Enumerable.Range(0, r.Cells.Length).Where(i => r.Cells[i]?.IsToCopy == true).Select(i => new BackupTask(r, i))).ToList();

    /// <param name="retires">Moves copies of deleted files to the earlier versions.</param>
    /// <param name="begun">Gets the run once it can be followed.</param>
    public async Task<BackupRun?> CopyAsync(List<BackupTask> tasks, bool isQuiet, bool retires = false, Action<BackupRun>? begun = null)
    {
        if (Run != null || IsLooking) return null;
        var run = Run = new BackupRun(tasks);
        _asking++;
        begun?.Invoke(run);
        Changed?.Invoke();
        string end = "";
        bool isStopped = false;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(500) };
        timer.Tick += (_, _) => Changed?.Invoke();
        timer.Start();
        try
        {
            // Now, and not after the copying: it can be stopped, also together with the program
            foreach (int cloud in tasks.Select(t => t.Cloud).Distinct()) Diary.Of(Plan.Targets[cloud]).IsSent = false;
            Diary.Save();
            if (tasks.Count > 0)
                await DoAsync((plan, books) =>
                {
                    using var awake = TransferService.StayAwake();
                    var copy = run.Copy = new BackupCopy(plan, books, _key, run.Stop.Token)
                    {
                        Moved = n => { Interlocked.Add(ref run.Moved, n); run.Goes.Wait(run.Stop.Token); },
                        Begun = t => { run.Name = t.Row.Path; run.Goes.Wait(run.Stop.Token); },
                        Finished = _ => Interlocked.Increment(ref run.Finished)
                    };
                    if (retires) copy.Retire(tasks); else copy.Run(tasks);
                    return true;
                }, isQuiet);
        }
        catch (OperationCanceledException) { isStopped = true; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { end = ex.Message; }
        finally
        {
            Run = null;
            timer.Stop();
        }
        await LookAsync(isQuiet);
        if (isStopped)
        {
            _ = FollowSendingAsync();
            return run;
        }
        for (int i = 0; i < Plan.Targets.Count; i++)
        {
            var failed = tasks.FirstOrDefault(t => t.Cloud == i && !t.IsDone);
            string why = end.Length > 0 ? end : failed != null ? $"{failed.Row.Path}: {Say(failed.Stop, i, failed.Said)}" : Survey?.Clouds.ElementAtOrDefault(i) is { } stop and not BackupStop.None ? Say(stop, i) : "";
            Diary.Write(Plan.Targets[i], why, DateTime.UtcNow);
        }
        Changed?.Invoke();
        _ = FollowSendingAsync();
        return run;
    }

    /// <summary>The same for all clouds.</summary>
    public void WriteDown(string why)
    {
        foreach (var target in Plan.Targets) Diary.Write(target, why, DateTime.UtcNow);
        Changed?.Invoke();
    }

    // ── What the programs of the clouds do with it ──

    /// <summary>Asks them from time to time until they have sent everything.</summary>
    public async Task FollowSendingAsync()
    {
        int own = ++_asking;
        for (int n = 0; own == _asking; n++)
        {
            var plan = Plan;
            var waits = plan.Targets.Select(t => !t.IsDisk && !Diary.Of(t).IsSent && Diary.Of(t).Done > default(DateTime)).ToArray();
            if (!waits.Any(w => w)) return;
            int[] left;
            try { left = await DoAsync((_, books) => plan.Targets.Select((t, i) => !waits[i] ? 0 : LeftIn(plan, t, books[i])).ToArray(), isQuiet: true); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return; }
            if (own != _asking || Plan != plan) return;
            for (int i = 0; i < left.Length; i++) if (waits[i] && left[i] == 0) Diary.Of(plan.Targets[i]).IsSent = true;
            Left = left.Select(l => Math.Max(0, l)).ToArray();
            Diary.Save();
            Changed?.Invoke();
            if (!left.Any(l => l > 0)) return;
            await Task.Delay(TimeSpan.FromSeconds(Asks[Math.Min(n, Asks.Length - 1)]));
        }
    }

    /// <returns>-1 when this cloud does not tell.</returns>
    public static int LeftIn(Backup plan, BackupTarget target, WebBooks books)
    {
        if (!BackupDisk.TellsItself(target.Path)) return -1;
        int left = 0, files = 0;
        foreach (var sent in books.AllSent.Values.Where(s => s.There.Size >= 0))
        {
            string file = plan.PathThere(target, sent.PathThere);
            files++;
            // A file that is not there any more was not confirmed either
            if (!BackupDisk.IsSent(file)) left++;
            else if (plan.FreesSpace && !new DirectoryEntry("", File.GetAttributes(SafeCopy.Long(file)), 0, 0).IsCloudOnly)
                try { BackupDisk.Keep(file, isHere: false); }
                catch (IOException) { } // it stays here as well
        }
        return files == 0 ? -1 : left;
    }

    // ── What is said about it ──

    public bool NeedsUser => Survey is { } s && (s.Alarm != null || s.ToDecide > 0 || s.Secrets.Count > 0 && Plan.CopiesSecrets == null || s.Clouds.Contains(BackupStop.Emptied) || s.Clouds.Contains(BackupStop.OtherPassword));

    public string AlarmText => Survey?.Alarm is not { } a ? "" : a.Ending.Length > 0 ? T("{0} files have got the new ending “{1}” at once. If it was not you, copy nothing and check this computer.", a.Files.ToString("N0"), a.Ending)
        : T("{0} of {1} files have changed at once. If it was not you, copy nothing and check this computer.", a.Files.ToString("N0"), a.Of.ToString("N0"));

    /// <summary>Folders and clouds that were not compared.</summary>
    public string WaitText => Survey is not { } s ? "" : string.Join("\n", s.Away.Select(f => T("The folder “{0}” is not there or it is empty. Its copy stays as it was.", f.Name))
        .Concat(Enumerable.Range(0, s.Clouds.Length).Where(n => s.Clouds[n] != BackupStop.None).Select(n => (s.Clouds[n] == BackupStop.Denied ? Plan.Targets[n].Name + ": " : "") + Say(s.Clouds[n], n))));

    public string Say(BackupStop stop, int cloud, string said = "") => stop switch
    {
        BackupStop.NoCloud => T("The folder of {0} is not there, the copy waits.", Plan.Targets[cloud].Name),
        BackupStop.Emptied => T("The copy is no longer in {0}. Check whether its program is signed in.", Plan.Targets[cloud].Name),
        BackupStop.OtherPassword => T("The folder of this copy in {0} holds files with another password. Nothing is copied there. Change the password, and a new folder begins.", Plan.Targets[cloud].Name),
        BackupStop.Full => T("There is not enough space for it."),
        BackupStop.ChangedThere => T("It has changed in the cloud in the meantime."),
        BackupStop.ChangedHere => T("The file was changing while it was being copied."),
        BackupStop.Busy => T("Another program is using it."),
        BackupStop.Denied => T("You have no permission for that."),
        BackupStop.BadName => T("Names that {0} does not take", Plan.Targets[cloud].Service),
        BackupStop.Gone => T("It does not exist any more."),
        BackupStop.OnlyInCloud => T("Its content is not on this computer."),
        _ => said
    };

    public BackupStanding StandingOf(int n)
    {
        var target = Plan.Targets[n];
        var page = Diary.Of(target);
        if (Run is { } run) return new(T("copying: {0} left", run.Left.ToString("N0")), "AccentAmber", "↑", run.Name);
        if (Survey?.Clouds.ElementAtOrDefault(n) is { } stop and not BackupStop.None) return new(T("waits"), "AccentRed", "!", Say(stop, n));
        if (page.Failing != default) return new(T("not copied"), "AccentRed", "!", page.Why);
        if (page.Done == default) return new(T("not copied yet"), "TextSecondary", "–", T("The first copy begins in the preview."));
        if (Survey == null) return new(T("The clouds were not checked.").TrimEnd('.', '。'), "TextSecondary", "–", "");
        if (Survey.Missing.ElementAtOrDefault(n) is > 0 and var missing)
            return new(T("waits"), "AccentAmber", "!", T("files: {0}", missing.ToString("N0")) + (Survey.Refused.Exists(r => r.EndsWith("\t" + target.Name, StringComparison.Ordinal)) ? "\n" + T("Names that {0} does not take", target.Service) : ""));
        if (page.IsSent) return new(T("sent"), "AccentGreen", "✓", T("{0} has confirmed it.", target.Service));
        if (Left[n] > 0) return new(T("sending: {0} left", Left[n].ToString("N0")), "AccentAmber", "↑", T("Copied to its folder. The program of {0} sends it.", target.Service));
        return new(T("copied|files"), "TextSecondary", "✓", T("This program does not tell others whether it has sent the files. Look at its icon."));
    }

    /// <summary>The sign in the sidebar and its color.</summary>
    public (string Sign, string Color) Sign
    {
        get
        {
            if (Plan.IsPaused) return ("❚❚", "AccentAmber");
            int left = Run?.Left ?? Left.DefaultIfEmpty().Max();
            if (left > 0) return ("↑ " + left.ToString("N0"), "AccentAmber");
            return !Plan.IsApproved || NeedsUser || Plan.Targets.Any(t => Diary.Of(t).Failing != default) ? ("!", "AccentRed") : ("", "");
        }
    }

    public string About() => string.Join("\n", Plan.Targets.Select((t, n) => $"{t.Name}: {StandingOf(n).Word}"));
}

/// <summary>All backups, and the clock that starts them.</summary>
internal static class BackupService
{
    private static readonly List<BackupState> States = new();
    private static Projects? _projects;
    private static DispatcherTimer? _clock;
    private static readonly DateTime Start = DateTime.UtcNow;

    public static event Action<BackupState>? StateChanged;

    /// <summary>The list is another one now.</summary>
    public static event Action? ListChanged;

    /// <summary>A copy is due, and nobody has asked for it.</summary>
    public static Func<BackupState, Task>? Due;

    public static IReadOnlyList<BackupState> All => States;

    public static void Open(Projects projects)
    {
        _projects = projects;
        foreach (var plan in projects.Backups) _ = Add(plan).FollowSendingAsync();
        Think();
    }

    private static BackupState Add(Backup plan)
    {
        var state = new BackupState(plan);
        state.Changed += () => StateChanged?.Invoke(state);
        States.Add(state);
        return state;
    }

    /// <summary>Nothing runs for somebody who has no backups.</summary>
    private static void Think()
    {
        if (States.Count == 0 || _clock != null) return;
        _clock = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromSeconds(30) };
        _clock.Tick += async (_, _) =>
        {
            if (States.Count == 0) { _clock!.Stop(); _clock = null; return; }
            // One after another, so that the disk is not asked by several
            if (States.Any(s => s.Run != null || s.IsLooking) || States.FirstOrDefault(IsDue) is not { } state || BackupTime.IsBatteryLow || await Task.Run(() => BackupTime.IsMetered)) return;
            state.Tried = DateTime.UtcNow;
            if (Due != null) await Due(state);
        };
        _clock.Start();
    }

    private static bool IsDue(BackupState s) => BackupTime.IsDue(s.Plan, s.Diary, Start, s.Tried, s.LastChange, DateTime.UtcNow);

    private const string Folders = "backup-folders.txt";

    /// <summary>All folders that copies have ever had. A cloud that is away cannot tell what lies in it.</summary>
    public static List<string> UsedFolders => OwnFiles.Read(Folders).Concat(All.Select(s => s.Plan.Folder)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();

    public static BackupState Put(Backup plan)
    {
        if (!OwnFiles.Read(Folders).Contains(plan.Folder, StringComparer.OrdinalIgnoreCase)) OwnFiles.Write(Folders, UsedFolders.Append(plan.Folder).Distinct(StringComparer.OrdinalIgnoreCase));
        _projects!.Put(plan);
        var state = States.Find(s => s.Plan.Id == plan.Id);
        if (state == null) state = Add(plan); else state.Use(plan);
        Think();
        ListChanged?.Invoke();
        return state;
    }

    /// <summary>Only the program forgets it. What is in the clouds stays there.</summary>
    public static async Task RemoveAsync(BackupState state)
    {
        state.Stop();
        state.Run?.Stop.Cancel();
        States.Remove(state);
        _projects!.Remove(state.Plan);
        ListChanged?.Invoke();
        CredentialStore.Delete(CredentialStore.TargetOf(state.Plan.Id));
        await state.DoAsync((plan, _) =>
        {
            try { Directory.Delete(plan.OwnMemory, true); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            return true;
        });
    }

    /// <summary>The file that is being copied is finished when that does not take long. The rest comes the next time.</summary>
    public static void Close()
    {
        const int longest = 3000;
        var runs = States.Select(s => s.Run).OfType<BackupRun>().ToList();
        foreach (var state in States) state.Stop();
        _clock?.Stop();
        var clock = System.Diagnostics.Stopwatch.StartNew();
        foreach (var run in runs)
        {
            while (run.Copy?.IsWorking == true && clock.ElapsedMilliseconds < longest) Thread.Sleep(20);
            run.Stop.Cancel();
            for (int n = 0; run.Copy?.IsWorking == true && n < 50; n++) Thread.Sleep(20);
        }
    }
}
