using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Binding = System.Windows.Data.Binding;
using Brush = System.Windows.Media.Brush;
using Button = System.Windows.Controls.Button;
using ComboBox = System.Windows.Controls.ComboBox;
using ContextMenu = System.Windows.Controls.ContextMenu;
using FontFamily = System.Windows.Media.FontFamily;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using ListBox = System.Windows.Controls.ListBox;
using MenuItem = System.Windows.Controls.MenuItem;
using Orientation = System.Windows.Controls.Orientation;
using Pen = System.Windows.Media.Pen;
using Point = System.Windows.Point;
using Size = System.Windows.Size;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>What all rows of a history have in common.</summary>
internal sealed class GitLogLook
{
    public Dictionary<string, List<GitReference>> Names = new();
    public HashSet<string> Found = new();
    public string Current = "";
    public bool HasGraph = true;

    /// <summary>The number of lanes that rows leave room for.</summary>
    public int Lanes = 1;
}

/// <summary>A commit in the history, or the changes that are in no commit yet.</summary>
internal sealed class GitLogRow
{
    public GitLogLook Look = new();
    public GitCommit? Commit;
    public GitGraphRow? Graph;
    public int Uncommitted;

    /// <summary>The changes without a commit stand right above and are joined with it.</summary>
    public bool IsUnderChanges;

    public List<GitReference> Names => Commit != null && Look.Names.TryGetValue(Commit.Id, out var names) ? names : new();

    /// <summary>What a screen reader says.</summary>
    public override string ToString()
    {
        if (Commit == null) return T("Changes without a commit: {0}", Uncommitted);
        string names = string.Join(", ", Names.Select(n => (n.Kind == GitReferenceKind.Tag ? T("Tag|Git") : T("Branch")) + " " + n.Shown + (n.IsCurrent ? " (" + T("current|branch") + ")" : "")));
        return $"{(names.Length > 0 ? names + ", " : "")}{Commit.Subject}, {Commit.Author}, {Commit.Date:g}";
    }
}

/// <summary>Draws one row of the history: the graph, the names of branches and tags, the words, the person, the time.</summary>
internal sealed class GitLogRowView : FrameworkElement
{
    private const double Step = 16, Tall = 28, FontSize = 12.5, Small = 11.5;
    private const int MostLanes = 12, MostNames = 3, LeastForPeople = 430;
    private static TextPainter Regular => ProgramFonts.Regular;
    private static TextPainter Bold => ProgramFonts.Semibold;

    public static readonly DependencyProperty IsSelectedProperty = DependencyProperty.Register("IsSelected", typeof(bool), typeof(GitLogRowView), new FrameworkPropertyMetadata(false, FrameworkPropertyMetadataOptions.AffectsRender));

    public GitLogRowView()
    {
        DataContextChanged += (_, _) => InvalidateVisual();
        SetBinding(IsSelectedProperty, new Binding("IsSelected") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.FindAncestor, typeof(ListBoxItem), 1) });
        ToolTipService.SetInitialShowDelay(this, 700);
        ToolTipOpening += (_, e) => { if (TipOf() is { } tip) ToolTip = tip; else e.Handled = true; };
        ToolTip = "";
    }

    protected override Size MeasureOverride(Size available) => new(double.IsInfinity(available.Width) ? 300 : available.Width, Tall);

    private Brush Color(string key) => (Brush)FindResource(key);

    private string? TipOf()
    {
        if (DataContext is not GitLogRow { Commit: { } commit } row) return null;
        var names = row.Names;
        return (names.Count > 0 ? string.Join("\n", names.Select(n => n.Shown)) + "\n\n" : "") + $"{commit.Subject}\n{commit.Person}\n{commit.Date:g}\n{commit.ShortId}";
    }

    protected override void OnRender(DrawingContext dc)
    {
        if (DataContext is not GitLogRow row) return;
        double dip = VisualTreeHelper.GetDpi(this).PixelsPerDip, width = ActualWidth, middle = Tall / 2;
        bool isSelected = (bool)GetValue(IsSelectedProperty);
        dc.DrawRectangle(isSelected ? Color("ChosenBg") : System.Windows.Media.Brushes.Transparent, null, new Rect(0, 0, width, Tall));
        if (isSelected) dc.DrawRectangle(Color("AccentBlue"), null, new Rect(0, 0, 3, Tall));
        double x = 14;
        if (row.Look.HasGraph)
        {
            DrawGraph(dc, row, x);
            x += Math.Min(row.Look.Lanes, MostLanes) * Step + 6;
        }

        if (row.Commit is not { } commit)
        {
            Bold.Draw(dc, T("Changes without a commit: {0}", row.Uncommitted), x, middle, width - x - 8, FontSize, Color("AccentAmber"), dip);
            return;
        }
        double right = width - 10;
        string time = Ui.When(commit.Date);
        double timeColumn = width < LeastForPeople ? 100 : 118, timeWidth = Math.Min(timeColumn, Regular.Measure(time, Small, dip));
        Regular.Draw(dc, time, right - timeWidth, middle, timeWidth + 1, Small, Color("TextSecondary"), dip);
        right -= timeColumn;
        if (width >= LeastForPeople)
        {
            var person = commit.Person;
            Bold.Draw(dc, person.Initials, right - 30, middle, 30, Small, Color(ThemeService.LaneColors[person.Color]), dip);
            right -= 40;
        }

        var names = row.Names;
        foreach (var name in names.Take(MostNames))
        {
            double room = right - x - 90;
            if (room < 40) break;
            x += DrawName(dc, name, x, middle, Math.Min(room, 170), dip) + 6;
        }
        if (names.Count > MostNames)
        {
            string more = "+" + (names.Count - MostNames);
            Bold.Draw(dc, more, x, middle, 30, Small, Color("TextSecondary"), dip);
            x += Bold.Measure(more, Small, dip) + 6;
        }
        string subject = commit.Subject.Length > 0 ? commit.Subject : "—";
        var painter = isSelected ? Bold : Regular;
        if (row.Look.Found.Contains(commit.Id))
        {
            double wide = Math.Min(painter.Measure(subject, FontSize, dip), Math.Max(0, right - x)) + 8;
            bool isCurrent = row.Look.Current == commit.Id;
            dc.DrawRoundedRectangle(Color("FoundBg"), isCurrent ? new Pen(Color("AccentBlue"), 2) : null, new Rect(x - 4, 4, Math.Max(0, wide), Tall - 8), 4, 4);
        }
        painter.Draw(dc, subject, x, middle, right - x, FontSize, Color("TextPrimary"), dip);
    }

    /// <summary>A small label with a picture of its kind, so that color is never the only sign.</summary>
    private double DrawName(DrawingContext dc, GitReference name, double x, double middle, double room, double dip)
    {
        const double icon = 13, pad = 7;
        string color = name.IsCurrent ? "SelectionText" : name.Kind switch { GitReferenceKind.Branch => "AccentGreen", GitReferenceKind.Remote => "TextSecondary", _ => "AccentAmber" };
        double text = Math.Min(Bold.Measure(name.Shown, Small, dip), room - icon - pad * 2 - 3), width = Math.Max(0, text) + icon + pad * 2 + 3;
        dc.DrawRoundedRectangle(name.IsCurrent ? Color("SelectionBg") : null, name.IsCurrent ? null : new Pen(Color(color), 1), new Rect(x + 0.5, 4.5, width - 1, Tall - 9), (Tall - 9) / 2, (Tall - 9) / 2);
        GitShapes.Draw(dc, name.Kind switch { GitReferenceKind.Branch => GitShapes.Branch, GitReferenceKind.Remote => GitShapes.Cloud, _ => GitShapes.Tag }, x + pad, middle, icon, Color(color));
        Bold.Draw(dc, name.Shown, x + pad + icon + 3, middle, text + 1, Small, Color(color), dip);
        return width;
    }

    private void DrawGraph(DrawingContext dc, GitLogRow row, double left)
    {
        double X(int lane) => left + lane * Step;
        Pen Line(int color, bool isDashed = false) => new(Color(ThemeService.LaneColors[color]), 2) { StartLineCap = PenLineCap.Flat, DashStyle = isDashed ? new DashStyle(new[] { 1.5, 1.5 }, 0) : DashStyles.Solid };
        const double middle = Tall / 2;
        dc.PushClip(new RectangleGeometry(new Rect(0, 0, left + MostLanes * Step, Tall)));
        if (row.Graph is not { } graph)
        {
            dc.DrawLine(Line(0, true), new Point(X(0), middle), new Point(X(0), Tall));
            dc.DrawEllipse(Color("BgPrimary"), Line(0), new Point(X(0), middle), 4.5, 4.5);
            dc.Pop();
            return;
        }
        if (row.IsUnderChanges) dc.DrawLine(Line(graph.Color, true), new Point(X(graph.Lane), 0), new Point(X(graph.Lane), middle));
        void Piece(int start, int end, int color, bool isTop)
        {
            if (start >= MostLanes && end >= MostLanes) return;
            double from = X(start), to = X(end), top = isTop ? 0 : middle, bottom = isTop ? middle : Tall;
            if (start == end) { dc.DrawLine(Line(color), new Point(from, top), new Point(from, bottom)); return; }
            var curve = new StreamGeometry();
            using (var c = curve.Open())
            {
                c.BeginFigure(new Point(from, top), false, false);
                c.BezierTo(new Point(from, (top + bottom) / 2), new Point(to, (top + bottom) / 2), new Point(to, bottom), true, true);
            }
            dc.DrawGeometry(null, Line(color), curve);
        }
        foreach (var (lane, color) in graph.Past) { Piece(lane, lane, color, true); Piece(lane, lane, color, false); }
        foreach (var (lane, color) in graph.Above) Piece(lane, graph.Lane, color, true);
        foreach (var (lane, color) in graph.Below) Piece(graph.Lane, lane, color, false);
        // More lanes than fit
        if (graph.Width > MostLanes) for (int i = 0; i < 3; i++) dc.DrawEllipse(Color("TextSecondary"), null, new Point(X(MostLanes - 1) + i * 4, middle), 1.2, 1.2);
        if (graph.Lane < MostLanes)
        {
            bool isMerge = row.Commit!.Parents.Length > 1;
            dc.DrawEllipse(Color(isMerge ? "BgPrimary" : ThemeService.LaneColors[graph.Color]), Line(graph.Color), new Point(X(graph.Lane), middle), 4, 4);
        }
        dc.Pop();
    }
}

/// <summary>The history with its graph, a search in it, and beside it the chosen commit with its files and changes.</summary>
internal sealed class GitHistoryView
{
    private const int Portion = 400;

    private readonly Window _window;
    private readonly GitState _state;
    private readonly ObservableCollection<GitLogRow> _rows = new();
    private readonly Dictionary<string, int> _places = new();
    private readonly Dictionary<string, List<GitCommit>> _children = new();
    private GitLogLook _look = new();
    private GitLogReader? _reader;
    private GitLanes _lanes = new("");
    private Task<bool>? _reading;
    private GitReferences _references = new(new());
    private HashSet<string> _unsent = new();
    private int _load;

    public GitLogScope Scope { get; private set; } = new();

    /// <summary>The list, and what is told about the chosen commit.</summary>
    public readonly DockPanel List = new();
    public readonly Grid Details = new();
    public readonly GitFileView Files;

    /// <summary>The row of changes without a commit was clicked.</summary>
    public event Action? ChangesWanted;
    public event Action? Loaded;

    public GitHistoryView(Window window, GitState state)
    {
        (_window, _state) = (window, state);
        Files = new GitFileView(window);
        MakeList();
        MakeDetails();
    }

    public void Close()
    {
        _load++;
        _reader?.Dispose();
        _searching?.Cancel();
    }

    // ── The list ──

    private readonly ListBox _list = new() { SelectionMode = System.Windows.Controls.SelectionMode.Extended, BorderBrush = System.Windows.Media.Brushes.Transparent, Background = System.Windows.Media.Brushes.Transparent, Margin = new Thickness(-5, 0, -5, -5) };
    private readonly ComboBox _scope = new() { Height = 30, MinWidth = 140, MaxWidth = 210, Margin = new Thickness(6, 0, 0, 0) };
    private readonly TextBox _search = Ui.Input();
    private readonly ComboBox _kind = new() { Height = 28, MinWidth = 150 };
    private readonly TextBlock _count = Ui.Note(""), _part = Ui.Text("", size: 12.5, bold: true), _empty = Ui.Note("");
    private readonly DockPanel _searchRow = new() { Margin = new Thickness(0, 6, 0, 0), Visibility = Visibility.Collapsed }, _partRow = new() { Margin = new Thickness(6, 8, 0, 0), Visibility = Visibility.Collapsed };

    /// <summary>Shown when there are unsent commits that can be put in order.</summary>
    private readonly DockPanel _unsentRow = new() { Margin = new Thickness(6, 8, 0, 0), Visibility = Visibility.Collapsed };
    private readonly TextBlock _unsentCount = Ui.Note("");
    private Button _stopSearch = null!;
    private bool _isFilling;

    private void MakeList()
    {
        // ── What is shown and what is looked for ──

        AutomationProperties.SetName(_search, T("Search in the History"));
        var field = Ui.Hinted(_search, T("Search the history: words, person, text"));
        _search.ToolTip = MainWindow.ShowKeys("Ctrl+F");
        _search.TextChanged += (_, _) => OnSearchText();
        _search.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter) { e.Handled = true; _ = SearchOrStepAsync(Keyboard.Modifiers == ModifierKeys.Shift ? -1 : 1); }
            else if (e.Key == Key.Down) { e.Handled = true; if (_list.SelectedItem == null) _list.SelectedIndex = 0; Ui.FocusRow(_list); }
        };
        AutomationProperties.SetName(_scope, T("Branches|Git"));
        _scope.SelectedValuePath = "Tag";
        _scope.SelectionChanged += (_, _) => { if (!_isFilling && _scope.SelectedValue is string tag) Show(new GitLogScope { Reference = tag.Length == 0 ? null : tag, Path = Scope.Path, IsFile = Scope.IsFile, Email = Scope.Email }); };
        var top = new DockPanel();
        DockPanel.SetDock(_scope, Dock.Right);
        top.Children.Add(_scope);
        top.Children.Add(field);

        foreach (var (kind, title) in new[] { (GitSearchKind.Words, T("Words and Author")), (GitSearchKind.Content, T("Changed Text")), (GitSearchKind.Name, T("Identifier, Branch or Tag")) }) _kind.Items.Add(new ComboBoxItem { Content = title, Tag = kind });
        _kind.Items.Add(new ComboBoxItem { Content = T("Files of This Version") });
        _kind.SelectedIndex = 0;
        AutomationProperties.SetName(_kind, T("Search in the History"));
        _kind.SelectionChanged += (_, _) => { ForgetSearch(); if (_search.Text.Length > 0) OnSearchText(); };
        Button Sign(string text, string hint, Action action)
        {
            var b = Ui.Button(_window, text, action);
            (b.MinWidth, b.Padding, b.Margin, b.ToolTip) = (0, new Thickness(9, 4, 9, 5), new Thickness(4, 0, 0, 0), hint);
            AutomationProperties.SetName(b, hint);
            return b;
        }
        _stopSearch = Sign(T("Cancel"), T("Cancel"), () => _searching?.Cancel());
        _stopSearch.Visibility = Visibility.Collapsed;
        _count.VerticalAlignment = VerticalAlignment.Center;
        _count.TextWrapping = TextWrapping.NoWrap;
        _count.Margin = new Thickness(10, 0, 0, 0);
        var steps = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (UIElement part in new UIElement[] { _stopSearch, Sign("↑", T("Previous") + " (Shift+Enter)", () => _ = SearchOrStepAsync(-1)), Sign("↓", T("Next") + " (Enter)", () => _ = SearchOrStepAsync(1)) }) steps.Children.Add(part);
        DockPanel.SetDock(steps, Dock.Right);
        DockPanel.SetDock(_kind, Dock.Left);
        foreach (UIElement part in new UIElement[] { steps, _kind, _count }) _searchRow.Children.Add(part);

        // ── Only a part of the repository ──

        _part.TextWrapping = TextWrapping.NoWrap;
        _part.TextTrimming = TextTrimming.CharacterEllipsis;
        _part.VerticalAlignment = VerticalAlignment.Center;
        var whole = Sign(T("Whole Repository"), T("Whole Repository"), () => Show(new GitLogScope { Reference = Scope.Reference }));
        DockPanel.SetDock(whole, Dock.Right);
        _partRow.Children.Add(whole);
        _partRow.Children.Add(_part);

        var order = Sign(T("Put Unsent Commits in Order"), T("Put Unsent Commits in Order"), () => _ = GitService.TidyAsync(_window, _state));
        order.ToolTip = null;
        DockPanel.SetDock(order, Dock.Right);
        _unsentCount.VerticalAlignment = VerticalAlignment.Center;
        _unsentRow.Children.Add(order);
        _unsentRow.Children.Add(_unsentCount);

        // ── The rows ──

        _list.ItemsSource = _rows;
        _list.ItemTemplate = new DataTemplate { VisualTree = new FrameworkElementFactory(typeof(GitLogRowView)) };
        VirtualizingPanel.SetVirtualizationMode(_list, VirtualizationMode.Recycling);
        ScrollViewer.SetHorizontalScrollBarVisibility(_list, ScrollBarVisibility.Disabled);
        AutomationProperties.SetName(_list, T("History|Git"));
        // The rows draw themselves whole, also when they are chosen
        var plain = new FrameworkElementFactory(typeof(ContentPresenter));
        var style = new Style(typeof(ListBoxItem));
        style.Setters.Add(new Setter(System.Windows.Controls.Control.TemplateProperty, new ControlTemplate(typeof(ListBoxItem)) { VisualTree = plain }));
        style.Setters.Add(new Setter(System.Windows.Controls.Control.HorizontalContentAlignmentProperty, System.Windows.HorizontalAlignment.Stretch));
        style.Setters.Add(new Setter(AutomationProperties.NameProperty, new Binding { Converter = Ui.Words }));
        _list.ItemContainerStyle = style;
        _list.AlternationCount = 0;
        _list.SelectionChanged += (_, _) => OnSelected();
        _list.AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler((_, e) =>
        {
            if (e.ExtentHeight > 0 && e.VerticalOffset + e.ViewportHeight * 3 >= e.ExtentHeight && _rows.Count > 0) _ = ReadAsync(Portion);
        }));
        _list.PreviewKeyDown += async (_, e) =>
        {
            if (e.Key == Key.End && Keyboard.Modifiers == ModifierKeys.None && _reader is { IsAtEnd: false })
            {
                e.Handled = true;
                int load = _load;
                while (load == _load && await ReadAsync(4000)) { }
                if (load != _load || _rows.Count == 0) return;
                _list.SelectedIndex = _rows.Count - 1;
                _list.ScrollIntoView(_list.SelectedItem);
                Ui.FocusRow(_list);
            }
            else if (e.Key == Key.Enter && _list.SelectedItem is GitLogRow { Commit: null }) { e.Handled = true; ChangesWanted?.Invoke(); }
        };
        _list.PreviewMouseLeftButtonUp += (_, e) => { if (Ui.RowAt(e) is GitLogRow { Commit: null }) ChangesWanted?.Invoke(); };
        _list.ContextMenu = new ContextMenu();
        _list.ContextMenuOpening += (_, e) =>
        {
            _list.ContextMenu.Items.Clear();
            foreach (var item in MenuOf(Chosen)) _list.ContextMenu.Items.Add(item);
            if (_list.ContextMenu.Items.Count == 0) e.Handled = true;
        };

        _empty.Margin = new Thickness(10, 14, 10, 0);
        foreach (UIElement part in new UIElement[] { top, _searchRow, _partRow, _unsentRow, _empty }) { DockPanel.SetDock(part, Dock.Top); List.Children.Add(part); }
        _list.Margin = new Thickness(-5, 4, -5, -5);
        List.Children.Add(_list);
    }

    private List<GitCommit> Chosen => _list.SelectedItems.Cast<GitLogRow>().OrderBy(r => _rows.IndexOf(r)).Select(r => r.Commit).OfType<GitCommit>().ToList();

    public void FocusSearch() { _search.Focus(); _search.SelectAll(); }

    public void FocusList() { if (_list.SelectedItem == null) _list.SelectedIndex = 0; Ui.FocusRow(_list); }

    public bool HasFocus => List.IsKeyboardFocusWithin;

    public bool ClearSearch()
    {
        if (_search.Text.Length == 0) return false;
        _search.Text = "";
        return true;
    }

    // ── Reading ──

    /// <summary>Names of branches and tags, and what no server has.</summary>
    /// <param name="here">The same on the present branch, in order.</param>
    public void SetReferences(GitReferences references, HashSet<string> unsent, List<GitCommit> here)
    {
        _unsentRow.Visibility = GitService.CanTidy(here) ? Visibility.Visible : Visibility.Collapsed;
        _unsentCount.Text = T("Commits not sent yet: {0}", here.Count);
        (_references, _unsent) = (references, unsent);
        _look.Names = references.ByCommit();
        FillScope();
    }

    private void FillScope()
    {
        _isFilling = true;
        _scope.Items.Clear();
        _scope.Items.Add(new ComboBoxItem { Content = T("All Branches"), Tag = "" });
        _scope.Items.Add(new ComboBoxItem { Content = T("Current Branch"), Tag = "HEAD" });
        // Every other one is chosen in the list of branches
        if (Scope.Reference is { } reference && reference != "HEAD") _scope.Items.Add(new ComboBoxItem { Content = _references.All.Find(r => r.Full == reference)?.Shown ?? reference, Tag = reference });
        _scope.SelectedValue = Scope.Reference ?? "";
        _isFilling = false;
    }

    /// <param name="select">The commit to begin with.</param>
    public void Show(GitLogScope scope, string? select = null)
    {
        Scope = scope;
        FillScope();
        _part.Text = scope.Path + (scope.Email.Length > 0 ? (scope.Path.Length > 0 ? "   •   " : "") + scope.Email : "");
        _part.ToolTip = _part.Text;
        _partRow.Visibility = _part.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        _ = LoadAsync(select);
    }

    /// <summary>Reads everything again and keeps the chosen commit.</summary>
    public void Reload() => _ = LoadAsync(_wanted ?? Chosen.FirstOrDefault()?.Id);

    /// <summary>The commit to choose when the reading that goes on now comes to it.</summary>
    private string? _wanted;

    private async Task LoadAsync(string? select)
    {
        if (_state.Repository is not { } repository) return;
        int load = ++_load;
        _reader?.Dispose();
        _reader = null;
        _wanted = select;
        ForgetSearch();
        var scope = Scope;
        // Who wants more rows waits for the first ones, or rows would be lost between the two
        var beginning = new TaskCompletionSource<bool>();
        _reading = beginning.Task;
        try
        {
            var reader = await Task.Run(() => repository.Log(scope));
            if (load != _load) { reader.Dispose(); return; }
            _reader = reader;
            string head = _state.Status?.Commit ?? "";
            _lanes = new GitLanes(head);
            _look = new GitLogLook { Names = _look.Names, HasGraph = scope.HasGraph };
            var first = await Task.Run(() => reader.Read(Portion));
            if (load != _load) return;
            _rows.Clear();
            _places.Clear();
            _children.Clear();
            Add(first);
            beginning.SetResult(true);
            ShowUncommitted();
            _empty.Text = _rows.Count == 0 ? T("There is no history yet.") : "";
            _empty.Visibility = _rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            if (_rows.Count == 0) { Clear(T("There is no history yet.")); return; }
            if (select == null || !await GoToAsync(select, false)) _list.SelectedIndex = _rows[0].Commit == null && _rows.Count > 1 ? 1 : 0;
            if (load != _load) return;
            _wanted = null;
            Loaded?.Invoke();
        }
        catch (GitException ex) when (load == _load) { _rows.Clear(); Clear(GitService.TextOf(_state, ex)); }
        catch (Exception ex) when (ex is GitException or IOException) { }
        finally { beginning.TrySetResult(false); }
    }

    private void Add(List<GitCommit> commits)
    {
        foreach (var commit in commits)
        {
            var graph = _look.HasGraph ? _lanes.Add(commit.Id, commit.Parents) : null;
            if (graph != null) _look.Lanes = Math.Max(_look.Lanes, graph.Width);
            foreach (string parent in commit.Parents)
            {
                if (!_children.TryGetValue(parent, out var children)) _children[parent] = children = new();
                children.Add(commit);
            }
            _places[commit.Id] = _rows.Count;
            _rows.Add(new GitLogRow { Look = _look, Commit = commit, Graph = graph });
        }
    }

    /// <summary>False when there was nothing more to read.</summary>
    private Task<bool> ReadAsync(int count)
    {
        if (_reading is { IsCompleted: false } running) return running;
        if (_reader is not { IsAtEnd: false } reader) return Task.FromResult(false);
        return _reading = Read(_load);

        async Task<bool> Read(int load)
        {
            try
            {
                var more = await Task.Run(() => reader.Read(count));
                if (load != _load) return false;
                int lanes = _look.Lanes;
                Add(more);
                if (lanes != _look.Lanes) Ui.Redraw(_list);
                // The window stays quick while thousands of rows arrive
                await Dispatcher.Yield(DispatcherPriority.Background);
                return more.Count > 0;
            }
            catch (GitException) { return false; }
        }
    }

    /// <summary>The row on the top for changes that are in no commit.</summary>
    public void ShowUncommitted()
    {
        int count = _look.HasGraph && Scope.Reference is null or "HEAD" ? _state.Status?.Changes.Count ?? 0 : 0;
        if (!_look.HasGraph) count = 0;
        bool has = _rows.Count > 0 && _rows[0].Commit == null;
        if (count == 0 && !has || has && _rows[0].Uncommitted == count) return;
        int shift = 0;
        if (count == 0) { _rows.RemoveAt(0); shift = -1; }
        else
        {
            var row = new GitLogRow { Look = _look, Uncommitted = count };
            if (has) _rows[0] = row; else { _rows.Insert(0, row); shift = 1; }
        }
        if (shift != 0) foreach (string id in _places.Keys.ToList()) _places[id] += shift;
        int first = count > 0 ? 1 : 0;
        if (_rows.Count > first) _rows[first].IsUnderChanges = count > 0 && _rows[first].Commit?.Id == _state.Status?.Commit && _rows[first].Graph is { Lane: 0 };
        Ui.Redraw(_list);
    }

    /// <summary>Chooses a commit and reads on until it comes. False when this history does not have it.</summary>
    public async Task<bool> GoToAsync(string id, bool focuses = true)
    {
        int load = _load;
        while (!_places.ContainsKey(id)) if (!await ReadAsync(4000) || load != _load) return false;
        _list.SelectedIndex = _places[id];
        _list.ScrollIntoView(_list.SelectedItem);
        if (focuses) Ui.FocusRow(_list);
        return true;
    }

    // ── Searching ──

    private CancellationTokenSource? _searching;
    private readonly DispatcherTimer _wait = new() { Interval = TimeSpan.FromMilliseconds(450) };
    private List<string>? _hits;
    private int _hit = -1;

    /// <summary>Null looks in the files of the chosen version, in a window of its own, because files are found and not commits.</summary>
    private GitSearchKind? Kind => (GitSearchKind?)((ComboBoxItem)_kind.SelectedItem).Tag;

    private void OnSearchText()
    {
        ForgetSearch();
        _searchRow.Visibility = _search.Text.Trim().Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        // Looking for changed lines takes long, so it begins with Enter
        if (_search.Text.Trim().Length == 0) return;
        if (Kind is null or GitSearchKind.Content) { _count.Text = T("Press Enter."); return; }
        _wait.Tick -= OnWait;
        _wait.Tick += OnWait;
        _wait.Start();
    }

    private void OnWait(object? sender, EventArgs e) => _ = SearchOrStepAsync(1);

    private void ForgetSearch()
    {
        _wait.Stop();
        _searching?.Cancel();
        _searching = null;
        (_hits, _hit) = (null, -1);
        _count.Text = "";
        if (_look.Found.Count == 0) return;
        _look.Found.Clear();
        _look.Current = "";
        Ui.Redraw(_list);
    }

    private async Task SearchOrStepAsync(int by)
    {
        _wait.Stop();
        if (Kind == null)
        {
            string words = _search.Text.Trim();
            string? id = Commit?.Id ?? _state.Status?.Commit;
            if (words.Length > 0 && id != null) (_window.Owner as MainWindow)?.SearchVersion(_window, new GitPast(_state.Place.Root, id, Commit?.Date.ToString("d") ?? id.Substring(0, 7)), words);
            return;
        }
        if (_searching != null && _hits == null || _search.Text.Trim().Length == 0) return;
        if (_hits == null && !await SearchAsync()) return;
        if (_hits is not { Count: > 0 } hits) return;
        _hit = _hit < 0 ? by > 0 ? 0 : hits.Count - 1 : ((_hit + by) % hits.Count + hits.Count) % hits.Count;
        _look.Current = hits[_hit];
        _count.Text = T("{0} of {1}", _hit + 1, hits.Count);
        await GoToAsync(hits[_hit], false);
        Ui.Redraw(_list);
    }

    private async Task<bool> SearchAsync()
    {
        if (_state.Repository is not { } repository) return false;
        using var cancel = new CancellationTokenSource();
        _searching = cancel;
        var (scope, kind, text, found) = (Scope, Kind!.Value, _search.Text, _look.Found);
        _stopSearch.Visibility = kind == GitSearchKind.Content ? Visibility.Visible : Visibility.Collapsed;
        _count.Text = T("Searching…");
        var waiting = new List<string>();
        var clock = System.Diagnostics.Stopwatch.StartNew();
        void Take()
        {
            string[] some;
            lock (waiting) { some = waiting.ToArray(); waiting.Clear(); }
            if (cancel.IsCancellationRequested && _searching != cancel) return;
            foreach (string id in some) found.Add(id);
            _count.Text = $"{T("Searching…")} {found.Count}";
            Ui.Redraw(_list);
        }
        string? error = null;
        try
        {
            await Task.Run(() => repository.Search(scope, kind, text, cancel.Token, id =>
            {
                lock (waiting) waiting.Add(id);
                // What was found is shown on the way
                if (clock.ElapsedMilliseconds < 200) return;
                clock.Restart();
                _window.Dispatcher.BeginInvoke(new Action(Take));
            }));
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) when (ex is GitException or IOException) { error = ex.Message; }
        _stopSearch.Visibility = Visibility.Collapsed;
        if (_searching != cancel) return false; // another search has begun
        Take();
        _searching = null;
        if (found.Count == 0) { _hits = new(); _count.Text = error ?? T("Nothing was found."); return false; }
        // In the order of the rows, which may have to be read first
        int load = _load;
        while (found.Any(id => !_places.ContainsKey(id)) && await ReadAsync(4000)) if (load != _load) return false;
        _hits = found.Where(_places.ContainsKey).OrderBy(id => _places[id]).ToList();
        if (_hits.Count == 0) _count.Text = T("Nothing was found.");
        return _hits.Count > 0;
    }

    // ── The chosen commit ──

    private readonly TextBlock _title = Ui.Text("", size: 14.5, bold: true), _line = Ui.Note(""), _links = Ui.Note("");
    private readonly TextBox _words = new() { IsReadOnly = true, TextWrapping = TextWrapping.Wrap, BorderThickness = new Thickness(0), Background = System.Windows.Media.Brushes.Transparent, MaxHeight = 110, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(0, 2, 0, 4), FontSize = 12.5 };
    private readonly ListBox _files = GitRow.List(T("Files|Git"));
    private readonly DispatcherTimer _soon = new() { Interval = TimeSpan.FromMilliseconds(90) };
    private int _details;

    private void MakeDetails()
    {
        _title.Margin = new Thickness(8, 4, 8, 3);
        _title.MaxHeight = 62;
        _title.TextTrimming = TextTrimming.CharacterEllipsis;
        foreach (FrameworkElement part in new FrameworkElement[] { _line, _links, _words }) part.Margin = new Thickness(8, 0, 8, 4);
        _files.SelectionChanged += (_, _) => ShowFile();
        _files.Margin = new Thickness(-4, 0, -4, 0);
        _files.ContextMenu = new ContextMenu();
        _files.ContextMenuOpening += (_, e) =>
        {
            _files.ContextMenu.Items.Clear();
            foreach (var item in FileMenu()) _files.ContextMenu.Items.Add(item);
            if (_files.ContextMenu.Items.Count == 0) e.Handled = true;
        };
        _files.MouseDoubleClick += (_, _) => OpenDiff();
        Files.SideBySideWanted += OpenDiff;

        Details.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Details.RowDefinitions.Add(new RowDefinition { Height = new GridLength(2, GridUnitType.Star), MaxHeight = 220 });
        Details.RowDefinitions.Add(new RowDefinition { Height = new GridLength(3, GridUnitType.Star), MinHeight = 120 });
        var head = new StackPanel();
        foreach (UIElement part in new UIElement[] { _title, _line, _words, _links }) head.Children.Add(part);
        int row = 0;
        foreach (UIElement part in new UIElement[] { head, _files, Files }) { Grid.SetRow(part, row++); Details.Children.Add(part); }
        _soon.Tick += (_, _) => { _soon.Stop(); _ = ShowDetailsAsync(); };
        Clear("");
    }

    private void Clear(string message)
    {
        _details++;
        _title.Text = "";
        _line.Inlines.Clear();
        _links.Inlines.Clear();
        _words.Text = "";
        _links.Visibility = _words.Visibility = Visibility.Collapsed;
        _files.ItemsSource = null;
        Files.Clear(message);
    }

    /// <summary>Holding an arrow key does not ask Git about every commit on the way.</summary>
    private void OnSelected()
    {
        _soon.Stop();
        _soon.Start();
    }

    private Hyperlink Link(string text, string hint, Action action)
    {
        var link = new Hyperlink(new Run(text)) { ToolTip = hint, TextDecorations = null };
        link.SetResourceReference(TextElement.ForegroundProperty, "AccentBlue");
        link.Click += (_, _) => action();
        return link;
    }

    private async Task ShowDetailsAsync()
    {
        int details = ++_details;
        if (Chosen.LastOrDefault() is not { } commit || _state.Repository is not { } repository) return;
        if (_list.SelectedItems.Count == 1 && _list.SelectedItem is GitLogRow { Commit: { } only }) commit = only;
        _title.Text = commit.Subject.Length > 0 ? commit.Subject : "—";
        _line.Inlines.Clear();
        _line.Inlines.Add(new Run($"{commit.Author}  •  {Ui.When(commit.Date)}  •  ") { ToolTip = $"{commit.Person}\n{commit.Date:f}" });
        _line.Inlines.Add(Link(commit.ShortId, T("Copy Identifier"), () => GitService.CopyText(commit.Id)));
        if (_unsent.Contains(commit.Id)) _line.Inlines.Add(new Run("  •  " + T("not on the server yet|Git")));
        try
        {
            var (words, files) = await Task.Run(() => repository.Details(commit));
            if (details != _details) return;
            string body = words.Contains("\n") ? words.Substring(words.IndexOf('\n')).Trim() : "";
            _words.Text = body;
            _words.Visibility = body.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            ShowLinks(commit);
            string? before = (_files.SelectedItem as GitChange)?.Path;
            _files.ItemsSource = files;
            var file = files.Find(f => Scope.Path.Length > 0 && (f.Path == Scope.Path || f.Path.StartsWith(Scope.Path + "/", StringComparison.Ordinal))) ?? files.Find(f => f.Path == before) ?? files.FirstOrDefault();
            _files.SelectedItem = file;
            if (file == null) Files.Clear(T("There are no changed lines.")); else _files.ScrollIntoView(file);
        }
        catch (Exception ex) when (ex is GitException or IOException) { if (details == _details) Files.Clear(ex.Message); }
    }

    private void ShowLinks(GitCommit commit)
    {
        _links.Inlines.Clear();
        void Add(string title, IEnumerable<string> ids)
        {
            var some = ids.Take(6).ToList();
            if (some.Count == 0) return;
            if (_links.Inlines.Count > 0) _links.Inlines.Add(new Run("     "));
            _links.Inlines.Add(new Run(title + " "));
            foreach (string id in some)
            {
                string hint = _places.TryGetValue(id, out int at) ? _rows[at].Commit!.Subject : id;
                _links.Inlines.Add(Link(id.Substring(0, 7) + " ", hint, () => _ = GoToAsync(id)));
            }
        }
        Add(T("Previous:"), commit.Parents);
        if (_children.TryGetValue(commit.Id, out var children)) Add(T("Next:"), children.Select(c => c.Id));
        _links.Visibility = _links.Inlines.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private GitCommit? Commit => _list.SelectedItem is GitLogRow { Commit: { } commit } ? commit : Chosen.FirstOrDefault();

    private void ShowFile()
    {
        if (_files.SelectedItem is not GitChange file || Commit is not { } commit || _state.Repository is not { } repository) return;
        _ = Files.ShowAsync(file, () => repository.Read(repository.Before(commit), commit.Id, file), () => repository.Diff(repository.Before(commit), commit.Id, file));
    }

    /// <summary>The chosen commit in the window for comparisons.</summary>
    public async void OpenDiff()
    {
        if (Commit is not { } commit || _state.Repository is not { } repository) return;
        string? file = (_files.SelectedItem as GitChange)?.Path;
        string before = commit.Parents.FirstOrDefault() ?? await Task.Run(() => repository.Before(commit));
        DiffWindow.Open(_state, VersionOf(before), GitVersion.Of(commit), wanted: file);
    }

    private GitVersion VersionOf(string id) => _places.TryGetValue(id, out int at) ? GitVersion.Of(_rows[at].Commit!) : new GitVersion(id, id.Substring(0, 7));

    // ── Menus ──

    private GitCommit? _marked;

    private static MenuItem Item(string title, Action action, bool isOn = true)
    {
        var item = new MenuItem { Header = title, IsEnabled = isOn };
        item.Click += (_, _) => action();
        return item;
    }

    private IEnumerable<object> MenuOf(List<GitCommit> commits)
    {
        if (commits.Count == 2)
        {
            // The later one stands higher
            yield return Item(T("Compare Selected"), () => DiffWindow.Open(_state, GitVersion.Of(commits[1]), GitVersion.Of(commits[0])));
            yield return new Separator();
        }
        if (commits.Count > 1)
        {
            // Those of the other branch, from the oldest on
            if (commits.All(c => c.Parents.Length < 2)) yield return Item(T("Take Over to the Current Branch…"), () => _ = GitService.TakeOverAsync(_window, _state, Enumerable.Reverse(commits).ToList()));
        }
        if (commits.Count != 1) yield break;
        var commit = commits[0];
        yield return Item(T("Compare with Files on the Disk"), () => DiffWindow.Open(_state, GitVersion.Of(commit), GitVersion.Disk));
        if (_marked != null && _marked.Id != commit.Id) yield return Item(T("Compare with {0}", _marked.ShortId), () => DiffWindow.Open(_state, GitVersion.Of(_marked), GitVersion.Of(commit)));
        yield return Item(T("Mark as the First to Compare"), () => _marked = commit);
        yield return Item(T("Open in the Other Panel"), () =>
        {
            string folder = !Scope.IsFile ? Scope.Path : Scope.Path.LastIndexOf('/') is > 0 and var at ? Scope.Path.Substring(0, at) : "";
            (_window.Owner as MainWindow)?.OpenVersion(_state, commit.Id, commit.Date.ToString("d"), folder);
        });
        yield return new Separator();
        yield return Item(T("New Branch from Here…"), () => _ = GitService.CreateBranchAsync(_window, _state, commit.Id));
        yield return Item(T("New Tag…"), () => _ = GitService.CreateTagAsync(_window, _state, commit.Id));
        foreach (var branch in (_look.Names.TryGetValue(commit.Id, out var names) ? names : new()).Where(n => n.Kind == GitReferenceKind.Branch && !n.IsCurrent).Take(5))
            yield return Item(T("Change to {0}", branch.Name), () => _ = GitService.SwitchAsync(_window, _state, branch));
        yield return new Separator();
        if (commit.Parents.Length < 2) yield return Item(T("Take Over to the Current Branch…"), () => _ = GitService.TakeOverAsync(_window, _state, commits), commit.Id != _state.Status?.Commit);
        yield return Item(T("Revert Safely…"), () => _ = GitService.RevertAsync(_window, _state, commit));
        yield return new Separator();
        yield return Item(T("Copy Identifier"), () => GitService.CopyText(commit.Id));
        yield return Item(T("Save Changes as a Patch…"), () => _ = GitService.SavePatchAsync(_window, _state, commit), commit.Parents.Length < 2);
        if (_state.Address.CommitPage(commit.Id) is { } page) yield return Item(T("Open on GitHub"), () => GitService.OpenPage(page), !_unsent.Contains(commit.Id));
    }

    private IEnumerable<object> FileMenu()
    {
        if (_files.SelectedItem is not GitChange file || Commit is not { } commit) yield break;
        yield return Item(T("Side by Side"), OpenDiff);
        yield return Item(T("History of This File"), () => Show(new GitLogScope { Path = file.Path, IsFile = true }, commit.Id));
        yield return Item(T("Save This Version As…"), () => _ = GitService.SaveVersionAsync(_window, _state, commit.Id, file.Path), file.Sign != GitSign.Deleted && !file.IsFolder);
        yield return Item(T("Copy Path"), () => GitService.CopyText(_state.Place.Full(file.Path)));
    }
}
