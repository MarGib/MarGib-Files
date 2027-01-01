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
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using MarGibFiles.Services;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;
using ContextMenu = System.Windows.Controls.ContextMenu;
using MenuItem = System.Windows.Controls.MenuItem;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using Image = System.Windows.Controls.Image;
using Orientation = System.Windows.Controls.Orientation;
using RichTextBox = System.Windows.Controls.RichTextBox;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>
/// Shows a file large without opening its program, and goes on to the next one: photos, films and music one after another,
/// with their names, details and a list beside them. Also books and PDF, text, and what fills a folder.
/// </summary>
internal sealed partial class QuickLookWindow : Window
{
    private const double ColumnWidth = 252, Narrow = 760;
    private static readonly TimeSpan Rest = TimeSpan.FromSeconds(2.5);

    /// <summary>The file on the screen, from the moment when it is chosen.</summary>
    private sealed class Shown
    {
        public string Path = "", Kind = "";
        public bool IsFilled, IsMissing;

        /// <summary>The file itself is on the screen, not only its small picture or a message.</summary>
        public bool IsOpen;
        public PhotoView? Picture;
        public FileFacts? Facts;
        public BitmapSource? Cover;

        /// <summary>What a book tells about itself, when it is open.</summary>
        public (string Title, string Authors, int Pages) Book = ("", "", 0);
        public readonly CancellationTokenSource Closing = new();
        public bool IsClosed => Closing.IsCancellationRequested;

        /// <summary>A book or a PDF file, on pages.</summary>
        public bool IsRead => Kind is "book" or "pdf";

        /// <summary>A photo, a film, music or a book: what has a list, details and a name that can be changed here.</summary>
        public bool IsMedia => IsRead || Kind is "img" or "video" or "audio";
    }

    private readonly IPreviewHost? _host;
    private readonly PreviewFiles? _files;
    private readonly Album? _album;
    private readonly Func<Window, Task>? _send;
    private readonly string? _title;
    private readonly Grid _root = new();
    private readonly Border _stage = new(), _deck = new(), _side = new() { BorderThickness = new Thickness(1, 0, 0, 0) };
    private readonly PreviewBar _bar;
    private readonly AlbumList _list = new();
    private readonly ScrollViewer _details = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
    private readonly System.Windows.Controls.RadioButton[] _tabs;
    private readonly TextBlock _partText = Ui.Text("");
    private readonly DockPanel _part = new() { Margin = new Thickness(12, 4, 6, 4) };
    private readonly DispatcherTimer _rest = new() { Interval = Rest };
    private Shown _shown = new();
    private EditorView? _text;
    private PlayerView? _player;
    private ReaderView? _reader;

    /// <summary>What was typed for the reader before it could take it: after Ctrl+G or Ctrl+F while the book was still being opened.</summary>
    private readonly List<(Key Key, ModifierKeys With, string Text)> _early = new();

    /// <summary>An open book takes the whole window, until the list is asked for.</summary>
    private bool _makesWay;
    private bool _wantsDetails, _isFull, _isNarrow, _isNear, _mayClose, _wasSaved;
    private FileEntryItem? _toEdit;
    private (int Line, int Column, int Length)? _at;

    /// <param name="files">Where the file was chosen, to go on from there.</param>
    /// <param name="at">A place in a text to go to; its line counts from one.</param>
    /// <returns>True when a text was saved.</returns>
    public static bool Show(Window owner, string path, bool edits = false, Func<Window, Task>? send = null, string? title = null, (int Line, int Column, int Length)? at = null, PreviewFiles? files = null, IPreviewHost? host = null)
    {
        if (!edits && !File.Exists(path) && !Directory.Exists(path)) return false;
        var win = new QuickLookWindow(owner, path, edits, send, title, at, files, host);
        win.ShowDialog();
        if (win._toEdit is { } real) Main.EditReal(owner, real);
        return win._wasSaved;
    }

    private QuickLookWindow(Window owner, string path, bool edits, Func<Window, Task>? send, string? title, (int Line, int Column, int Length)? at, PreviewFiles? files, IPreviewHost? host)
    {
        (Owner, WindowStartupLocation, _send, _title, _at, _files, _host) = (owner, WindowStartupLocation.CenterOwner, send, title, at, files, host);
        SetResourceReference(FontFamilyProperty, "TextFont");
        SetResourceReference(BackgroundProperty, "BgPrimary");
        SetResourceReference(ForegroundProperty, "TextPrimary");
        ThemeService.UseDialogColors(this);
        if (files != null) _album = new Album(files.Folder, files.IsFlat, files.Rows, files.Selected, files.Current, files.All);
        _bar = new PreviewBar(this);
        _tabs = new[] { MakeTab("Files", false), MakeTab("Details", true) };
        Arrange();

        bool isText = IsText(path, edits), isAudio = !isText && KindOf(path) == "audio", hasList = _album is { Kind.Length: > 0 } album && (album.Count > 1 || album.IsPart) && PreviewOptions.HasList(album.Kind);
        var area = SystemParameters.WorkArea;
        (Width, Height) = isText ? (1040, 720) : KindOf(path) is "book" or "pdf" ? (1040, 800) : isAudio ? hasList ? (900, 460) : (620, 350) : (980, 680);
        (Width, Height, ShowInTaskbar) = (Math.Min(area.Width, Width), Math.Min(area.Height, Height), !isText);
        _isNarrow = Width < Narrow;
        Start(path, edits, isText);

        PreviewKeyDown += (_, e) => OnKey(e);
        PreviewTextInput += (_, e) =>
        {
            if (!IsHolding || _bar.Field.IsOpen || e.Text.Length == 0 || char.IsControl(e.Text[0])) return;
            e.Handled = true;
            _early.Add((Key.None, ModifierKeys.None, e.Text));
        };
        PreviewMouseDown += (_, e) =>
        {
            if (e.ChangedButton is not (MouseButton.XButton1 or MouseButton.XButton2)) return;
            e.Handled = true;
            Turn(e.ChangedButton == MouseButton.XButton2);
        };
        System.Windows.Point last = default;
        PreviewMouseMove += (_, e) =>
        {
            var now = e.GetPosition(this);
            if (now == last) return; // a change of the layout is reported as a movement too
            last = now;
            ShowControls();
        };
        _rest.Tick += (_, _) => HideControls();
        SizeChanged += (_, _) =>
        {
            if (ActualWidth < Narrow == _isNarrow) return;
            _isNarrow = !_isNarrow;
            ShowBar();
            ShowSide();
        };
        SourceInitialized += (_, _) => HwndSource.FromHwnd(new WindowInteropHelper(this).Handle)?.AddHook(OnMessage);
        if (host != null) host.FolderShown += FollowPanel;
        Closing += OnClosing;
        Closed += (_, _) =>
        {
            if (host != null) host.FolderShown -= FollowPanel;
            Leave();
            FreeMemory.Later();
        };
    }

    private void Leave()
    {
        _shown.Closing.Cancel();
        _player?.Dispose();
        _reader?.Leave();
        if (_reader != null) FreeMemory.Later();
        _text?.Leave();
        _wasSaved |= _text?.WasSaved == true;
        (_player, _reader, _text) = (null, null, null);
    }

    private void OnClosing(object? sender, System.ComponentModel.CancelEventArgs e)
    {
        if (e.Cancel || _mayClose || !_bar.Field.IsOpen || _bar.Field.Stem == _bar.Field.Old) return;
        e.Cancel = true;
        WhenNamed(() =>
        {
            _mayClose = true;
            Dispatcher.BeginInvoke(new Action(Close));
        });
    }

    // ── The parts of the window ──

    private void Arrange()
    {
        _root.RowDefinitions.Add(new RowDefinition());
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _side.Width = ColumnWidth;
        _side.SetResourceReference(Border.BackgroundProperty, "BgCard");
        _side.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");
        // Not columns of the grid: it would measure the list with endless height, and that makes a row for every file
        DockPanel.SetDock(_side, Dock.Right);
        var top = new DockPanel { Children = { _side, _stage } };
        foreach (var part in new UIElement[] { _deck, _bar }) System.Windows.Controls.Panel.SetZIndex(part, 1);
        foreach (var part in new UIElement[] { top, _deck, _bar }) _root.Children.Add(part);

        var tabs = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(8, 6, 8, 2) };
        foreach (var tab in _tabs) tabs.Children.Add(tab);
        var all = Ui.Quiet(this, T("Show All"), ShowAll);
        DockPanel.SetDock(all, Dock.Right);
        _part.Children.Add(all);
        _partText.VerticalAlignment = VerticalAlignment.Center;
        _part.Children.Add(_partText);
        var side = new DockPanel();
        DockPanel.SetDock(tabs, Dock.Top);
        DockPanel.SetDock(_part, Dock.Top);
        side.Children.Add(tabs);
        side.Children.Add(_part);
        side.Children.Add(new Grid { Children = { _list, _details } });
        _side.Child = side;

        _list.Chosen += entry => Go(_album!.Entries.IndexOf(entry));
        _list.ContextMenuOpening += (_, e) => e.Handled = _album?.IsPart != true;
        var menu = _list.ContextMenu = new ContextMenu();
        menu.Opened += (_, _) =>
        {
            menu.Items.Clear();
            menu.Items.Add(MakeItem(T("Copy All ({0})", _album!.Count), "", "", CopyAll));
        };
        _bar.Previous.Click += (_, _) => Turn(false);
        _bar.Next.Click += (_, _) => Turn(true);
        _bar.FileName.Click += (_, _) => StartNaming();
        _bar.Undo.Click += (_, _) => Undo(true);
        _bar.Trash.Click += (_, _) => Delete();
        _bar.ToOther.Click += (_, _) => Transfer(true);
        _bar.List.Click += (_, _) => ToggleList();
        _bar.Share.Click += (_, _) => Share(false);
        _bar.Reveal.Click += (_, _) => Reveal();
        _bar.Open.Click += (_, _) => OpenElsewhere();
        _bar.More.Click += (_, _) => ShowMore();
        _bar.Field.Canceled += CloseField;
        _bar.Field.Saved += SaveAndGo;
        _bar.Told += ShowLowerBar;
    }

    private System.Windows.Controls.RadioButton MakeTab(string title, bool isDetails)
    {
        var tab = new System.Windows.Controls.RadioButton { Content = T(title), Style = (Style)FindResource("SignToggle"), Margin = new Thickness(0, 0, 4, 0), Padding = new Thickness(10, 4, 10, 5), GroupName = "side", Focusable = false };
        tab.Click += (_, _) =>
        {
            _wantsDetails = isDetails;
            ShowSide();
        };
        return tab;
    }

    // ── From file to file ──

    private bool CanTurn(bool forward) => _album?.Beside(forward) != null;

    /// <summary>The file after or before this one. There is nothing after the end.</summary>
    private void Turn(bool forward)
    {
        if (_album?.Beside(forward) is { } next) Go(next);
    }

    private void Go(int n)
    {
        if (_text is { IsOnlyRead: false } || _album == null) return;
        var entry = n >= 0 && n < _album.Count ? _album.Entries[n] : null;
        WhenNamed(() =>
        {
            if (entry == null || _album.Entries.IndexOf(entry) is not (>= 0 and var at)) return;
            _album.Go(at);
            ShowCurrent();
        });
        if (_album.Current != entry) _list.Point(_album); // the name could not be saved
    }

    /// <summary>Opens the file on which the album stands. With a key that is held only the names change; the file opens when it rests.</summary>
    private void ShowCurrent()
    {
        if (_album?.Current is not { } entry) return;
        Start(entry.Path, false, false, entry.IsGone || _ready.ContainsKey(entry.Id) ? 0 : entry.Item.FileKind is "audio" or "video" ? 250 : 80);
        _files!.PointTo(entry);
    }

    /// <summary>The panel has read its folder again.</summary>
    private async void FollowPanel()
    {
        if (_album == null || _files!.Now() is not { } now) return;
        bool wasGone = _album.Current?.IsGone == true;
        if (!_album.Update(now.Rows, now.All)) return;
        if (_album.Kind.Length > 0) _list.Show(_album);
        ShowSide();
        ShowPlace();
        if (_album.Current is not { } entry || wasGone == entry.IsGone || entry.IsAway) return;
        // The list can be a moment old: what is on the screen stays when the file is there
        var shown = _shown;
        bool isThere = await Task.Run(() => File.Exists(SafeCopy.Long(entry.Path)));
        if (!shown.IsClosed && isThere == shown.IsMissing) ShowCurrent();
    }

    private void ShowAll()
    {
        _album!.ShowAll();
        _list.Show(_album);
        ShowSide();
        ShowPlace();
    }

    // ── The column ──

    private bool IsSideShown => _side.Visibility == Visibility.Visible;

    private void ShowSide()
    {
        bool hasList = _album is { Kind.Length: > 0 } && (_album.Count > 1 || _album.IsPart), isMedia = _shown.IsMedia && _text == null;
        bool isOn = isMedia && !_isFull && !_isNarrow && (_wantsDetails || hasList && !_makesWay && PreviewOptions.HasList(_album!.Kind)), isDetails = _wantsDetails || !hasList;
        (_tabs[0].IsChecked, _tabs[1].IsChecked, _tabs[0].IsEnabled) = (!isDetails, isDetails, hasList);
        (_list.Visibility, _details.Visibility) = (isDetails ? Visibility.Collapsed : Visibility.Visible, isDetails ? Visibility.Visible : Visibility.Collapsed);
        _part.Visibility = !isDetails && _album?.IsPart == true ? Visibility.Visible : Visibility.Collapsed;
        _partText.Text = T("Selected: {0}", _album?.Count ?? 0);
        _bar.List.Visibility = isMedia && hasList ? Visibility.Visible : Visibility.Collapsed;
        _bar.List.IsChecked = isOn && !isDetails;
        _side.Visibility = isOn ? Visibility.Visible : Visibility.Collapsed;
        _reader?.ShowList(hasList, isOn && !isDetails);
        if (isOn && isDetails) FillDetails();
    }

    private void MakeRoom()
    {
        if (!_isNarrow || WindowState != WindowState.Normal) return;
        var area = SystemParameters.WorkArea;
        Width = Math.Min(980, area.Width);
        Left = Math.Max(area.Left, Math.Min(Left, area.Right - Width));
    }

    private void ToggleList()
    {
        if (_album is not { Kind.Length: > 0 } album) { ShowSide(); return; }
        bool isOn = !(IsSideShown && !_wantsDetails);
        (_wantsDetails, _makesWay) = (false, false);
        PreviewOptions.SetList(album.Kind, isOn);
        if (isOn) MakeRoom();
        ShowSide();
    }

    private void ToggleDetails()
    {
        _wantsDetails = !(IsSideShown && _wantsDetails);
        if (_wantsDetails) MakeRoom();
        ShowSide();
    }

    private void FillDetails()
    {
        _details.Content = _shown.Facts is { } facts ? FactsView.Column(this, facts, _shown.Cover) : null;
        _details.ScrollToTop();
    }

    // ── The bar ──

    private void ShowBar()
    {
        _bar.ShowKind(_shown.IsMedia, OwnPath != null, _isNarrow);
        _bar.ShowName(Album.NameOf(_shown.Path));
        PreviewBar.Tell(_bar.ToOther, _host?.OtherFolder is { } folder ? $"{T("Move to {0}", FolderName(folder))} (F6)" : $"{T("Move to Other Panel")} (F6)");
        ShowPlace();
    }

    /// <summary>A reader has bars of its own. This one comes for a new name and for messages.</summary>
    private void ShowLowerBar()
    {
        bool isRead = _shown.IsRead && (_reader != null || !_shown.IsFilled), isFilm = _isFull && _shown.Kind == "video" && _player is { IsFailed: false };
        _bar.Visibility = !_bar.Field.IsOpen && (isFilm || isRead && !_bar.IsTelling) ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>Where the file stands among the others, in the bar, the player and the list.</summary>
    private void ShowPlace()
    {
        string kind = _album?.Kind ?? "";
        bool isPlaying = _player is { IsFailed: false };
        _bar.ShowPlace(kind, (_album?.Now ?? 0) + 1, _album?.Count ?? 1, hasButtons: !isPlaying && _deck.Child == null);
        _player?.ShowTurns(isPlaying && (_album?.Count ?? 0) > 1 ? kind : "", CanTurn(false), CanTurn(true));
        if (kind.Length > 0) _list.Point(_album!);
    }

    private void ShowFacts(Shown shown)
    {
        if (shown != _shown || shown.Facts is not { } facts) return;
        _bar.Line = facts.Line;
        ShowIdeas();
        if (IsSideShown && _details.Visibility == Visibility.Visible) FillDetails();
    }

    // ── Full screen ──

    private void SetFull(bool on)
    {
        if (on == _isFull || on && !(_reader != null || _shown.Kind is "img" or "video")) return;
        _isFull = on;
        WindowState = WindowState.Normal;
        WindowStyle = on ? WindowStyle.None : WindowStyle.SingleBorderWindow;
        ResizeMode = on ? ResizeMode.NoResize : ResizeMode.CanResize;
        if (on) WindowState = WindowState.Maximized;
        ShowFull();
    }

    /// <summary>The buttons of a film, or the bar of a photo, lie on the picture then.</summary>
    private void ShowFull()
    {
        _player?.ShowFullScreen(_isFull);
        _reader?.ShowFull(_isFull);
        bool isFilm = _shown.Kind == "video";
        Grid.SetRow(_deck, _isFull && _player?.AllowsOverlay == true ? 0 : 1);
        _deck.VerticalAlignment = _bar.VerticalAlignment = VerticalAlignment.Bottom;
        Grid.SetRow(_bar, _isFull && !isFilm ? 0 : 2);
        ShowLowerBar();
        ShowSide();
        ShowControls();
    }

    /// <summary>On a photo that fills the screen the bar shows itself when the mouse moves, and leaves when it rests.</summary>
    private void ShowControls()
    {
        _rest.Stop();
        _reader?.Wake();
        if (!_isFull || _shown.Kind != "img") return;
        _bar.Visibility = Visibility.Visible;
        Cursor = null;
        _rest.Start();
    }

    private void HideControls()
    {
        _rest.Stop();
        if (!_isFull || _shown.Kind != "img" || _bar.Field.IsOpen || _bar.IsMouseOver || !IsActive || Mouse.Captured is ContextMenu) return;
        _bar.Visibility = Visibility.Collapsed;
        Cursor = System.Windows.Input.Cursors.None;
    }

    // ── Keys ──

    private void OnKey(KeyEventArgs e)
    {
        if (_bar.Field.IsOpen) { _bar.Field.OnKey(e); return; }
        if (Holds(e)) return;
        var focus = Keyboard.FocusedElement as DependencyObject;
        // The list goes from file to file with its own keys
        if (Keyboard.Modifiers == ModifierKeys.None && _list.IsKeyboardFocusWithin && e.Key is Key.Up or Key.Down or Key.PageUp or Key.PageDown or Key.Home or Key.End) return;
        // And so does a button that is pressed with the keyboard
        if (Keyboard.Modifiers == ModifierKeys.None && e.Key is Key.Enter or Key.Space && focus is System.Windows.Controls.Primitives.ButtonBase { IsKeyboardFocused: true }) return;
        if (_reader is { } reader && !_side.IsKeyboardFocusWithin)
        {
            if (reader.IsInPanel) { e.Handled = reader.OnPanelKey(e.Key); return; }
            // Alt is not said with the key itself
            if (reader.IsTyping && e.Key != Key.F3 || (e.Handled = reader.OnKey(e.Key == Key.System ? e.SystemKey : e.Key, e.IsRepeat))) return;
        }
        _player?.OnKey(e);
        if (!e.Handled && e.Key == Key.Escape && _isFull)
        {
            e.Handled = true;
            SetFull(false);
        }
        if (!e.Handled && Forward(e.Key) is { } forward)
        {
            e.Handled = true;
            Turn(forward);
        }
        if (!e.Handled) _text?.OnKey(e);
        if (e.Handled || _text != null) return;
        e.Handled = _shown.IsMedia && OnKeyOfMedia(e.Key, focus) || OnKeyOfWindow(e.Key);
    }

    private bool IsBookOpening => _shown.IsRead && !_shown.IsFilled && _reader == null;
    private bool IsHolding => !_side.IsKeyboardFocusWithin && (IsBookOpening ? _early.Count > 0 : _reader?.IsSearchOpening == true);

    /// <summary>Whether a key waits for the reader. The number of a page or a word that is sought must never act on the file.</summary>
    private bool Holds(KeyEventArgs e)
    {
        var with = Keyboard.Modifiers;
        bool begins = IsBookOpening && !_side.IsKeyboardFocusWithin && e.Key is Key.G or Key.F && with == ModifierKeys.Control;
        if (!begins && !IsHolding) return false;
        if (e.Key == Key.Escape)
        {
            _early.Clear();
            return false;
        }
        // Letters and digits come as text, as the keyboard of the user writes them
        bool isText = e.Key is not (Key.Space or Key.Enter or Key.Back or Key.Tab or Key.Delete or Key.Insert or >= Key.PageUp and <= Key.Down or >= Key.F1 and <= Key.F24) && (with & ~ModifierKeys.Shift) is ModifierKeys.None or (ModifierKeys.Control | ModifierKeys.Alt);
        if (isText || e.Key is Key.System or >= Key.LeftShift and <= Key.RightAlt) return true;
        e.Handled = true;
        _early.Add((e.Key, with, e.Key == Key.Space ? " " : ""));
        return true;
    }

    private bool OnKeyOfWindow(Key key)
    {
        switch (key, Keyboard.Modifiers)
        {
            case (Key.F4, ModifierKeys.None) when IsRichText(_shown.Path): if (!EditsReal()) Start(_shown.Path, true, true); break;
            case (Key.S, ModifierKeys.None) or (Key.S, ModifierKeys.Control | ModifierKeys.Shift): Share(false); break;
            case (Key.Escape or Key.F3, ModifierKeys.None): Close(); break;
            case (Key.Space, ModifierKeys.None) when _player == null && _reader == null: Close(); break;
            default: return false;
        }
        return true;
    }

    /// <summary>Whether the key asks for the next (true) or the previous file. The arrows alone do it where nothing else needs them.</summary>
    private bool? Forward(Key key)
    {
        if (_album == null || _text is { IsOnlyRead: false }) return null;
        // A book that cannot be read leaves them free; while it opens they wait for it
        bool isPicture = _text == null && (_shown.IsRead ? _reader == null && _shown.IsFilled : _shown.Kind == "img" || _shown.IsMedia && _player == null);
        return (key, Keyboard.Modifiers) switch
        {
            (Key.N, ModifierKeys.None) or (Key.Right, ModifierKeys.Control) => true,
            (Key.B, ModifierKeys.None) or (Key.Left, ModifierKeys.Control) => false,
            (Key.Right, ModifierKeys.None) when isPicture => true,
            (Key.Left, ModifierKeys.None) when isPicture => false,
            (Key.Down, ModifierKeys.None) when isPicture => true,
            (Key.Up, ModifierKeys.None) when isPicture => false,
            (Key.PageDown, ModifierKeys.None) when isPicture || _player != null => true,
            (Key.PageUp, ModifierKeys.None) when isPicture || _player != null => false,
            _ => null
        };
    }

    /// <summary>Keys of photos, films, music and books.</summary>
    private bool OnKeyOfMedia(Key key, DependencyObject? focus)
    {
        bool isPhoto = _shown.Kind == "img";
        switch (key, Keyboard.Modifiers)
        {
            case (Key.F2 or Key.Enter, ModifierKeys.None): StartNaming(); break;
            case (Key.L, ModifierKeys.None): ToggleList(); break;
            case (Key.I, ModifierKeys.Control): ToggleDetails(); break;
            case (Key.Z, ModifierKeys.Control): Undo(true); break;
            case (Key.Y, ModifierKeys.Control) or (Key.Z, ModifierKeys.Control | ModifierKeys.Shift): Undo(false); break;
            // A part of the details that is marked is copied by its own field
            case (Key.C, ModifierKeys.Control) when focus is not TextBox { SelectionLength: > 0 }: Copy(); break;
            case (Key.Delete or Key.F8, ModifierKeys.None): Delete(); break;
            case (Key.F5, ModifierKeys.None): Transfer(false); break;
            case (Key.F6, ModifierKeys.None): Transfer(true); break;
            case (Key.Home, ModifierKeys.None) when isPhoto: Go(0); break;
            case (Key.End, ModifierKeys.None) when isPhoto && _album != null: Go(_album.Count - 1); break;
            case (Key.F, ModifierKeys.None) when isPhoto || _reader != null: SetFull(!_isFull); break;
            case (Key.R, ModifierKeys.None) when isPhoto: _shown.Picture?.Turn(90); break;
            case (Key.R, ModifierKeys.Shift) when isPhoto: _shown.Picture?.Turn(270); break;
            case (Key.Add or Key.OemPlus, ModifierKeys.None or ModifierKeys.Shift) when isPhoto: _shown.Picture?.Larger(); break;
            case (Key.Subtract or Key.OemMinus, ModifierKeys.None) when isPhoto: _shown.Picture?.Smaller(); break;
            case (Key.D0 or Key.NumPad0, ModifierKeys.None) when isPhoto: _shown.Picture?.FitWindow(); break;
            default: return false;
        }
        return true;
    }

    /// <summary>The keys for music on a keyboard or on headphones, while a film or a track is open.</summary>
    private IntPtr OnMessage(IntPtr window, int message, IntPtr w, IntPtr l, ref bool handled)
    {
        const int appCommand = 0x319;
        if (message != appCommand || _player == null) return IntPtr.Zero;
        switch ((int)(l.ToInt64() >> 16) & 0xFFF)
        {
            case 11: Turn(true); break;
            case 12: Turn(false); break;
            case 13 or 47: _player.Play(false); break;
            case 14: _player.Play(null); break;
            case 46: _player.Play(true); break;
            default: return IntPtr.Zero;
        }
        handled = true;
        return new IntPtr(1);
    }
}
