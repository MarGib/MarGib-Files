using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using MarGibFiles.Comfort;
using MarGibFiles.Models;
using MarGibFiles.Services;
using Microsoft.Win32;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;

namespace MarGibFiles.Controls;

/// <summary>
/// "Moving from Total Commander…": its favourite folders and servers, and its keys. Its files are only read,
/// and passwords in them are not even kept in memory.
/// </summary>
internal sealed class CommanderWindow
{
    private const int LargestFile = 4 << 20, MostEntries = 5000, MostSteps = 3;
    private const string FoldersFile = "wincmd.ini", ServersFile = "wcx_ftp.ini";

    /// <summary>A line of a list. What cannot come over has no box.</summary>
    private sealed class Row
    {
        public bool IsChosen { get; set; }
        public bool CanCome { get; set; }
        public string Name { get; set; } = "";
        public string Letter = "", Path = "";
        public override string ToString() => Shown; // for screen readers
        public string Shown => Letter.Length > 0 ? $"{Name} ({Letter})" : Name;
        public string From { get; set; } = "";
        public string State { get; set; } = "";
        public RemoteSite? Site;
    }

    private sealed class Found
    {
        public string? Folders, Servers;
        public List<Row>[] Rows = { new(), new() };
        public string Trouble = "";
    }

    /// <summary>A line with a box to check.</summary>
    private sealed class Part
    {
        public DockPanel Line = new() { Margin = new Thickness(0, 12, 0, 0), Visibility = Visibility.Collapsed };
        public CheckBox Check = new() { VerticalAlignment = VerticalAlignment.Center };
        public TextBlock Title = Ui.Text("", size: 13), Note = Ui.Note("");
    }

    private readonly MainWindow _owner;
    private readonly Window _window;
    private readonly TextBlock _about = Ui.Text(""), _trouble = Ui.Text("", "AccentRed", 12);
    private readonly Part[] _parts = { new(), new() };
    private readonly Button _bring;
    private Found _found = new();
    private bool _keys;

    // ── Its files ──

    private static string? Said(string value)
    {
        foreach (var hive in new[] { Registry.CurrentUser, Registry.LocalMachine })
            try
            {
                using var key = hive.OpenSubKey(@"SOFTWARE\Ghisler\Total Commander");
                if (key?.GetValue(value) is string { Length: > 0 } said) return said;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.SecurityException) { }
        return null;
    }

    private static string? Variable(string name) => name.Equals("COMMANDER_PATH", StringComparison.OrdinalIgnoreCase) ? Said("InstallDir")?.TrimEnd('\\') : Environment.GetEnvironmentVariable(name);

    /// <summary>Where Total Commander says that its file is, or where it is usually.</summary>
    private static string? Find(string value, string name)
    {
        foreach (string? path in new[] { Said(value), Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "GHISLER", name) })
            try { if (path != null && CommanderSettings.Expand(path, Variable) is var whole && Path.IsPathRooted(whole) && File.Exists(whole)) return whole; }
            catch (ArgumentException) { }
        return null;
    }

    public static bool HasSettings() => Find("IniFileName", FoldersFile) != null;

    private static string Text(string path)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        if (file.Length > LargestFile) throw new IOException(T("This file has no folders and no servers of Total Commander."));
        var raw = new byte[file.Length];
        for (int at = 0, count; at < raw.Length && (count = file.Read(raw, at, raw.Length - at)) > 0; at += count) { }
        return CommanderSettings.TextOf(raw, Encoding.Default);
    }

    /// <summary>A file can say that a part of it is in another one.</summary>
    private static void Follow(string path, Func<string, string?> read)
    {
        string folder = Path.GetDirectoryName(path)!;
        for (int step = 0; step <= MostSteps; step++)
        {
            if (read(Text(path)) is not { } next) return;
            path = Path.Combine(folder, CommanderSettings.Expand(next, Variable));
        }
    }

    private static Found Read(string? folders, string? servers)
    {
        var found = new Found { Folders = folders, Servers = servers };
        var places = new List<CommanderSettings.Bookmark>();
        var left = new List<string>();
        var sites = new List<CommanderSettings.Site>();
        void Try(string? path, Func<string, string?> read)
        {
            if (path == null) return;
            try { Follow(path, read); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException) { found.Trouble = ex.Message; }
        }
        Try(folders, text => CommanderSettings.ReadBookmarks(text, Variable, places, left));
        Try(servers, text => CommanderSettings.ReadSites(text, sites));

        var asked = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
        foreach (var place in places.Take(MostEntries))
        {
            bool isHere = Bookmarks.Has(place.Path), isGone = !isHere && IsGone(place.Path, asked);
            found.Rows[0].Add(new Row { Name = place.Name, Letter = place.Letter, Path = place.Path, From = place.Path, CanCome = !isHere, IsChosen = !isHere && !isGone, State = isHere ? T("already here") : isGone ? T("This folder is no longer there") : "" });
        }
        foreach (string name in left.Take(MostEntries)) found.Rows[0].Add(new Row { Name = name, State = T("not a folder") });
        var known = SavedServers.Load();
        foreach (var site in sites.Take(MostEntries))
        {
            var ours = new RemoteSite { Name = site.Name, Protocol = site.Protocol.ToUpperInvariant(), Host = site.Host, Port = site.Port, Username = site.User, PassiveMode = site.IsPassive, RemotePath = site.Folder.Length > 0 ? site.Folder : site.Protocol == "sftp" ? "" : "/" };
            bool isHere = known.Exists(k => IsSame(k, ours));
            found.Rows[1].Add(new Row { Name = site.Name, Site = ours, From = $"{site.Protocol}://{(site.User.Length > 0 ? site.User + "@" : "")}{site.Host}{(site.Port is 21 or 22 ? "" : ":" + site.Port)}{site.Folder}", CanCome = !isHere, IsChosen = !isHere, State = isHere ? T("already here") : site.Protocol == "ftp" ? T("without encryption") : "" });
        }
        return found;
    }

    private static bool IsSame(RemoteSite a, RemoteSite b) => a.Protocol == b.Protocol && a.Host.Equals(b.Host, StringComparison.OrdinalIgnoreCase) && a.Port == b.Port && a.Username == b.Username && a.RemotePath.TrimEnd('/') == b.RemotePath.TrimEnd('/');

    /// <summary>Only disks of this computer are asked. One that is away or in the network can come back.</summary>
    private static bool IsGone(string path, Dictionary<string, bool> disks)
    {
        string root = Path.GetPathRoot(path) ?? "";
        if (root.StartsWith(@"\\", StringComparison.Ordinal)) return false;
        if (!disks.TryGetValue(root, out bool isLocal))
            try { disks[root] = isLocal = new DriveInfo(root) is { DriveType: DriveType.Fixed, IsReady: true }; }
            catch (ArgumentException) { }
        return isLocal && !Directory.Exists(path);
    }

    // ── The window ──

    public static async void Show(MainWindow owner)
    {
        var window = new CommanderWindow(owner);
        await window.LookAsync(() => Read(Find("IniFileName", FoldersFile), Find("FtpIniName", ServersFile)));
        window._window.ShowDialog();
    }

    private CommanderWindow(MainWindow owner)
    {
        _owner = owner;
        _keys = owner.HasCommanderKeys;
        _window = Ui.Dialog(owner, T("Moving from Total Commander…").TrimEnd('…'), 620);

        var choose = Ui.Button(_window, T("Choose File…"), Choose);
        choose.VerticalAlignment = VerticalAlignment.Center;
        var first = new DockPanel();
        DockPanel.SetDock(choose, Dock.Right);
        first.Children.Add(choose);
        _about.VerticalAlignment = VerticalAlignment.Center;
        first.Children.Add(_about);
        _trouble.Margin = new Thickness(0, 6, 0, 0);
        AutomationProperties.SetLiveSetting(_trouble, AutomationLiveSetting.Assertive);

        for (int n = 0; n < 2; n++)
        {
            var part = _parts[n];
            int which = n;
            var show = Ui.Button(_window, T("Show List"), () => ShowList(which));
            show.VerticalAlignment = VerticalAlignment.Center;
            DockPanel.SetDock(show, Dock.Right);
            part.Line.Children.Add(show);
            part.Check.Content = new StackPanel { Margin = new Thickness(6, 0, 0, 0), Children = { part.Title, part.Note } };
            part.Check.VerticalContentAlignment = VerticalAlignment.Center;
            part.Check.Checked += (_, _) => Allow();
            part.Check.Unchecked += (_, _) => Allow();
            part.Line.Children.Add(part.Check);
        }

        string Keys(string keys) => MainWindow.ShowKeys(keys);
        var changes = new StackPanel
        {
            Children =
            {
                Ui.Text(T("Only these change: {0} favourite folders, {1} folder sizes, {2} selects a file.", Keys("Ctrl+D"), Keys("Ctrl+L"), Keys("Space"))),
                Ui.Note(T("{0} work in both.", string.Join(", ", new[] { "Alt+F5", "Alt+F7", "Alt+F9", "Shift+F6", "Ctrl+M", "Alt+↓" }.Select(Keys))))
            }
        };
        var box = Ui.Card(changes);
        box.Margin = new Thickness(0, 10, 0, 0);

        _bring = Ui.Button(_window, T("Bring Over"), Bring, main: true);
        var guide = Ui.Quiet(_window, T("What is elsewhere? A short guide"), () => HelpService.ShowUserGuide(owner, "commander"));
        guide.HorizontalAlignment = System.Windows.HorizontalAlignment.Left;
        var not = Ui.Button(_window, T("Not Now"), _window.Close);
        _window.Content = Ui.Rows(null, first, _trouble, _parts[0].Line, _parts[1].Line,
            Ui.Field(T("Keyboard Shortcuts"), Ui.Segments(_window, T("Keyboard Shortcuts"), new[] { (false, "MarGib Files"), (true, T("As in Total Commander")) }, _keys, on => { _keys = on; Allow(); }), 16),
            box, Ui.Bottom(guide, not, _bring));
        _window.Loaded += (_, _) => (_bring.IsEnabled ? _bring : choose).Focus();
    }

    private async Task LookAsync(Func<Found> read)
    {
        _found = await Task.Run(read);
        string? second = _found.Folders != null && Path.GetDirectoryName(_found.Folders) == Path.GetDirectoryName(_found.Servers) ? Path.GetFileName(_found.Servers) : _found.Servers;
        string files = string.Join(", ", new[] { _found.Folders, second }.Where(f => f != null));
        _about.Text = files.Length > 0 ? T("Settings: {0}. The program only reads them.", files) : T("Choose the file wincmd.ini. The program only reads it.");
        _trouble.Text = _found.Trouble.Length > 0 ? _found.Trouble : files.Length > 0 && _found.Rows.All(r => r.Count == 0) ? T("This file has no folders and no servers of Total Commander.") : "";
        _trouble.Visibility = _trouble.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        ShowPart(0);
        ShowPart(1);
    }

    private void ShowPart(int n)
    {
        var part = _parts[n];
        int count = _found.Rows[n].Count(r => r.IsChosen);
        part.Title.Text = $"{T(n == 0 ? "Favourite folders" : "FTP servers")} ({count})";
        part.Note.Text = T(n == 0 ? "With submenus and letters." : "Address, account and folder. You will enter passwords once, at the first connection.");
        AutomationProperties.SetName(part.Check, part.Title.Text + ". " + part.Note.Text);
        part.Line.Visibility = _found.Rows[n].Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        (part.Check.IsEnabled, part.Check.IsChecked) = (count > 0, count > 0);
        Allow();
    }

    private List<Row> Wanted(int n) => _parts[n].Check.IsChecked == true ? _found.Rows[n].FindAll(r => r.IsChosen) : new();

    private void Allow() => _bring.IsEnabled = _keys != _owner.HasCommanderKeys || Wanted(0).Count + Wanted(1).Count > 0;

    private async void Choose()
    {
        var dialog = new Microsoft.Win32.OpenFileDialog { Title = T("Choose File…").TrimEnd('…'), Filter = "*.ini|*.ini|*.*|*.*" };
        if (dialog.ShowDialog(_window) != true) return;
        string file = dialog.FileName;
        await LookAsync(() =>
        {
            // The other file usually lies next to it
            bool isServers = Path.GetFileName(file).Equals(ServersFile, StringComparison.OrdinalIgnoreCase);
            string other = Path.Combine(Path.GetDirectoryName(file)!, isServers ? FoldersFile : ServersFile);
            string? near = File.Exists(other) ? other : null;
            return isServers ? Read(near, file) : Read(file, near);
        });
    }

    private void ShowList(int n)
    {
        var win = Ui.Dialog(_window, T(n == 0 ? "Favourite folders" : "FTP servers"), 760, 480);
        var table = Ui.Table((T("Name"), nameof(Row.Shown), 230), (n == 0 ? T("Folder") : T("Address"), nameof(Row.From), 0), ("", nameof(Row.State), 200));
        Ui.AddCheckColumn(table, nameof(Row.IsChosen), isShown: nameof(Row.CanCome));
        table.ItemsSource = _found.Rows[n];
        table.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != System.Windows.Input.Key.Space || table.SelectedItems.Count == 0) return;
            e.Handled = true;
            var rows = table.SelectedItems.Cast<Row>().Where(r => r.CanCome).ToList();
            bool isOn = rows.Exists(r => !r.IsChosen);
            foreach (var row in rows) row.IsChosen = isOn;
            table.Items.Refresh();
        };
        win.Content = Ui.Rows(table, table, Ui.Bottom(null, Ui.Close(win)));
        win.ShowDialog();
        ShowPart(n);
    }

    private void Bring()
    {
        bool keysBefore = _owner.HasCommanderKeys;
        if (_keys != keysBefore) _owner.UseCommanderKeys(_keys);
        var folders = Wanted(0);
        var servers = Wanted(1);
        if (folders.Count + servers.Count == 0) { _window.Close(); return; }

        int count = Bookmarks.All.Count;
        var backFolders = Bookmarks.AddAll(folders.Select(f => (f.Path, f.Name, f.Letter)));
        count = Bookmarks.All.Count - count;
        var before = SavedServers.Load();
        var all = before.ToList();
        var names = new HashSet<string>(all.Select(s => s.Name), StringComparer.CurrentCultureIgnoreCase);
        int added = 0;
        foreach (var site in servers.Select(s => s.Site!))
        {
            if (all.Exists(s => IsSame(s, site))) continue;
            string name = site.Name;
            for (int n = 2; !names.Add(site.Name); n++) site.Name = $"{name} ({n})";
            all.Add(site);
            added++;
        }
        if (added > 0) SavedServers.Save(all);
        _owner.ShowPlacesAgain();

        // The same window tells what came over, and can take it back
        var close = Ui.Close(_window);
        var undo = Ui.Button(_window, T("Undo"), () =>
        {
            backFolders();
            if (added > 0) SavedServers.Save(before);
            if (_keys != keysBefore) _owner.UseCommanderKeys(keysBefore);
            _owner.ShowPlacesAgain();
            _window.Close();
        });
        var said = Ui.Text(T("Added bookmarks: {0}, servers: {1}", count, added));
        AutomationProperties.SetLiveSetting(said, AutomationLiveSetting.Assertive);
        close.IsDefault = true;
        _window.Content = Ui.Rows(null, said, Ui.Bottom(null, undo, close));
        close.Loaded += (_, _) => close.Focus();
    }
}
