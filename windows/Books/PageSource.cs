using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Brush = System.Windows.Media.Brush;

namespace MarGibFiles.Books;

/// <summary>The pages: how large they are at 100%, where in the text they begin, and the contents.</summary>
internal sealed class PagePlan
{
    public IReadOnlyList<System.Windows.Size> Sizes = Array.Empty<System.Windows.Size>();

    /// <summary>In a file without a text of its own the block is the number of the page.</summary>
    public IReadOnlyList<Place> Places = Array.Empty<Place>();
    public IReadOnlyList<Chapter> Chapters = Array.Empty<Chapter>();

    /// <summary>The other pages are still to come, and the numbers are not right.</summary>
    public bool IsPart;

    public int Count => Sizes.Count;
    public int PageOf(Place place) => BookPages.PageOf(Places, place);

    /// <summary>The chapter in which a page is, or below zero.</summary>
    public int ChapterOf(int page)
    {
        if (page + 1 >= Places.Count) return Chapters.Count - 1;
        int n = Chapters.Count - 1;
        while (n >= 0 && Chapters[n].Place >= Places[page + 1]) n--;
        return n;
    }
}

/// <summary>A page that is ready to be shown: a drawing in units of the page, which is sharp in every size, or a picture with so many points.</summary>
internal sealed class PageSheet
{
    /// <summary>Letters and pictures without the paper, which lies below them.</summary>
    public DrawingGroup? Drawing;
    public Paper? Paper;
    public BitmapSource? Picture;

    /// <summary>For which width in points of the screen it was made; 0 when it is good for all.</summary>
    public int Width;
}

/// <summary>
/// An open book or PDF file. Its pages are drawn in a thread of its own, and the window only shows what is ready. What the
/// thread gives is frozen, so that any thread can show it.
/// </summary>
internal abstract class PageSource : IDisposable
{
    private readonly BlockingCollection<Action> _asks = new();
    private readonly CancellationTokenSource _closing = new();

    /// <summary>Points of the pictures that were drawn since the memory was tidied.</summary>
    private long _drawn;

    public string Title = "", Authors = "", Key = "";

    /// <summary>A text whose letters can have another size and look.</summary>
    public virtual bool IsBook => false;

    /// <summary>Quarters to the right. Pictures of pages come as they are in the file, the view turns them.</summary>
    public virtual int Turned => 0;
    public virtual bool HasText => false;
    public bool IsFixed, IsLocked;
    public PagePlan Plan { get; protected set; } = new();
    protected CancellationToken Closing => _closing.Token;

    protected PageSource()
    {
        var thread = new Thread(Serve) { IsBackground = true, Name = "Pages" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
    }

    private void Serve()
    {
        foreach (var ask in _asks.GetConsumingEnumerable()) ask();
        Leave();
        // Whatever draws in a thread gets a hidden window there
        Dispatcher.FromThread(Thread.CurrentThread)?.InvokeShutdown();
        // By then the window is gone and nothing holds the pictures
        Thread.Sleep(1000);
        GC.Collect();
    }

    /// <summary>.NET does not see how large pictures are. Without this, pages that nobody sees any more would fill a gigabyte.</summary>
    protected void Count(BitmapSource? picture)
    {
        const long most = 60_000_000;
        if (picture == null || (_drawn += (long)picture.PixelWidth * picture.PixelHeight) < most) return;
        _drawn = 0;
        GC.Collect(2, GCCollectionMode.Forced, blocking: false);
    }

    /// <summary>The last thing in the thread of the pages.</summary>
    protected virtual void Leave() { }

    /// <summary>The first page of a file, for lists. It reads the disk.</summary>
    public static BitmapSource? Cover(string path, int width)
    {
        int height = (int)(width * PageSize.Height / PageSize.Width);
        try
        {
            if (path.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase))
            {
                using var pdf = Services.PdfFile.Open(path);
                return pdf?.Draw(0, width);
            }
            var book = BookReader.Cover(path, default);
            if (book.Cover != null && Services.Pictures.Read(book.Cover, width, height) is { } picture) return picture;
            using var source = BookSource.Bare(path, book);
            return source.PictureAsync(0, width, height, "", System.Windows.Media.Brushes.Transparent, default).GetAwaiter().GetResult();
        }
        catch (Exception ex) when (ex is BookException or System.IO.IOException or UnauthorizedAccessException or OperationCanceledException or System.Runtime.InteropServices.COMException or ArgumentException) { return null; }
    }

    public void Dispose()
    {
        if (_closing.IsCancellationRequested) return;
        _closing.Cancel();
        _asks.CompleteAdding();
    }

    /// <summary>Does something in the thread of the pages. Nobody waits any more for a page that has left the screen.</summary>
    protected Task<T> Ask<T>(Func<T> work, CancellationToken cancel = default)
    {
        var result = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        void Run()
        {
            if (cancel.IsCancellationRequested || Closing.IsCancellationRequested) { result.TrySetCanceled(); return; }
            try { result.TrySetResult(work()); }
            catch (OperationCanceledException) { result.TrySetCanceled(); }
            catch (Exception ex) { result.TrySetException(ex); }
        }
        try { _asks.Add(Run); }
        catch (InvalidOperationException) { result.TrySetCanceled(); }
        return result.Task;
    }

    /// <summary>How many rows of points a page has. The view and the picture count them in the same way: one more or less would blur the page.</summary>
    public static int RowsOf(System.Windows.Size size, double width) => Math.Max(1, (int)Math.Ceiling(width * size.Height / size.Width - 0.01));

    /// <summary>A page for a width in points of the screen.</summary>
    public abstract Task<PageSheet> SheetAsync(int page, int width, CancellationToken cancel);

    public virtual Task<PageText> TextAsync(int page, CancellationToken cancel = default) => Task.FromResult(new PageText());

    /// <summary>A page as points, for the graphics card, with something marked on it.</summary>
    public async Task<BitmapSource> PictureAsync(int page, int width, int height, string words, Brush mark, CancellationToken cancel)
    {
        var sheet = await SheetAsync(page, width, cancel).ConfigureAwait(false);
        var text = words.Length > 0 ? await TextAsync(page, cancel).ConfigureAwait(false) : null;
        return await Ask<BitmapSource>(() =>
        {
            var visual = new DrawingVisual();
            RenderOptions.SetBitmapScalingMode(visual, BitmapScalingMode.HighQuality);
            TextOptions.SetTextRenderingMode(visual, TextRenderingMode.Grayscale);
            using (var to = visual.RenderOpen())
            {
                sheet.Paper?.DrawBack(to, new Rect(0, 0, width, height), 1);
                to.PushTransform(new ScaleTransform(width / PageSize.Width, height / PageSize.Height));
                to.DrawDrawing(sheet.Drawing);
                if (text != null) foreach (int at in text.Find(words)) foreach (var band in text.Bands(at, at + words.Length)) to.DrawRectangle(mark, null, band);
                to.Pop();
            }
            var picture = new RenderTargetBitmap(width, height, 96, 96, PixelFormats.Pbgra32);
            picture.Render(visual);
            picture.Freeze();
            Count(picture);
            return picture;
        }, cancel).ConfigureAwait(false);
    }
}

/// <summary>A PDF file. Windows draws its pages, but gives neither their text nor their links.</summary>
internal sealed class PdfSource : PageSource
{
    private readonly Services.PdfFile _file;
    private readonly List<System.Windows.Size> _sizes = new();
    private int _turned;

    public override int Turned => _turned;

    public PdfSource(Services.PdfFile file, string path, long length)
    {
        _file = file;
        Key = BookPlaces.KeyOf(new Book { Title = System.IO.Path.GetFileName(path) }, length);
        // The first pages say nearly always what the others are like. These come a moment later
        ReadSizes(24);
        Plan = Make();
    }

    private void ReadSizes(int most)
    {
        while (_sizes.Count < Math.Min(most, _file.PageCount) && !Closing.IsCancellationRequested) _sizes.Add(_file.SizeOf(_sizes.Count));
    }

    public bool IsWhole => _sizes.Count == _file.PageCount;

    private PagePlan Make()
    {
        var usual = _sizes.GroupBy(s => s).OrderByDescending(g => g.Count()).First().Key;
        var sizes = Enumerable.Range(0, _file.PageCount).Select(n => n < _sizes.Count ? _sizes[n] : usual);
        return new PagePlan { Sizes = (Turned % 2 == 0 ? sizes : sizes.Select(s => new System.Windows.Size(s.Height, s.Width))).ToList(), Places = Enumerable.Range(0, _file.PageCount).Select(n => new Place(n, 0)).ToList() };
    }

    public Task<PagePlan> ReadAllAsync() => Ask(() =>
    {
        ReadSizes(int.MaxValue);
        return Plan = Make();
    });

    public Task<PagePlan> TurnAsync(int by) => Ask(() =>
    {
        _turned = ((_turned + by) % 4 + 4) % 4;
        return Plan = Make();
    });

    public override Task<PageSheet> SheetAsync(int page, int width, CancellationToken cancel) => Ask(() =>
    {
        var size = Plan.Sizes[page];
        int height = RowsOf(size, width);
        var picture = Turned % 2 == 0 ? _file.Draw(page, width, height) : _file.Draw(page, height, width);
        Count(picture);
        return new PageSheet { Picture = picture, Width = width };
    }, cancel);

    protected override void Leave() => _file.Dispose();
}

/// <summary>A book: EPUB, MOBI or AZW3.</summary>
internal sealed class BookSource : PageSource
{
    private readonly string _path;
    private readonly Book _book;
    private readonly PagePainter _painter;
    private readonly Press _press;
    private CancellationTokenSource _laying = new();
    private BookPages _pages;
    private Paper _paper;

    public override bool IsBook => true;
    public override bool HasText => true;

    private static Press NewPress(Book book) => new(book.Language, name => Services.LocalizationService.ReadPacked($"hyphens-{name}.txt") ?? "");

    /// <summary>
    /// Reads a book, in the background. Of a long one only the pages that are seen first are ready; <see cref="DressAsync"/>
    /// gives all of them. With <paramref name="isWhole"/> it waits for all, because an open book has to know what is left and right.
    /// </summary>
    public static BookSource Open(string path, PageLook look, Paper paper, bool remembers, bool isOpenBook, CancellationToken cancel)
    {
        var book = BookReader.Read(path, cancel);
        string key = BookPlaces.KeyOf(book, new System.IO.FileInfo(Services.SafeCopy.Long(path)).Length);
        var place = remembers ? BookPlaces.Get(key).Place : null;
        var all = (0, book.Blocks.Count);
        var pages = BookPages.Make(book, look, isOpenBook && place != null ? all : BookPages.Around(book, place ?? default), () => NewPress(book), cancel);
        return new BookSource(path, book, pages, paper) { Title = book.Title, Authors = book.Authors, IsFixed = book.IsFixed, IsLocked = book.IsLocked, Key = key };
    }

    /// <summary>Only the cover.</summary>
    public static BookSource Bare(string path, Book book) => new(path, book, BookPages.Make(book, new PageLook(18, 0, false), (0, book.Blocks.Count), () => NewPress(book), default), Paper.White);

    private BookSource(string path, Book book, BookPages pages, Paper paper)
    {
        (_path, _book, _pages, _paper, _press) = (path, book, pages, paper, NewPress(book));
        _painter = new PagePainter(path, book, _press, Closing);
        Plan = Make(pages);
    }

    private PagePlan Make(BookPages pages) => new()
    {
        Sizes = Enumerable.Repeat(new System.Windows.Size(PageSize.Width, PageSize.Height), pages.Pages.Count).ToList(), Places = pages.Pages.Select(p => p.Place).ToList(),
        Chapters = _book.Chapters, IsPart = pages.Part != null
    };

    /// <summary>The same book in another look. Null when the look was changed again meanwhile.</summary>
    public async Task<PagePlan?> DressAsync(PageLook look, Paper paper)
    {
        _laying.Cancel();
        var laying = _laying = CancellationTokenSource.CreateLinkedTokenSource(Closing);
        var pages = _pages;
        if (!pages.Look.Equals(look) || pages.Part != null)
        {
            try { pages = await Task.Run(() => BookPages.Make(_book, look, (0, _book.Blocks.Count), () => NewPress(_book), laying.Token)); }
            catch (OperationCanceledException) { return null; }
        }
        if (laying.IsCancellationRequested) return null;
        (_pages, _paper) = (pages, paper);
        return Plan = Make(pages);
    }

    public override Task<PageSheet> SheetAsync(int page, int width, CancellationToken cancel)
    {
        var (pages, paper) = (_pages, _paper);
        return Ask(() => new PageSheet { Drawing = _painter.Draw(pages, page, width, paper, out bool hasPictures), Paper = paper, Width = hasPictures ? width : 0 }, cancel);
    }

    public override Task<PageText> TextAsync(int page, CancellationToken cancel = default)
    {
        var pages = _pages;
        return Ask(() => _painter.Text(pages, page), cancel);
    }

    /// <summary>The text at a place, for a note that is shown without going there.</summary>
    public string Note(Place place)
    {
        const int longest = 900;
        if (place.Block >= _book.Blocks.Count) return "";
        string Words(int n) => _book.Blocks[n].Text.Replace(Block.Object.ToString(), "").Trim();
        string text = place.Offset < _book.Blocks[place.Block].Text.Length ? _book.Blocks[place.Block].Text.Substring(place.Offset).Replace(Block.Object.ToString(), "").Trim() : "";
        // Only the number of the note, and its words come after it
        if (text.Length < 6 && place.Block + 1 < _book.Blocks.Count) text = $"{text} {Words(place.Block + 1)}".Trim();
        return text.Length > longest ? text.Substring(0, longest) + "…" : text;
    }

    /// <summary>Looks for the words in the whole book. Pages are drawn meanwhile.</summary>
    public IEnumerable<List<BookHit>> Find(string words, CancellationToken cancel)
    {
        const int part = 400;
        for (int from = 0; from < _book.Blocks.Count; from += part)
        {
            var hits = new List<BookHit>();
            for (int n = from; n < Math.Min(from + part, _book.Blocks.Count) && !cancel.IsCancellationRequested; n++) BookSearch.Search(_book.Blocks[n].Text, n, words, hits);
            if (hits.Count > 0) yield return hits;
        }
    }

    protected override void Leave() => _press.Dispose();
}
