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
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles;

/// <summary>A folder as it was at some commit, in a panel: choosing the version, and work with its files.</summary>
public partial class MainWindow
{
    private GitPast? ActivePast => (ActiveTab.Place as PastPlace)?.Past;

    /// <summary>Whether the files have a history, in the present or in the past.</summary>
    private bool HasHistory => ActiveGit != null || ActivePast != null;

    /// <summary>The repository of a version, also when no panel is in it.</summary>
    private async Task<GitState?> StateInAsync(string root)
    {
        if (await Task.Run(() => GitPlace.Find(root)) is { } place) return GitService.StateOf(place);
        ShowToast(T("The repository of this version is not there any more."));
        return null;
    }

    /// <summary>Shows a version in the panel next to the active one, so that both can be seen together.</summary>
    internal async void OpenVersion(GitState state, string commit, string label, string folder)
    {
        Activate();
        await ShowVersionAsync(!_leftActive, state.Place.Root, commit, label, folder);
    }

    /// <summary>From a window that waits for an answer, such as the preview, too.</summary>
    internal async void OpenCommit(Window from, GitState state, string id)
    {
        if (OpenGitWindow(state) is not { } window) return;
        window.ShowCommit(id);
        // Such a window switches off all others. The one it belongs to stays so, because closing it would close both
        for (Window? w = from; w != null; w = w.Owner) if (w == window) return;
        EnableWindow(new System.Windows.Interop.WindowInteropHelper(window).Handle, true);
        await System.Windows.Threading.Dispatcher.Yield();
        window.Activate();
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")] private static extern bool EnableWindow(IntPtr window, bool isOn);

    private async Task ShowVersionAsync(bool isLeft, string root, string commit, string label, string folder)
    {
        await NavigateAsync(isLeft, new GitPast(root, commit, label).PathOf(folder));
        FocusGridRow(List(isLeft));
    }

    /// <summary>The latest versions of the shown folder. From a version of the past others are shown in its place.</summary>
    private async Task ChooseVersionAsync()
    {
        const int mostCommits = 12, mostTags = 8, longest = 48;
        bool isLeft = _leftActive;
        var past = ActivePast;
        string folder = past != null ? GitPast.Inside(ActiveTab.Path) : GitOf(isLeft).Folder;
        var state = past != null ? await StateInAsync(past.Root) : NeedGit();
        if (state?.Repository is not { } repository) return;
        List<GitCommit> commits;
        List<GitReference> tags;
        try
        {
            (commits, tags) = await Task.Run(() =>
            {
                var references = repository.References();
                if (repository.Commit("HEAD") == null) return (new List<GitCommit>(), references.Tags);
                using var log = repository.Log(new GitLogScope { Reference = "HEAD", Path = folder });
                return (log.Read(mostCommits), references.Tags);
            });
        }
        catch (GitException ex) { GitService.ShowProblem(this, state, ex); return; }
        catch (IOException ex) { ShowToast(ex.Message); return; }
        if (_leftActive != isLeft || ActivePast != past && ActivePast?.Key != past?.Key) return;
        if (commits.Count + tags.Count == 0) { ShowToast(T("This folder has no earlier versions.")); return; }

        bool side = past != null ? isLeft : !isLeft;
        var menu = GitMenu.Under(isLeft ? LeftPathRow : RightPathRow);
        string root = state.Place.Root;
        void Add(string id, string title, string label)
        {
            var item = GitMenu.Item(title.Replace("_", "__"), () => _ = ShowVersionAsync(side, root, id, label, folder));
            item.IsChecked = past?.Id == id;
            menu.Items.Add(item);
        }
        if (past != null)
        {
            string now = ((PastPlace)ActiveTab.Place!).Now(ActiveTab.Path);
            menu.Items.Add(GitMenu.Item(T("Files on Disk, Now"), () => _ = NavigateAsync(isLeft, now)));
            menu.Items.Add(new Separator());
        }
        // A long subject would make the menu wider than the panel
        foreach (var c in commits) Add(c.Id, $"{c.Date:d}  {(c.Subject.Length > longest ? c.Subject.Substring(0, longest - 1) + "…" : c.Subject)}", c.Date.ToString("d"));
        if (tags.Count > 0 && commits.Count > 0) menu.Items.Add(new Separator());
        foreach (var tag in tags.Take(mostTags)) Add(tag.Commit, tag.Name, tag.Name);
        menu.Items.Add(new Separator());
        menu.Items.Add(GitMenu.Item(T("All Versions…"), () => OpenGitWindow(state)?.ShowHistory(folder, false)));
        menu.IsOpen = true;
    }

    /// <summary>What has changed since the shown version.</summary>
    private async Task ComparePastAsync(GitPast past)
    {
        var paths = GetSelectedItems(ActiveGrid).Select(i => GitPast.Inside(i.FullPath)).ToList();
        string folder = GitPast.Inside(ActiveTab.Path);
        if (await StateInAsync(past.Root) is not { } state || !IsReady(state)) return;
        var before = new GitVersion(past.Id, $"{past.Id.Substring(0, 7)} • {past.Label}");
        if (paths.Count > 1) DiffWindow.Open(state, before, GitVersion.Disk, "", paths);
        else DiffWindow.Open(state, before, GitVersion.Disk, paths.FirstOrDefault() ?? folder);
    }

    private async Task ShowPastHistoryAsync(GitPast past)
    {
        var item = ActiveGrid.SelectedItem is { IsParentEntry: false } chosen ? chosen : null;
        string path = GitPast.Inside(item?.FullPath ?? ActiveTab.Path);
        if (await StateInAsync(past.Root) is { } state) OpenGitWindow(state)?.ShowHistory(path, item is { IsDirectory: false });
    }

    // ── Comparing panels ──

    /// <summary>
    /// Files that hold the same in a version of the past and in the other panel, and how many of them have other line ends.
    /// Null when no panel shows the past; then dates and sizes are compared.
    /// </summary>
    private async Task<(HashSet<string> Same, int LineEnds)?> SameAsThenAsync()
    {
        if (!(Tab(true).Place is PastPlace || Tab(false).Place is PastPlace)) return null;
        bool isLeftPast = Tab(true).Place is PastPlace;
        var place = (PastPlace)Tab(isLeftPast).Place!;
        var now = (isLeftPast ? _rightItems : _leftItems).Where(i => !i.IsDirectory).GroupBy(i => i.Name, StringComparer.OrdinalIgnoreCase).ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);
        var then = (isLeftPast ? _leftItems : _rightItems).Where(i => !i.IsDirectory).ToList();
        return await Task.Run(() =>
        {
            var (same, lineEnds) = (new HashSet<string>(StringComparer.OrdinalIgnoreCase), 0);
            foreach (var file in then)
            {
                if (!now.TryGetValue(file.Name, out var other)) continue;
                try
                {
                    var likeness = place.Compare(file, other, CancellationToken.None);
                    if (likeness == GitLikeness.Different) continue;
                    same.Add(file.Name);
                    if (likeness == GitLikeness.LineEnds) lineEnds++;
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or GitException) { } // it counts as different
            }
            return (same, lineEnds);
        });
    }
}
