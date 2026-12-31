using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Threading;
using MarGibFiles.Backups;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles;

/// <summary>Backups in the sidebar, and what the program does with them by itself.</summary>
public partial class MainWindow
{
    internal const string IconBackup = "M12,3 L20,6 V11.5 C20,16.5 16.6,19.9 12,21.5 C7.4,19.9 4,16.5 4,11.5 V6 Z M8.3,12 L11,14.7 L15.9,9.6";

    private readonly Dictionary<BackupState, BackupWindow> _backupWindows = new();
    private readonly Dictionary<BackupState, (Button Row, TextBlock Mark)> _backupRows = new();

    private void StartBackups()
    {
        BackupService.StateChanged += ShowBackupSign;
        BackupService.ListChanged += BuildSidebar;
        BackupService.Due = CopyByItselfAsync;
        BackupService.Open(MyProjects);
        if (BackupService.All.Count > 0) BuildSidebar();
    }

    // ── In the sidebar ──

    private void AddBackups()
    {
        _backupRows.Clear();
        if (BackupService.All.Count == 0) return;
        AddHeading(T("Backups")).MouseRightButtonUp += (_, e) =>
        {
            e.Handled = true;
            var menu = new System.Windows.Controls.ContextMenu();
            AddMenuItem(menu, T("Backup to Clouds…"), () => { NewBackup(null); return Task.CompletedTask; });
            menu.IsOpen = true;
        };
        foreach (var state in BackupService.All)
        {
            var mark = Ui.Text("", size: 11.5);
            (mark.Margin, mark.VerticalAlignment) = (new Thickness(7, 0, 0, 0), VerticalAlignment.Center);
            DockPanel.SetDock(mark, Dock.Right);
            var row = MakeRow(new DockPanel { Children = { mark, RowContent(IconBackup, state.Plan.Name) } }, "", state.Plan.Name);
            row.ToolTipOpening += (_, _) => row.ToolTip = state.About();
            row.Click += (_, _) => ShowBackupState(state, row);
            row.MouseRightButtonUp += (_, e) =>
            {
                e.Handled = true;
                var menu = new System.Windows.Controls.ContextMenu();
                AddMenuItem(menu, T("Copy Now"), () => CopyNowAsync(state));
                AddMenuItem(menu, T("Preview…"), () => { OpenBackup(state); return Task.CompletedTask; });
                AddMenuItem(menu, T(state.Plan.IsPaused ? "Resume" : "Pause"), () => { PauseBackup(state); return Task.CompletedTask; });
                menu.Items.Add(new Separator());
                FillBackupMenu(menu, state, this, isShort: true);
                menu.IsOpen = true;
            };
            _backupRows[state] = (row, mark);
            _sidebarRows.Add((row, ""));
            SidebarStack.Children.Add(row);
            ShowBackupSign(state);
        }
    }

    internal void FillBackupMenu(System.Windows.Controls.ContextMenu menu, BackupState state, Window owner, bool isShort = false)
    {
        if (!isShort) AddMenuItem(menu, T(state.Plan.IsPaused ? "Resume" : "Pause"), () => { PauseBackup(state); return Task.CompletedTask; });
        else AddMenuItem(menu, T("Restore…"), () => { BackupRestoreWindow.Show(this, owner, state, 0, null, null); return Task.CompletedTask; });
        AddMenuItem(menu, T("Settings of the Backup…"), () => { EditBackup(owner, state); return Task.CompletedTask; });
        AddMenuItem(menu, T("Remove from List"), () => ForgetBackupAsync(owner, state));
    }

    private void ShowBackupSign(BackupState state)
    {
        if (!_backupRows.TryGetValue(state, out var row)) return;
        var (sign, color) = state.Sign;
        if (row.Mark.Text == sign) return;
        row.Mark.Text = sign;
        if (color.Length > 0) row.Mark.SetResourceReference(TextBlock.ForegroundProperty, color);
        System.Windows.Automation.AutomationProperties.SetHelpText(row.Row, state.About());
    }

    /// <summary>The small window with the state of each cloud.</summary>
    private void ShowBackupState(BackupState state, Button row)
    {
        var popup = new Popup { PlacementTarget = row, Placement = PlacementMode.Bottom, HorizontalOffset = 20, StaysOpen = false, AllowsTransparency = true };
        var all = new StackPanel { Width = 380 };
        var frame = new Border { Child = all, CornerRadius = new CornerRadius(9), BorderThickness = new Thickness(1), Padding = new Thickness(14, 11, 14, 12) };
        frame.SetResourceReference(Border.BackgroundProperty, "BgPopup");
        frame.SetResourceReference(Border.BorderBrushProperty, "BorderControl");
        System.Windows.Documents.TextElement.SetFontFamily(frame, FontFamily);
        popup.Child = frame;

        void Fill()
        {
            all.Children.Clear();
            var plan = state.Plan;
            var last = Ui.Note(state.Diary.Last(plan) is { Ticks: > 0 } at ? Ui.When(at) : "");
            var name = Ui.Text(plan.Name, size: 14, bold: true);
            (name.TextWrapping, name.TextTrimming, last.VerticalAlignment) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, VerticalAlignment.Center);
            all.Children.Add(Beside(name, last));
            for (int n = 0; n < plan.Targets.Count; n++)
            {
                var standing = state.StandingOf(n);
                var line = Beside(Ui.Text(plan.Targets[n].Name, bold: true), Ui.Text(standing.Word + "  " + standing.Sign, standing.Color));
                line.Margin = new Thickness(0, 9, 0, 0);
                all.Children.Add(line);
                if (standing.About.Length > 0) all.Children.Add(Ui.Note(standing.About));
            }
            if (state.NeedsUser)
            {
                var warning = Ui.Text(state.AlarmText is { Length: > 0 } alarm ? alarm : T("The copy waits for your decision."));
                var bar = new Border { Child = warning, Padding = new Thickness(10, 6, 10, 7), Margin = new Thickness(0, 10, 0, 0), CornerRadius = new CornerRadius(6) };
                bar.SetResourceReference(Border.BackgroundProperty, "CmpDiffBg");
                all.Children.Add(bar);
            }
            Button Make(string title, Action action, bool main = false)
            {
                var b = Ui.Button(this, T(title), () => { popup.IsOpen = false; action(); }, main);
                (b.MinWidth, b.IsDefault, b.Padding) = (0, false, new Thickness(13, 6, 13, 7));
                return b;
            }
            var acts = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(-8, 12, 0, 0) };
            acts.Children.Add(state.Run != null ? Make("Stop", () => StopBackup(state)) : Make("Copy Now", () => _ = CopyNowAsync(state), main: true));
            acts.Children.Add(Make("Preview…", () => OpenBackup(state)));
            acts.Children.Add(Make(plan.IsPaused ? "Resume" : "Pause", () => PauseBackup(state)));
            all.Children.Add(acts);
        }
        static DockPanel Beside(TextBlock left, TextBlock right)
        {
            right.Margin = new Thickness(12, 0, 0, 0);
            DockPanel.SetDock(right, Dock.Right);
            return new DockPanel { Children = { right, left } };
        }
        // Only the words: buttons that are made again would lose the keyboard
        string shown = "";
        void OnChange()
        {
            string now = state.About() + state.Plan.IsPaused + (state.Run != null) + state.NeedsUser;
            if (now == shown) return;
            bool hadKeys = frame.IsKeyboardFocusWithin;
            shown = now;
            Fill();
            if (hadKeys) Focus();
        }
        void Focus() => popup.Dispatcher.BeginInvoke(DispatcherPriority.Input, new Action(() => frame.MoveFocus(new TraversalRequest(FocusNavigationDirection.First))));
        state.Changed += OnChange;
        popup.Closed += (_, _) => { state.Changed -= OnChange; row.Focus(); };
        frame.PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) { popup.IsOpen = false; e.Handled = true; } };
        OnChange();
        popup.IsOpen = true;
        Focus();
    }

    // ── What the user can do with one ──

    /// <param name="cloud">From the menu of a cloud, which is chosen then.</param>
    internal void NewBackup(string? cloud)
    {
        var folders = cloud != null || ActiveTab.Place != null ? new List<string>() : GetSelectedItems(ActiveGrid).Where(i => i.IsDirectory && !i.IsParentEntry).Select(i => i.FullPath).ToList();
        string name = folders.Count > 0 ? Path.GetFileName(folders[0].TrimEnd('\\')) : T("My files");
        var plan = Backup.Of(name.Length > 0 ? name : folders[0], Path.Combine(Backup.FolderName(T("Backups")), Backup.FolderName(Environment.MachineName), Backup.FolderName(name)), Backup.FolderName(T("Earlier Versions")), folders);
        AskAboutBackup(this, plan, null, cloud);
    }

    internal void EditBackup(Window owner, BackupState state)
    {
        if (state.Run != null) { DialogsService.ShowInfo(owner, state.Plan.Name, T("Files are still being copied.")); return; }
        AskAboutBackup(owner, state.Plan, state, null);
    }

    private async void AskAboutBackup(Window owner, Backup plan, BackupState? state, string? cloud)
    {
        if (BackupDialog.Ask(owner, plan, state == null, cloud, BackupService.All.Select(s => s.Plan.Folder).ToList(), BackupService.UsedFolders) is not { } wish) return;
        if (wish.Key != null)
            try { await Task.Run(() => BackupPassword.Keep(wish.Plan, wish.Key)); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(owner, wish.Plan.Name, ex.Message, "⚠", "#F59E0B"); return; }
        if (wish.IsOther && state != null)
        {
            if (_backupWindows.TryGetValue(state, out var window)) window.Close();
            await BackupService.RemoveAsync(state);
        }
        var now = BackupService.Put(wish.Plan);
        if (wish.Key != null)
        {
            now.SetKey(wish.Key, wish.Password);
            if (wish.Remembers) CredentialStore.Write(CredentialStore.TargetOf(wish.Plan.Id), Environment.UserName, wish.Password);
        }
        // A new one begins in the preview, and so does one that copies other things now
        if (state == null || wish.IsOther) OpenBackup(now);
        else if (now.Survey == null && _backupWindows.ContainsKey(now)) await now.LookAsync();
    }

    internal void OpenBackup(BackupState state)
    {
        if (!_backupWindows.TryGetValue(state, out var window))
        {
            window = _backupWindows[state] = new BackupWindow(this, state);
            window.Closed += (_, _) => _backupWindows.Remove(state);
            window.Show();
        }
        if (window.WindowState == WindowState.Minimized) window.WindowState = WindowState.Normal;
        window.Activate();
    }

    private static void PauseBackup(BackupState state)
    {
        BackupService.Put(state.Plan.With(isPaused: !state.Plan.IsPaused));
        if (state.Run is not { } run) return;
        if (state.Plan.IsPaused) run.Goes.Reset(); else run.Goes.Set();
    }

    private static void StopBackup(BackupState state)
    {
        state.Run?.Stop.Cancel();
        state.CancelLook();
    }

    private async Task ForgetBackupAsync(Window owner, BackupState state)
    {
        string places = string.Join("\n", state.Plan.Targets.Select(t => state.Plan.BaseOf(t)));
        if (!DialogsService.ShowConfirm(owner, state.Plan.Name, T("Remove the backup “{0}” from the list?", state.Plan.Name) + "\n\n" + T("The copies stay in the clouds. You find them here:") + "\n" + places, yes: T("Remove"), enterCancels: true)) return;
        if (_backupWindows.TryGetValue(state, out var window)) window.Close();
        await BackupService.RemoveAsync(state);
    }

    // ── The password ──

    /// <summary>Asks for the password of an encrypted backup when it is not known in this run and was not kept.</summary>
    internal async Task<bool> UnlockAsync(Window owner, BackupState state)
    {
        if (!state.IsLocked) return true;
        var plan = state.Plan;
        string? password = CredentialStore.Read(CredentialStore.TargetOf(plan.Id));
        for (bool isKept = password != null; ; isKept = false)
        {
            password ??= DialogsService.PromptPassword(owner, T("Backup “{0}”", plan.Name), T("Password of the encrypted copy:"));
            if (string.IsNullOrEmpty(password)) return false;
            string own = password!;
            try
            {
                if (await Ui.WaitAsync(owner, plan.Name, T("Reading…"), _ => BackupPassword.Check(plan, own) ?? new object()) is not { } found) return false;
                if (found is Encryption.Key key) { state.SetKey(key, own); return true; }
                if (!isKept) DialogsService.ShowInfo(owner, plan.Name, T("This password does not fit. Try again."), "⚠", "#F59E0B");
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(owner, plan.Name, ex.Message, "⚠", "#F59E0B"); return false; }
            password = null;
        }
    }

    // ── Copying ──

    /// <summary>The first time, and when something needs a decision, the user sees everything before.</summary>
    private async Task CopyNowAsync(BackupState state)
    {
        if (state.Run != null || state.IsLooking) return;
        if (!state.Plan.IsApproved) { OpenBackup(state); return; }
        if (!await UnlockAsync(this, state)) return;
        if (state.Plan.IsPaused) PauseBackup(state);
        if (await state.LookAsync() is not { } survey) { if (state.Problem.Length > 0) OpenBackup(state); return; }
        if (survey.Alarm != null) { OpenBackup(state); return; }
        var tasks = BackupState.TasksOf(survey);
        await RunBackupAsync(this, state, tasks);
        if (state.NeedsUser) OpenBackup(state);
        else if (tasks.Count == 0 && survey.IsCopied) ShowToast(T("Everything is copied."));
    }

    /// <summary>A copy that the user has asked for stands among the other transfers.</summary>
    internal async Task RunBackupAsync(Window owner, BackupState state, List<BackupTask> tasks, bool retires = false)
    {
        if (tasks.Count == 0) { await state.CopyAsync(tasks, isQuiet: false); return; }
        using var work = BeginFileWork();
        if (work == null) return;
        var job = new TransferJob { Operation = "Copy", Title = T("Backup “{0}”", state.Plan.Name), SpeedText = "" };
        TransferService.Jobs.Insert(0, job);
        QueueBorder.Visibility = Visibility.Visible;
        BackupRun? run = null;
        var clock = System.Diagnostics.Stopwatch.StartNew();
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(200) };
        void Show()
        {
            if (run == null) return;
            long moved = Interlocked.Read(ref run.Moved);
            job.Percent = Math.Min(100, run.All <= 1 ? 100.0 * run.Finished / tasks.Count : 100.0 * moved / run.All);
            job.DetailText = $"{run.Finished}/{tasks.Count}{(run.Name.Length > 0 ? " • " + Websites.WebNames.NameOf(run.Name) : "")}";
            job.SpeedText = $"{moved / Math.Max(0.1, clock.Elapsed.TotalSeconds) / 1048576:0.0} MB/s";
            if (job.IsPaused) run.Goes.Reset(); else if (!state.Plan.IsPaused) run.Goes.Set();
        }
        timer.Tick += (_, _) => Show();
        using var cancel = job.Cts.Token.Register(() => run?.Stop.Cancel());
        await state.CopyAsync(tasks, isQuiet: false, retires, r => { run = r; timer.Start(); });
        timer.Stop();
        Show();
        job.SpeedText = "";
        bool isCancelled = run?.Stop.IsCancellationRequested == true;
        foreach (var t in tasks.Where(t => t.Stop != BackupStop.None && !t.IsDone)) job.Errors.Add($"{t.Row.Path}\n{state.Plan.Targets[t.Cloud].Name}: {state.Say(t.Stop, t.Cloud, t.Said)}");
        job.Finished = tasks.Count(t => t.IsDone);
        if (isCancelled || job.Finished < tasks.Count) (job.IsFailed, job.DetailText) = (true, isCancelled ? T("Cancelled") : job.DetailText); else (job.Percent, job.IsDone) = (100, true);
        RemoveJobLater(job);
        if (job.Errors.Count > 0 && !isCancelled) ShowErrors(job);
    }

    private async Task CopyByItselfAsync(BackupState state)
    {
        if (state.IsLocked && (state.HasAsked || !await AskOnceAsync())) { state.WriteDown(T("The password is needed for it.")); return; }
        if (await state.LookAsync(isQuiet: true) is not { } found) { if (state.Problem.Length > 0) state.WriteDown(state.Problem); return; }
        if (found.Alarm != null) state.WriteDown(state.AlarmText); else await state.CopyAsync(BackupState.TasksOf(found), isQuiet: true);
        if (!state.Diary.IsWorthTelling(state.Plan, state.NeedsUser, DateTime.UtcNow)) return;
        TellInCorner(T("Backup “{0}”", state.Plan.Name), T(state.NeedsUser ? "The copy waits for your decision." : "Nothing could be copied for three days."), () => OpenBackup(state));

        async Task<bool> AskOnceAsync()
        {
            state.HasAsked = true;
            // Not over a question that is open now, and not over another program
            return CredentialStore.Read(CredentialStore.TargetOf(state.Plan.Id)) != null || IsActive ? await UnlockAsync(this, state) : (state.HasAsked = false);
        }
    }

    // ── The way back ──

    internal async Task RestoreBackupAsync(BackupState state, List<BackupPiece> pieces, string folder)
    {
        using var work = BeginFileWork();
        if (work == null) return;
        bool isLeft = _leftActive;
        var job = new TransferJob { Operation = "Download", Title = T("Restore from “{0}”", state.Plan.Name), SpeedText = "", DetailText = T("Restoring…") };
        TransferService.Jobs.Insert(0, job);
        QueueBorder.Visibility = Visibility.Visible;
        long all = Math.Max(1, pieces.Sum(p => p.Size)), moved = 0;
        int count = 0;
        var clock = System.Diagnostics.Stopwatch.StartNew();
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(200) };
        timer.Tick += (_, _) => (job.Percent, job.DetailText, job.SpeedText) = (100.0 * Interlocked.Read(ref moved) / all, $"{count}/{pieces.Count}", $"{Interlocked.Read(ref moved) / Math.Max(0.1, clock.Elapsed.TotalSeconds) / 1048576:0.0} MB/s");
        timer.Start();
        string? password = state.Plan.IsEncrypted ? state.Password : null;
        try
        {
            var problems = await Task.Run(() =>
            {
                using var awake = TransferService.StayAwake();
                return BackupPast.Restore(pieces, folder, password, n => { Interlocked.Add(ref moved, n); Interlocked.Increment(ref count); job.PauseEvent.Wait(job.Cts.Token); }, job.Cts.Token);
            });
            foreach (var (path, why) in problems) job.Errors.Add(path + "\n" + why);
        }
        catch (OperationCanceledException) { job.DetailText = T("Cancelled"); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ProblemLog.Error("cloud", ex, folder); job.Errors.Add(ex.Message); }
        timer.Stop();
        (job.SpeedText, job.Finished) = ("", count - job.Errors.Count);
        if (job.Cts.IsCancellationRequested || job.Errors.Count > 0) job.IsFailed = true; else (job.Percent, job.DetailText, job.IsDone) = (100, $"{count}/{pieces.Count}", true);
        RemoveJobLater(job);
        if (job.Errors.Count > 0) ShowErrors(job);
        if (Directory.Exists(folder)) await NavigateAsync(isLeft, folder);
        Activate();
    }
}

/// <summary>Whether a password is the one that a backup was made with.</summary>
internal static class BackupPassword
{
    private static readonly byte[] Text = System.Text.Encoding.ASCII.GetBytes("MarGib Files");
    private static string FileOf(Backup plan) => Path.Combine(plan.OwnMemory, "password" + Encryption.Extension);

    /// <summary>A small text, sealed with the key of the backup, stays on this computer.</summary>
    public static void Keep(Backup plan, Encryption.Key key)
    {
        Directory.CreateDirectory(plan.OwnMemory);
        using var file = new FileStream(FileOf(plan), FileMode.Create);
        Encryption.Encrypt(new MemoryStream(Text), file, key);
    }

    /// <returns>Null when it is another password.</returns>
    public static Encryption.Key? Check(Backup plan, string password)
    {
        // Without the small text one of the copies has to do, or a wrong password would make files that nobody can open together with the others
        string? proof = File.Exists(FileOf(plan)) ? FileOf(plan) : plan.Targets.Select(t => SafeCopy.Long(plan.BaseOf(t))).Where(Directory.Exists).SelectMany(f => Directory.EnumerateFiles(f, "*" + Encryption.Extension, SearchOption.AllDirectories)).FirstOrDefault();
        if (proof != null)
        {
            string open = Path.Combine(plan.OwnMemory, Path.GetRandomFileName());
            Directory.CreateDirectory(plan.OwnMemory);
            try { Encryption.Decrypt(proof, open, password); }
            catch (CryptographicException) { return null; }
            finally { File.Delete(open); }
        }
        var key = Encryption.Key.Of(password, plan.Salt);
        if (proof != FileOf(plan)) Keep(plan, key);
        return key;
    }
}
