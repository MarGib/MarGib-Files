using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using MarGibFiles.Services;
using Brush = System.Windows.Media.Brush;
using Point = System.Windows.Point;

namespace MarGibFiles.Books;

/// <summary>
/// Draws pages as drawings, not as pictures: letters stay letters, so a page is sharp in every size, and changing the size of
/// the page costs nothing. Everything here is made in the thread of the book and then frozen.
/// </summary>
internal sealed class PagePainter
{
    /// <summary>Pictures of the last pages that are kept.</summary>
    private const int MostPictures = 12;

    private readonly string _path;
    private readonly Press _press;
    private readonly System.Threading.CancellationToken _cancel;
    private readonly List<(int Number, int Width, BitmapSource? Picture)> _shelf = new();
    public readonly Book Book;
    public PagePainter(string path, Book book, Press press, System.Threading.CancellationToken cancel) => (_path, Book, _press, _cancel) = (path, book, press, cancel);

    /// <param name="width">How many points of the screen the page takes. Only its pictures need to know.</param>
    /// <param name="hasPictures">Another size needs another drawing.</param>
    public DrawingGroup Draw(BookPages pages, int number, int width, Paper paper, out bool hasPictures)
    {
        var drawing = new DrawingGroup();
        hasPictures = false;
        if (number >= pages.Pages.Count) return drawing;
        var page = pages.Pages[number];
        var pictures = new HashSet<int>(page.Pieces.SelectMany(p => p.Kind == PieceKind.Picture ? new[] { p.Number } : p.Kind == PieceKind.Lines ? Book.Blocks[p.Block].Pictures : Array.Empty<int>()));
        hasPictures = pictures.Count > 0 || number == 0;
        if (pictures.Count > 0) Fetch(pictures, width);
        using var to = drawing.Open();
        // The paper itself lies below. This only gives the drawing the size of the page
        to.DrawRectangle(System.Windows.Media.Brushes.Transparent, null, new Rect(0, 0, PageSize.Width, PageSize.Height));
        if (number == 0) DrawCover(to, width, pages.Look);
        foreach (var piece in page.Pieces) DrawPiece(to, pages.Look, piece, paper);
        // The numbers are known only from the beginning of the book on
        if (number > 0 && pages.Part is null or 0)
            foreach (var (text, y) in new[] { (TitleOf(pages, number).Replace('\n', ' '), 0.036), ((number + 1).ToString(CultureInfo.InvariantCulture), 0.95) })
            {
                var line = _press.Line(text, pages.Look, 12.5, PageSize.Width * 0.7, paper.Dim);
                Stand(to, y * PageSize.Height + line.Baseline, () => to.DrawText(line, new Point(PageSize.Width * 0.15, y * PageSize.Height)));
            }
        to.Close();
        drawing.Freeze();
        return drawing;
    }

    /// <summary>Letters stand on a whole row of points of the screen. Between two rows their thin parts would get lost, and lines of the same text would differ.</summary>
    private static void Stand(DrawingContext to, double y, Action draw)
    {
        var guide = new GuidelineSet(null, new[] { y });
        guide.Freeze();
        to.PushGuidelineSet(guide);
        draw();
        to.Pop();
    }

    private PageForm FormOf(PageLook look, int block) => new(look, Book.Blocks[block], block > 0 ? Book.Blocks[block - 1] : null);

    private void DrawPiece(DrawingContext to, PageLook look, Piece piece, Paper paper)
    {
        var area = new Rect(piece.X, piece.Y, piece.Width, piece.Height);
        switch (piece.Kind)
        {
            case PieceKind.Back: to.DrawRoundedRectangle(paper.Faint, null, area, 5, 5); break;
            case PieceKind.Rule: to.DrawRectangle(paper.Line, null, new Rect(piece.X, piece.Y - 0.5, piece.Width, 1)); break;
            case PieceKind.Picture:
                if (Shown(piece.Number) is { } picture) { to.DrawImage(picture, area); break; }
                // Its words stand where the picture cannot be shown
                to.DrawRoundedRectangle(paper.Faint, null, area, 5, 5);
                string words = Book.Blocks[piece.Block].Text.Trim(Block.Object, ' ', '\n');
                if (words.Length == 0 || area.Width < 30) break;
                var note = _press.Line(words, look, 13, area.Width - 16, paper.Dim);
                (note.MaxLineCount, note.MaxTextHeight, note.TextAlignment) = (int.MaxValue, Math.Max(1, area.Height - 8), TextAlignment.Left);
                to.DrawText(note, new Point(area.X + 8, area.Y + 8));
                break;
            case PieceKind.Sign:
                var block = Book.Blocks[piece.Block];
                var own = FormOf(look, piece.Block);
                var sign = new Block { Text = block.Number > 0 ? $"{block.Number}." : block.Level % 2 == 1 ? "•" : "◦" };
                using (var line = _press.Text(Book, sign, look, new PageForm(look, sign, null), paper).Line(0, PageSize.Width))
                    Stand(to, piece.Y + _press.Base(look, own).Base, () => line.Draw(to, new Point(piece.X - line.Width, piece.Y + _press.Base(look, own).Base - line.Baseline), System.Windows.Media.TextFormatting.InvertAxes.None));
                break;
            case PieceKind.Lines:
                var form = FormOf(look, piece.Block);
                double stand = _press.Base(look, form).Base, top = piece.Y;
                var text = _press.Text(Book, Book.Blocks[piece.Block], look, form, paper, (on, number, place) => { if (Shown(number) is { } small) on.DrawImage(small, place); });
                foreach (var row in piece.Rows)
                {
                    using var line = text.Line(row.Start, piece.Width);
                    double y = top + row.Height - form.Step + stand;
                    Stand(to, y, () => line.Draw(to, new Point(piece.X, y - line.Baseline), System.Windows.Media.TextFormatting.InvertAxes.None));
                    top += row.Height;
                }
                break;
        }
    }

    /// <summary>Above the text: the book on the left pages, its chapter on the right ones, and nothing above a chapter that begins.</summary>
    private string TitleOf(BookPages pages, int number)
    {
        var place = pages.Pages[number].Place;
        bool begins = place.Offset == 0 && place.Block < Book.Blocks.Count && Book.Blocks[place.Block].Kind == BlockKind.Heading;
        if (number % 2 == 1) return Book.Title;
        if (begins) return "";
        var next = number + 1 < pages.Pages.Count ? pages.Pages[number + 1].Place : new Place(int.MaxValue, 0);
        return Book.Chapters.LastOrDefault(c => c.Level == 1 && c.Place < next)?.Title ?? "";
    }

    // ── Pictures ──

    private BitmapSource? Shown(int number) => _shelf.Find(p => p.Number == number).Picture;

    /// <summary>Pictures are read no larger than they are shown, so a larger page needs them again.</summary>
    private void Fetch(HashSet<int> numbers, int width)
    {
        var missing = numbers.Where(n => !_shelf.Exists(p => p.Number == n && p.Width >= width)).OrderBy(n => n).ToList();
        if (missing.Count == 0) return;
        Dictionary<int, byte[]> found;
        try { found = BookReader.Pictures(_path, missing, _cancel); }
        catch (IOException ex) { ProblemLog.Error("book", ex); found = new(); }
        foreach (int number in missing)
        {
            _shelf.RemoveAll(p => p.Number == number);
            _shelf.Add((number, width, found.TryGetValue(number, out var content) ? Pictures.Read(content, width, (int)(width * PageSize.Height / PageSize.Width)) : null));
        }
        while (_shelf.Count > Math.Max(MostPictures, numbers.Count)) _shelf.RemoveAt(0);
    }

    /// <summary>The first page: the cover, or the title and the authors when the book has none.</summary>
    private void DrawCover(DrawingContext to, int width, PageLook look)
    {
        var whole = new Rect(0, 0, PageSize.Width, PageSize.Height);
        if (Book.Cover is { } cover && Pictures.Read(cover, width, (int)(width * PageSize.Height / PageSize.Width)) is { } picture)
        {
            double by = Math.Min(whole.Width / picture.PixelWidth, whole.Height / picture.PixelHeight), wide = picture.PixelWidth * by, high = picture.PixelHeight * by;
            to.DrawImage(picture, new Rect((whole.Width - wide) / 2, (whole.Height - high) / 2, wide, high));
            return;
        }
        to.DrawRectangle(Paper.Binding, null, whole);
        to.DrawRectangle(Paper.BindingEdge, null, new Rect(0, 0, 16, whole.Height));
        double y = whole.Height * 0.26;
        foreach (var (text, size, isTitle) in new[] { (Book.Title, Book.Title.Length > 60 ? 30 : 42, true), (Book.Authors, 21, false) })
        {
            var line = _press.Line(text, new PageLook(size, 0, false), size, whole.Width - 130, Paper.BindingText);
            (line.MaxLineCount, line.MaxTextHeight) = (int.MaxValue, whole.Height * 0.45);
            if (isTitle) line.SetFontWeight(FontWeights.Bold);
            to.DrawText(line, new Point(73, y));
            y += line.Height + 34;
        }
    }

    // ── Text ──

    /// <summary>The text of a page, with the place of each letter.</summary>
    public PageText Text(BookPages pages, int number)
    {
        var all = new PageText();
        if (number >= pages.Pages.Count) return all;
        foreach (var piece in pages.Pages[number].Pieces.Where(p => p.Kind == PieceKind.Lines))
        {
            var block = Book.Blocks[piece.Block];
            var form = FormOf(pages.Look, piece.Block);
            var text = _press.Text(Book, block, pages.Look, form);
            var (_, over, height) = _press.Base(pages.Look, form);
            double top = piece.Y;
            int next = text.Back(piece.Rows[0].Start), before = -1;
            all.Begin(new Place(piece.Block, next));
            foreach (var row in piece.Rows)
            {
                using var line = text.Line(row.Start, piece.Width);
                double y = top + row.Height - form.Step + over;
                top += row.Height;
                for (int at = row.Start, end = Math.Min(row.Start + line.Length, text.Length); at < end; at++)
                {
                    if (text.IsAdded(at)) continue;
                    var bounds = block.Text[next] == '\n' ? null : line.GetTextBounds(at, 1);
                    var place = bounds is { Count: > 0 } ? new Rect(piece.X + bounds[0].Rectangle.X, y, Math.Max(0, bounds[0].Rectangle.Width), height) : default;
                    all.Add(block.Text[next], place);
                    int run = block.RunAt(next++);
                    bool isLink = run >= 0 && !block.Runs[run].IsPicture && block.Runs[run].Number > 0 && block.Runs[run].Number <= Book.Links.Count;
                    if (isLink && place.Width > 0) all.AddLink(place, Book.Links[block.Runs[run].Number - 1], before == block.Runs[run].Number);
                    before = isLink ? block.Runs[run].Number : -1;
                }
            }
            if (!piece.IsLast) continue;
            bool isBeside = block.Kind == BlockKind.Cell && piece.Block + 1 < Book.Blocks.Count && Book.Blocks[piece.Block + 1] is { Kind: BlockKind.Cell } beside && !beside.Has(BlockFacts.RowStart);
            all.Add(isBeside ? '\t' : '\n', default);
        }
        return all;
    }
}
