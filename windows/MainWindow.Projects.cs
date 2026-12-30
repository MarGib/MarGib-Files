using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Controls;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using ContextMenu = System.Windows.Controls.ContextMenu;

namespace MarGibFiles;

/// <summary>"My Projects" in the sidebar: repositories that the user works in, with what waits in each of them.</summary>
public partial class MainWindow
{
    /// <summary>The rest is behind "More…".</summary>
    private const int ShownProjects = 8;

    /// <summary>Numbers are read again after this time, and only while somebody can see them.</summary>
    private static readonly TimeSpan ProjectsRest = TimeSpan.FromMinutes(5);

    /// <summary>Zeros where Git was not asked: on a server, on a USB disk, or without the trust of the user.</summary>
    private static (int Changes, int Ahead, int Behind, DateTime? Checked)? NumbersOf(GitStatus? status, DateTime? checkedAt) =>
        status is { IsPartial: false } ? (status.Changes.Count, status.Distance?.Ahead ?? 0, status.Distance?.Behind ?? 0, checkedAt) : (0, 0, 0, null);

    private Projects? _projects;
    private Projects MyProjects => _projects ??= new(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "projects.json"));

    /// <summary>What was found out; null when the folder was moved or its disk is not there.</summary>
    private readonly Dictionary<string, (int Changes, int Ahead, int Behind, DateTime? Checked)?> _projectStates = new(StringComparer.OrdinalIgnoreCase);
    private DateTime _projectsRead;
    private bool _isReadingProjects, _showsAllProjects;

    /// <summary>The user works in it: its Git window was opened, or it was added by hand.</summary>
    private void AddProject(GitState state)
    {
        if (!MyProjects.Add(state.Place.Root)) return;
        LearnProject(state);
        BuildSidebar();
    }

    private void RemoveProject(string path)
    {
        MyProjects.Remove(path);
        BuildSidebar();
    }

    private void ToggleProject()
    {
        if (ActiveGit is not { } state) return;
        if (MyProjects.Has(state.Place.Root)) RemoveProject(state.Place.Root); else AddProject(state);
    }

    /// <summary>A panel or a window has looked at a repository, so its numbers are known without asking again.</summary>
    private void LearnProject(GitState state)
    {
        if (state.Status is { IsPartial: false } status && MyProjects.Has(state.Place.Root) && SetProject(state.Place.Root, NumbersOf(status, state.Place.LastFetch))) BuildSidebar();
    }

    private bool SetProject(string path, (int, int, int, DateTime?)? now)
    {
        if (_projectStates.TryGetValue(path, out var before) && before.Equals(now)) return false;
        _projectStates[path] = now;
        return true;
    }

    private void AddProjects()
    {
        var list = MyProjects.List;
        var sites = SiteService.Saved;
        if (!_showGit) list = new();
        if (list.Count + sites.Count == 0) return;
        // A repository that is a website too has one row
        list = list.Where(p => !sites.Exists(s => s.Here.Equals(p.Path.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase))).ToList();
        AddHeading(T("My Projects")).MouseRightButtonUp += (_, e) =>
        {
            e.Handled = true;
            var menu = new ContextMenu();
            if (_showGit) AddMenuItem(menu, T("Check All Servers"), CheckProjectsAsync);
            menu.IsOpen = menu.HasItems;
        };
        foreach (var site in _showsAllProjects ? sites : sites.Take(ShownProjects)) AddSiteRow(site, _showGit && _projectStates.TryGetValue(site.Here, out var git) ? git : null);
        foreach (var (path, name) in _showsAllProjects ? list : list.Take(Math.Max(0, ShownProjects - sites.Count))) AddProjectRow(path, name);
        if (list.Count + sites.Count > ShownProjects)
        {
            var more = MakeRow(Ui.Text(T(_showsAllProjects ? "Fewer" : "More…"), "TextSecondary", 11.5), "");
            more.ToolTip = null;
            more.Click += (_, _) => { _showsAllProjects = !_showsAllProjects; BuildSidebar(); };
            SidebarStack.Children.Add(more);
        }
        _ = ReadProjectsAsync();
    }

    private void AddProjectRow(string path, string name)
    {
        bool isKnown = _projectStates.TryGetValue(path, out var state), isGone = isKnown && state == null;
        var dock = new DockPanel();
        var tip = new List<string> { path };
        void Number(int count, string sign, string color, string text)
        {
            if (count == 0) return;
            var number = Ui.Text($"{sign} {count}", color, 11.5);
            (number.Margin, number.VerticalAlignment) = (new Thickness(7, 0, 0, 0), VerticalAlignment.Center);
            DockPanel.SetDock(number, Dock.Right);
            dock.Children.Add(number);
            tip.Insert(1, T(text, count));
        }
        string Name() => string.Join(", ", tip.Skip(1).Prepend(name));
        if (state is { } n)
        {
            // From the right end
            Number(n.Behind, "↓", "AccentBlue", "Commits to pull: {0}");
            Number(n.Ahead, "↑", "AccentBlue", "Commits to send: {0}");
            Number(n.Changes, "●", "AccentAmber", "changed files: {0}");
            if (n.Checked is { } time) tip.Add(T("Server checked: {0}", time.ToString("g")));
        }
        if (isGone) tip.Add(T("This folder is not there now."));
        dock.Children.Add(RowContent(Symbols.Branch, name));
        var row = AddRow(dock, path, string.Join("\n", tip), menu => AddMenuItem(menu, T("Remove from List"), () => { RemoveProject(path); return Task.CompletedTask; }), Name());
        if (isGone) row.Opacity = 0.5;
    }

    /// <summary>One after another, so that only one Git runs, and only for what this computer can answer itself.</summary>
    private async Task ReadProjectsAsync()
    {
        if (_isReadingProjects || !_sidebarVisible || !_showGit || !IsLoaded || MyProjects.List.Count == 0 || DateTime.UtcNow - _projectsRead < ProjectsRest) return;
        _isReadingProjects = true;
        try
        {
            await Task.Delay(500); // the program is shown first
            await GitService.FindProgramAsync();
            if (GitService.Program is not { } program) return;
            bool isOther = false;
            foreach (var (path, _) in MyProjects.List)
            {
                var now = await Task.Run(() => LookAtProject(path, program));
                isOther |= MyProjects.Has(path) && SetProject(path, now);
            }
            _projectsRead = DateTime.UtcNow;
            if (isOther) BuildSidebar();
        }
        finally { _isReadingProjects = false; }
    }

    private static (int, int, int, DateTime?)? LookAtProject(string path, GitProgram program)
    {
        try
        {
            // A server or a USB disk is not woken up for this
            if (path.StartsWith(@"\\", StringComparison.Ordinal) || new DriveInfo(path.Substring(0, 1)).DriveType != DriveType.Fixed) return Directory.Exists(path) ? NumbersOf(null, null) : null;
            if (GitPlace.At(path) is not { } place) return null;
            return NumbersOf(new GitRepository(place, program, GitService.Trusted).Status(), place.LastFetch);
        }
        catch (Exception ex) when (ex is GitException or IOException or UnauthorizedAccessException or ArgumentException) { return NumbersOf(null, null); }
    }

    private async Task CloneRepositoryAsync()
    {
        bool isLeft = _leftActive;
        await GitService.FindProgramAsync();
        // One repository inside of another is seldom what is wanted, so it goes beside it
        string folder = GitOf(isLeft).State is { } state && Path.GetDirectoryName(state.Place.Root) is { } beside ? beside
            : !Tab(isLeft).IsRemote && Directory.Exists(Tab(isLeft).Path) ? Tab(isLeft).Path : Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        if (await CloneWindow.ShowAsync(this, folder) is not ({ } made, var isCloned)) return;
        await NavigateAsync(isLeft, made);
        if (GitPlace.At(made) is not { } place) return;
        var now = GitService.StateOf(place);
        ShowToast(isCloned ? T("Cloned: {0}", now.Name) : T("The repository is ready. Your first commit begins its history."));
        if (isCloned && await CloneWindow.OfferSubmodulesAsync(this, now)) await RefreshPanelAsync(isLeft);
    }

    /// <summary>Asks the server of every project, one after another.</summary>
    private async Task CheckProjectsAsync()
    {
        if (GitService.Program is not { } program) { GitService.ShowInstall(this); return; }
        var list = MyProjects.List;
        var failed = new List<string>();
        try
        {
            await GitService.WithProgressAsync(this, T("Check All Servers"), (cancel, _) =>
            {
                foreach (var (path, name) in list)
                {
                    cancel.ThrowIfCancellationRequested();
                    if (GitPlace.At(path) is not { } place || place.Config.AddressFor(place.Head.Branch ?? "").Kind is not (ServerKind.GitHub or ServerKind.Server)) continue;
                    try { new GitRepository(place, program, GitService.Trusted).Fetch(cancel, _ => { }); }
                    catch (GitException ex) { failed.Add($"{name}: {GitService.ShortTextOf(ex)}"); }
                    catch (IOException ex) { failed.Add($"{name}: {ex.Message}"); }
                }
            }, T("Checking the server…"));
        }
        catch (OperationCanceledException) { return; }
        _projectsRead = default;
        _ = ReadProjectsAsync();
        foreach (bool isLeft in new[] { true, false }) GitOf(isLeft).State?.Ask();
        if (failed.Count == 0) ShowToast(T("All servers were checked."));
        else DialogsService.ShowInfo(this, T("Check All Servers"), string.Join("\n", failed));
    }
}
