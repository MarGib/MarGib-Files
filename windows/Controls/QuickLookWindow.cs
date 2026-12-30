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
using System.Windows.Input;
using System.Windows.Media;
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

/// <summary>Shows a file large without opening its program: texts, pictures, PDF, sound, films, and what fills a folder.</summary>
internal sealed class QuickLookWindow : Window
{
    private readonly Func<bool, FileEntryItem?>? _step;
    private readonly Func<Window, FileEntryItem, Task<string?>>? _fetch;
    private readonly Func<Window, Task>? _send;
    private readonly string? _title;
    private CancellationTokenSource _closed = new();
    private EditorView? _text;
    private PlayerView? _player;
    private string _path = "", _kind = "";
    private int _turns;
    private TextBlock _info = new();
    private string _facts = "";
    private (int Line, int Column, int Length)? _at;
    private bool _wasSaved;
    private FileEntryItem? _toEdit;

    /// <param name="step">Moves the cursor of the list to the next (true) or the previous file.</param>
    /// <param name="fetch">Where that file is on this computer; null when it could not come here.</param>
    /// <param name="at">A place in a text to go to; its line counts from one.</param>
    /// <returns>True when a text was saved.</returns>
    public static bool Show(Window owner, string path, bool edits = false, Func<bool, FileEntryItem?>? step = null, Func<Window, FileEntryItem, Task<string?>>? fetch = null, Func<Window, Task>? send = null, string? title = null, (int Line, int Column, int Length)? at = null)
    {
        if (!edits && !File.Exists(path) && !Directory.Exists(path)) return false;
        var win = new QuickLookWindow(owner, path, edits, step, fetch, send, title, at);
        win.ShowDialog();
        if (win._toEdit is { } real) Main.EditReal(owner, real);
        return win._wasSaved;
    }

    private QuickLookWindow(Window owner, string path, bool edits, Func<bool, FileEntryItem?>? step, Func<Window, FileEntryItem, Task<string?>>? fetch, Func<Window, Task>? send, string? title, (int Line, int Column, int Length)? at)
    {
        (Owner, WindowStartupLocation, _step, _fetch, _send, _title, _at) = (owner, WindowStartupLocation.CenterOwner, step, fetch, send, title, at);
        SetResourceReference(FontFamilyProperty, "TextFont");
        SetResourceReference(BackgroundProperty, "BgPrimary");
        SetResourceReference(ForegroundProperty, "TextPrimary");
        ThemeService.UseDialogColors(this);
        Fill(path, edits);
        var area = SystemParameters.WorkArea;
        (Width, Height) = _text != null ? (1040, 720) : _kind == "audio" ? (620, 350) : (980, 680);
        (Width, Height, ShowInTaskbar) = (Math.Min(area.Width, Width), Math.Min(area.Height, Height), _text == null);
        PreviewKeyDown += (_, e) => OnKey(e);
        Closed += (_, _) => Leave();
    }

    private void Leave()
    {
        _closed.Cancel();
        _player?.Dispose();
        _text?.Leave();
        _wasSaved |= _text?.WasSaved == true;
        (_player, _text) = (null, null);
    }

    // ── A copy of a file from a server or a phone ──

    private static MainWindow Main => (MainWindow)System.Windows.Application.Current.MainWindow;

    /// <summary>The file that is shown, when this computer has only a copy of it to look at.</summary>
    private FileEntryItem? Real => _send == null ? Places.RealOf(_path) : null;

    public string? WhyNoEdit => Real is { } real ? Places.Of(real.FullPath)?.WhyNot(PlaceAction.Edit, real) : null;

    /// <summary>A copy is never edited: the window closes, and the file itself opens. False for a file of this computer.</summary>
    public bool EditsReal()
    {
        if (Real is not { } real) return false;
        if (WhyNoEdit is { } why) DialogsService.ShowInfo(this, real.Name, why);
        else
        {
            _toEdit = real;
            Close();
        }
        return true;
    }

    public void OpenElsewhere()
    {
        if (Real is { } real) { Main.OpenReal(this, real, _path); return; }
        try { Process.Start(new ProcessStartInfo(_path) { UseShellExecute = true }); }
        catch (System.ComponentModel.Win32Exception ex) { DialogsService.ShowInfo(this, Path.GetFileName(_path), ex.Message, "✕", "#EF4444"); }
    }

    // ── Keys and the next file ──

    private void OnKey(KeyEventArgs e)
    {
        _player?.OnKey(e);
        if (!e.Handled && Forward(e.Key) is { } forward)
        {
            e.Handled = true;
            TurnAsync(forward);
        }
        if (!e.Handled) _text?.OnKey(e);
        if (!e.Handled && _text == null && _kind == "img" && e.Key == Key.C && Keyboard.Modifiers == ModifierKeys.Control)
        {
            e.Handled = true;
            if (IsFetched) CopyImage(); else Say(CopyService.File(_path));
        }
        if (e.Handled || _text != null || Keyboard.Modifiers != ModifierKeys.None) return;
        if (e.Key == Key.F4 && IsRichText(_path)) { if (!EditsReal()) Fill(_path, true); }
        else if (e.Key is Key.Escape or Key.F3 || e.Key == Key.Space && _player == null) Close();
        else return;
        e.Handled = true;
    }

    /// <summary>Whether the key asks for the next (true) or the previous file. The arrows alone do it where nothing else needs them.</summary>
    private bool? Forward(Key key)
    {
        if (_step == null || _text is { IsOnlyRead: false }) return null;
        bool isPicture = _kind == "img" && _text == null;
        return (key, Keyboard.Modifiers) switch
        {
            (Key.N, ModifierKeys.None) or (Key.Right, ModifierKeys.Control) => true,
            (Key.B, ModifierKeys.None) or (Key.Left, ModifierKeys.Control) => false,
            (Key.Right, ModifierKeys.None) when isPicture || _kind == "pdf" => true,
            (Key.Left, ModifierKeys.None) when isPicture || _kind == "pdf" => false,
            (Key.Down, ModifierKeys.None) when isPicture => true,
            (Key.Up, ModifierKeys.None) when isPicture => false,
            (Key.PageDown, ModifierKeys.None) when isPicture || _player != null => true,
            (Key.PageUp, ModifierKeys.None) when isPicture || _player != null => false,
            _ => null
        };
    }

    /// <summary>Only the cursor of the list moves with a key that is held; the file opens when it rests.</summary>
    private async void TurnAsync(bool forward)
    {
        if (_step!(forward) is not { } next) return;
        int turn = ++_turns;
        Title = next.Name;
        await Task.Delay(next.FileKind is "audio" or "video" ? 250 : 80);
        if (turn != _turns || !IsVisible) return;
        string? path = await _fetch!(this, next);
        if (turn != _turns || !IsVisible) return;
        if (path != null && File.Exists(path)) Fill(path); else Title = Path.GetFileName(_path);
    }

    // ── Copying a picture ──

    /// <summary>A file from a phone, a server or the past lies here only for a moment, so that only its picture can be copied.</summary>
    private bool IsFetched => new[] { Path.GetTempPath(), Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData) }
        .Any(f => _path.StartsWith(Path.Combine(f, "MarGibFiles") + "\\", StringComparison.OrdinalIgnoreCase));

    private async void CopyImage()
    {
        string path = _path, said = await CopyService.ImageAsync(path);
        if (path == _path) Say(said);
    }

    /// <summary>In the bar at the bottom for three seconds, because a note of the main window would be hidden.</summary>
    private async void Say(string text)
    {
        var info = _info;
        info.Text = text;
        UIElementAutomationPeer.CreatePeerForElement(info)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        await Task.Delay(3000);
        if (info.Text == text) info.Text = _facts;
    }

    private ContextMenu CopyMenu()
    {
        var menu = new ContextMenu();
        void Add(string title, string keys, Action run)
        {
            var item = new MenuItem { Header = T(title), InputGestureText = keys };
            item.Click += (_, _) => run();
            menu.Items.Add(item);
        }
        if (!IsFetched) Add("Copy", "Ctrl+C", () => Say(CopyService.File(_path)));
        Add("Copy Image", IsFetched ? "Ctrl+C" : "", CopyImage);
        return menu;
    }

    // ── What it shows ──

    private static bool IsRichText(string path) => path.EndsWith(".rtf", StringComparison.OrdinalIgnoreCase);

    private void Fill(string path, bool edits = false)
    {
        bool isFull = _player?.IsFullScreen == true;
        var before = _player;
        bool isFolder = Directory.Exists(path);
        var file = new FileInfo(path);
        string name = Path.GetFileName(path.TrimEnd('\\')) is { Length: > 0 } own ? own : path;
        string kind = isFolder ? "dir" : new FileEntryItem { Name = name, FullPath = path, Extension = file.Extension }.FileKind;
        if (isFull && kind != "video") before!.FullScreen(false);
        Leave();
        ContextMenu = null;
        (_path, _kind, Title, _closed) = (path, kind, name, new CancellationTokenSource());
        if (edits || !isFolder && !IsRichText(path) && (kind is not ("img" or "pdf" or "audio" or "video") || file.Extension.Equals(".svg", StringComparison.OrdinalIgnoreCase)) && EditorService.IsText(path))
        {
            (MinWidth, MinHeight) = (720, 360);
            Content = _text = new EditorView(this, path, edits, _send, _title) { GoesTo = _at };
            _at = null;
            return;
        }
        (MinWidth, MinHeight) = (520, 300);

        var info = _info = Ui.Note("");
        AutomationProperties.SetLiveSetting(info, AutomationLiveSetting.Polite);
        info.TextWrapping = TextWrapping.NoWrap;
        info.TextTrimming = TextTrimming.CharacterEllipsis;
        info.VerticalAlignment = VerticalAlignment.Center;
        void Describe(string more) => info.Text = _facts = string.Join("   •   ",
            new[] { isFolder ? "" : FileEntryItem.FormatBytes(file.Length), more, file.LastWriteTime.ToString("g") }.Where(x => x.Length > 0));
        Describe("");

        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(Ui.Button(this, T("Show in Explorer"), () => Process.Start("explorer.exe", $"/select,\"{path}\"")));
        buttons.Children.Add(Ui.Button(this, T("Open"), OpenElsewhere));
        foreach (UIElement b in buttons.Children) b.Focusable = false; // Space closes the window
        var bottom = new DockPanel { Margin = new Thickness(14, 8, 14, 9) };
        DockPanel.SetDock(buttons, Dock.Right);
        bottom.Children.Add(buttons);
        bottom.Children.Add(info);
        var bar = new Border { Child = bottom, BorderThickness = new Thickness(0, 1, 0, 0) };
        bar.SetResourceReference(Border.BackgroundProperty, "BgCard");
        bar.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");

        var body = new Border();
        var root = new DockPanel();
        DockPanel.SetDock(bar, Dock.Bottom);
        root.Children.Add(bar);
        root.Children.Add(body);
        Content = root;
        Focus();

        if (kind is "audio" or "video")
        {
            _player = new PlayerView(this, path, kind == "audio", OpenElsewhere);
            _player.FullScreenChanged += on => bar.Visibility = on ? Visibility.Collapsed : Visibility.Visible;
            body.Child = _player;
            if (isFull) _player.FullScreen(true);
            return;
        }
        var closed = _closed.Token;
        async void Load(object? sender, RoutedEventArgs? e)
        {
            Loaded -= Load;
            if (isFolder) await ShowFolderAsync(body, path, closed);
            else await ShowFileAsync(body, path, kind, Describe, OpenElsewhere, closed);
        }
        if (IsLoaded) Load(null, null); else Loaded += Load;
    }

    private async Task ShowFileAsync(Border body, string path, string kind, Action<string> describe, Action openElsewhere, CancellationToken closed)
    {
        int width = (int)(SystemParameters.WorkArea.Width * VisualTreeHelper.GetDpi(this).DpiScaleX);
        string size = "";
        var loading = Task.Run(() => kind == "img" ? Pictures.Load(path, width, out size) : null);
        if (await Task.WhenAny(loading, Task.Delay(300)) != loading && !closed.IsCancellationRequested) body.Child = Center(Ui.Note(T("Opening…")));
        var picture = await loading;
        if (closed.IsCancellationRequested) return;
        if (picture != null)
        {
            describe(size);
            var image = new Image { Source = picture, StretchDirection = StretchDirection.DownOnly, Margin = new Thickness(12) };
            RenderOptions.SetBitmapScalingMode(image, BitmapScalingMode.HighQuality);
            body.Child = image;
            ContextMenu = CopyMenu(); // of the window, which has the focus, so that the key for menus opens it too
            return;
        }

        if (kind == "img" && await Task.Run(() => Codecs.MissingFor(path)) is { Count: > 0 } missing)
        {
            if (closed.IsCancellationRequested) return;
            body.Child = Codecs.Explain(this, path, missing, openElsewhere, async () => await ShowFileAsync(body, path, kind, describe, openElsewhere, closed));
            return;
        }

        if (kind == "pdf" && await Task.Run(() => PdfFile.Open(path)) is { PageCount: > 0 } pdf)
        {
            if (closed.IsCancellationRequested) return;
            describe(T("Pages: {0}", pdf.PageCount));
            var pages = new PdfView(pdf);
            body.Child = pages;
            pages.Focus();
            return;
        }

        if (IsRichText(path) && await ReadRichText(path) is { } page)
        {
            if (closed.IsCancellationRequested) return;
            body.Child = page;
            page.Focus();
            return;
        }

        var about = new StackPanel();
        about.Children.Add(new Image { Source = new DrawingImage(FileIcons.Get(kind)), Width = 96, Height = 96, Margin = new Thickness(0, 0, 0, 16) });
        var name = Ui.Text(Path.GetFileName(path), size: 16, bold: true);
        var note = Ui.Note(T("There is no preview for this kind of file."));
        name.TextAlignment = note.TextAlignment = TextAlignment.Center;
        note.Margin = new Thickness(0, 6, 0, 0);
        about.Children.Add(name);
        about.Children.Add(note);
        body.Child = Center(about);
    }

    /// <summary>A document with its fonts and colors, on white paper. Null when it cannot be read.</summary>
    private static async Task<RichTextBox?> ReadRichText(string path)
    {
        try
        {
            var bytes = await Task.Run(() => File.ReadAllBytes(SafeCopy.Long(path)));
            var box = new RichTextBox
            {
                IsReadOnly = true, IsUndoEnabled = false, BorderThickness = new Thickness(0), Padding = new Thickness(24, 18, 24, 18), VerticalContentAlignment = VerticalAlignment.Top,
                Background = System.Windows.Media.Brushes.White, Foreground = System.Windows.Media.Brushes.Black, VerticalScrollBarVisibility = ScrollBarVisibility.Auto
            };
            using var data = new MemoryStream(bytes);
            new System.Windows.Documents.TextRange(box.Document.ContentStart, box.Document.ContentEnd).Load(data, System.Windows.DataFormats.Rtf);
            return box;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or System.Windows.Markup.XamlParseException) { return null; }
    }

    private static FrameworkElement Center(FrameworkElement content)
    {
        content.HorizontalAlignment = HorizontalAlignment.Center;
        content.VerticalAlignment = VerticalAlignment.Center;
        content.MaxWidth = 640;
        content.Margin = new Thickness(24);
        return content;
    }

    private static TextBox MakeTextBox(string text)
    {
        var box = new TextBox
        {
            Text = text, IsReadOnly = true, IsUndoEnabled = false, BorderThickness = new Thickness(0), Padding = new Thickness(14, 10, 14, 10), VerticalContentAlignment = VerticalAlignment.Top,
            FontFamily = ProgramFonts.Code, FontSize = 12.5,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto
        };
        box.SetResourceReference(System.Windows.Controls.Control.BackgroundProperty, "BgInput");
        return box;
    }

    // ── A folder ──

    /// <summary>Counts everything inside and lists the largest files; the numbers grow while the disk is being read.</summary>
    private static async Task ShowFolderAsync(Border body, string path, CancellationToken closed)
    {
        const int shown = 40;
        var largest = new List<(string Name, long Size, DateTime Modified)>();
        long files = 0, folders = 0, bytes = 0;
        var box = MakeTextBox(T("Calculating…"));
        body.Child = box;
        box.Focus();

        string Report()
        {
            var sb = new StringBuilder();
            sb.AppendLine(T("Files: {0}, folders: {1}, together {2}", files.ToString("N0"), folders.ToString("N0"), FileEntryItem.FormatBytes(bytes)));
            sb.AppendLine().AppendLine(T("The largest files:"));
            lock (largest)
                foreach (var (name, size, modified) in largest) sb.AppendLine($"{FileEntryItem.FormatBytes(size),12}   {modified:d}   {name}");
            return sb.ToString();
        }

        var work = Task.Run(() =>
        {
            var stack = new Stack<string>();
            stack.Push(path);
            while (stack.Count > 0 && !closed.IsCancellationRequested)
            {
                string folder = stack.Pop();
                foreach (var e in DirectoryReader.TryRead(folder))
                {
                    string full = Path.Combine(folder, e.Name);
                    if (e.IsDirectory)
                    {
                        folders++;
                        if (!e.IsLink) stack.Push(full);
                        continue;
                    }
                    files++;
                    bytes += e.Size;
                    if (largest.Count == shown && e.Size <= largest[shown - 1].Size) continue;
                    lock (largest)
                    {
                        int at = largest.FindIndex(x => x.Size < e.Size);
                        largest.Insert(at < 0 ? largest.Count : at, (full.Substring(path.Length).TrimStart('\\'), e.Size, e.Modified));
                        if (largest.Count > shown) largest.RemoveAt(shown);
                    }
                }
            }
        });
        while (await Task.WhenAny(work, Task.Delay(300)) != work && !closed.IsCancellationRequested) box.Text = Report() + "\n" + T("Calculating…");
        if (!closed.IsCancellationRequested) box.Text = Report();
    }
}
