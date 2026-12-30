using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using ListBox = System.Windows.Controls.ListBox;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>
/// The line for commands: a field with suggestions, the output above it, and a question before something gets lost.
/// No shell takes part.
/// </summary>
internal sealed partial class GitWindow
{
    /// <summary>So much is shown at once, so that the window answers in between.</summary>
    private const int AtOnce = 1 << 16;

    /// <summary>While more is coming than can be shown, only a little of it is, so that there is time for the user.</summary>
    private const int InFlood = 1 << 13;

    private readonly TextBox _line = new() { MinHeight = 28, Padding = new Thickness(6, 4, 6, 4), IsUndoEnabled = true };
    private readonly ListBox _offers = new() { Focusable = false, MaxWidth = 720, HorizontalAlignment = HorizontalAlignment.Left, BorderBrush = System.Windows.Media.Brushes.Transparent, BorderThickness = new Thickness(0) };
    private readonly CodeView _output = new() { IsReadOnly = true };
    private readonly TextBlock _outputTitle = Ui.Text("", size: 13, bold: true), _outputResult = Ui.Note(""), _outputNote = Ui.Text("", size: 13);
    private readonly TextBlock _spoken = new() { Opacity = 0, FontSize = 1, Height = 1, IsHitTestVisible = false, VerticalAlignment = VerticalAlignment.Bottom };
    private readonly StackPanel _outputWays = new() { Orientation = Orientation.Horizontal, Margin = new Thickness(6, 2, 6, 8) };
    private readonly RowDefinition _paneRow = new() { Height = new GridLength(0) };
    private readonly GridSplitter _paneSplitter = new() { Height = 8, HorizontalAlignment = HorizontalAlignment.Stretch, ResizeDirection = GridResizeDirection.Rows, Visibility = Visibility.Collapsed };
    private Border _pane = null!, _offersCard = null!;
    private Button _stopLine = null!, _copyOutput = null!, _trustLine = null!;
    private FrameworkElement _lineField = null!;

    private readonly GitKnown _lineKnown = new();
    private List<GitSuggestion> _offered = new();
    private List<string> _typedLines = new();

    /// <summary>The place among the typed commands while the arrows go through them.</summary>
    private int? _typedAt;
    private string _lineFolder = "";
    private bool _isLineSet, _isComposing, _isLineRunning;
    private Task<List<string>>? _shelfNames;
    private CancellationTokenSource? _lineCancel;

    /// <summary>The last question for suggestions, and the last thing in the pane. What belongs to an older one is thrown away.</summary>
    private int _offerNumber, _turn;

    private bool IsLineUsable => _state.Problem?.Reason != GitReason.NotTrusted;

    // ── The parts ──

    private Grid MakeLine(UIElement above)
    {
        (_lineFolder, _typedLines) = (_state.Place.Root, GitLineFiles.History(_state.Place.Root));
        CountTyped();

        _line.SetResourceReference(FontFamilyProperty, "CodeFont");
        _lineField = Ui.Hinted(_line, T("type a command, for example status or log"));
        AutomationProperties.SetName(_line, T("Git Command"));
        _trustLine = Ui.Quiet(this, T("This repository has its own programs. Click to decide."), async () => { if (await GitService.WorkAsync(this, _state, (r, _, _) => r.Commands())) _line.Focus(); });
        var icon = new TextBlock { Text = "\uE756", FontFamily = GitOfferRow.Icons, FontSize = 14, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(4, 1, 8, 0) };
        icon.SetResourceReference(TextBlock.ForegroundProperty, "TextSecondary");
        var word = Ui.Text("git", size: 13, bold: true);
        word.SetResourceReference(FontFamilyProperty, "CodeFont");
        (word.VerticalAlignment, word.Margin) = (VerticalAlignment.Center, new Thickness(0, 0, 8, 0));
        var bar = new DockPanel { Margin = new Thickness(16, 0, 16, 12) };
        foreach (UIElement part in new UIElement[] { icon, word }) bar.Children.Add(part);
        var both = new Grid();
        both.Children.Add(_lineField);
        both.Children.Add(_trustLine);
        bar.Children.Add(both);

        _offers.SetResourceReference(BackgroundProperty, "BgPopup");
        AutomationProperties.SetName(_offers, T("Suggestions"));
        _offersCard = Ui.Card(_offers);
        (_offersCard.Padding, _offersCard.HorizontalAlignment, _offersCard.VerticalAlignment, _offersCard.Visibility) = (new Thickness(4), HorizontalAlignment.Left, VerticalAlignment.Bottom, Visibility.Collapsed);
        _offersCard.SetResourceReference(Border.BackgroundProperty, "BgPopup");
        _offersCard.SetResourceReference(Border.BorderBrushProperty, "BorderControl");
        _offersCard.Margin = new Thickness(60, 0, 16, 46);
        _offers.PreviewMouseLeftButtonDown += (_, e) =>
        {
            e.Handled = true;
            if (Ui.RowAt(e) is GitOfferRow row) TakeOffer(_offers.Items.IndexOf(row));
        };

        _stopLine = Ui.Button(this, T("Cancel"), () => _lineCancel?.Cancel());
        _copyOutput = Ui.Button(this, T("Copy Output"), () => { if (GitService.CopyText(_output.Document.GetText())) Say(T("Copied.")); });
        var close = Ui.Button(this, T("Close"), () => { ClosePane(); _line.Focus(); });
        var head = new DockPanel { Margin = new Thickness(6, 2, 0, 6) };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (var b in new[] { _stopLine, _copyOutput, close }) { (b.MinWidth, b.Padding) = (0, new Thickness(10, 4, 10, 5)); buttons.Children.Add(b); }
        DockPanel.SetDock(buttons, Dock.Right);
        _outputTitle.SetResourceReference(FontFamilyProperty, "CodeFont");
        head.Children.Add(buttons);
        head.Children.Add(Ui.NameAndNumbers(_outputTitle, _outputResult));
        _outputNote.Margin = new Thickness(6, 2, 6, 8);
        AutomationProperties.SetName(_output, T("Output"));
        _output.CommitWanted += OpenCommit;
        var inside = new DockPanel();
        foreach (UIElement part in new UIElement[] { head, _outputNote, _outputWays }) { DockPanel.SetDock(part, Dock.Top); inside.Children.Add(part); }
        inside.Children.Add(_output);
        _pane = Ui.Card(inside);
        (_pane.Margin, _pane.Visibility) = (new Thickness(16, 0, 16, 10), Visibility.Collapsed);
        _paneSplitter.Background = System.Windows.Media.Brushes.Transparent;
        _paneSplitter.DragCompleted += (_, _) => { GitOptions.OutputHeight = Math.Max(100, _paneRow.ActualHeight); GitOptions.Tell(); };

        var all = new Grid();
        all.RowDefinitions.Add(new RowDefinition { MinHeight = 200 });
        all.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        all.RowDefinitions.Add(_paneRow);
        all.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        int row = 0;
        foreach (UIElement part in new[] { above, _paneSplitter, _pane, bar }) { Grid.SetRow(part, row++); all.Children.Add(part); }
        Grid.SetRowSpan(_offersCard, 4);
        all.Children.Add(_offersCard);
        AutomationProperties.SetLiveSetting(_spoken, AutomationLiveSetting.Assertive);
        Grid.SetRow(_spoken, 3);
        all.Children.Add(_spoken);

        _line.TextChanged += (_, _) => _ = OfferAsync();
        _line.SelectionChanged += (_, _) => { if (!IsAtEnd) HideOffers(); };
        _line.GotKeyboardFocus += (_, _) => ReadFiles();
        _line.LostKeyboardFocus += (_, _) => HideOffers();
        TextCompositionManager.AddPreviewTextInputStartHandler(_line, (_, _) => _isComposing = true);
        TextCompositionManager.AddPreviewTextInputHandler(_line, (_, _) => _isComposing = false);
        Closed += (_, _) => _lineCancel?.Cancel();
        SizeChanged += (_, _) => { if (_paneRow.Height.IsAbsolute && _pane.IsVisible) _paneRow.Height = new GridLength(PaneHeight); };
        ShowLineState();
        return all;
    }

    private double PaneHeight => Math.Min(GitOptions.OutputHeight, Math.Max(140, (ActualHeight > 0 ? ActualHeight : Height) / 2));

    /// <summary>Commands work in the folder of the panel, as in a terminal there.</summary>
    public void TakeFolder(string folder)
    {
        bool isHere = _state.Place.Relative(folder) != null && Directory.Exists(folder) && _state.Place.Equals(GitPlace.Find(folder));
        _lineFolder = isHere ? folder : _state.Place.Root;
        ShowLineState();
    }

    private void ShowLineState()
    {
        _line.ToolTip = T("Works in {0}", _lineFolder) + "   " + MainWindow.ShowKeys("Ctrl+L");
        (_lineField.Visibility, _trustLine.Visibility) = IsLineUsable ? (Visibility.Visible, Visibility.Collapsed) : (Visibility.Collapsed, Visibility.Visible);
    }

    /// <summary>The repository has changed.</summary>
    private void RefreshLine()
    {
        _shelfNames = null;
        _lineKnown.ForgetFiles();
        ShowLineState();
        if (_line.IsKeyboardFocused) ReadFiles();
    }

    private void FocusLine()
    {
        if (!IsLineUsable) { _trustLine.Focus(); return; }
        _line.Focus();
        _line.SelectAll();
    }

    /// <summary>For screen readers, about something that has no place of its own.</summary>
    private void Announce(string text)
    {
        _spoken.Text = text;
        UIElementAutomationPeer.CreatePeerForElement(_spoken)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    // ── Keys ──

    private bool IsAtEnd => _line.SelectionLength == 0 && _line.CaretIndex == _line.Text.Length;
    private bool HasOffers => _offersCard.Visibility == Visibility.Visible;

    private bool LineKey(Key key, ModifierKeys mods)
    {
        if (_pane.IsKeyboardFocusWithin && key == Key.Escape && mods == ModifierKeys.None) { _line.Focus(); return true; }
        if (!_line.IsKeyboardFocused) return false;
        if (key != Key.ImeProcessed) _isComposing = false;
        if (key == Key.Enter && mods != ModifierKeys.None) return true;
        if (mods != ModifierKeys.None) return false;
        switch (key)
        {
            case Key.Enter: HideOffers(); StartLine(); break;
            case Key.Tab when HasOffers: case Key.Right when HasOffers && IsAtEnd: TakeOffer(_offers.SelectedIndex); break;
            case Key.Escape when HasOffers: HideOffers(); break;
            case Key.Escape: _middleCard.MoveFocus(new TraversalRequest(FocusNavigationDirection.First)); break;
            case Key.Up when HasOffers: ChooseOffer(-1); break;
            case Key.Down when HasOffers: ChooseOffer(1); break;
            case Key.Up: Browse(-1); break;
            case Key.Down: Browse(1); break;
            default: return false;
        }
        return true;
    }

    private void SetLine(string text)
    {
        _isLineSet = true;
        _line.Text = text;
        _line.CaretIndex = text.Length;
        _isLineSet = false;
    }

    /// <summary>Goes through the commands that were typed before, from the newest on.</summary>
    private void Browse(int by)
    {
        if (_typedAt == null && _line.Text.Length > 0) return;
        int next = Math.Max(0, (_typedAt ?? _typedLines.Count) + by);
        _typedAt = next < _typedLines.Count ? next : null;
        SetLine(next < _typedLines.Count ? _typedLines[next] : "");
    }

    // ── Suggestions ──

    private void HideOffers()
    {
        _offerNumber++;
        _offersCard.Visibility = Visibility.Collapsed;
    }

    private void ChooseOffer(int by)
    {
        int next = (_offers.SelectedIndex + by + _offered.Count) % _offered.Count;
        _offers.SelectedIndex = next;
        Announce(_offered[next].Name + " " + GitOfferRow.About(_offered[next]));
    }

    private void TakeOffer(int at)
    {
        if (at < 0 || at >= _offered.Count) return;
        _line.Focus();
        _line.Text = _offered[at].Line;
        _line.CaretIndex = _line.Text.Length;
        _ = OfferAsync();
    }

    /// <summary>Reads the names of all commands and files before the first of them is wanted.</summary>
    private void ReadFiles()
    {
        if (_state.Repository is not { } repository || !IsLineUsable) return;
        string folder = _lineFolder;
        _ = Task.Run(() =>
        {
            try
            {
                if (_lineKnown.Names.Own.Count == 0) _lineKnown.Names = repository.Commands();
                repository.ReadFiles(folder, _lineKnown);
            }
            catch (Exception ex) when (ex is GitException or IOException) { } // the state tells it
        });
    }

    private void CountTyped() => _lineKnown.Counts = _typedLines.GroupBy(l => l.Split(' ')[0]).ToDictionary(g => g.Key, g => g.Count());

    /// <summary>Looks what fits the typed text.</summary>
    private async Task OfferAsync()
    {
        int number = ++_offerNumber;
        string text = _line.Text;
        if (!_isLineSet) _typedAt = null;
        if (_isLineSet || _isComposing || text.Trim().Length == 0 || _state.Repository is not { } repository) { HideOffers(); return; }
        _lineKnown.References = _branches.References;
        if (_state.Status is { } status) _lineKnown.Changed = status.Changes.ConvertAll(c => c.Path);
        string folder = _lineFolder;
        if (text.Contains("stash")) _shelfNames ??= Task.Run(() => repository.Shelved().ConvertAll(s => s.Commit.Subject));
        var shelf = _shelfNames;
        try
        {
            if (shelf != null) _lineKnown.Shelf = await shelf;
            var found = await Task.Run(() =>
            {
                if (_lineKnown.Names.Own.Count == 0) _lineKnown.Names = repository.Commands();
                return repository.Suggest(folder, text, _lineKnown);
            });
            if (number != _offerNumber || !_line.IsKeyboardFocused || !IsAtEnd) return;
            _offered = found;
            _offers.Items.Clear();
            foreach (var one in found) _offers.Items.Add(new GitOfferRow(one));
            _offers.SelectedIndex = found.Count > 0 ? 0 : -1;
            _offersCard.Visibility = found.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        }
        catch (Exception ex) when (ex is GitException or IOException) { if (number == _offerNumber) HideOffers(); }
    }

    // ── The pane ──

    private void ClosePane()
    {
        _turn++;
        (_pane.Visibility, _paneSplitter.Visibility) = (Visibility.Collapsed, Visibility.Collapsed);
        _paneRow.Height = new GridLength(0);
        _output.StartOutput();
    }

    private void ShowPane(string command, bool hasOutput)
    {
        _turn++;
        (_outputTitle.Text, _outputResult.Text) = ("git " + GitAddress.Clean(command), "");
        ShowNote("");
        _outputWays.Children.Clear();
        _output.StartOutput();
        _stopLine.Visibility = _outputWays.Visibility = Visibility.Collapsed;
        _output.Visibility = _copyOutput.Visibility = _paneSplitter.Visibility = hasOutput ? Visibility.Visible : Visibility.Collapsed;
        _pane.Visibility = Visibility.Visible;
        _paneRow.Height = hasOutput ? new GridLength(PaneHeight) : GridLength.Auto;
    }

    private void ShowNote(string text) => (_outputNote.Text, _outputNote.Visibility) = (text, text.Length > 0 ? Visibility.Visible : Visibility.Collapsed);

    /// <summary>An explanation in the place of an output, with buttons for what can be done.</summary>
    private void Explain(string command, string text, params (string Title, Action Run)[] ways)
    {
        ShowPane(command, false);
        ShowNote(text);
        foreach (var (title, run) in ways)
        {
            var b = Ui.Button(this, title, run, _outputWays.Children.Count == 0);
            b.IsDefault = false;
            if (_outputWays.Children.Count == 0) b.Margin = new Thickness(0);
            _outputWays.Children.Add(b);
        }
        if (ways.Length > 0) _outputWays.Visibility = Visibility.Visible;
        Announce(text);
    }

    private void ShowOutput(GitScreen screen)
    {
        var (lines, isCut) = screen.Take(_isLineRunning && screen.Size > 4 * AtOnce ? InFlood : AtOnce);
        if (isCut) _output.StartOutput();
        bool follows = _isLineRunning && _output.IsAtEnd;
        if (_output.Print(lines, GitScreen.Most) || isCut) ShowNote(T("Only the last 5 MB are shown."));
        if (follows && lines.Count > 0) _output.ScrollToEnd();
    }

    private async void OpenCommit(string name)
    {
        string? id = null;
        if (await GitService.WorkAsync(this, _state, (r, _, _) => id = r.CommitOf(name)) && id != null) ShowCommit(id);
    }

    // ── Running ──

    private void Remember(string text)
    {
        // Nothing with a password is kept
        if (GitAddress.Clean(text) != text || text.IndexOfAny(new[] { '\n', '\r' }) >= 0) return;
        _typedLines = GitLineFiles.Add(_state.Place.Root, _typedLines, text);
        CountTyped();
    }

    private async void StartLine()
    {
        string text = _line.Text.Trim();
        if (text == "git" || text.StartsWith("git ", StringComparison.Ordinal)) text = text.Substring(3).TrimStart();
        if (text.Length == 0) return;
        if (_isLineRunning) { Say(T("Another command is still running.")); return; }
        _isLineRunning = true;
        try { await RunLineAsync(text); }
        finally { _isLineRunning = false; }
    }

    /// <summary>The way that is left for what this line cannot do: the text waits in the clipboard, nothing is started there.</summary>
    private (string, Action) TerminalWay(string text) => (T("Terminal"), () =>
    {
        if (GitService.CopyText("git " + text)) Say(T("The command is in the clipboard. Paste it in the Terminal."));
        GitService.OpenTerminal(this, _lineFolder);
    });

    private async Task RunLineAsync(string text)
    {
        if (GitTyped.Words(text, out char sign) is not { } words)
        {
            if (sign == '\0') Explain(text, T("A quotation mark has no other half."));
            else Explain(text, $"{sign}  " + T("This line is only for commands of Git. Pipes and variables work in the Terminal."), TerminalWay(text));
            return;
        }
        var verdict = GitVerdict.Nothing;
        GitOrder? order = null;
        GitWhy why = default;
        string word = "", folder = _lineFolder;
        string? like = null;
        GitLosses? losses = null;
        if (!await GitService.WorkAsync(this, _state, (r, _, _) =>
        {
            if (_lineKnown.Names.Own.Count == 0) _lineKnown.Names = r.Commands();
            verdict = r.Judge(words, _lineKnown.Names, out order, out why, out word, out like);
            if (verdict == GitVerdict.NoSuch)
            {
                // It may be new
                _lineKnown.Names = r.Commands();
                verdict = r.Judge(words, _lineKnown.Names, out order, out why, out word, out like);
            }
            if (verdict is GitVerdict.Run or GitVerdict.Foreign) losses = r.Losses(order!, folder);
        })) return;
        switch (verdict)
        {
            case GitVerdict.Nothing: return;
            case GitVerdict.Terminal: ExplainTerminal(text, why); return;
            case GitVerdict.Refused: Explain(text, T("{0} leads to another repository or to other settings, so it works only in the Terminal.", word), TerminalWay(text)); return;
            case GitVerdict.NoSuch when like == null: Explain(text, T("There is no command {0}.", word)); return;
            case GitVerdict.NoSuch:
                int at = text.IndexOf(word, StringComparison.Ordinal);
                string right = at < 0 ? like! : text.Substring(0, at) + like + text.Substring(at + word.Length);
                Explain(text, T("There is no command {0}. Did you mean {1}?", word, like!), ("git " + like, () => { SetLine(right); ClosePane(); _line.Focus(); }));
                return;
            case GitVerdict.Foreign when !IsAllowed(order!.Name): return;
        }
        bool usesBin = false;
        if (losses != null && !GitLossDialog.Ask(this, _state, order!, losses, out usesBin)) return;
        Remember(text);
        SetLine("");
        if (usesBin) await PutInBinAsync(text, losses!.Files); else await RunOrderAsync(text, order!, losses);
    }

    private void ExplainTerminal(string text, GitWhy why)
    {
        string first = text.Split(' ')[0];
        var ways = new List<(string, Action)>();
        if (first == "commit" && why == GitWhy.Editor) ways.Add((T("Open Changes"), () => ShowChanges(null)));
        if (first == "rebase" && why == GitWhy.Editor) ways.Add((T("Put Unsent Commits in Order"), () => _ = GitService.TidyAsync(this, _state)));
        ways.Add(TerminalWay(text));
        Explain(text, why switch
        {
            GitWhy.Editor => T("This command opens an editor, so it works only in the Terminal."),
            GitWhy.Asks => T("This command asks questions, so it works only in the Terminal."),
            _ => T("This command starts other programs, so it works only in the Terminal.")
        }, ways.ToArray());
    }

    /// <summary>Asks once for each repository about a program that only has a name like a command of Git.</summary>
    private bool IsAllowed(string name)
    {
        if (GitLineFiles.IsAllowed(_state.Place.Root, name)) return true;
        bool isYes = false;
        var win = Ui.Dialog(this, T("Run This Program?"), 540);
        win.Content = Ui.Rows(null,
            DialogsService.MessageRow(win, "!", "AccentAmber", T("git-{0} is a program of its own on this computer and does not belong to Git. Nobody knows what it changes, and Undo may not help.", name)),
            Ui.Bottom(null, Ui.Button(win, T("Run"), () => { isYes = true; win.Close(); }), Ui.Button(win, T("Cancel"), win.Close, main: true)));
        win.ShowDialog();
        if (isYes) GitLineFiles.Allow(_state.Place.Root, name);
        return isYes;
    }

    private async Task PutInBinAsync(string text, List<string> files)
    {
        var failed = new List<string>();
        if (!await GitService.WorkAsync(this, _state, (_, _, _) =>
        {
            foreach (string file in files)
                try { GitService.Trash.Put(_state.Place.Full(file.TrimEnd('/'))); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OperationCanceledException) { failed.Add($"{file}: {ex.Message}"); }
        })) return;
        if (failed.Count == 0) Say(T("Moved to the Recycle Bin: {0}", files.Count));
        else Explain(text, string.Join("\n", failed));
    }

    private async Task RunOrderAsync(string text, GitOrder order, GitLosses? agreed)
    {
        var clock = Stopwatch.StartNew();
        ShowPane(text, true);
        int turn = _turn, code = 0;
        _stopLine.Visibility = Visibility.Visible;
        _outputResult.Text = T("Running…");
        var screen = new GitScreen();
        var ticks = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(60) };
        ticks.Tick += (_, _) => { if (turn == _turn) ShowOutput(screen); };
        ticks.Start();
        bool canUndo = false, isCancelled = false, isChanged = false, isDone;
        string folder = _lineFolder;
        var cancel = _lineCancel = new CancellationTokenSource();
        try
        {
            isDone = await GitService.WorkAsync(this, _state, (r, _, _) =>
            {
                try { code = r.RunTyped(order, folder, agreed, GitService.Trash, screen.Add, cancel.Token, out canUndo); }
                catch (OperationCanceledException) { isCancelled = true; }
                // What gets lost is not what the user has seen any more
                catch (GitException ex) when (ex.Reason == GitReason.ChangedMeanwhile) { isChanged = true; }
                finally { screen.Finish(); }
            });
        }
        finally
        {
            ticks.Stop();
            _lineCancel = null;
            cancel.Dispose();
            _isLineRunning = false;
        }
        double seconds = clock.Elapsed.TotalSeconds;
        string time = seconds.ToString(seconds < 10 ? "0.00" : "0", Culture) + " s", name = "git " + order.Name;
        string result = isChanged ? T("Something has changed in the meantime, so nothing was run. Run the command again.")
            : isCancelled ? $"{time} · {T("cancelled|git")}" : code != 0 ? $"{time} · {T("ended with code {0}", code)}" : time;
        if (turn == _turn)
        {
            _stopLine.Visibility = Visibility.Collapsed;
            // What went wrong before Git could begin was told in a window already
            if (!isDone) { ClosePane(); return; }
            _outputResult.Text = result;
        }
        if (canUndo) SayDone(name);
        else Announce($"{name}: {result}");
        while (turn == _turn && screen.Size > 0)
        {
            ShowOutput(screen);
            await Task.Delay(8);
        }
        if (turn == _turn && _output.PrintedSize == 0 && code == 0 && !isCancelled && !isChanged) ShowNote(T("Done. Git has nothing to say about it."));
    }
}

/// <summary>A row of the suggestions.</summary>
internal sealed class GitOfferRow : ListBoxItem
{
    public static readonly System.Windows.Media.FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");
    private const int Longest = 46;

    public GitOfferRow(GitSuggestion one)
    {
        (Focusable, Padding, HorizontalContentAlignment) = (false, new Thickness(8, 4, 8, 5), HorizontalAlignment.Stretch);
        SetResourceReference(StyleProperty, typeof(ListBoxItem));
        string about = About(one);
        AutomationProperties.SetName(this, about.Length > 0 ? one.Name + ", " + about : one.Name);
        var icon = new TextBlock
        {
            Text = one.Kind switch { GitSuggested.Command or GitSuggested.Option => "\uE756", GitSuggested.ServerBranch or GitSuggested.Server => "\uE753", GitSuggested.Tag => "\uE8EC", GitSuggested.Shelved => "\uE7B8", GitSuggested.File => "\uE8A5", _ => "" },
            FontFamily = Icons, FontSize = 13, Width = 23, VerticalAlignment = VerticalAlignment.Center
        };
        UIElement symbol = icon;
        if (icon.Text.Length == 0)
        {
            var shape = new System.Windows.Shapes.Path { Data = Geometry.Parse(Symbols.Branch), Width = 13, Height = 13, Stretch = Stretch.Uniform, StrokeThickness = 1.2, Margin = new Thickness(0, 0, 10, 0) };
            shape.SetBinding(System.Windows.Shapes.Shape.StrokeProperty, new System.Windows.Data.Binding("Foreground") { Source = this });
            symbol = shape;
        }
        // A long name loses its middle
        var name = new TextBlock { FontSize = 13, VerticalAlignment = VerticalAlignment.Center };
        name.SetResourceReference(TextBlock.FontFamilyProperty, "CodeFont");
        if (one.Name.Length > Longest) name.Text = one.Name.Substring(0, Longest / 2) + "…" + one.Name.Substring(one.Name.Length - Longest / 2);
        else
        {
            name.Inlines.Add(one.Name.Substring(0, one.Found));
            // Seen on a chosen row too, in every theme
            name.Inlines.Add(new Run(one.Name.Substring(one.Found, one.FoundLength)) { FontWeight = FontWeights.Bold, TextDecorations = TextDecorations.Underline });
            name.Inlines.Add(one.Name.Substring(one.Found + one.FoundLength));
        }
        var text = new TextBlock { Text = about, FontSize = 12.5, Opacity = 0.8, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(16, 0, 12, 0), VerticalAlignment = VerticalAlignment.Center };
        var key = new TextBlock { Text = "Tab", FontSize = 11, Opacity = 0.7, VerticalAlignment = VerticalAlignment.Center };
        key.SetBinding(VisibilityProperty, new System.Windows.Data.Binding(nameof(IsSelected)) { Source = this, Converter = new KeyShown() });
        var line = new DockPanel();
        DockPanel.SetDock(key, Dock.Right);
        foreach (UIElement part in new[] { symbol, name, key, text }) line.Children.Add(part);
        Content = line;
    }

    /// <summary>Its place stays, so that nothing moves when another row is chosen.</summary>
    private sealed class KeyShown : System.Windows.Data.IValueConverter
    {
        public object Convert(object value, Type type, object parameter, System.Globalization.CultureInfo culture) => value is true ? Visibility.Visible : Visibility.Hidden;
        public object ConvertBack(object value, Type type, object parameter, System.Globalization.CultureInfo culture) => throw new NotSupportedException();
    }

    /// <summary>What a suggestion is for, in the language of the program.</summary>
    public static string About(GitSuggestion one)
    {
        if (one.Last is not { } last) return one.Key != null ? T(one.Key) : one.Text ?? "";
        string text = $"{last.Person.Name}, {Ui.When(DateTimeOffset.FromUnixTimeSeconds(last.Time).LocalDateTime)}";
        return one.Kind == GitSuggested.ServerBranch ? $"{text}, {T("on the server|branch")}" : text;
    }
}

/// <summary>Commands that were typed, and programs that may run under the name of Git, with the folder of the repository in front.</summary>
internal static class GitLineFiles
{
    private const int Most = 200;
    private static string PathOf(string name) => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", name);
    private static readonly string Typed = PathOf("git-line.txt"), Programs = PathOf("git-programs.txt");

    private static List<string> Read(string file)
    {
        try { return File.Exists(file) ? File.ReadAllLines(file).ToList() : new(); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return new(); }
    }

    private static void Write(string file, IEnumerable<string> lines)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            File.WriteAllLines(file, lines, new UTF8Encoding(false));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } // it stays until the window is closed
    }

    public static List<string> History(string root) => Read(Typed).Where(l => l.StartsWith(root + "\t", StringComparison.OrdinalIgnoreCase)).Select(l => l.Substring(root.Length + 1)).ToList();

    /// <summary>The typed commands with a new one at the end, where each is only once.</summary>
    public static List<string> Add(string root, List<string> typed, string text)
    {
        var all = typed.Where(l => l != text).Concat(new[] { text }).ToList();
        if (all.Count > Most) all.RemoveRange(0, all.Count - Most);
        Write(Typed, Read(Typed).Where(l => !l.StartsWith(root + "\t", StringComparison.OrdinalIgnoreCase)).Concat(all.Select(l => root + "\t" + l)).ToList());
        return all;
    }

    public static bool IsAllowed(string root, string name) => Read(Programs).Contains(root + "\t" + name);
    public static void Allow(string root, string name) => Write(Programs, Read(Programs).Concat(new[] { root + "\t" + name }).ToList());
}
