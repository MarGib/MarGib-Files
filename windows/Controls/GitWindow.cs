using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using ListBox = System.Windows.Controls.ListBox;
using MenuItem = System.Windows.Controls.MenuItem;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>A file with the numbers of its lines, and under them what has changed, in one column.</summary>
internal sealed class GitFileView : DockPanel
{
    private readonly TextBlock _name = Ui.Text("", size: 13.5, bold: true), _added = Ui.Text("", "AccentGreen", 13, true), _removed = Ui.Text("", "AccentRed", 13, true);
    private readonly DiffView _view = new();
    public readonly StackPanel Buttons = new() { Orientation = Orientation.Horizontal, Visibility = Visibility.Collapsed };

    public GitFileView(Window window)
    {
        var top = new DockPanel { Margin = new Thickness(8, 4, 2, 6), Height = 32 };
        SetDock(Buttons, Dock.Right);
        top.Children.Add(Buttons);
        top.Children.Add(Ui.NameAndNumbers(_name, _added, _removed));
        Add(window, T("Side by Side"), () => SideBySideWanted?.Invoke()).ToolTip = MainWindow.ShowKeys("Ctrl+E");
        SetDock(top, Dock.Top);
        Children.Add(top);
        Children.Add(_view);
        _view.Changed += () =>
        {
            _added.Text = _view.Added > 0 ? "+" + _view.Added : "";
            _removed.Text = _view.Removed > 0 ? "−" + _view.Removed : "";
        };
    }

    public event Action? SideBySideWanted;

    public Button Add(Window window, string title, Action action)
    {
        var b = Ui.Button(window, title, action);
        (b.MinWidth, b.Padding, b.Margin) = (0, new Thickness(10, 4, 10, 5), new Thickness(6, 0, 0, 0));
        Buttons.Children.Insert(0, b);
        return b;
    }

    public void Clear(string message)
    {
        _name.Text = "";
        Buttons.Visibility = Visibility.Collapsed;
        _view.Clear(message);
    }

    public async Task ShowAsync(GitChange file, Func<GitPair> read, Func<GitDiff> readLarge)
    {
        _name.Text = file.From != null ? $"{file.From} → {file.Path}" : file.Path;
        _name.ToolTip = _name.Text;
        Buttons.Visibility = Visibility.Visible;
        await _view.ShowAsync(file, read, readLarge);
    }

    public void FocusView() => _view.MoveFocus(new TraversalRequest(FocusNavigationDirection.First));
}

/// <summary>A repository in a window of its own: on the left its branches, in the middle the changes or the history, on the right what they are made of.</summary>
internal sealed class GitWindow : Window
{
    private enum Page { Changes, History }

    private const double NarrowWidth = 1100, StackedWidth = 1000;

    private readonly GitState _state;
    private readonly GitBadge _badge = new() { IsActive = true, Margin = new Thickness(12, 0, 0, 0) };
    private readonly Button _record, _fetch, _pull, _push, _toChanges, _toHistory;
    private readonly TextBlock _notice = Ui.Text("", size: 12.5), _repository = Ui.Text("", size: 16, bold: true);
    private readonly Border _noticeBar;
    private readonly GitBranchList _branches;
    private readonly GitHistoryView _history;
    private readonly Border _leftCard, _middleCard, _rightCard;
    private readonly Grid _body = new() { Margin = new Thickness(16, 0, 16, 16) };
    private readonly GridSplitter _leftSplitter = new() { Width = 8, HorizontalAlignment = HorizontalAlignment.Stretch }, _middleSplitter = new() { Width = 8, HorizontalAlignment = HorizontalAlignment.Stretch };
    private Page _page;
    private bool _isLeftOpen;

    public GitWindow(Window owner, GitState state)
    {
        _state = state;
        Owner = owner;
        Title = $"{state.Name} — Git";
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var area = SystemParameters.WorkArea;
        (MinWidth, MinHeight) = (900, 560);
        (Width, Height) = (Math.Min(GitOptions.WindowWidth, area.Width), Math.Min(GitOptions.WindowHeight, area.Height));
        FontFamily = new System.Windows.Media.FontFamily("Segoe UI");
        SetResourceReference(BackgroundProperty, "BgCard");
        SetResourceReference(ForegroundProperty, "TextPrimary");
        ThemeService.UseDialogColors(this);
        EditorService.LoadLanguages();

        // ── The top row: the repository, and what can be done with the server ──

        _repository.Text = state.Name;
        (_repository.TextWrapping, _repository.TextTrimming, _repository.MaxWidth, _repository.VerticalAlignment) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, 240, VerticalAlignment.Center);
        var left = new StackPanel { Orientation = Orientation.Horizontal };
        left.Children.Add(_repository);
        left.Children.Add(_badge);
        _badge.Click += (_, _) => { if (IsNarrow) OpenLeft(!_isLeftOpen); else GitMenu.Show(this, _state, _badge); };
        _record = Ui.Button(this, "", () => Open(Page.Changes));
        _fetch = Ui.Button(this, "", async () => await GitService.FetchAsync(this, _state));
        _pull = Ui.Button(this, "", async () => await GitService.PullAsync(this, _state));
        _push = Ui.Button(this, "", async () => await GitService.PushAsync(this, _state));
        var right = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
        foreach (var b in new[] { _record, _fetch, _pull, _push })
        {
            (b.MinWidth, b.IsDefault, b.Padding) = (0, false, new Thickness(13, 6, 13, 7));
            right.Children.Add(b);
        }
        var top = new DockPanel { Margin = new Thickness(16, 12, 16, 10), Height = 34 };
        DockPanel.SetDock(right, Dock.Right);
        top.Children.Add(right);
        top.Children.Add(left);
        void FitBadge()
        {
            double room = top.ActualWidth - right.ActualWidth - _repository.ActualWidth - 30;
            int level = 0;
            while (level < GitBadge.Levels - 1 && _badge.WidthAt(level) > room) level++;
            _badge.Level = level;
        }
        top.SizeChanged += (_, _) => FitBadge();
        right.SizeChanged += (_, _) => FitBadge();

        _noticeBar = new Border { Child = _notice, Padding = new Thickness(14, 7, 14, 8), Margin = new Thickness(16, 0, 16, 8), CornerRadius = new CornerRadius(7), Visibility = Visibility.Collapsed };
        _noticeBar.SetResourceReference(Border.BackgroundProperty, "CmpDiffBg");

        // ── The left column ──

        _branches = new GitBranchList(this, state);
        _branches.HistoryWanted += (reference, email) =>
        {
            Open(Page.History, false);
            _history!.Show(new GitLogScope { Reference = reference?.Full, Email = email }, reference?.Commit);
        };
        _branches.SwitchWanted += async branch => { if (!branch.IsCurrent) await GitService.SwitchAsync(this, _state, branch); };
        _branches.Menu = BranchMenu;
        _toChanges = Ui.NavigationRow(this, () => Open(Page.Changes));
        _toHistory = Ui.NavigationRow(this, () => Open(Page.History));
        _toChanges.ToolTip = MainWindow.ShowKeys("Ctrl+1");
        _toHistory.ToolTip = MainWindow.ShowKeys("Ctrl+2");
        var line = new Border { Height = 1, Margin = new Thickness(0, 8, 0, 9) };
        line.SetResourceReference(Border.BackgroundProperty, "BorderSubtle");
        var column = new DockPanel();
        foreach (UIElement part in new UIElement[] { _toChanges, _toHistory, line }) { DockPanel.SetDock(part, Dock.Top); column.Children.Add(part); }
        column.Children.Add(_branches);
        _leftCard = Ui.Card(column);

        // ── The middle and the right ──

        _history = new GitHistoryView(this, state);
        _history.ChangesWanted += () => Open(Page.Changes);
        _changesView = new GitFileView(this);
        MakeChanges();
        var middle = new Grid();
        middle.Children.Add(_changesList);
        middle.Children.Add(_history.List);
        var parts = new Grid();
        parts.Children.Add(_changesView);
        parts.Children.Add(_history.Details);
        (_middleCard, _rightCard) = (Ui.Card(middle), Ui.Card(parts));
        for (int i = 0; i < 5; i++) _body.ColumnDefinitions.Add(new ColumnDefinition());
        for (int i = 0; i < 3; i++) _body.RowDefinitions.Add(new RowDefinition());
        foreach (UIElement part in new UIElement[] { _middleCard, _middleSplitter, _rightCard, _leftSplitter, _leftCard }) _body.Children.Add(part);
        foreach (var splitter in new[] { _leftSplitter, _middleSplitter }) splitter.DragCompleted += (_, _) => KeepWidths();

        var root = new DockPanel();
        foreach (var part in new UIElement[] { top, _noticeBar }) { DockPanel.SetDock(part, Dock.Top); root.Children.Add(part); }
        root.Children.Add(_body);
        Content = root;

        PreviewKeyDown += OnKey;
        PreviewMouseDown += (_, e) => { if (_isLeftOpen && !_leftCard.IsMouseOver && !_badge.IsMouseOver) OpenLeft(false); };
        SizeChanged += (_, e) => { if (_isStacked != Width < StackedWidth || _isNarrow != IsNarrow || e.PreviousSize.Width == 0) Fit(); };
        _state.Use();
        _state.Changed += OnState;
        _state.Changed += FitBadge;
        Activated += (_, _) => _state.Ask();
        Closed += (_, _) =>
        {
            _state.Changed -= OnState;
            _state.Changed -= FitBadge;
            _state.Release();
            _history.Close();
            if (WindowState != WindowState.Normal) return;
            (GitOptions.WindowWidth, GitOptions.WindowHeight) = (ActualWidth, ActualHeight);
            GitOptions.Tell();
        };
        Open(Page.Changes);
        OnState();
        _ = RefreshIndexAsync();
    }

    /// <summary>Lets Git remember what it has looked at. It writes, so without trust it is simply left out.</summary>
    private async Task RefreshIndexAsync()
    {
        if (_state.Repository is not { } repository) return;
        try { await Task.Run(repository.Refresh); }
        catch (Exception ex) when (ex is GitException or IOException) { }
    }

    // ── The place of the parts ──

    private bool _isStacked, _isNarrow;
    private bool IsNarrow => (ActualWidth > 0 ? ActualWidth : Width) < NarrowWidth;

    /// <summary>
    /// Under 1100 points the left column waits behind the branch at the top, and under 1000 the right part goes below the list.
    /// </summary>
    private void Fit()
    {
        double width = ActualWidth > 0 ? ActualWidth : Width;
        (_isNarrow, _isStacked) = (width < NarrowWidth, width < StackedWidth);
        if (!_isNarrow) _isLeftOpen = false;
        bool isHistory = _page == Page.History;
        void Column(int at, double size, double least = 0, bool isStar = false) => (_body.ColumnDefinitions[at].Width, _body.ColumnDefinitions[at].MinWidth) = (isStar ? new GridLength(size, GridUnitType.Star) : new GridLength(size), least);
        Column(0, _isNarrow ? 0 : GitOptions.LeftWidth, _isNarrow ? 0 : 170);
        Column(1, _isNarrow ? 0 : 8);
        if (_isStacked) { Column(2, 1, 0, true); Column(3, 0); Column(4, 0); }
        else if (isHistory) { Column(2, 1, 340, true); Column(3, 8); Column(4, GitOptions.DetailsWidth, 280); }
        else { Column(2, GitOptions.FilesWidth, 280); Column(3, 8); Column(4, 1, 320, true); }
        _body.RowDefinitions[0].Height = new GridLength(_isStacked && !isHistory ? 1.1 : 1, GridUnitType.Star);
        _body.RowDefinitions[1].Height = new GridLength(_isStacked ? 8 : 0);
        _body.RowDefinitions[2].Height = new GridLength(_isStacked ? 1 : 0, GridUnitType.Star);
        Grid.SetColumn(_middleCard, 2);
        Grid.SetColumn(_middleSplitter, 3);
        Grid.SetColumn(_rightCard, _isStacked ? 2 : 4);
        Grid.SetRow(_rightCard, _isStacked ? 2 : 0);
        _middleSplitter.Visibility = _isStacked ? Visibility.Collapsed : Visibility.Visible;
        _leftSplitter.Visibility = _isNarrow ? Visibility.Collapsed : Visibility.Visible;
        Grid.SetColumn(_leftSplitter, 1);
        // Opened in a narrow window the left column lies over the others
        Grid.SetColumnSpan(_leftCard, _isNarrow ? 5 : 1);
        Grid.SetRowSpan(_leftCard, 3);
        (_leftCard.HorizontalAlignment, _leftCard.Width) = _isNarrow ? (HorizontalAlignment.Left, 250) : (HorizontalAlignment.Stretch, double.NaN);
        _leftCard.Visibility = !_isNarrow || _isLeftOpen ? Visibility.Visible : Visibility.Collapsed;
        _history.ShowsPeople = !_isNarrow;
        // Parts that lie one under another are low, so what they hold stands side by side
        _history.IsLow = _isStacked;
        DockPanel.SetDock(_words, _isStacked ? Dock.Right : Dock.Bottom);
        (_words.Width, _words.Margin) = _isStacked ? (400, new Thickness(12, 0, 0, 0)) : (double.NaN, new Thickness(0));
        ShowButtons();
    }

    private void KeepWidths()
    {
        if (!_isNarrow) GitOptions.LeftWidth = _body.ColumnDefinitions[0].ActualWidth;
        if (!_isStacked && _page == Page.History) GitOptions.DetailsWidth = _body.ColumnDefinitions[4].ActualWidth;
        if (!_isStacked && _page == Page.Changes) GitOptions.FilesWidth = _body.ColumnDefinitions[2].ActualWidth;
        GitOptions.Tell();
    }

    private void OpenLeft(bool on)
    {
        _isLeftOpen = on && _isNarrow;
        _leftCard.Visibility = !_isNarrow || _isLeftOpen ? Visibility.Visible : Visibility.Collapsed;
    }

    private void Open(Page page, bool loads = true)
    {
        _page = page;
        bool isHistory = page == Page.History;
        (_changesList.Visibility, _changesView.Visibility) = isHistory ? (Visibility.Collapsed, Visibility.Collapsed) : (Visibility.Visible, Visibility.Visible);
        (_history.List.Visibility, _history.Details.Visibility) = isHistory ? (Visibility.Visible, Visibility.Visible) : (Visibility.Collapsed, Visibility.Collapsed);
        OpenLeft(false);
        Fit();
        if (isHistory && loads && !_isHistoryRead) _history.Show(new GitLogScope());
        if (isHistory) _isHistoryRead = true;
    }

    private bool _isHistoryRead;

    // ── The state of the repository ──

    private void ShowButtons()
    {
        var status = _state.Status;
        int count = status?.Changes.Count ?? 0;
        var (ahead, behind) = status?.Distance ?? (0, 0);
        bool hasServer = _state.Address.Kind != ServerKind.OnlyHere, isNew = status != null && GitAdvisor.IsNewBranch(status);
        var advice = GitAdvisor.For(status, _state.Place.Unfinished, hasServer);
        static string With(string title, int number) => number > 0 ? $"{title} {number}" : title;

        _record.Content = advice switch { GitAdvice.Resolve => T("Resolve Conflict"), GitAdvice.Finish => T("Finish…"), _ => With(T("Commit|Git"), count) };
        _record.IsEnabled = advice is GitAdvice.Resolve or GitAdvice.Finish || count > 0;
        // Among the changes the button stands under the words about them
        _record.Visibility = _page == Page.Changes ? Visibility.Collapsed : Visibility.Visible;
        _fetch.Content = T(_isNarrow ? "Check|Git" : "Check the Server");
        _fetch.IsEnabled = hasServer;
        _fetch.ToolTip = GitBadge.LastFetch(_state);
        (_pull.IsEnabled, _pull.Content) = (hasServer && behind > 0, With(T("Pull|Git"), behind));
        (_push.IsEnabled, _push.Content) = (hasServer && (ahead > 0 || isNew), isNew && !_isNarrow ? T("Push Branch") : With(T("Push|Git"), ahead));
        _push.ToolTip = hasServer && status?.Branch != null ? $"{GitBadge.PlaceOf(_state.Address)}, {status.Branch}" : null;
        foreach (var (button, isMain) in new[] { (_record, advice is GitAdvice.Resolve or GitAdvice.Finish or GitAdvice.Commit), (_pull, advice == GitAdvice.Pull), (_push, advice is GitAdvice.Push or GitAdvice.PushBranch) })
            button.Style = (Style)FindResource(isMain ? "PrimaryButton" : "ActionButton");

        Ui.FillNavigation(_toChanges, "\uE7C3", T("Changes|Git"), count > 0 ? count.ToString() : "", _page == Page.Changes);
        Ui.FillNavigation(_toHistory, "\uE81C", T("History|Git"), "", _page == Page.History);
    }

    private string _known = "";

    private void OnState()
    {
        _badge.Show(_state);
        ShowButtons();
        var unfinished = _state.Place.Unfinished;
        string notice = _state.Problem != null ? GitService.TextOf(_state, _state.Problem) : unfinished != null ? T("Something is unfinished here: {0}. Finish it in a terminal first.", GitService.NameOf(unfinished)) : "";
        _notice.Text = notice;
        _noticeBar.Visibility = notice.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (_state.Status is not { } status) return;
        _history.ShowUncommitted();
        _ = ShowStatusAsync(status);
        _ = LoadReferencesAsync();
    }

    private int _referenceLoad;

    /// <summary>Branches and tags are asked for after every sign of a change; what hangs on them is read again only when they are others.</summary>
    private async Task LoadReferencesAsync()
    {
        if (_state.Repository is not { } repository) return;
        int load = ++_referenceLoad;
        try
        {
            var (references, unsent, author) = await Task.Run(() => (repository.References(), repository.Unsent(), repository.Author()));
            if (load != _referenceLoad) return;
            string known = string.Join("\n", references.All.Select(r => r.Full + r.Commit + r.IsCurrent + r.Upstream + r.Ahead + "," + r.Behind)) + "\n" + _state.Status?.Commit;
            if (known == _known) return;
            bool isFirst = _known.Length == 0;
            _known = known;
            _branches.Show(references, author == null ? null : new GitPerson("", author.Substring(author.LastIndexOf('<') + 1)).Email);
            _history.SetReferences(references, unsent);
            if (_isHistoryRead && !isFirst) _history.Reload();
            else if (_isHistoryRead) Ui.Redraw(_history.List);
        }
        catch (Exception ex) when (ex is GitException or IOException) { } // the state tells it already
    }

    private IEnumerable<object> BranchMenu(GitReference reference)
    {
        MenuItem Item(string title, Action action, bool isOn = true)
        {
            var item = new MenuItem { Header = title.Replace("_", "__"), IsEnabled = isOn };
            item.Click += (_, _) => action();
            return item;
        }
        void ShowHistory()
        {
            Open(Page.History, false);
            _history.Show(new GitLogScope { Reference = reference.Full }, reference.Commit);
        }
        if (reference.Kind == GitReferenceKind.Tag)
        {
            yield return Item(T("Show in History"), () =>
            {
                Open(Page.History, false);
                _history.Show(new GitLogScope(), reference.Commit);
            });
            yield return Item(T("Compare with Files on the Disk"), () => DiffWindow.Open(_state, GitVersion.Of(reference), GitVersion.Disk));
            yield return Item(T("Copy Name"), () => GitService.CopyText(reference.Name));
            yield break;
        }
        yield return Item(T("Change to This Branch"), () => _ = GitService.SwitchAsync(this, _state, reference), !reference.IsCurrent);
        yield return Item(T("Show History"), ShowHistory);
        yield return Item(T("Compare with the Main Branch"), () => _ = GitService.CompareWithMainAsync(this, _state, _branches.References, reference));
        yield return Item(T("New Branch from Here…"), () => _ = GitService.CreateBranchAsync(this, _state, reference.Commit));
        yield return new Separator();
        yield return Item(T("Copy Name"), () => GitService.CopyText(reference.Name));
        string there = reference.Kind == GitReferenceKind.Remote ? reference.Name : _branches.References.All.Find(r => r.Full == reference.Upstream)?.Name ?? "";
        if (_state.Address.Kind == ServerKind.GitHub) yield return Item(T("Open on GitHub"), () => GitService.OpenPage(_state.Address.BranchPage(there)!), there.Length > 0);
    }

    // ── Keys ──

    private void OnKey(object sender, KeyEventArgs e)
    {
        var mods = Keyboard.Modifiers;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        switch (key)
        {
            case Key.Escape when mods == ModifierKeys.None:
                if (Mouse.Captured is System.Windows.Controls.ComboBox) return;
                if (_isLeftOpen && !_branches.ClearSearch()) OpenLeft(false);
                else if (!(_page == Page.History && _history.ClearSearch()) && !_branches.ClearSearch()) Close();
                break;
            case Key.W when mods == ModifierKeys.Control: Close(); break;
            case Key.D1 or Key.NumPad1 when mods == ModifierKeys.Control: Open(Page.Changes); Ui.FocusRow(_files); break;
            case Key.D2 or Key.NumPad2 when mods == ModifierKeys.Control: Open(Page.History); _history.FocusList(); break;
            case Key.F when mods == ModifierKeys.Control: Open(Page.History); _history.FocusSearch(); break;
            case Key.F when mods == (ModifierKeys.Control | ModifierKeys.Shift): OpenLeft(true); _branches.FocusSearch(); break;
            case Key.E when mods == ModifierKeys.Control: if (_page == Page.History) _history.OpenDiff(); else OpenDiff(); break;
            case Key.F5: _known = ""; _state.Ask(now: true); if (_isHistoryRead) _history.Reload(); break;
            case Key.F6: NextPart(mods == ModifierKeys.Shift); break;
            case Key.Enter when mods == ModifierKeys.Control && _page == Page.Changes: if (_commit.IsEnabled) _ = CommitAsync(false); break;
            case Key.F4 when mods == ModifierKeys.None && _page == Page.Changes: EditFile(); break;
            case Key.Space when mods == ModifierKeys.None && _files.IsKeyboardFocusWithin: ToggleSelected(); break;
            default: return;
        }
        e.Handled = true;
    }

    private void NextPart(bool isBack)
    {
        var middle = _page == Page.History ? (UIElement)_history.List : _changesList;
        var parts = new List<(UIElement Part, Action Focus)>
        {
            (_leftCard, () => { OpenLeft(true); if (_branches.Rows.Items.Count > 0) { if (_branches.Rows.SelectedItem == null) _branches.Rows.SelectedIndex = Math.Min(1, _branches.Rows.Items.Count - 1); Ui.FocusRow(_branches.Rows); } else _branches.FocusSearch(); }),
            (middle, () => { if (_page == Page.History) _history.FocusList(); else if (_files.Items.Count > 0) Ui.FocusRow(_files); else _message.Focus(); }),
            (_rightCard, () => { if (_page == Page.History) _history.Files.FocusView(); else _changesView.FocusView(); })
        };
        int now = parts.FindIndex(p => p.Part.IsKeyboardFocusWithin);
        if (now == 0) OpenLeft(false);
        parts[((now < 0 ? isBack ? 0 : -1 : now) + (isBack ? parts.Count - 1 : 1)) % parts.Count].Focus();
    }

    // ── Changes ──

    private readonly DockPanel _changesList = new();
    private readonly GitFileView _changesView;
    private readonly ListBox _files = GitRow.List(T("Changes|Git"));
    private readonly CheckBox _all = new() { Margin = new Thickness(8, 4, 0, 8) };
    private readonly TextBox _message = new() { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 78, MaxLength = 20_000, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalContentAlignment = VerticalAlignment.Top, Padding = new Thickness(8, 6, 8, 6) };
    private readonly TextBlock _author = Ui.Note("");
    private readonly StackPanel _words = new();
    private Button _commit = null!, _commitAndSend = null!, _edit = null!, _restore = null!;
    private readonly Dictionary<string, bool> _decisions = new();
    private string? _wanted;
    private int _statusLoad;

    private void MakeChanges()
    {
        _files.SelectionMode = System.Windows.Controls.SelectionMode.Extended;
        _files.SelectionChanged += (_, _) => ShowSelected();
        _files.AddHandler(GitRow.ToggledEvent, new RoutedEventHandler((s, e) => { if (((FrameworkElement)e.OriginalSource).DataContext is GitChoice c) _decisions[c.Change.Path] = c.IsChosen; ShowChoice(); }));
        _files.MouseDoubleClick += (_, e) => { if (Ui.RowAt(e) != null) OpenDiff(); };
        _files.Margin = new Thickness(-4, 0, -4, 0);
        _all.Click += (_, _) => ChooseAll();
        _all.IsThreeState = false;

        AutomationProperties.SetName(_message, T("What have you changed?"));
        _message.Text = _state.Draft;
        _message.TextChanged += (_, _) => { _state.Draft = _message.Text; ShowChoice(); };
        var box = Ui.Hinted(_message, T("What have you changed?"));
        box.Margin = new Thickness(4, 8, 4, 0);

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
        foreach (UIElement part in new UIElement[] { box, buttons, _author }) _words.Children.Add(part);
        DockPanel.SetDock(_all, Dock.Top);
        _changesList.Children.Add(_words);
        _changesList.Children.Add(_all);
        _changesList.Children.Add(_files);

        _restore = _changesView.Add(this, T("Restore…"), async () => await GitService.RestoreAsync(this, _state, Selected));
        _edit = _changesView.Add(this, T("Edit") + "  F4", EditFile);
        _changesView.SideBySideWanted += OpenDiff;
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
        _restore.IsEnabled = Selected.Any(GitRepository.CanRestore);
        _edit.IsEnabled = change.Sign != GitSign.Deleted && !change.IsFolder;
        _ = _changesView.ShowAsync(change, () => repository.Read("HEAD", null, change), () => repository.Diff(repository.Last(), null, change));
    }

    private void OpenDiff()
    {
        if (_files.SelectedItem is not GitChoice choice || _state.Repository is null) return;
        var some = Selected.Count > 1 ? Selected.Select(c => c.Path).ToList() : null;
        GitService.CompareWithLast(_state, "", some, choice.Change.Path);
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
        Ui.Redraw(_files);
        ShowChoice();
    }

    private void ToggleSelected()
    {
        var selected = _files.SelectedItems.Cast<GitChoice>().ToList();
        bool on = selected.Any(c => !c.IsChosen);
        foreach (var c in selected) _decisions[c.Change.Path] = c.IsChosen = on;
        Ui.Redraw(_files);
        ShowChoice();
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
        // Two steps: when sending fails, the commit stays and the message says so
        if (send) await GitService.PushAsync(this, _state, isAfterCommit: true);
    }

    // ── What the main window asks for ──

    public void ShowHistory(string path, bool isFile)
    {
        Open(Page.History, false);
        _history.Show(new GitLogScope { Path = path, IsFile = isFile });
    }

    public void ShowBranches()
    {
        OpenLeft(true);
        _branches.FocusSearch();
    }
}
