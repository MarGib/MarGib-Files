using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Data;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using MarGibFiles.Books;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using ListBox = System.Windows.Controls.ListBox;
using RadioButton = System.Windows.Controls.RadioButton;

namespace MarGibFiles.Controls;

/// <summary>What opens above the pages: the contents with the bookmarks, the search, the look of the page, and a note.</summary>
internal sealed partial class ReaderView
{
    private Popup? _panel;
    private DateTime _closed;
    private FrameworkElement? _closedAt;
    private string _sought = "";
    private CancellationTokenSource? _search;

    /// <summary>A row of a list of places.</summary>
    private sealed class PlaceRow
    {
        public string Before = "", Words = "", After = "";
        public int Page, Level = 1;

        /// <summary>None is a title between rows.</summary>
        public Goal? Goal;
        public override string ToString() => $"{Before}{Words}{After}{(Goal != null ? $", {Page + 1}" : "")}";
    }

    private sealed class RowView : DockPanel
    {
        private readonly TextBlock _page = Ui.Note(""), _words = new() { TextWrapping = TextWrapping.Wrap, TextTrimming = TextTrimming.CharacterEllipsis, FontSize = 12.5, MaxHeight = 52 };
        public RowView()
        {
            SetDock(_page, Dock.Right);
            _page.Margin = new Thickness(12, 0, 0, 0);
            // The chosen row has its own color of text
            foreach (var text in new[] { _page, _words }) text.SetBinding(TextBlock.ForegroundProperty, new System.Windows.Data.Binding("Foreground") { RelativeSource = new RelativeSource(RelativeSourceMode.FindAncestor, typeof(ListBoxItem), 1) });
            _page.Opacity = 0.7;
            Children.Add(_page);
            Children.Add(_words);
            DataContextChanged += (_, _) =>
            {
                if (DataContext is not PlaceRow row) return;
                _words.Inlines.Clear();
                foreach (var (part, isBold) in new[] { (row.Before, false), (row.Words, true), (row.After, false) })
                    if (part.Length > 0) _words.Inlines.Add(new System.Windows.Documents.Run(part) { FontWeight = isBold ? FontWeights.Bold : FontWeights.Normal });
                _words.Margin = new Thickness(Math.Min(5, Math.Max(0, row.Level - 1)) * 16, 0, 0, 0);
                _words.Opacity = row.Goal == null ? 0.7 : 1;
                _page.Text = row.Goal != null ? (row.Page + 1).ToString() : "";
            };
        }
    }

    /// <summary>The list makes only the rows that are on the screen: some books have thousands of chapters.</summary>
    private ListBox MakeList(string name, IEnumerable<PlaceRow> rows, double height)
    {
        var list = new ListBox { ItemsSource = rows, MaxHeight = height, BorderThickness = new Thickness(0), BorderBrush = System.Windows.Media.Brushes.Transparent, Background = System.Windows.Media.Brushes.Transparent, Padding = new Thickness(0), ItemTemplate = new DataTemplate { VisualTree = new FrameworkElementFactory(typeof(RowView)) } };
        VirtualizingPanel.SetVirtualizationMode(list, VirtualizationMode.Recycling);
        VirtualizingPanel.SetScrollUnit(list, ScrollUnit.Pixel);
        ScrollViewer.SetHorizontalScrollBarVisibility(list, ScrollBarVisibility.Disabled);
        var style = new Style(typeof(ListBoxItem), (Style)_window.FindResource(typeof(ListBoxItem)));
        style.Setters.Add(new Setter(AutomationProperties.NameProperty, new System.Windows.Data.Binding()));
        list.ItemContainerStyle = style;
        AutomationProperties.SetName(list, name);
        list.PreviewMouseLeftButtonUp += (_, e) => { if (Ui.RowAt(e) is PlaceRow { Goal: { } goal }) Jump(goal); };
        list.PreviewKeyDown += (_, e) =>
        {
            if (e.Key is not (Key.Enter or Key.Space) || list.SelectedItem is not PlaceRow { Goal: { } goal }) return;
            e.Handled = true;
            Jump(goal);
        };
        return list;
    }

    private static TextBlock Section(string title)
    {
        var text = Ui.Note(title);
        text.Margin = new Thickness(3, 9, 0, 4);
        return text;
    }

    /// <summary>Opens something at a button of the bar. The keyboard goes back to the pages when it closes.</summary>
    private void OpenPanel(FrameworkElement? at, FrameworkElement content, double width, UIElement focus)
    {
        // The click that closed it would open it again
        if (at != null && at == _closedAt && DateTime.UtcNow - _closed < TimeSpan.FromMilliseconds(250)) return;
        if (_panel is { IsOpen: true } open) { open.IsOpen = false; if (open.PlacementTarget == at) return; }
        var frame = new Border { Child = content, Width = width, Padding = new Thickness(11, 10, 11, 11), CornerRadius = new CornerRadius(10), BorderThickness = new Thickness(1), SnapsToDevicePixels = true };
        frame.SetResourceReference(Border.BackgroundProperty, "BgPopup");
        frame.SetResourceReference(Border.BorderBrushProperty, "BorderControl");
        KeyboardNavigation.SetTabNavigation(frame, KeyboardNavigationMode.Cycle);
        var panel = _panel = new Popup { Child = frame, StaysOpen = false, AllowsTransparency = true, PopupAnimation = PopupAnimation.None, PlacementTarget = at ?? _stage, Placement = at != null ? PlacementMode.Bottom : PlacementMode.MousePoint, VerticalOffset = at != null ? 4 : 0 };
        if (at != null) panel.HorizontalOffset = (at.ActualWidth - width) / 2;
        frame.SetResourceReference(TextElement.ForegroundProperty, "TextPrimary");
        // A part of the window, so that it takes its colors, also new ones while it is open
        Children.Add(panel);
        panel.Opened += (_, _) => Dispatcher.BeginInvoke(new Action(() => Keyboard.Focus(focus)), System.Windows.Threading.DispatcherPriority.Input);
        panel.Closed += (_, _) =>
        {
            (_closed, _closedAt) = (DateTime.UtcNow, at);
            // Not before its own window has gone
            Dispatcher.BeginInvoke(new Action(() => Children.Remove(panel)), System.Windows.Threading.DispatcherPriority.ContextIdle);
            if (at != null) ReaderBar.Mark(at, false);
            if (!_hasLeft && (_panel == panel || _panel == null)) _view.Focus();
        };
        if (at != null) ReaderBar.Mark(at, true);
        Wake();
        panel.IsOpen = true;
    }

    public bool IsInPanel => _panel is { IsOpen: true, Child.IsKeyboardFocusWithin: true };

    /// <summary>An open panel has its own keys. Only those that open panels or change the color work there too, unless somebody writes.</summary>
    public bool OnPanelKey(Key key)
    {
        if (key == Key.Escape)
        {
            _panel!.IsOpen = false;
            return true;
        }
        bool isWriting = Keyboard.FocusedElement is System.Windows.Controls.Primitives.TextBoxBase;
        return (key, Keyboard.Modifiers) is (Key.F, ModifierKeys.Control) ? OnKey(key, Keyboard.Modifiers) : !isWriting && (key, Keyboard.Modifiers) is (Key.A or Key.T or Key.C, ModifierKeys.None) or (Key.C, ModifierKeys.Shift) && OnKey(key, Keyboard.Modifiers);
    }

    private void ShowNote(string note, Place place)
    {
        var text = new System.Windows.Controls.TextBox { Text = note, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, BorderThickness = new Thickness(0), Background = System.Windows.Media.Brushes.Transparent, MaxHeight = 320, FontSize = 13, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        AutomationProperties.SetName(text, note);
        var go = Ui.Quiet(_window, T("Go to the Note"), () =>
        {
            _panel!.IsOpen = false;
            FollowTo(place);
        });
        go.Margin = new Thickness(-2, 6, 0, 0);
        OpenPanel(null, new StackPanel { Children = { text, go } }, 340, go);
    }

    private void ShowContents()
    {
        int now = _plan.ChapterOf(_view.Page);
        PlaceRow Row(string title, Place place, int level, bool isNow) => new() { Before = isNow ? "" : title, Words = isNow ? title : "", Page = _plan.PageOf(place), Level = level, Goal = Goal.To(place) };
        var rows = _plan.Chapters.Select((c, n) => Row(c.Title, c.Place, c.Level, n == now)).ToList();
        if (_kept.Marks.Count > 0) rows.Add(new PlaceRow { Before = T("Bookmarks") });
        foreach (var mark in _kept.Marks)
        {
            int page = _plan.PageOf(mark), chapter = _plan.ChapterOf(page);
            rows.Add(Row(chapter >= 0 && _plan.Chapters[chapter].Title is { Length: > 0 } title ? title : T("Page {0}", page + 1), mark, 1, false));
        }
        if (rows.Count == 0)
        {
            var note = Ui.Note(T("This file has no contents. Mark a page with D to find it here."));
            note.Focusable = true;
            OpenPanel(_head.Contents, note, 300, note);
            return;
        }
        var list = MakeList(T("Contents"), rows, 500);
        if (now >= 0) list.SelectedIndex = now;
        OpenPanel(_head.Contents, list, 340, list);
        if (_panel?.Child is Border { Child: var child } && child == list) Dispatcher.BeginInvoke(new Action(() => Ui.FocusRow(list)), System.Windows.Threading.DispatcherPriority.Input);
    }

    // ── Search ──

    private System.Windows.Controls.TextBox? _field;

    /// <summary>The search has been asked for, but its field cannot take letters yet.</summary>
    public bool IsSearchOpening { get; private set; }
    public event Action? SearchOpened;

    private void ShowSearch()
    {
        var field = Ui.Input(_sought);
        var status = Section("");
        var rows = new ObservableCollection<PlaceRow>();
        var list = MakeList(T("Search results"), rows, 430);
        // A list that is filled while it is open must not change the width of the window
        var box = Ui.Search(field);
        if (box.Children[1] is TextBlock hint) hint.Text = T("Find in the text");
        AutomationProperties.SetName(field, T("Find in the text"));
        field.TextChanged += (_, _) => Seek(field.Text, rows, status);
        // Enter goes from one place to the next, and back with Shift
        field.PreviewKeyDown += (_, e) =>
        {
            if (e.Key is not (Key.Enter or Key.Down or Key.Up)) return;
            e.Handled = true;
            if (rows.Count == 0) return;
            bool forward = e.Key == Key.Enter ? Keyboard.Modifiers != ModifierKeys.Shift : e.Key == Key.Down;
            int now = list.SelectedIndex;
            // First from the page that is open on
            if (now < 0) now = forward ? rows.TakeWhile(r => r.Page < _view.Page).Count() % rows.Count : rows.Count - 1;
            else now = (now + (forward ? 1 : rows.Count - 1)) % rows.Count;
            list.SelectedIndex = now;
            list.ScrollIntoView(rows[now]);
            if (rows[now].Goal is { } goal) Jump(goal);
        };
        var before = _panel;
        OpenPanel(_head.Search, new StackPanel { Children = { box, status, list } }, 360, field);
        // It may not be open yet: right after the book it waits until the window has been laid out
        if (_panel is not { } panel || panel == before) return;
        (_field, IsSearchOpening) = (field, true);
        panel.Closed += (_, _) => { if (_field == field) (_field, IsSearchOpening) = (null, false); };
        field.GotKeyboardFocus += (_, _) =>
        {
            if (!IsSearchOpening) return;
            IsSearchOpening = false;
            SearchOpened?.Invoke();
        };
        field.SelectAll();
        if (_sought.Length > 0) Seek(_sought, rows, status);
    }

    private async void Seek(string text, ObservableCollection<PlaceRow> rows, TextBlock status)
    {
        const int most = 500;
        _search?.Cancel();
        var cancel = (_search = CancellationTokenSource.CreateLinkedTokenSource(default(CancellationToken))).Token;
        rows.Clear();
        status.Text = "";
        _sought = text;
        _view.ShowFound(_found = BookSearch.Words(text), null);
        if (_found.Length == 0 || _source is not BookSource book) return;
        string words = _found;
        try
        {
            // The next letter comes soon
            await Task.Delay(120, cancel);
            var parts = book.Find(words, cancel).GetEnumerator();
            while (rows.Count < most && await Task.Run(() => parts.MoveNext() ? parts.Current : null, cancel) is { } hits)
            {
                if (cancel.IsCancellationRequested) return;
                foreach (var hit in hits.Take(most - rows.Count)) rows.Add(new PlaceRow { Before = hit.Before, Words = hit.Words, After = hit.After, Page = _plan.PageOf(hit.Place), Goal = Goal.To(hit.Place, isHit: true) });
                status.Text = rows.Count >= most ? T("First {0} results", rows.Count) : T("Found: {0}", rows.Count);
            }
            if (rows.Count == 0 && !cancel.IsCancellationRequested) status.Text = T("Nothing found");
        }
        catch (OperationCanceledException) { }
    }

    // ── The look ──

    private void ShowLook()
    {
        var content = new StackPanel();
        var size = Section("");
        size.Margin = new Thickness(3, 0, 0, 4);
        void Tell() => size.Text = T("Size of letters: {0}", ReadingOptions.LetterSize);
        Tell();
        content.Children.Add(size);

        UniformGrid Row(int columns)
        {
            var row = new UniformGrid { Rows = 1, Columns = columns, Margin = new Thickness(-3, 0, -3, 0) };
            content.Children.Add(row);
            return row;
        }
        var letters = Row(2);
        UIElement? first = null;
        foreach (var (by, title, high) in new[] { (-1, T("Smaller letters (−)"), 13.0), (1, T("Larger letters (+)"), 20.0) })
        {
            var button = new Button { Style = (Style)_window.FindResource("ActionButton"), Height = 36, Margin = new Thickness(3, 0, 3, 0), Padding = new Thickness(0), Content = new TextBlock { Text = "A", FontFamily = new System.Windows.Media.FontFamily(PageLook.Fonts[0]), FontSize = high, FontWeight = FontWeights.Normal } };
            PreviewBar.Tell(button, title);
            button.Click += (_, _) =>
            {
                SizeLetters(by);
                Tell();
            };
            letters.Children.Add(button);
            first ??= button;
        }

        List<RadioButton> Choose(string title, string[] names, int now, Action<int> choose)
        {
            content.Children.Add(Section(title));
            var row = Row(names.Length);
            AutomationProperties.SetName(row, title);
            var buttons = new List<RadioButton>();
            for (int n = 0; n < names.Length; n++)
            {
                int value = n;
                var button = new RadioButton { Style = (Style)_window.FindResource("LookButton"), Margin = new Thickness(3, 0, 3, 0), GroupName = title, IsChecked = n == now, Content = new TextBlock { Text = names[n], TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(4, 0, 4, 0) } };
                AutomationProperties.SetName(button, names[n]);
                button.Checked += (_, _) => choose(value);
                row.Children.Add(button);
                buttons.Add(button);
            }
            return buttons;
        }
        var fonts = Choose(T("Typeface"), new[] { T("With serifs"), T("Humanist"), T("Without serifs") }, ReadingOptions.Font, n => { ReadingOptions.Font = n; Dress(); });
        for (int n = 0; n < fonts.Count; n++) fonts[n].FontFamily = new System.Windows.Media.FontFamily(PageLook.Fonts[n]);
        if (_view is SpreadView spread)
        {
            Choose(T("Turning pages"), new[] { T("Leaf"), T("Slide"), T("No movement") }, (int)ReadingOptions.Turning, n => spread.SetTurning(ReadingOptions.Turning = (Turning)n));
            Choose(T("Layout"), new[] { T("One page"), T("Two pages") }, ReadingOptions.HasTwoPages ? 1 : 0, n => spread.SetTwo(ReadingOptions.HasTwoPages = n == 1));
        }
        Choose(T("Edge of the text"), new[] { T("To the left"), T("Even") }, ReadingOptions.IsJustified ? 1 : 0, n => { ReadingOptions.IsJustified = n == 1; Dress(); });
        OpenPanel(_head.Look, content, 330, first!);
    }

    // ── The color of the page ──

    private static string NameOf(Paper paper) => paper.Id switch
    {
        "white" => T("White|page"), "paper" => T("Paper|page"), "sepia" => T("Sepia"), "green" => T("Green|page"), "evening" => T("Evening|page"), _ => T("Night")
    };

    /// <summary>Six small pages in their own colors. The window changes at once, and they stay open.</summary>
    private void ShowPapers()
    {
        var title = Section(T("Color of the page"));
        title.Margin = new Thickness(3, 0, 0, 6);
        var pages = new UniformGrid { Columns = 3, Margin = new Thickness(-4, 0, -4, -4) };
        AutomationProperties.SetName(pages, title.Text);
        foreach (var paper in Paper.All)
        {
            var letters = new TextBlock { Text = "Aa", FontFamily = new System.Windows.Media.FontFamily(PageLook.Fonts[0]), FontSize = 24, HorizontalAlignment = System.Windows.HorizontalAlignment.Center };
            var name = new TextBlock { Text = NameOf(paper), FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis, HorizontalAlignment = System.Windows.HorizontalAlignment.Center, Margin = new Thickness(5, 3, 5, 0) };
            var page = new RadioButton { Style = (Style)_window.FindResource("LookButton"), Height = 84, Margin = new Thickness(4), GroupName = title.Text, Tag = paper, IsChecked = paper == Paper, Background = paper.Back, Foreground = paper.Text, Content = new StackPanel { Children = { letters, name } } };
            AutomationProperties.SetName(page, name.Text);
            page.Checked += (_, _) => { if (paper != Paper) Color(paper); };
            pages.Children.Add(page);
        }
        OpenPanel(_head.Color, new StackPanel { Children = { title, pages } }, 312, pages.Children.OfType<RadioButton>().First(p => p.IsChecked == true));
        _papers = pages;
    }

    private UniformGrid? _papers;

    /// <summary>The next color, or the one before.</summary>
    private void Recolor(int by)
    {
        int count = Paper.All.Length;
        Color(Paper.All[(Array.IndexOf(Paper.All, Paper) + by + count) % count]);
    }

    private void Color(Paper paper)
    {
        ReadingOptions.PaperId = paper.Id;
        foreach (var page in _papers?.Children.OfType<RadioButton>() ?? Enumerable.Empty<RadioButton>()) if (page.Tag == paper) page.IsChecked = true;
        ShowPaper();
        Say(T("Color of the page: {0}", NameOf(paper)));
    }

    /// <summary>Also when the theme of the program changes and nobody has chosen a color yet.</summary>
    private void ShowPaper()
    {
        if (_shown == Paper) return;
        _shown = Paper;
        ThemeService.Dress(_window, Paper);
        _head.ShowPaper(Paper);
        Dress();
    }

    private Paper? _shown;
}
