using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Threading;
using MarGibFiles.Books;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using ContextMenu = System.Windows.Controls.ContextMenu;
using MenuItem = System.Windows.Controls.MenuItem;

namespace MarGibFiles.Controls;

/// <summary>Reads books and PDF files in the preview: pages one under another, or an open book whose pages turn.</summary>
internal sealed partial class ReaderView : Grid
{
    /// <summary>How long the bars stay over a full screen after the mouse has moved.</summary>
    private static readonly TimeSpan Rest = TimeSpan.FromSeconds(2.5);

    private readonly Window _window;
    private readonly PageSource _source;
    private readonly Border _stage = new();
    private readonly ReaderHead _head;
    private readonly ReaderFoot _foot;
    private readonly BookPlaces.Kept _kept;

    /// <summary>Places from which links were followed.</summary>
    private readonly Stack<Place?> _left = new();
    private readonly DispatcherTimer _remember = new() { Interval = TimeSpan.FromSeconds(2) }, _read = new() { Interval = TimeSpan.FromMilliseconds(400) }, _told = new() { Interval = TimeSpan.FromSeconds(4) }, _rest = new() { Interval = Rest };
    private PagePlan _plan;
    private PagesView _view = null!;
    private string _found = "";
    private int _said = -1;

    /// <summary>A page that was asked for before all pages had their numbers.</summary>
    private int? _awaited;
    private bool _isFull, _hasLeft;

    /// <summary>An open book takes the whole window, until the list is asked for.</summary>
    public event Action<bool>? WayAsked;
    public event Action? ListAsked, OpenAsked;

    /// <summary>All pages are known.</summary>
    public event Action<int>? Counted;

    /// <summary>Puts into a menu what can be done with the file. The first parameter says that a text is marked, which Ctrl+C copies then.</summary>
    public Action<ContextMenu, bool> FillMenu = (_, _) => { };

    private bool IsBook => _source.IsBook;
    private Paper Paper => IsBook ? ReadingOptions.Paper : Paper.White;
    public bool IsOpenBook => _view is SpreadView;
    private SheetsView? Sheets => _view as SheetsView;
    private int Count => Math.Max(1, _plan.Count);

    public ReaderView(Window window, PageSource source, string file)
    {
        (_window, _source, _plan) = (window, source, source.Plan);
        _kept = BookPlaces.Get(source.Key);
        bool isOpenBook = IsBook && ReadingOptions.IsOpenBook;
        (_head, _foot) = (new ReaderHead(window, ChooseView, isOpenBook), new ReaderFoot(window));
        _stage.SetResourceReference(Border.BackgroundProperty, "BgCard");
        foreach (var (part, height) in new (UIElement, GridLength)[] { (_head, GridLength.Auto), (MakeNote(), GridLength.Auto), (_stage, new GridLength(1, GridUnitType.Star)), (_foot, GridLength.Auto) })
        {
            SetRow(part, RowDefinitions.Count);
            RowDefinitions.Add(new RowDefinition { Height = height });
            Children.Add(part);
        }
        // Otherwise a page would begin between two points of the screen at 125 and 150%
        UseLayoutRounding = true;
        Connect(file);
        if (IsBook)
        {
            _head.ShowPaper(_shown = Paper);
            ThemeService.Changed += ShowPaper;
        }
        ShowView(isOpenBook, ReadingOptions.RemembersPlaces ? _kept.Place : null);
        if (_plan.IsPart) Dress(ReadingOptions.RemembersPlaces ? _kept.Place : null);
        if (source is PdfSource { IsWhole: false } pdf) ReadRest(pdf);
    }

    private void Connect(string file)
    {
        ShowName(file);
        _head.ShowAbout(string.Join(", ", new[] { _source.Title, _source.Authors }.Where(n => n.Length > 0)));
        static Visibility If(bool on) => on ? Visibility.Visible : Visibility.Collapsed;
        _head.Views.Visibility = _head.Look.Visibility = _head.Color.Visibility = If(IsBook);
        _head.Rotate.Visibility = If(!IsBook);
        // Windows does not tell what is written in a PDF file
        _head.Search.Visibility = If(_source.HasText);

        void On(Button button, Action act, bool focuses = true) => button.Click += (_, _) =>
        {
            act();
            if (focuses) _view.Focus();
        };
        On(_head.Contents, ShowContents, false);
        On(_head.Search, ShowSearch, false);
        On(_head.Look, ShowLook, false);
        On(_head.Color, ShowPapers, false);
        On(_head.Rotate, () => Rotate(1));
        On(_head.Bookmark, ToggleMark);
        On(_head.Back, GoBack);
        On(_head.List, () => ListAsked?.Invoke());
        On(_head.More, () => OpenMenu(_head.More, PlacementMode.Bottom, menu => FillMenu(menu, false)), false);
        On(_foot.Previous, () => _view.Turn(false));
        On(_foot.Next, () => _view.Turn(true));
        On(_foot.Smaller, () => Sheets?.Step(false));
        On(_foot.Larger, () => Sheets?.Step(true));
        On(_foot.FitWidth, () => Sheets?.SetFit(new Fit(FitKind.Width)));
        On(_foot.FitPage, () => Sheets?.SetFit(new Fit(FitKind.Page)));
        On(_foot.Zoom, ShowZooms, false);
        _foot.Slid += GoTo;
        _foot.Number.PreviewKeyDown += (_, e) =>
        {
            if (e.Key is not (Key.Enter or Key.Escape)) return;
            e.Handled = true;
            if (e.Key == Key.Enter) GoToTyped(_foot.Number.Text); else _view.Focus();
        };
        _foot.Number.LostKeyboardFocus += (_, _) => ShowPlace();
        _stage.ContextMenu = new ContextMenu();
        _stage.ContextMenuOpening += (_, e) =>
        {
            e.Handled = true;
            OpenMenu(_stage, PlacementMode.MousePoint, menu =>
            {
                bool isMarked = Sheets?.HasMarked == true;
                if (isMarked)
                {
                    menu.Items.Add(Item(T("Copy Text"), "copy", "Ctrl+C", Copy));
                    menu.Items.Add(new Separator());
                }
                FillMenu(menu, isMarked);
            });
        };
        void Each(DispatcherTimer timer, Action act) => timer.Tick += (_, _) =>
        {
            timer.Stop();
            act();
        };
        Each(_remember, Remember);
        Each(_read, ReadOut);
        Each(_told, ShowPlace);
        Each(_rest, Hide);
    }

    private static MenuItem Item(string title, string symbol, string keys, Action run, bool isOn = false)
    {
        var item = new MenuItem { Header = title, InputGestureText = keys, IsChecked = isOn };
        if (symbol.Length > 0) item.Icon = Symbols.Of(symbol, item);
        item.Click += (_, _) => run();
        return item;
    }

    private static void OpenMenu(UIElement at, PlacementMode placement, Action<ContextMenu> fill)
    {
        var menu = new ContextMenu { PlacementTarget = at, Placement = placement };
        fill(menu);
        menu.IsOpen = menu.Items.Count > 0;
    }

    /// <summary>Books that were laid out page by page do not come out here as in print.</summary>
    private Border MakeNote()
    {
        var open = Ui.Quiet(_window, T("Open in another program"), () => OpenAsked?.Invoke());
        DockPanel.SetDock(open, Dock.Right);
        var words = Ui.Text(T("Every page of this book has its own layout. Here you see its text and pictures, not the look from print."));
        words.VerticalAlignment = VerticalAlignment.Center;
        var note = new Border { Child = new DockPanel { Children = { open, words } }, Padding = new Thickness(14, 6, 10, 6), BorderThickness = new Thickness(0, 0, 0, 1), Visibility = _source.IsFixed ? Visibility.Visible : Visibility.Collapsed };
        note.SetResourceReference(Border.BackgroundProperty, "BgSurface");
        note.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");
        return note;
    }

    public void ShowName(string file) => _head.ShowName(file);

    /// <summary>The button for the list does the same as the one in the other bar.</summary>
    public void ShowList(bool hasList, bool isOn)
    {
        _head.List.Visibility = hasList ? Visibility.Visible : Visibility.Collapsed;
        ReaderBar.Mark(_head.List, isOn);
    }

    /// <summary>For what opens at the file: the button with everything else.</summary>
    public FrameworkElement MoreButton => _head.More;

    // ── Two ways to read ──

    private void ChooseView(bool isOpenBook)
    {
        // It is called also while the switch is being made
        if (_view == null || !IsBook || IsOpenBook == isOpenBook) return;
        ReadingOptions.IsOpenBook = isOpenBook;
        ShowView(isOpenBook, _view.Place);
        _view!.Focus();
    }

    private void ShowView(bool isOpenBook, Place? place)
    {
        _view?.Leave();
        if (isOpenBook) _view = new SpreadView(_source, ReadingOptions.HasTwoPages, ReadingOptions.Turning);
        else
        {
            var sheets = new SheetsView(_source, IsBook ? ReadingOptions.BookFit : ReadingOptions.PdfFit);
            sheets.Zoomed += ShowZoom;
            _view = sheets;
        }
        _view.Followed += Follow;
        _stage.Child = _view;
        ((ToggleButton)_head.Views.Children[isOpenBook ? 1 : 0]).IsChecked = true;
        _foot.ShowView(isOpenBook);
        _view.ShowFound(_found, null);
        ShowPlan(place);
        ShowZoom();
        // Only now, because the place is not known before the first layout
        _view.Moved += OnMoved;
        WayAsked?.Invoke(isOpenBook);
    }

    private void ShowPlan(Place? place)
    {
        _view.SetPlan(_plan, Paper);
        _foot.Of.Text = _plan.IsPart ? "" : T("of {0}", _plan.Count);
        if (_awaited is { } page && !_plan.IsPart)
        {
            _awaited = null;
            GoTo(page);
        }
        else _view.Go(place == null ? Goal.To(0) : Goal.To(place));
        ShowPlace();
    }

    private async void ReadRest(PdfSource pdf)
    {
        try { _plan = await pdf.ReadAllAsync(); }
        catch (OperationCanceledException) { return; }
        if (!_hasLeft) ShowPlan(_view.Place);
    }

    // ── Going to a place ──

    /// <summary>To a page by its number from zero. One after the end is the last one.</summary>
    private void GoTo(int page)
    {
        if (_plan.IsPart) _awaited = page; else _view.Go(Goal.To(Math.Max(0, Math.Min(Count - 1, page))));
    }

    private void Jump(Goal goal)
    {
        if (goal.IsHit) _view.ShowFound(_found, goal.Place);
        _view.Go(goal);
    }

    private void Follow(LinkTarget target, string words)
    {
        if (target.Place is { } place)
        {
            bool isNote = words.Length is > 0 and <= 5 && words.Any(c => !char.IsLetter(c)) && !words.Any(char.IsWhiteSpace);
            string note = isNote && _source is BookSource book ? book.Note(place) : "";
            if (note.Length > 0) ShowNote(note, place); else FollowTo(place);
        }
        else if (new[] { "http://", "https://", "mailto:" }.Any(a => target.Address.StartsWith(a, StringComparison.OrdinalIgnoreCase)))
        {
            string address = target.Address;
            OpenMenu(_stage, PlacementMode.MousePoint, menu =>
            {
                menu.Items.Add(new MenuItem { Header = new TextBlock { Text = address, TextWrapping = TextWrapping.Wrap, MaxWidth = 340 }, IsEnabled = false });
                menu.Items.Add(new Separator());
                menu.Items.Add(Item(T("Open in the Browser"), "web", "", () =>
                {
                    try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(address) { UseShellExecute = true }); }
                    catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException) { Say(ex.Message); }
                }));
                menu.Items.Add(Item(T("Copy Address"), "copy", "", () => ToClipboard(address, T("Copied"))));
            });
        }
    }

    private void FollowTo(Place place)
    {
        _left.Push(_view.Place);
        _head.Back.Visibility = Visibility.Visible;
        _view.Go(Goal.To(place));
    }

    private void GoBack()
    {
        if (_left.Count == 0) return;
        var place = _left.Pop();
        _head.Back.Visibility = _left.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        _view.Go(place == null ? Goal.To(0) : Goal.To(place));
    }

    // ── What the bars tell ──

    private void OnMoved()
    {
        ShowPlace();
        if (ReadingOptions.RemembersPlaces && !_plan.IsPart && _kept.Place != _view.Place)
        {
            _kept.Place = _view.Place;
            Again(_remember);
        }
        if (_said == _view.Page) return;
        _said = _view.Page;
        Again(_read);
    }

    private static void Again(DispatcherTimer timer)
    {
        timer.Stop();
        timer.Start();
    }

    private void ShowPlace()
    {
        int page = _view.Page, end = _view.EndPage;
        if (!_foot.Number.IsKeyboardFocused) _foot.Number.Text = _plan.IsPart && page > 0 ? "" : (page + 1).ToString();
        _foot.Previous.IsEnabled = page > 0;
        _foot.Next.IsEnabled = _plan.IsPart || end + 1 < Count;
        _foot.ShowSlider(page, Count - 1);
        if (!_told.IsEnabled)
        {
            int next = _plan.Chapters.Select(c => _plan.PageOf(c.Place)).FirstOrDefault(p => p > end) is > 0 and var found ? found : Count;
            int left = _plan.IsPart || _plan.ChapterOf(end) < 0 ? 0 : Math.Max(0, next - end - 1);
            _foot.Note.Text = left > 0 ? T("Left in the chapter: {0}", left) : "";
        }
        _head.ShowMark(MarkHere() != null);
    }

    /// <summary>For those who hear the page: its number at once, and its text as its description.</summary>
    private async void ReadOut()
    {
        int page = _view.Page;
        string number = T("Page {0} of {1}", page + 1, Count);
        try
        {
            string text = UIElementAutomationPeer.FromElement(_view) != null && page < _plan.Count ? (await _source.TextAsync(page)).Text : "";
            if (_hasLeft || page != _view.Page) return;
            AutomationProperties.SetName(_view, number);
            AutomationProperties.SetHelpText(_view, text);
            AutomationProperties.SetLiveSetting(_view, AutomationLiveSetting.Polite);
            UIElementAutomationPeer.FromElement(_view)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        }
        catch (OperationCanceledException) { }
    }

    /// <summary>A message beside the number of the page.</summary>
    public void Say(string text)
    {
        _foot.Note.Text = text;
        UIElementAutomationPeer.CreatePeerForElement(_foot.Note)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        Again(_told);
    }

    // ── Zoom ──

    private void ShowZoom()
    {
        if (Sheets is not { } sheets) return;
        _foot.ShowZoom(sheets.Scale);
        ReaderBar.Mark(_foot.FitWidth, sheets.Fit.Kind == FitKind.Width);
        ReaderBar.Mark(_foot.FitPage, sheets.Fit.Kind == FitKind.Page);
        if (IsBook) ReadingOptions.BookFit = sheets.Fit; else ReadingOptions.PdfFit = sheets.Fit;
    }

    private void ShowZooms() => OpenMenu(_foot.Zoom, PlacementMode.Top, menu =>
    {
        if (Sheets is not { } sheets) return;
        void Add(string title, string keys, Fit fit, bool isOn) => menu.Items.Add(Item(title, "", keys, () => sheets.SetFit(fit), isOn));
        foreach (var (title, keys, kind) in new[] { ("Automatic", "Ctrl+0", FitKind.Auto), ("Width of the window", "W", FitKind.Width), ("Whole page", "P", FitKind.Page) }) Add(T(title), keys, new Fit(kind), sheets.Fit.Kind == kind);
        menu.Items.Add(new Separator());
        foreach (double by in new[] { 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4 }) Add($"{by * 100}%", "", new Fit(by), sheets.Fit.Kind == FitKind.Exact && Math.Abs(sheets.Scale - by) < 0.005);
    });

    // ── The look ──

    private void SizeLetters(int by)
    {
        int size = Math.Max(ReadingOptions.SmallestLetters, Math.Min(ReadingOptions.LargestLetters, ReadingOptions.LetterSize + by));
        if (size == ReadingOptions.LetterSize) return;
        ReadingOptions.LetterSize = size;
        Say(T("Size of letters: {0}", size));
        Dress();
    }

    private async void Rotate(int by)
    {
        if (_source is not PdfSource pdf) return;
        var place = _view.Place;
        try { _plan = await pdf.TurnAsync(by); }
        catch (OperationCanceledException) { return; }
        if (!_hasLeft) ShowPlan(place is { } at ? new Place(at.Block, 0) : null);
    }

    /// <summary>The same place on pages with another look. Until they are ready the old ones stay.</summary>
    private void Dress() => Dress(_view.Place);

    private async void Dress(Place? place)
    {
        if (_source is not BookSource book) return;
        PagePlan? plan;
        try { plan = await book.DressAsync(ReadingOptions.Look, Paper); }
        catch (Exception ex) when (ex is BookException or System.IO.IOException) { ProblemLog.Error("pages", ex); return; }
        if (plan == null || _hasLeft) return;
        _plan = plan;
        // Someone may have gone on meanwhile
        ShowPlan(_view.Place ?? place);
        Counted?.Invoke(_plan.Count);
    }

    // ── Bookmarks and copying ──

    /// <summary>The bookmark on the pages that are looked at.</summary>
    private Place? MarkHere()
    {
        foreach (var mark in _kept.Marks) if (_plan.PageOf(mark) is var page && page >= _view.Page && page <= _view.EndPage) return mark;
        return null;
    }

    private void ToggleMark()
    {
        int page = Math.Max(_view.Page, IsBook ? 1 : 0);
        if (page >= _plan.Places.Count) return;
        var old = MarkHere();
        if (old is { } mark) _kept.Marks.Remove(mark); else _kept.Marks.Add(_plan.Places[page]);
        _kept.Marks.Sort();
        Say(old != null ? T("Bookmark removed.") : T("Bookmark added. You will find it in the contents (T)."));
        ShowPlace();
        Remember();
    }

    private async void Copy()
    {
        if (Sheets is not { } sheets) return;
        try
        {
            string text = await sheets.MarkedTextAsync();
            if (text.Length > 0) ToClipboard(text, T("Text copied."));
        }
        catch (OperationCanceledException) { }
    }

    private void ToClipboard(string text, string said)
    {
        try
        {
            System.Windows.Clipboard.SetText(text);
            Say(said);
        }
        catch (System.Runtime.InteropServices.ExternalException ex) { Say(ex.Message); }
    }

    private void Remember() => BookPlaces.Set(_source.Key, _kept);

    public void Leave()
    {
        if (_hasLeft) return;
        _hasLeft = true;
        ThemeService.Changed -= ShowPaper;
        foreach (var timer in new[] { _remember, _read, _told, _rest }) timer.Stop();
        _panel?.SetCurrentValue(Popup.IsOpenProperty, false);
        _search?.Cancel();
        if (ReadingOptions.RemembersPlaces) Remember();
        ReadingOptions.Save();
        IsHitTestVisible = false; // the pages stay on the screen until others come
        _view.Leave();
        _source.Dispose();
    }

    // ── Full screen ──

    /// <summary>The bars lie over the pages there, and only while the mouse moves.</summary>
    public void ShowFull(bool on)
    {
        if (on == _isFull) return;
        _isFull = on;
        SetRow(_head, on ? 2 : 0);
        SetRow(_foot, on ? 2 : 3);
        (_head.VerticalAlignment, _foot.VerticalAlignment) = (VerticalAlignment.Top, VerticalAlignment.Bottom);
        foreach (var bar in new UIElement[] { _head, _foot }) SetZIndex(bar, 1);
        if (on) _stage.Background = Paper.Dark; else _stage.SetResourceReference(Border.BackgroundProperty, "BgCard");
        ShowBars(true);
        Wake();
    }

    public void Wake()
    {
        if (!_isFull) return;
        ShowBars(true);
        Again(_rest);
    }

    private void Hide()
    {
        bool isUsed = _panel?.IsOpen == true || _foot.Number.IsKeyboardFocused || _head.IsMouseOver || _foot.IsMouseOver || Mouse.Captured is ContextMenu;
        if (_isFull && !isUsed) ShowBars(false);
    }

    private void ShowBars(bool on)
    {
        _head.Visibility = _foot.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        _stage.Cursor = on ? null : System.Windows.Input.Cursors.None;
        _stage.ForceCursor = !on;
    }

    // ── Keys ──

    /// <summary>The keyboard writes the number of a page.</summary>
    public bool IsTyping => _foot.Number.IsKeyboardFocused;

    public void FocusPages() => _view.Focus();

    /// <summary>Whether the reader has used the key.</summary>
    public bool OnKey(Key key, bool isHeld)
    {
        _view.IsHeld = isHeld;
        try { return OnKey(key, Keyboard.Modifiers); }
        finally { _view.IsHeld = false; }
    }

    /// <summary>Does what was typed while the book was being opened, and takes it from the list. Words for the search wait until its field is there.</summary>
    public void Replay(List<(Key Key, ModifierKeys With, string Text)> early)
    {
        string? number = null;
        while (early.Count > 0 && !IsSearchOpening)
        {
            var (key, with, text) = early[0];
            early.RemoveAt(0);
            if (_panel?.IsOpen == true)
            {
                if (_field is not { } field) continue;
                if (key == Key.Back && field.SelectionLength == 0 && field.CaretIndex > 0) field.Select(field.CaretIndex - 1, 1);
                else if (key != Key.Back && text.Length == 0) continue;
                field.SelectedText = text;
                field.Select(field.SelectionStart + text.Length, 0);
            }
            else if (with == ModifierKeys.Control && key is Key.G or Key.F)
            {
                OnKey(key, with);
                number = key == Key.G ? "" : null;
            }
            else if (number == null) continue;
            else if (text.Length > 0) number += text;
            else if (key == Key.Back && number.Length > 0) number = number.Substring(0, number.Length - 1);
            else if (key == Key.Enter)
            {
                GoToTyped(number);
                number = null;
            }
        }
        if (number is not { Length: > 0 }) return;
        _foot.Number.Text = number;
        _foot.Number.CaretIndex = number.Length;
    }

    private void GoToTyped(string number)
    {
        if (int.TryParse(number.Trim(), out int page)) GoTo(page - 1);
        _view.Focus();
    }

    private bool OnKey(Key key, ModifierKeys with)
    {
        var sheets = Sheets;
        switch (key, with)
        {
            case (Key.Right or Key.Left, ModifierKeys.None): _view.Turn(key == Key.Right); break;
            case (Key.Left, ModifierKeys.Alt): GoBack(); break;
            case (Key.Space, ModifierKeys.None or ModifierKeys.Shift):
                bool isForward = with == ModifierKeys.None;
                if (sheets != null) sheets.ByScreen(isForward); else _view.Turn(isForward);
                break;
            case (Key.PageDown or Key.PageUp, ModifierKeys.None): if (sheets != null) sheets.ByScreen(key == Key.PageDown); else _view.Turn(key == Key.PageDown); break;
            case (Key.Down or Key.Up, ModifierKeys.None): if (sheets != null) sheets.ByLine(key == Key.Down); else _view.Turn(key == Key.Down); break;
            case (Key.Home or Key.End, ModifierKeys.None or ModifierKeys.Control): if (sheets != null && !_plan.IsPart) sheets.ToEnd(key == Key.End); else GoTo(key == Key.End ? int.MaxValue : 0); break;
            case (Key.G, ModifierKeys.Control):
                Wake();
                _foot.Number.Focus();
                _foot.Number.SelectAll();
                break;
            case (Key.F, ModifierKeys.Control) when _source.HasText: ShowSearch(); break;
            case (Key.Add or Key.OemPlus, ModifierKeys.Control or ModifierKeys.Control | ModifierKeys.Shift) when sheets != null: sheets.Step(true); break;
            case (Key.Subtract or Key.OemMinus, ModifierKeys.Control) when sheets != null: sheets.Step(false); break;
            case (Key.D0 or Key.NumPad0, ModifierKeys.Control) when sheets != null: sheets.SetFit(default); break;
            case (Key.W, ModifierKeys.None) when sheets != null: sheets.SetFit(new Fit(FitKind.Width)); break;
            case (Key.P, ModifierKeys.None) when sheets != null: sheets.SetFit(new Fit(FitKind.Page)); break;
            case (Key.Add or Key.OemPlus, ModifierKeys.None or ModifierKeys.Shift) when IsBook: SizeLetters(1); break;
            case (Key.Subtract or Key.OemMinus, ModifierKeys.None) when IsBook: SizeLetters(-1); break;
            case (Key.K, ModifierKeys.None) when IsBook: ChooseView(!IsOpenBook); break;
            case (Key.A, ModifierKeys.None) when IsBook: ShowLook(); break;
            case (Key.C, ModifierKeys.None or ModifierKeys.Shift) when IsBook: Recolor(with == ModifierKeys.None ? 1 : -1); break;
            case (Key.R, ModifierKeys.None or ModifierKeys.Shift) when !IsBook: Rotate(with == ModifierKeys.None ? 1 : -1); break;
            case (Key.T, ModifierKeys.None): ShowContents(); break;
            case (Key.D, ModifierKeys.None): ToggleMark(); break;
            case (Key.C, ModifierKeys.Control) when sheets?.HasMarked == true: Copy(); break;
            case (Key.Escape, ModifierKeys.None) when sheets?.HasMarked == true: sheets.Unmark(); break;
            case (Key.Escape, ModifierKeys.None) when _found.Length > 0: _view.ShowFound(_found = "", null); break;
            default: return false;
        }
        return true;
    }
}
