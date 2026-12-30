using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using Cursors = System.Windows.Input.Cursors;
using DataObject = System.Windows.DataObject;
using DragDropEffects = System.Windows.DragDropEffects;
using ListBox = System.Windows.Controls.ListBox;
using Point = System.Windows.Point;

namespace MarGibFiles.Controls;

/// <summary>A commit with everything that is wished for it.</summary>
internal sealed class GitTidyItem
{
    public readonly GitCommit Commit;
    public readonly List<string> Files;
    public readonly string OldWords;
    public string? Words;
    public GitFate Fate;

    public GitTidyItem(GitCommit commit, string words, List<string> files) => (Commit, OldWords, Files) = (commit, words.Trim(), files);

    public string Title => (Words ?? Commit.Subject).Split('\n')[0].Trim();
}

/// <summary>
/// Commits that are not on a server yet are put in order: moved, joined, described anew or left out, with a look at
/// what comes of it before anything is done.
/// </summary>
internal sealed class GitTidyWindow
{
    private const string DragKind = "MarGibFiles.Commit";

    private readonly Window _window;

    /// <summary>The newest first.</summary>
    private readonly List<GitTidyItem> _items;

    /// <summary>The commit below them, which stays as it is: its subject and the name of its branch.</summary>
    private readonly (string Subject, string Name)? _base;
    private readonly bool _hasServer;
    private readonly ListBox _list = new() { BorderBrush = System.Windows.Media.Brushes.Transparent, Background = System.Windows.Media.Brushes.Transparent, AllowDrop = true, Margin = new Thickness(0, 6, 0, 0) };
    private readonly StackPanel _result = new() { Margin = new Thickness(6, 8, 6, 0) };
    private readonly TextBlock _count = Ui.Note(""), _warning = Ui.Text("");
    private readonly Border _warningBar;
    private readonly Button _go;
    private bool _isAgreed;
    private (int Row, Point At)? _pressed;

    public GitTidyWindow(Window owner, string branch, List<GitTidyItem> items, (string, string)? below, bool hasServer)
    {
        (_items, _base, _hasServer) = (items, below, hasServer);
        var area = SystemParameters.WorkArea;
        _window = Ui.Dialog(owner, T("Put Unsent Commits in Order"), Math.Min(1080, area.Width - 40), Math.Min(600, area.Height - 60));
        _go = Ui.Button(_window, T("Put in Order"), () => { _isAgreed = true; _window.Close(); }, main: true);
        _go.IsDefault = false;

        // ── The commits ──

        var plain = new FrameworkElementFactory(typeof(ContentPresenter));
        var style = new Style(typeof(ListBoxItem));
        style.Setters.Add(new Setter(System.Windows.Controls.Control.TemplateProperty, new ControlTemplate(typeof(ListBoxItem)) { VisualTree = plain }));
        style.Setters.Add(new Setter(System.Windows.Controls.Control.HorizontalContentAlignmentProperty, System.Windows.HorizontalAlignment.Stretch));
        style.Setters.Add(new Setter(FrameworkElement.FocusVisualStyleProperty, null));
        _list.ItemContainerStyle = style;
        ScrollViewer.SetHorizontalScrollBarVisibility(_list, ScrollBarVisibility.Disabled);
        AutomationProperties.SetName(_list, T("Put Unsent Commits in Order"));
        _list.SelectionChanged += (_, _) => ShowChosen();
        _list.PreviewKeyDown += OnKey;
        _list.PreviewMouseLeftButtonDown += (_, e) => _pressed = !IsOnButton(e.OriginalSource) && RowAt(e.OriginalSource) is >= 0 and var row ? (row, e.GetPosition(_list)) : null;
        _list.PreviewMouseMove += (_, e) =>
        {
            if (_pressed is not var (row, at) || e.LeftButton != MouseButtonState.Pressed) return;
            var way = e.GetPosition(_list) - at;
            if (Math.Abs(way.X) < SystemParameters.MinimumHorizontalDragDistance && Math.Abs(way.Y) < SystemParameters.MinimumVerticalDragDistance) return;
            _pressed = null;
            DragDrop.DoDragDrop(_list, new DataObject(DragKind, row), DragDropEffects.Move);
        };
        _list.DragOver += (_, e) =>
        {
            e.Effects = e.Data.GetDataPresent(DragKind) ? DragDropEffects.Move : DragDropEffects.None;
            e.Handled = true;
        };
        _list.Drop += (_, e) =>
        {
            if (e.Data.GetData(DragKind) is not int from) return;
            e.Handled = true;
            int to = RowAt(e.OriginalSource);
            // Below all of them stands the one that is not moved
            Move(from, to < 0 ? _items.Count - 1 : to);
        };
        var hint = Ui.Note(T("The newest at the top. Drag a commit to move it, or press Alt+↑ and Alt+↓."));
        hint.Margin = new Thickness(6, 4, 6, 0);
        var left = new DockPanel();
        DockPanel.SetDock(hint, Dock.Top);
        left.Children.Add(hint);
        left.Children.Add(_list);

        // ── What comes of it ──

        var title = new DockPanel { Margin = new Thickness(6, 4, 6, 0) };
        DockPanel.SetDock(_count, Dock.Right);
        title.Children.Add(_count);
        title.Children.Add(Ui.Text(T("What It Will Look Like"), size: 13, bold: true));
        _warningBar = new Border { Child = _warning, Padding = new Thickness(12, 7, 12, 8), Margin = new Thickness(4, 8, 4, 0), CornerRadius = new CornerRadius(7) };
        _warningBar.SetResourceReference(Border.BackgroundProperty, "CmpDiffBg");
        AutomationProperties.SetLiveSetting(_warning, AutomationLiveSetting.Polite);
        var foot = Ui.Bottom(null, Ui.Cancel(_window), _go);
        foot.Margin = new Thickness(4, 10, 4, 2);
        var right = new DockPanel();
        foreach (var (part, side) in new (FrameworkElement, Dock)[] { (title, Dock.Top), (foot, Dock.Bottom), (_warningBar, Dock.Bottom) }) { DockPanel.SetDock(part, side); right.Children.Add(part); }
        right.Children.Add(new ScrollViewer { Content = _result, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false });

        var (commits, outcome) = (Ui.Card(left), Ui.Card(right));
        commits.Margin = new Thickness(0, 10, 8, 0);
        outcome.Margin = new Thickness(0, 10, 0, 0);
        var sides = new Grid();
        sides.ColumnDefinitions.Add(new ColumnDefinition());
        sides.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(340) });
        Grid.SetColumn(outcome, 1);
        sides.Children.Add(commits);
        sides.Children.Add(outcome);
        var name = Ui.Text(branch, size: 13, bold: true);
        name.TextWrapping = TextWrapping.NoWrap;
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        var top = new DockPanel();
        var about = Ui.Note(T("Only your commits that are not sent yet. You can always undo it."));
        about.Margin = new Thickness(16, 1, 0, 0);
        DockPanel.SetDock(about, Dock.Right);
        top.Children.Add(about);
        top.Children.Add(name);
        _window.Content = Ui.Rows(sides, top, sides);
        Show(0);
    }

    /// <summary>What was wished, the oldest first, or null when nothing is to be done.</summary>
    public List<GitEntryInOrder>? Ask()
    {
        _window.ShowDialog();
        return _isAgreed ? Enumerable.Reverse(_items).Select(i => new GitEntryInOrder(i.Commit.Id, i.Fate, i.Words)).ToList() : null;
    }

    private static bool IsOnButton(object source)
    {
        for (var at = source as DependencyObject; at != null && at is not ListBoxItem; at = Ui.Above(at)) if (at is Button) return true;
        return false;
    }

    /// <returns>-1 below the commits.</returns>
    private int RowAt(object source)
    {
        for (var at = source as DependencyObject; at != null; at = Ui.Above(at))
            if (at is ListBoxItem item) return _list.Items.IndexOf(item) is var n && n < _items.Count ? n : -1;
        return -1;
    }

    private void OnKey(object sender, System.Windows.Input.KeyEventArgs e)
    {
        int row = _list.SelectedIndex;
        if (row < 0 || row >= _items.Count) return;
        // Together with Alt the key comes as one of the system
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        bool isAlt = Keyboard.Modifiers == ModifierKeys.Alt;
        if (key == Key.Up && isAlt) Move(row, row - 1);
        else if (key == Key.Down && isAlt) Move(row, row + 1);
        else if (key == Key.F2) Describe(row);
        else return;
        e.Handled = true;
    }

    private void Move(int from, int to)
    {
        to = Math.Max(0, Math.Min(_items.Count - 1, to));
        if (from == to) return;
        var item = _items[from];
        _items.RemoveAt(from);
        _items.Insert(to, item);
        Show(to);
    }

    private void SetFate(int row, GitFate fate)
    {
        _items[row].Fate = fate;
        Show(row);
    }

    /// <summary>The commit that this one becomes a part of.</summary>
    private int TargetOf(int row) => _items.FindIndex(row + 1, i => i.Fate == GitFate.Keep);

    /// <summary>Everything anew, with the focus on one row.</summary>
    private void Show(int row)
    {
        // The oldest one that stays has nothing before it
        int oldest = _items.FindLastIndex(i => i.Fate != GitFate.Leave);
        if (oldest >= 0 && _items[oldest].Fate == GitFate.Join) _items[oldest].Fate = GitFate.Keep;
        _list.Items.Clear();
        for (int n = 0; n < _items.Count; n++) _list.Items.Add(RowOf(n, n == oldest));
        if (_base is var (subject, _))
        {
            var line = new DockPanel { Margin = new Thickness(13, 10, 13, 6) };
            var note = Ui.Note(_hasServer ? T("already on the server") : T("stays as it is"));
            note.Margin = new Thickness(12, 0, 0, 0);
            DockPanel.SetDock(note, Dock.Right);
            line.Children.Add(note);
            line.Children.Add(OneLine(Ui.Text(subject, "TextSecondary")));
            var still = new ListBoxItem { Content = line, IsEnabled = false, Focusable = false };
            AutomationProperties.SetName(still, $"{subject}, {note.Text}");
            _list.Items.Add(still);
        }
        _list.SelectedIndex = row;
        ShowResult();
        _window.Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(() =>
        {
            if (_list.SelectedItem is not ListBoxItem chosen) return;
            chosen.BringIntoView();
            chosen.Focus();
        }));
    }

    private static TextBlock OneLine(TextBlock text)
    {
        (text.TextWrapping, text.TextTrimming, text.VerticalAlignment) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, VerticalAlignment.Center);
        return text;
    }

    private ListBoxItem RowOf(int n, bool isOldest)
    {
        var item = _items[n];
        var chips = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
        void Chip(string title, Action run, bool isOn = true)
        {
            // Not in the middle of its own click, because the rows are made anew
            var chip = Ui.Button(_window, title, () => _window.Dispatcher.BeginInvoke(run));
            (chip.MinWidth, chip.Padding, chip.Margin, chip.FontSize, chip.IsEnabled) = (0, new Thickness(9, 3, 9, 4), new Thickness(6, 0, 0, 0), 12, isOn);
            chips.Children.Add(chip);
        }
        switch (item.Fate)
        {
            case GitFate.Leave: Chip(T("Bring Back"), () => SetFate(n, GitFate.Keep)); break;
            case GitFate.Join: Chip("✓ " + T("Joined with Previous"), () => SetFate(n, GitFate.Keep)); break;
            default:
                Chip(T("Reword…"), () => Describe(n));
                Chip(T("Join with Previous"), () => SetFate(n, GitFate.Join), !isOldest);
                break;
        }
        if (item.Fate != GitFate.Leave) Chip(T("Leave Out"), () => SetFate(n, GitFate.Leave));
        var name = OneLine(Ui.Text(item.Title, item.Fate == GitFate.Leave ? "TextSecondary" : "TextPrimary"));
        if (item.Fate == GitFate.Leave) name.TextDecorations = TextDecorations.Strikethrough;
        name.ToolTip = item.Words ?? item.OldWords;
        var grip = Ui.Note("⠿");
        (grip.Margin, grip.VerticalAlignment, grip.Cursor) = (new Thickness(0, 0, 9, 0), VerticalAlignment.Center, Cursors.SizeNS);
        var line = new DockPanel();
        DockPanel.SetDock(grip, Dock.Left);
        DockPanel.SetDock(chips, Dock.Right);
        foreach (UIElement part in new UIElement[] { grip, chips, name }) line.Children.Add(part);
        var card = new Border { Child = line, CornerRadius = new CornerRadius(7), BorderThickness = new Thickness(1), Padding = new Thickness(10, 6, 7, 6), Margin = new Thickness(item.Fate == GitFate.Join ? 32 : 4, 3, 4, 3) };
        card.SetResourceReference(Border.BackgroundProperty, "BgAltRow");
        var row = new ListBoxItem { Content = card };
        AutomationProperties.SetName(row, item.Title + (item.Fate switch { GitFate.Leave => ", " + T("left out|Git"), GitFate.Join => ", " + T("Joined with Previous"), _ => "" }));
        return row;
    }

    private void ShowChosen()
    {
        foreach (ListBoxItem row in _list.Items) (row.Content as Border)?.SetResourceReference(Border.BorderBrushProperty, row.IsSelected ? "AccentBlue" : "BorderSubtle");
    }

    private void ShowResult()
    {
        _result.Children.Clear();
        var kept = Enumerable.Range(0, _items.Count).Where(n => _items[n].Fate == GitFate.Keep).ToList();
        foreach (int n in kept)
        {
            var parts = Enumerable.Range(0, n).Where(i => _items[i].Fate == GitFate.Join && TargetOf(i) == n).Select(i => _items[i]).ToList();
            string about = T("Files: {0}", parts.SelectMany(p => p.Files).Concat(_items[n].Files).Distinct().Count());
            if (parts.Count > 0) about += ", " + T("together with {0}", string.Join(", ", parts.Select(p => T("“{0}”", p.Title))));
            _result.Children.Add(Dot(_items[n].Title, about, n != kept[0], _base != null || n != kept[kept.Count - 1], false));
        }
        if (_base is var (subject, name)) _result.Children.Add(Dot(subject, name == subject ? "" : name, kept.Count > 0, false, true));
        _count.Text = kept.Count == _items.Count ? "" : T("{0} instead of {1}", kept.Count, _items.Count);
        var gone = _items.Where(i => i.Fate == GitFate.Leave).Select(i => T("“{0}”", i.Title)).ToList();
        _warningBar.Visibility = gone.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        _warning.Text = gone.Count > 0 ? T("The changes from {0} will be gone from the files.", string.Join(", ", gone)) : "";
        bool isMoved = Enumerable.Range(0, _items.Count - 1).Any(n => _items[n].Commit.Parents.FirstOrDefault() != _items[n + 1].Commit.Id);
        _go.IsEnabled = isMoved || _items.Any(i => i.Fate != GitFate.Keep || i.Words != null);
    }

    /// <summary>One commit in the picture of the result.</summary>
    private static Grid Dot(string title, string about, bool hasAbove, bool hasBelow, bool isBase)
    {
        var line = new Grid();
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(22) });
        line.ColumnDefinitions.Add(new ColumnDefinition());
        void Thread(double top, double height)
        {
            var thread = new Border { Width = 2, Height = height, Margin = new Thickness(0, top, 0, 0), HorizontalAlignment = System.Windows.HorizontalAlignment.Center, VerticalAlignment = double.IsNaN(height) ? VerticalAlignment.Stretch : VerticalAlignment.Top };
            thread.SetResourceReference(Border.BackgroundProperty, "AccentBlue");
            line.Children.Add(thread);
        }
        if (hasAbove) Thread(0, 9);
        if (hasBelow) Thread(9, double.NaN);
        var bead = new Border { Width = 10, Height = 10, CornerRadius = new CornerRadius(5), BorderThickness = new Thickness(2), Margin = new Thickness(0, 4, 0, 0), HorizontalAlignment = System.Windows.HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Top };
        bead.SetResourceReference(Border.BorderBrushProperty, isBase ? "TextSecondary" : "AccentBlue");
        bead.SetResourceReference(Border.BackgroundProperty, isBase ? "BgPrimary" : "AccentBlue");
        line.Children.Add(bead);
        var words = new StackPanel { Margin = new Thickness(6, 0, 0, 14) };
        words.Children.Add(Ui.Text(title, isBase ? "TextSecondary" : "TextPrimary"));
        if (about.Length > 0) words.Children.Add(Ui.Note(about));
        Grid.SetColumn(words, 1);
        line.Children.Add(words);
        return line;
    }

    private void Describe(int row)
    {
        var item = _items[row];
        if (item.Fate != GitFate.Keep) return;
        var win = Ui.Dialog(_window, T("Reword"), 520);
        var field = Ui.Input(item.Words ?? item.OldWords);
        (field.AcceptsReturn, field.TextWrapping, field.Height, field.VerticalContentAlignment, field.VerticalScrollBarVisibility) = (true, TextWrapping.Wrap, 170, VerticalAlignment.Top, ScrollBarVisibility.Auto);
        AutomationProperties.SetName(field, T("Reword"));
        bool isDone = false;
        var change = Ui.Button(win, T("Change"), () => { isDone = true; win.Close(); }, main: true);
        change.ToolTip = MainWindow.ShowKeys("Ctrl+Enter");
        // An empty description is none
        field.TextChanged += (_, _) => change.IsEnabled = field.Text.Trim().Length > 0;
        field.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.Enter || Keyboard.Modifiers != ModifierKeys.Control || !change.IsEnabled) return;
            e.Handled = isDone = true;
            win.Close();
        };
        win.Content = Ui.Rows(null, field, Ui.Bottom(null, Ui.Cancel(win), change));
        win.Loaded += (_, _) => { field.Focus(); field.CaretIndex = field.Text.Split('\n')[0].TrimEnd('\r').Length; };
        win.ShowDialog();
        if (!isDone) return;
        string words = field.Text.Replace("\r\n", "\n").Trim();
        item.Words = words == item.OldWords.Replace("\r\n", "\n") ? null : words;
        Show(row);
    }
}
