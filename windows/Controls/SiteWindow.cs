using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using MarGibFiles.Git;
using MarGibFiles.Models;
using MarGibFiles.Servers;
using MarGibFiles.Services;
using MarGibFiles.Websites;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using ListBox = System.Windows.Controls.ListBox;
using MenuItem = System.Windows.Controls.MenuItem;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles.Controls;

internal enum SitePage { Send, Newer, Both, OnlyThere, History, LeftOut }

/// <summary>A row of the list in the window of a website.</summary>
internal sealed class SiteItem
{
    public GitChange Change = new();
    public WebRow? Row;
    public SentEvent? Event;
    public bool IsChosen;

    /// <summary>What the user should know before deciding.</summary>
    public string Doubt = "";
    public string Note = "";
    public override string ToString() => string.Join(", ", new[] { Change.Path, GitService.WordFor(Change.Sign), Row == null ? "" : T(IsChosen ? "chosen|Git" : "not chosen|Git"), Note, Doubt }.Where(t => t.Length > 0));
}

/// <summary>A title between the rows, which cannot be chosen.</summary>
internal sealed class SiteHeading
{
    public string Title = "";
    public override string ToString() => Title;
}

/// <summary>
/// "Compare and Send": what differs between the folder here and the one on the server, with the differences in each file, and
/// what was sent before. One window for each website.
/// </summary>
internal sealed class SiteWindow : Window
{
    private const double NarrowWidth = 1100;

    /// <summary>So many of the newest events are listed.</summary>
    private const int MostEvents = 2000;

    /// <summary>Longer files are not compared here, because one of them would have to be fetched each time.</summary>
    private const long MostText = WebBooks.Text;

    private static readonly (SitePage Page, string Glyph, string Title)[] Pages =
    {
        (SitePage.Send, "\uE74A", "To Send"), (SitePage.Newer, "\uE74B", "Newer on the Server"), (SitePage.Both, "\uE7BA", "Changed Here and There"),
        (SitePage.OnlyThere, "\uE753", "Only on the Server"), (SitePage.History, "\uE81C", "History of Sending"), (SitePage.LeftOut, "\uE71C", "Left Out")
    };

    private readonly MainWindow _main;
    private readonly SiteState _state;
    private readonly TextBlock _name = Ui.Text("", size: 16, bold: true), _host = Ui.Text("", "TextSecondary"), _notice = Ui.Text(""), _about = Ui.Note(""), _count = Ui.Text("", "TextSecondary"), _size = Ui.Text("", "TextSecondary"), _empty = Ui.Note(""), _pageNote = Ui.Note(""), _legend = Ui.Note("");
    private readonly CheckBox _atOnce = new(), _all = new() { VerticalAlignment = VerticalAlignment.Center };
    private readonly Border _pill, _noticeBar, _leftCard, _middleCard, _rightCard;
    private readonly Button _keep, _check, _send, _fetch, _toPages;
    private readonly Button[] _rows, _acts;
    private readonly Action<bool?> _showAll;
    private readonly DockPanel _counts = new() { Margin = new Thickness(8, 4, 8, 8) };
    private readonly ListBox _files;
    private readonly GitFileView _view;
    private readonly Grid _body = new() { Margin = new Thickness(16, 0, 16, 14) };
    private readonly GridSplitter _leftSplitter = new() { Width = 8, HorizontalAlignment = HorizontalAlignment.Stretch }, _middleSplitter = new() { Width = 8, HorizontalAlignment = HorizontalAlignment.Stretch };
    private readonly Dictionary<string, bool> _decided = new(StringComparer.Ordinal);
    private readonly bool _isReady;
    private SitePage _page;
    private bool _isLeftOpen, _isNarrow, _isFilling, _hasChosenPage;
    private string _shown = "";
    private int _load;
    private (string Path, byte[] Before, byte[] After)? _pair;

    public SiteWindow(MainWindow main, SiteState state)
    {
        (_main, _state, Owner) = (main, state, main);
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var area = SystemParameters.WorkArea;
        (MinWidth, MinHeight, Width, Height) = (900, 560, Math.Min(1240, area.Width), Math.Min(760, area.Height));
        SetResourceReference(FontFamilyProperty, "TextFont");
        SetResourceReference(BackgroundProperty, "BgCard");
        SetResourceReference(ForegroundProperty, "TextPrimary");
        ThemeService.UseDialogColors(this);
        EditorService.LoadLanguages();

        // ── The top row ──

        (_name.TextWrapping, _name.TextTrimming, _name.MaxWidth, _name.VerticalAlignment) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, 260, VerticalAlignment.Center);
        (_host.TextWrapping, _host.TextTrimming, _host.MaxWidth, _host.VerticalAlignment, _host.Margin) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, 200, VerticalAlignment.Center, new Thickness(0, 0, 10, 0));
        (_atOnce.Style, _atOnce.VerticalAlignment) = ((Style)FindResource("SwitchStyle"), VerticalAlignment.Center);
        AutomationProperties.SetName(_atOnce, T("Send Changes at Once"));
        var words = Ui.Text(T("At once"));
        (words.VerticalAlignment, words.Margin, words.Cursor) = (VerticalAlignment.Center, new Thickness(7, 0, 0, 0), System.Windows.Input.Cursors.Hand);
        words.MouseLeftButtonUp += (_, _) => _atOnce.IsChecked = _atOnce.IsChecked != true;
        var pill = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (UIElement part in new UIElement[] { _host, _atOnce, words }) pill.Children.Add(part);
        _pill = new Border { Child = pill, CornerRadius = new CornerRadius(15), BorderThickness = new Thickness(1), Padding = new Thickness(12, 1, 13, 1), Margin = new Thickness(12, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        _pill.SetResourceReference(Border.BorderBrushProperty, "BorderControl");
        _atOnce.Checked += (_, _) => ChangeAtOnce();
        _atOnce.Unchecked += (_, _) => ChangeAtOnce();
        Button Make(string title, Action action)
        {
            var b = Ui.Button(this, title, action);
            (b.MinWidth, b.IsDefault, b.Padding) = (0, false, new Thickness(13, 6, 13, 7));
            return b;
        }
        _keep = Make(T("Save as Website…"), () => _main.ChangeSite(this, _state));
        _toPages = Make("", () => OpenLeft(!_isLeftOpen));
        var left = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (UIElement part in new UIElement[] { _name, _pill, _keep, _toPages }) left.Children.Add(part);
        _check = Make("", () => { if (_state.CanCancel) _state.CancelLook(); else _ = LookAsync(); });
        _send = Make("", () => Open(SitePage.Send));
        _fetch = Make("", () => Open(SitePage.Newer));
        var right = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
        foreach (var b in new[] { _check, _send, _fetch, Make(T("Open Website"), () => MainWindow.OpenWebsite(this, _state, (_files!.SelectedItem as SiteItem)?.Change.Path ?? "")) }) right.Children.Add(b);
        var top = new DockPanel { Margin = new Thickness(16, 12, 16, 10), Height = 34 };
        DockPanel.SetDock(right, Dock.Right);
        top.Children.Add(right);
        top.Children.Add(left);

        _noticeBar = new Border { Child = _notice, Padding = new Thickness(14, 7, 14, 8), Margin = new Thickness(16, 0, 16, 8), CornerRadius = new CornerRadius(7), Visibility = Visibility.Collapsed };
        _noticeBar.SetResourceReference(Border.BackgroundProperty, "CmpDiffBg");

        // ── The left column ──

        var pages = new StackPanel();
        _rows = Pages.Select(p => Ui.NavigationRow(this, () => Open(p.Page))).ToArray();
        for (int i = 0; i < _rows.Length; i++)
        {
            _rows[i].ToolTip = MainWindow.ShowKeys("Ctrl+" + (i + 1));
            if (Pages[i].Page == SitePage.History)
            {
                var line = new Border { Height = 1, Margin = new Thickness(0, 8, 0, 9) };
                line.SetResourceReference(Border.BackgroundProperty, "BorderSubtle");
                pages.Children.Add(line);
            }
            pages.Children.Add(_rows[i]);
        }
        _about.Margin = new Thickness(8, 8, 4, 4);
        var column = new DockPanel();
        DockPanel.SetDock(pages, Dock.Top);
        DockPanel.SetDock(_about, Dock.Bottom);
        foreach (UIElement part in new UIElement[] { pages, _about, new Grid() }) column.Children.Add(part);
        _leftCard = Ui.Card(column);

        // ── The list ──

        _files = GitRow.List(T("Files"));
        _files.SelectionChanged += (_, _) => { if (!_isFilling) _ = ShowFileAsync(); };
        _files.AddHandler(GitRow.ToggledEvent, new RoutedEventHandler((_, e) => { if ((e.OriginalSource as FrameworkElement)?.DataContext is SiteItem item) Decide(new[] { item }, item.IsChosen); }));
        _files.MouseDoubleClick += (_, e) => { if (Ui.RowAt(e) is SiteItem) EditFile(); };
        _files.ContextMenu = new System.Windows.Controls.ContextMenu();
        _files.ContextMenuOpening += (_, e) => { if (!FillMenu(_files.ContextMenu, false)) e.Handled = true; };
        AutomationProperties.SetName(_all, T("Select All"));
        _showAll = Ui.OnTurned(_all, on => Decide(Items.Where(i => i.Row!.State != WebState.DeletedHere || !on), on));
        (_count.VerticalAlignment, _size.VerticalAlignment, _count.Margin) = (VerticalAlignment.Center, VerticalAlignment.Center, new Thickness(8, 0, 0, 0));
        DockPanel.SetDock(_size, Dock.Right);
        foreach (UIElement part in new UIElement[] { _all, _size, _count }) _counts.Children.Add(part);
        (_empty.HorizontalAlignment, _empty.VerticalAlignment, _empty.TextAlignment, _empty.Margin) = (HorizontalAlignment.Center, VerticalAlignment.Center, TextAlignment.Center, new Thickness(20));
        _acts = Enumerable.Range(0, 3).Select(n => Make("", () => Act(n))).ToArray();
        // In a narrow list the last ones go into another line instead of being cut
        var acts = new WrapPanel { Margin = new Thickness(-8, 4, 0, 0) };
        foreach (var act in _acts) { act.Margin = new Thickness(8, 4, 0, 0); acts.Children.Add(act); }
        var below = new StackPanel { Margin = new Thickness(8, 8, 8, 4) };
        below.Children.Add(_pageNote);
        below.Children.Add(acts);
        var middle = new DockPanel();
        DockPanel.SetDock(_counts, Dock.Top);
        DockPanel.SetDock(below, Dock.Bottom);
        var list = new Grid();
        list.Children.Add(_files);
        list.Children.Add(_empty);
        foreach (UIElement part in new UIElement[] { _counts, below, list }) middle.Children.Add(part);

        // ── The differences ──

        _view = new GitFileView(this);
        _view.SideBySideWanted += ShowBeside;
        _legend.Margin = new Thickness(8, 0, 8, 6);
        DockPanel.SetDock(_legend, Dock.Top);
        _view.Children.Insert(1, _legend);
        (_middleCard, _rightCard) = (Ui.Card(middle), Ui.Card(_view));
        for (int i = 0; i < 5; i++) _body.ColumnDefinitions.Add(new ColumnDefinition());
        foreach (var (part, at) in new (UIElement, int)[] { (_middleCard, 2), (_middleSplitter, 3), (_rightCard, 4), (_leftSplitter, 1), (_leftCard, 0) }) { Grid.SetColumn(part, at); _body.Children.Add(part); }
        foreach (var splitter in new[] { _leftSplitter, _middleSplitter })
            splitter.DragCompleted += (_, _) =>
            {
                if (!_isNarrow) GitOptions.LeftWidth = _body.ColumnDefinitions[0].ActualWidth;
                GitOptions.FilesWidth = _body.ColumnDefinitions[2].ActualWidth;
                GitOptions.Tell();
            };
        var root = new DockPanel();
        foreach (var part in new UIElement[] { top, _noticeBar }) { DockPanel.SetDock(part, Dock.Top); root.Children.Add(part); }
        root.Children.Add(_body);
        Content = root;

        PreviewKeyDown += OnKey;
        PreviewMouseDown += (_, _) => { if (_isLeftOpen && !_leftCard.IsMouseOver && !_toPages.IsMouseOver) OpenLeft(false); };
        SizeChanged += (_, e) => { if (_isNarrow || _isNarrow != IsNarrow || e.PreviousSize.Width == 0) Fit(); };
        _state.Changed += ShowAll;
        // Someone may have worked in another program meanwhile
        Activated += (_, _) => _state.Host?.Kick();
        Closed += (_, _) => _state.Changed -= ShowAll;
        _isReady = true;
        ShowAll();
        Loaded += (_, _) => { if (!_state.IsKnown && !_state.IsLooking) _ = LookAsync(); };
    }

    private IEnumerable<SiteItem> Items => _files.Items.OfType<SiteItem>().Where(i => i.Row != null);
    private List<WebRow> Chosen => Items.Where(i => i.IsChosen).Select(i => i.Row!).ToList();

    /// <summary>For decisions: what is checked, or else the row with the cursor.</summary>
    private List<WebRow> Meant => Chosen is { Count: > 0 } chosen ? chosen : _files.SelectedItem is SiteItem { Row: { } row } ? new() { row } : new();

    private async Task LookAsync()
    {
        await _state.LookAsync();
        // With nothing to send, the first page to see is the one that needs a decision
        if (!_hasChosenPage && _state.ToSend == 0 && _state.ToDecide > 0) Open(SitePage.Both);
    }

    private void ChangeAtOnce()
    {
        if (_isFilling) return;
        bool on = _atOnce.IsChecked == true;
        // It shows how things are, and not what was wished
        (_isFilling, _atOnce.IsChecked, _isFilling) = (true, _state.Site.AtOnce, false);
        _ = _main.SetAtOnceAsync(this, _state, on);
    }

    // ── The place of the parts ──

    private bool IsNarrow => (ActualWidth > 0 ? ActualWidth : Width) < NarrowWidth;

    private void Fit()
    {
        double width = ActualWidth > 0 ? ActualWidth : Width;
        _isNarrow = IsNarrow;
        if (!_isNarrow) _isLeftOpen = false;
        void Column(int at, GridLength size, double least = 0) => (_body.ColumnDefinitions[at].Width, _body.ColumnDefinitions[at].MinWidth) = (size, least);
        Column(0, new GridLength(_isNarrow ? 0 : Math.Max(236, GitOptions.LeftWidth)), _isNarrow ? 0 : 170);
        Column(1, new GridLength(_isNarrow ? 0 : 8));
        Column(2, new GridLength(Math.Min(GitOptions.FilesWidth, width * 0.5)), 300);
        Column(3, new GridLength(8));
        Column(4, new GridLength(1, GridUnitType.Star), 320);
        _leftSplitter.Visibility = _isNarrow ? Visibility.Collapsed : Visibility.Visible;
        Grid.SetColumnSpan(_leftCard, _isNarrow ? 5 : 1);
        (_leftCard.HorizontalAlignment, _leftCard.Width) = _isNarrow ? (HorizontalAlignment.Left, 270) : (HorizontalAlignment.Stretch, double.NaN);
        _toPages.Visibility = _isNarrow ? Visibility.Visible : Visibility.Collapsed;
        OpenLeft(_isLeftOpen);
    }

    private void OpenLeft(bool on)
    {
        _isLeftOpen = on && _isNarrow;
        _leftCard.Visibility = !_isNarrow || _isLeftOpen ? Visibility.Visible : Visibility.Collapsed;
    }

    public void Open(SitePage page)
    {
        (_page, _hasChosenPage) = (page, true);
        OpenLeft(false);
        ShowAll();
        Ui.FocusRow(_files);
    }

    // ── What is shown ──

    private static SitePage? PageOf(WebState state) => state switch
    {
        WebState.New or WebState.Changed or WebState.DeletedHere => SitePage.Send, WebState.Newer => SitePage.Newer, WebState.OnlyThere => SitePage.OnlyThere, WebState.Same => null, _ => SitePage.Both
    };

    private void ShowAll()
    {
        if (!_isReady) return;
        var site = _state.Site;
        Title = T("Compare and Send — {0}", site.Name);
        (_name.Text, _name.ToolTip, _host.Text) = (site.Name, site.Here + "\n" + _state.HostName + ": " + site.There, _state.HostName);
        (_keep.Visibility, _pill.Visibility) = site.IsSaved ? (Visibility.Collapsed, Visibility.Visible) : (Visibility.Visible, Visibility.Collapsed);
        (_isFilling, _atOnce.IsChecked, _isFilling) = (true, site.AtOnce, false);
        _check.Content = T(_state.CanCancel ? "Cancel" : "Check Server");
        var (send, fetch) = (_state.ToSend, _state.Newer);
        (_send.Content, _send.Visibility) = (T("To send: {0}", send), send > 0 && _page != SitePage.Send ? Visibility.Visible : Visibility.Collapsed);
        (_fetch.Content, _fetch.Visibility) = (T("Newer: {0}", fetch), fetch > 0 && _page != SitePage.Newer ? Visibility.Visible : Visibility.Collapsed);
        _noticeBar.Visibility = Visibility.Collapsed;
        if (_state.Notice(out _) is var (title, more)) (_notice.Text, _noticeBar.Visibility) = ((title + "\n" + more).Trim(), Visibility.Visible);

        var survey = _state.Survey;
        var about = new List<string>();
        if (survey != null && _state.IsKnown) about.Add(T("The same files: {0}", survey.Same.ToString("N0")));
        about.Add(_state.IsLooking ? _state.LookText : _state.CheckedText);
        if (survey is { Closed.Count: > 0 }) about.Add(T("Folders that cannot be read or are links: {0}", survey.Closed.Count));
        _about.Text = string.Join("\n", about);

        for (int i = 0; i < Pages.Length; i++)
        {
            var (page, glyph, name) = Pages[i];
            int count = survey == null || page == SitePage.History ? 0 : page == SitePage.LeftOut ? survey.Skipped.Count : survey.Rows.Count(r => PageOf(r.State) == page);
            Ui.FillNavigation(_rows[i], glyph, T(name), count > 0 ? count.ToString("N0") : "", page == _page);
            _rows[i].Visibility = count > 0 || page is SitePage.Send or SitePage.History || page == _page ? Visibility.Visible : Visibility.Collapsed;
            if (page == _page) _toPages.Content = count > 0 ? $"{T(name)}: {count:N0} ▾" : T(name) + " ▾";
        }
        Fill();
        ShowActs();
    }

    /// <summary>The list is made again only when something in it is different, so that the cursor and the scrolling stay.</summary>
    private void Fill()
    {
        var held = _state.Host?.Held ?? new();
        var list = new List<object>();
        var key = new System.Text.StringBuilder().Append(_page);
        switch (_page)
        {
            case SitePage.History:
                key.Append(_state.Books.LastSent.Ticks).Append(_state.Host?.Last.At.Ticks).Append(_state.Host?.Sending);
                if (key.ToString() == _shown) return;
                var events = _state.Books.History().Take(MostEvents).ToList();
                var many = events.GroupBy(e => (e.Group, e.How)).ToDictionary(g => g.Key, g => g.Count());
                (long, SentHow)? last = null;
                foreach (var e in events)
                {
                    if (last != (e.Group, e.How))
                    {
                        string how = T(e.How switch { SentHow.AtOnce => "sent at once", SentHow.ByHand => "sent by hand", SentHow.Back => "earlier version put back", _ => "deleted on the server" });
                        list.Add(new SiteHeading { Title = $"{Ui.When(e.At.ToLocalTime())} • {how} • {T("files: {0}", many[(e.Group, e.How)])}" });
                        last = (e.Group, e.How);
                    }
                    list.Add(new SiteItem { Event = e, Change = new GitChange { Path = e.Path, Sign = e.How == SentHow.Deleted ? GitSign.Deleted : e.Before == null ? GitSign.New : GitSign.Changed } });
                }
                break;
            case SitePage.LeftOut:
                foreach (string path in _state.Survey?.Skipped ?? new()) { list.Add(new SiteItem { Change = new GitChange { Path = path, Sign = GitSign.Inside } }); key.Append('\n').Append(path); }
                break;
            default:
                bool hasHeading = false;
                foreach (var row in (_state.Survey?.Rows ?? new()).Where(r => PageOf(r.State) == _page).OrderBy(r => r.State == WebState.DeletedHere))
                {
                    if (row.State == WebState.DeletedHere && !hasHeading) { hasHeading = true; list.Add(new SiteHeading { Title = T("Deleted here, still on the server") }); }
                    bool isHeld = held.TryGetValue(row.Key, out var why);
                    var size = _page == SitePage.Send ? row.Here?.Size ?? row.There?.Size : row.There?.Size ?? row.Here?.Size;
                    var item = new SiteItem
                    {
                        Row = row, Doubt = DoubtOf(row, isHeld ? why : null), Note = FileEntryItem.FormatBytes(size ?? 0), Change = new GitChange { Path = row.PathHere.Length > 0 ? row.PathHere : row.PathThere, Sign = SignOf(row.State) },
                        IsChosen = _decided.TryGetValue(row.Key, out bool chosen) ? chosen : row.State is WebState.New or WebState.Changed or WebState.Newer && !isHeld
                    };
                    list.Add(item);
                    key.Append('\n').Append(row.Key).Append(row.State).Append(row.Here?.Time.Ticks).Append(row.There?.Time.Ticks).Append(size).Append(item.Doubt);
                }
                break;
        }
        _empty.Text = list.Count > 0 ? "" : _state.IsLooking && _page is not (SitePage.History or SitePage.LeftOut) ? _state.LookText : T(_page switch
        {
            SitePage.History => "Nothing was sent yet.", SitePage.LeftOut => "No file is left out.", _ when !_state.IsKnown => "The server was not checked", SitePage.Send => "Everything is on the server.", _ => "There is nothing here."
        });
        string now = key.ToString();
        if (now == _shown && _files.Items.Count == list.Count) return;
        bool isSamePage = _shown.StartsWith(_page.ToString(), StringComparison.Ordinal);
        string? selected = isSamePage ? (_files.SelectedItem as SiteItem)?.Change.Path : null;
        int index = isSamePage ? _files.SelectedIndex : 0;
        _shown = now;
        _isFilling = true;
        _files.ItemsSource = list;
        _files.SelectedItem = list.OfType<SiteItem>().FirstOrDefault(i => i.Change.Path == selected) ?? list.Skip(Math.Max(0, index)).OfType<SiteItem>().FirstOrDefault() ?? list.OfType<SiteItem>().LastOrDefault();
        _isFilling = false;
        if (_files.SelectedItem != null) _files.ScrollIntoView(_files.SelectedItem);
        _ = ShowFileAsync();
        ShowCount();
    }

    private static GitSign SignOf(WebState state) => state switch
    {
        WebState.New or WebState.OnlyThere => GitSign.New, WebState.DeletedHere => GitSign.Deleted, WebState.Changed or WebState.Newer => GitSign.Changed, _ => GitSign.Conflict
    };

    private string DoubtOf(WebRow row, WebHold? why) => row.State switch
    {
        WebState.DeletedHere => T("Check it if it should disappear from the server too"),
        WebState.Both => T("Changed here and on the server"),
        WebState.DeletedHereChangedThere => T("Deleted here, changed on the server"),
        WebState.DeletedThere => T("Deleted on the server"),
        WebState.DeletedThereChangedHere => T("Deleted on the server, changed here"),
        WebState.Differs => T("They differ. Here: {0}, on the server: {1}", FileEntryItem.FormatBytes(row.Here?.Size ?? 0), FileEntryItem.FormatBytes(row.There?.Size ?? 0)),
        WebState.Unchecked => T("The same size, the contents were not checked"),
        _ => why switch
        {
            WebHold.Emptied => T("The file is empty now"),
            WebHold.Large => T("A large file is not sent by itself"),
            WebHold.Conflict => T("Signs of an unfinished Git conflict are in it"),
            WebHold.NoCopy => T("The file is too large to keep its earlier version here."),
            WebHold.Failed => T("Could not be sent"),
            _ => ""
        }
    };

    private void Decide(IEnumerable<SiteItem> items, bool on)
    {
        foreach (var item in items.ToList()) _decided[item.Row!.Key] = item.IsChosen = on;
        Ui.Redraw(_files);
        ShowCount();
    }

    private void ShowCount()
    {
        var chosen = Chosen;
        int all = Items.Count(), most = Items.Count(i => i.Row!.State != WebState.DeletedHere);
        _counts.Visibility = all > 0 ? Visibility.Visible : Visibility.Collapsed;
        _count.Text = T("Chosen: {0} of {1}", chosen.Count, all);
        _size.Text = FileEntryItem.FormatBytes(chosen.Sum(r => (_page == SitePage.Send ? r.Here?.Size : r.There?.Size) ?? 0));
        _showAll(chosen.Count == 0 ? false : chosen.Count >= most ? true : null);
        ShowActs();
    }

    private void ShowActs()
    {
        var chosen = Chosen;
        int deleted = chosen.Count(r => r.Here == null);
        bool hasRows = Items.Any(), hasChosen = chosen.Count > 0;
        string leave = T("Leave Out…");
        var titles = _page switch
        {
            SitePage.Send => new[] { (deleted > 0 ? T("Send: {0}, delete on the server: {1}", chosen.Count - deleted, deleted) : T("Send files: {0}", chosen.Count), hasChosen), (leave, hasRows) },
            SitePage.Newer or SitePage.OnlyThere => new[] { (T("Download files: {0}", chosen.Count), hasChosen), (leave, hasRows) },
            SitePage.Both => Items.Any(i => i.Row!.State == WebState.Unchecked)
                ? new[] { (T("Keep Mine"), hasRows), (T("Take from Server"), hasRows), (T("Check Contents"), true) } : new[] { (T("Keep Mine"), hasRows), (T("Take from Server"), hasRows) },
            SitePage.History => new[] { (T("Put the Earlier Version Back on the Server"), _files.SelectedItem is SiteItem { Event: { } e } && _state.Books.Has(e.Before)) },
            _ => new[] { (T("Change the List…"), true) }
        };
        for (int i = 0; i < _acts.Length; i++)
        {
            _acts[i].Visibility = i < titles.Length ? Visibility.Visible : Visibility.Collapsed;
            if (i >= titles.Length) continue;
            (_acts[i].Content, _acts[i].IsEnabled) = (titles[i].Item1, titles[i].Item2 && (_page == SitePage.LeftOut || !_state.CanCancel));
        }
        // Between two versions there is no usual answer
        _acts[0].Style = (Style)FindResource(_page == SitePage.Both ? "ActionButton" : "PrimaryButton");
        _pageNote.Text = T(_page switch
        {
            SitePage.Send => "Images, styles and scripts go first, and HTML and PHP pages last. Earlier versions from the server stay on this computer.",
            SitePage.Newer => "The files that are here now go to the Recycle Bin.",
            SitePage.Both => "The other version is not lost: the one from the server stays in the history, and the one from here goes to the Recycle Bin.",
            SitePage.OnlyThere => "Somebody else may have put them there, for example visitors of the website. The program never offers to delete them.",
            SitePage.History => "Earlier versions stay on this computer for 30 days.",
            _ => "These files stay where they are, on both sides."
        });
    }

    // ── Differences in one file ──

    private async Task ShowFileAsync()
    {
        int load = ++_load;
        (_pair, _legend.Text) = (null, "");
        ShowActs();
        if (_files.SelectedItem is not SiteItem item) { _view.Clear(_files.Items.Count > 0 ? T("Choose a file.") : ""); return; }
        if (_page == SitePage.LeftOut) { _view.Clear(T("This file is never sent.")); return; }
        await Task.Delay(90); // running quickly through the list asks the server for nothing
        if (load != _load) return;

        var (books, site, server) = (_state.Books, _state.Site, _state.Place.Server);
        var (row, sent) = (item.Row, item.Event);
        static string When(DateTime at) => at > DateTime.MinValue ? ", " + Ui.When(at) : "";
        string legend = string.Join("     ", (row != null
            ? new[] { row.There is { } t ? $"− {T("on the server")}{When(t.Shown)}" : "", row.Here is { } h ? $"+ {T("here")}{When(h.Time.ToLocalTime())}" : "" }
            : new[] { "− " + T("before"), $"+ {T("sent")}{When(sent!.At.ToLocalTime())}" }).Where(x => x.Length > 0));
        if (row != null && Math.Max(row.Here?.Size ?? 0, row.There?.Size ?? 0) > MostText)
        {
            _view.Clear(T("They differ. Here: {0}, on the server: {1}", FileEntryItem.FormatBytes(row.Here?.Size ?? 0), FileEntryItem.FormatBytes(row.There?.Size ?? 0)));
            return;
        }
        if (sent != null && (sent.Before != null && !books.Has(sent.Before) || sent.After != null && !books.Has(sent.After)))
        {
            _view.Clear(T("This version is not kept on this computer any more."));
            return;
        }
        GitPair Read()
        {
            byte[]? before, after;
            if (row == null) (before, after) = (books.Read(sent!.Before), books.Read(sent.After));
            else
            {
                after = row.Here == null ? null : ReadHere(site.PathHere(row.PathHere));
                before = row.There is not { } there ? null : books.Find(row.Key) is { } last && there.IsSame(last.There) && books.Read(last.Sum) is { } known ? known : server.Do(f =>
                {
                    using var all = new MemoryStream();
                    f.Read(site.PathThere(row.PathThere), 0, there.Size, all, _ => { }, CancellationToken.None);
                    return all.ToArray();
                });
            }
            return new GitPair { Before = before, After = after, SizeBefore = before?.Length ?? 0, SizeAfter = after?.Length ?? 0 };
        }
        GitPair? pair = null;
        var show = _view.ShowAsync(item.Change, () => pair = Read(), () => new GitDiff());
        if (await Task.WhenAny(show, Task.Delay(300)) != show && load == _load) _legend.Text = T("Downloading from the server…");
        try { await show; }
        catch (OperationCanceledException) { if (load == _load) _view.Clear(""); return; }
        if (load != _load) return;
        _legend.Text = pair == null ? "" : legend;
        if (pair is { IsBinary: false, Before: { } b, After: { } a }) _pair = (item.Change.Path, b, a);
    }

    private static byte[] ReadHere(string path)
    {
        using var file = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var all = new MemoryStream();
        file.CopyTo(all);
        return all.ToArray();
    }

    private void ShowBeside()
    {
        if (_pair is not var (path, before, after)) return;
        string name = WebNames.NameOf(path);
        DiffWindow.Open(before, after, T("{0} on the server", name), T("{0} here", name));
    }

    private void EditFile()
    {
        if (_files.SelectedItem is SiteItem { Row: { Here: not null } row }) EditorService.OpenEditor(this, _state.Site.PathHere(row.PathHere));
    }

    // ── Menus ──

    private bool FillMenu(System.Windows.Controls.ContextMenu menu, bool onlyLeaving)
    {
        menu.Items.Clear();
        if (_files.SelectedItem is not SiteItem { Row: { } row }) return false;
        void Add(string title, Action action, bool isOn = true)
        {
            var item = new MenuItem { Header = title.Replace("_", "__"), IsEnabled = isOn };
            item.Click += (_, _) => action();
            menu.Items.Add(item);
        }
        if (!onlyLeaving)
        {
            Add(T("Edit"), EditFile, row.Here != null);
            Add(T("Side by Side"), ShowBeside, _pair != null);
            menu.Items.Add(new Separator());
        }
        string path = row.PathHere.Length > 0 ? row.PathHere : row.PathThere, folder = WebNames.FolderOf(path), ending = Path.GetExtension(WebNames.NameOf(path));
        void Leave(string title, string shown, string rule) => Add(T(title, shown), () =>
        {
            // In a rule a star would stand for anything
            var skip = new Skip(_state.Site.Skip.Rules.Append(rule.Replace("*", "?")));
            SiteService.Change(_state, _state.Site.With(skip: skip));
            _ = LookAsync();
        });
        Leave("Leave Out This File: {0}", path, "/" + path);
        if (folder.Length > 0) Leave("Leave Out This Folder: {0}", folder, "/" + folder);
        if (ending.Length > 1)
            Add(T("Leave Out All: {0}", "*" + ending), () =>
            {
                SiteService.Change(_state, _state.Site.With(skip: new Skip(_state.Site.Skip.Rules.Append("*" + ending))));
                _ = LookAsync();
            });
        return true;
    }

    // ── Doing it ──

    private void Act(int n)
    {
        if (_acts[n].Visibility != Visibility.Visible || !_acts[n].IsEnabled) return;
        switch (_page, n)
        {
            case (SitePage.Send, 0): _ = SendAsync(Chosen); break;
            case (SitePage.Newer or SitePage.OnlyThere, 0): _ = FetchAsync(Chosen); break;
            case (SitePage.Both, 0): _ = SendAsync(Meant); break;
            case (SitePage.Both, 1): _ = FetchAsync(Meant); break;
            case (SitePage.Both, _):
                var some = Meant.Where(r => r.State == WebState.Unchecked).ToList();
                if (some.Count == 0) some = Items.Select(i => i.Row!).Where(r => r.State == WebState.Unchecked).ToList();
                _ = _state.CheckContentsAsync(new HashSet<string>(some.Select(r => r.Key)));
                break;
            case (SitePage.History, _): _ = PutBackAsync(); break;
            case (SitePage.LeftOut, _): _main.ChangeSite(this, _state); break;
            default:
                var menu = new System.Windows.Controls.ContextMenu { PlacementTarget = _acts[n], Placement = System.Windows.Controls.Primitives.PlacementMode.Top };
                if (FillMenu(menu, true)) menu.IsOpen = true;
                break;
        }
    }

    private static string Listed(IEnumerable<string> names)
    {
        var all = names.ToList();
        return string.Join("\n", all.Take(12)) + (all.Count > 12 ? $"\n… +{all.Count - 12}" : "");
    }

    private Task<int> CarryAsync(List<WebTask> tasks, string title, string operation)
    {
        // The decision is over with the work, so the next change begins from the start
        foreach (var t in tasks) _decided.Remove(t.Row.Key);
        return _main.CarryAsync(this, _state, tasks, T(title, _state.HostName), operation);
    }

    private async Task SendAsync(List<WebRow> rows)
    {
        var gone = rows.Where(r => r.Here == null && r.There != null).ToList();
        if (gone.Count > 0 && !DialogsService.ShowConfirm(this, T("Delete on the server: {0}", gone.Count), Listed(gone.Select(r => r.PathThere)) + "\n\n" + T("A server has no Recycle Bin. The last versions stay in the history on this computer for 30 days."), isDanger: true, yes: T("Delete"), enterCancels: true)) return;
        await CarryAsync(rows.Where(r => r.Here != null || r.There != null).Select(r => new WebTask(r.Here == null ? WebDeed.DeleteThere : WebDeed.Send, r)).ToList(), "Sending to {0}", "Upload");
    }

    /// <summary>What is on the server wins. When it is not there any more, the file here goes to the Recycle Bin.</summary>
    private async Task FetchAsync(List<WebRow> rows)
    {
        var gone = rows.Where(r => r.There == null && r.Here != null).ToList();
        if (gone.Count > 0 && !DialogsService.ShowConfirm(this, T("Move to the Recycle Bin here: {0}", gone.Count), Listed(gone.Select(r => r.PathHere)) + "\n\n" + T("On the server they do not exist any more."), isDanger: true, yes: T("Move to Recycle Bin"), enterCancels: true)) return;
        await CarryAsync(rows.Where(r => r.Here != null || r.There != null).Select(r => new WebTask(r.There == null ? WebDeed.DeleteHere : WebDeed.Fetch, r)).ToList(), "Downloading from {0}", "Download");
    }

    private async Task PutBackAsync()
    {
        if (_files.SelectedItem is not SiteItem { Event: { Before: { } sum } e }) return;
        if (!DialogsService.ShowConfirm(this, T("Put Back"), T("Put the earlier version of {0} back on the server?", e.Path) + "\n\n" + T("The file on this computer stays as it is. What is on the server now can be put back from the history."), yes: T("Put Back"))) return;
        string key = WebNames.KeyOf(e.Path);
        There? there = null;
        string place = _state.Books.Find(key)?.PathThere ?? e.Path;
        try
        {
            // The list of the server may be older than the file
            string path = _state.Site.PathThere(place);
            var entry = await Task.Run(() => _state.Place.Server.Do(f => ((IWebsiteFiles)f).LookExactly(path, CancellationToken.None)));
            if (entry != null) there = There.Of(entry);
        }
        catch (Exception ex) when (ex is IOException or OperationCanceledException) { DialogsService.ShowInfo(this, _state.Site.Name, _state.Say(ex), "⚠", "#F59E0B"); return; }
        var file = new FileInfo(SafeCopy.Long(_state.Site.PathHere(e.Path)));
        var row = new WebRow { Key = key, PathHere = e.Path, PathThere = place, There = there, Here = file.Exists ? (file.Length, file.LastWriteTimeUtc) : null };
        await CarryAsync(new() { new WebTask(WebDeed.PutBack, row) { Sum = sum } }, "Restoring on {0}", "Upload");
    }

    // ── Keys ──

    private void OnKey(object sender, KeyEventArgs e)
    {
        var mods = Keyboard.Modifiers;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        switch (key)
        {
            case Key.Escape when mods == ModifierKeys.None:
                if (_isLeftOpen) OpenLeft(false); else if (_state.CanCancel) _state.CancelLook(); else Close();
                break;
            case Key.W when mods == ModifierKeys.Control: Close(); break;
            case >= Key.D1 and <= Key.D6 when mods == ModifierKeys.Control: if (_rows[key - Key.D1].Visibility == Visibility.Visible) Open(Pages[key - Key.D1].Page); break;
            case >= Key.NumPad1 and <= Key.NumPad6 when mods == ModifierKeys.Control: if (_rows[key - Key.NumPad1].Visibility == Visibility.Visible) Open(Pages[key - Key.NumPad1].Page); break;
            case Key.F5 when mods == ModifierKeys.None: if (!_state.CanCancel) _ = LookAsync(); break;
            case Key.F4 when mods == ModifierKeys.None: EditFile(); break;
            case Key.E when mods == ModifierKeys.Control: ShowBeside(); break;
            case Key.Enter when mods == ModifierKeys.Control: Act(0); break;
            case Key.A when mods == ModifierKeys.Control && _files.IsKeyboardFocusWithin: Decide(Items.Where(i => i.Row!.State != WebState.DeletedHere), true); break;
            case Key.Space when mods == ModifierKeys.None && _files.IsKeyboardFocusWithin && _files.SelectedItem is SiteItem { Row: not null } item: Decide(new[] { item }, !item.IsChosen); break;
            case Key.F6: if (_files.IsKeyboardFocusWithin) _view.FocusView(); else Ui.FocusRow(_files); break;
            default: return;
        }
        e.Handled = true;
    }
}
