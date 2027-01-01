using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;

namespace MarGibFiles.Books;

/// <summary>A line of a block: where its text starts, and its height.</summary>
internal readonly struct TextRow
{
    public readonly int Start;
    public readonly float Height;
    public TextRow(int start, double height) => (Start, Height) = (start, (float)height);
}

internal enum PieceKind : byte { Lines, Back, Rule, Picture, Sign }

/// <summary>Something on a page. Places and sizes are in its units.</summary>
internal sealed class Piece
{
    public PieceKind Kind;
    public double X, Y, Width, Height;
    public int Block;

    /// <summary>Of a picture.</summary>
    public int Number;
    public TextRow[] Rows = Array.Empty<TextRow>();

    /// <summary>The block ends with these lines.</summary>
    public bool IsLast;
}

internal sealed class BookPage
{
    public Place Place;
    public readonly List<Piece> Pieces = new();
}

/// <summary>
/// A book on pages. Windows breaks each block into lines: that is nearly all of the work and every block is on its own, so
/// several threads share it. Then the lines are put on pages one after another.
/// </summary>
internal sealed class BookPages
{
    public readonly PageLook Look;

    /// <summary>The first block, when these pages are only a part of the book.</summary>
    public readonly int? Part;
    public readonly List<BookPage> Pages;
    private BookPages(PageLook look, int? part, List<BookPage> pages) => (Look, Part, Pages) = (look, part, pages);

    /// <summary>
    /// The blocks around a place, which can be laid out at once: from the page break before it, as the pages look the same
    /// then. All of them when that would be most of the book.
    /// </summary>
    public static (int From, int To) Around(Book book, Place place)
    {
        const int enough = 15_000, worth = 150_000;
        var blocks = book.Blocks;
        int at = Math.Min(place.Block, blocks.Count), from = at;
        while (from > 0 && (from == blocks.Count || !blocks[from].Has(BlockFacts.NewPage))) from--;
        int end = at;
        for (int seen = 0; end < blocks.Count && seen < enough; end++) seen += blocks[end].Text.Length;
        int Letters(int a, int b) { int sum = 0; for (int n = a; n < b; n++) sum += blocks[n].Text.Length; return sum; }
        return Letters(from, end) < worth / 3 && Letters(0, blocks.Count) > worth ? (from, end) : (0, blocks.Count);
    }

    /// <summary>The cover and the pages of some blocks. Without the other ones their numbers are not right.</summary>
    public static BookPages Make(Book book, PageLook look, (int From, int To) blocks, Func<Press> press, CancellationToken cancel)
    {
        var laid = LayAll(book, look, blocks, press, cancel);
        using var own = press();
        var maker = new PageMaker(book, look, laid, blocks.From, own);
        maker.Run(blocks.From, blocks.To);
        return new BookPages(look, blocks.To - blocks.From < book.Blocks.Count ? blocks.From : null, maker.Pages);
    }

    /// <summary>The page on which a place is, from 0. The cover and the first page of the text have the same place, and the text is meant.</summary>
    public static int PageOf(IReadOnlyList<Place> pages, Place place)
    {
        int low = 0, high = pages.Count;
        while (low < high)
        {
            int middle = (low + high) / 2;
            if (pages[middle] <= place) low = middle + 1; else high = middle;
        }
        return Math.Max(0, low - 1);
    }

    /// <summary>The lines of one block, or the natural width of a cell.</summary>
    internal struct Laid
    {
        public TextRow[] Rows;
        public double Width;
    }

    private static Laid[] LayAll(Book book, PageLook look, (int From, int To) blocks, Func<Press> press, CancellationToken cancel)
    {
        const int part = 32;
        var laid = new Laid[blocks.To - blocks.From];
        long letters = 0;
        for (int n = blocks.From; n < blocks.To; n++) letters += book.Blocks[n].Text.Length;
        int next = blocks.From;
        void Work()
        {
            using var own = press();
            for (int from; (from = Interlocked.Add(ref next, part) - part) < blocks.To && !cancel.IsCancellationRequested;)
                for (int n = from; n < Math.Min(from + part, blocks.To); n++) laid[n - blocks.From] = Lay(own, book, look, n);
        }
        // One thread is left for the window, and a short book does not need several
        int threads = (int)Math.Min(Math.Max(1, Math.Min(4, Environment.ProcessorCount - 1)), 1 + letters / 60_000);
        var others = Enumerable.Range(1, threads - 1).Select(_ => Task.Run(Work)).ToArray();
        Work();
        Task.WaitAll(others);
        cancel.ThrowIfCancellationRequested();
        return laid;
    }

    private static Laid Lay(Press press, Book book, PageLook look, int n)
    {
        var block = book.Blocks[n];
        if (block.Kind is BlockKind.Picture or BlockKind.Rule) return new Laid { Rows = Array.Empty<TextRow>() };
        var form = new PageForm(look, block, n > 0 ? book.Blocks[n - 1] : null);
        var text = press.Text(book, block, look, form);
        // The width of a column is known only when all its cells are
        return block.Kind == BlockKind.Cell ? new Laid { Rows = Array.Empty<TextRow>(), Width = text.NaturalWidth + 1 } : new Laid { Rows = Rows(text, form, form.Width) };
    }

    public static TextRow[] Rows(BlockText text, PageForm form, double width)
    {
        var rows = new List<TextRow>();
        for (int at = 0; at < text.Length || at == 0;)
        {
            using var line = text.Line(at, width);
            // Letters of another font are often a little higher; only a picture makes room for itself
            rows.Add(new TextRow(at, line.Height > form.Step * 1.3 ? line.Height : form.Step));
            at += Math.Max(1, line.Length);
        }
        return rows.ToArray();
    }
}

/// <summary>Puts lines on pages.</summary>
internal sealed class PageMaker
{
    private const double Free = double.PositiveInfinity;
    public readonly List<BookPage> Pages = new() { new BookPage() };
    private readonly Book _book;
    private readonly List<Block> _blocks;
    private readonly PageLook _look;
    private readonly Press _press;

    /// <summary>From the first block on.</summary>
    private readonly BookPages.Laid[] _laid;
    private readonly int _first;

    /// <summary>Below what is on the page already. Without an end when the next thing needs a new page.</summary>
    private double _y = Free;

    public PageMaker(Book book, PageLook look, BookPages.Laid[] laid, int first, Press press) => (_book, _blocks, _look, _laid, _first, _press) = (book, book.Blocks, look, laid, first, press);

    private PageForm FormOf(int n) => new(_look, _blocks[n], n > 0 ? _blocks[n - 1] : null);
    private TextRow[] RowsOf(int n) => _laid[n - _first].Rows;
    private static double Height(TextRow[] rows, int from, int to)
    {
        double sum = 0;
        for (int n = from; n < to; n++) sum += rows[n].Height;
        return sum;
    }

    public void Run(int from, int to)
    {
        for (int n = from; n < to; n++)
        {
            var block = _blocks[n];
            var form = FormOf(n);
            if (block.Has(BlockFacts.NewPage) && _y > 0) _y = Free;
            switch (block.Kind)
            {
                case BlockKind.Cell:
                    int end = n + 1;
                    while (end < to && _blocks[end].Kind == BlockKind.Cell && !_blocks[end].Has(BlockFacts.TableStart)) end++;
                    Table(n, end);
                    n = end - 1;
                    break;
                case BlockKind.Picture: Picture(n, form); break;
                case BlockKind.Rule:
                    Room(form.Step * 1.6, n);
                    Put(new Piece { Kind = PieceKind.Rule, X = PageSize.Width / 2 - 40, Y = _y + form.Step * 0.8, Width = 80 });
                    _y += form.Step * 1.6;
                    break;
                default: Text(n, form); break;
            }
        }
    }

    /// <summary>Places from the top of the text, not of the page.</summary>
    private void Put(Piece piece)
    {
        piece.Y += PageSize.Top;
        Pages[Pages.Count - 1].Pieces.Add(piece);
    }

    private void NewPage(int block, int offset)
    {
        Pages.Add(new BookPage { Place = new Place(block, offset) });
        _y = 0;
    }

    /// <summary>A new page when this one has no such room.</summary>
    private void Room(double height, int block)
    {
        if (_y > 0 && _y + height > PageSize.TextHeight) NewPage(block, 0);
    }

    /// <summary>The height that the beginning of a block needs: two of its lines, or all of a short one.</summary>
    private double Beginning(int n)
    {
        if (n >= _first + _laid.Length || _blocks[n].Has(BlockFacts.NewPage)) return 0;
        var form = FormOf(n);
        var rows = RowsOf(n);
        double own = Height(rows, 0, rows.Length == 3 ? 3 : Math.Min(2, rows.Length));
        return form.Before + _blocks[n].Kind switch
        {
            BlockKind.Heading => own + form.After + form.Step,
            BlockKind.Picture => Math.Min(PageSize.TextHeight * 0.5, SizeOfPicture(n).Height),
            BlockKind.Cell => form.Step * 2,
            _ => own
        };
    }

    private void Text(int n, PageForm form)
    {
        var block = _blocks[n];
        var rows = RowsOf(n);
        bool isHeading = block.Kind == BlockKind.Heading, isCode = block.Kind == BlockKind.Code;
        // A heading does not stay at the bottom of a page without its text, and its lines stay together
        if (isHeading) Room(Math.Min(PageSize.TextHeight, form.Before + Height(rows, 0, rows.Length) + form.After + Beginning(n + 1)), n);
        double before = form.Before;
        BlockText? text = null;
        for (int from = 0; from < rows.Length;)
        {
            if (_y == Free) NewPage(n, from == 0 ? 0 : (text ??= _press.Text(_book, block, _look, form)).Back(rows[from].Start));
            // A chapter begins a little lower, everything else at the top
            if (_y == 0) before = isHeading && (block.Has(BlockFacts.NewPage) || block.Level == 1) ? PageSize.Height * 0.06 : 0;
            int count = 0;
            double height = before;
            while (from + count < rows.Length && _y + height + rows[from + count].Height <= PageSize.TextHeight + 0.01) height += rows[from + count++].Height;
            int rest = rows.Length - from - count;
            // No line of a paragraph stands alone, neither at the bottom of a page nor at the top of the next one
            if (rest == 1 && count > 1 && !isCode) count--;
            if (from == 0 && count == 1 && rest > 0 && _y > 0) count = 0;
            if (count == 0 && _y == 0) count = 1; // higher than a page
            if (count == 0) { _y = Free; continue; }
            _y += before;
            double own = Height(rows, from, from + count);
            if (isCode) Put(new Piece { Kind = PieceKind.Back, X = PageSize.Side - 6, Y = _y - 5, Width = PageSize.TextWidth + 12, Height = own + 10 });
            if (from == 0 && block.Kind == BlockKind.Item && block.Number >= 0) Put(new Piece { Kind = PieceKind.Sign, Block = n, X = PageSize.Side + form.Left - form.Size * 0.45, Y = _y });
            Put(new Piece { Block = n, Rows = Part(rows, from, from + count), IsLast = from + count == rows.Length, X = PageSize.Side + form.Left, Y = _y, Width = form.Width });
            _y += own;
            from += count;
            before = 0;
            if (from < rows.Length) _y = Free;
        }
        if (_y != Free) _y += form.After;
    }

    private static TextRow[] Part(TextRow[] rows, int from, int to) => from == 0 && to == rows.Length ? rows : rows.Skip(from).Take(to - from).ToArray();

    private (int Number, double Width, double Height) SizeOfPicture(int n)
    {
        if (!(_blocks[n].Pictures.FirstOrDefault() is > 0 and var number) || !_book.Pictures.TryGetValue(number, out var size)) return default;
        double wide = Math.Max(1, size.Width), high = Math.Max(1, size.Height), words = 0;
        // Its words stay with it
        if (HasCaption(n)) words = Height(RowsOf(n + 1), 0, Math.Min(6, RowsOf(n + 1).Length)) + _look.Size;
        double by = Math.Min(1, Math.Min(PageSize.TextWidth / wide, (PageSize.TextHeight - words) / high));
        return (number, wide * by, high * by);
    }

    private bool HasCaption(int n) => n + 1 < _first + _laid.Length && _blocks[n + 1].Kind == BlockKind.Caption;

    private void Picture(int n, PageForm form)
    {
        var (number, width, height) = SizeOfPicture(n);
        if (number == 0) return;
        Room(Math.Min(PageSize.TextHeight, form.Before + height + (HasCaption(n) ? Beginning(n + 1) : 0)), n);
        if (_y == Free) NewPage(n, 0);
        if (_y > 0) _y += form.Before;
        Put(new Piece { Kind = PieceKind.Picture, Block = n, Number = number, X = (PageSize.Width - width) / 2, Y = _y, Width = width, Height = height });
        _y += height + form.After;
    }

    // ── Tables ──

    private sealed class Cell
    {
        public int Block, Column, Done;
        public double X, Width;
        public TextRow[] Rows = Array.Empty<TextRow>();
        public BlockText Text = null!;
    }

    /// <summary>Columns share the width by what is in them. A row goes to the next page as a whole when it fits there.</summary>
    private void Table(int from, int to)
    {
        var rows = new List<List<Cell>>();
        var taken = new List<int>();
        int column = 0;
        for (int n = from; n < to; n++)
        {
            if (n == from || _blocks[n].Has(BlockFacts.RowStart))
            {
                if (n > from) for (int c = 0; c < taken.Count; c++) taken[c] = Math.Max(0, taken[c] - 1);
                rows.Add(new());
                column = 0;
            }
            while (column < taken.Count && taken[column] > 0) column++;
            rows[rows.Count - 1].Add(new Cell { Block = n, Column = column });
            for (int end = column + ColumnsOf(n); column < end; column++)
            {
                if (column == taken.Count) taken.Add(0);
                taken[column] = _blocks[n].Rows;
            }
        }
        var widths = Widths(rows, taken.Count);
        if (_y > 0 && _y != Free) _y += Math.Round(_look.Size * 1.55) * 0.3;
        foreach (var row in rows)
        {
            foreach (var cell in row)
            {
                var form = new PageForm(_look, _blocks[cell.Block], null);
                cell.X = widths.Take(cell.Column).Sum();
                cell.Width = Math.Max(10, widths.Skip(cell.Column).Take(ColumnsOf(cell.Block)).Sum() - 2 * PageSize.CellGap);
                cell.Text = _press.Text(_book, _blocks[cell.Block], _look, form);
                cell.Rows = BookPages.Rows(cell.Text, form, cell.Width);
            }
            Row(row);
        }
        _y += Math.Round(_look.Size * 1.55) * 0.6;
    }

    private int ColumnsOf(int n) => Math.Min((ushort)64, _blocks[n].Columns);

    private void Row(List<Cell> cells)
    {
        const double gap = PageSize.CellGap;
        int first = cells[0].Block;
        double whole = cells.Max(c => Height(c.Rows, 0, c.Rows.Length)) + 2 * gap;
        if (whole <= PageSize.TextHeight) Room(whole, first);
        while (true)
        {
            if (_y == Free || _y + 3 * _look.Size > PageSize.TextHeight) NewPage(first, cells[0] is var c && c.Done < c.Rows.Length ? c.Text.Back(c.Rows[c.Done].Start) : 0);
            double room = PageSize.TextHeight - _y - 2 * gap, highest = 0;
            foreach (var cell in cells)
            {
                int from = cell.Done;
                double own = 0;
                while (cell.Done < cell.Rows.Length && (own + cell.Rows[cell.Done].Height <= room + 0.01 || cell.Done == from && _y == 0)) own += cell.Rows[cell.Done++].Height;
                if (cell.Done > from) Put(new Piece { Block = cell.Block, Rows = Part(cell.Rows, from, cell.Done), IsLast = cell.Done == cell.Rows.Length, X = PageSize.Side + cell.X + gap, Y = _y + gap, Width = cell.Width });
                highest = Math.Max(highest, own);
            }
            _y += highest + 2 * gap;
            if (cells.All(c => c.Done >= c.Rows.Length))
            {
                Put(new Piece { Kind = PieceKind.Rule, X = PageSize.Side, Y = _y, Width = PageSize.TextWidth });
                return;
            }
            _y = Free;
        }
    }

    /// <summary>Columns with little in them get what they need, and the others share the rest.</summary>
    private double[] Widths(List<List<Cell>> rows, int count)
    {
        var wanted = Enumerable.Repeat(3 * PageSize.CellGap, count).ToArray();
        foreach (var cell in rows.SelectMany(r => r).Where(c => ColumnsOf(c.Block) == 1)) wanted[cell.Column] = Math.Max(wanted[cell.Column], _laid[cell.Block - _first].Width + 2 * PageSize.CellGap);
        double all = wanted.Sum();
        if (all <= PageSize.TextWidth) return wanted.Select(w => w * PageSize.TextWidth / all).ToArray();
        var widths = new double[count];
        double room = PageSize.TextWidth;
        var open = Enumerable.Range(0, count).ToList();
        while (open.Count > 0)
        {
            double share = room / open.Count;
            var small = open.Where(c => wanted[c] <= share).ToList();
            if (small.Count == 0)
            {
                // The wider ones get a little more
                double sum = open.Sum(c => Math.Sqrt(wanted[c]));
                foreach (int c in open) widths[c] = room * Math.Sqrt(wanted[c]) / sum;
                break;
            }
            foreach (int c in small) room -= widths[c] = wanted[c];
            open = open.Except(small).ToList();
        }
        return widths;
    }
}
