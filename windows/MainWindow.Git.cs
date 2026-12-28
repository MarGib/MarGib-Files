using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Controls;
using MarGibFiles.Git;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using ContextMenu = System.Windows.Controls.ContextMenu;
using MenuItem = System.Windows.Controls.MenuItem;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles;

/// <summary>Git in the panels: the branch behind the path, signs of files, and the menu.</summary>
public partial class MainWindow
{
    /// <summary>What Git has to do with the folder of a panel.</summary>
    private sealed class GitView
    {
        public GitState? State;
        public Action? OnChanged;
        public string Path = "", Folder = ""; // the folder on the disk, and the same one from the folder of the repository
        public GitSigns Signs = new();
        public readonly Dictionary<string, GitSigns> OtherFolders = new(StringComparer.OrdinalIgnoreCase); // for lists with files of many folders
        public HashSet<string> Ignored = new();
        public int IgnoredLook;
    }

    private readonly GitView _leftGitView = new(), _rightGitView = new();
    private readonly Dictionary<GitPlace, GitWindow> _gitWindows = new();
    private bool _showGit = true, _dimIgnored = true;

    private GitView GitOf(bool isLeft) => isLeft ? _leftGitView : _rightGitView;
    private GitState? ActiveGit => GitOf(_leftActive).State;

    /// <summary>Another folder is on the screen. In the same repository everything stays, elsewhere the branch goes at once.</summary>
    private void MoveGit(bool isLeft, PanelTabState tab)
    {
        var git = GitOf(isLeft);
        if (git.State == null || tab.Path.Equals(git.Path, StringComparison.OrdinalIgnoreCase)) return;
        string root = git.State.Place.Root.TrimEnd('\\') + "\\";
        bool isInside = !tab.IsRemote && (tab.Path.TrimEnd('\\') + "\\").StartsWith(root, StringComparison.OrdinalIgnoreCase);
        git.Ignored = new();
        if (isInside)
        {
            (git.Path, git.Folder) = (tab.Path, tab.Path.TrimEnd('\\').Length < root.Length ? "" : tab.Path.TrimEnd('\\').Substring(root.Length).Replace('\\', '/'));
            ShowGit(isLeft);
        }
        else SetGit(isLeft, null, "", "");
    }

    /// <summary>Looks in the background whether a folder belongs to a repository. The list is on the screen already.</summary>
    private async Task LookForGitAsync(bool isLeft)
    {
        var tab = Tab(isLeft);
        string path = tab.Path;
        if (!_showGit || tab.IsRemote) { SetGit(isLeft, null, "", ""); return; }
        var (place, folder, head, address) = await Task.Run(() =>
        {
            var found = GitPlace.Find(path);
            var at = found?.Head ?? default;
            return (found, found?.Relative(path) ?? "", at, found?.Config.AddressFor(at.Branch ?? "") ?? GitAddress.OnlyHere);
        });
        if (Tab(isLeft) != tab || tab.Path != path || !_showGit) return;
        var state = place == null ? null : GitService.StateOf(place);
        state?.Glance(head, address);
        SetGit(isLeft, state, path, folder);
        state?.Ask(folder);
    }

    private void SetGit(bool isLeft, GitState? state, string path, string folder)
    {
        var git = GitOf(isLeft);
        if (git.State != state)
        {
            if (git.State != null)
            {
                git.State.Changed -= git.OnChanged;
                git.State.Release();
            }
            git.State = state;
            git.Ignored = new();
            if (state != null)
            {
                git.OnChanged ??= () => { ShowGit(isLeft); _ = LookForIgnoredAsync(isLeft); };
                state.Changed += git.OnChanged;
                state.Use();
            }
        }
        (git.Path, git.Folder) = (path, folder);
        ShowGit(isLeft);
    }

    private void ShowGit(bool isLeft)
    {
        var git = GitOf(isLeft);
        var badge = isLeft ? LeftGit : RightGit;
        badge.Show(git.State);
        badge.IsActive = isLeft == _leftActive;
        (isLeft ? LeftPathRow : RightPathRow).InvalidateMeasure();
        git.OtherFolders.Clear();
        git.Signs = git.State?.Status?.SignsIn(git.Folder) ?? new();
        List(isLeft).GitMarks = git.State == null ? null : item => MarksOf(git, item);
        UpdatePanelFooter(isLeft);
        UpdateGitButton();
    }

    private (GitSign?, bool) MarksOf(GitView git, FileEntryItem item)
    {
        // In lists of many folders, such as found files, each file is looked for in its own one
        bool isHere = item.Name.IndexOf('\\') < 0 && item.FullPath.Length == git.Path.TrimEnd('\\').Length + 1 + item.Name.Length;
        if (isHere) return (git.Signs[item.Name], git.Ignored.Contains(item.Name));
        string folder = item.Folder, root = git.State!.Place.Root.TrimEnd('\\') + "\\";
        if (!git.OtherFolders.TryGetValue(folder, out var signs))
        {
            string whole = folder + "\\";
            signs = git.State.Status is { } status && whole.StartsWith(root, StringComparison.OrdinalIgnoreCase) ? status.SignsIn(whole.Substring(root.Length).TrimEnd('\\').Replace('\\', '/')) : new();
            git.OtherFolders[folder] = signs;
        }
        return (signs[Path.GetFileName(item.FullPath)], false);
    }

    private async Task LookForIgnoredAsync(bool isLeft)
    {
        var git = GitOf(isLeft);
        int look = ++git.IgnoredLook;
        if (git.State is not { Status: not null, Repository: { } repository } state || !_dimIgnored || View(isLeft).IsFlat || View(isLeft).IsResults) return;
        string folder = git.Folder;
        var names = (isLeft ? _leftItems : _rightItems).Where(x => !x.IsParentEntry).Select(x => x.Name).ToList();
        if (names.Count == 0) return;
        try
        {
            var ignored = await Task.Run(() => repository.Ignored(folder, names));
            if (look != git.IgnoredLook || git.State != state || git.Folder != folder || ignored.SetEquals(git.Ignored)) return;
            git.Ignored = ignored;
            List(isLeft).Refresh();
        }
        catch (Exception ex) when (ex is GitException or IOException or OperationCanceledException) { } // the names stay as they are
    }

    private string GitFooter(bool isLeft)
    {
        if (GitOf(isLeft).State is not { } state) return "";
        if (state.Status is { IsPartial: false, Changes.Count: > 0 } status) return " · " + T("Changed in Git: {0}", status.Changes.Count);
        return state.Address.Kind == ServerKind.OnlyHere ? " · " + T("Git: only on this computer") : "";
    }

    private void UpdateGitButton()
    {
        BtnGit.IsEnabled = ActiveGit != null;
        LeftGit.IsActive = _leftActive;
        RightGit.IsActive = !_leftActive;
    }

    private void ApplyGitSettings()
    {
        _ = LookForGitAsync(true);
        _ = LookForGitAsync(false);
        foreach (bool isLeft in new[] { true, false })
        {
            GitOf(isLeft).Ignored = new();
            List(isLeft).Refresh();
        }
    }

    // ── Commands ──

    /// <summary>The repository of the active panel; tells why nothing happens where there is none.</summary>
    private GitState? NeedGit()
    {
        if (ActiveGit is not { } state) { ShowToast(T("This folder is not in a Git repository.")); return null; }
        if (GitService.Program == null) { GitService.ShowInstall(this); return null; }
        if (state.Problem?.Reason == GitReason.NotTrusted)
        {
            if (!GitService.AskToTrust(this, state, state.Problem.Found)) return null;
            state.Ask(now: true);
        }
        else if (state.Problem?.Reason == GitReason.NotOwner) { GitService.ShowProblem(this, state, state.Problem); return null; }
        return state;
    }

    /// <summary>The selected file or folder from the folder of the repository, or the folder of the panel.</summary>
    private (string Path, bool IsFolder) GitTarget(GitState state)
    {
        if (ActiveGrid.SelectedItem is { IsParentEntry: false } item && state.Place.Relative(item.FullPath) is { } path) return (path, item.IsDirectory);
        return (GitOf(_leftActive).Folder, true);
    }

    private GitWindow? OpenGitWindow()
    {
        if (NeedGit() is not { } state) return null;
        if (!_gitWindows.TryGetValue(state.Place, out var window))
        {
            window = _gitWindows[state.Place] = new GitWindow(this, state);
            window.Closed += (_, _) => { _gitWindows.Remove(state.Place); Activate(); };
            window.Show();
        }
        if (window.WindowState == WindowState.Minimized) window.WindowState = WindowState.Normal;
        window.Activate();
        return window;
    }

    private void ShowGitChanges() => OpenGitWindow()?.ShowChanges(null);

    private void ShowGitDiff()
    {
        if (ActiveGit is { } state && ActiveGrid.SelectedItem is { IsParentEntry: false } && GitTarget(state) is var (path, _)) OpenGitWindow()?.ShowChanges(path);
        else OpenGitWindow()?.ShowChanges(null);
    }

    private void ShowGitHistory()
    {
        if (OpenGitWindow() is not { } window || ActiveGit is not { } state) return;
        var (path, isFolder) = GitTarget(state);
        window.ShowHistory(path, !isFolder);
    }

    /// <summary>All changed files of the repository as a list on which every command works.</summary>
    private void ShowOnlyChanged()
    {
        if (NeedGit() is not { } state) return;
        if (state.Status is not { } status || status.Changes.Count == 0) { ShowToast(T("no changes|Git")); return; }
        var items = new List<FileEntryItem>();
        foreach (var change in status.Changes.Where(c => c.Sign != GitSign.Deleted))
        {
            string path = state.Place.Full(change.Path);
            if (FileSystemService.EntryOf(path) is { } item) items.Add(item);
        }
        ShowResults(_leftActive, items);
    }

    private async Task GitFetchAsync()
    {
        if (NeedGit() is { } state) await GitService.FetchAsync(this, state);
    }

    private async Task GitPullAsync()
    {
        if (NeedGit() is { } state) await GitService.PullAsync(this, state);
    }

    private async Task GitPushAsync()
    {
        if (NeedGit() is { } state) await GitService.PushAsync(this, state);
    }

    private void OpenGitPage()
    {
        if (NeedGit() is not { } state) return;
        if (state.Address.Page is { } page) GitService.OpenPage(page);
        else ShowToast(T("This repository has no page on the Internet."));
    }

    private async Task CopyGitLinkAsync()
    {
        if (NeedGit() is not { Repository: { } repository } state) return;
        var (path, isFolder) = GitTarget(state);
        try
        {
            var link = await Task.Run(() => repository.Link(path, isFolder));
            if (link == null) { ShowToast(T("Links to files work only for GitHub.")); return; }
            if (GitService.CopyText(link.Value.Address)) ShowToast(link.Value.IsSent ? T("The link is copied.") : T("The link is copied, but this version was not pushed yet."));
        }
        catch (GitException ex) { GitService.ShowProblem(this, state, ex); }
        catch (IOException ex) { ShowToast(ex.Message); }
    }

    private async Task GitRestoreAsync()
    {
        if (NeedGit() is not { Status: { } status } state) return;
        var chosen = new List<GitChange>();
        foreach (var item in GetSelectedItems(ActiveGrid))
            if (state.Place.Relative(item.FullPath) is { } path)
                chosen.AddRange(status.Changes.Where(c => c.Path.Equals(path, StringComparison.OrdinalIgnoreCase) || item.IsDirectory && c.Path.StartsWith(path + "/", StringComparison.OrdinalIgnoreCase)));
        if (!chosen.Any(GitRepository.CanRestore)) { ShowToast(T("There is no other version of this file.")); return; }
        await GitService.RestoreAsync(this, state, chosen);
    }

    // ── Menus ──

    /// <summary>Branches are read when the menu opens.</summary>
    private MenuItem GitBranchMenu()
    {
        var menu = Group("gitBranch", "Branch");
        menu.Items.Add(new MenuItem { Header = "…", IsEnabled = false });
        menu.SubmenuOpened += async (_, e) => { if (ReferenceEquals(e.OriginalSource, menu)) await FillBranchesAsync(menu); };
        return menu;
    }

    private async Task FillBranchesAsync(MenuItem menu)
    {
        if (ActiveGit is not { Repository: { } repository } state) return;
        List<GitBranch> branches;
        try { branches = await Task.Run(repository.Branches); }
        catch (Exception ex) when (ex is GitException or IOException) { branches = new(); }
        const int most = 20;
        menu.Items.Clear();
        foreach (var branch in branches.Take(most))
        {
            var item = new MenuItem { Header = (branch.Remote == null ? branch.Name : $"{branch.Remote}/{branch.Name}").Replace("_", "__"), IsChecked = branch.IsCurrent };
            item.Click += async (_, _) => { if (!branch.IsCurrent) await GitService.SwitchAsync(this, state, branch); };
            menu.Items.Add(item);
        }
        if (menu.Items.Count > 0) menu.Items.Add(new Separator());
        var create = new MenuItem { Header = T("New Branch…") };
        create.Click += async (_, _) => await GitService.CreateBranchAsync(this, state);
        menu.Items.Add(create);
        if (branches.Count <= most) return;
        var all = new MenuItem { Header = T("All Branches…") };
        all.Click += (_, _) => OpenGitWindow()?.ShowBranches();
        menu.Items.Add(all);
    }

    private object[] GitItems(bool withServer) => new object[] { "gitWindow", "gitDiff", "gitHistory", "gitOnlyChanged", "-" }
        .Concat(withServer ? new object[] { "gitFetch", "gitPull", "gitPush" } : new object[0]).Concat(new object[] { GitBranchMenu(), "-", "gitOpenPage", "gitCopyLink", "terminalHere" }).ToArray();

    private void LeftGit_Click(object? sender, EventArgs e) => ShowGitMenu(true);
    private void RightGit_Click(object? sender, EventArgs e) => ShowGitMenu(false);

    private void ShowGitMenu(bool isLeft)
    {
        if (_leftActive != isLeft)
        {
            _leftActive = isLeft;
            UpdateActiveBorder();
        }
        if (ActiveGit is not { } state) return;
        if (state.Problem?.Reason is GitReason.NotTrusted or GitReason.NotOwner) { NeedGit(); return; }
        var menu = new ContextMenu { PlacementTarget = isLeft ? LeftGit : RightGit, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom, VerticalOffset = 4, MinWidth = 330 };
        menu.Items.Add(GitHeader(state, menu));
        if (GitService.Program == null)
        {
            var install = new MenuItem { Header = T("How to Install Git…") };
            install.Click += (_, _) => GitService.ShowInstall(this);
            menu.Items.Add(install);
        }
        else Fill(menu, GitItems(withServer: false));
        AddSymbols(menu);
        menu.IsOpen = true;
    }

    /// <summary>Where the repository lives, how it stands, and three buttons for the server.</summary>
    private FrameworkElement GitHeader(GitState state, ContextMenu menu)
    {
        var lines = new StackPanel { Margin = new Thickness(10, 6, 10, 4) };
        lines.Children.Add(Ui.Text(state.Address.Kind == ServerKind.OnlyHere ? state.Name : GitBadge.PlaceOf(state.Address), size: 14, bold: true));
        var status = state.Status;
        string about = T("Branch: {0}", state.BranchName);
        if (status != null) about += "   •   " + (status.IsPartial ? T("Large repository") : status.Changes.Count == 0 ? T("no changes|Git") : T("Changed files: {0}", status.Changes.Count));
        lines.Children.Add(Ui.Note(about));
        var (ahead, behind) = status?.Distance ?? (0, 0);
        if (ahead + behind > 0) lines.Children.Add(Ui.Note(string.Join("   •   ", new[] { ahead > 0 ? T("To push: {0}", ahead) : "", behind > 0 ? T("To pull: {0}", behind) : "" }.Where(x => x.Length > 0))));
        if (state.Place.Unfinished is { } unfinished) lines.Children.Add(Ui.Text(T("Something is unfinished here: {0}. Finish it in a terminal first.", GitService.NameOf(unfinished)), "AccentAmber", 12));
        if (state.Address.Kind != ServerKind.OnlyHere && GitService.Program != null)
        {
            lines.Children.Add(Ui.Note(GitBadge.LastFetch(state)));
            var buttons = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1, Margin = new Thickness(-3, 9, -3, 2) };
            bool wantsPush = ahead > 0 || status is { Upstream: null, Commit: not null, Branch: not null };
            foreach (var (id, title, isOn, isMain) in new[]
            {
                ("gitFetch", T("Check|Git"), true, false), ("gitPull", behind > 0 ? $"{T("Pull|Git")} {behind}" : T("Pull|Git"), behind > 0, behind > 0), ("gitPush", ahead > 0 ? $"{T("Push|Git")} {ahead}" : T("Push|Git"), wantsPush, wantsPush && behind == 0)
            })
            {
                var button = new Button { Content = title, IsEnabled = isOn, Style = (Style)FindResource(isMain ? "PrimaryButton" : "ActionButton"), Margin = new Thickness(3, 0, 3, 0), Padding = new Thickness(8, 6, 8, 7), FontSize = 12.5, ToolTip = _commands[id].Title() };
                button.Click += async (_, _) => { menu.IsOpen = false; await _commands[id].Run(); };
                buttons.Children.Add(button);
            }
            lines.Children.Add(buttons);
        }
        // Drawn without the background and the highlight of other rows
        var host = new FrameworkElementFactory(typeof(ContentPresenter));
        host.SetValue(ContentPresenter.ContentSourceProperty, "Header");
        return new MenuItem { Header = lines, Template = new ControlTemplate(typeof(MenuItem)) { VisualTree = host }, Focusable = false, StaysOpenOnClick = true };
    }
}
