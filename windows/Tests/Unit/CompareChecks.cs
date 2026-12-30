using MarGibFiles.Editing;
using MarGibFiles.Git;

namespace MarGibFiles.Tests;

/// <summary>Comparing two texts.</summary>
internal static class CompareChecks
{
    private static string Rows(string left, string right, bool ignoresSpace = false)
    {
        var (a, b) = (TextCompare.LinesOf(left), TextCompare.LinesOf(right));
        return string.Join(" ", TextCompare.Lines(a, b, ignoresSpace).Select(r => r.IsSame ? a[r.Left] : $"[{(r.Left < 0 ? "" : a[r.Left])}>{(r.Right < 0 ? "" : b[r.Right])}]"));
    }

    public static void LinesFindTheirPairs()
    {
        Check.Same("a [>x] b c", Rows("a\nb\nc\n", "a\nx\nb\nc\n"));
        Check.Same("a [b>x] c", Rows("a\nb\nc", "a\nx\nc"));
        Check.Same("[a>] b", Rows("a\nb", "b"));
        Check.Same("[>a]", Rows("", "a"));
        Check.Same("", Rows("", ""));
        Check.Same("a b", Rows("a\r\nb\r\n", "a\nb"));
        Check.Same("a [b>x] [>y] c", Rows("a\nb\nc", "a\nx\ny\nc"));
        Check.Same("if x end [>if] [>y] [>end] z", Rows("if\nx\nend\nz", "if\nx\nend\nif\ny\nend\nz"));
        Check.Same("a  b", Rows("a  b", "ab", true));
        Check.Same("[a  b>ab]", Rows("a  b", "ab"));
    }

    /// <summary>However the texts look, every line stands in its order and equal ones are equal.</summary>
    public static void NothingIsLost()
    {
        var random = new Random(7);
        for (int round = 0; round < 400; round++)
        {
            int letters = round % 4 == 0 ? 2 : round % 4 == 1 ? 6 : 3000, most = round % 40 == 0 ? 6000 : 40;
            List<string> Text() => Enumerable.Range(0, random.Next(most)).Select(_ => random.Next(letters).ToString()).ToList();
            var a = Text();
            var b = round % 2 == 0 ? Text() : a.Where(_ => random.Next(5) > 0).SelectMany(l => random.Next(6) == 0 ? new[] { l, "new" } : new[] { l }).ToList();
            int i = 0, j = 0;
            foreach (var row in TextCompare.Lines(a, b))
            {
                if (row.Left >= 0) Check.Same(i++, row.Left);
                if (row.Right >= 0) Check.Same(j++, row.Right);
                if (row.IsSame) Check.Same(a[row.Left], b[row.Right]);
            }
            Check.Same((a.Count, b.Count), (i, j));
        }
    }

    public static void ManyLinesAreQuick()
    {
        var a = Enumerable.Range(0, 60_000).Select(i => "line " + i % 50_000).ToList();
        var b = a.Select((l, i) => i % 10 == 0 ? l + " changed" : l).ToList();
        var clock = System.Diagnostics.Stopwatch.StartNew();
        Check.Same(6000, TextCompare.Lines(a, b).Count(r => !r.IsSame));
        TextCompare.Lines(a, Enumerable.Range(0, 60_000).Select(i => "other " + i).ToList());
        Check.True(clock.ElapsedMilliseconds < 3000, $"it took {clock.ElapsedMilliseconds} ms");
    }

    public static void EqualLinesAreFolded()
    {
        string Numbered(int count, params int[] changed) => string.Concat(Enumerable.Range(1, count).Select(i => (changed.Contains(i) ? "x" : "") + i + "\n"));
        static string Show(List<DiffLine> lines) => string.Join(" ", lines.Select(l => l.Kind switch { LineKind.Added => "+" + l.Text, LineKind.Removed => "-" + l.Text, LineKind.Gap => $"({l.Hidden!.Count})", LineKind.None => ".", _ => l.Text }));
        var both = new GitComparison(Numbered(30), Numbered(30, 10, 20), false);
        Same("(6) 7 8 9 -10 +x10 11 12 13 (3) 17 18 19 -20 +x20 21 22 23 (7)", Show(both.InOneColumn(new HashSet<int>())));
        var (left, right) = both.SideBySide(new HashSet<int> { 0 });
        Same("1 2 3 4 5 6 7 8 9 -10 11 12 13 (3) 17 18 19 -20 21 22 23 (7)", Show(left));
        Check.Same(left.Count, right.Count);
        Check.Same((2, 2), (both.Added, both.Removed));
        (left, right) = new GitComparison("a\nb\nc", "a\nc", false).SideBySide(new HashSet<int>());
        Same("a -b c | a . c", Show(left) + " | " + Show(right));
        Check.True(new GitComparison("a\r\nb\r\n", "a\nb\n", false).AreOnlyEndsDifferent && new GitComparison("a\nb", "a\nb\n", false).AreOnlyEndsDifferent && !new GitComparison("a", "a", false).AreOnlyEndsDifferent, "ends of lines");
        Same("+a", Show(new GitComparison("", "a\n", false).InOneColumn(new HashSet<int>())));
        static void Same(string expected, string actual) => Check.Same(expected, actual);
    }

    public static void ChangedWords()
    {
        static string Marked(string left, string right)
        {
            var (a, b) = TextCompare.Words(left, right);
            static string Show(string line, List<(int Start, int Length)> places) => string.Join("|", places.Select(p => line.Substring(p.Start, p.Length)));
            return Show(left, a) + " > " + Show(right, b);
        }
        Check.Same("My blog > Blog of Alex", Marked("<h1>My blog</h1>", "<h1>Blog of Alex</h1>"));
        Check.Same("contact|Contact > newsletter|Subscribe", Marked("<a href=\"contact.html\">Contact</a>", "<a href=\"newsletter.html\">Subscribe</a>"));
        Check.Same(" > ", Marked("return a + b;", "\"nothing\", here"));
        Check.Same(" > żółw", Marked("ma kota", "ma żółw kota"));
    }
}
