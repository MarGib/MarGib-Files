using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Threading;
using MarGibFiles.Editing;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using ContextMenu = System.Windows.Controls.ContextMenu;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using ListBox = System.Windows.Controls.ListBox;
using MenuItem = System.Windows.Controls.MenuItem;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;
using TextSearch = MarGibFiles.Editing.TextSearch;

namespace MarGibFiles.Controls;

/// <summary>
/// A text for looking at and for changing. It opens for looking, where Space and Esc close the window;
/// F4 begins editing in the same place. Nothing is ever changed before that.
/// </summary>
internal sealed partial class EditorView : DockPanel
{
    private const int SearchedAtOnce = 1_500_000;

    private readonly Window _window;
    private readonly string _path, _name, _title;
    private readonly CodeView _view = new();
    private readonly StackPanel _buttons = new() { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
    private readonly TextBlock _place = Ui.Note(""), _notice = Ui.Text("", size: 12);
    private readonly Button _languageButton, _encodingButton, _endsButton;
    private readonly Border _noticeBar;
    private bool _edits, _isCut, _isBeginning, _isLoaded;
    private Encoding _encoding = TextFiles.Utf8;
    private DateTime _onDisk;
    private readonly Func<Window, Task>? _send;
    private bool _isSending;

    public bool WasSaved { get; private set; }
    /// <summary>What to select when the file is there; the line counts from one.</summary>
    public (int Line, int Column, int Length)? GoesTo;
    /// <summary>Keys are not typed into anything, so they can mean something else.</summary>
    public bool IsOnlyRead => !_edits && _view.IsKeyboardFocusWithin;
    private TextDocument Text => _view.Document;

    /// <param name="send">Brings the saved file to where it belongs, when that is not here.</param>
    public EditorView(Window window, string path, bool edits, Func<Window, Task>? send = null, string? title = null)
    {
        (_send, _title) = (send, title ?? Path.GetFileName(path));
        (_window, _path, _name, _edits) = (window, path, Path.GetFileName(path), edits);
        AutomationProperties.SetName(_view, _name);

        _view.ShowsNumbers = EditorOptions.ShowsNumbers;
        _view.ShowsColors = EditorOptions.ShowsColors;
        _view.Wraps = EditorOptions.Wraps;
        _view.ShowsMarks = EditorOptions.ShowsMarks;
        _view.TextSize = EditorOptions.TextSize;
        _view.TextSizeChanged += () => { EditorOptions.TextSize = _view.TextSize; EditorOptions.Tell(); };
        _view.Moved += OnMoved;
        _view.Edited += OnEdited;

        // ── The bottom row ──

        _languageButton = Flat(ShowLanguages);
        _encodingButton = Flat(ShowEncodings);
        _endsButton = Flat(ShowEnds);
        _place.VerticalAlignment = VerticalAlignment.Center;
        _place.TextWrapping = TextWrapping.NoWrap;
        _place.Margin = new Thickness(0, 0, 8, 0);
        var status = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (UIElement part in new UIElement[] { _place, _languageButton, _encodingButton, _endsButton }) status.Children.Add(part);
        var bottom = new DockPanel { Margin = new Thickness(14, 8, 14, 9) };
        SetDock(_buttons, Dock.Right);
        bottom.Children.Add(_buttons);
        bottom.Children.Add(status);
        var bar = new Border { Child = bottom, BorderThickness = new Thickness(0, 1, 0, 0) };
        bar.SetResourceReference(Border.BackgroundProperty, "BgCard");
        bar.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");

        _noticeBar = new Border { Child = _notice, Padding = new Thickness(14, 6, 14, 7), Visibility = Visibility.Collapsed };
        _noticeBar.SetResourceReference(Border.BackgroundProperty, "CmpDiffBg");
        MakeFindBar();
        MakeResults();

        foreach (var (part, side) in new (UIElement, Dock)[] { (_findBar, Dock.Top), (_noticeBar, Dock.Top), (bar, Dock.Bottom), (_resultsBox, Dock.Bottom) })
        {
            SetDock(part, side);
            Children.Add(part);
        }
        Children.Add(_view);

        MakeButtons();
        _view.ContextMenu = new ContextMenu();
        _view.ContextMenuOpening += (_, _) => FillContextMenu(_view.ContextMenu);
        Loaded += async (_, _) => { _view.Focus(); await LoadAsync(); };
        window.Activated += LookAtDisk;
        _view.CommitWanted += OpenCommit;
        window.Closing += OnClosing;
    }

    /// <summary>The window closes, or shows another file.</summary>
    public void Leave()
    {
        _window.Activated -= LookAtDisk;
        _window.Closing -= OnClosing;
        _stop.Cancel();
        _left.Cancel();
    }

    private Button Flat(Action action)
    {
        var b = new Button { Style = (Style)FindResource("FlatButton"), Focusable = false };
        b.Click += (_, _) => action();
        return b;
    }

    private void MakeButtons()
    {
        _buttons.Children.Clear();
        void Add(string title, Action action, string tip, bool main = false)
        {
            var b = Ui.Button(_window, title, action, main);
            b.IsDefault = false; // Enter belongs to the text
            b.Focusable = false; // and so does Space
            if (tip.Length > 0) b.ToolTip = MainWindow.ShowKeys(tip);
            _buttons.Children.Add(b);
        }
        Add(T("Find"), () => ShowFind(false), "Ctrl+F");
        Add("Aa", () => Open(ViewMenu()), T("View|menu"));
        if (_edits)
        {
            Add(T("Tidy Up"), () => Open(TextMenu()), "");
            Add(T("Save"), () => Save(), "Ctrl+S", true);
        }
        else
        {
            Add(T("Show in Explorer"), () => Process.Start("explorer.exe", $"/select,\"{_path}\""), "");
            Add(T("Open"), OpenElsewhere, "");
            if (Origin == null) Add(T("Edit"), BeginEditing, "F4", true); // what is typed into a copy of a version would be lost
        }
        _view.IsReadOnly = !_edits;
        _encodingButton.IsHitTestVisible = _endsButton.IsHitTestVisible = _edits;
        ShowReplaceRow();
        ShowStatus();
    }

    private void OpenElsewhere()
    {
        try { Process.Start(new ProcessStartInfo(_path) { UseShellExecute = true }); }
        catch (System.ComponentModel.Win32Exception ex) { DialogsService.ShowInfo(_window, _name, ex.Message, "✕", "#EF4444"); }
    }

    private void BeginEditing()
    {
        if (_edits || !_isLoaded || Origin != null) return;
        if (_isCut) { DialogsService.ShowInfo(_window, _name, T("Files over {0} can only be viewed.", FileEntryItem.FormatBytes(EditorService.LargestEdited))); return; }
        _edits = true;
        MakeButtons();
        _view.Focus();
    }

    // ── The file ──

    private async Task LoadAsync(bool again = false)
    {
        if (!again) Notice(T("Opening…"));
        try
        {
            EditorService.LoadLanguages();
            var (text, encoding, isCut, isBeginning, time) = await Task.Run(() =>
            {
                string path = SafeCopy.Long(_path);
                var changed = File.Exists(path) ? File.GetLastWriteTimeUtc(path) : default;
                if (!File.Exists(path)) return (new TextDocument(), (Encoding)TextFiles.Utf8, false, false, changed);
                using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                bool cut = file.Length > EditorService.LargestEdited;
                var bytes = new byte[Math.Min(file.Length, EditorService.LargestShown)];
                int read = 0, n;
                while (read < bytes.Length && (n = file.Read(bytes, read, bytes.Length - read)) > 0) read += n;
                bool beginning = file.Length > bytes.Length;
                var (s, e) = TextFiles.Decode(bytes, read, beginning);
                return (new TextDocument(s), e, cut, beginning, changed);
            });
            var (place, chosen) = (Text.Caret, _view.Grammar);
            (_encoding, _isCut, _isBeginning, _onDisk, _isLoaded) = (encoding, isCut, isBeginning, time, true);
            _view.Document = text;
            _view.Grammar = again ? chosen : Syntax.Detect(_name, text[0]);
            if (_view.Grammar?.UsesTabs == true) _view.Indent = "\t";
            if (_isCut && _edits) { _edits = false; MakeButtons(); }
            Notice(_isBeginning ? T("The first {0} are shown.", FileEntryItem.FormatBytes(EditorService.LargestShown)) : _view.IsTooLargeForColors ? T("This file is too large for colors.") : "");
            if (again) { text.MoveTo(place); _view.Settle(); }
            else if (GoesTo is var (line, column, length))
            {
                text.Select(new Place(line - 1, column), new Place(line - 1, column + length));
                _view.UpdateLayout();
                _view.Settle(inMiddle: true);
            }
            RunSearch(false);
            ShowStatus();
            await OfferPeopleAsync();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Notice(ex.Message);
        }
    }

    private void Notice(string text)
    {
        _notice.Text = text;
        _noticeBar.Visibility = text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>A file that another program has changed is read again, unless there is something to lose here.</summary>
    private async void LookAtDisk(object? sender, EventArgs e)
    {
        try { if (!_isLoaded || Text.IsChanged || !File.Exists(_path) || File.GetLastWriteTimeUtc(_path) == _onDisk) return; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return; }
        await LoadAsync(again: true);
    }

    private bool Save()
    {
        if (!_edits || !_isLoaded || _isSending) return false;
        try
        {
            if (File.Exists(_path) && File.GetLastWriteTimeUtc(_path) != _onDisk
                && !DialogsService.ShowConfirm(_window, T("The file was changed by another program."), T("Saving replaces those changes."), isDanger: true, yes: T("Save anyway"), enterCancels: true)) return false;
            for (int i = 0; i < Text.Count; i++)
            {
                int lost = TextFiles.FirstLost(Text[i], _encoding);
                if (lost < 0) continue;
                Text.Select(new Place(i, lost), Text.Next(new Place(i, lost)));
                _view.Settle(inMiddle: true);
                if (!DialogsService.ShowConfirm(_window, T("Save"), T("“{0}” in line {1} does not exist in {2}.", Text.SelectedText, i + 1, TextFiles.NameOf(_encoding)), yes: T("Save as UTF-8"))) return false;
                _encoding = TextFiles.Utf8;
                break;
            }
            TextFiles.Save(_path, Text.GetText(), _encoding);
            _onDisk = File.GetLastWriteTimeUtc(_path);
            if (_send != null && !Send()) return false;
            Text.MarkSaved();
            WasSaved = true;
            ShowStatus();
            if (_view.People != null) _ = ShowPeopleAsync();
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            DialogsService.ShowInfo(_window, _name, ex.Message, "✕", "#EF4444");
            return false;
        }
    }

    /// <summary>The window stays drawn, but nothing can be typed until the file is there.</summary>
    private bool Send()
    {
        _isSending = true;
        _window.IsEnabled = false;
        try
        {
            var sending = _send!(_window);
            var wait = new DispatcherFrame();
            _ = sending.ContinueWith(_ => wait.Continue = false, TaskScheduler.FromCurrentSynchronizationContext());
            Dispatcher.PushFrame(wait);
            sending.GetAwaiter().GetResult();
            return true;
        }
        catch (OperationCanceledException) { return false; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            DialogsService.ShowInfo(_window, T("Not saved on the server"), ex.Message, "✕", "#EF4444");
            return false;
        }
        finally
        {
            _isSending = false;
            _window.IsEnabled = true;
            _view.Focus();
        }
    }

    private void OnClosing(object? sender, System.ComponentModel.CancelEventArgs e)
    {
        if (_isSending) { e.Cancel = true; return; }
        if (!_edits || !Text.IsChanged) return;
        switch (DialogsService.AskToSave(_window, T("Save changes to “{0}”?", _name)))
        {
            case true: e.Cancel = !Save(); break;
            case null: e.Cancel = true; break;
        }
    }

    // ── Keys ──

    public void OnKey(KeyEventArgs e)
    {
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        var mods = Keyboard.Modifiers;
        bool inText = _view.IsKeyboardFocusWithin;
        e.Handled = true;
        switch (key)
        {
            case Key.Escape when mods == ModifierKeys.None:
                if (_findBar.Visibility == Visibility.Visible) HideFind();
                else if (_resultsBox.Visibility == Visibility.Visible) HideResults();
                else _window.Close();
                return;
            case Key.Space when !_edits && inText && mods == ModifierKeys.None: _window.Close(); return;
            case Key.F3 when !_edits && mods == ModifierKeys.None && _findBar.Visibility != Visibility.Visible: _window.Close(); return; // F3 opened it
            case Key.F4 when mods == ModifierKeys.None: BeginEditing(); return;
            case Key.S when mods == ModifierKeys.Control: if (_edits) Save(); return;
            case Key.F when mods == ModifierKeys.Control: ShowFind(false); return;
            case Key.H when mods == ModifierKeys.Control: ShowFind(true); return;
            case Key.G when mods == ModifierKeys.Control: AskForLine(); return;
            case Key.F3 when mods is ModifierKeys.None or ModifierKeys.Shift:
                if (_find.Text.Length == 0) ShowFind(false); else Step(mods == ModifierKeys.Shift ? -1 : 1);
                return;
        }
        e.Handled = false;
    }

    private void AskForLine()
    {
        string? answer = DialogsService.PromptText(_window, T("Go to Line…"), T("Line number, from 1 to {0}:", Text.Count), (Text.Caret.Line + 1).ToString());
        if (int.TryParse(answer, out int number)) _view.GoToLine(number);
        _view.Focus();
    }

    // ── The bottom row ──

    private int _sameCount;

    private void OnMoved()
    {
        MarkSameWords();
        ShowStatus();
    }

    private void OnEdited()
    {
        RunSearch(false);
        ShowStatus();
    }

    private void ShowStatus()
    {
        var parts = new List<string> { T("Line {0}, column {1}", (Text.Caret.Line + 1).ToString("N0"), Text.Caret.Column + 1) };
        if (Text.HasSelection)
        {
            var (first, last) = Text.SelectedLines();
            if (last - first < 20_000)
            {
                var (characters, _, lines) = TextTools.Count(Text, Text.From, Text.To);
                parts.Add(T("Selected: {0}", characters.ToString("N0")) + (lines > 1 ? $" ({T("Lines: {0}", lines.ToString("N0"))})" : ""));
            }
            if (_sameCount > 1) parts.Add(T("In the file: {0}", _sameCount.ToString("N0")));
        }
        else parts.Add(T("Lines: {0}", Text.Count.ToString("N0")));
        _place.Text = string.Join("   •   ", parts);
        _languageButton.Content = _view.Grammar?.Name ?? T("Plain text");
        _encodingButton.Content = TextFiles.NameOf(_encoding);
        _endsButton.Content = EndName(Text.NewLine) + (Text.HasMixedEnds ? " +" : "");
        _window.Title = _edits && Text.IsChanged ? "● " + _title : _title;
    }

    private static string EndName(LineEnd end) => end switch { LineEnd.Lf => "LF", LineEnd.Cr => "CR", _ => "CRLF" };

    /// <summary>The other places of a selected word, with their number in the bottom row.</summary>
    private void MarkSameWords()
    {
        _sameCount = 0;
        IReadOnlyList<Hit> hits = Array.Empty<Hit>();
        if (Text.HasSelection && Text.From.Line == Text.To.Line && Text.To.Column - Text.From.Column is >= 2 and <= 100 && _findBar.Visibility != Visibility.Visible)
        {
            string word = Text.SelectedText;
            if (word.All(TextDocument.IsWord) && Text.WordAt(Text.From) == (Text.From, Text.To) && Size() <= SearchedAtOnce)
            {
                hits = new TextSearch(word, true, true, false).FindAll(Text.Lines(0, Text.Count));
                _sameCount = hits.Count;
            }
        }
        _view.ShowSame(hits.Count > 1 ? hits : Array.Empty<Hit>());
    }

    private (TextDocument Text, int Version, long Size) _measured;
    private long Size()
    {
        if (!ReferenceEquals(_measured.Text, Text) || _measured.Version != Text.Version)
        {
            long size = 0;
            for (int i = 0; i < Text.Count; i++) size += Text[i].Length;
            _measured = (Text, Text.Version, size);
        }
        return _measured.Size;
    }

    // ── Menus ──

    private static MenuItem Item(string title, Action action, string keys = "", bool isOn = false)
    {
        var item = new MenuItem { Header = title.Replace("_", "__"), InputGestureText = MainWindow.ShowKeys(keys), IsChecked = isOn };
        item.Click += (_, _) => action();
        return item;
    }

    private static MenuItem Group(string title, params object[] items)
    {
        var group = new MenuItem { Header = title };
        foreach (var item in items) group.Items.Add(item);
        return group;
    }

    private void Open(IEnumerable<object> items)
    {
        var menu = new ContextMenu { PlacementTarget = this, Placement = PlacementMode.MousePoint };
        foreach (var item in items) menu.Items.Add(item);
        menu.Closed += (_, _) => _view.Focus();
        menu.IsOpen = true;
    }

    private IEnumerable<object> ViewMenu()
    {
        void Set(Action change) { change(); EditorOptions.Tell(); }
        yield return Item(T("Line numbers"), () => Set(() => EditorOptions.ShowsNumbers = _view.ShowsNumbers = !_view.ShowsNumbers), "", _view.ShowsNumbers);
        yield return Item(T("Colors of the code"), () => Set(() => EditorOptions.ShowsColors = _view.ShowsColors = !_view.ShowsColors), "", _view.ShowsColors);
        yield return Item(T("Wrap lines"), () => Set(() => EditorOptions.Wraps = _view.Wraps = !_view.Wraps), "", _view.Wraps);
        yield return Item(T("Spaces, tabs and ends of lines"), () => Set(() => EditorOptions.ShowsMarks = _view.ShowsMarks = !_view.ShowsMarks), "", _view.ShowsMarks);
        if (_inGit != null) yield return Item(T("Who Changed the Lines"), () => { if (_view.People != null) _view.People = null; else _ = ShowPeopleAsync(); }, "", _view.People != null);
        yield return new Separator();
        yield return Item(T("Larger text"), () => _view.TextSize++, "Ctrl++");
        yield return Item(T("Smaller text"), () => _view.TextSize--, "Ctrl+−");
        yield return Item(T("Normal text size"), () => _view.TextSize = 13, "Ctrl+0");
        yield return new Separator();
        yield return Item(T("Go to Line…"), AskForLine, "Ctrl+G");
        yield return Item(T("Statistics"), ShowStatistics);
    }

    private IEnumerable<object> TextMenu()
    {
        var comment = Item(T("Comment"), _view.ToggleComment, "Ctrl+/");
        comment.IsEnabled = _view.Grammar?.Comment.Open.Length > 0;
        yield return comment;
        yield return Item(T("Duplicate"), () => _view.Do(EditCommands.Duplicate), "Ctrl+D");
        yield return Item(T("Delete Line"), () => _view.Do(EditCommands.DeleteLines), "Ctrl+Shift+K");
        yield return Item(T("Move Line Up"), () => _view.Do(d => EditCommands.MoveLines(d, -1)), "Alt+↑");
        yield return Item(T("Move Line Down"), () => _view.Do(d => EditCommands.MoveLines(d, 1)), "Alt+↓");
        yield return new Separator();
        yield return Group(T("Lines"),
            Item(T("Sort from A to Z"), () => OnLines(x => TextTools.Sort(x, false))), Item(T("Sort from Z to A"), () => OnLines(x => TextTools.Sort(x, true))), new Separator(),
            Item(T("Remove repeated lines"), () => OnLines(TextTools.RemoveRepeated)), Item(T("Remove empty lines"), () => OnLines(TextTools.RemoveEmpty)),
            Item(T("Remove spaces at the ends of lines"), () => OnLines(TextTools.TrimEnds)), Item(T("Join lines"), () => OnLines(TextTools.Join, needsSelection: true)));
        yield return Group(T("Letters and spaces"),
            Item(T("UPPERCASE"), () => OnSelection(TextTools.Upper)), Item(T("lowercase"), () => OnSelection(TextTools.Lower)), Item(T("Each Word Capitalized"), () => OnSelection(TextTools.Title)), new Separator(),
            Item(T("Tabs to spaces"), () => { OnLines(x => x.Select(s => TextTools.TabsToSpaces(s, TextTools.TabWidth)).ToArray()); _view.Indent = "    "; }),
            Item(T("Spaces to tabs"), () => { OnLines(x => x.Select(s => TextTools.SpacesToTabs(s, _view.Indent == "\t" ? TextTools.TabWidth : _view.Indent.Length)).ToArray()); _view.Indent = "\t"; }));
        yield return Group("JSON, XML",
            Item(T("Format {0}", "JSON"), () => Tidy("JSON", s => TextTools.Json(s, _view.Indent))), Item(T("Minify {0}", "JSON"), () => Tidy("JSON", s => TextTools.Json(s, null))), new Separator(),
            Item(T("Format {0}", "XML"), () => Tidy("XML", s => TextTools.Xml(s, _view.Indent))), Item(T("Minify {0}", "XML"), () => Tidy("XML", s => TextTools.Xml(s, null))));
        yield return new Separator();
        yield return Item(T("Statistics"), ShowStatistics);
    }

    private void FillContextMenu(ContextMenu menu)
    {
        menu.Items.Clear();
        if (_edits)
        {
            var undo = Item(T("Undo"), _view.Undo, "Ctrl+Z");
            var redo = Item(T("Redo"), _view.Redo, "Ctrl+Shift+Z");
            (undo.IsEnabled, redo.IsEnabled) = (Text.CanUndo, Text.CanRedo);
            foreach (var item in new object[] { undo, redo, new Separator(), Item(T("Cut"), _view.Cut, "Ctrl+X") }) menu.Items.Add(item);
        }
        menu.Items.Add(Item(T("Copy"), _view.Copy, "Ctrl+C"));
        if (_edits) menu.Items.Add(Item(T("Paste"), _view.Paste, "Ctrl+V"));
        menu.Items.Add(new Separator());
        menu.Items.Add(Item(T("Select All"), _view.SelectAll, "Ctrl+A"));
        menu.Items.Add(Item(T("Find"), () => ShowFind(false), "Ctrl+F"));
        if (!_edits) { menu.Items.Add(new Separator()); menu.Items.Add(Item(T("Edit"), BeginEditing, "F4")); return; }
        menu.Items.Add(new Separator());
        foreach (var item in TextMenu()) menu.Items.Add(item);
    }

    private void ShowLanguages()
    {
        if (!_isLoaded) return;
        var items = new List<object> { Item(T("Plain text"), () => Choose(null), "", _view.Grammar == null), new Separator() };
        items.AddRange(Syntax.All.OrderBy(l => l.Name, StringComparer.OrdinalIgnoreCase).Select(l => Item(l.Name, () => Choose(l), "", l == _view.Grammar)));
        Open(items);
        void Choose(Syntax? language) { _view.Grammar = language; ShowStatus(); }
    }

    private void ShowEncodings() => Open(TextFiles.Choices.Select(e => Item(TextFiles.NameOf(e), () =>
    {
        if (TextFiles.NameOf(e) == TextFiles.NameOf(_encoding)) return;
        _encoding = e;
        Text.MarkUnsaved();
        ShowStatus();
    }, "", TextFiles.NameOf(e) == TextFiles.NameOf(_encoding))));

    private void ShowEnds() => Open(new[] { LineEnd.CrLf, LineEnd.Lf }.Select(end => Item(end == LineEnd.Lf ? "LF (Linux, macOS)" : "CRLF (Windows)", () => _view.Do(d => d.SetNewLine(end)), "", Text.NewLine == end && !Text.HasMixedEnds)));

    // ── Tidying ──

    /// <summary>Changes the selected lines, or all of them.</summary>
    private void OnLines(Func<string[], string[]> change, bool needsSelection = false)
    {
        var (first, last) = Text.SelectedLines();
        if (first == last)
        {
            if (needsSelection) last = Math.Min(Text.Count - 1, first + 1);
            else (first, last) = (0, Text.Count - 1);
        }
        // The empty line after the last end is not a line of the text
        if (last == Text.Count - 1 && last > first && Text[last].Length == 0) last--;
        var old = Text.Lines(first, last - first + 1);
        var lines = change(old);
        if (lines.SequenceEqual(old)) return;
        bool selects = Text.HasSelection;
        var caret = Text.Caret;
        _view.Do(d => d.Do(() =>
        {
            d.ReplaceLines(first, old.Length, lines);
            if (selects && lines.Length > 0) d.Select(new Place(first, 0), new Place(first + lines.Length - 1, lines[lines.Length - 1].Length)); else d.MoveTo(caret);
        }));
    }

    /// <summary>Changes the selected text, or the word at the caret.</summary>
    private void OnSelection(Func<string, string> change)
    {
        var (from, to) = Text.HasSelection ? (Text.From, Text.To) : Text.WordAt(Text.Caret);
        string old = Text.GetText(from, to, "\n"), now = change(old);
        if (now == old) return;
        _view.Do(d => d.Do(() =>
        {
            d.Replace(from, to, now);
            d.Select(from, d.Caret);
        }));
    }

    private void Tidy(string kind, Func<string, string> change)
    {
        var (from, to) = Text.HasSelection ? (Text.From, Text.To) : (new Place(0, 0), Text.End);
        try
        {
            string old = Text.GetText(from, to, "\n"), now = change(old);
            if (!Text.HasSelection && old.EndsWith("\n", StringComparison.Ordinal)) now += "\n";
            if (now == old) return;
            _view.Do(d => d.Do(() => { d.Replace(from, to, now); d.MoveTo(from); }));
        }
        catch (TextTools.MistakeException ex)
        {
            var at = ex.At.Line == 0 ? new Place(from.Line, from.Column + ex.At.Column) : new Place(from.Line + ex.At.Line, ex.At.Column);
            Text.MoveTo(at);
            _view.Settle(inMiddle: true);
            DialogsService.ShowInfo(_window, T("This is not correct {0}.", kind), T("Line {0}, column {1}", at.Line + 1, at.Column + 1) + (ex.Message.Length > 0 ? "\n" + T("Expected: {0}", ex.Message) : ""), "⚠", "#F59E0B");
        }
    }

    private void ShowStatistics()
    {
        string Row((int Characters, int Words, int Lines) c) => T("Characters: {0}\nWords: {1}\nLines: {2}", c.Characters.ToString("N0"), c.Words.ToString("N0"), c.Lines.ToString("N0"));
        string text = Row(TextTools.Count(Text, new Place(0, 0), Text.End));
        if (Text.HasSelection) text = T("In the whole file") + "\n" + text + "\n\n" + T("In the selection") + "\n" + Row(TextTools.Count(Text, Text.From, Text.To));
        DialogsService.ShowInfo(_window, T("Statistics"), text);
        _view.Focus();
    }

    // ── Finding ──

    private readonly Border _findBar = new() { BorderThickness = new Thickness(0, 0, 0, 1), Padding = new Thickness(14, 8, 14, 8), Visibility = Visibility.Collapsed };
    private readonly TextBox _find = Ui.Input(width: 260), _replace = Ui.Input(width: 260);
    private readonly ToggleButton _case = new(), _words = new(), _pattern = new();
    private readonly CheckBox _inSelection = new() { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12, 0, 0, 0) };
    private readonly TextBlock _count = Ui.Note("");
    private Button _openReplace = null!;
    private readonly StackPanel _replaceRow = new() { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 0), Visibility = Visibility.Collapsed };
    private readonly DispatcherTimer _wait = new() { Interval = TimeSpan.FromMilliseconds(120) };
    private CancellationTokenSource _stop = new();
    private List<Hit> _hits = new();
    private int _hit = -1;
    private bool _wantsReplace;
    private (Place From, Place To)? _scope;
    private Place _origin;

    private void MakeFindBar()
    {
        _findBar.SetResourceReference(Border.BackgroundProperty, "BgCard");
        _findBar.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");
        AutomationProperties.SetName(_find, T("Find"));
        AutomationProperties.SetName(_replace, Bare(T("Replace with:")));
        foreach (var (button, sign, tip) in new[] { (_case, "Aa", T("Match case")), (_words, "|ab|", T("Whole words")), (_pattern, ".*", T("Regular expression")) })
        {
            (button.Content, button.ToolTip, button.Focusable) = (sign, tip, false);
            button.Style = (Style)FindResource("SignToggle");
            AutomationProperties.SetName(button, tip);
            button.Checked += (_, _) => RunSearch(true);
            button.Unchecked += (_, _) => RunSearch(true);
        }
        Button Sign(string sign, string tip, Action action)
        {
            var b = Ui.Button(_window, sign, action);
            (b.MinWidth, b.ToolTip, b.Focusable, b.Padding) = (34, tip, false, new Thickness(8, 5, 8, 6));
            AutomationProperties.SetName(b, tip);
            return b;
        }
        _count.VerticalAlignment = VerticalAlignment.Center;
        _count.Margin = new Thickness(12, 0, 0, 0);
        _count.TextWrapping = TextWrapping.NoWrap;
        _openReplace = Sign(T("Replace"), T("Replace") + " (Ctrl+H)", () => ShowFind(true));
        var row = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (UIElement part in new UIElement[] { _find, _case, _words, _pattern, Sign("↑", T("Previous") + " (Shift+F3)", () => Step(-1)), Sign("↓", T("Next") + " (F3)", () => Step(1)), Sign(T("Find All"), T("Find All"), ShowResults), _openReplace, _count }) row.Children.Add(part);
        _inSelection.Content = T("Only in the selection");
        _inSelection.Focusable = false;
        _inSelection.Click += (_, _) => { _scope = _inSelection.IsChecked == true && Text.HasSelection ? (Text.From, Text.To) : null; _inSelection.IsChecked = _scope != null; RunSearch(false); };
        foreach (UIElement part in new UIElement[] { _replace, Sign(T("Replace"), T("Replace"), ReplaceOne), Sign(T("Replace All"), T("Replace All"), ReplaceAll), _inSelection }) _replaceRow.Children.Add(part);
        var close = Sign("✕", T("Close"), HideFind);
        close.VerticalAlignment = VerticalAlignment.Top;
        var rows = new StackPanel();
        rows.Children.Add(row);
        rows.Children.Add(_replaceRow);
        var all = new DockPanel();
        SetDock(close, Dock.Right);
        all.Children.Add(close);
        all.Children.Add(rows);
        _findBar.Child = all;

        _wait.Tick += (_, _) => { _wait.Stop(); RunSearch(true); };
        _find.TextChanged += (_, _) => { _wait.Stop(); _wait.Start(); };
        _find.PreviewKeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; if (_wait.IsEnabled) { _wait.Stop(); RunSearch(true); } else Step(Keyboard.Modifiers == ModifierKeys.Shift ? -1 : 1); } };
        _replace.PreviewKeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; ReplaceOne(); } };
    }

    private void ShowFind(bool replaces)
    {
        if (!_isLoaded) return;
        if (replaces && !_edits) replaces = false; // nothing can be replaced while only looking
        bool wasHidden = _findBar.Visibility != Visibility.Visible;
        _wantsReplace = replaces || (_wantsReplace && !wasHidden);
        _findBar.Visibility = Visibility.Visible;
        ShowReplaceRow();
        _origin = Text.From;
        _view.ShowSame(Array.Empty<Hit>());
        if (Text.HasSelection && Text.From.Line == Text.To.Line) _find.Text = Text.SelectedText;
        else if (Text.HasSelection && replaces) { _scope = (Text.From, Text.To); _inSelection.IsChecked = true; }
        RunSearch(false);
        Dispatcher.BeginInvoke(DispatcherPriority.Input, new Action(() => { _find.Focus(); _find.SelectAll(); }));
    }

    private void ShowReplaceRow()
    {
        _replaceRow.Visibility = _edits && _wantsReplace ? Visibility.Visible : Visibility.Collapsed;
        _openReplace.Visibility = _edits && !_wantsReplace ? Visibility.Visible : Visibility.Collapsed;
    }

    private void HideFind()
    {
        _findBar.Visibility = Visibility.Collapsed;
        (_scope, _inSelection.IsChecked) = (null, false);
        _view.ShowHits(_hits = new(), _hit = -1);
        _view.Focus();
        OnMoved();
    }

    private TextSearch? MakeSearch()
    {
        try { return _find.Text.Length == 0 ? null : new TextSearch(_find.Text, _case.IsChecked == true, _words.IsChecked == true, _pattern.IsChecked == true); }
        catch (ArgumentException) { ShowCount(T("The expression is not correct."), true); return null; }
    }

    private void ShowCount(string text, bool isProblem = false)
    {
        _count.Text = text;
        _count.SetResourceReference(TextBlock.ForegroundProperty, isProblem ? "AccentRed" : "TextSecondary");
    }

    /// <summary>Finds everything at once. Large texts are searched in the background.</summary>
    /// <param name="goes">Whether to show the first hit after the place where the search began.</param>
    private async void RunSearch(bool goes)
    {
        _stop.Cancel();
        _stop = new CancellationTokenSource();
        var stop = _stop.Token;
        if (_findBar.Visibility != Visibility.Visible) { MarkSameWords(); return; }
        ShowCount("");
        var search = MakeSearch();
        if (search == null) { _view.ShowHits(_hits = new(), _hit = -1); FillResults(); return; }
        try
        {
            var lines = Text.Lines(0, Text.Count);
            var hits = Size() <= SearchedAtOnce ? search.FindAll(lines, stop) : await Task.Run(() => search.FindAll(lines, stop), stop);
            if (stop.IsCancellationRequested) return;
            if (_scope is { } s) hits = hits.Where(h => h.From >= s.From && h.To <= s.To).ToList();
            _hits = hits;
            _hit = hits.FindIndex(h => h.From == Text.From && h.To == Text.To);
            _view.ShowHits(_hits, _hit);
            if (goes && hits.Count > 0) Choose(Math.Max(0, hits.FindIndex(h => h.From >= _origin)));
            ShowPosition();
            FillResults();
        }
        catch (OperationCanceledException) { }
        catch (RegexMatchTimeoutException) { ShowCount(T("The expression takes too long."), true); }
    }

    private void ShowPosition() => ShowCount(_hits.Count == 0 ? T("Nothing found") : _hit >= 0 ? T("{0} of {1}", (_hit + 1).ToString("N0"), _hits.Count.ToString("N0")) : T("Found: {0}", _hits.Count.ToString("N0")), _hits.Count == 0);

    private void Choose(int index)
    {
        _hit = index;
        Text.Select(_hits[index].From, _hits[index].To);
        _view.ShowHits(_hits, _hit);
        _view.Settle(inMiddle: true);
        ShowPosition();
    }

    /// <summary>To the next or the previous hit; after the last one comes the first.</summary>
    private void Step(int by)
    {
        if (_findBar.Visibility != Visibility.Visible)
        {
            _findBar.Visibility = Visibility.Visible;
            RunSearch(false);
        }
        if (_hits.Count == 0) return;
        int next = by > 0 ? _hits.FindIndex(h => h.From >= Text.To && !(h.From == Text.From && h.To == Text.To)) : _hits.FindLastIndex(h => h.To <= Text.From);
        Choose(next >= 0 ? next : by > 0 ? 0 : _hits.Count - 1);
        _origin = Text.From;
    }

    private void ReplaceOne()
    {
        if (!_edits || MakeSearch() is not { } search) return;
        if (_hit < 0 || _hits[_hit].From != Text.From || _hits[_hit].To != Text.To) { Step(1); return; }
        var hit = _hits[_hit];
        if (search.ReplacementFor(Text[hit.Line], hit, _replace.Text) is not { } with) return;
        if (_scope is { } s && s.To.Line == hit.Line) _scope = (s.From, new Place(s.To.Line, s.To.Column + with.Length - hit.Length));
        _view.Do(d => d.Replace(hit.From, hit.To, with));
        var after = Text.Caret;
        RunSearch(false);
        if (_hits.Count > 0) Choose(_hits.FindIndex(h => h.From >= after) is var i && i >= 0 ? i : 0);
    }

    private void ReplaceAll()
    {
        if (!_edits || MakeSearch() is not { } search) return;
        var (from, to) = _scope ?? (new Place(0, 0), Text.End);
        int count = 0;
        try { _view.Do(d => count = search.ReplaceAll(d, from, to, _replace.Text)); }
        catch (RegexMatchTimeoutException) { ShowCount(T("The expression takes too long."), true); return; }
        (_scope, _inSelection.IsChecked) = (null, false);
        RunSearch(false);
        Dispatcher.BeginInvoke(DispatcherPriority.ContextIdle, new Action(() => ShowCount(T("Replaced: {0}", count.ToString("N0")))));
    }

    // ── All hits as a list ──

    private readonly Border _resultsBox = new() { BorderThickness = new Thickness(0, 1, 0, 0), Height = 190, Visibility = Visibility.Collapsed };
    private readonly ListBox _results = new() { BorderThickness = new Thickness(0) };

    private sealed class Result
    {
        public Hit Hit;
        public string Text = "";
        public override string ToString() => Text;
    }

    private void MakeResults()
    {
        _resultsBox.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");
        _resultsBox.SetResourceReference(Border.BackgroundProperty, "BgPrimary");
        _results.SetResourceReference(System.Windows.Controls.Control.FontFamilyProperty, "CodeFont");
        _results.FontSize = 12;
        _results.Margin = new Thickness(6);
        AutomationProperties.SetName(_results, T("Find All"));
        VirtualizingPanel.SetIsVirtualizing(_results, true);
        VirtualizingPanel.SetVirtualizationMode(_results, VirtualizationMode.Recycling);
        ScrollViewer.SetCanContentScroll(_results, true);
        _results.SelectionChanged += (_, _) =>
        {
            if (_results.SelectedItem is not Result r) return;
            int index = _hits.FindIndex(h => h.From == r.Hit.From);
            if (index >= 0) Choose(index);
        };
        _resultsBox.Child = _results;
    }

    private void ShowResults()
    {
        _resultsBox.Visibility = Visibility.Visible;
        FillResults();
    }

    private void HideResults() { _resultsBox.Visibility = Visibility.Collapsed; _view.Focus(); }

    private void FillResults()
    {
        if (_resultsBox.Visibility != Visibility.Visible) return;
        const int Most = 20_000;
        int digits = Text.Count.ToString().Length;
        _results.ItemsSource = _hits.Take(Most).Select(h =>
        {
            string line = Text[h.Line];
            int from = Math.Max(0, h.Column - 60);
            string part = line.Substring(from, Math.Min(line.Length - from, 220));
            return new Result { Hit = h, Text = (h.Line + 1).ToString().PadLeft(digits) + "  " + (from > 0 ? "…" : "") + part.Trim().Replace('\t', ' ') };
        }).ToList();
    }
}
