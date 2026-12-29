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
using MenuItem = System.Windows.Controls.MenuItem;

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
    private MenuItem? _gitMenu;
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
                git.OnChanged ??= () => { ShowGit(isLeft); if (GitOf(isLeft).State is { } known) LearnProject(known); _ = LookForIgnoredAsync(isLeft); };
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
        if (Tab(isLeft).Place is PastPlace past) badge.Show(past); else if (Tab(isLeft).Place is ArchivePlace archive) badge.Show(archive); else badge.Show(git.State);
        badge.IsActive = isLeft == _leftActive;
        (isLeft ? LeftPathRow : RightPathRow).InvalidateMeasure();
        git.OtherFolders.Clear();
        git.Signs = git.State?.Status?.SignsIn(git.Folder) ?? new();
        // Folders that are repositories of their own have nothing in them in a version of the past
        List(isLeft).GitMarks = Tab(isLeft).Place is PastPlace ? item => (null, item.Handle is Servers.ServerEntry { IsBroken: true }) : git.State == null ? null : item => MarksOf(git, item);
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
        int conflicts = state.Status?.Changes.Count(c => c.Sign == GitSign.Conflict) ?? 0;
        if (conflicts > 0) return " · " + T("Git: files with a conflict: {0}", conflicts);
        if (state.Place.Unfinished != null) return " · " + T("Git: something is not finished yet");
        if (state.Status is { IsPartial: false, Changes.Count: > 0 } status) return " · " + T("Changed in Git: {0}", status.Changes.Count);
        return state.Address.Kind == ServerKind.OnlyHere ? " · " + T("Git: only on this computer") : "";
    }

    private void UpdateGitButton()
    {
        ShowKeysOfPlace();
        bool isRepository = HasHistory;
        if ((BtnGit.Visibility == Visibility.Visible) != (isRepository && !_hiddenButtons.Contains("gitWindow"))) ShowToolbarButtons();
        if (_gitMenu != null) _gitMenu.Visibility = isRepository ? Visibility.Visible : Visibility.Collapsed;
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
        if (ActiveGit is { } state) return IsReady(state) ? state : null;
        ShowToast(T("This folder is not in a Git repository."));
        return null;
    }

    private bool IsReady(GitState state)
    {
        if (GitService.Program == null) { GitService.ShowInstall(this); return false; }
        if (state.Problem?.Reason == GitReason.NotTrusted)
        {
            if (!GitService.AskToTrust(this, state, state.Problem.Found)) return false;
            state.Ask(now: true);
        }
        else if (state.Problem?.Reason == GitReason.NotOwner) { GitService.ShowProblem(this, state, state.Problem); return false; }
        return true;
    }

    /// <summary>The selected file or folder from the folder of the repository, or the folder of the panel.</summary>
    private (string Path, bool IsFolder) GitTarget(GitState state)
    {
        if (ActiveGrid.SelectedItem is { IsParentEntry: false } item && state.Place.Relative(item.FullPath) is { } path) return (path, item.IsDirectory);
        return (GitOf(_leftActive).Folder, true);
    }

    internal GitWindow? OpenGitWindow(GitState? state = null)
    {
        if (state == null ? (state = NeedGit()) == null : !IsReady(state)) return null;
        if (!_gitWindows.TryGetValue(state.Place, out var window))
        {
            window = _gitWindows[state.Place] = new GitWindow(this, state);
            window.Closed += (_, _) => { _gitWindows.Remove(state.Place); Activate(); };
            window.Show();
            AddProject(state);
        }
        if (window.WindowState == WindowState.Minimized) window.WindowState = WindowState.Normal;
        window.TakeFolder(ActiveTab.Path);
        window.Activate();
        return window;
    }

    private async Task ShowGitChangesAsync()
    {
        if (ActivePast is not { } past) OpenGitWindow()?.ShowChanges(null);
        else if (await StateInAsync(past.Root) is { } state) OpenGitWindow(state)?.ShowChanges(null);
    }

    /// <summary>The chosen file, all changed files of a folder, or those that are marked.</summary>
    private async Task ShowGitDiffAsync()
    {
        if (ActivePast is { } past) { await ComparePastAsync(past); return; }
        if (NeedGit() is not { } state) return;
        var marked = GetSelectedItems(ActiveGrid).Select(i => state.Place.Relative(i.FullPath)).OfType<string>().ToList();
        var (path, isFolder) = GitTarget(state);
        if (marked.Count > 1) GitService.CompareWithLast(state, "", marked, path);
        else GitService.CompareWithLast(state, path, null, isFolder ? null : path);
    }

    private async Task ShowGitHistoryAsync()
    {
        if (ActivePast is { } past) { await ShowPastHistoryAsync(past); return; }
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
        menu.SubmenuOpened += async (_, e) => { if (ReferenceEquals(e.OriginalSource, menu) && ActiveGit is { } state) await GitMenu.FillBranchesAsync(menu, this, state, () => OpenGitWindow()?.ShowBranches()); };
        return menu;
    }

    private object[] GitItems(bool withServer) => new object[] { "gitWindow", "gitDiff", "gitHistory", "gitPast", "gitOnlyChanged", "-" }
        .Concat(withServer ? new object[] { "gitFetch", "gitPull", "gitPush" } : new object[0]).Concat(new object[] { GitBranchMenu(), "-", "gitOpenPage", "gitCopyLink", "terminalHere", "gitProject" }).ToArray();

    private void LeftGit_Click(object? sender, EventArgs e) => ShowGitMenu(true);
    private void RightGit_Click(object? sender, EventArgs e) => ShowGitMenu(false);

    private void ShowGitMenu(bool isLeft)
    {
        if (_leftActive != isLeft)
        {
            _leftActive = isLeft;
            UpdateActiveBorder();
        }
        if (ActiveTab.Place is ArchivePlace archive) { ShowArchiveMenu(isLeft, archive); return; }
        if (ActivePast != null) { _ = ChooseVersionAsync(); return; }
        if (ActiveGit is not { } state) return;
        if (GitService.IsMissing || state.Problem?.Reason is GitReason.NotTrusted or GitReason.NotOwner) { NeedGit(); return; }
        var menu = GitMenu.Under(isLeft ? LeftGit : RightGit);
        menu.Items.Add(GitMenu.Header(this, state, menu));
        Fill(menu, GitItems(withServer: false));
        AddSymbols(menu);
        menu.IsOpen = true;
    }
}
