using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using MarGibFiles.Editing;
using MarGibFiles.Git;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Image = System.Windows.Controls.Image;
using ListBox = System.Windows.Controls.ListBox;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles.Controls;

/// <summary>A row in the list of files with a conflict.</summary>
internal sealed class GitConflictRow
{
    public GitConflicted File = null!;
    public bool IsSolved;
    public override string ToString() => $"{File.Path}, {(IsSolved ? T("solved|Git") : T("conflict|Git"))}";
}

/// <summary>
/// Files in which both sides have changed the same lines: the two versions, and below them what becomes of the file.
/// A strip above says what is under way, and leads back to where it began.
/// </summary>
internal sealed class GitConflictView
{
    private readonly GitWindow _window;
    private readonly GitState _state;
    private readonly TextBlock _words = Ui.Text(""), _name = Ui.Text("", size: 13, bold: true), _count = Ui.Note(""), _note = Ui.Note(""), _solved = Ui.Note("");
    private readonly Button _abort, _both, _next, _ready;
    private readonly ListBox _list = GitRow.List(T("Files with a Conflict"));
    private readonly TextBlock[] _sideNames = { Ui.Note(""), Ui.Note("") };
    private readonly Button[] _takes;
    private readonly CodeView[] _sides = { new(), new() };
    private readonly CodeView _result = new() { IsReadOnly = false };
    private readonly StackPanel _tools = new() { Orientation = Orientation.Horizontal };
    private readonly DockPanel _head, _foot;
    private readonly Grid _text = new(), _whole = new();

    private GitStanding? _standing;

    /// <summary>With those that are solved already.</summary>
    private List<GitConflictRow> _files = new();
    private (GitConflicted File, GitMerged? Merged)? _shown;
    private GitSolution? _solution;
    private int _current, _load, _fileLoad;
    private bool _isEdited, _isWorking, _isMoving;

    public readonly Border Strip;
    public readonly Grid Root = new() { Visibility = Visibility.Collapsed };

    /// <summary>There is nothing to decide any more.</summary>
    public event Action? Ended;
    public event Action? Changed;

    public GitConflictView(GitWindow window, GitState state)
    {
        (_window, _state) = (window, state);

        // ── What is under way ──

        _abort = Small(Ui.Button(window, T("Break Off and Return"), () => _ = BreakOffAsync()));
        _abort.VerticalAlignment = VerticalAlignment.Center;
        var strip = new DockPanel();
        DockPanel.SetDock(_abort, Dock.Right);
        strip.Children.Add(_abort);
        _words.VerticalAlignment = VerticalAlignment.Center;
        strip.Children.Add(_words);
        Strip = new Border { Child = strip, Padding = new Thickness(14, 6, 8, 7), Margin = new Thickness(16, 0, 16, 8), CornerRadius = new CornerRadius(7), Visibility = Visibility.Collapsed };
        Strip.SetResourceReference(Border.BackgroundProperty, "CmpDiffBg");
        AutomationProperties.SetLiveSetting(_words, AutomationLiveSetting.Polite);

        // ── The files ──

        _list.SelectionChanged += (_, _) => _ = ShowFileAsync();
        _list.Margin = new Thickness(-4, 6, -4, -4);
        var title = Ui.Note(T("Files with a Conflict"));
        title.Margin = new Thickness(6, 4, 6, 0);
        var left = new DockPanel();
        DockPanel.SetDock(title, Dock.Top);
        left.Children.Add(title);
        left.Children.Add(_list);

        // ── One of them ──

        _tools.Children.Add(Small(Ui.Button(window, T("Mine Everywhere"), () => Decide(true, GitDecision.Mine))));
        _tools.Children.Add(Small(Ui.Button(window, T("The Other Everywhere"), () => Decide(true, GitDecision.Other))));
        _tools.Children.Add(Small(Ui.Button(window, T("Open in the Editor"), Edit)));
        _head = new DockPanel { Margin = new Thickness(6, 0, 0, 8), MinHeight = 28 };
        DockPanel.SetDock(_tools, Dock.Right);
        _head.Children.Add(_tools);
        _head.Children.Add(Ui.NameAndNumbers(_name, _count));
        _takes = new[] { Small(Ui.Button(window, "", () => Decide(false, GitDecision.Mine))), Small(Ui.Button(window, "", () => Decide(false, GitDecision.Other))) };
        _both = Small(Ui.Button(window, "", () => Decide(false, GitDecision.Both)));
        _next = Small(Ui.Button(window, T("Next Conflict"), GoToNext));
        _next.ToolTip = MainWindow.ShowKeys("F7");
        var sides = Halves();
        for (int n = 0; n < 2; n++)
        {
            var side = new DockPanel { Margin = new Thickness(n == 0 ? 0 : 4, 0, n == 0 ? 4 : 0, 0) };
            var head = Head(Ui.Text(NameOf(n), bold: true), _sideNames[n], _takes[n]);
            DockPanel.SetDock(head, Dock.Top);
            side.Children.Add(head);
            side.Children.Add(Framed(_sides[n]));
            Grid.SetColumn(side, n);
            sides.Children.Add(side);
            AutomationProperties.SetName(_sides[n], NameOf(n));
            var (view, other) = (_sides[n], _sides[1 - n]);
            view.Scrolled += () =>
            {
                if (_isMoving) return;
                _isMoving = true;
                other.Scroll = view.Scroll;
                _isMoving = false;
            };
        }
        var both = new StackPanel { Orientation = Orientation.Horizontal };
        both.Children.Add(_both);
        both.Children.Add(_next);
        var below = new DockPanel { Margin = new Thickness(0, 8, 0, 0) };
        var resultHead = Head(Ui.Text(T("Result"), bold: true), Ui.Note(T("you can write here")), both);
        DockPanel.SetDock(resultHead, Dock.Top);
        below.Children.Add(resultHead);
        below.Children.Add(Framed(_result));
        AutomationProperties.SetName(_result, T("Result"));
        _result.Edited += () => { _isEdited = true; Look(); };
        _result.Moved += FollowCaret;
        foreach (var view in new[] { _sides[0], _sides[1], _result })
        {
            (view.ShowsColors, view.TextSize) = (EditorOptions.ShowsColors, EditorOptions.TextSize);
            view.TextSizeChanged += () => { foreach (var other in new[] { _sides[0], _sides[1], _result }) if (other != view) other.TextSize = view.TextSize; };
        }
        _text.RowDefinitions.Add(new RowDefinition());
        _text.RowDefinitions.Add(new RowDefinition());
        Grid.SetRow(below, 1);
        _text.Children.Add(sides);
        _text.Children.Add(below);

        _ready = Ui.Button(window, T("Done, Next File"), () => _ = FinishFileAsync(), main: true);
        _ready.IsDefault = false;
        _ready.ToolTip = MainWindow.ShowKeys("Ctrl+Enter");
        _foot = new DockPanel { Margin = new Thickness(6, 9, 0, 0) };
        DockPanel.SetDock(_ready, Dock.Right);
        _note.VerticalAlignment = VerticalAlignment.Center;
        _foot.Children.Add(_ready);
        _foot.Children.Add(_note);
        (_solved.HorizontalAlignment, _solved.VerticalAlignment) = (HorizontalAlignment.Center, VerticalAlignment.Center);
        var middle = new Grid();
        foreach (UIElement part in new UIElement[] { _text, _whole, _solved }) middle.Children.Add(part);
        var right = new DockPanel();
        DockPanel.SetDock(_head, Dock.Top);
        DockPanel.SetDock(_foot, Dock.Bottom);
        foreach (UIElement part in new UIElement[] { _head, _foot, middle }) right.Children.Add(part);

        Root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(230) });
        Root.ColumnDefinitions.Add(new ColumnDefinition());
        var (files, file) = (Ui.Card(left), Ui.Card(right));
        files.Margin = new Thickness(0, 0, 8, 0);
        Grid.SetColumn(file, 1);
        Root.Children.Add(files);
        Root.Children.Add(file);
    }

    private static string NameOf(int side) => side == 0 ? T("Mine|side") : T("The Other|side");

    private static Button Small(Button button)
    {
        (button.MinWidth, button.Padding, button.IsDefault) = (0, new Thickness(11, 4, 11, 5), false);
        return button;
    }

    private static Grid Halves()
    {
        var both = new Grid();
        both.ColumnDefinitions.Add(new ColumnDefinition());
        both.ColumnDefinitions.Add(new ColumnDefinition());
        return both;
    }

    private static Border Framed(UIElement view)
    {
        var frame = new Border { Child = view, BorderThickness = new Thickness(1) };
        frame.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");
        return frame;
    }

    /// <summary>A name, something quieter that may be cut, and buttons.</summary>
    private static DockPanel Head(TextBlock name, TextBlock about, UIElement buttons)
    {
        var head = new DockPanel { Margin = new Thickness(6, 0, 0, 5), MinHeight = 28 };
        DockPanel.SetDock(buttons, Dock.Right);
        head.Children.Add(buttons);
        (name.VerticalAlignment, about.VerticalAlignment, about.Margin) = (VerticalAlignment.Center, VerticalAlignment.Center, new Thickness(12, 0, 0, 0));
        (about.TextWrapping, about.TextTrimming) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis);
        DockPanel.SetDock(name, Dock.Left);
        head.Children.Add(name);
        head.Children.Add(about);
        return head;
    }

    public bool IsShown => Root.Visibility == Visibility.Visible;
    public bool IsOpen => _standing != null;

    /// <summary>All files are solved, and Git can go on.</summary>
    public bool IsReady => _standing is { What: { } what } && !_isWorking && _files.All(f => f.IsSolved) && _state.Repository?.CanEnd(what) == true;

    public void Focus() { if (_list.SelectedItem != null) Ui.FocusRow(_list); else _abort.Focus(); }

    public void FocusNext()
    {
        var parts = new List<(UIElement Part, Action Focus)> { (_list, Focus), (_sides[0], () => _sides[0].Focus()), (_result, () => _result.Focus()) };
        int now = parts.FindIndex(p => p.Part.IsKeyboardFocusWithin);
        parts[_solution == null ? 0 : (now + 1) % parts.Count].Focus();
    }

    // ── What is under way ──

    /// <summary>After the state of the repository was read again.</summary>
    public async Task RefreshAsync(bool mayStand)
    {
        int load = ++_load;
        if (!mayStand || _state.Repository is not { } repository) { Set(null, new()); return; }
        try
        {
            var (standing, files) = await Task.Run(() => (repository.Standing(), repository.Conflicted()));
            if (load == _load && !_isWorking) Set(standing, files);
        }
        catch (Exception ex) when (ex is GitException or IOException or UnauthorizedAccessException) { } // the state tells it already
    }

    private void Set(GitStanding? standing, List<GitConflicted> files)
    {
        var was = _standing;
        _standing = standing;
        Strip.Visibility = standing != null ? Visibility.Visible : Visibility.Collapsed;
        if (standing == null)
        {
            _files = new();
            Forget();
            _list.ItemsSource = null;
            if (was != null) Ended?.Invoke();
            return;
        }
        // Solved ones stay in the list with their sign, until the next step begins
        bool isSameStep = was != null && was.What == standing.What && was.Turn == standing.Turn;
        var all = files.Select(f => new GitConflictRow { File = f }).ToList();
        if (isSameStep) all.AddRange(_files.Where(b => files.All(f => f.Path != b.File.Path)).Select(b => new GitConflictRow { File = b.File, IsSolved = true }));
        all = all.OrderBy(f => f.File.Path, StringComparer.OrdinalIgnoreCase).ToList();
        bool isSame = isSameStep && all.Count == _files.Count && all.Zip(_files, (a, b) => a.File.Path == b.File.Path && a.IsSolved == b.IsSolved).All(x => x);
        _files = all;
        ShowWords();
        ShowList(!isSame);
        Changed?.Invoke();
    }

    private void ShowList(bool isOther)
    {
        string? path = (_list.SelectedItem as GitConflictRow)?.File.Path;
        var next = _files.Find(f => !f.IsSolved && f.File.Path == path) ?? _files.Find(f => !f.IsSolved);
        bool hadFocus = _list.IsKeyboardFocusWithin || Root.IsKeyboardFocusWithin && next?.File.Path != path;
        _list.ItemsSource = _files;
        _list.SelectedItem = next;
        if (next == null) Forget();
        else if (hadFocus && isOther && IsShown) Ui.FocusRow(_list);
        _head.Visibility = _foot.Visibility = next == null ? Visibility.Collapsed : Visibility.Visible;
        _solved.Visibility = next == null ? Visibility.Visible : Visibility.Collapsed;
        _solved.Text = IsReady ? T("Everything is solved. Finish it with the button at the top.") : "";
        if (next == null) _text.Visibility = _whole.Visibility = Visibility.Collapsed;
    }

    private void Forget()
    {
        _fileLoad++;
        (_shown, _solution, _isEdited) = (null, null, false);
    }

    private void ShowWords()
    {
        if (_standing is not { } standing) return;
        var (mine, other) = (standing.Mine, standing.Other);
        string what = standing.What switch
        {
            Unfinished.Merge => T("The branch {0} is being merged into {1}.", other, mine),
            Unfinished.Rebase when other.Length == 0 => T("The commits of {0} are being put in order.", mine),
            Unfinished.Rebase => T("{0} is being moved onto {1}.", mine, other),
            Unfinished.CherryPick => T("The commit “{0}” is being taken over.", other),
            Unfinished.Revert => T("The commit “{0}” is being reverted.", other),
            Unfinished.Bisect => T("A search for a commit is under way (bisect). Finish it in the terminal."),
            _ => T("Changes that were put aside are coming back.")
        };
        bool canEnd = _state.Repository?.CanEnd(standing.What) == true;
        if (!canEnd && standing.What != Unfinished.Bisect) what = T("Something is unfinished here: {0}. Finish it in a terminal first.", GitService.NameOf(standing.What));
        if (standing.Turn is var (now, all) && all > 1) what += " " + T("Commit {0} of {1}.", now, all);
        if (_files.Count > 0) what += " " + T("Solved files: {0} of {1}. Nothing gets lost.", _files.Count(f => f.IsSolved), _files.Count);
        _words.Text = what;
        _abort.Visibility = canEnd ? Visibility.Visible : Visibility.Collapsed;
        _sideNames[0].Text = mine.Length > 0 ? mine : T("put aside");
        _sideNames[1].Text = other;
    }

    private async Task BreakOffAsync()
    {
        if (_standing is not { } standing || _isWorking) return;
        string question = !standing.IsOwn && standing.What != null ? T("Another program has begun this. Everything goes back to the state before it, and what was solved until now is gone.")
            : _isEdited || _files.Any(f => f.IsSolved) ? T("Everything goes back to the state before, and what was solved until now is gone.") : "";
        if (question.Length > 0 && !DialogsService.ShowConfirm(_window, T("Break Off and Return"), question, yes: T("Break Off"))) return;
        await EndAsync(r => r.Abort(GitService.Trash), T("Everything is as it was before."), false);
    }

    /// <summary>Goes on after the last file is solved.</summary>
    public Task FinishAsync() => _standing is not { } standing ? Task.CompletedTask
        : EndAsync(r => r.Finish(), standing.What != null ? T("Finished.") : T("The changes are back. They are also still put aside."), standing.What != null);

    private async Task EndAsync(Func<GitRepository, GitReturn> run, string words, bool canUndo)
    {
        if (_isWorking) return;
        var back = GitReturn.Whole;
        if (!await WorkAsync(r => back = run(r))) return;
        await RefreshAsync(_state.Place.Unfinished != null || back == GitReturn.Conflict);
        GitService.TellAfter(_window, _state, back, words, canUndo);
    }

    /// <summary>What was written stays on the screen as long as Git works.</summary>
    private async Task<bool> WorkAsync(Action<GitRepository> work)
    {
        _isWorking = _window.IsEnabled;
        _window.IsEnabled = false;
        try { return await GitService.WorkAsync(_window, _state, (r, _, _) => work(r)); }
        finally
        {
            _isWorking = false;
            _window.IsEnabled = true;
        }
    }

    // ── One file ──

    private GitConflicted? Chosen => _list.SelectedItem is GitConflictRow { IsSolved: false } row ? row.File : null;

    private async Task ShowFileAsync()
    {
        if (_list.SelectedItem is GitConflictRow { IsSolved: true })
        {
            // Nothing is left to choose there
            _list.SelectedItem = _files.Find(f => !f.IsSolved && f.File.Path == _shown?.File.Path) ?? _files.Find(f => !f.IsSolved);
            return;
        }
        if (Chosen is not { } file || _state.Repository is not { } repository) return;
        int load = ++_fileLoad;
        GitMerged? merged;
        byte[]?[] contents = new byte[]?[2];
        try
        {
            merged = await Task.Run(() =>
            {
                var text = repository.Merged(file);
                if (text == null && !file.IsRepository) for (int n = 0; n < 2; n++) contents[n] = file.Of((GitSide)n) is { } version ? repository.Contents(version) : null;
                return text;
            });
        }
        catch (Exception ex) when (ex is GitException or IOException or UnauthorizedAccessException)
        {
            if (load == _fileLoad) _note.Text = ex is GitException problem ? GitService.TextOf(_state, problem) : ex.Message;
            return;
        }
        if (load != _fileLoad) return;
        // What was chosen and written so far stays, as long as nobody else has changed the file
        if (_shown is var (shown, before) && shown.Path == file.Path && shown.Mine?.Id == file.Mine?.Id && shown.Other?.Id == file.Other?.Id && (merged == null ? before == null : before?.IsSame(merged) == true))
        {
            _shown = (file, merged);
            return;
        }
        _shown = (file, merged);
        _isEdited = false;
        _name.Text = file.Path;
        _name.ToolTip = file.Path;
        _solved.Visibility = Visibility.Collapsed;
        (_text.Visibility, _whole.Visibility) = merged != null ? (Visibility.Visible, Visibility.Collapsed) : (Visibility.Collapsed, Visibility.Visible);
        _tools.Visibility = _ready.Visibility = _text.Visibility;
        if (merged != null) ShowText(file, merged); else ShowWhole(file, contents);
    }

    private void ShowText(GitConflicted file, GitMerged merged)
    {
        var solution = _solution = new GitSolution(merged.Pieces);
        string name = file.Path.Substring(file.Path.LastIndexOf('/') + 1);
        var grammar = Syntax.Detect(name, solution.Document[0]);
        _sides[0].ShowDiff(solution.Mine, grammar, CodeView.Side.Before);
        _sides[1].ShowDiff(solution.Other, grammar, CodeView.Side.After);
        _result.Document = solution.Document;
        _result.Grammar = grammar;
        _current = 0;
        Look();
        // The sizes are known only then
        _window.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Loaded, new Action(() => { if (_solution == solution) ShowSpot(true); }));
    }

    /// <summary>What was decided is seen from the text.</summary>
    private void Look()
    {
        if (_solution is not { } solution) return;
        solution.Look();
        _sides[0].ShowBands(solution.Spots.Select(s => (s.SideFrom, s.SideTo, "AccentBlue")).ToList(), _current);
        _sides[1].ShowBands(solution.Spots.Select(s => (s.SideFrom, s.SideTo, "AccentAmber")).ToList(), _current);
        _result.ShowBands(solution.Spots.Select(s => (s.From, s.To, s.Decision == GitDecision.None ? "AccentAmber" : "AccentGreen")).ToList(), _current);
        _count.Text = solution.Spots.Count == 0 ? T("solved in another program") : T("conflict {0} of {1}", _current + 1, solution.Spots.Count);
        var decision = solution.Spots.ElementAtOrDefault(_current)?.Decision;
        foreach (var (button, own, title) in new[] { (_takes[0], GitDecision.Mine, T("Take Mine")), (_takes[1], GitDecision.Other, T("Take the Other")), (_both, GitDecision.Both, T("Take Both")) })
        {
            button.Content = decision == own ? "✓ " + title : title;
            button.IsEnabled = decision != null;
        }
        _next.IsEnabled = solution.Spots.Count > 1;
        _ready.IsEnabled = solution.IsDone;
        _note.Text = solution.IsDone ? "" : T("The file is done when something is chosen in every conflict.");
    }

    private void FollowCaret()
    {
        if (_solution is not { } solution || !_result.IsKeyboardFocusWithin) return;
        int line = solution.Document.Caret.Line, found = solution.Spots.FindIndex(s => line >= s.From && line < s.To);
        if (found < 0 || found == _current) return;
        _current = found;
        ShowSpot(false);
    }

    /// <summary>Brings the present conflict into view.</summary>
    private void ShowSpot(bool withResult)
    {
        Look();
        if (_solution?.Spots.ElementAtOrDefault(_current) is not { } spot) return;
        foreach (var side in _sides) side.ScrollTo(spot.SideFrom);
        if (!withResult) return;
        _result.Document.MoveTo(new Place(spot.From, 0));
        _result.ScrollTo(spot.From);
        _result.InvalidateVisual();
    }

    private void Decide(bool everywhere, GitDecision decision)
    {
        if (_solution is not { } solution || solution.Spots.Count == 0) return;
        solution.Decide(everywhere ? solution.Spots : new List<GitSpot> { solution.Spots[_current] }, decision);
        _isEdited = true;
        Look();
    }

    /// <summary>First to those where nothing is chosen yet.</summary>
    public void GoToNext()
    {
        if (_solution is not { Spots: { Count: > 1 } spots }) return;
        var after = Enumerable.Range(1, spots.Count - 1).Select(n => (_current + n) % spots.Count).ToList();
        int open = after.FindIndex(n => spots[n].Decision == GitDecision.None);
        _current = after[Math.Max(0, open)];
        ShowSpot(true);
    }

    private void Edit()
    {
        if (Chosen is { } file) EditorService.OpenEditor(_window, _state.Place.Full(file.Path));
    }

    /// <summary>Writes the result, and goes on to the next file.</summary>
    public async Task FinishFileAsync()
    {
        if (_solution is not { } solution || _shown is not var (file, merged) || merged == null || _isWorking) return;
        Look();
        if (!solution.IsDone) return;
        string text = solution.Text;
        await SolveAsync(file, r => r.Solve(file, merged, text));
    }

    private Task TakeAsync(GitConflicted file, GitSide side) => SolveAsync(file, r => r.Take(file, side, GitService.Trash));

    private async Task SolveAsync(GitConflicted file, Action<GitRepository> solve)
    {
        if (_isWorking) return;
        bool isDone = await WorkAsync(solve);
        if (isDone) Forget();
        // Nothing else has to be recorded after the last file of changes that were put aside
        if (isDone && _standing is { What: null } && _files.All(f => f.IsSolved || f.File.Path == file.Path)) await FinishAsync();
        else await RefreshAsync(true);
    }

    // ── Files that are taken whole ──

    private void ShowWhole(GitConflicted file, byte[]?[] contents)
    {
        _solution = null;
        _whole.Children.Clear();
        var both = Halves();
        _whole.Children.Add(both);
        bool isGone = file.Mine == null || file.Other == null;
        _count.Text = "";
        _note.Text = file.IsRepository ? T("This is a repository of its own. Choose its version in the terminal.")
            : isGone ? T("One side has deleted the file, and the other one has changed it.") : T("Lines cannot be compared here, so choose one of the two files.");
        for (int n = 0; n < 2; n++)
        {
            var side = (GitSide)n;
            bool isHere = file.Of(side) != null;
            var take = Small(Ui.Button(_window, !isGone ? n == 0 ? T("Take Mine") : T("Take the Other") : isHere ? T("Keep the File") : T("Delete the File"), () => _ = TakeAsync(file, side)));
            take.Visibility = file.IsRepository ? Visibility.Collapsed : Visibility.Visible;
            var part = new DockPanel { Margin = new Thickness(n == 0 ? 0 : 4, 0, n == 0 ? 4 : 0, 0) };
            var head = Head(Ui.Text(NameOf(n), bold: true), Ui.Note(_sideNames[n].Text), take);
            DockPanel.SetDock(head, Dock.Top);
            part.Children.Add(head);
            part.Children.Add(Framed(LookAt(contents[n], isHere, NameOf(n), file.Path)));
            Grid.SetColumn(part, n);
            both.Children.Add(part);
        }
    }

    private static FrameworkElement LookAt(byte[]? bytes, bool isHere, string name, string path)
    {
        if (DiffView.PictureOf(bytes) is { } picture)
        {
            var image = new Image { Source = picture, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly, Margin = new Thickness(8) };
            AutomationProperties.SetName(image, name);
            return image;
        }
        if (bytes != null && Array.IndexOf(bytes, (byte)0) < 0)
        {
            var text = new TextDocument(TextFiles.Decode(bytes, Math.Min(bytes.Length, GitRepository.LargestConflict)).Text);
            var view = new CodeView { Document = text, Grammar = Syntax.Detect(path.Substring(path.LastIndexOf('/') + 1), text[0]), ShowsColors = EditorOptions.ShowsColors, TextSize = EditorOptions.TextSize };
            AutomationProperties.SetName(view, name);
            return view;
        }
        var note = Ui.Note(bytes != null ? FileEntryItem.FormatBytes(bytes.Length) : isHere ? "" : T("Deleted here"));
        (note.HorizontalAlignment, note.VerticalAlignment) = (HorizontalAlignment.Center, VerticalAlignment.Center);
        return note;
    }
}
