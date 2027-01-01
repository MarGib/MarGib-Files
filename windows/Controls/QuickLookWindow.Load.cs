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
using MarGibFiles.Books;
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

/// <summary>Opens the file on which the preview stands, whatever it is.</summary>
internal sealed partial class QuickLookWindow
{
    /// <summary>A photo on a server or in the cloud that is larger waits for a click.</summary>
    private const long FarPhoto = 20 << 20, LargestAhead = 100 << 20;

    /// <summary>Large pictures: this one, and those beside it. Never more than three.</summary>
    private readonly Dictionary<int, (BitmapSource Picture, System.Windows.Size Whole)> _ready = new();

    private static string KindOf(string path) => Directory.Exists(path) ? "dir" : FileEntryItem.KindOf(Path.GetExtension(path));

    private static bool IsRichText(string path) => path.EndsWith(".rtf", StringComparison.OrdinalIgnoreCase);

    private static bool IsText(string path, bool edits) => edits || !IsRichText(path) && KindOf(path) is var kind && kind != "dir"
        && (kind is not ("img" or "pdf" or "book" or "audio" or "video") || path.EndsWith(".svg", StringComparison.OrdinalIgnoreCase)) && EditorService.IsText(path);

    /// <summary>Shows a file after a while, unless another one comes first.</summary>
    private void Start(string path, bool edits, bool isText, int rest = 0)
    {
        Leave();
        _early.Clear();
        var entry = _album?.Current;
        // The first file has been fetched already, and its kind was not looked for on a server
        string kind = entry != null && !edits ? entry.Item.FileKind : KindOf(path);
        var shown = _shown = new Shown { Path = path, Kind = isText || path.EndsWith(".svg", StringComparison.OrdinalIgnoreCase) ? "text" : kind };
        Title = Album.NameOf(path.TrimEnd('\\')) is { Length: > 0 } name ? name : path;
        ContextMenu = null;
        // The colors of the page already now: a bright window before a page of the night would flash
        ThemeService.Dress(this, shown.Kind == "book" ? ReadingOptions.Paper : null);
        CloseField();
        if (isText) { ShowText(path, edits); return; }
        if (Content != _root)
        {
            Content = _root;
            (MinWidth, MinHeight) = (520, 300);
        }
        if (shown.Kind is not ("audio" or "video")) _deck.Child = null;
        if (_isFull && !shown.IsRead && shown.Kind is not ("img" or "video")) SetFull(false);
        _bar.Line = "";
        ShowBar();
        ShowFull();
        ShowThumbnail(shown, entry);
        SayOpening(shown, rest);
        Run();

        async void Run()
        {
            if (!IsLoaded) await WhenLoaded();
            if (rest > 0) await Task.Delay(rest);
            if (shown.IsClosed) return;
            try { await LoadAsync(shown, entry, isAsked: rest == 0 && entry?.IsGone != true && !_ready.ContainsKey(entry?.Id ?? 0)); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException) { ProblemLog.Error("preview", ex, shown.Path); }
            // Whatever happened, "Opening…" must not stay for ever
            if (!shown.IsClosed && !shown.IsFilled) ShowNothing(shown, T("There is no preview for this kind of file."));
        }
    }

    private Task WhenLoaded()
    {
        var done = new TaskCompletionSource<bool>();
        Loaded += (_, _) => done.TrySetResult(true);
        return done.Task;
    }

    private async void SayOpening(Shown shown, int rest)
    {
        await Task.Delay(rest + 400);
        // The picture before stays until this one can be drawn. An empty place between two photos would flash
        if (!shown.IsClosed && !shown.IsFilled && !(shown.Kind == "img" && _stage.Child is PhotoView)) _stage.Child = Center(Ui.Note(T("Opening…")));
    }

    private void Fill(Shown shown, UIElement content)
    {
        shown.IsFilled = shown.IsOpen = true;
        if (_reader == null) _early.Clear();
        _stage.Child = content;
        ShowLowerBar();
    }

    /// <summary>The small picture from the list, until the large one is there.</summary>
    private void ShowThumbnail(Shown shown, AlbumEntry? entry)
    {
        if (!shown.IsMedia || shown.IsRead || entry == null || !IsLoaded || _ready.ContainsKey(entry.Id)) return;
        if (_list.Thumbnail(entry)?.Picture is not { } small) return;
        double by = 6000.0 / Math.Max(small.PixelWidth, small.PixelHeight);
        Fill(shown, new PhotoView(small, new System.Windows.Size(small.PixelWidth * by, small.PixelHeight * by), isStandIn: true));
        shown.IsOpen = false;
    }

    private void ShowText(string path, bool edits)
    {
        if (_isFull) SetFull(false);
        (MinWidth, MinHeight) = (720, 360);
        _deck.Child = null;
        Content = _text = new EditorView(this, path, edits, _send, _title) { GoesTo = _at };
        _shown.IsFilled = _shown.IsOpen = true;
        _at = null;
    }

    private bool _isListFilled;

    private async Task LoadAsync(Shown shown, AlbumEntry? entry, bool isAsked)
    {
        if (_album is { Kind.Length: > 0 } && !_isListFilled)
        {
            _isListFilled = true;
            string folder = _album.Folder;
            _isNear = !DirectoryReader.IsAddress(folder) && await Task.Run(() => FileSystemService.IsOnOwnDisk(folder));
            _list.Fill(_album, _isNear);
        }
        if (entry != null)
        {
            if (entry.IsGone && entry.IsAway) { ShowMissing(shown); return; }
            if (!isAsked && (entry.IsAway || entry.Item.IsCloudOnly) && (entry.Item.IsCloudOnly || entry.Item.SizeBytes > FarPhoto || shown.Kind != "img")) { ShowFar(shown, entry); return; }
            if (shown.Path != entry.Path) { } // it is here already
            else if (entry.IsAway)
            {
                string? local = await _host!.FetchAsync(this, entry.Item);
                if (shown.IsClosed) return;
                if (local == null) { ShowNothing(shown, T("There is no preview for this kind of file.")); return; }
                shown.Path = local;
                ShowBar();
            }
            else if (entry.Item.IsCloudOnly && shown.Kind != "dir")
            {
                if (!await BringAsync(shown, entry)) return;
                entry.Item.IsCloudOnly = false;
                _list.Refresh(entry);
            }
        }
        string path = shown.Path;
        var (isThere, isFolder, isText) = await Task.Run(() => (File.Exists(SafeCopy.Long(path)) || Directory.Exists(path), Directory.Exists(path), IsText(path, false)));
        if (shown.IsClosed) return;
        if (!isThere) ShowMissing(shown);
        else if (isFolder) await ShowFolderAsync(shown);
        else if (isText)
        {
            shown.Kind = "text";
            ShowText(path, false);
        }
        else if (shown.Kind is "audio" or "video") Play(shown, entry);
        else await ShowFileAsync(shown, entry);
    }

    // ── Photos ──

    private int LargestWidth => (int)(SystemParameters.PrimaryScreenWidth * VisualTreeHelper.GetDpi(this).DpiScaleX);

    private async Task<bool> ShowPhotoAsync(Shown shown, AlbumEntry? entry)
    {
        string path = shown.Path;
        int id = entry?.Id ?? 0, width = LargestWidth;
        if (!_ready.TryGetValue(id, out var ready))
        {
            var whole = default(System.Windows.Size);
            if (await Task.Run(() => Pictures.Read(path, width, out whole)) is not { } read) return false;
            ready = (read, whole);
        }
        if (shown.IsClosed) return true;
        Keep(id, ready);
        var picture = shown.Picture = new PhotoView(ready.Picture, ready.Whole);
        AutomationProperties.SetName(picture, Album.NameOf(path));
        picture.NeedsMore += async () =>
        {
            var all = await Task.Run(() => Pictures.Read(shown.Path, int.MaxValue, out _));
            if (all != null && !shown.IsClosed) picture.Sharpen(all);
        };
        picture.ContextMenu = MakeMenu(isAtPicture: true);
        Fill(shown, picture);
        // The field for a name may have been opened while the picture was being read
        if (!_list.IsKeyboardFocusWithin && !_bar.Field.IsOpen) picture.Focus();
        return true;
    }

    private void Keep(int id, (BitmapSource, System.Windows.Size) picture)
    {
        if (id == 0) return;
        var near = new[] { _album!.Now - 1, _album.Now, _album.Now + 1 }.Where(n => n >= 0 && n < _album.Count).Select(n => _album.Entries[n].Id).ToList();
        foreach (int far in _ready.Keys.Where(k => !near.Contains(k)).ToList()) _ready.Remove(far);
        if (near.Contains(id)) _ready[id] = picture;
    }

    /// <summary>Reads the photos beside this one while it is looked at.</summary>
    private async Task PrepareOthersAsync(Shown shown)
    {
        await Task.Delay(250);
        foreach (bool forward in new[] { true, false })
        {
            if (shown.IsClosed || !_isNear || _album?.Beside(forward) is not { } n) continue;
            var next = _album.Entries[n];
            if (next.IsGone || next.IsAway || next.Item.IsCloudOnly || next.Item.FileKind != "img" || next.Item.SizeBytes > LargestAhead || _ready.ContainsKey(next.Id)) continue;
            string path = next.Path;
            int width = LargestWidth;
            var whole = default(System.Windows.Size);
            if (await Task.Run(() => Pictures.Read(path, width, out whole)) is { } picture) Keep(next.Id, (picture, whole));
        }
    }

    // ── Films and music ──

    private void Play(Shown shown, AlbumEntry? entry)
    {
        bool isAudio = shown.Kind == "audio";
        var player = _player = new PlayerView(this, shown.Path, isAudio, OpenElsewhere, _deck, Turn);
        player.FullScreenAsked += SetFull;
        player.StateChanged += () =>
        {
            if (player != _player) return;
            if (player.IsFailed) _deck.Child = null;
            else if (_deck.Child == null) player.ShowDeckIn(_deck);
            ShowPlace();
            ShowFull();
        };
        player.Ended += () =>
        {
            if (player == _player && isAudio && PreviewOptions.PlayNext && !_bar.Field.IsOpen) Turn(true);
        };
        if (player.IsFailed) _deck.Child = null;
        Fill(shown, player);
        ShowPlace();
        ShowFull();
        if (_isFull && _album is { Count: > 1 }) player.Say($"{Album.NameOf(shown.Path)}   {T("{0} of {1}", _album.Now + 1, _album.Count)}");
        _ = ReadFactsAsync(shown, entry);
    }

    private async Task ReadFactsAsync(Shown shown, AlbumEntry? entry)
    {
        string path = shown.Path, kind = shown.Kind;
        string? folder = entry?.IsAway == true ? DirectoryReader.ParentOf(entry.Path) : null;
        BitmapSource? cover = null;
        var facts = await Task.Run(() =>
        {
            var read = FileFacts.Read(path, kind, folder, shown.Book);
            if (kind == "audio") cover = ShellFile.Frame(path, 300, out _, out _);
            return read;
        });
        if (shown.IsClosed) return;
        (shown.Facts, shown.Cover) = (facts, cover);
        ShowFacts(shown);
    }

    // ── Other files ──

    private async Task ShowFileAsync(Shown shown, AlbumEntry? entry)
    {
        string path = shown.Path, kind = shown.Kind;
        if (kind == "img")
        {
            bool isShown = await ShowPhotoAsync(shown, entry);
            if (shown.IsClosed) return;
            await ReadFactsAsync(shown, entry);
            if (isShown) { await PrepareOthersAsync(shown); return; }
            var missing = await Task.Run(() => Codecs.MissingFor(path));
            if (shown.IsClosed) return;
            if (missing.Count > 0) Fill(shown, Codecs.Explain(this, path, missing, OpenElsewhere, async () => await ShowFileAsync(shown, entry)));
            else ShowNothing(shown, T(shown.Kind == "img" ? "The file may be damaged, or it may need another program." : "There is no preview for this kind of file."));
            return;
        }
        if (shown.IsRead) { await ReadAsync(shown, entry); return; }

        var file = new FileInfo(SafeCopy.Long(path));
        _bar.Line = string.Join("   •   ", FileEntryItem.FormatBytes(file.Length), file.LastWriteTime.ToString("g"));
        if (!shown.IsClosed && IsRichText(path) && await ReadRichText(path) is { } page)
        {
            if (shown.IsClosed) return;
            Fill(shown, page);
            page.Focus();
            return;
        }
        if (!shown.IsClosed) ShowNothing(shown, T("There is no preview for this kind of file."));
    }

    // ── Books and PDF ──

    private async Task ReadAsync(Shown shown, AlbumEntry? entry)
    {
        string path = shown.Path, why = T("The file may be damaged, or it may need another program.");
        PageSource? source = null;
        var (look, paper, remembers, isOpenBook, closing) = (ReadingOptions.Look, ReadingOptions.Paper, ReadingOptions.RemembersPlaces, ReadingOptions.IsOpenBook, shown.Closing.Token);
        try
        {
            source = await Task.Run<PageSource?>(() =>
            {
                if (shown.Kind == "book") return BookSource.Open(path, look, paper, remembers, isOpenBook, closing);
                if (PdfFile.Open(path, out bool needsPassword) is { } pdf) return new PdfSource(pdf, path, new FileInfo(SafeCopy.Long(path)).Length);
                if (needsPassword) why = T("“{0}” is protected with a password.", Album.NameOf(path));
                return null;
            });
        }
        catch (OperationCanceledException) { return; }
        catch (Exception ex) when (ex is BookException or System.Runtime.InteropServices.COMException)
        {
            ProblemLog.Error("preview", ex, path);
            if (ex is BookException) why = ex.Message;
        }
        if (shown.IsClosed) { source?.Dispose(); return; }
        if (source == null) { ShowNothing(shown, why); await ReadFactsAsync(shown, entry); return; }

        shown.Book = (source.Title, source.Authors, source.IsLocked || source.Plan.IsPart ? 0 : source.Plan.Count);
        if (source.IsLocked)
        {
            closing.Register(source.Dispose);
            var about = await LockedBook.ShowAsync(this, (BookSource)source, OpenElsewhere);
            if (shown.IsClosed) return;
            Fill(shown, Center(about));
            ShowPlace();
        }
        else
        {
            var reader = _reader = new ReaderView(this, source, Album.NameOf(path)) { FillMenu = FillBookMenu };
            _makesWay = reader.IsOpenBook;
            reader.WayAsked += isOpen =>
            {
                _makesWay = isOpen;
                ShowSide();
            };
            reader.ListAsked += ToggleList;
            reader.OpenAsked += OpenElsewhere;
            reader.Counted += pages =>
            {
                if (shown.Book.Pages == pages) return;
                shown.Book.Pages = pages;
                _ = ReadFactsAsync(shown, entry);
            };
            Fill(shown, reader);
            ShowFull();
            // The list goes on with its own keys, and the field for a name may have been opened meanwhile
            if (!_list.IsKeyboardFocusWithin && !_bar.Field.IsOpen)
            {
                reader.FocusPages();
                reader.SearchOpened += () => reader.Replay(_early);
                reader.Replay(_early);
            }
            else _early.Clear();
        }
        await ReadFactsAsync(shown, entry);
    }

    // ── Nothing to show ──

    /// <summary>The icon of the file, its name, and why there is nothing else.</summary>
    private StackPanel About(Shown shown, string why)
    {
        _deck.Child = null;
        ShowPlace();
        var about = new StackPanel();
        about.Children.Add(new Image { Source = new DrawingImage(FileIcons.Get(shown.Kind, isPlain: shown.Kind == "book")), Width = 96, Height = 96, Margin = new Thickness(0, 0, 0, 16) });
        var name = Ui.Text(Album.NameOf(shown.Path), size: 16, bold: true);
        var note = Ui.Note(why);
        name.TextAlignment = note.TextAlignment = TextAlignment.Center;
        note.Margin = new Thickness(0, 6, 0, 0);
        about.Children.Add(name);
        about.Children.Add(note);
        Fill(shown, Center(about));
        shown.IsOpen = false;
        return about;
    }

    private void ShowNothing(Shown shown, string why) => About(shown, why);

    private void ShowMissing(Shown shown)
    {
        shown.IsMissing = true;
        ShowNothing(shown, T("This file is no longer here."));
    }

    /// <summary>In the cloud or on a server, where going past a file must not bring all of it here.</summary>
    private void ShowFar(Shown shown, AlbumEntry entry)
    {
        var about = About(shown, entry.Item.IsCloudOnly ? $"{entry.Item.SizeDisplay}   •   {T("This file is only in the cloud. Open it to download it.")}" : entry.Item.SizeDisplay);
        _bar.Line = $"{entry.Item.SizeDisplay}  •  {entry.Item.ModifiedDisplay}";
        var open = Ui.Button(this, T("Open"), async () => await LoadAsync(shown, entry, isAsked: true), main: true);
        (open.HorizontalAlignment, open.Margin, open.IsDefault) = (HorizontalAlignment.Center, new Thickness(0, 16, 0, 0), false);
        about.Children.Add(open);
    }

    /// <summary>Downloads a file of the cloud, with a way to stop. Windows does it by itself when the file is read.</summary>
    private async Task<bool> BringAsync(Shown shown, AlbumEntry entry)
    {
        string path = shown.Path;
        long size = Math.Max(1, entry.Item.SizeBytes);
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(shown.Closing.Token);
        var about = About(shown, "");
        var note = (TextBlock)about.Children[2];
        var button = Ui.Button(this, T("Stop|end copying"), stop.Cancel);
        (button.HorizontalAlignment, button.Margin) = (HorizontalAlignment.Center, new Thickness(0, 16, 0, 0));
        about.Children.Add(button);
        var progress = new Progress<long>(done => { if (!shown.IsClosed) note.Text = $"{T("Fetching {0}…", FileEntryItem.FormatBytes(size))}  {Math.Min(100, done * 100 / size)}%"; });
        ((IProgress<long>)progress).Report(0);
        string problem = "";
        await Task.Run(() =>
        {
            try
            {
                using var file = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                var bytes = new byte[1 << 20];
                long done = 0, told = 0;
                for (int read; (read = file.Read(bytes, 0, bytes.Length)) > 0 && !stop.IsCancellationRequested;)
                {
                    done += read;
                    if (done * 100 / size == told) continue;
                    told = done * 100 / size;
                    ((IProgress<long>)progress).Report(done);
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { problem = ex.Message; }
        });
        if (shown.IsClosed) return false;
        if (!stop.IsCancellationRequested && problem.Length == 0) return true;
        ShowFar(shown, entry);
        if (problem.Length > 0) _bar.Say(problem);
        return false;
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
    private async Task ShowFolderAsync(Shown shown)
    {
        const int most = 40;
        string path = shown.Path;
        var closed = shown.Closing.Token;
        var largest = new List<(string Name, long Size, DateTime Modified)>();
        long files = 0, folders = 0, bytes = 0;
        var box = MakeTextBox(T("Calculating…"));
        Fill(shown, box);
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
                    if (largest.Count == most && e.Size <= largest[most - 1].Size) continue;
                    lock (largest)
                    {
                        int at = largest.FindIndex(x => x.Size < e.Size);
                        largest.Insert(at < 0 ? largest.Count : at, (full.Substring(path.Length).TrimStart('\\'), e.Size, e.Modified));
                        if (largest.Count > most) largest.RemoveAt(most);
                    }
                }
            }
        });
        while (await Task.WhenAny(work, Task.Delay(300)) != work && !closed.IsCancellationRequested) box.Text = Report() + "\n" + T("Calculating…");
        if (!closed.IsCancellationRequested) box.Text = Report();
    }
}
