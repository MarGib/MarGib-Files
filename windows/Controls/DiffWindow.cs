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
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>One side of a comparison: a commit, a branch or a tag; without an identifier the files on the disk.</summary>
internal sealed class GitVersion
{
    public GitVersion(string? id, string title) => (Id, Title) = (id, title);
    public string? Id { get; }
    public string Title { get; }

    public static GitVersion Disk => new(null, T("Files on the disk, now"));
    public static GitVersion Of(GitCommit commit) => new(commit.Id, $"{commit.ShortId}  {commit.Subject}");
    public static GitVersion Of(GitReference reference) => new(reference.Full, reference.Shown);
}

/// <summary>The window for every comparison of the program: versions in a repository, and any two text files.</summary>
internal sealed class DiffWindow : Window
{
    private static DiffWindow? _shown;

    private GitState? _state;
    private GitVersion _before = GitVersion.Disk, _after = GitVersion.Disk;
    private (string Left, string Right) _pair, _names;

    /// <summary>Instead of files: two texts that were read already.</summary>
    private (byte[] Left, byte[] Right)? _contents;
    private string _path = "";
    private HashSet<string>? _only;
    private string? _wanted;
    private int _load;

    private readonly Button _pickBefore, _pickAfter, _swap, _layout, _edit, _previous, _next;
    private readonly CheckBox _space = new() { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(14, 0, 0, 0) };
    private readonly TextBlock _name = Ui.Text("", size: 13.5, bold: true), _added = Ui.Text("", "AccentGreen", 13, true), _removed = Ui.Text("", "AccentRed", 13, true), _place = Ui.Note(""), _about = Ui.Note("");
    private readonly ListBox _files = GitRow.List(T("Files|Git"));
    private readonly DiffView _view = new();
    private readonly ColumnDefinition _filesColumn = new(), _splitColumn = new();
    private readonly DockPanel _findBar = new() { Margin = new Thickness(6, 0, 6, 8), Visibility = Visibility.Collapsed };
    private readonly TextBox _find = Ui.Input(width: 260);
    private readonly TextBlock _found = Ui.Note("");

    // ── Ways to open it ──

    /// <summary>Two versions of a repository. Of one of them, or of both, only a part can be asked for.</summary>
    /// <param name="path">A file or a folder; empty for everything.</param>
    /// <param name="only">Paths of files that were chosen one by one.</param>
    /// <param name="wanted">The file to begin with.</param>
    /// <param name="about">Something to know about both versions.</param>
    public static void Open(GitState state, GitVersion before, GitVersion after, string path = "", IEnumerable<string>? only = null, string? wanted = null, string about = "")
    {
        var window = Ready();
        (window._state, window._before, window._after, window._path, window._wanted) = (state, before, after, path, wanted ?? path);
        window._only = only == null ? null : new HashSet<string>(only, StringComparer.OrdinalIgnoreCase);
        window._about.Text = about;
        window.Bring();
    }

    /// <summary>Two files of this computer. Those that came from somewhere else are shown under their own names.</summary>
    /// <param name="over">The question that it is opened from.</param>
    public static void Open(string left, string right, string leftName, string rightName, Window? over = null)
    {
        var window = Ready(over);
        (window._state, window._pair, window._names, window._only, window._about.Text, window._contents) = (null, (left, right), (leftName, rightName), null, "", null);
        window.Bring();
    }

    public static void Open(byte[] left, byte[] right, string leftName, string rightName)
    {
        Open("", "", leftName, rightName);
        _shown!._contents = (left, right);
    }

    private static DiffWindow Ready(Window? over = null)
    {
        // It belongs to the window that it is opened from, which gets the keys back. In the main window they could delete files
        over ??= System.Windows.Application.Current.Windows.OfType<Window>().FirstOrDefault(w => w.IsActive && w is not DiffWindow) ?? _shown?.Owner ?? System.Windows.Application.Current.MainWindow;
        // One that was open before a question cannot be used while the question waits
        if (_shown != null && _shown.Owner != over) _shown.Close();
        if (_shown != null) return _shown;
        _shown = new DiffWindow(over);
        _shown.Closed += (_, _) => _shown = null;
        return _shown;
    }

    private void Bring()
    {
        if (!IsVisible) Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
        _ = ReloadAsync();
    }

    // ── The window ──

    private DiffWindow(Window owner)
    {
        Owner = owner;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var area = SystemParameters.WorkArea;
        (MinWidth, MinHeight) = (760, 460);
        (Width, Height) = (Math.Min(1240, area.Width), Math.Min(760, area.Height));
        SetResourceReference(FontFamilyProperty, "TextFont");
        SetResourceReference(BackgroundProperty, "BgCard");
        SetResourceReference(ForegroundProperty, "TextPrimary");
        ThemeService.UseDialogColors(this);
        EditorService.LoadLanguages();

        Button Small(object content, Action action, string? hint = null)
        {
            var b = Ui.Button(this, "", action);
            (b.Content, b.MinWidth, b.Padding, b.Margin, b.ToolTip) = (content, 0, new Thickness(11, 5, 11, 6), new Thickness(6, 0, 0, 0), hint);
            b.VerticalAlignment = VerticalAlignment.Center;
            if (hint != null) AutomationProperties.SetName(b, hint);
            return b;
        }
        _pickBefore = Small("", () => _ = PickAsync(true));
        _pickAfter = Small("", () => _ = PickAsync(false));
        _swap = Small("⇄", Swap, T("Swap the sides"));
        _layout = Small("", () => { GitOptions.SideBySide = !_view.IsSideBySide; GitOptions.Tell(); FitLayout(); });
        _edit = Small(T("Edit") + "  F4", EditFile);
        _previous = Small("↑", () => Step(-1), T("Previous difference") + " (Shift+Enter)");
        _next = Small("↓", () => Step(1), T("Next difference") + " (Enter)");
        _space.Content = T("Ignore Spaces");
        _space.Click += (_, _) => _view.IgnoresSpace = _space.IsChecked == true;

        // ── Which versions, and how they are shown ──

        var top = new DockPanel { Margin = new Thickness(16, 12, 16, 10) };
        var right = new StackPanel { Orientation = Orientation.Horizontal };
        right.Children.Add(_space);
        right.Children.Add(_layout);
        DockPanel.SetDock(right, Dock.Right);
        top.Children.Add(right);
        var versions = new Grid { HorizontalAlignment = HorizontalAlignment.Left };
        foreach (var width in new[] { GridLength.Auto, new GridLength(1, GridUnitType.Star), GridLength.Auto, GridLength.Auto, new GridLength(1, GridUnitType.Star) }) versions.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
        int column = 0;
        foreach (UIElement part in new UIElement[] { Label(T("Before|versions")), _pickBefore, _swap, Label(T("After|versions")), _pickAfter }) { Grid.SetColumn(part, column++); versions.Children.Add(part); }
        top.Children.Add(versions);

        static TextBlock Label(string text)
        {
            var label = Ui.Note(text);
            (label.VerticalAlignment, label.Margin, label.TextWrapping) = (VerticalAlignment.Center, new Thickness(8, 0, 0, 0), TextWrapping.NoWrap);
            return label;
        }

        // ── The file ──

        foreach (var t in new[] { _name, _added, _removed, _place }) (t.VerticalAlignment, t.TextWrapping, t.Margin) = (VerticalAlignment.Center, TextWrapping.NoWrap, new Thickness(t == _name ? 0 : 12, 0, 0, 0));
        _name.TextTrimming = TextTrimming.CharacterEllipsis;
        var head = new DockPanel { Margin = new Thickness(6, 2, 2, 8), Height = 32 };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (UIElement part in new UIElement[] { _place, _previous, _next, _edit }) buttons.Children.Add(part);
        DockPanel.SetDock(buttons, Dock.Right);
        head.Children.Add(buttons);
        head.Children.Add(Ui.NameAndNumbers(_name, _added, _removed));

        _found.VerticalAlignment = VerticalAlignment.Center;
        _found.Margin = new Thickness(12, 0, 0, 0);
        AutomationProperties.SetName(_find, T("Find"));
        _find.TextChanged += (_, _) => Find(0);
        _findBar.Children.Add(_find);
        _findBar.Children.Add(_found);

        var body = new DockPanel();
        foreach (var part in new UIElement[] { head, _findBar }) { DockPanel.SetDock(part, Dock.Top); body.Children.Add(part); }
        body.Children.Add(_view);

        var list = new DockPanel();
        _about.Margin = new Thickness(6, 4, 6, 8);
        DockPanel.SetDock(_about, Dock.Top);
        list.Children.Add(_about);
        list.Children.Add(_files);
        var main = new Grid { Margin = new Thickness(16, 0, 16, 16) };
        main.ColumnDefinitions.Add(_filesColumn);
        main.ColumnDefinitions.Add(_splitColumn);
        main.ColumnDefinitions.Add(new ColumnDefinition { MinWidth = 300 });
        var splitter = new GridSplitter { Width = 8, HorizontalAlignment = HorizontalAlignment.Stretch };
        splitter.DragCompleted += (_, _) => { GitOptions.DiffFilesWidth = _filesColumn.ActualWidth; GitOptions.Tell(); };
        column = 0;
        foreach (UIElement part in new UIElement[] { Ui.Card(list), splitter, Ui.Card(body) }) { Grid.SetColumn(part, column++); main.Children.Add(part); }

        var root = new DockPanel();
        DockPanel.SetDock(top, Dock.Top);
        root.Children.Add(top);
        root.Children.Add(main);
        Content = root;

        _files.SelectionChanged += (_, _) => _ = ShowFileAsync();
        _view.Changed += ShowPlace;
        SizeChanged += (_, _) => FitLayout();
        PreviewKeyDown += OnKey;
        Activated += (_, _) => { if (_wasLeft) { _wasLeft = false; _ = ShowFileAsync(); } };
        Deactivated += (_, _) => _wasLeft = true;
        FitLayout();
    }

    private bool _wasLeft;

    /// <summary>Two columns need some width, unless the user has decided.</summary>
    private void FitLayout()
    {
        _view.IsSideBySide = GitOptions.SideBySide ?? (ActualWidth > 0 ? ActualWidth : Width) >= 1000;
        _layout.Content = T(_view.IsSideBySide ? "One Column" : "Side by Side");
    }

    private bool HasDisk => _state == null || _before.Id == null || _after.Id == null;

    // ── Loading ──

    private async Task ReloadAsync()
    {
        int load = ++_load;
        bool isGit = _state != null;
        (_pickBefore.IsEnabled, _pickAfter.IsEnabled) = (isGit, isGit);
        (_pickBefore.Content, _pickAfter.Content) = isGit ? (Short(_before.Title), Short(_after.Title)) : (Short(_names.Left), Short(_names.Right));
        (_pickBefore.ToolTip, _pickAfter.ToolTip) = isGit ? (_before.Title, _after.Title) : (_names.Left, _names.Right);
        Title = isGit ? $"{T("Differences")} — {_state!.Name}" : _contents == null ? $"{Path.GetFileName(_pair.Left)} ↔ {Path.GetFileName(_pair.Right)}" : $"{_names.Left} ↔ {_names.Right}";
        List<GitChange> files;
        if (_state?.Repository is { } repository)
        {
            var (before, after, path) = (_before.Id, _after.Id, _path);
            try { files = await Task.Run(() => repository.Files(before, after, path)); }
            catch (Exception ex) when (ex is GitException or IOException or UnauthorizedAccessException)
            {
                if (load != _load) return;
                _files.ItemsSource = null;
                ShowFiles(0);
                _view.Clear(ex is GitException { Reason: not GitReason.Unknown } known ? GitService.TextOf(_state, known) : ex.Message);
                return;
            }
        }
        else files = isGit ? new() : new() { new GitChange { Path = _contents == null ? Path.GetFileName(_pair.Right) : _names.Right, Sign = GitSign.Changed } };
        if (load != _load) return;
        if (_only != null) files = files.Where(f => _only.Contains(f.Path) || _only.Any(o => f.Path.StartsWith(o + "/", StringComparison.OrdinalIgnoreCase))).ToList();
        string? wanted = _wanted ?? (_files.SelectedItem as GitChange)?.Path;
        _wanted = null;
        ShowFiles(files.Count);
        _files.ItemsSource = files;
        _files.SelectedItem = files.Find(f => f.Path.Equals(wanted, StringComparison.OrdinalIgnoreCase)) ?? files.FirstOrDefault();
        if (files.Count == 0) { ShowName(null); _view.Clear(T("There are no changed lines.")); }
        else _files.ScrollIntoView(_files.SelectedItem);
    }

    private static string Short(string title) => title.Length > 46 ? title.Substring(0, 45) + "…" : title;

    /// <summary>The list goes when there is nothing to choose from.</summary>
    private void ShowFiles(int count)
    {
        bool shows = count > 1 || _about.Text.Length > 0;
        _filesColumn.Width = new GridLength(shows ? GitOptions.DiffFilesWidth : 0);
        _filesColumn.MinWidth = shows ? 150 : 0;
        _about.Visibility = _about.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        _splitColumn.Width = new GridLength(shows ? 8 : 0);
    }

    private void ShowName(GitChange? file)
    {
        _name.Text = file == null ? "" : file.From != null ? $"{file.From} → {file.Path}" : file.Path;
        _name.ToolTip = _name.Text;
        _edit.Visibility = file != null && (_state == null ? _pair.Right == _names.Right : _after.Id == null) && file.Sign != GitSign.Deleted ? Visibility.Visible : Visibility.Collapsed;
    }

    private async Task ShowFileAsync()
    {
        if (_files.SelectedItem is not GitChange file) return;
        ShowName(file);
        if (_state?.Repository is { } repository)
        {
            var (before, after) = (_before.Id, _after.Id);
            await _view.ShowAsync(file, () => repository.Read(before, after, file), () => repository.Diff(before, after, file));
        }
        else if (_state == null)
        {
            var ((left, right), contents) = (_pair, _contents);
            await _view.ShowAsync(file, () =>
            {
                if (contents is var (x, y)) return new GitPair { Before = x, After = y, SizeBefore = x.Length, SizeAfter = y.Length };
                foreach (string f in new[] { left, right }) if (new FileInfo(f).Length > GitPair.Largest) throw new IOException(T("This file is too large to be compared: {0}", f));
                byte[] a = File.ReadAllBytes(left), b = File.ReadAllBytes(right);
                return new GitPair { Before = a, After = b, SizeBefore = a.Length, SizeAfter = b.Length };
            }, () => new GitDiff());
        }
        if (_findBar.Visibility == Visibility.Visible) Find(0);
    }

    private void ShowPlace()
    {
        _added.Text = _view.Added > 0 ? "+" + _view.Added : "";
        _removed.Text = _view.Removed > 0 ? "−" + _view.Removed : "";
        _place.Text = _view.Places == 0 ? "" : _view.Place < 0 ? T("Differences: {0}", _view.Places) : T("Difference {0} of {1}", _view.Place + 1, _view.Places);
        _previous.IsEnabled = _next.IsEnabled = _view.Places > 0 || _files.Items.Count > 1;
    }

    // ── What can be done ──

    /// <summary>After the last difference comes the next file.</summary>
    private async void Step(int by)
    {
        if (_view.Step(by)) return;
        int next = _files.SelectedIndex + by;
        if (next < 0 || next >= _files.Items.Count) return;
        _files.SelectedIndex = next;
        _files.ScrollIntoView(_files.SelectedItem);
        await ShowFileAsync();
        _view.Step(by);
    }

    private void Swap()
    {
        if (_state == null) (_pair, _names, _contents) = ((_pair.Right, _pair.Left), (_names.Right, _names.Left), _contents is var (x, y) ? (y, x) : null); else (_before, _after) = (_after, _before);
        _about.Text = "";
        _ = ReloadAsync();
    }

    private async Task PickAsync(bool isBefore)
    {
        if (_state is not { } state) return;
        // Only one side can be the disk
        if (await GitService.PickVersionAsync(this, state, (isBefore ? _after : _before).Id != null) is not { } picked) return;
        if (isBefore) _before = picked; else _after = picked;
        _about.Text = "";
        await ReloadAsync();
    }

    private void EditFile()
    {
        if (_edit.Visibility != Visibility.Visible || _files.SelectedItem is not GitChange file) return;
        EditorService.OpenEditor(this, _state?.Place.Full(file.Path) ?? _pair.Right);
        _state?.Ask(now: true);
        _ = ShowFileAsync();
    }

    private void Find(int by)
    {
        var (at, count) = _view.Find(_find.Text, by);
        _found.Text = _find.Text.Length == 0 ? "" : count == 0 ? T("Nothing was found.") : T("{0} of {1}", at, count);
    }

    private void OnKey(object sender, KeyEventArgs e)
    {
        var mods = Keyboard.Modifiers;
        bool isSearching = _findBar.Visibility == Visibility.Visible;
        switch (e.Key)
        {
            case Key.Escape when isSearching: _findBar.Visibility = Visibility.Collapsed; _view.Find("", 0); _view.Focus(); break;
            case Key.Escape: Close(); break;
            case Key.W when mods == ModifierKeys.Control: Close(); break;
            case Key.Enter when _find.IsKeyboardFocused: Find(mods == ModifierKeys.Shift ? -1 : 1); break;
            case Key.Enter when Keyboard.FocusedElement is not Button && mods is ModifierKeys.None or ModifierKeys.Shift: Step(mods == ModifierKeys.Shift ? -1 : 1); break;
            case Key.F3: if (isSearching) Find(mods == ModifierKeys.Shift ? -1 : 1); else Step(mods == ModifierKeys.Shift ? -1 : 1); break;
            case Key.F when mods == ModifierKeys.Control: _findBar.Visibility = Visibility.Visible; _find.Focus(); _find.SelectAll(); break;
            case Key.F4 when mods == ModifierKeys.None: EditFile(); break;
            case Key.F5: _ = ReloadAsync(); break;
            default: return;
        }
        e.Handled = true;
    }
}
