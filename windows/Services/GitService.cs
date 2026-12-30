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
    /// <summary>The short one lets the last notices about our own work arrive first.</summary>
    private const int Delay = 300, Short = 30;
    private readonly DispatcherTimer _soon = new();
    private readonly List<FileSystemWatcher> _watchers = new();
    private bool _isAsking, _isAskedAgain;
    private int _works;
    private string _folder = "";
    private int _users;

    internal GitState(GitPlace place)
    {
        Place = place;
        _soon.Tick += async (_, _) => await AskAsync();
    }

    /// <summary>For work next to a folder where no repository is yet. Nothing is looked at there.</summary>
    internal static GitState Outside(string folder, string address) =>
        new(new GitPlace(folder, folder, folder)) { _works = 1, Address = address.Length > 0 ? GitAddress.From(address) : GitAddress.OnlyHere, Question = address.Length > 0 ? $"git ls-remote \"{address}\"" : "git fetch" };

    public readonly GitPlace Place;

    /// <summary>What to type in a terminal, where Git can ask the user.</summary>
    internal string Question { get; private set; } = "git fetch";

    /// <summary>Null as long as there is no Git on this computer.</summary>
    public GitRepository? Repository => GitService.Program is { } program ? new GitRepository(Place, program, GitService.Trusted) : null;

    public GitHead Head { get; private set; }
    public GitAddress Address { get; private set; } = GitAddress.OnlyHere;

    /// <summary>Null until Git has answered.</summary>
    public GitStatus? Status { get; private set; }

    /// <summary>Why Git did not answer the last time.</summary>
    public GitException? Problem { get; private set; }

    /// <summary>The server did not let Git in the last time.</summary>
    public bool WasRefused { get; internal set; }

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
        if (_works > 0) return; // asked when the work ends
        if (_isAsking) { _isAskedAgain = true; return; }
        _soon.Interval = TimeSpan.FromMilliseconds(now || Status == null ? Short : Delay);
        if (!_soon.IsEnabled || now) { _soon.Stop(); _soon.Start(); }
    }

    /// <summary>Our own work changes the repository in several steps, and only its end is worth a look.</summary>
    internal async Task WorkAsync(Task work)
    {
        _works++;
        _soon.Stop();
        try { await work; }
        finally
        {
            _works--;
            Ask(now: true);
        }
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

/// <summary>What the windows of Git remember. The main window keeps it with the other preferences.</summary>
public static class GitOptions
{
    public static double WindowWidth = 1366, WindowHeight = 720, LeftWidth = 206, FilesWidth = 380, DetailsWidth = 500, DiffFilesWidth = 240, OutputHeight = 230;

    /// <summary>Null as long as the width of the window decides.</summary>
    public static bool? SideBySide;
    private static readonly Dictionary<string, string> Folded = new(StringComparer.OrdinalIgnoreCase);
    public static event Action? Changed;
    public static void Tell() => Changed?.Invoke();

    /// <summary>Groups of branches that are folded in a repository, one letter for each.</summary>
    public static string FoldedOf(string repository) => Folded.TryGetValue(repository, out string groups) ? groups : "";

    public static void Fold(string repository, string groups)
    {
        if (groups.Length == 0) Folded.Remove(repository); else Folded[repository] = groups;
        Tell();
    }

    public static string Widths
    {
        get => string.Join(",", new[] { WindowWidth, WindowHeight, LeftWidth, FilesWidth, DetailsWidth, DiffFilesWidth, OutputHeight }.Select(w => Math.Round(w).ToString(System.Globalization.CultureInfo.InvariantCulture)));
        set
        {
            var w = value.Split(',').Select(p => double.TryParse(p, System.Globalization.NumberStyles.Integer, System.Globalization.CultureInfo.InvariantCulture, out double d) ? d : 0).ToArray();
            if (w.Length is 6 or 7 && w.All(x => x is >= 100 and <= 8000)) (WindowWidth, WindowHeight, LeftWidth, FilesWidth, DetailsWidth, DiffFilesWidth) = (Math.Max(900, w[0]), Math.Max(560, w[1]), w[2], w[3], w[4], w[5]);
            if (w.Length == 7) OutputHeight = w[6];
        }
    }

    public static string FoldedGroups
    {
        get => string.Join("|", Folded.Take(100).Select(f => $"{f.Value}>{f.Key}"));
        set { foreach (var p in value.Split('|').Select(f => f.Split(new[] { '>' }, 2)).Where(p => p.Length == 2)) Folded[p[1]] = p[0]; }
    }
}

/// <summary>The Git of this computer, and everything that asks or tells the user something about it.</summary>
public static partial class GitService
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
    /// <param name="before">Told in front of what went wrong.</param>
    /// <param name="other">Another way that is offered when something went wrong.</param>
    /// <returns>Whether it was done.</returns>
    public static async Task<bool> WorkAsync(Window owner, GitState state, Action<GitRepository, CancellationToken, Action<GitProgress>> work, string? progress = null, string before = "", Func<GitException, (string Title, Action Run)?>? other = null)
    {
        if (state.Repository is not { } repository) { ShowInstall(owner); return false; }
        using var pass = FileWorkGate.TryEnter();
        if (pass == null) { DialogsService.ShowInfo(owner, "Git", FileWorkGate.BlockedMessage); return false; }
        while (true)
        {
            try
            {
                if (progress == null) await state.WorkAsync(Task.Run(() => work(repository, CancellationToken.None, _ => { })));
                else
                {
                    await state.WorkAsync(WithProgressAsync(owner, progress, (cancel, tell) => work(repository, cancel, tell)));
                    state.WasRefused = false;
                }
                return true;
            }
            catch (OperationCanceledException) { return false; }
            catch (GitException ex) when (ex.Reason == GitReason.NotTrusted)
            {
                if (!AskToTrust(owner, state, ex.Found)) return false;
            }
            catch (GitException ex) when (ex.Reason == GitReason.Login && state.Address.Kind == ServerKind.GitHub && Program is { HasManager: true } && !ex.Message.Contains("Permission denied (")) // a refused key is not helped by a browser
            {
                state.WasRefused = true;
                if (!await AskToLogInAsync(owner, state, ex, before)) return false;
            }
            // What it stands in the middle of can be ended in the window of Git, whoever has begun it
            catch (GitException ex) when (ex.Reason == GitReason.Conflict || ex.Reason == GitReason.Unfinished && repository.CanEnd(ex.Unfinished)) { ShowConflicts(owner, state); return false; }
            catch (GitException ex) { Log(state, ex); state.WasRefused = ex.Reason == GitReason.Login; ShowProblem(owner, state, ex, before, other?.Invoke(ex)); return false; }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ProblemLog.Error("git", ex, state.Place.Root); DialogsService.ShowInfo(owner, "Git", ex.Message, "✕", "#EF4444"); return false; }
        }
    }

    /// <summary>Not what Git only asks about, such as a login or commits of somebody else.</summary>
    private static void Log(GitState state, GitException ex)
    {
        if (ex.Reason is GitReason.Unknown or GitReason.Busy or GitReason.ServerKey or GitReason.Unreachable or GitReason.Refused or GitReason.TooLong)
            ProblemLog.Error("git", ex.Run.Code != 0 ? "exit:" + ex.Run.Code : ex.Reason.ToString(), ex.Message, state.Place.Root, "", ex.Run.Command.Length > 0 ? new[] { ("command", ex.Run.Command) } : new (string, string)[0]);
    }

    internal static async Task WithProgressAsync(Window owner, string title, Action<CancellationToken, Action<GitProgress>> work, string? words = null)
    {
        using var cancel = new CancellationTokenSource();
        var win = Ui.Dialog(owner, title, 420);
        var text = Ui.Note(words ?? T("Connecting…"));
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
        list.FontFamily = ProgramFonts.Code;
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

    /// <summary>Git was looked for and is not here, or is too old.</summary>
    public static bool IsMissing => Program == null && _search is { IsCompleted: true };

    /// <summary>Helps to get Git, but only after a click. The installer asks for everything else itself.</summary>
    public static void ShowInstall(Window owner)
    {
        string winget = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Microsoft", "WindowsApps", "winget.exe");
        bool hasWinget = File.Exists(winget);
        var win = Ui.Dialog(owner, T("Install Git"), 520);
        string words = GitProgram.TooOld is { } old
            ? T("The installed Git ({0}) is too old. Version 2.26 or newer is needed.", old)
            : T("This folder is a Git repository. To show its branches and changes, the program Git is needed. It is free.");
        var note = Ui.Note("");
        note.Margin = new Thickness(48, 10, 0, 0);
        bool isLooking = false;
        async Task<bool> LookAsync()
        {
            if (isLooking) return false;
            isLooking = true;
            await FindProgramAsync(again: true);
            isLooking = false;
            foreach (var state in States.Values) state.Ask(now: true);
            if (Program == null) return false;
            win.Close();
            return true;
        }
        Button install = null!;
        install = Ui.Button(win, T(hasWinget ? "Install Git" : "Download the Installer"), async () =>
        {
            if (!hasWinget) { OpenPage("https://git-scm.com/downloads/win"); note.Text = T("The program notices Git by itself when you come back."); return; }
            try
            {
                // The window stays open when something goes wrong, so that it can be read
                using var process = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("cmd.exe", $"/c \"\"{winget}\" install --id Git.Git -e --source winget || pause\"") { UseShellExecute = true });
                if (process == null) return;
                install.IsEnabled = false;
                note.Text = T("The installation runs in a window of its own…");
                await Task.Run(process.WaitForExit);
                if (win.IsVisible && !await LookAsync()) (install.IsEnabled, note.Text) = (true, T("Git was not installed."));
            }
            catch (System.ComponentModel.Win32Exception ex) { (install.IsEnabled, note.Text) = (true, ex.Message); }
        }, main: true);
        var again = Ui.Button(win, T("Check Again"), async () => { if (!await LookAsync()) note.Text = T("Git was not found."); });
        win.Activated += async (_, _) => { if (install.IsEnabled && note.Text.Length > 0) await LookAsync(); };
        win.Content = Ui.Rows(null, DialogsService.MessageRow(win, "i", "AccentBlue", words), note, Ui.Bottom(null, Ui.Button(win, T("Close"), win.Close), again, install));
        win.ShowDialog();
    }

    /// <summary>GitHub said no. Logging in goes on in a browser, and what was begun is tried again.</summary>
    /// <returns>Whether to try again.</returns>
    private static async Task<bool> AskToLogInAsync(Window owner, GitState state, GitException problem, string before)
    {
        bool logsIn = false, tries = false;
        var win = Ui.Dialog(owner, "Git", 540);
        var details = Details(problem.Message);
        var show = Ui.Button(win, T("Show Details"), () => details.Visibility = details.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible);
        string words = T("GitHub did not let Git in.") + "\n\n" + T("You sign in with the browser. The password never passes through this program, and Git remembers the sign-in.");
        win.Content = Ui.Rows(null, DialogsService.MessageRow(win, "!", "AccentAmber", before.Length > 0 ? before + "\n\n" + words : words), details,
            Ui.Bottom(null, show, Ui.Button(win, T("Close"), win.Close), Ui.Button(win, T("Try Again"), () => { tries = true; win.Close(); }), Ui.Button(win, T("Sign In with the Browser"), () => { logsIn = true; win.Close(); }, main: true)));
        win.ShowDialog();
        if (tries || !logsIn || Program is not { } program) return tries;
        try
        {
            await WithProgressAsync(owner, T("Sign In to GitHub…").TrimEnd('…'), (cancel, _) => program.LogIn(cancel), T("Go on in the window of Git or in the browser."));
            return true;
        }
        catch (OperationCanceledException) { return false; }
        catch (GitException ex) { return await AskToLogInAsync(owner, state, ex, ""); }
        catch (Exception ex) when (ex is IOException or System.ComponentModel.Win32Exception) { DialogsService.ShowInfo(owner, "Git", ex.Message, "✕", "#EF4444"); return false; }
    }

    private static TextBox Details(string words) => new()
    {
        Text = words, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, MaxHeight = 180, Margin = new Thickness(48, 12, 0, 0), Visibility = Visibility.Collapsed, FontSize = 12,
        FontFamily = ProgramFonts.Code, VerticalScrollBarVisibility = ScrollBarVisibility.Auto
    };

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
        box.FontFamily = ProgramFonts.Code;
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
    public static void ShowProblem(Window owner, GitState state, GitException problem, string before = "", (string Title, Action Run)? other = null)
    {
        var (text, command, terminal) = Explain(state, problem);
        var win = Ui.Dialog(owner, "Git", 540);
        var details = Details(problem.Message);
        var parts = new List<UIElement> { DialogsService.MessageRow(win, "!", "AccentAmber", before.Length > 0 ? before + "\n\n" + text : text) };
        if (command != null) parts.Add(CommandLine(command));
        parts.Add(details);
        var buttons = new List<System.Windows.Controls.Button>();
        if (problem.Message.Length > 0) buttons.Add(Ui.Button(win, T("Show Details"), () => details.Visibility = details.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible));
        if (terminal) buttons.Add(Ui.Button(win, T("Terminal Here"), () => { win.Close(); OpenTerminal(owner, state.Place.Root); }));
        if (other is var (title, run)) buttons.Add(Ui.Button(win, title, () => { win.Close(); run(); }));
        buttons.Add(Ui.Button(win, "OK", win.Close, main: true));
        parts.Add(Ui.Bottom(null, buttons.ToArray()));
        win.Content = Ui.Rows(null, parts.ToArray());
        win.ShowDialog();
    }

    /// <summary>The same in one line of text.</summary>
    public static string TextOf(GitState state, GitException problem) =>
        problem.Reason == GitReason.NotTrusted ? T("This repository has its own programs. Click to decide.") : problem.Reason == GitReason.Unknown && problem.Message.Length > 0 ? problem.Message : Explain(state, problem).Text;

    /// <summary>One line about what went wrong, for a list of several repositories.</summary>
    public static string ShortTextOf(GitException problem) => problem.Reason switch
    {
        GitReason.NotTrusted => T("You have not said yet that you trust it."), GitReason.TooLong => T("Git did not answer in time."), GitReason.Login => T("The server did not let Git in."),
        GitReason.Unreachable => T("The server cannot be reached."), GitReason.ServerKey => T("Git does not know the key of this server."), _ => T("Git could not do it.")
    };

    private static (string Text, string? Command, bool Terminal) Explain(GitState state, GitException problem)
    {
        string server = state.Address.Kind == ServerKind.GitHub ? "GitHub" : state.Address.Kind == ServerKind.Server ? state.Address.Name : T("The server");
        switch (problem.Reason)
        {
            case GitReason.NotOwner:
                return (T("This folder belongs to another user of the computer, so Git does not open it. If you trust it, type this in a terminal:"), $"git config --global --add safe.directory \"{state.Place.Root.Replace('\\', '/')}\"", true);
            case GitReason.Busy: return (T("Another program is using this repository now. Try again in a moment."), null, false);
            case GitReason.Login: return (T("{0} did not let Git in. Sign in once in a terminal:", server), state.Question, true);
            case GitReason.ServerKey: return (T("Git does not know this server yet, or its key has changed. Connect once in a terminal and compare the key."), state.Question, true);
            case GitReason.Unreachable: return (T("{0} cannot be reached. Check the network and try again.", server), null, false);
            case GitReason.Behind: return (T("The server has something new. Pull it first, then push yours."), null, false);
            case GitReason.BothSides: return (T("There are different changes on the server and on this computer. They have to be merged."), "git pull --no-rebase", true);
            case GitReason.Sent: return (T("The server has these commits already, so they are not changed any more. Use Merge."), null, false);
            case GitReason.HasMerges: return (T("Branches are joined among these commits, and that would be lost. Use Merge."), null, false);
            case GitReason.Refused: return (T("The server or a hook did not accept this."), null, false);
            case GitReason.NoAuthor: return (T("Git does not know your name yet."), null, false);
            case GitReason.NoServer: return (T("This branch has no server to work with."), null, false);
            case GitReason.TooLong: return (T("Git did not answer in time."), null, false);
            case GitReason.Unfinished: return (T("Something is unfinished here: {0}. Finish it in a terminal first.", NameOf(problem.Unfinished)), "git status", true);
            case GitReason.WouldOverwrite:
                const int most = 8;
                return (T("These files have changes that would be lost. Commit them first:") + "\n\n" + string.Join("\n", problem.Files.Take(most)) + (problem.Files.Count > most ? "\n" + T("+ {0} more", problem.Files.Count - most) : ""), null, false);
            case GitReason.ChangedMeanwhile: return (T("{0} has changed in the meantime. Look at the changes and choose the parts again.", problem.Files.FirstOrDefault() ?? ""), null, false);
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

    public static Task<bool> FetchAsync(Window owner, GitState state) => WorkAsync(owner, state, (r, cancel, tell) => r.Fetch(cancel, tell), T("Check Server"));

    /// <returns>Whether there is something new to tell. When both sides have changes, the user chooses how they are joined.</returns>
    public static async Task<bool> PullAsync(Window owner, GitState state)
    {
        bool areBoth = false;
        bool isDone = await WorkAsync(owner, state, (r, cancel, tell) =>
        {
            try { r.Pull(cancel, tell); }
            catch (GitException ex) when (ex.Reason == GitReason.BothSides) { areBoth = true; }
        }, T("Pull|Git"));
        if (areBoth) await JoinBothSidesAsync(owner, state);
        return isDone && !areBoth;
    }

    /// <param name="isAfterCommit">When it fails, the user has to know that the commit is there.</param>
    public static Task<bool> PushAsync(Window owner, GitState state, bool isAfterCommit = false) =>
        WorkAsync(owner, state, (r, cancel, tell) => r.Push(cancel, tell), T("Push|Git"), isAfterCommit ? T("The commit is recorded on this computer, but it was not pushed.") : "");

    /// <summary>When files are in the way, they can wait aside.</summary>
    public static async Task<bool> SwitchAsync(Window owner, GitState state, GitReference branch)
    {
        bool putsAside = false;
        bool isDone = await WorkAsync(owner, state, (r, _, _) => r.Switch(branch), other: ex => ex.Reason == GitReason.WouldOverwrite ? (T("Put Aside and Switch"), () => putsAside = true) : null);
        if (!putsAside) return isDone;
        if (!await WorkAsync(owner, state, (r, _, _) => r.ShelveAndSwitch(branch))) return false;
        string words = T("Branch: {0}. Your changes are put aside in the Git window.", branch.Name);
        if (owner is Controls.GitWindow window) window.Say(words); else (owner as MainWindow)?.ShowToast(words);
        return true;
    }

    /// <param name="at">The commit to begin with; null for the present one.</param>
    public static async Task<bool> CreateBranchAsync(Window owner, GitState state, string? at = null)
    {
        string name = "";
        while (true)
        {
            string? answer = DialogsService.PromptText(owner, T("New Branch…"), T("Name of the branch:"), name);
            if (string.IsNullOrWhiteSpace(answer)) return false;
            name = answer!.Trim().Replace(' ', '-');
            bool isGood = true;
            if (!await WorkAsync(owner, state, (r, _, _) => { isGood = r.IsBranchName(name); if (isGood) { if (at == null) r.CreateBranch(name); else r.CreateBranch(name, at); } })) return false;
            if (isGood) return true;
            DialogsService.ShowInfo(owner, T("New Branch…"), T("A branch cannot have this name."), "⚠", "#F59E0B");
        }
    }

    /// <summary>Records files and parts of others, and asks for a name the first time.</summary>
    /// <param name="amends">The last commit is corrected.</param>
    public static async Task<bool> CommitAsync(Window owner, GitState state, string message, List<GitChange> whole, List<GitChosen> parts, bool amends)
    {
        return await HasAuthorAsync(owner, state) && await WorkAsync(owner, state, (r, _, _) => r.Commit(message, whole, parts, amends));
    }

    private static async Task<bool> HasAuthorAsync(Window owner, GitState state)
    {
        string? author = null;
        return await WorkAsync(owner, state, (r, _, _) => author = r.Author()) && (author != null || await AskForAuthorAsync(owner, state));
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
        return await WorkAsync(owner, state, (r, _, _) => r.Restore(changes, Trash));
    }

    /// <summary>A name for a commit, with words about it or without them.</summary>
    public static async Task<bool> CreateTagAsync(Window owner, GitState state, string at)
    {
        var win = Ui.Dialog(owner, T("New Tag…").TrimEnd('…'), 460);
        var name = Ui.Input();
        var words = Ui.Input();
        bool isAgreed = false;
        var ok = Ui.Button(win, "OK", () => { isAgreed = true; win.Close(); }, main: true);
        ok.IsEnabled = false;
        name.TextChanged += (_, _) => ok.IsEnabled = name.Text.Trim().Length > 0;
        win.Content = Ui.Rows(null, Ui.Note(T("A tag gives a commit a name, such as a version. It stays on this computer.")), Ui.Field(T("Name:"), name), Ui.Field(T("Words about it (optional):"), words), Ui.Bottom(null, Ui.Cancel(win), ok));
        win.Loaded += (_, _) => name.Focus();
        win.ShowDialog();
        if (!isAgreed) return false;
        string tag = name.Text.Trim().Replace(' ', '-'), about = words.Text.Trim();
        bool isGood = true;
        if (about.Length > 0 && !await HasAuthorAsync(owner, state)) return false;
        if (!await WorkAsync(owner, state, (r, _, _) => { isGood = r.IsTagName(tag); if (isGood) r.CreateTag(tag, at, about); })) return false;
        if (!isGood) DialogsService.ShowInfo(owner, T("New Tag…").TrimEnd('…'), T("A tag cannot have this name."), "⚠", "#F59E0B");
        return isGood;
    }

    private static async Task<bool> SaveAsync(Window owner, GitState state, string title, string name, Func<GitRepository, byte[]> read)
    {
        var dialog = new Microsoft.Win32.SaveFileDialog { Title = title, FileName = name, OverwritePrompt = true };
        if (dialog.ShowDialog(owner) != true) return false;
        string path = dialog.FileName;
        return await WorkAsync(owner, state, (r, _, _) => File.WriteAllBytes(path, read(r)));
    }

    /// <summary>The changes of a commit as a file that others can apply.</summary>
    public static Task<bool> SavePatchAsync(Window owner, GitState state, GitCommit commit)
    {
        string name = new string(commit.Subject.Select(c => char.IsLetterOrDigit(c) ? c : '-').ToArray()).Trim('-');
        while (name.Contains("--")) name = name.Replace("--", "-");
        return SaveAsync(owner, state, T("Save Changes as a Patch…").TrimEnd('…'), $"{commit.ShortId}-{(name.Length > 60 ? name.Substring(0, 60) : name)}.patch", r => r.Patch(commit.Id));
    }

    public static Task<bool> SaveVersionAsync(Window owner, GitState state, string version, string path) =>
        SaveAsync(owner, state, T("Save This Version As…").TrimEnd('…'), Phone.PhonePlace.SafeName(path.Substring(path.LastIndexOf('/') + 1)), r => r.FileIn(version, path));

    // ── Comparisons ──

    /// <summary>The last commit and the files on the disk.</summary>
    public static async void CompareWithLast(GitState state, string path, IEnumerable<string>? only, string? wanted)
    {
        if (state.Repository is not { } repository) return;
        try { DiffWindow.Open(state, new GitVersion(await Task.Run(repository.Last), T("Last commit")), GitVersion.Disk, path, only, wanted); }
        catch (GitException ex) { ShowProblem(System.Windows.Application.Current.MainWindow, state, ex); }
        catch (IOException ex) { DialogsService.ShowInfo(System.Windows.Application.Current.MainWindow, "Git", ex.Message, "✕", "#EF4444"); }
    }

    /// <summary>Only what a branch has added since it parted from the main one.</summary>
    public static async Task CompareWithMainAsync(Window owner, GitState state, GitReferences references, GitReference branch)
    {
        if (state.Repository is not { } repository) return;
        try
        {
            if (await Task.Run(() => repository.MainOf(references)) is not { } main)
            {
                if (await PickVersionAsync(owner, state, false) is not { Id: { } id }) return;
                main = references.All.Find(r => r.Full == id || r.Commit == id) ?? new GitReference { Full = id, Name = id };
            }
            var (parting, distance) = await Task.Run(() => (repository.Parting(main.Full, branch.Full), repository.Distance(main.Full, branch.Full)));
            string about = T("{0} new, {1} missing", distance.Second, distance.First);
            DiffWindow.Open(state, parting == null ? GitVersion.Of(main) : new GitVersion(parting, main.Shown), GitVersion.Of(branch), about: about);
        }
        catch (GitException ex) { ShowProblem(owner, state, ex); }
        catch (IOException ex) { DialogsService.ShowInfo(owner, "Git", ex.Message, "✕", "#EF4444"); }
    }

    /// <summary>A branch, a tag, one of the latest commits, or whatever name or identifier is typed.</summary>
    internal static async Task<GitVersion?> PickVersionAsync(Window owner, GitState state, bool allowsDisk)
    {
        if (state.Repository is not { } repository) return null;
        var all = new List<GitVersion>();
        if (allowsDisk) all.Add(GitVersion.Disk);
        try
        {
            all.AddRange(await Task.Run(() =>
            {
                using var log = repository.Log(new GitLogScope());
                return new[] { new GitVersion(repository.Last(), T("Last commit")) }.Concat(repository.References().All.Select(GitVersion.Of)).Concat(log.Read(200).Select(GitVersion.Of)).ToList();
            }));
        }
        catch (Exception ex) when (ex is GitException or IOException) { }
        var win = Ui.Dialog(owner, T("Choose a Version"), 480, 520);
        var field = Ui.Input();
        var list = GitRow.List(T("Choose a Version"), small: true);
        GitVersion? picked = null;
        async void Take()
        {
            if (list.SelectedItem is GitVersion chosen) { picked = chosen; win.Close(); return; }
            string typed = field.Text.Trim();
            string? id = null;
            try { id = await Task.Run(() => repository.CommitOf(typed)); }
            catch (Exception ex) when (ex is GitException or IOException) { }
            if (id == null) { DialogsService.ShowInfo(win, T("Choose a Version"), T("There is no such version."), "⚠", "#F59E0B"); return; }
            picked = new GitVersion(id, typed);
            win.Close();
        }
        void Fill()
        {
            string text = field.Text.Trim();
            var found = all.Where(v => text.Length == 0 || v.Title.IndexOf(text, StringComparison.CurrentCultureIgnoreCase) >= 0).ToList();
            list.ItemsSource = found;
            list.SelectedIndex = found.Count > 0 ? 0 : -1;
        }
        field.TextChanged += (_, _) => Fill();
        field.PreviewKeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Down) { e.Handled = true; Ui.FocusRow(list); } };
        list.MouseDoubleClick += (_, e) => { if (Ui.RowAt(e) != null) Take(); };
        list.Margin = new Thickness(0, 10, 0, 0);
        Fill();
        win.Content = Ui.Rows(list, Ui.Hinted(field, T("Name of a branch or a tag, or an identifier")), list, Ui.Bottom(null, Ui.Cancel(win), Ui.Button(win, "OK", Take, main: true)));
        win.Loaded += (_, _) => field.Focus();
        win.ShowDialog();
        return picked;
    }

    internal static readonly IGitBin Trash = new Bin();

    private sealed class Bin : IGitBin
    {
        public void Put(string path)
        {
            if (!FileSystemService.HasRecycleBin(path)) throw new IOException(T("This disk has no Recycle Bin."));
            if (Directory.Exists(path)) FileSystem.DeleteDirectory(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
            else FileSystem.DeleteFile(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
            if (File.Exists(path) || Directory.Exists(path)) throw new IOException(path);
        }

        public void Restore(string path) => RecycleBin.Restore(path);
    }
}
