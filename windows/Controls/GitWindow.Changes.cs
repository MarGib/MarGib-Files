using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using ContextMenu = System.Windows.Controls.ContextMenu;
using ListBox = System.Windows.Controls.ListBox;
using MenuItem = System.Windows.Controls.MenuItem;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>What has changed since the last commit, and what goes into the next one.</summary>
internal sealed partial class GitWindow
{
    /// <summary>A longer first line of a description is cut in many places that show it.</summary>
    private const int LongLine = 72;

    private readonly DockPanel _changesList = new();
    private readonly GitFileView _changesView;
    private readonly ListBox _files = GitRow.List(T("Changes|Git"));
    private readonly CheckBox _all = new() { VerticalAlignment = VerticalAlignment.Center }, _amend = new() { VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBox _message = new() { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 78, MaxLength = 20_000, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalContentAlignment = VerticalAlignment.Top, Padding = new Thickness(8, 6, 8, 6) };
    private readonly TextBlock _author = Ui.Note(""), _length = Ui.Note("");
    private Button _commit = null!, _commitAndSend = null!, _edit = null!, _restore = null!, _aside = null!, _recent = null!;

    /// <summary>What the user has decided about files, by their paths.</summary>
    private readonly Dictionary<string, bool> _decisions = new();
    private readonly Dictionary<string, GitChosen> _parts = new();

    /// <summary>The file on the screen, as long as single parts of it can be chosen.</summary>
    private GitChosen? _shown;
    private string? _wanted;
    private int _statusLoad, _fileLoad;

    private void MakeChanges()
    {
        _files.SelectionMode = System.Windows.Controls.SelectionMode.Extended;
        _files.SelectionChanged += (_, _) => _ = ShowSelectedAsync();
        _files.AddHandler(GitRow.ToggledEvent, new RoutedEventHandler((_, e) => { if (((FrameworkElement)e.OriginalSource).DataContext is GitChoice c) Decide(new[] { c }, c.IsChosen); }));
        _files.AddHandler(GitRow.IgnoredEvent, new RoutedEventHandler((_, e) => { if (((FrameworkElement)e.OriginalSource).DataContext is GitChoice c) _ = IgnoreAsync(c.Change, false); }));
        _files.MouseDoubleClick += (_, e) => { if (Ui.RowAt(e) != null) OpenDiff(); };
        _files.Margin = new Thickness(-4, 0, -4, 0);
        _files.ContextMenu = new ContextMenu();
        _files.ContextMenuOpening += (_, e) =>
        {
            _files.ContextMenu.Items.Clear();
            foreach (var item in FileMenu()) _files.ContextMenu.Items.Add(item);
            if (_files.ContextMenu.Items.Count == 0) e.Handled = true;
        };
        _all.Click += (_, _) => Decide(Choices.ToList(), Choices.Any(c => !c.IsChosen || c.IsPart));
        _all.IsThreeState = false;
        _aside = Ui.Quiet(this, T("Put Aside for Later…"), () => _ = PutAsideAsync());
        var top = new DockPanel { Margin = new Thickness(8, 2, 0, 6) };
        DockPanel.SetDock(_aside, Dock.Right);
        top.Children.Add(_aside);
        top.Children.Add(_all);

        AutomationProperties.SetName(_message, T("What have you changed?"));
        _message.Text = _state.Draft;
        _message.TextChanged += (_, _) => { _state.Draft = _message.Text; ShowChoice(); };
        var box = Ui.Hinted(_message, T("What have you changed?"));
        box.Margin = new Thickness(4, 8, 4, 0);

        _amend.Content = T("Correct the last commit");
        _amend.Click += (_, _) => { if (_amend.IsChecked == true) { _typed = MessageText; _message.Text = _lastWords; } else _message.Text = _typed; ShowChoice(); };
        ToolTipService.SetShowOnDisabled(_amend, true);
        _recent = Ui.Quiet(this, T("Recent Descriptions") + " ▾", () => _ = ShowRecentAsync());
        var under = new DockPanel { Margin = new Thickness(6, 5, 0, 0) };
        DockPanel.SetDock(_recent, Dock.Right);
        under.Children.Add(_recent);
        under.Children.Add(_amend);

        _length.Margin = new Thickness(6, 5, 6, 0);
        _length.SetResourceReference(TextBlock.ForegroundProperty, "AccentAmber");
        _author.Margin = new Thickness(6, 6, 6, 0);
        _commit = Ui.Button(this, "", () => _ = CommitAsync(false), main: true);
        _commit.ToolTip = MainWindow.ShowKeys("Ctrl+Enter");
        _commitAndSend = Ui.Button(this, T("Commit and Push"), () => _ = CommitAsync(true));
        var buttons = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1, Margin = new Thickness(0, 9, 0, 2) };
        foreach (var b in new[] { _commit, _commitAndSend })
        {
            (b.IsDefault, b.MinWidth, b.Margin, b.Padding) = (false, 0, new Thickness(4, 0, 4, 0), new Thickness(6, 7, 6, 8));
            buttons.Children.Add(b);
        }
        foreach (var (part, side) in new (UIElement, Dock)[] { (top, Dock.Top), (buttons, Dock.Bottom), (_author, Dock.Bottom), (under, Dock.Bottom), (_length, Dock.Bottom), (box, Dock.Bottom) }) { DockPanel.SetDock(part, side); _changesList.Children.Add(part); }
        _changesList.Children.Add(_files);

        _restore = _changesView.Add(this, T("Restore…"), async () => await GitService.RestoreAsync(this, _state, Selected));
        _edit = _changesView.Add(this, T("Edit"), EditFile);
        _edit.ToolTip = "F4";
        _changesView.SideBySideWanted += OpenDiff;
        _changesView.View.HasBoxes = true;
        _changesView.View.PartToggled += TogglePart;
        SetLastCommit(GitLast.None, "");
        ShowChoice();
    }

    private IEnumerable<GitChoice> Choices => _files.Items.Cast<GitChoice>();
    private List<GitChange> Selected => _files.SelectedItems.Cast<GitChoice>().Select(c => c.Change).ToList();

    // ── What Git tells ──

    private async Task ShowStatusAsync(GitStatus status)
    {
        if (_state.Repository is not { } repository) return;
        int load = ++_statusLoad;
        List<GitChoice> choices;
        string? author;
        try
        {
            (choices, author) = await Task.Run(() => (repository.WithNewFiles(status).Changes.Select(c =>
            {
                var doubt = repository.DoubtAbout(c);
                return new GitChoice { Change = c, Doubt = doubt ?? (_keys.Paths.Contains(c.Path) ? GitDoubt.Key : null), Size = doubt == GitDoubt.Large ? new FileInfo(_state.Place.Full(c.Path)).Length : 0 };
            }).ToList(), repository.Author()));
        }
        catch (Exception ex) when (ex is GitException or IOException or UnauthorizedAccessException) { return; }
        if (load != _statusLoad) return;
        foreach (string path in _parts.Keys.Where(p => choices.All(c => c.Change.Path != p || c.Change.Sign != GitSign.Changed)).ToList()) _parts.Remove(path);
        foreach (var c in choices)
        {
            c.IsChosen = _decisions.TryGetValue(c.Change.Path, out bool decided) ? decided : c.Doubt == null && c.Change.Sign != GitSign.Conflict;
            c.IsPart = _parts.ContainsKey(c.Change.Path);
        }
        _author.Text = author != null ? T("As {0}. It stays on this computer until you push it.", author) : T("It stays on this computer until you push it.");
        ShowFiles(choices);
        _ = ReadRestAsync(choices, load);
    }

    private void ShowFiles(List<GitChoice> choices)
    {
        var before = Choices.ToList();
        bool isSame = before.Count == choices.Count && before.Zip(choices, (a, b) => a.Change.Path == b.Change.Path && a.Change.Sign == b.Change.Sign && a.Change.IsPartlyPrepared == b.Change.IsPartlyPrepared && a.Doubt == b.Doubt && a.IsChosen == b.IsChosen).All(x => x);
        if (!isSame)
        {
            var selected = new HashSet<string>(Selected.Select(c => c.Path));
            int index = _files.SelectedIndex;
            _files.ItemsSource = choices;
            foreach (var c in choices.Where(c => selected.Contains(c.Change.Path))) _files.SelectedItems.Add(c);
            if (_files.SelectedItems.Count == 0 && choices.Count > 0) _files.SelectedIndex = Math.Max(0, Math.Min(index, choices.Count - 1));
        }
        if (_wanted != null) Select(_wanted);
        else if (isSame) _ = ShowSelectedAsync(); // the lines may be others
        ShowChoice();
        if (choices.Count > 0) return;
        _shown = null;
        _changesView.Clear(T("Nothing has changed since the last commit."));
    }

    private (string Files, HashSet<string> Paths) _keys = ("", new());

    /// <summary>What can come a moment later than the list, because Git has to be started for each of it.</summary>
    private async Task ReadRestAsync(List<GitChoice> choices, int load)
    {
        Task<T> Read<T>(Func<GitRepository, T> read) => _state.Repository is { } repository ? Task.Run(() => read(repository)) : Task.FromException<T>(new GitException(GitReason.Unknown));
        try
        {
            var last = Read(r => r.LastCommit());
            var template = Read(r => r.Template() ?? "");
            var shelved = Read(r => r.Shelved());
            var step = Read(r => r.LastStep() is { } s ? (s, r.WayBack(s)) : ((GitPoint, GitWay)?)null);
            var changes = choices.Select(c => c.Change).ToList();
            var (known, commit) = (_keys, _state.Status?.Commit);
            var keys = Read(r => FindKeys(r, changes, commit, known));
            await Task.WhenAll(last, template, shelved, step, keys);
            if (load != _statusLoad) return;
            SetLastCommit(last.Result.Last, last.Result.Words);
            SetTemplate(template.Result);
            _shelf.Show(shelved.Result);
            if (_page == Page.Shelf && _shelf.Count == 0) Open(Page.Changes); else ShowButtons();
            SetLast(step.Result);
            ShowKeys(keys.Result);
        }
        catch (Exception ex) when (ex is GitException or IOException or UnauthorizedAccessException) { } // the state tells it already
    }

    /// <summary>Files with something like a key. Their content is read again only when they are others than before.</summary>
    private (string Files, HashSet<string> Paths) FindKeys(GitRepository repository, List<GitChange> changes, string? commit, (string Files, HashSet<string> Paths) known)
    {
        string files = commit + "\n" + string.Join("\n", changes.Select(c =>
        {
            var file = new FileInfo(_state.Place.Full(c.Path));
            return $"{c.Path}|{c.IsUntracked}|{(file.Exists ? file.Length + "|" + file.LastWriteTimeUtc.Ticks : "")}";
        }));
        return files == known.Files ? known : (files, repository.WithKeys(changes));
    }

    /// <summary>Marks the rows that are on the screen, which may be older than the last answer of Git.</summary>
    private void ShowKeys((string Files, HashSet<string> Paths) keys)
    {
        _keys = keys;
        bool isOther = false;
        foreach (var c in Choices.Where(c => c.Doubt == null && _keys.Paths.Contains(c.Change.Path)))
        {
            (c.Doubt, isOther) = (GitDoubt.Key, true);
            if (!_decisions.ContainsKey(c.Change.Path)) c.IsChosen = false;
        }
        if (!isOther) return;
        _files.Items.Refresh();
        ShowParts();
        ShowChoice();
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
            if (_files.Items.Count > 0 && _state.Status != null) { _files.SelectedIndex = -1; _shown = null; _changesView.Clear(T("“{0}” has not changed since the last commit.", path)); _wanted = null; }
            return;
        }
        _wanted = null;
        _files.SelectedItem = choice;
        _files.ScrollIntoView(choice);
    }

    private async Task ShowSelectedAsync()
    {
        int load = ++_fileLoad;
        if (_files.SelectedItem is not GitChoice choice || _state.Repository is not { } repository) return;
        var change = choice.Change;
        _restore.IsEnabled = Selected.Any(GitRepository.CanRestore);
        _edit.IsEnabled = change.Sign != GitSign.Deleted && !change.IsFolder;
        GitPair? pair = null;
        if (_shown?.Change.Path != change.Path) _shown = null;
        await _changesView.ShowAsync(change, () => pair = repository.Read("HEAD", null, change), () => repository.Diff(repository.Last(), null, change));
        if (load != _fileLoad || pair == null) return;
        bool hasParts;
        try { hasParts = !pair.IsTooLarge && await Task.Run(() => repository.HasParts(change, pair)); }
        catch (Exception ex) when (ex is GitException or IOException) { hasParts = false; }
        if (load != _fileLoad) return;
        _shown = hasParts ? new GitChosen { Change = change, Seen = pair } : null;
        if (_parts.TryGetValue(change.Path, out var chosen) && (!hasParts || !Same(chosen.Seen.Before, pair.Before) || !Same(chosen.Seen.After, pair.After)))
        {
            // What was chosen is not there any more, so nothing of the file is chosen now
            _parts.Remove(change.Path);
            Decide(Choices.Where(c => c.Change.Path == change.Path).ToList(), false);
            Say(T("{0} has changed in the meantime. Look at the changes and choose the parts again.", change.Path));
        }
        else ShowParts();
    }

    private static bool Same(byte[]? a, byte[]? b) => a == null || b == null ? a == b : a.Length == b.Length && a.SequenceEqual(b);

    private void OpenDiff()
    {
        if (_files.SelectedItem is not GitChoice choice || _state.Repository is null) return;
        var some = Selected.Count > 1 ? Selected.Select(c => c.Path).ToList() : null;
        GitService.CompareWithLast(_state, "", some, choice.Change.Path);
    }

    private void EditFile()
    {
        if (_files.SelectedItem is not GitChoice { Change: { Sign: not GitSign.Deleted, IsFolder: false } change }) return;
        EditorService.OpenEditor(this, _state.Place.Full(change.Path));
        _state.Ask(now: true);
    }

    // ── What goes into the commit ──

    private void ShowChoice()
    {
        int all = _files.Items.Count, chosen = Choices.Count(c => c.IsChosen);
        bool amends = _amend.IsChecked == true;
        _all.Content = all == 0 ? T("No changes") : T("Selected: {0} of {1}", chosen, all);
        _all.IsEnabled = all > 0;
        _all.IsChecked = chosen == 0 ? false : chosen == all && Choices.All(c => !c.IsPart) ? true : null;
        // Before the first commit there is nothing to return to
        _aside.Visibility = all > 0 && _state.Status?.Commit != null ? Visibility.Visible : Visibility.Collapsed;
        _commit.Content = amends ? chosen > 0 ? T("Correct Commit ({0})", chosen) : T("Correct Commit") : chosen > 0 ? $"{T("Commit|Git")} ({chosen})" : T("Commit|Git");
        _commit.IsEnabled = (chosen > 0 || amends) && MessageText.Length > 0 && _state.Place.Unfinished == null;
        _commitAndSend.IsEnabled = _commit.IsEnabled && _state.Address.Kind != ServerKind.OnlyHere;
        int length = _message.Text.IndexOfAny(new[] { '\r', '\n' }) is >= 0 and var end ? end : _message.Text.Length;
        _length.Text = T("First line: {0} characters", length);
        _length.Visibility = length >= LongLine ? Visibility.Visible : Visibility.Collapsed;
    }

    private void Decide(IReadOnlyCollection<GitChoice> choices, bool on)
    {
        foreach (var c in choices)
        {
            _decisions[c.Change.Path] = c.IsChosen = on;
            c.IsPart = false;
            _parts.Remove(c.Change.Path);
        }
        Ui.Redraw(_files);
        ShowParts();
        ShowChoice();
    }

    private void ToggleSelected()
    {
        var selected = _files.SelectedItems.Cast<GitChoice>().ToList();
        Decide(selected, selected.Any(c => !c.IsChosen || c.IsPart));
    }

    /// <summary>The boxes in the comparison follow the list of files.</summary>
    private void ShowParts()
    {
        if (_shown is not { } shown || Choices.FirstOrDefault(c => c.Change.Path == shown.Change.Path) is not { } choice) { _changesView.View.ShowParts(null); return; }
        _parts.TryGetValue(shown.Change.Path, out var chosen);
        _changesView.View.ShowParts(n => choice.IsChosen && (chosen == null || chosen.Parts.Contains(n)));
    }

    private void TogglePart(int part)
    {
        if (_shown is not { } shown || Choices.FirstOrDefault(c => c.Change.Path == shown.Change.Path) is not { } choice) return;
        int count = _changesView.View.Parts;
        var parts = _parts.TryGetValue(shown.Change.Path, out var before) ? before.Parts : new HashSet<int>(choice.IsChosen ? Enumerable.Range(0, count) : Enumerable.Empty<int>());
        if (!parts.Remove(part)) parts.Add(part);
        _parts.Remove(shown.Change.Path);
        _decisions[shown.Change.Path] = choice.IsChosen = parts.Count > 0;
        choice.IsPart = parts.Count > 0 && parts.Count < count;
        if (choice.IsPart) _parts[shown.Change.Path] = new GitChosen { Change = shown.Change, Seen = shown.Seen, Parts = parts };
        Ui.Redraw(_files);
        ShowParts();
        ShowChoice();
    }

    private async Task CommitAsync(bool send)
    {
        IsEnabled = false;
        int count;
        bool amends = _amend.IsChecked == true, isDone;
        try
        {
            // Nobody may have seen yet that there is a key in a file
            var (changes, commit, keys) = (Choices.Select(c => c.Change).ToList(), _state.Status?.Commit, _keys);
            if (!await GitService.WorkAsync(this, _state, (r, _, _) => keys = FindKeys(r, changes, commit, keys))) return;
            var chosen = Choices.Where(c => c.IsChosen).ToList();
            ShowKeys(keys); // takes the choice away from new finds, but this time the question below counts
            count = chosen.Count;
            if (count == 0 && !amends) return;
            const int most = 12;
            var doubtful = chosen.Where(c => c.Doubt != null).Select(c => $"{c.Change.Path}: {c.Warning}").ToList();
            if (doubtful.Count > 0 && !DialogsService.ShowConfirm(this, T("Commit|Git"), T("Should these files really be committed? After a push, others can see them.") + "\n\n" + string.Join("\n", doubtful.Take(most)) + (doubtful.Count > most ? "\n…" : ""), yes: T("Commit|Git"), enterCancels: true)) return;
            var parts = chosen.Where(c => c.IsPart).Select(c => _parts[c.Change.Path]).ToList();
            isDone = await GitService.CommitAsync(this, _state, MessageText, chosen.Where(c => !c.IsPart).Select(c => c.Change).ToList(), parts, amends);
            if (!isDone) return;
            // What was left out stays left out
            foreach (var c in chosen) _decisions.Remove(c.Change.Path);
            foreach (var p in parts) _decisions[p.Change.Path] = false;
            _parts.Clear();
        }
        finally { IsEnabled = true; }
        _amend.IsChecked = false;
        _typed = _message.Text = _template;
        _files.Focus();
        SayDone(amends ? T("The commit is corrected.") : T("Committed files: {0}", count));
        // Two steps: when sending fails, the commit stays and the message says so
        if (send) await GitService.PushAsync(this, _state, isAfterCommit: true);
    }

    // ── The description ──

    private string _template = "", _typed = "", _lastWords = "";

    /// <summary>What the user has written. A template alone says nothing.</summary>
    private string MessageText
    {
        get
        {
            if (_template.Length == 0) return _message.Text.Trim();
            string text = GitGuard.WithoutComments(_message.Text);
            return text == GitGuard.WithoutComments(_template) ? "" : text;
        }
    }

    private void SetTemplate(string text)
    {
        text = text.Replace("\r\n", "\n").Replace("\n", "\r\n");
        if (text == _template) return;
        bool isUntouched = _message.Text.Length == 0 || _message.Text == _template;
        _template = text;
        if (isUntouched) _message.Text = text;
        ShowChoice();
    }

    private void SetLastCommit(GitLast last, string words)
    {
        _lastWords = words.Replace("\r\n", "\n").Replace("\n", "\r\n");
        _amend.Visibility = last == GitLast.None ? Visibility.Collapsed : Visibility.Visible;
        _amend.IsEnabled = last == GitLast.Free;
        _amend.ToolTip = last switch
        {
            GitLast.Sent => T("This commit is already on the server. Make a new one."), GitLast.Merge => T("This commit joins two branches, so it cannot be corrected here."), _ => null
        };
        if (last == GitLast.Free || _amend.IsChecked != true) return;
        _amend.IsChecked = false;
        _message.Text = _typed;
    }

    private async Task ShowRecentAsync()
    {
        List<string> texts = new();
        if (!await GitService.WorkAsync(this, _state, (r, _, _) => texts = r.Descriptions())) return;
        if (texts.Count == 0) { Say(T("You have written no descriptions here yet.")); return; }
        var menu = GitMenu.Under(_recent);
        foreach (string text in texts)
        {
            string line = text.Split('\n')[0];
            var item = GitMenu.Item((line.Length > 70 ? line.Substring(0, 70) + "…" : line).Replace("_", "__"), () =>
            {
                string words = text.Replace("\r\n", "\n").Replace("\n", "\r\n");
                if (MessageText.Length == 0) _message.Text = words; else _message.SelectedText = words;
                _message.Focus();
                _message.CaretIndex = _message.Text.Length;
            });
            item.ToolTip = text;
            menu.Items.Add(item);
        }
        menu.IsOpen = true;
    }

    // ── Files that Git should not keep, and changes for later ──

    private IEnumerable<object> FileMenu()
    {
        if (_files.SelectedItem is not GitChoice { Change: { } change }) yield break;
        MenuItem Item(string title, string keys, Action action, bool isOn = true)
        {
            var item = GitMenu.Item(title.Replace("_", "__"), action, isOn);
            item.InputGestureText = keys;
            return item;
        }
        yield return Item(T("Side by Side"), MainWindow.ShowKeys("Ctrl+E"), OpenDiff);
        yield return Item(T("Edit"), "F4", EditFile, change.Sign != GitSign.Deleted && !change.IsFolder);
        yield return Item(T("Restore…"), "", () => _ = GitService.RestoreAsync(this, _state, Selected), Selected.Any(GitRepository.CanRestore));
        yield return new Separator();
        yield return Item(T("Ignore"), "", () => _ = IgnoreAsync(change, false));
        if (change.IsUntracked && !change.IsFolder && GitGuard.Ending(change.Path) is { } ending) yield return Item(T("Ignore All {0}", ending), "", () => _ = IgnoreAsync(change, true));
    }

    /// <summary>Writes a file, or all with the same ending, into the list of ignored ones.</summary>
    private async Task IgnoreAsync(GitChange change, bool all)
    {
        string? ending = all ? GitGuard.Ending(change.Path) : null;
        bool isKept = !change.IsUntracked;
        if (isKept && !DialogsService.ShowConfirm(this, T("Ignore"), T("Git already keeps this file, so ignoring alone changes nothing. Should Git stop keeping it? The file stays on the disk, and the next commit removes it from the repository."), yes: T("Stop Keeping"))) return;
        if (!await GitService.WorkAsync(this, _state, (r, _, _) =>
        {
            r.Ignore(ending ?? GitGuard.Pattern(change.Path), change.Path);
            if (isKept) r.StopKeeping(change.Path);
        })) return;
        Say(T("Added to .gitignore: {0}", ending ?? change.Path));
    }

    private async Task PutAsideAsync()
    {
        var chosen = Choices.Where(c => c.IsChosen).Select(c => c.Change).ToList();
        if (GitShelfView.Ask(this, MessageText.Split('\n')[0].Trim(), chosen.Count, _files.Items.Count) is not var (words, isAll)) return;
        if (!isAll)
        {
            bool isMore = false;
            if (!await GitService.WorkAsync(this, _state, (r, _, _) => isMore = r.IsMorePrepared(chosen))) return;
            if (isMore && !DialogsService.ShowConfirm(this, T("Put Aside for Later"), T("Another program has prepared changes in other files too, and Git would put them aside together with these. Put all changes aside?"), yes: T("Put All Aside"))) return;
            isAll = isMore;
        }
        bool isDone = false;
        if (!await GitService.WorkAsync(this, _state, (r, _, _) => isDone = r.Shelve(words, isAll ? null : chosen))) return;
        Say(T(isDone ? "Changes put aside. They wait in the list on the left." : "There was nothing to put aside."));
    }
}
