using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Comfort;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles;

/// <summary>"Go To…", folders visited lately, and the names and letters of bookmarks.</summary>
public partial class MainWindow
{
    private static readonly TimeSpan Stay = TimeSpan.FromSeconds(2);

    private GoToWindow? _goTo;
    private readonly string[] _counted = { "", "" };

    // ── Visited folders ──

    /// <summary>Counts the folder of a panel when it stays open for a while.</summary>
    private async void Linger(bool isLeft)
    {
        string path = Tab(isLeft).Path;
        if (_counted[isLeft ? 0 : 1] == path) return;
        await Task.Delay(Stay);
        if (Tab(isLeft).Path == path && View(isLeft).Path == path) CountVisit(isLeft);
    }

    /// <summary>Something was done in the folder, or it was open long enough.</summary>
    private void CountVisit(bool isLeft)
    {
        var tab = Tab(isLeft);
        ref string counted = ref _counted[isLeft ? 0 : 1];
        // A folder of a phone or of the past is no place to come back to
        if (counted == tab.Path || tab.Place is PhoneInPanel or PastPlace) return;
        counted = tab.Path;
        RecentFolders.Visit(tab.Path);
    }

    // ── The window ──

    private void ShowGoTo(GoToView view)
    {
        if (_goTo != null) { _goTo.Show(view); return; }
        bool isLeft = _leftActive;
        var window = _goTo = new GoToWindow(this, view, () => GoToItems(isLeft), text => FullPath(isLeft, text));
        window.Gone += () =>
        {
            _goTo = null;
            FocusGridRow(List(isLeft));
        };
        window.Chosen += async (item, other) =>
        {
            if (item.Target is Command command) { await command.Run(); return; }
            bool side = isLeft != other;
            var tabs = side ? _leftTabs : _rightTabs;
            // A tab that is open already is shown, and not opened for the second time
            if (item.Kind == GoToKind.Tab && !other && tabs.FindIndex(t => t.Path.Equals(item.Path, StringComparison.OrdinalIgnoreCase)) is >= 0 and var index)
            {
                if (side) _leftTabIdx = index; else _rightTabIdx = index;
                await RefreshPanelAsync(side, focusGrid: true);
                return;
            }
            await NavigateAsync(side, item.Path);
            FocusGridRow(List(isLeft));
        };
        window.Typed += async (text, other) => { await GoToTypedAsync(isLeft != other, text); FocusGridRow(List(isLeft)); };
        window.Removed += item =>
        {
            if (item.Kind == GoToKind.Bookmark && Bookmarks.Has(item.Path)) ToggleBookmark(item.Path);
            RecentFolders.Forget(item.Path);
        };
        window.Show();
    }

    private List<GoToItem> GoToItems(bool isLeft)
    {
        var visits = RecentFolders.List;
        var byPath = visits.ToDictionary(v => v.Path, StringComparer.OrdinalIgnoreCase);
        var items = new List<GoToItem>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { Bare(Tab(isLeft).Path) }; // the folder that is open is no place to go to
        void Add(GoToKind kind, string name, string path)
        {
            if (path.Length == 0 || !seen.Add(Bare(path))) return;
            var item = new GoToItem(kind, name, path);
            if (byPath.TryGetValue(path, out var visit)) (item.Visits, item.Days) = (visit.Count, Math.Max(0, (DateTime.Now - visit.Last).TotalDays));
            if (kind == GoToKind.Bookmark) item.Letter = Bookmarks.LetterOf(path);
            items.Add(item);
        }
        foreach (string path in Bookmarks.All) Add(GoToKind.Bookmark, Bookmarks.NameOf(path), path);
        foreach (var tab in _leftTabs.Concat(_rightTabs)) Add(GoToKind.Tab, Bookmarks.FolderName(tab.Path), tab.Path);
        foreach (var d in _drives) Add(GoToKind.Disk, d.Label.Length > 0 ? $"{d.Letter} {d.Label}" : d.Letter, d.Root);
        foreach (var c in Clouds.Shown) Add(GoToKind.Cloud, c.Name, c.Path);
        foreach (var visit in visits) Add(GoToKind.Folder, Bookmarks.FolderName(visit.Path), visit.Path);
        foreach (var server in Places.Servers) Add(GoToKind.Server, server.Title, server.Home);
        foreach (var site in SavedServers.Load())
        {
            string id = Server.IdOf(site);
            if (Places.Servers.All(s => s.PathOf("") != id + "/")) Add(GoToKind.Server, site.Name, id + (site.RemotePath.StartsWith("/", StringComparison.Ordinal) ? "" : "/") + site.RemotePath);
        }
        if (_showGit) foreach (var (path, name) in MyProjects.List) Add(GoToKind.Project, name, path);

        var titles = new HashSet<string>();
        foreach (var c in _commands.Values.Where(c => c.Id is not ("goTo" or "recentFolders" or "version") && c.CanRun?.Invoke() != false && !(c.OnDiskOnly && ActiveTab.IsRemote)))
            if (titles.Add(c.WholeTitle)) items.Add(new GoToItem(GoToKind.Command, c.WholeTitle) { Target = c });
        return items;

        static string Bare(string path) => path.TrimEnd('\\');
    }

    // ── A typed path ──

    /// <summary>What a typed text means in the folder of a panel, as a path of a disk.</summary>
    private string FullPath(bool isLeft, string text)
    {
        text = Environment.ExpandEnvironmentVariables(text.Trim().Trim('"'));
        if (text.Length == 0) return Tab(isLeft).Path;
        if (text == "~" || text.StartsWith("~\\", StringComparison.Ordinal) || text.StartsWith("~/", StringComparison.Ordinal)) text = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile) + text.Substring(1);
        if (text.Length == 2 && text[1] == ':') text += "\\";
        if (Tab(isLeft).IsRemote || ServerPlace.IsPath(text)) return text;
        try
        {
            string path = Path.GetFullPath(Path.Combine(Tab(isLeft).Path, text));
            return path.Length > 3 ? path.TrimEnd('\\') : path;
        }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException) { return text; }
    }

    /// <summary>The path that a typed text means, where a name without a disk begins in a folder of a disk or of a server.</summary>
    private static string WholePath(string here, string text)
    {
        text = Environment.ExpandEnvironmentVariables(text.Trim().Trim('"'));
        if (Places.Of(text) != null) return text.TrimEnd('/') is var address && Places.Of(address) != null ? address : text;
        if (text.StartsWith("~", StringComparison.Ordinal)) text = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile) + text.Substring(1);
        if (text.Length == 2 && text[1] == ':') text += "\\";
        bool isWhole = text.Length > 1 && text[1] == ':' || text.StartsWith(@"\\", StringComparison.Ordinal);
        if (!isWhole && Places.Of(here) is ServerPlace server) return text.StartsWith("/", StringComparison.Ordinal) ? server.PathOf(text) : here.TrimEnd('/') + "/" + text.TrimEnd('/');
        try
        {
            string path = Path.GetFullPath(Path.Combine(here, text));
            return path.Length > 3 ? path.TrimEnd('\\') : path;
        }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException) { return text; }
    }

    private async Task GoToTypedAsync(bool isLeft, string text)
    {
        text = text.Trim().Trim('"');
        if (text.Length == 0) return;
        string path = Tab(isLeft).Place is ServerPlace { IsServer: true } server && text[0] == '/' ? server.PathOf(text) : Places.Of(text) != null ? text : FullPath(isLeft, text);
        if (Places.Of(path) != null) { await NavigateAsync(isLeft, path); return; }
        if (await InArchiveAsync(path) is { } inside) { await NavigateAsync(isLeft, inside); FocusGridRow(List(isLeft)); return; }
        string? select = null;
        if (await Task.Run(() => File.Exists(path))) { select = Path.GetFileName(path); path = Path.GetDirectoryName(path)!; }
        await NavigateAsync(isLeft, path);
        if (select != null) await RefreshPanelAsync(isLeft, focusGrid: true, selectName: select);
    }

    // ── Names and letters of bookmarks ──

    private void RenameBookmark(string path)
    {
        var win = Ui.Dialog(this, T("Rename Bookmark…").TrimEnd('…'), 420);
        var name = Ui.Input(Bookmarks.OwnName(path));
        var letter = Ui.Input(Bookmarks.LetterOf(path), 60);
        letter.MaxLength = 1;
        letter.HorizontalAlignment = System.Windows.HorizontalAlignment.Left;
        var taken = Ui.Text("", "AccentAmber", 12);
        taken.Margin = new Thickness(0, 6, 0, 0);
        System.Windows.Automation.AutomationProperties.SetLiveSetting(taken, System.Windows.Automation.AutomationLiveSetting.Polite);
        var save = Ui.Button(win, T("Save"), () =>
        {
            Bookmarks.Name(path, name.Text, letter.Text);
            win.Close();
            BuildSidebar();
        }, main: true);
        void Tell()
        {
            string? other = Bookmarks.OwnerOf(letter.Text.Trim(), path);
            taken.Text = other != null ? T("This letter belongs to: {0}", Bookmarks.NameOf(other)) : "";
            save.Content = T(other != null ? "Move It Here" : "Save");
        }
        letter.TextChanged += (_, _) => Tell();
        win.Content = Ui.Rows(null, Ui.Field(T("Name:"), Ui.Hinted(name, Bookmarks.FolderName(path)), 0), Ui.Field(T("Letter (Ctrl+P twice, then the letter)"), letter), taken, Ui.Bottom(null, Ui.Cancel(win), save));
        name.Loaded += (_, _) => { name.Focus(); name.SelectAll(); };
        win.ShowDialog();
    }
}
