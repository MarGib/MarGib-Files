using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using MarGibFiles.Editing;
using MarGibFiles.Git;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using ListBox = System.Windows.Controls.ListBox;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>A repository in a window of its own: what has changed, its history and its branches.</summary>
internal sealed class GitWindow : Window
{
    private enum Page { Changes, History, Branches }

    private readonly GitState _state;
    private readonly GitBadge _badge = new() { IsActive = true, Margin = new Thickness(12, 0, 0, 0), IsHitTestVisible = false };
    private readonly Button[] _tabs;
    private readonly Button _fetch, _pull, _push;
    private readonly TextBlock _notice = Ui.Text("", size: 12.5), _hint = Ui.Note("");
    private readonly Border _noticeBar;
    private Page _page;

    public GitWindow(Window owner, GitState state)
    {
        _state = state;
        Owner = owner;
        Title = $"{state.Name} — Git";
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var area = SystemParameters.WorkArea;
        (MinWidth, MinHeight) = (900, 560);
        (Width, Height) = (Math.Min(1180, area.Width), Math.Min(740, area.Height));
        FontFamily = new System.Windows.Media.FontFamily("Segoe UI");
        SetResourceReference(BackgroundProperty, "BgCard");
        SetResourceReference(ForegroundProperty, "TextPrimary");
        ThemeService.UseDialogColors(this);
        EditorService.LoadLanguages();

        // ── The top row: the repository, the pages, the server ──

        var name = Ui.Text(state.Name, size: 16, bold: true);
        name.TextWrapping = TextWrapping.NoWrap;
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        name.MaxWidth = 240;
        name.VerticalAlignment = VerticalAlignment.Center;
        var left = new StackPanel { Orientation = Orientation.Horizontal };
        left.Children.Add(name);
        left.Children.Add(_badge);
        _tabs = new[] { Page.Changes, Page.History, Page.Branches }.Select(p => Ui.Button(this, "", () => Open(p))).ToArray();
        var middle = Row(_tabs);
        _fetch = Ui.Button(this, T("Check|Git"), async () => await GitService.FetchAsync(this, _state));
        _pull = Ui.Button(this, T("Pull|Git"), async () => await GitService.PullAsync(this, _state));
        _push = Ui.Button(this, T("Push|Git"), async () => await GitService.PushAsync(this, _state));
        var right = Row(_fetch, _pull, _push);
        right.HorizontalAlignment = HorizontalAlignment.Right;
        var top = new Grid { Margin = new Thickness(16, 12, 16, 10) };
        foreach (var width in new[] { new GridLength(1, GridUnitType.Star), GridLength.Auto, new GridLength(1, GridUnitType.Star) }) top.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
        // The pages stand in the middle as long as there is room for the buttons beside them
        right.SizeChanged += (_, e) => top.ColumnDefinitions[2].MinWidth = e.NewSize.Width + 20;
        void FitBadge()
        {
            double room = top.ColumnDefinitions[0].ActualWidth - name.ActualWidth - 24;
            int level = 0;
            while (level < GitBadge.Levels - 1 && _badge.WidthAt(level) > room) level++;
            _badge.Level = level;
        }
        top.SizeChanged += (_, _) => FitBadge();
        _state.Changed += FitBadge;
        Closed += (_, _) => _state.Changed -= FitBadge;
        foreach (var (part, column) in new (UIElement, int)[] { (left, 0), (middle, 1), (right, 2) }) { Grid.SetColumn(part, column); top.Children.Add(part); }

        _noticeBar = new Border { Child = _notice, Padding = new Thickness(14, 7, 14, 8), Margin = new Thickness(16, 0, 16, 8), CornerRadius = new CornerRadius(7), Visibility = Visibility.Collapsed };
        _noticeBar.SetResourceReference(Border.BackgroundProperty, "CmpDiffBg");
        _hint.Margin = new Thickness(18, 6, 18, 10);
        _hint.TextWrapping = TextWrapping.NoWrap;
        _hint.TextTrimming = TextTrimming.CharacterEllipsis;

        MakeChanges();
        MakeHistory();
        MakeBranches();
        var root = new DockPanel();
        foreach (var (part, side) in new (UIElement, Dock)[] { (top, Dock.Top), (_noticeBar, Dock.Top), (_hint, Dock.Bottom) }) { DockPanel.SetDock(part, side); root.Children.Add(part); }
        var pages = new Grid { Margin = new Thickness(16, 0, 16, 0) };
        foreach (var page in new UIElement[] { _changesPage, _historyPage, _branchesPage }) pages.Children.Add(page);
        root.Children.Add(pages);
        Content = root;

        PreviewKeyDown += OnKey;
        _state.Use();
        _state.Changed += OnState;
        Activated += (_, _) => _state.Ask();
        Closed += (_, _) => { _state.Changed -= OnState; _state.Release(); };
        Open(Page.Changes);
        OnState();
        _ = RefreshIndexAsync();
    }

    private static StackPanel Row(params Button[] buttons)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        foreach (var b in buttons)
        {
            (b.MinWidth, b.IsDefault, b.Padding) = (0, false, new Thickness(13, 6, 13, 7));
            row.Children.Add(b);
        }
        return row;
    }

    private static Border Card(UIElement content)
    {
        var card = new Border { Child = content, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(10), Padding = new Thickness(8) };
        card.SetResourceReference(Border.BackgroundProperty, "BgPrimary");
        card.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");
        return card;
    }

    /// <summary>Two cards with a border between them that can be moved.</summary>
    private static Grid Halves(UIElement left, UIElement right, double width)
    {
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(width), MinWidth = 260 });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { MinWidth = 360 });
        var (a, b) = (Card(left), Card(right));
        var splitter = new GridSplitter { Width = 8, HorizontalAlignment = HorizontalAlignment.Stretch };
        Grid.SetColumn(splitter, 1);
        Grid.SetColumn(b, 2);
        foreach (UIElement part in new UIElement[] { a, splitter, b }) grid.Children.Add(part);
        return grid;
    }

    /// <summary>Lets Git remember what it has looked at. It writes, so without trust it is simply left out.</summary>
    private async Task RefreshIndexAsync()
    {
        if (_state.Repository is not { } repository) return;
        try { await Task.Run(repository.Refresh); }
        catch (Exception ex) when (ex is GitException or IOException) { }
    }

    // ── Pages ──

    private void Open(Page page)
    {
        _page = page;
        _changesPage.Visibility = page == Page.Changes ? Visibility.Visible : Visibility.Collapsed;
        _historyPage.Visibility = page == Page.History ? Visibility.Visible : Visibility.Collapsed;
        _branchesPage.Visibility = page == Page.Branches ? Visibility.Visible : Visibility.Collapsed;
        for (int i = 0; i < _tabs.Length; i++) _tabs[i].Style = (Style)FindResource(i == (int)page ? "PrimaryButton" : "ActionButton");
        _hint.Text = page == Page.Changes ? $"M {T("changed|Git")}    N {T("new|Git")}    D {T("deleted|Git")}    R {T("renamed|Git")}    ! {T("conflict|Git")}" : "";
        if (page == Page.History && _commits.Items.Count == 0) _ = LoadHistoryAsync(false);
        if (page == Page.Branches) _ = LoadBranchesAsync();
        ShowTabs();
    }

    private void ShowTabs()
    {
        int count = _state.Status?.Changes.Count ?? 0;
        _tabs[0].Content = T("Changes|Git") + (count > 0 ? $" {count}" : "");
        _tabs[1].Content = T("History|Git");
        _tabs[2].Content = T("Branches|Git");
    }

    private string? _lastCommit, _lastBranch;

    private void OnState()
    {
        _badge.Show(_state);
        ShowTabs();
        var status = _state.Status;
        var (ahead, behind) = status?.Distance ?? (0, 0);
        bool hasServer = _state.Address.Kind != ServerKind.OnlyHere;
        _fetch.IsEnabled = hasServer;
        (_pull.IsEnabled, _pull.Content) = (hasServer && behind > 0, T("Pull|Git") + (behind > 0 ? $" {behind}" : ""));
        (_push.IsEnabled, _push.Content) = (hasServer && (ahead > 0 || status is { Upstream: null, Commit: not null, Branch: not null }), T("Push|Git") + (ahead > 0 ? $" {ahead}" : ""));
        var unfinished = _state.Place.Unfinished;
        string notice = _state.Problem?.Message is { Length: > 0 } words ? words : unfinished != null ? T("Something is unfinished here: {0}. Finish it in a terminal first.", GitService.NameOf(unfinished)) : "";
        _notice.Text = notice;
        _noticeBar.Visibility = notice.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (status == null) return;
        _ = ShowStatusAsync(status);
        if (_lastCommit == status.Commit && _lastBranch == status.Branch) return;
        bool isFirst = _lastCommit == null;
        (_lastCommit, _lastBranch) = (status.Commit, status.Branch);
        if (isFirst) return;
        _commits.Items.Clear();
        if (_page == Page.History) _ = LoadHistoryAsync(false);
        if (_page == Page.Branches) _ = LoadBranchesAsync();
    }

    private void OnKey(object sender, KeyEventArgs e)
    {
        var mods = Keyboard.Modifiers;
        if (e.Key == Key.Escape && mods == ModifierKeys.None) { e.Handled = true; Close(); }
        else if (e.Key == Key.Enter && mods == ModifierKeys.Control && _page == Page.Changes && _commit.IsEnabled) { e.Handled = true; _ = CommitAsync(false); }
        else if (e.Key == Key.F4 && mods == ModifierKeys.None && _page == Page.Changes) { e.Handled = true; EditFile(); }
        else if (e.Key == Key.Space && mods == ModifierKeys.None && _files.IsKeyboardFocusWithin) { e.Handled = true; ToggleSelected(); }
    }

    // ── A comparison ──

    /// <summary>The name of a file, how many lines came and went, and the lines themselves.</summary>
    private sealed class Comparison : DockPanel
    {
        private readonly TextBlock _name = Ui.Text("", size: 13.5, bold: true), _added = Ui.Text("", "AccentGreen", 13, true), _removed = Ui.Text("", "AccentRed", 13, true), _message = Ui.Note("");
        private readonly CodeView _view = new() { ShowsColors = EditorOptions.ShowsColors, TextSize = EditorOptions.TextSize };
        public readonly StackPanel Buttons = new() { Orientation = Orientation.Horizontal };
        private readonly Action _fitName;
        private int _load;

        public Comparison()
        {
            foreach (var t in new[] { _name, _added, _removed }) { t.VerticalAlignment = VerticalAlignment.Center; t.TextWrapping = TextWrapping.NoWrap; }
            _name.TextTrimming = TextTrimming.CharacterEllipsis;
            _added.Margin = _removed.Margin = new Thickness(12, 0, 0, 0);
            var top = new DockPanel { Margin = new Thickness(6, 2, 2, 8), Height = 32 };
            SetDock(Buttons, Dock.Right);
            top.Children.Add(Buttons);
            // The name gets shorter, the numbers stay right behind it
            var line = new Grid();
            var room = new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) };
            line.ColumnDefinitions.Add(room);
            foreach (var t in new[] { _added, _removed }) line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.0001, GridUnitType.Star) });
            foreach (var (t, column) in new[] { (_name, 0), (_added, 1), (_removed, 2) }) { Grid.SetColumn(t, column); line.Children.Add(t); }
            _fitName = () => { _name.Measure(new System.Windows.Size(double.PositiveInfinity, 40)); room.MaxWidth = _name.DesiredSize.Width + 1; };
            top.Children.Add(line);
            SetDock(top, Dock.Top);
            Children.Add(top);
            _message.Margin = new Thickness(8, 14, 8, 0);
            var body = new Grid();
            body.Children.Add(_view);
            body.Children.Add(_message);
            Children.Add(body);
            Clear("");
        }

        public void Clear(string message)
        {
            _load++;
            _name.Text = _added.Text = _removed.Text = "";
            Buttons.Visibility = _view.Visibility = Visibility.Collapsed;
            _message.Text = message;
        }

        public async Task ShowAsync(GitChange change, Func<GitDiff> read)
        {
            int load = ++_load;
            GitDiff? diff = null;
            string error = "";
            try { diff = await Task.Run(read); }
            catch (Exception ex) when (ex is GitException or IOException or UnauthorizedAccessException) { error = ex.Message; }
            if (load != _load) return;
            string file = change.Path.Substring(change.Path.LastIndexOf('/') + 1);
            _name.Text = change.From != null ? $"{change.From} → {change.Path}" : change.Path;
            _name.ToolTip = _name.Text;
            _fitName();
            int added = diff?.Lines.Count(l => l.Kind == LineKind.Added) ?? 0, removed = diff?.Lines.Count(l => l.Kind == LineKind.Removed) ?? 0;
            _added.Text = added > 0 ? "+" + added : "";
            _removed.Text = removed > 0 ? "−" + removed : "";
            Buttons.Visibility = Visibility.Visible;
            bool hasLines = diff is { Lines.Count: > 0, IsBinary: false };
            _view.Visibility = hasLines ? Visibility.Visible : Visibility.Collapsed;
            _message.Text = hasLines ? "" : diff == null ? error
                : diff.IsBinary ? T("This is not a text file.") + "\n" + T("Size before: {0}, now: {1}", FileEntryItem.FormatBytes(diff.Sizes?.Before ?? 0), FileEntryItem.FormatBytes(diff.Sizes?.After ?? 0))
                : change.IsFolder ? T("a repository of its own|Git") : T("There are no changed lines.");
            if (!hasLines) return;
            AutomationProperties.SetName(_view, file);
            _view.ShowDiff(diff!, Syntax.Detect(file, diff!.Lines[0].Text));
        }
    }

    // ── Changes ──

    private Grid _changesPage = null!;
    private readonly ListBox _files = GitRow.List(T("Changes|Git"));
    private readonly CheckBox _all = new() { Margin = new Thickness(12, 4, 0, 8) };
    private readonly Comparison _changesView = new();
    private readonly TextBox _message = new() { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 78, MaxLength = 20_000, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalContentAlignment = VerticalAlignment.Top, Padding = new Thickness(8, 6, 8, 6) };
    private readonly TextBlock _author = Ui.Note("");
    private Button _commit = null!, _commitAndSend = null!;
    private readonly Dictionary<string, bool> _decisions = new();
    private string? _wanted;
    private int _statusLoad;

    private void MakeChanges()
    {
        _files.SelectionMode = System.Windows.Controls.SelectionMode.Extended;
        _files.SelectionChanged += (_, _) => ShowSelected();
        _files.AddHandler(GitRow.ToggledEvent, new RoutedEventHandler((s, e) => { if (((FrameworkElement)e.OriginalSource).DataContext is GitChoice c) _decisions[c.Change.Path] = c.IsChosen; ShowChoice(); }));
        _files.MouseDoubleClick += (_, _) => EditFile();
        _all.Click += (_, _) => ChooseAll();
        _all.IsThreeState = false;

        AutomationProperties.SetName(_message, T("What have you changed?"));
        _message.Text = _state.Draft;
        var hint = Ui.Note(T("What have you changed?"));
        (hint.IsHitTestVisible, hint.Margin) = (false, new Thickness(11, 8, 0, 0));
        void ShowHint() => hint.Visibility = _message.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        ShowHint();
        _message.TextChanged += (_, _) => { _state.Draft = _message.Text; ShowHint(); ShowChoice(); };
        var box = new Grid { Margin = new Thickness(4, 8, 4, 0) };
        box.Children.Add(_message);
        box.Children.Add(hint);

        _author.Margin = new Thickness(6, 7, 6, 0);
        _commit = Ui.Button(this, "", () => _ = CommitAsync(false), main: true);
        _commit.ToolTip = MainWindow.ShowKeys("Ctrl+Enter");
        _commitAndSend = Ui.Button(this, T("Commit and Push"), () => _ = CommitAsync(true));
        var buttons = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1, Margin = new Thickness(0, 9, 0, 2) };
        foreach (var b in new[] { _commit, _commitAndSend })
        {
            (b.IsDefault, b.MinWidth, b.Margin, b.Padding) = (false, 0, new Thickness(4, 0, 4, 0), new Thickness(6, 7, 6, 8));
            buttons.Children.Add(b);
        }

        var left = new DockPanel();
        foreach (var (part, side) in new (UIElement, Dock)[] { (_all, Dock.Top), (buttons, Dock.Bottom), (_author, Dock.Bottom), (box, Dock.Bottom) }) { DockPanel.SetDock(part, side); left.Children.Add(part); }
        left.Children.Add(_files);

        var edit = Ui.Button(this, T("Edit") + " F4", EditFile);
        var restore = Ui.Button(this, T("Restore Last Version…"), async () => await GitService.RestoreAsync(this, _state, Selected));
        _changesView.Buttons.Children.Add(edit);
        _changesView.Buttons.Children.Add(restore);
        foreach (var b in new[] { edit, restore }) (b.MinWidth, b.Padding, b.Focusable) = (0, new Thickness(10, 4, 10, 5), false);
        _changesPage = Halves(left, _changesView, 370);
        ShowChoice();
    }

    private IEnumerable<GitChoice> Choices => _files.Items.Cast<GitChoice>();
    private List<GitChange> Selected => _files.SelectedItems.Cast<GitChoice>().Select(c => c.Change).ToList();

    private async Task ShowStatusAsync(GitStatus status)
    {
        if (_state.Repository is not { } repository) return;
        int load = ++_statusLoad;
        List<GitChoice> choices;
        string? author;
        try
        {
            (choices, author) = await Task.Run(() => (repository.WithNewFiles(status).Changes.Select(c => new GitChoice { Change = c, Doubt = repository.DoubtAbout(c) }).ToList(), repository.Author()));
        }
        catch (Exception ex) when (ex is GitException or IOException or UnauthorizedAccessException) { return; }
        if (load != _statusLoad) return;
        foreach (var c in choices) c.IsChosen = _decisions.TryGetValue(c.Change.Path, out bool decided) ? decided : c.Doubt == null;
        _author.Text = author != null ? T("As {0}. It stays on this computer until you push it.", author) : T("It stays on this computer until you push it.");

        var before = Choices.ToList();
        bool isSame = before.Count == choices.Count && before.Zip(choices, (a, b) => a.Change.Path == b.Change.Path && a.Change.Sign == b.Change.Sign && a.Change.IsPartlyPrepared == b.Change.IsPartlyPrepared).All(x => x);
        if (!isSame)
        {
            var selected = new HashSet<string>(Selected.Select(c => c.Path));
            int index = _files.SelectedIndex;
            _files.ItemsSource = choices;
            foreach (var c in choices.Where(c => selected.Contains(c.Change.Path))) _files.SelectedItems.Add(c);
            if (_files.SelectedItems.Count == 0 && choices.Count > 0) _files.SelectedIndex = Math.Max(0, Math.Min(index, choices.Count - 1));
        }
        if (_wanted != null) Select(_wanted);
        else if (isSame) ShowSelected(); // the lines may be others
        ShowChoice();
        if (choices.Count == 0) _changesView.Clear(T("Nothing has changed since the last commit."));
    }

    public void ShowChanges(string? path)
    {
        Open(Page.Changes);
        _wanted = path;
        if (path != null) Select(path);
        if (_files.Items.Count == 0) Dispatcher.BeginInvoke(new Action(() => _message.Focus()));
    }

    /// <summary>A file, or the first one in a folder.</summary>
    private void Select(string path)
    {
        var choice = Choices.FirstOrDefault(c => c.Change.Path.Equals(path, StringComparison.OrdinalIgnoreCase)) ?? Choices.FirstOrDefault(c => path.Length > 0 && c.Change.Path.StartsWith(path + "/", StringComparison.OrdinalIgnoreCase));
        if (choice == null)
        {
            if (_files.Items.Count > 0 && _state.Status != null) { _files.SelectedIndex = -1; _changesView.Clear(T("“{0}” has not changed since the last commit.", path)); _wanted = null; }
            return;
        }
        _wanted = null;
        _files.SelectedItem = choice;
        _files.ScrollIntoView(choice);
    }

    private void ShowSelected()
    {
        if (_files.SelectedItem is not GitChoice choice || _state.Repository is not { } repository) return;
        var change = choice.Change;
        ((Button)_changesView.Buttons.Children[1]).IsEnabled = Selected.Any(GitRepository.CanRestore);
        ((Button)_changesView.Buttons.Children[0]).IsEnabled = change.Sign != GitSign.Deleted && !change.IsFolder;
        _ = _changesView.ShowAsync(change, () => repository.Diff(change));
    }

    private void ShowChoice()
    {
        int all = _files.Items.Count, chosen = Choices.Count(c => c.IsChosen);
        _all.Content = T("Selected: {0} of {1}", chosen, all);
        _all.IsChecked = chosen == 0 ? false : chosen == all ? true : null;
        _commit.Content = chosen > 0 ? $"{T("Commit|Git")} ({chosen})" : T("Commit|Git");
        _commit.IsEnabled = chosen > 0 && _message.Text.Trim().Length > 0 && _state.Place.Unfinished == null;
        _commitAndSend.IsEnabled = _commit.IsEnabled && _state.Address.Kind != ServerKind.OnlyHere;
    }

    private void ChooseAll()
    {
        bool on = Choices.Any(c => !c.IsChosen);
        foreach (var c in Choices) _decisions[c.Change.Path] = c.IsChosen = on;
        Redraw();
    }

    private void ToggleSelected()
    {
        var selected = _files.SelectedItems.Cast<GitChoice>().ToList();
        bool on = selected.Any(c => !c.IsChosen);
        foreach (var c in selected) _decisions[c.Change.Path] = c.IsChosen = on;
        Redraw();
    }

    private void Redraw()
    {
        foreach (var c in Choices)
            if (_files.ItemContainerGenerator.ContainerFromItem(c) is ListBoxItem item) { item.GetBindingExpression(AutomationProperties.NameProperty)?.UpdateTarget(); Find(item)?.InvalidateVisual(); }
        ShowChoice();

        static GitRow? Find(DependencyObject d)
        {
            if (d is GitRow row) return row;
            for (int i = 0; i < VisualTreeHelper.GetChildrenCount(d); i++) if (Find(VisualTreeHelper.GetChild(d, i)) is { } found) return found;
            return null;
        }
    }

    private void EditFile()
    {
        if (_files.SelectedItem is not GitChoice { Change: { Sign: not GitSign.Deleted, IsFolder: false } change }) return;
        EditorService.OpenEditor(this, _state.Place.Full(change.Path));
        _state.Ask(now: true);
    }

    private async Task CommitAsync(bool send)
    {
        var chosen = Choices.Where(c => c.IsChosen).Select(c => c.Change).ToList();
        string message = _message.Text;
        IsEnabled = false;
        bool isDone;
        try { isDone = await GitService.CommitAsync(this, _state, message, chosen); }
        finally { IsEnabled = true; }
        if (!isDone) return;
        _message.Text = "";
        _decisions.Clear();
        _files.Focus();
        if (send) await GitService.PushAsync(this, _state);
    }

    // ── History ──

    private Grid _historyPage = null!;
    private readonly ListBox _commits = GitRow.List(T("History|Git")), _commitFiles = GitRow.List(T("Files|Git"));
    private readonly TextBlock _historyOf = Ui.Note("");
    private readonly TextBox _words = new() { IsReadOnly = true, TextWrapping = TextWrapping.Wrap, BorderThickness = new Thickness(0), MaxHeight = 110, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(6, 4, 6, 6) };
    private readonly Comparison _historyView = new();
    private Button _wholeHistory = null!;
    private string _historyPath = "";
    private bool _isHistoryOfFile, _isHistoryWhole, _isReadingHistory;
    private int _historyLoad, _commitLoad;

    private void MakeHistory()
    {
        _wholeHistory = Ui.Button(this, T("Whole Repository"), () => ShowHistory("", false));
        (_wholeHistory.MinWidth, _wholeHistory.Padding) = (0, new Thickness(10, 3, 10, 4));
        _historyOf.VerticalAlignment = VerticalAlignment.Center;
        _historyOf.TextWrapping = TextWrapping.NoWrap;
        _historyOf.TextTrimming = TextTrimming.CharacterEllipsis;
        var top = new DockPanel { Margin = new Thickness(6, 2, 2, 8), Height = 28 };
        DockPanel.SetDock(_wholeHistory, Dock.Right);
        top.Children.Add(_wholeHistory);
        top.Children.Add(_historyOf);
        var left = new DockPanel();
        DockPanel.SetDock(top, Dock.Top);
        left.Children.Add(top);
        left.Children.Add(_commits);
        _commits.SelectionChanged += (_, _) => _ = ShowCommitAsync();
        _commits.AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler((_, e) =>
        {
            if (e.ExtentHeight > 0 && e.VerticalOffset + e.ViewportHeight >= e.ExtentHeight - 20 && _commits.Items.Count > 0) _ = LoadHistoryAsync(true);
        }));

        _commitFiles.SelectionChanged += (_, _) =>
        {
            if (_commitFiles.SelectedItem is GitChange file && _commits.SelectedItem is GitCommit commit && _state.Repository is { } repository) _ = _historyView.ShowAsync(file, () => repository.DiffIn(commit, file));
        };
        _commitFiles.Height = 116;
        var right = new DockPanel();
        foreach (var part in new UIElement[] { _words, _commitFiles }) { DockPanel.SetDock(part, Dock.Top); right.Children.Add(part); }
        right.Children.Add(_historyView);
        _historyPage = Halves(left, right, 400);
    }

    public void ShowHistory(string path, bool isFile)
    {
        (_historyPath, _isHistoryOfFile) = (path, isFile);
        _historyOf.Text = path.Length == 0 ? T("Whole Repository") : path;
        _wholeHistory.Visibility = path.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        _commits.Items.Clear();
        Open(Page.History);
    }

    private async Task LoadHistoryAsync(bool more)
    {
        if (_state.Repository is not { } repository || more && (_isReadingHistory || _isHistoryWhole)) return;
        int load = ++_historyLoad;
        if (_historyOf.Text.Length == 0) (_historyOf.Text, _wholeHistory.Visibility) = (T("Whole Repository"), Visibility.Collapsed);
        _isReadingHistory = true;
        var (path, isFile, skip) = (_historyPath, _isHistoryOfFile, more ? _commits.Items.Count : 0);
        try
        {
            var commits = await Task.Run(() => repository.Log(path, isFile, skip));
            if (load != _historyLoad) return;
            if (!more) _commits.Items.Clear();
            foreach (var c in commits) _commits.Items.Add(c);
            _isHistoryWhole = commits.Count < GitRepository.Page;
            if (!more) _commits.SelectedIndex = commits.Count > 0 ? 0 : -1;
            if (_commits.Items.Count > 0) return;
            _words.Text = "";
            _commitFiles.ItemsSource = null;
            _historyView.Clear(T("There is no history yet."));
        }
        catch (GitException ex) when (ex.Reason != GitReason.NotTrusted) { _historyView.Clear(ex.Message); }
        catch (Exception ex) when (ex is GitException or IOException) { }
        finally { if (load == _historyLoad) _isReadingHistory = false; }
    }

    private async Task ShowCommitAsync()
    {
        if (_commits.SelectedItem is not GitCommit commit || _state.Repository is not { } repository) return;
        int load = ++_commitLoad;
        try
        {
            var (words, files) = await Task.Run(() => (repository.Message(commit), repository.FilesOf(commit)));
            if (load != _commitLoad) return;
            _words.Text = words;
            _commitFiles.ItemsSource = files;
            var file = files.FirstOrDefault(f => _isHistoryOfFile && f.Path == _historyPath) ?? files.FirstOrDefault(f => _historyPath.Length > 0 && f.Path.StartsWith(_historyPath + "/", StringComparison.Ordinal)) ?? files.FirstOrDefault();
            _commitFiles.SelectedItem = file;
            if (file == null) _historyView.Clear(T("There are no changed lines."));
            else _commitFiles.ScrollIntoView(file);
        }
        catch (Exception ex) when (ex is GitException or IOException) { if (load == _commitLoad) _historyView.Clear(ex.Message); }
    }

    // ── Branches ──

    private Border _branchesPage = null!;
    private readonly ListBox _branches = GitRow.List(T("Branches|Git"));
    private Button _switch = null!;

    private void MakeBranches()
    {
        _switch = Ui.Button(this, T("Change to This Branch"), () => _ = SwitchAsync(), main: true);
        _switch.IsDefault = false;
        var create = Ui.Button(this, T("New Branch…"), () => _ = GitService.CreateBranchAsync(this, _state));
        _branches.SelectionChanged += (_, _) => _switch.IsEnabled = _branches.SelectedItem is GitBranch { IsCurrent: false };
        _branches.MouseDoubleClick += (_, _) => _ = SwitchAsync();
        _branches.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; _ = SwitchAsync(); } };
        var bottom = Ui.Bottom(Ui.Note(T("Changes that are not in a commit go along, or Git refuses when they would be lost.")), create, _switch);
        bottom.Margin = new Thickness(6, 10, 4, 4);
        var all = new DockPanel();
        DockPanel.SetDock(bottom, Dock.Bottom);
        all.Children.Add(bottom);
        all.Children.Add(_branches);
        _branchesPage = Card(all);
    }

    public void ShowBranches() => Open(Page.Branches);

    private async Task LoadBranchesAsync()
    {
        if (_state.Repository is not { } repository) return;
        try
        {
            var branches = await Task.Run(repository.Branches);
            string? selected = (_branches.SelectedItem as GitBranch)?.Name;
            _branches.ItemsSource = branches;
            _branches.SelectedItem = branches.Find(b => b.Name == selected) ?? branches.Find(b => b.IsCurrent);
        }
        catch (Exception ex) when (ex is GitException or IOException) { }
    }

    private async Task SwitchAsync()
    {
        if (_branches.SelectedItem is GitBranch { IsCurrent: false } branch && await GitService.SwitchAsync(this, _state, branch)) await LoadBranchesAsync();
    }
}
