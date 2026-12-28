using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using MarGibFiles.Controls;
using MarGibFiles.Git;
using Microsoft.VisualBasic.FileIO;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using ProgressBar = System.Windows.Controls.ProgressBar;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Services;

/// <summary>
/// What is known about one repository. Both panels, all tabs and the Git window share it, so Git is asked once for all
/// of them. Everything here is used from the thread of the windows; Git itself works in the background.
/// </summary>
public sealed class GitState
{
    private const int Delay = 300;
    private readonly DispatcherTimer _soon = new();
    private readonly List<FileSystemWatcher> _watchers = new();
    private bool _isAsking, _isAskedAgain;
    private string _folder = "";
    private int _users;

    internal GitState(GitPlace place)
    {
        Place = place;
        _soon.Tick += async (_, _) => await AskAsync();
    }

    public readonly GitPlace Place;

    /// <summary>Null as long as there is no Git on this computer.</summary>
    public GitRepository? Repository => GitService.Program is { } program ? new GitRepository(Place, program, GitService.Trusted) : null;

    public GitHead Head { get; private set; }
    public GitAddress Address { get; private set; } = GitAddress.OnlyHere;

    /// <summary>Null until Git has answered.</summary>
    public GitStatus? Status { get; private set; }

    /// <summary>Why Git did not answer the last time.</summary>
    public GitException? Problem { get; private set; }

    /// <summary>Words for the next commit, kept while the window is closed.</summary>
    public string Draft = "";

    public event Action? Changed;

    /// <summary>The branch, seven signs of a commit, or nothing when only Git knows and was not asked yet.</summary>
    public string BranchName => Status?.Branch ?? Head.Branch ?? Head.Commit ?? (Status?.Commit is { Length: > 7 } id ? id.Substring(0, 7) : "");

    public string Name => Path.GetFileName(Place.Root.TrimEnd('\\')) is { Length: > 0 } name ? name : Place.Root;

    /// <summary>Git is asked soon, once for all reasons that come together.</summary>
    /// <param name="folder">Looked at alone when the whole repository takes too long.</param>
    public void Ask(string? folder = null, bool now = false)
    {
        if (folder != null) _folder = folder;
        if (_isAsking) { _isAskedAgain = true; return; }
        _soon.Interval = TimeSpan.FromMilliseconds(now || Status == null ? 1 : Delay);
        if (!_soon.IsEnabled || now) { _soon.Stop(); _soon.Start(); }
    }

    private async Task AskAsync()
    {
        _soon.Stop();
        if (_isAsking) return;
        (_isAsking, _isAskedAgain) = (true, false);
        string folder = _folder;
        try
        {
            await GitService.FindProgramAsync();
            var repository = Repository;
            var (head, address, status, problem) = await Task.Run(() => Look(repository, folder));
            (Head, Address, Problem) = (head, address, problem);
            if (status != null || problem != null || repository == null) Status = status;
        }
        finally { _isAsking = false; }
        Changed?.Invoke();
        if (_isAskedAgain) Ask();
    }

    private (GitHead, GitAddress, GitStatus?, GitException?) Look(GitRepository? repository, string folder)
    {
        var head = Place.Head;
        var address = Place.Config.AddressFor(head.Branch ?? "");
        try { return (head, address, repository?.Status(folder), null); }
        catch (GitException ex) { return (head, address, null, ex); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return (head, address, null, new GitException(GitReason.Unknown, ex.Message)); }
    }

    /// <summary>What can be shown before Git is asked.</summary>
    internal void Glance(GitHead head, GitAddress address)
    {
        if (Status == null) (Head, Address) = (head, address);
    }

    // ── Changes made by other programs ──

    /// <summary>Looks after the repository until <see cref="Release"/>.</summary>
    public void Use()
    {
        if (_users++ > 0) return;
        try
        {
            // An open watcher would keep a USB disk from being ejected
            if (new DriveInfo(Place.Root.Substring(0, 1)).DriveType != DriveType.Fixed) return;
            var dispatcher = Dispatcher.CurrentDispatcher;
            void Watch(string folder, bool deep, Func<string, bool> matters)
            {
                if (!Directory.Exists(folder)) return;
                var w = new FileSystemWatcher(folder) { IncludeSubdirectories = deep, NotifyFilter = NotifyFilters.FileName | NotifyFilters.LastWrite };
                void Seen(object s, FileSystemEventArgs e) { if (matters(e.Name ?? "")) dispatcher.BeginInvoke(new Action(() => { if (_users > 0) Ask(); })); }
                w.Created += Seen;
                w.Changed += Seen;
                w.Deleted += Seen;
                w.Renamed += (s, e) => Seen(s, e);
                w.EnableRaisingEvents = true;
                _watchers.Add(w);
            }
            Watch(Place.Own, false, n => n is "HEAD" or "index" or "MERGE_HEAD" or "FETCH_HEAD" or "config" or "packed-refs");
            Watch(Path.Combine(Place.Common, "refs"), true, n => !n.EndsWith(".lock", StringComparison.OrdinalIgnoreCase));
        }
        catch (Exception ex) when (ex is IOException or ArgumentException or UnauthorizedAccessException) { } // no notices from this disk
    }

    public void Release()
    {
        if (--_users > 0) return;
        var old = _watchers.ToList();
        _watchers.Clear();
        if (old.Count > 0) Task.Run(() => old.ForEach(w => w.Dispose()));
    }
}

/// <summary>The Git of this computer, and everything that asks or tells the user something about it.</summary>
public static class GitService
{
    private static readonly Dictionary<GitPlace, GitState> States = new();
    private static Task? _search;

    /// <summary>Null when there is none, when it is too old, or before the first search.</summary>
    public static GitProgram? Program { get; private set; }

    public static readonly GitTrusted Trusted = new(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "trusted.ini"));

    /// <summary>Looks for Git once.</summary>
    public static Task FindProgramAsync(bool again = false)
    {
        if (_search == null || again) _search = SearchAsync();
        return _search;

        static async Task SearchAsync() => Program = await Task.Run(GitProgram.Find);
    }

    public static GitState StateOf(GitPlace place) => States.TryGetValue(place, out var state) ? state : States[place] = new GitState(place);

    // ── Work ──

    /// <summary>
    /// Runs something that changes the repository, asks for trust when it is needed, and tells what went wrong.
    /// </summary>
    /// <param name="progress">The title of a small window with a bar and Cancel; null for work that is short and not stopped halfway.</param>
    /// <returns>Whether it was done.</returns>
    public static async Task<bool> WorkAsync(Window owner, GitState state, Action<GitRepository, CancellationToken, Action<GitProgress>> work, string? progress = null)
    {
        if (state.Repository is not { } repository) { ShowInstall(owner); return false; }
        using var pass = FileWorkGate.TryEnter();
        if (pass == null) { DialogsService.ShowInfo(owner, "Git", FileWorkGate.BlockedMessage); return false; }
        while (true)
        {
            try
            {
                if (progress == null) await Task.Run(() => work(repository, CancellationToken.None, _ => { }));
                else await WithProgressAsync(owner, progress, (cancel, tell) => work(repository, cancel, tell));
                return true;
            }
            catch (OperationCanceledException) { return false; }
            catch (GitException ex) when (ex.Reason == GitReason.NotTrusted)
            {
                if (!AskToTrust(owner, state, ex.Found)) return false;
            }
            catch (GitException ex) { ShowProblem(owner, state, ex); return false; }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(owner, "Git", ex.Message, "✕", "#EF4444"); return false; }
            finally { state.Ask(now: true); }
        }
    }

    private static async Task WithProgressAsync(Window owner, string title, Action<CancellationToken, Action<GitProgress>> work)
    {
        using var cancel = new CancellationTokenSource();
        var win = Ui.Dialog(owner, title, 420);
        var text = Ui.Note(T("Connecting…"));
        var bar = new ProgressBar { Height = 6, Margin = new Thickness(0, 12, 0, 0), Maximum = 100, IsIndeterminate = true };
        Button stop = null!;
        stop = Ui.Button(win, T("Cancel"), () => { cancel.Cancel(); stop.IsEnabled = false; text.Text = T("Stopping…"); });
        win.Content = Ui.Rows(null, text, bar, Ui.Bottom(null, stop));
        bool isDone = false;
        win.Closing += (_, e) => { if (!isDone) { e.Cancel = true; cancel.Cancel(); } };
        var task = Task.Run(() => work(cancel.Token, p => win.Dispatcher.BeginInvoke(new Action(() =>
        {
            if (cancel.IsCancellationRequested) return;
            text.Text = T(p.Step switch { GitStep.Receiving => "Receiving…", GitStep.Sending => "Sending…", GitStep.Finishing => "Finishing…", _ => "Preparing…" }) + $" {p.Percent}%";
            (bar.IsIndeterminate, bar.Value) = (false, p.Percent);
        }))));
        _ = task.ContinueWith(_ => { isDone = true; win.Close(); }, CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.FromCurrentSynchronizationContext());
        // A quick answer needs no window
        if (await Task.WhenAny(task, Task.Delay(350)) != task) win.ShowDialog();
        await task;
    }

    // ── Questions and messages ──

    /// <summary>Shows the programs that Git would run here. Enter does not agree.</summary>
    public static bool AskToTrust(Window owner, GitState state, List<GitFound> found)
    {
        bool result = false;
        var win = Ui.Dialog(owner, T("Programs of this repository"), 600);
        const int most = 12;
        var list = Ui.Text(string.Join("\n", found.Take(most).Select(f => (f.Hook != null ? "hook: " : "") + f.What + (f.Within != null ? "   (" + f.Within + ")" : ""))) + (found.Count > most ? "\n…" : ""));
        list.FontFamily = new System.Windows.Media.FontFamily("Consolas");
        list.Margin = new Thickness(48, 12, 0, 0);
        var trust = Ui.Button(win, T("Trust"), () => { result = true; win.Close(); });
        var cancel = Ui.Button(win, T("Do Not Trust"), win.Close, main: true);
        win.Content = Ui.Rows(null,
            DialogsService.MessageRow(win, "!", "AccentAmber", T("“{0}” has its own programs or settings that Git would run. Do you trust it?", state.Name) + "\n\n" + T("Agree only when you know where this folder comes from.")),
            list, Ui.Bottom(null, trust, cancel));
        win.ShowDialog();
        if (!result) return false;
        try { state.Repository?.Trust(found); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(owner, "Git", ex.Message, "✕", "#EF4444"); return false; }
        return true;
    }

    /// <summary>How to get Git, and a second look for it.</summary>
    public static void ShowInstall(Window owner)
    {
        const string command = "winget install --id Git.Git -e";
        var win = Ui.Dialog(owner, T("How to Install Git…").TrimEnd('…'), 520);
        var again = Ui.Button(win, T("Check Again"), async () =>
        {
            await FindProgramAsync(again: true);
            if (Program == null) return;
            foreach (var state in States.Values) state.Ask(now: true);
            win.Close();
        }, main: true);
        win.Content = Ui.Rows(null,
            DialogsService.MessageRow(win, "i", "AccentBlue", T("MarGib Files uses the Git that is installed in the system, version 2.26 or newer. Type this in a terminal, or download Git from git-scm.com.")),
            CommandLine(command),
            Ui.Bottom(null, Ui.Button(win, "git-scm.com", () => OpenPage("https://git-scm.com/download/win")), Ui.Button(win, T("Close"), win.Close), again));
        win.ShowDialog();
    }

    /// <summary>A command to be copied, never run by the program itself.</summary>
    private static FrameworkElement CommandLine(string command)
    {
        var row = new DockPanel { Margin = new Thickness(48, 12, 0, 0) };
        var copy = new System.Windows.Controls.Button { Content = T("Copy"), Margin = new Thickness(8, 0, 0, 0), Padding = new Thickness(12, 5, 12, 6), FontSize = 12 };
        copy.Click += (_, _) => { if (CopyText(command)) copy.Content = "✓"; };
        DockPanel.SetDock(copy, Dock.Right);
        row.Children.Add(copy);
        var box = Ui.Input(command);
        box.IsReadOnly = true;
        box.FontFamily = new System.Windows.Media.FontFamily("Consolas");
        row.Children.Add(box);
        return row;
    }

    public static bool CopyText(string text)
    {
        try { System.Windows.Clipboard.SetDataObject(text, true); return true; }
        catch (System.Runtime.InteropServices.ExternalException) { return false; } // another program holds the clipboard
    }

    public static void OpenPage(string address)
    {
        if (!address.StartsWith("https://", StringComparison.Ordinal)) return;
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(address) { UseShellExecute = true }); }
        catch (System.ComponentModel.Win32Exception) { }
    }

    public static void OpenTerminal(Window owner, string folder)
    {
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("powershell.exe", "-NoExit") { WorkingDirectory = folder, UseShellExecute = true }); }
        catch (System.ComponentModel.Win32Exception ex) { DialogsService.ShowInfo(owner, T("Terminal Here"), ex.Message, "✕", "#EF4444"); }
    }

    /// <summary>What has happened in words of this program, with a way on where there is one.</summary>
    public static void ShowProblem(Window owner, GitState state, GitException problem)
    {
        var (text, command, terminal) = Explain(state, problem);
        var win = Ui.Dialog(owner, "Git", 540);
        var details = new TextBox
        {
            Text = problem.Message, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, MaxHeight = 180, Margin = new Thickness(48, 12, 0, 0), Visibility = Visibility.Collapsed, FontSize = 12,
            FontFamily = new System.Windows.Media.FontFamily("Consolas"), VerticalScrollBarVisibility = ScrollBarVisibility.Auto
        };
        var parts = new List<UIElement> { DialogsService.MessageRow(win, "!", "AccentAmber", text) };
        if (command != null) parts.Add(CommandLine(command));
        parts.Add(details);
        var buttons = new List<System.Windows.Controls.Button>();
        if (problem.Message.Length > 0) buttons.Add(Ui.Button(win, T("Show Details"), () => details.Visibility = details.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible));
        if (terminal) buttons.Add(Ui.Button(win, T("Terminal Here"), () => { win.Close(); OpenTerminal(owner, state.Place.Root); }));
        buttons.Add(Ui.Button(win, "OK", win.Close, main: true));
        parts.Add(Ui.Bottom(null, buttons.ToArray()));
        win.Content = Ui.Rows(null, parts.ToArray());
        win.ShowDialog();
    }

    private static (string Text, string? Command, bool Terminal) Explain(GitState state, GitException problem)
    {
        string server = state.Address.Kind == ServerKind.GitHub ? "GitHub" : state.Address.Kind == ServerKind.Server ? state.Address.Name : T("The server");
        switch (problem.Reason)
        {
            case GitReason.NotOwner:
                return (T("This folder belongs to another user of the computer, so Git does not open it. If you trust it, type this in a terminal:"), $"git config --global --add safe.directory \"{state.Place.Root.Replace('\\', '/')}\"", true);
            case GitReason.Busy: return (T("Another program is using this repository now. Try again in a moment."), null, false);
            case GitReason.Login: return (T("{0} did not let Git in. Log in once in a terminal:", server), state.Address.Kind == ServerKind.GitHub ? Program?.LoginCommand ?? "gh auth login" : "git fetch", true);
            case GitReason.ServerKey: return (T("Git does not know this server yet, or its key has changed. Connect once in a terminal and compare the key."), "git fetch", true);
            case GitReason.Unreachable: return (T("{0} cannot be reached. Check the network and try again.", server), null, false);
            case GitReason.Behind: return (T("The server has something new. Pull it first, then push yours."), null, false);
            case GitReason.BothSides: return (T("There are different changes on the server and on this computer. They have to be merged."), "git pull --no-rebase", true);
            case GitReason.Refused: return (T("The server or a hook did not accept this."), null, false);
            case GitReason.NoAuthor: return (T("Git does not know your name yet."), null, false);
            case GitReason.NoServer: return (T("This branch has no server to work with."), null, false);
            case GitReason.TooLong: return (T("Git did not answer in time."), null, false);
            case GitReason.Unfinished: return (T("Something is unfinished here: {0}. Finish it in a terminal first.", NameOf(problem.Unfinished)), "git status", true);
            case GitReason.WouldOverwrite:
                const int most = 8;
                return (T("These files have changes that would be lost. Commit them first:") + "\n\n" + string.Join("\n", problem.Files.Take(most)) + (problem.Files.Count > most ? "\n" + T("+ {0} more", problem.Files.Count - most) : ""), null, false);
            default: return (T("Git could not do this."), null, false);
        }
    }

    public static string NameOf(Unfinished? what) => what switch
    {
        Unfinished.Rebase => "rebase", Unfinished.CherryPick => "cherry-pick", Unfinished.Revert => "revert", Unfinished.Bisect => "bisect", _ => "merge"
    };

    /// <summary>A word for a sign, also for screen readers.</summary>
    public static string WordFor(GitSign sign) => T(sign switch
    {
        GitSign.Conflict => "conflict|Git", GitSign.Renamed => "renamed|Git", GitSign.New => "new|Git", GitSign.Deleted => "deleted|Git", GitSign.Inside => "changes inside|Git", _ => "changed|Git"
    });

    public static string ColorOf(GitSign sign) => sign switch
    {
        GitSign.Conflict or GitSign.Deleted => "AccentRed", GitSign.Renamed => "AccentIndigo", GitSign.New => "AccentGreen", _ => "AccentAmber"
    };

    // ── The commands ──

    public static Task<bool> FetchAsync(Window owner, GitState state) => WorkAsync(owner, state, (r, cancel, tell) => r.Fetch(cancel, tell), T("Check the Server"));

    public static Task<bool> PullAsync(Window owner, GitState state) => WorkAsync(owner, state, (r, cancel, tell) => r.Pull(cancel, tell), T("Pull from the Server"));

    public static Task<bool> PushAsync(Window owner, GitState state) => WorkAsync(owner, state, (r, cancel, tell) => r.Push(cancel, tell), T("Push to the Server"));

    public static Task<bool> SwitchAsync(Window owner, GitState state, GitBranch branch) => WorkAsync(owner, state, (r, _, _) => r.Switch(branch));

    public static async Task<bool> CreateBranchAsync(Window owner, GitState state)
    {
        string name = "";
        while (true)
        {
            string? answer = DialogsService.PromptText(owner, T("New Branch…"), T("Name of the branch:"), name);
            if (string.IsNullOrWhiteSpace(answer)) return false;
            name = answer!.Trim().Replace(' ', '-');
            bool isGood = true;
            if (!await WorkAsync(owner, state, (r, _, _) => { isGood = r.IsBranchName(name); if (isGood) r.CreateBranch(name); })) return false;
            if (isGood) return true;
            DialogsService.ShowInfo(owner, T("New Branch…"), T("A branch cannot have this name."), "⚠", "#F59E0B");
        }
    }

    /// <summary>Records files, and asks for a name the first time.</summary>
    public static async Task<bool> CommitAsync(Window owner, GitState state, string message, List<GitChange> changes)
    {
        if (state.Repository is not { } repository) { ShowInstall(owner); return false; }
        string? author = null;
        if (!await WorkAsync(owner, state, (_, _, _) => author = repository.Author())) return false;
        if (author == null && !await AskForAuthorAsync(owner, state)) return false;
        return await WorkAsync(owner, state, (r, _, _) => r.Commit(message, changes));
    }

    private static async Task<bool> AskForAuthorAsync(Window owner, GitState state)
    {
        var win = Ui.Dialog(owner, T("Who records the changes?"), 460);
        var name = Ui.Input();
        var mail = Ui.Input();
        bool isAgreed = false;
        var ok = Ui.Button(win, "OK", () => { isAgreed = true; win.Close(); }, main: true);
        void Look() => ok.IsEnabled = name.Text.Trim().Length > 0 && mail.Text.Trim().IndexOf('@') > 0;
        name.TextChanged += (_, _) => Look();
        mail.TextChanged += (_, _) => Look();
        Look();
        win.Content = Ui.Rows(null, Ui.Note(T("The name and the e-mail address are written into every commit. They are kept only for this repository.")), Ui.Field(T("Name:"), name), Ui.Field(T("E-mail:"), mail), Ui.Bottom(null, Ui.Cancel(win), ok));
        win.Loaded += (_, _) => name.Focus();
        win.ShowDialog();
        string who = name.Text, where = mail.Text;
        return isAgreed && await WorkAsync(owner, state, (r, _, _) => r.SetAuthor(who, where));
    }

    /// <summary>Asks and puts back the last version of files; the present ones go to the Recycle Bin.</summary>
    public static async Task<bool> RestoreAsync(Window owner, GitState state, List<GitChange> changes)
    {
        changes = changes.Where(GitRepository.CanRestore).ToList();
        if (changes.Count == 0) return false;
        const int most = 10;
        string names = string.Join("\n", changes.Take(most).Select(c => c.Path)) + (changes.Count > most ? "\n…" : "");
        if (!DialogsService.ShowConfirm(owner, T("Restore Last Version…"), T("These files go back to the last commit. The present ones go to the Recycle Bin.") + "\n\n" + names, yes: T("Restore"))) return false;
        return await WorkAsync(owner, state, (r, _, _) => r.Restore(changes, new Bin()));
    }

    private sealed class Bin : IGitBin
    {
        public void Put(string path)
        {
            if (!FileSystemService.HasRecycleBin(path)) throw new IOException(T("This disk has no Recycle Bin."));
            FileSystem.DeleteFile(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
            if (File.Exists(path)) throw new IOException(path);
        }

        public void Restore(string path) => RecycleBin.Restore(path);
    }
}
