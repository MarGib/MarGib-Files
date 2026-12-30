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
using MarGibFiles.Models;
using MarGibFiles.Servers;
using MarGibFiles.Services;
using MarGibFiles.Websites;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using MenuItem = System.Windows.Controls.MenuItem;

namespace MarGibFiles;

/// <summary>Websites in the panels: a folder here and the one on a server that belongs to it.</summary>
public partial class MainWindow
{
    /// <summary>What a panel has to do with a website.</summary>
    private sealed class SiteView
    {
        public SiteState? State;
        public string Inside = "";
        public bool IsThere;
        public WebSurvey? Survey;
        public readonly Dictionary<string, Dictionary<string, WebWay>> Ways = new(StringComparer.Ordinal);
        public PanelTabState? Tab;
        /// <summary>The time of the last file that was sent by itself and is shown.</summary>
        public DateTime Sent;
        public int Load;
    }

    private readonly SiteView _leftSite = new(), _rightSite = new();
    private readonly Dictionary<SiteState, SiteWindow> _siteWindows = new();

    private SiteView SiteOf(bool isLeft) => isLeft ? _leftSite : _rightSite;

    /// <summary>The website of the active panel, or else that of the other one.</summary>
    private SiteState? ActiveSite => SiteOf(_leftActive).State ?? SiteOf(!_leftActive).State;

    private static bool IsServer(PanelTabState tab) => tab.Place is ServerPlace { IsServer: true };

    // ── The beginning and the end ──

    private async void StartWebsites()
    {
        SiteService.Start(MyProjects);
        SiteService.StateChanged += OnSite;
        SiteService.ListChanged += () => { ShowSite(true); ShowSite(false); BuildSidebar(); };
        await Task.Delay(700); // the program is shown first
        foreach (var site in SiteService.Saved) SiteService.StateOf(site);
        ShowSite(true);
        ShowSite(false);
    }

    private bool _closesAnyway;

    /// <summary>Asks about changes that would have gone by themselves. False when the program must not end now.</summary>
    private bool MayLeaveWebsites()
    {
        var waiting = SiteService.Open.Where(s => s.Host?.Waiting > 0).ToList();
        if (_closesAnyway || waiting.Count == 0) return true;
        int choice = DialogsService.Choose(this, T("Not everything is on the server"), string.Join("\n", waiting.Select(s => $"{s.Site.Name}: {T("Changes that wait to be sent: {0}", s.Host!.Waiting)}")), T("Close"), T("Send and Close"), isDanger: false);
        if (choice == 1) SendAndClose(waiting);
        return choice == 0;
    }

    private async void SendAndClose(List<SiteState> waiting)
    {
        foreach (var state in waiting)
        {
            var tasks = state.Survey!.Rows.Where(r => r.IsToSend).Select(r => new WebTask(WebDeed.Send, r)).ToList();
            if (await CarryAsync(this, state, tasks, T("Sending to {0}", state.HostName), "Upload") < tasks.Count) return;
        }
        _closesAnyway = true;
        Close();
    }

    // ── What a panel shows ──

    private void OnSite(SiteState state)
    {
        foreach (bool isLeft in new[] { true, false })
        {
            var view = SiteOf(isLeft);
            if (view.State != state) continue;
            ShowSite(isLeft);
            // The list of the server is read again when something has been sent into its folder
            if (!view.IsThere || state.Host is not { Sending: 0 } host || host.Last.At == view.Sent) continue;
            view.Sent = host.Last.At;
            if (host.Last.Path.StartsWith(view.Inside, StringComparison.Ordinal)) _ = RefreshPanelAsync(isLeft);
        }
        if (SignOf(state) is var sign && (!_siteSigns.TryGetValue(state.Site.Id, out var before) || before != sign))
        {
            _siteSigns[state.Site.Id] = sign;
            if (state.Site.IsSaved) BuildSidebar();
        }
        TellTrouble(state);
    }

    /// <summary>Another folder is on the screen, or something has changed in its website.</summary>
    private void ShowSite(bool isLeft)
    {
        var view = SiteOf(isLeft);
        var tab = Tab(isLeft);
        bool isServer = IsServer(tab), isFirst = view.State == null;
        var (state0, inside0, isThere0, tab0) = (view.State, view.Inside, view.IsThere, view.Tab);
        var spot = tab.Place == null || isServer ? SiteService.Of(tab.Path, isServer) : null;
        (view.State, view.Inside, view.IsThere) = spot is var (found, place, side) ? (found, place, side) : (null, "", false);
        view.Tab = tab;
        view.Ways.Clear();
        view.Survey = view.State?.Survey;
        var badge = isLeft ? LeftSite : RightSite;
        badge.Show(view.IsThere ? view.State : null);
        badge.IsActive = isLeft == _leftActive;
        (isLeft ? LeftPathRow : RightPathRow).InvalidateMeasure();
        List(isLeft).SiteMarks = view.State == null ? null : item => MarksOf(view, item);
        UpdatePanelFooter(isLeft);
        // The first folder of the server on the screen is a good moment to see what has changed there
        if (isFirst && view is { State: { IsKnown: false, Host: { ServerProblem: null } } state, IsThere: true } && state.LookProblem.Length == 0) state.LookQuietly();
        // Another tab, or a panel that has only come here now, leads nobody
        if (view.State != null && view.State == state0 && tab == tab0 && view.IsThere == isThere0 && !view.Inside.Equals(inside0, StringComparison.OrdinalIgnoreCase)) _ = WalkAsync(isLeft);
    }

    private static (WebWay, bool) MarksOf(SiteView view, FileEntryItem item)
    {
        var site = view.State!.Site;
        if ((view.IsThere ? site.InsideThere(item.FullPath) : site.InsideHere(item.FullPath)) is not { Length: > 0 } inside) return (WebWay.None, false);
        if (site.Skip.HasWithin(inside)) return (WebWay.None, true);
        if (view.Survey is not { } survey) return (WebWay.None, false);
        string folder = WebNames.FolderOf(inside);
        if (!view.Ways.TryGetValue(folder, out var ways)) view.Ways[folder] = ways = survey.WaysIn(folder, view.IsThere);
        return (ways.TryGetValue(WebNames.NameOf(inside), out var way) ? way : WebWay.None, false);
    }

    /// <summary>What stands under the list of a panel that shows a part of a website.</summary>
    private string SiteFooter(bool isLeft)
    {
        var view = SiteOf(isLeft);
        if (view.State is not { } state) return "";
        var parts = new List<string>();
        if (view.IsThere)
        {
            var host = state.Host;
            if (state.IsLooking) parts.Add(state.LookText);
            else if (host is { Sending: > 0 }) parts.Add(T("Sending {0}…", T("files: {0}", host.Sending)));
            else if (host is { Pause: not WebPause.None }) parts.Add(T("Paused: it waits for your decision"));
            else if (state.Notice(out _) is var (title, _)) parts.Add(title);
            else if (host is { Last: { At.Ticks: > 0 } last }) parts.Add(T("Sent: {0}, {1}", WebNames.NameOf(last.Path), last.At.ToString("T")));
            else if (!state.IsKnown) parts.Add(T("The server was not checked"));
        }
        else
        {
            if (state.ToSend > 0) parts.Add(T("To send: {0}", state.ToSend));
            if (state.ToDecide > 0) parts.Add(T("Need your decision: {0}", state.ToDecide));
            if (state.Host?.FolderProblem is { Length: > 0 } problem) parts.Add(problem);
        }
        return string.Concat(parts.Select(p => " · " + p));
    }

    /// <summary>The server has another list in this folder than at the last look, so all of it is read again.</summary>
    private void CompareWithLook(bool isLeft)
    {
        var view = SiteOf(isLeft);
        if (view is not { IsThere: true, State: { IsLooking: false, Host: { Sending: 0, ServerProblem: null } } state } || View(isLeft).IsFlat || View(isLeft).IsResults) return;
        if (state.Books.Theirs is not { } known || DateTime.UtcNow - state.LookedAt < TimeSpan.FromSeconds(3)) return;
        string start = view.Inside.Length == 0 ? "" : view.Inside + "/";
        var there = new Dictionary<string, long>(StringComparer.Ordinal);
        lock (known.Files)
            foreach (var (path, its) in known.Files.Values)
                if (path.StartsWith(start, StringComparison.Ordinal) && path.IndexOf('/', start.Length) < 0) there[path.Substring(start.Length)] = its.Size;
        bool isOther = false;
        foreach (var item in isLeft ? _leftItems : _rightItems)
        {
            if (item.IsParentEntry || item.IsDirectory || item.Handle is not ServerEntry { IsLink: false } || state.Site.Skip.Has(start + item.Name)) continue;
            isOther |= !there.TryGetValue(item.Name, out long size) || size != item.SizeBytes;
            there.Remove(item.Name);
        }
        if (isOther || there.Keys.Any(name => _showHidden || !name.StartsWith(".", StringComparison.Ordinal))) state.LookQuietly();
    }

    // ── Trouble while the user does something else ──

    private readonly Dictionary<string, string> _toldTrouble = new();

    /// <summary>The system shows a message only when sending has stopped and the program is not in front.</summary>
    private void TellTrouble(SiteState state)
    {
        bool isTrouble = state.Site.AtOnce && state.Host is { } host && (host.Pause != WebPause.None || host.IsLost);
        string title = isTrouble && state.Notice(out _) is var (said, more) ? $"{said}\n{more}".Trim() : "";
        if (_toldTrouble.TryGetValue(state.Site.Id, out string before) ? before == title : title.Length == 0) return;
        _toldTrouble[state.Site.Id] = title;
        if (title.Length == 0 || System.Windows.Application.Current.Windows.OfType<Window>().Any(w => w.IsActive)) return;
        TellInCorner(state.Site.Name, title, () => { });
    }

    /// <summary>A message of the system. A click on it shows the program.</summary>
    private void TellInCorner(string title, string text, Action then)
    {
        var icon = new System.Windows.Forms.NotifyIcon { Icon = System.Drawing.Icon.ExtractAssociatedIcon(System.Reflection.Assembly.GetEntryAssembly()!.Location), Text = "MarGib Files", Visible = true };
        void Away() { icon.Visible = false; icon.Dispose(); }
        icon.BalloonTipClosed += (_, _) => Away();
        icon.BalloonTipClicked += (_, _) => { Away(); if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal; Activate(); then(); };
        icon.ShowBalloonTip(10_000, title, text, System.Windows.Forms.ToolTipIcon.Warning);
    }

    // ── My Projects ──

    /// <summary>Only the first of these signs that fits is shown.</summary>
    private readonly Dictionary<string, (string Sign, string Color)> _siteSigns = new();

    private static (string Sign, string Color) SignOf(SiteState state) =>
        state.ToDecide > 0 || state.Host is { Pause: not WebPause.None } || state.Notice(out bool isBad) != null && isBad ? ("!", "AccentRed")
        : state.ToSend > 0 ? ("↑ " + state.ToSend, "AccentAmber") : state.Site.AtOnce && state.IsKnown ? ("●", "AccentGreen") : ("", "");

    private void AddSiteRow(Website site, (int Changes, int Ahead, int Behind, DateTime? Checked)? git)
    {
        var (sign, color) = _siteSigns.TryGetValue(site.Id, out var known) ? known : ("", "");
        if (git is { Changes: > 0 } && sign is "" or "●") (sign, color) = ("● " + git!.Value.Changes, "AccentAmber");
        var dock = new DockPanel();
        if (sign.Length > 0)
        {
            var mark = Ui.Text(sign, color, 11.5);
            (mark.Margin, mark.VerticalAlignment) = (new Thickness(7, 0, 0, 0), VerticalAlignment.Center);
            DockPanel.SetDock(mark, Dock.Right);
            dock.Children.Add(mark);
        }
        dock.Children.Add(RowContent(IconNetwork, site.Name));
        string About() => $"{site.Here}\n{SiteService.StateOf(site).About()}";
        var row = MakeRow(dock, "", site.Name);
        row.ToolTipOpening += (_, _) => row.ToolTip = About();
        row.ToolTip = site.Here;
        AcceptFiles(row, site.Here);
        row.Click += async (_, _) => await ShowBothAsync(site);
        row.MouseRightButtonUp += (_, e) =>
        {
            e.Handled = true;
            var menu = new System.Windows.Controls.ContextMenu();
            AddMenuItem(menu, T("Show Both Folders"), () => ShowBothAsync(site));
            AddMenuItem(menu, T("Compare and Send…"), () => { OpenSite(SiteService.StateOf(site)); return Task.CompletedTask; });
            AddMenuItem(menu, T("Settings of the Website…"), () => { ChangeSite(this, SiteService.StateOf(site)); return Task.CompletedTask; });
            AddMenuItem(menu, T("Remove from List"), () => { RemoveSite(site); return Task.CompletedTask; });
            menu.IsOpen = true;
        };
        _sidebarRows.Add((row, site.Here));
        SidebarStack.Children.Add(row);
    }

    /// <summary>The folder here on the left side and the one on the server on the right, unless they are the other way round already.</summary>
    private async Task ShowBothAsync(Website site)
    {
        if (!Directory.Exists(site.Here)) { ShowToast(T("The folder of the website is not there")); return; }
        bool isHereLeft = !IsServer(Tab(true)) || !(SiteOf(true).State?.Site.Id == site.Id);
        await Task.WhenAll(NavigateAsync(isHereLeft, site.Here), NavigateAsync(!isHereLeft, site.Server + site.There));
    }

    private void RemoveSite(Website site)
    {
        if (!DialogsService.ShowConfirm(this, site.Name, T("Remove the website “{0}” from the list?", site.Name) + "\n\n" + T("The files stay on both sides. The program forgets the settings, the history of sending and the earlier versions of files from the server."), yes: T("Remove from List"), enterCancels: true)) return;
        if (SiteService.Open.FirstOrDefault(s => s.Site.Id == site.Id) is { } state && _siteWindows.TryGetValue(state, out var window)) window.Close();
        SiteService.Remove(site);
    }

    // ── Both panels show the same folder ──

    /// <summary>One panel has gone to another folder of a website, and the other panel follows on its side.</summary>
    private async Task WalkAsync(bool isLeft)
    {
        SiteView mine = SiteOf(isLeft), other = SiteOf(!isLeft);
        if (mine.State is not { Site: { Together: true } site } state || other.State != state || other.IsThere == mine.IsThere) return;
        if (string.Equals(mine.Inside, other.Inside, StringComparison.OrdinalIgnoreCase)) { HideMissing(!isLeft); return; }
        string here = Tab(isLeft).Path, there = Tab(!isLeft).Path, inside = mine.Inside;
        int load = ++other.Load;
        bool isThere = false;
        try
        {
            isThere = other.IsThere
                ? await Task.Run(() => state.Place.Server.Do(f => f.Look(site.PathThere(inside))) is { IsFolder: true })
                : await Task.Run(() => Directory.Exists(site.PathHere(inside)));
        }
        catch (Exception ex) when (ex is ServerException or OperationCanceledException) { return; } // its panel says so itself
        if (load != other.Load || Tab(isLeft).Path != here || Tab(!isLeft).Path != there) return;
        if (isThere) await NavigateAsync(!isLeft, other.IsThere ? site.Server + site.PathThere(inside) : site.PathHere(inside));
        else ShowMissing(!isLeft, state, inside);
    }

    private const string MissingBar = "website";

    private void ShowMissing(bool isLeft, SiteState state, string inside)
    {
        var bar = isLeft ? LeftMediaBar : RightMediaBar;
        bool isServer = SiteOf(isLeft).IsThere;
        bar.Tag = MissingBar;
        bar.Children.Clear();
        var text = new TextBlock { Text = T(isServer ? "This folder is not on the server" : "This folder is not on this computer") + ": " + WebNames.NameOf(inside), FontSize = 12.5, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0, 12, 4) };
        text.SetResourceReference(TextBlock.ForegroundProperty, "AccentAmber");
        var make = new Button { Content = T("Create"), Style = (Style)FindResource("ActionButton"), Padding = new Thickness(12, 3, 12, 4), Margin = new Thickness(0, 0, 0, 4), FontSize = 12.5 };
        make.Click += async (_, _) =>
        {
            make.IsEnabled = false;
            var site = state.Site;
            try
            {
                if (isServer) await Task.Run(() => MakeThere(state, inside)); else await Task.Run(() => Directory.CreateDirectory(site.PathHere(inside)));
                await NavigateAsync(isLeft, isServer ? site.Server + site.PathThere(inside) : site.PathHere(inside));
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OperationCanceledException) { ShowToast(state.Say(ex)); make.IsEnabled = true; }
        };
        bar.Children.Add(text);
        bar.Children.Add(make);
        bar.Visibility = Visibility.Visible;
    }

    private void HideMissing(bool isLeft)
    {
        var bar = isLeft ? LeftMediaBar : RightMediaBar;
        if (bar.Tag as string != MissingBar) return;
        bar.Tag = null;
        RenderMediaBar(isLeft);
    }

    private static void MakeThere(SiteState state, string inside)
    {
        if (inside.Length == 0) return;
        string path = state.Site.PathThere(inside);
        if (state.Place.Server.Do(f => f.Look(path)) is { IsFolder: true }) return;
        MakeThere(state, WebNames.FolderOf(inside));
        state.Place.Server.Do(f => f.NewFolder(path), f => { if (f.Look(path) == null) f.NewFolder(path); });
    }

    // ── Rights on a server ──

    private async Task ChangeRightsAsync()
    {
        var items = GetSelectedItems(ActiveGrid).Where(i => !i.IsParentEntry && i.Handle is ServerEntry { IsLink: false }).ToList();
        if (items.Count == 0 || ActiveTab.Place is not ServerPlace { IsServer: true } place) return;
        bool isFolder = items.Exists(i => i.IsDirectory), isLeft = _leftActive;
        if (RightsWindow.Ask(this, items.Count == 1 ? items[0].Name : items.Count.ToString(), isFolder, ((ServerEntry)items[0].Handle!).Rights) is not var (rights, withInside)) return;
        int forFiles = isFolder ? rights & ~0b001_001_001 : rights;
        try
        {
            string? done = await Ui.WaitAsync(this, place.Title, T("Changing the permissions…"), cancel =>
            {
                bool isAble = true;
                void Change(string path, bool isDirectory)
                {
                    cancel.ThrowIfCancellationRequested();
                    isAble &= place.Server.Do(f => ((IWebsiteFiles)f).SetRights(path, isDirectory ? rights : forFiles), cancel);
                    if (!isAble || !isDirectory || !withInside || !place.Server.Do(f => ((IWebsiteFiles)f).IsItself(path, cancel), cancel)) return;
                    foreach (var e in place.Server.Do(f => ((IWebsiteFiles)f).ListExactly(path, cancel), cancel)) if (!e.IsLink && isAble) Change(path.TrimEnd('/') + "/" + e.Name, e.IsFolder);
                }
                foreach (var item in items) if (isAble) Change(place.Inside(item.FullPath), item.IsDirectory);
                return isAble ? "The permissions were changed." : "This server does not let the permissions be changed.";
            });
            if (done != null) ShowToast(T(done));
        }
        catch (OperationCanceledException) { }
        catch (System.IO.IOException ex) { DialogsService.ShowInfo(this, place.Title, place.Server.Say(ex), "⚠", "#F59E0B"); }
        await RefreshPanelAsync(isLeft);
    }

    // ── Settings ──

    /// <summary>Two folders that belong to one website, one in each panel.</summary>
    private Website? PairOfPanels()
    {
        PanelTabState left = Tab(true), right = Tab(false);
        if (IsServer(left) == IsServer(right)) return null;
        var (here, there) = IsServer(left) ? (right, left) : (left, right);
        if (here.Place != null || here.Path.Length < 3) return null;
        var place = (ServerPlace)there.Place!;
        string name = Path.GetFileName(here.Path.TrimEnd('\\')) is { Length: > 0 } folder ? folder : place.Title;
        return Website.Unsaved(name, here.Path, Server.IdOf(place.Server.Site), place.Inside(there.Path));
    }

    /// <summary>A new website from the folders of both panels, or the settings of the one that is open.</summary>
    private void SaveSite()
    {
        if (ActiveSite is { } known) { ChangeSite(this, known); return; }
        if (PairOfPanels() is not { } pair)
        {
            DialogsService.ShowInfo(this, T("New Website"), T("Open the folder of the website in one panel, and its folder on the server (SFTP, FTPS or FTP) in the other one. Then choose this command again."));
            return;
        }
        var state = SiteService.StateOf(pair);
        ChangeSite(this, state);
        if (!_siteWindows.ContainsKey(state)) SiteService.Leave(state);
    }

    internal void ChangeSite(Window owner, SiteState state)
    {
        bool isNew = !state.Site.IsSaved;
        if (SiteDialog.Ask(owner, state.Site, isNew, state) is not { } site) return;
        _siteWindows.TryGetValue(state, out var window);
        bool atOnce = site.AtOnce && !state.Site.AtOnce;
        var now = SiteService.Change(state, site.With(atOnce: site.AtOnce && !atOnce), saves: true);
        if (now != state) window?.Close();
        if (now != state || isNew) OpenSite(now);
        if (atOnce) _ = SetAtOnceAsync(owner, now, true);
    }

    /// <summary>Changes begin to go by themselves only when nothing on the server is unknown.</summary>
    internal async Task SetAtOnceAsync(Window owner, SiteState state, bool on)
    {
        if (!on)
        {
            SiteService.Change(state, state.Site.With(atOnce: false));
            ShowToast(T("Changes wait until you send them."));
            return;
        }
        if (state.Host is { CanWatch: false })
        {
            DialogsService.ShowInfo(owner, state.Site.Name, T("The folder of the website is on a server or in a cloud, where the system does not tell about changes. “Compare and Send” works."));
            return;
        }
        if (!state.IsKnown && !await state.LookAsync())
        {
            if (state.LookProblem.Length > 0) DialogsService.ShowInfo(owner, state.Site.Name, state.LookProblem, "⚠", "#F59E0B");
            return;
        }
        if (!WebHost.CanBeAtOnce(state.Survey))
        {
            OpenSite(state);
            ShowToast(T("First decide about the files that differ. Then changes can be sent at once."));
            return;
        }
        SiteService.Change(state, state.Site.With(atOnce: true));
        ShowToast(T("From now on every saved file goes to the server."));
    }

    // ── The menu under the badge ──

    private void LeftSite_Click(object? sender, EventArgs e) => ShowSiteMenu(true);
    private void RightSite_Click(object? sender, EventArgs e) => ShowSiteMenu(false);

    private void LeftSite_Switched() => SwitchSite(true);
    private void RightSite_Switched() => SwitchSite(false);
    private void SwitchSite(bool isLeft) { if (SiteOf(isLeft).State is { } state) _ = SetAtOnceAsync(this, state, !state.Site.AtOnce); }

    private void ShowSiteMenu(bool isLeft)
    {
        if (SiteOf(isLeft).State is not { } state) return;
        if (_leftActive != isLeft)
        {
            _leftActive = isLeft;
            UpdateActiveBorder();
        }
        var menu = GitMenu.Under(isLeft ? LeftSite : RightSite);
        menu.Items.Add(SiteHeader(state, menu));
        menu.Items.Add(new Separator());
        Fill(menu, "siteAtOnce", "siteTogether", "-", "syncFolders", "siteHistory", "openWebsite", "terminalThere", "-", "siteSave");
        AddSymbols(menu);
        void Again() { if (menu.IsOpen) menu.Items[0] = SiteHeader(state, menu); }
        state.Changed += Again;
        menu.Closed += (_, _) => state.Changed -= Again;
        menu.IsOpen = true;
    }

    private MenuItem SiteHeader(SiteState state, System.Windows.Controls.ContextMenu menu)
    {
        var lines = new StackPanel { Margin = new Thickness(10, 6, 10, 4), MaxWidth = 380 };
        lines.Children.Add(Ui.Text(state.Site.Name, size: 14, bold: true));
        lines.Children.Add(Ui.Note(T("on {0}", state.HostName) + "   •   " + state.Site.There));
        if (state.Books.LastSent is { Ticks: > 0 } last) lines.Children.Add(Ui.Note(T("Last sent: {0}", SiteState.Ago(last.ToLocalTime()))));
        lines.Children.Add(Ui.Note(state.IsLooking ? state.LookText : state.CheckedText));
        var notice = state.Notice(out bool isBad);
        if (notice is var (title, more))
        {
            var warning = Ui.Text(title, isBad ? "AccentRed" : "AccentAmber", 12.5, true);
            warning.Margin = new Thickness(0, 7, 0, 0);
            lines.Children.Add(warning);
            if (more.Length > 0) lines.Children.Add(Ui.Note(more));
        }
        var buttons = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1, Margin = new Thickness(-3, 9, -3, 2) };
        void Add(string text, bool isMain, Action action)
        {
            var button = new Button { Content = text, Style = (Style)FindResource(isMain ? "PrimaryButton" : "ActionButton"), Margin = new Thickness(3, 0, 3, 0), Padding = new Thickness(8, 6, 8, 7), FontSize = 12.5 };
            button.Click += (_, _) => { menu.IsOpen = false; action(); };
            buttons.Children.Add(button);
        }
        var host = state.Host;
        int waits = state.ToSend + state.ToDecide;
        if (state.CanCancel) Add(T("Cancel"), false, state.CancelLook); else if (host != null) Add(T("Check Server"), false, () => _ = LookAsync(this, state));
        if (host == null) Add(T("Continue"), true, () => { state.Resume(false); _ = LookAsync(this, state); });
        else if (host.Pause == WebPause.Login || isBad && host.FolderProblem == null) Add(T("Connect again"), true, () => _ = LookAsync(this, state));
        else if (waits > 0) Add(T("See changes: {0}", waits), true, () => OpenSite(state));
        else if (host.Pause != WebPause.None) Add(T("Continue"), true, () => state.Resume(false));
        lines.Children.Add(buttons);
        return GitMenu.Plain(lines);
    }

    private async Task LookAsync(Window owner, SiteState state)
    {
        await state.LookAsync();
        if (state.LookProblem.Length > 0) DialogsService.ShowInfo(owner, state.Site.Name, state.LookProblem, "⚠", "#F59E0B");
    }

    // ── Commands ──

    /// <summary>One of the panels shows a server, so folders are compared as a website, also when it is not saved.</summary>
    private bool ComparesWithServer => ActiveSite != null || PairOfPanels() != null;

    private void CompareWithServer(SitePage? page = null)
    {
        if (ActiveSite is { } state) { OpenSite(state, page); return; }
        if (PairOfPanels() is { } pair) { OpenSite(SiteService.StateOf(pair), page); return; }
        BtnSync_Click(this, new RoutedEventArgs());
    }

    internal void OpenSite(SiteState state, SitePage? page = null)
    {
        if (!_siteWindows.TryGetValue(state, out var window))
        {
            window = _siteWindows[state] = new SiteWindow(this, state);
            window.Closed += (_, _) => { _siteWindows.Remove(state); SiteService.Leave(state); Activate(); };
            window.Show();
        }
        if (window.WindowState == WindowState.Minimized) window.WindowState = WindowState.Normal;
        window.Activate();
        if (page is { } wanted) window.Open(wanted);
    }

    /// <summary>The page that belongs to the file under the cursor, or the first one.</summary>
    private void OpenWebsite()
    {
        if (ActiveSite is not { } state) return;
        var view = SiteOf(_leftActive);
        string inside = view.State != state ? "" : ActiveGrid.SelectedItem is { IsParentEntry: false } item ? (view.IsThere ? state.Site.InsideThere(item.FullPath) : state.Site.InsideHere(item.FullPath)) ?? "" : view.Inside;
        OpenWebsite(this, state, inside);
    }

    internal static void OpenWebsite(Window owner, SiteState state, string inside)
    {
        if (state.Site.Address.Length == 0)
        {
            string suggestion = $"https://{state.HostName}/";
            while (true)
            {
                string? text = DialogsService.PromptText(owner, T("Open Website"), T("Where do visitors find this website?"), suggestion);
                if (string.IsNullOrWhiteSpace(text)) return;
                if (Website.AddressIn(text!) is { } address) { SiteService.Change(state, state.Site.With(address: address)); break; }
                DialogsService.ShowInfo(owner, T("Open Website"), T("Enter an address that begins with http:// or https://."), "⚠", "#F59E0B");
                suggestion = text!;
            }
        }
        if (state.Site.PageOf(inside) is { } page) OpenLink(page);
    }

    private void OpenServerTerminal()
    {
        var view = SiteOf(_leftActive);
        ServerPlace? place = ActiveTab.Place as ServerPlace ?? ActiveSite?.Place;
        if (place == null) return;
        if (!place.Server.IsSftp || Ssh.Program is not { } ssh) { ShowToast(T("A terminal on the server needs SFTP.")); return; }
        var site = place.Server.Site;
        string folder = IsServer(ActiveTab) ? place.Inside(ActiveTab.Path) : ActiveSite!.Site.PathThere(view.State != null ? view.Inside : "");
        // Between two apostrophes the shell of the server changes nothing
        string command = "cd '" + folder.Replace("'", @"'\''") + "' && exec \"$SHELL\" -l";
        var arguments = new List<string> { "-t" };
        if (site.Port != 22) arguments.Add("-p" + site.Port);
        arguments.AddRange(new[] { "--", site.Username.Length > 0 ? site.Username + "@" + site.Host : site.Host, command });
        StartIn(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ssh, string.Join(" ", arguments.Select(ChildProcess.Quote)));
    }

    // ── Carrying files ──

    /// <summary>Does what the user has decided, in the queue at the bottom, and asks once about what the server or a large file does not allow.</summary>
    /// <returns>How many files are done.</returns>
    internal async Task<int> CarryAsync(Window owner, SiteState state, List<WebTask> tasks, string title, string operation)
    {
        if (tasks.Count == 0) return 0;
        using var work = BeginFileWork();
        if (work == null) return 0;
        if (state.Host == null) state.Resume(false);
        var host = state.Host!;
        var job = new TransferJob { Operation = operation, Title = title, SpeedText = "", DetailText = T("Connecting…") };
        TransferService.Jobs.Insert(0, job);
        QueueBorder.Visibility = Visibility.Visible;

        long all = Math.Max(1, tasks.Sum(t => t.Size)), done = 0;
        int finished = 0;
        string name = "", waiting = "";
        var clock = System.Diagnostics.Stopwatch.StartNew();
        var pace = new Pace(() => TransferService.SpeedLimitMbps);
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(200) };
        void Show()
        {
            job.Percent = all <= 1 ? 100.0 * finished / tasks.Count : Math.Max(0, Math.Min(100, 100.0 * Interlocked.Read(ref done) / all));
            job.DetailText = waiting.Length > 0 ? waiting : $"{finished}/{tasks.Count}{(name.Length > 0 ? " • " + name : "")}";
            job.SpeedText = all <= 1 ? "" : $"{Math.Max(0, Interlocked.Read(ref done)) / Math.Max(0.1, clock.Elapsed.TotalSeconds) / 1048576:0.0} MB/s";
        }
        timer.Tick += (_, _) => Show();
        timer.Start();

        Exception? end = null;
        bool isCancelled = false, hasAskedSwap = false, hasAskedLarge = false;
        var left = tasks;
        try
        {
            while (true)
            {
                var now = left;
                try
                {
                    await Task.Run(() =>
                    {
                        using var awake = TransferService.StayAwake();
                        host.Run(now, w =>
                        {
                            w.Moved = n =>
                            {
                                Interlocked.Add(ref done, n);
                                job.PauseEvent.Wait(job.Cts.Token);
                                if (n > 0) pace.Wait(n, job.Cts.Token);
                            };
                            w.Waiting = ex => waiting = ex == null ? "" : state.Say(ex) + " " + T("Connecting again…");
                            w.Finished = t => { name = WebNames.NameOf(t.Row.PathHere); if (t.IsDone) Interlocked.Increment(ref finished); job.PauseEvent.Wait(job.Cts.Token); };
                        }, job.Cts.Token);
                    });
                }
                catch (OperationCanceledException) { isCancelled = true; break; }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ObjectDisposedException) { end = ex; break; }

                bool Stopped(WebTask t, WebStop why) => !t.IsDone && t.Problem is WebStopException stop && stop.Why == why;
                static string Names(List<WebTask> some) => string.Join("\n", some.Take(12).Select(t => t.Row.PathHere)) + (some.Count > 12 ? $"\n… +{some.Count - 12}" : "");
                left = tasks.Where(t => Stopped(t, WebStop.NoSwap)).ToList();
                if (left.Count > 0 && !hasAskedSwap)
                {
                    hasAskedSwap = true;
                    if (DialogsService.ShowConfirm(owner, T("The server does not let a file be replaced safely."), T("This server cannot replace a file in one step. The program can write into the file itself: if the connection breaks, half of it stays there until the next attempt. The earlier version stays on this computer."), isDanger: true, yes: T("Write into Files"), enterCancels: true))
                    {
                        SiteService.Change(state, state.Site.With(isDirect: true));
                        continue;
                    }
                }
                left = tasks.Where(t => Stopped(t, WebStop.TooLarge)).ToList();
                if (left.Count == 0 || hasAskedLarge) break;
                hasAskedLarge = true;
                if (!DialogsService.ShowConfirm(owner, title, T("The earlier version is too large to keep it on this computer. Replace it without a copy?") + "\n\n" + Names(left), isDanger: true, yes: T("Replace"), enterCancels: true)) break;
                foreach (var t in left) t.WithoutCopy = true;
            }
        }
        finally { timer.Stop(); }

        foreach (var t in tasks.Where(t => !t.IsDone && t.Problem != null)) job.Errors.Add($"{t.Row.PathHere}\n{state.Say(t.Problem!)}");
        if (end != null) job.Errors.Add(state.Say(end));
        Show();
        job.Finished = finished;
        if (isCancelled || job.Errors.Count > 0) job.IsFailed = true; else (job.Percent, job.IsDone) = (100, true);
        job.SpeedText = "";
        if (isCancelled) job.DetailText = T("Cancelled");

        if (tasks.Exists(t => t.Problem is WebStopException { Why: WebStop.ChangedThere })) state.LookQuietly();
        // The user has looked and decided, so new changes may go by themselves again
        if (finished > 0 && end == null && tasks[0].Deed == WebDeed.Send && host.Pause is not (WebPause.None or WebPause.NoSwap)) state.Resume(false);
        RemoveJobLater(job);
        await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
        if (job.Errors.Count > 0) ShowErrors(job);
        return finished;
    }

    // ── F5 between the two folders of a website ──

    internal static string Listed(IEnumerable<string> names)
    {
        const int shown = 10;
        var all = names.ToList();
        return string.Join("\n", all.Take(shown)) + (all.Count > shown ? $"\n… +{all.Count - shown}" : "");
    }

    /// <summary>Copies by the rules of the website when both panels show the same folder of it.</summary>
    /// <returns>False when this is an ordinary copy.</returns>
    private async Task<bool> CopyInSiteAsync(List<FileEntryItem> items)
    {
        SiteView from = SiteOf(_leftActive), to = SiteOf(!_leftActive);
        if (from.State is not { } state || to.State != state || from.IsThere == to.IsThere || !string.Equals(from.Inside, to.Inside, StringComparison.OrdinalIgnoreCase) || View(_leftActive).IsFlat || View(_leftActive).IsResults) return false;
        KeepSelection(_leftActive);
        bool isSending = !from.IsThere;
        var pick = await PickAsync(state, items, isSending, withAll: false);
        if (pick == null) return true;

        var rows = pick.Rows;
        if (isSending && rows.Where(r => Skip.HoldsPasswords(r.PathHere)).ToList() is { Count: > 0 } secret && !MaySendPasswords(this, secret.Select(r => r.PathHere))) return true;
        var doubtful = rows.Where(r => WebPick.IsDoubtful(r, isSending)).ToList();
        if (doubtful.Count > 0)
        {
            string text = Listed(doubtful.Select(r => r.PathHere)) + "\n\n" + T(isSending
                ? "On the server they are not as this computer has sent them. Their versions from the server stay in the history here."
                : "They were changed here. The files from this computer go to the Recycle Bin.");
            int choice = DialogsService.Choose(this, T("Files that differ: {0}", doubtful.Count), text, T("Replace"), T("Skip these"));
            if (choice < 0) return true;
            if (choice == 1) rows = rows.Except(doubtful).ToList();
        }
        int made = 0;
        if (pick.Empty.Count > 0)
            try
            {
                await Task.Run(() =>
                {
                    foreach (string folder in pick.Empty)
                        if (isSending) MakeThere(state, folder);
                        else if (folder.Split('/').All(n => n.IndexOfAny(Path.GetInvalidFileNameChars()) < 0)) Directory.CreateDirectory(state.Site.PathHere(folder));
                        else continue;
                });
                made = pick.Empty.Count;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OperationCanceledException) { DialogsService.ShowInfo(this, state.Site.Name, state.Say(ex), "⚠", "#F59E0B"); }
        if (rows.Count == 0)
        {
            if (made > 0) await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
            else if (doubtful.Count == 0) ShowToast(T(isSending ? "These files are on the server already." : "These files are the same here."));
            return true;
        }
        await CarryAsync(this, state, rows.ConvertAll(r => new WebTask(isSending ? WebDeed.Send : WebDeed.Fetch, r)), T(isSending ? "Sending to {0}" : "Downloading from {0}", state.HostName), isSending ? "Upload" : "Download");
        return true;
    }

    internal static bool MaySendPasswords(Window owner, IEnumerable<string> names) =>
        DialogsService.ShowConfirm(owner, T("Send files with passwords?"), Listed(names) + "\n\n" + T("These files usually hold passwords. On the server everybody who knows the address could download them."), isDanger: true, yes: T("Send"), enterCancels: true);

    /// <summary>What was chosen in a panel, with how it stands on both sides at this moment.</summary>
    private async Task<WebPick?> PickAsync(SiteState state, List<FileEntryItem> items, bool isHere, bool withAll)
    {
        var site = state.Site;
        var server = state.Place.Server;
        try
        {
            if (isHere)
            {
                var chosen = items.Where(i => !i.IsParentEntry).Select(i => (site.InsideHere(i.FullPath)!, i.IsDirectory)).ToList();
                return await Ui.WaitAsync(this, site.Name, T("Checking the server…"), cancel => server.Do(f => WebPick.OnDisk(site, state.Books, (IWebsiteFiles)f, chosen, cancel), cancel));
            }
            var there = items.Where(i => !i.IsParentEntry).Select(i => (site.InsideThere(i.FullPath)!, i.IsDirectory, i.Handle is ServerEntry { IsLink: true })).ToList();
            return await Ui.WaitAsync(this, site.Name, T("Checking the server…"), cancel => server.Do(f => WebPick.OnServer(site, state.Books, (IWebsiteFiles)f, there, withAll, cancel), cancel));
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception) { DialogsService.ShowInfo(this, site.Name, state.Say(ex), "⚠", "#F59E0B"); }
        return null;
    }

    /// <summary>Files on their way into a website in any other way: the ones with passwords are not sent without a word.</summary>
    private async Task<bool> MaySendAsync(IEnumerable<string> paths, string to)
    {
        if (!DirectoryReader.IsAddress(to) || SiteService.Of(to, true) == null) return true;
        var found = await Task.Run(() =>
        {
            var all = new List<string>();
            foreach (string path in paths)
                try
                {
                    if (Skip.HoldsPasswords(Path.GetFileName(path))) all.Add(Path.GetFileName(path));
                    if (Directory.Exists(path)) all.AddRange(Directory.EnumerateFiles(path, "*", SearchOption.AllDirectories).Where(f => Skip.HoldsPasswords(Path.GetFileName(f))).Select(f => f.Substring(Path.GetDirectoryName(path)!.TrimEnd('\\').Length + 1)));
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } // copying says so
            return all;
        });
        return found.Count == 0 || MaySendPasswords(this, found);
    }

    // ── Deleting on the server ──

    /// <returns>False when the panel shows no website.</returns>
    private async Task<bool> DeleteInSiteAsync(List<FileEntryItem> items)
    {
        if (SiteOf(_leftActive) is not { IsThere: true, State: { } state } || items.Exists(i => state.Site.InsideThere(i.FullPath) is null or "")) return false;
        bool isLeft = _leftActive;
        int index = Math.Max(0, ActiveGrid.SelectedIndex);
        if (await PickAsync(state, items, isHere: false, withAll: true) is not { } pick) return true;
        string text = Listed(items.Select(i => i.Name)) + "\n\n" + T("Files: {0}, folders: {1}", pick.Rows.Count + pick.Links.Count, pick.Folders.Count) + "\n\n" + T("A server has no Recycle Bin. The last versions stay in the history on this computer for 30 days.");
        if (!DialogsService.ShowConfirm(this, T("Delete on the Server"), text, isDanger: true, yes: T("Delete"), enterCancels: true)) return true;
        string title = T("Deleting on {0}", state.HostName);
        int done = await CarryAsync(this, state, pick.Rows.ConvertAll(r => new WebTask(WebDeed.DeleteThere, r)), title, "Delete");
        if (done == pick.Rows.Count && pick.Links.Count + pick.Folders.Count > 0)
        {
            var errors = new List<string>();
            using (var work = BeginFileWork())
                if (work != null)
                    await Task.Run(() =>
                    {
                        var server = state.Place.Server;
                        // The deepest folders first, so that each one is empty when its turn comes
                        foreach (var (path, isFolder) in pick.Links.Select(p => (p, false)).Concat(Enumerable.Reverse(pick.Folders).Select(p => (p, true))))
                            try
                            {
                                string whole = state.Site.PathThere(path);
                                void Remove(IServerFiles f) { if (isFolder) f.DeleteFolder(whole); else f.DeleteFile(whole); }
                                server.Do(Remove, f => { if (f.Look(whole) != null) Remove(f); });
                            }
                            catch (Exception ex) when (ex is IOException or OperationCanceledException) { errors.Add($"{path}\n{state.Say(ex)}"); if (ex is OperationCanceledException or ServerException { EndsAll: true }) break; }
                    });
            if (errors.Count > 0) DialogsService.ShowInfo(this, title, string.Join("\n\n", errors.Take(12)), "⚠", "#F59E0B");
        }
        await RefreshPanelAsync(isLeft, focusGrid: _leftActive == isLeft, selectIndex: index);
        return true;
    }

    /// <summary>The same file on this computer, when both are equal. It is opened instead of a copy from the server.</summary>
    private string? SameHere(bool isLeft, FileEntryItem item)
    {
        if (SiteOf(isLeft) is not { IsThere: true, State: { } state } || item.Handle is not ServerEntry entry || state.Site.InsideThere(item.FullPath) is not { Length: > 0 } inside) return null;
        string key = WebNames.KeyOf(inside);
        if (state.Books.Find(key) is not { } last || last.PathThere != inside || !There.Of(entry).IsSame(last.There)) return null;
        var file = new FileInfo(state.Site.PathHere(last.PathHere));
        return file.Exists && file.Length == last.Size && file.LastWriteTimeUtc == last.Time ? file.FullName : null;
    }
}
