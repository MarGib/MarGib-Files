using MarGibFiles.Books;

namespace MarGibFiles.Services
{
    /// <summary>The checks need no languages.</summary>
    internal static class LocalizationService { public static string T(string text) => text; }
}

namespace MarGibFiles.Tests
{
    /// <summary>Books: what is read from a file, where words are divided, and that no letter gets lost between lines and pages.</summary>
    internal static class BookChecks
    {
        private static string Shared(params string[] parts) => Path.Combine(new[] { AppContext.BaseDirectory, "shared" }.Concat(parts).ToArray());
        private static Book Read(string name) => BookReader.Read(Shared("archives", "books", name), default);
        private static string Patterns(string language) => File.ReadAllText(Shared("reader", "hyphens", language + ".txt"));
        private static Press Press(Book book) => new(book.Language, Patterns);

        private static string Divided(string language, string text)
        {
            var places = new List<int>();
            Hyphens.Of(language, Patterns)!.Find(text, places);
            return places.OrderByDescending(p => p).Aggregate(text, (t, p) => t.Insert(p, "-"));
        }

        public static void WordsAreDivided()
        {
            Check.Same("Że-la-zne łóż-ko, pa-ję-czy-na i szcze-brze-szyn.", Divided("pl", "Żelazne łóżko, pajęczyna i szczebrzeszyn."));
            Check.Same("hy-phen-ation of an as-so-ciate ta-ble", Divided("en-GB", "hyphenation of an associate table"));
            Check.Same("www.example.com/something mail@example.com B2B-something", Divided("en", "www.example.com/something mail@example.com B2B-something"));
        }

        public static void EverythingIsRead()
        {
            var book = Read("everything.epub");
            Check.Same("A book of everything", book.Title);
            Check.Same("Anna Example, Jan Przykład", book.Authors);
            Check.Same("en", book.Language);
            Check.Same(992, book.Cover?.Length ?? 0, "cover");
            Check.Same(false, book.IsLocked || book.IsFixed);
            Check.Same((400, 300), book.Pictures[10]);
            Check.Same(BlockKind.Heading, book.Blocks[0].Kind);
            Check.Same("Chapter & verse", book.Blocks[0].Text);
            Check.Same(BlockAlign.Right, book.Blocks[3].Align);
            Check.True(book.Links.Any(l => l.Place != null), "a link to a place");
        }

        public static void LockedBooksAreKnown()
        {
            foreach (string name in new[] { "locked.epub", "locked.mobi" }) Check.Same(true, Read(name).IsLocked, name);
            foreach (string name in new[] { "locked-fonts-only.epub", "plain.mobi", "old.epub" }) Check.Same(false, Read(name).IsLocked, name);
            Check.Same(true, Read("fixed.epub").IsFixed);
        }

        public static void OtherFilesAreRefused() => Check.Throws<BookException>(() => Read("not-a-book.epub"));

        private static Book Long(int paragraphs)
        {
            var book = new Book { Title = "Long", Language = "en" };
            for (int n = 0; n < paragraphs; n++) book.Blocks.Add(new Block { Kind = n % 40 == 0 ? BlockKind.Heading : BlockKind.Paragraph, Facts = n % 40 == 0 ? BlockFacts.NewPage : 0, Text = n % 40 == 0 ? $"Chapter {n / 40 + 1}" : string.Join(" ", Enumerable.Repeat("The understanding of extraordinary hyphenation", 1 + n % 9)) + $" {n}." });
            return book;
        }

        private static BookPages Pages(Book book, PageLook look, (int, int)? part = null) => BookPages.Make(book, look, part ?? (0, book.Blocks.Count), () => Press(book), default);

        /// <summary>Every row of every block is on a page once, in order, and inside of it.</summary>
        private static void AllIsThere(Book book, BookPages pages, string what)
        {
            var seen = new List<Place>();
            foreach (var page in pages.Pages)
                foreach (var piece in page.Pieces.Where(p => p.Kind == PieceKind.Lines))
                {
                    Check.True(piece.Y > -1 && piece.Y + piece.Rows.Sum(r => r.Height) <= PageSize.Height, $"{what}: lines outside of a page");
                    if (book.Blocks[piece.Block].Kind != BlockKind.Cell) seen.AddRange(piece.Rows.Select(r => new Place(piece.Block, r.Start)));
                }
            Check.Same(seen.Count, seen.Distinct().Count(), $"{what}: rows");
            Check.True(seen.SequenceEqual(seen.OrderBy(p => p)), $"{what}: the order of rows");
            int words = Enumerable.Range(0, book.Blocks.Count).Count(n => book.Blocks[n].Text.Trim().Length > 0 && book.Blocks[n].Kind is not (BlockKind.Cell or BlockKind.Picture or BlockKind.Rule));
            Check.Same(words, seen.Where(p => book.Blocks[p.Block].Text.Trim().Length > 0).Select(p => p.Block).Distinct().Count(), $"{what}: blocks");
        }

        public static void NothingGetsLost()
        {
            foreach (var look in new[] { new PageLook(13, 0, true), new PageLook(18, 1, false), new PageLook(32, 2, true) })
                foreach (var book in new[] { Long(200), Read("everything.epub"), Read("plain.mobi"), Read("old.epub") })
                    AllIsThere(book, Pages(book, look), $"{book.Title}, {look.Size}");
        }

        public static void APlaceHasItsPage()
        {
            var book = Long(400);
            var pages = Pages(book, new PageLook(18, 0, true));
            var places = pages.Pages.Select(p => p.Place).ToList();
            Check.True(places.SequenceEqual(places.OrderBy(p => p)), "pages in order");
            for (int n = 1; n < places.Count; n++) Check.Same(n, BookPages.PageOf(places, places[n]));
            Check.Same(1, BookPages.PageOf(places, default), "the first text, not the cover");
        }

        /// <summary>The pages that are shown at once look as in the whole book.</summary>
        public static void APartLooksTheSame()
        {
            var book = Long(3000);
            var look = new PageLook(18, 0, true);
            var at = new Place(1500, 0);
            var part = BookPages.Around(book, at);
            Check.True(part.To - part.From < 1000, "only a part");
            var (whole, few) = (Pages(book, look), Pages(book, look, part));
            Place On(BookPages pages) => pages.Pages[BookPages.PageOf(pages.Pages.Select(p => p.Place).ToList(), at)].Place;
            Check.Same(On(whole), On(few));
        }

        public static void WordsAreFound()
        {
            Check.Same("zolc", BookSearch.Words(" Żółć "));
            Check.Same("", BookSearch.Words("ab"));
            Check.Same("本", BookSearch.Words("本"));
            var hits = new List<BookHit>();
            BookSearch.Search("Nad rzeką stała żółta łódź, a w niej ŻÓŁTA lampa", 7, BookSearch.Words("zolta"), hits);
            Check.Same("16 żółta, 37 ŻÓŁTA", string.Join(", ", hits.Select(h => $"{h.Place.Offset} {h.Words}")));
        }
    }
}
