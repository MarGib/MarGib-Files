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
    public readonly DiffView View = new();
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
        Children.Add(View);
        View.Changed += () =>
        {
            _added.Text = View.Added > 0 ? "+" + View.Added : "";
            _removed.Text = View.Removed > 0 ? "−" + View.Removed : "";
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
        View.Clear(message);
    }

    public async Task ShowAsync(GitChange file, Func<GitPair> read, Func<GitDiff> readLarge)
    {
        _name.Text = file.From != null ? $"{file.From} → {file.Path}" : file.Path;
        _name.ToolTip = _name.Text;
        Buttons.Visibility = Visibility.Visible;
        await View.ShowAsync(file, read, readLarge);
    }

    public void FocusView() => View.MoveFocus(new TraversalRequest(FocusNavigationDirection.First));
}

/// <summary>A repository in a window of its own: on the left its branches, in the middle the changes or the history, on the right what they are made of.</summary>
internal sealed partial class GitWindow : Window
{
    private enum Page { Changes, History, Shelf, Conflicts }

    private const double NarrowWidth = 1100;

    private readonly GitState _state;
    private readonly GitBadge _badge = new() { IsActive = true, Margin = new Thickness(12, 0, 0, 0) };
    private readonly Button _record, _fetch, _pull, _push, _toChanges, _toHistory, _toShelf;
    private readonly TextBlock _notice = Ui.Text("", size: 12.5), _repository = Ui.Text("", size: 16, bold: true);
    private readonly Border _noticeBar;
    private readonly GitBranchList _branches;
    private readonly GitHistoryView _history;
    private readonly GitShelfView _shelf;
    private readonly GitConflictView _conflicts;
    private readonly Border _leftCard, _middleCard, _rightCard;
    private readonly Grid _body = new() { Margin = new Thickness(16, 0, 16, 10) };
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
        SetResourceReference(FontFamilyProperty, "TextFont");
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
        _badge.Click += (_, _) => { if (IsNarrow) OpenLeft(!_isLeftOpen); else GitMenu.Show(this, _state, _badge, UndoItem()); };
        _record = Ui.Button(this, "", GoOn);
        _fetch = Ui.Button(this, "", async () => await GitService.FetchAsync(this, _state));
        _pull = Ui.Button(this, "", async () => { if (await GitService.PullAsync(this, _state)) SayDone(T("The changes from the server are here.")); });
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
        _toShelf = Ui.NavigationRow(this, () => Open(Page.Shelf));
        _toShelf.ToolTip = MainWindow.ShowKeys("Ctrl+3");
        var line = new Border { Height = 1, Margin = new Thickness(0, 8, 0, 9) };
        line.SetResourceReference(Border.BackgroundProperty, "BorderSubtle");
        var column = new DockPanel();
        foreach (UIElement part in new UIElement[] { _toChanges, _toHistory, _toShelf, line }) { DockPanel.SetDock(part, Dock.Top); column.Children.Add(part); }
        column.Children.Add(_branches);
        _leftCard = Ui.Card(column);

        // ── The middle and the right ──

        _history = new GitHistoryView(this, state);
        _history.ChangesWanted += () => Open(Page.Changes);
        _changesView = new GitFileView(this);
        _shelf = new GitShelfView(this, state);
        _conflicts = new GitConflictView(this, state);
        _conflicts.Ended += () => { if (_page == Page.Conflicts) Open(Page.Changes); };
        _conflicts.Changed += ShowButtons;
        _conflicts.Root.Margin = _body.Margin;
        _shelf.Restored += () => { Open(Page.Changes); Say(T("The changes are back.")); };
        _shelf.Deleted += () => SayDone(T("Changes put aside were deleted."));
        MakeChanges();
        var middle = new Grid();
        middle.Children.Add(_changesList);
        middle.Children.Add(_history.List);
        middle.Children.Add(_shelf.List);
        var parts = new Grid();
        parts.Children.Add(_changesView);
        parts.Children.Add(_history.Details);
        parts.Children.Add(_shelf.Details);
        MakeNote();
        (_middleCard, _rightCard) = (Ui.Card(middle), Ui.Card(parts));
        for (int i = 0; i < 5; i++) _body.ColumnDefinitions.Add(new ColumnDefinition());
        foreach (var (part, at) in new (UIElement, int)[] { (_middleCard, 2), (_middleSplitter, 3), (_rightCard, 4), (_leftSplitter, 1), (_leftCard, 0) }) { Grid.SetColumn(part, at); _body.Children.Add(part); }
        foreach (var splitter in new[] { _leftSplitter, _middleSplitter }) splitter.DragCompleted += (_, _) => KeepWidths();

        var root = new DockPanel();
        foreach (var part in new UIElement[] { top, _noticeBar, _conflicts.Strip }) { DockPanel.SetDock(part, Dock.Top); root.Children.Add(part); }
        var pages = new Grid();
        foreach (UIElement part in new UIElement[] { _body, _conflicts.Root, _note }) pages.Children.Add(part);
        root.Children.Add(pages);
        Content = MakeLine(root);

        PreviewKeyDown += OnKey;
        PreviewMouseDown += (_, e) => { if (_isLeftOpen && !_leftCard.IsMouseOver && !_badge.IsMouseOver) OpenLeft(false); };
        SizeChanged += (_, e) => { if (_isNarrow || _isNarrow != IsNarrow || e.PreviousSize.Width == 0) Fit(); };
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

    private bool _isNarrow;
    private bool IsNarrow => (ActualWidth > 0 ? ActualWidth : Width) < NarrowWidth;

    /// <summary>Under 1100 points the left column waits behind the branch at the top. The right one always stands beside the list.</summary>
    private void Fit()
    {
        double width = ActualWidth > 0 ? ActualWidth : Width;
        _isNarrow = width < NarrowWidth;
        if (!_isNarrow) _isLeftOpen = false;
        void Column(int at, double size, double least = 0, bool isStar = false) => (_body.ColumnDefinitions[at].Width, _body.ColumnDefinitions[at].MinWidth) = (isStar ? new GridLength(size, GridUnitType.Star) : new GridLength(size), least);
        Column(0, _isNarrow ? 0 : GitOptions.LeftWidth, _isNarrow ? 0 : 170);
        Column(1, _isNarrow ? 0 : 8);
        Column(3, 8);
        if (_page == Page.History) { Column(2, 1, 340, true); Column(4, Math.Min(GitOptions.DetailsWidth, width * 0.48), 280); }
        else { Column(2, Math.Min(GitOptions.FilesWidth, width * 0.5), 280); Column(4, 1, 320, true); }
        _leftSplitter.Visibility = _isNarrow ? Visibility.Collapsed : Visibility.Visible;
        // Opened in a narrow window the left column lies over the others
        Grid.SetColumnSpan(_leftCard, _isNarrow ? 5 : 1);
        (_leftCard.HorizontalAlignment, _leftCard.Width) = _isNarrow ? (HorizontalAlignment.Left, 250) : (HorizontalAlignment.Stretch, double.NaN);
        _leftCard.Visibility = !_isNarrow || _isLeftOpen ? Visibility.Visible : Visibility.Collapsed;
        ShowButtons();
    }

    private void KeepWidths()
    {
        if (!_isNarrow) GitOptions.LeftWidth = _body.ColumnDefinitions[0].ActualWidth;
        if (_page == Page.History) GitOptions.DetailsWidth = _body.ColumnDefinitions[4].ActualWidth; else GitOptions.FilesWidth = _body.ColumnDefinitions[2].ActualWidth;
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
        foreach (var (list, details, own) in new (UIElement, UIElement, Page)[] { (_changesList, _changesView, Page.Changes), (_history.List, _history.Details, Page.History), (_shelf.List, _shelf.Details, Page.Shelf) })
            list.Visibility = details.Visibility = own == page ? Visibility.Visible : Visibility.Collapsed;
        bool isSolving = page == Page.Conflicts;
        (_body.Visibility, _conflicts.Root.Visibility) = isSolving ? (Visibility.Collapsed, Visibility.Visible) : (Visibility.Visible, Visibility.Collapsed);
        // Not over the button for the next file
        _note.Margin = new Thickness(12, 12, 28, isSolving ? 84 : 28);
        OpenLeft(false);
        Fit();
        if (isHistory && loads && !_isHistoryRead) _history.Show(new GitLogScope());
        if (isHistory) _isHistoryRead = true;
        if (_isBehind && !isSolving) ShowPages();
    }

    private bool _isHistoryRead;

    /// <summary>The button for the next step of the work on this computer.</summary>
    private void GoOn()
    {
        var advice = GitAdvisor.For(_state.Status, _state.Place.Unfinished, false);
        if (_conflicts.IsReady) _ = _conflicts.FinishAsync();
        else if (advice is GitAdvice.Resolve or GitAdvice.Finish || _page == Page.Conflicts) ShowConflicts();
        else Open(Page.Changes);
    }

    public void ShowConflicts()
    {
        if (_page != Page.Conflicts) Open(Page.Conflicts);
        _ = _conflicts.RefreshAsync(true);
        Dispatcher.BeginInvoke(new Action(() => { if (_page == Page.Conflicts) _conflicts.Focus(); }), System.Windows.Threading.DispatcherPriority.Background);
    }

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
        _record.Visibility = _page == Page.Changes && advice is not (GitAdvice.Resolve or GitAdvice.Finish) ? Visibility.Collapsed : Visibility.Visible;
        if (_page == Page.Conflicts || _conflicts.IsReady) (_record.Content, _record.IsEnabled) = (T("Finish"), _conflicts.IsReady);
        _fetch.Content = T(_isNarrow ? "Check|Git" : "Check the Server");
        _fetch.IsEnabled = hasServer;
        _fetch.ToolTip = GitBadge.LastFetch(_state);
        (_pull.IsEnabled, _pull.Content) = (hasServer && behind > 0, With(T("Pull|Git"), behind));
        (_push.IsEnabled, _push.Content) = (hasServer && (ahead > 0 || isNew), isNew && !_isNarrow ? T("Push Branch") : With(T("Push|Git"), ahead));
        _push.ToolTip = hasServer && status?.Branch != null ? $"{GitBadge.PlaceOf(_state.Address)}, {status.Branch}" : null;
        foreach (var (button, isMain) in new[] { (_record, _page == Page.Conflicts || advice is GitAdvice.Resolve or GitAdvice.Finish or GitAdvice.Commit), (_pull, advice == GitAdvice.Pull), (_push, advice is GitAdvice.Push or GitAdvice.PushBranch) })
            button.Style = (Style)FindResource(isMain ? "PrimaryButton" : "ActionButton");

        Ui.FillNavigation(_toChanges, "\uE7C3", T("Changes|Git"), count > 0 ? count.ToString() : "", _page == Page.Changes);
        Ui.FillNavigation(_toHistory, "\uE81C", T("History|Git"), "", _page == Page.History);
        Ui.FillNavigation(_toShelf, "\uE7B8", T("Put Aside|git"), _shelf.Count.ToString(), _page == Page.Shelf);
        _toShelf.Visibility = _shelf.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private string _known = "";

    private void OnState()
    {
        _badge.Show(_state);
        ShowButtons();
        RefreshLine();
        string notice = _state.Problem != null ? GitService.TextOf(_state, _state.Problem) : "";
        _ = _conflicts.RefreshAsync(GitAdvisor.For(_state.Status, _state.Place.Unfinished, false) is GitAdvice.Resolve or GitAdvice.Finish);
        _notice.Text = notice;
        _noticeBar.Visibility = notice.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        // While conflicts are solved nobody sees the other pages
        _isBehind = _page == Page.Conflicts;
        if (!_isBehind) ShowPages();
    }

    private bool _isBehind;

    private void ShowPages()
    {
        _isBehind = false;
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
            var (references, unsent, here, author) = await Task.Run(() => (repository.References(), repository.Unsent(), _state.Status?.Commit == null ? new() : repository.UnsentHere(), repository.Author()));
            if (load != _referenceLoad) return;
            string known = string.Join("\n", references.All.Select(r => r.Full + r.Commit + r.IsCurrent + r.Upstream + r.Ahead + "," + r.Behind)) + "\n" + _state.Status?.Commit;
            if (known == _known) return;
            bool isFirst = _known.Length == 0;
            _known = known;
            _branches.Show(references, author == null ? null : new GitPerson("", author.Substring(author.LastIndexOf('<') + 1)).Email);
            _history.SetReferences(references, unsent, here);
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
        bool hasServer = _state.Address.Kind != ServerKind.OnlyHere;
        void InPanel() => (Owner as MainWindow)?.OpenVersion(_state, reference.Commit, reference.Shown, "");
        if (reference.Kind == GitReferenceKind.Tag)
        {
            yield return Item(T("Show in History"), () =>
            {
                Open(Page.History, false);
                _history.Show(new GitLogScope(), reference.Commit);
            });
            yield return Item(T("Compare with Files on the Disk"), () => DiffWindow.Open(_state, GitVersion.Of(reference), GitVersion.Disk));
            yield return Item(T("Open in the Other Panel"), InPanel);
            yield return new Separator();
            if (hasServer) yield return Item(T("Push Tag"), () => _ = GitService.SendTagAsync(this, _state, reference));
            yield return Item(T("Delete Tag"), () => _ = GitService.DeleteTagAsync(this, _state, reference));
            yield return new Separator();
            yield return Item(T("Copy Name"), () => GitService.CopyText(reference.Name));
            yield break;
        }
        yield return Item(T("Change to This Branch"), () => _ = GitService.SwitchAsync(this, _state, reference), !reference.IsCurrent);
        yield return Item(T("Show History"), ShowHistory);
        yield return Item(T("Compare with the Main Branch"), () => _ = GitService.CompareWithMainAsync(this, _state, _branches.References, reference));
        yield return Item(T("Open in the Other Panel"), InPanel);
        yield return Item(T("New Branch from Here…"), () => _ = GitService.CreateBranchAsync(this, _state, reference.Commit));
        yield return new Separator();
        if (!reference.IsCurrent)
        {
            yield return Item(T("Merge into {0}…", _state.BranchName), () => _ = GitService.JoinAsync(this, _state, reference, onTop: false));
            yield return Item(T("Move {0} onto It…", _state.BranchName), () => _ = GitService.JoinAsync(this, _state, reference, onTop: true));
        }
        // The main branch is never removed from here
        bool isMain = reference.Name is "main" or "master";
        if (reference.Kind == GitReferenceKind.Branch)
        {
            if (!reference.IsCurrent && !isMain) yield return Item(T("Delete Branch…"), () => _ = GitService.DeleteBranchAsync(this, _state, reference));
            yield return Item(T("Clean Up Merged Branches…"), () => _ = GitService.CleanBranchesAsync(this, _state));
        }
        var remote = reference.Kind == GitReferenceKind.Remote ? reference : _branches.References.All.Find(r => r.Full == reference.Upstream);
        if (remote != null && !isMain && remote.Name is not ("main" or "master")) yield return Item(T("Delete Branch on the Server…"), () => _ = GitService.DeleteOnServerAsync(this, _state, remote.Server, remote.Name));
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
        if (LineKey(key, mods)) { e.Handled = true; return; }
        switch (key)
        {
            case Key.Escape when mods == ModifierKeys.None:
                if (Mouse.Captured is System.Windows.Controls.ComboBox) return;
                if (_page == Page.Conflicts) Open(Page.Changes);
                else if (_isLeftOpen && !_branches.ClearSearch()) OpenLeft(false);
                else if (!(_page == Page.History && _history.ClearSearch()) && !_branches.ClearSearch()) Close();
                break;
            case Key.W when mods == ModifierKeys.Control: Close(); break;
            case Key.D1 or Key.NumPad1 when mods == ModifierKeys.Control: Open(Page.Changes); Ui.FocusRow(_files); break;
            case Key.D2 or Key.NumPad2 when mods == ModifierKeys.Control: Open(Page.History); _history.FocusList(); break;
            case Key.D3 or Key.NumPad3 when mods == ModifierKeys.Control && _shelf.Count > 0: Open(Page.Shelf); _shelf.FocusList(); break;
            case Key.Z when mods == ModifierKeys.Control && Keyboard.FocusedElement is not (TextBox or CodeView { IsReadOnly: false }): _ = UndoAsync(); break;
            case Key.Enter when mods == ModifierKeys.Control && _page == Page.Conflicts: _ = _conflicts.FinishFileAsync(); break;
            case Key.F7 when mods == ModifierKeys.None && _page == Page.Conflicts: _conflicts.GoToNext(); break;
            case Key.F6 when _page == Page.Conflicts: _conflicts.FocusNext(); break;
            case Key.E or Key.F4 when _page == Page.Conflicts: return;
            case Key.F when mods == ModifierKeys.Control: Open(Page.History); _history.FocusSearch(); break;
            case Key.F when mods == (ModifierKeys.Control | ModifierKeys.Shift): OpenLeft(true); _branches.FocusSearch(); break;
            case Key.E when mods == ModifierKeys.Control: if (_page == Page.History) _history.OpenDiff(); else if (_page == Page.Changes) OpenDiff(); else _shelf.OpenDiff(); break;
            case Key.L when mods == ModifierKeys.Control: FocusLine(); break;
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
        var (middle, focusList, focusView) = _page switch
        {
            Page.History => ((UIElement)_history.List, (Action)_history.FocusList, (Action)_history.Files.FocusView),
            Page.Shelf => (_shelf.List, _shelf.FocusList, _shelf.Files.FocusView),
            _ => (_changesList, () => { if (_files.Items.Count > 0) Ui.FocusRow(_files); else _message.Focus(); }, _changesView.FocusView)
        };
        var parts = new List<(UIElement Part, Action Focus)>
        {
            (_leftCard, () => { OpenLeft(true); if (_branches.Rows.Items.Count > 0) { if (_branches.Rows.SelectedItem == null) _branches.Rows.SelectedIndex = Math.Min(1, _branches.Rows.Items.Count - 1); Ui.FocusRow(_branches.Rows); } else _branches.FocusSearch(); }),
            (middle, focusList),
            (_rightCard, focusView),
            (_lineField, FocusLine)
        };
        if (_pane.IsVisible && _output.IsVisible) parts.Add((_pane, () => _output.Focus()));
        int now = parts.FindIndex(p => p.Part.IsKeyboardFocusWithin);
        if (now == 0) OpenLeft(false);
        parts[((now < 0 ? isBack ? 0 : -1 : now) + (isBack ? parts.Count - 1 : 1)) % parts.Count].Focus();
    }

    // ── What the main window asks for ──

    public void ShowHistory(string path, bool isFile)
    {
        Open(Page.History, false);
        _history.Show(new GitLogScope { Path = path, IsFile = isFile });
    }

    /// <summary>In the history of all branches, wherever it is.</summary>
    public void ShowCommit(string id)
    {
        Open(Page.History, false);
        _history.Show(new GitLogScope(), id);
    }

    public void ShowBranches()
    {
        OpenLeft(true);
        _branches.FocusSearch();
    }
}
