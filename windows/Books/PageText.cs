using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Windows;

namespace MarGibFiles.Books;

/// <summary>The text of a page with the place of each letter: for marking and copying, for what is found, and for links.</summary>
internal sealed class PageText
{
    private readonly StringBuilder _letters = new();

    /// <summary>One for each letter. Those without a width, such as an end of a line, belong to the one before.</summary>
    private readonly List<Rect> _places = new();

    /// <summary>From which letter on a place in the book begins.</summary>
    private readonly List<(int Letter, Place Place)> _starts = new();
    private readonly List<(Rect Place, LinkTarget Target)> _links = new();
    private string? _text;

    public int Length => _places.Count;
    public string Text => _text ??= _letters.ToString();
    public Rect PlaceOf(int letter) => letter >= 0 && letter < _places.Count ? _places[letter] : default;

    // ── Making ──

    public void Begin(Place place) => _starts.Add((Length, place));

    public void Add(char letter, Rect place)
    {
        _letters.Append(letter);
        _places.Add(place);
    }

    /// <param name="isSame">It goes on from the letter before.</param>
    public void AddLink(Rect place, LinkTarget target, bool isSame)
    {
        int last = _links.Count - 1;
        if (isSame && last >= 0 && Math.Abs(_links[last].Place.Y - place.Y) < 1) _links[last] = (Rect.Union(_links[last].Place, place), target);
        else _links.Add((place, target));
    }

    // ── Asking ──

    /// <summary>The letter nearest to a point; the second half of a letter counts for the next one.</summary>
    public int Nearest(System.Windows.Point at)
    {
        var (best, nearest) = (-1, double.MaxValue);
        for (int n = 0; n < _places.Count; n++)
        {
            var r = _places[n];
            if (r.Width <= 0) continue;
            // A line beside is nearer than one above
            double far = Math.Max(0, Math.Max(r.Top - at.Y, at.Y - r.Bottom)) * 1000 + Math.Max(0, Math.Max(r.Left - at.X, at.X - r.Right));
            if (far < nearest) (best, nearest) = (n, far);
        }
        return best < 0 ? 0 : at.X > _places[best].Left + _places[best].Width / 2 ? best + 1 : best;
    }

    /// <summary>Whether there is a letter at the point.</summary>
    public bool Has(System.Windows.Point at) => _places.Any(r => r.Width > 0 && at.X >= r.Left - 2 && at.X <= r.Right + 2 && at.Y >= r.Top && at.Y <= r.Bottom);

    /// <summary>The link at a point, and its words.</summary>
    public (LinkTarget Target, string Words)? Link(System.Windows.Point at)
    {
        int n = _links.FindIndex(l => l.Place.Contains(at));
        if (n < 0) return null;
        var place = _links[n].Place;
        return (_links[n].Target, string.Concat(Enumerable.Range(0, Length).Where(i => _places[i].Width > 0 && place.Contains(Middle(_places[i]))).Select(i => Text[i])));
    }

    private static System.Windows.Point Middle(Rect r) => new(r.X + r.Width / 2, r.Y + r.Height / 2);

    /// <summary>The word around a letter.</summary>
    public (int From, int To) Word(int at)
    {
        bool IsWord(int n) => n >= 0 && n < Length && (char.IsLetterOrDigit(Text[n]) || Text[n] is '\'' or '’');
        var (from, to) = (at, at);
        while (IsWord(from - 1)) from--;
        while (IsWord(to)) to++;
        return (from, to);
    }

    /// <summary>The letter at a place in the book, when its block begins or goes on here.</summary>
    public int? LetterAt(Place place)
    {
        int n = _starts.FindLastIndex(s => s.Place.Block == place.Block && s.Place <= place);
        if (n < 0) return null;
        return Math.Min(_starts[n].Letter + place.Offset - _starts[n].Place.Offset, n + 1 < _starts.Count ? _starts[n + 1].Letter : Length);
    }

    /// <summary>Where a letter stands in the book.</summary>
    public Place? PlaceIn(int letter)
    {
        int n = _starts.FindLastIndex(s => s.Letter <= letter);
        return n < 0 ? null : new Place(_starts[n].Place.Block, _starts[n].Place.Offset + letter - _starts[n].Letter);
    }

    /// <summary>The first letter of the line that stands at a height or below it.</summary>
    public int? LineFrom(double y)
    {
        int n = _places.FindIndex(r => r.Width > 0 && r.Top + r.Height / 2 >= y);
        return n < 0 ? null : n;
    }

    /// <summary>Rectangles of letters beside each other, one for each line.</summary>
    public IEnumerable<Rect> Bands(int from, int to)
    {
        var band = Rect.Empty;
        for (int n = Math.Max(0, from); n < Math.Min(to, Length); n++)
        {
            var r = _places[n];
            if (r.Width <= 0) continue;
            // Also to the left: Arabic and Hebrew
            bool isSame = !band.IsEmpty && Math.Abs(band.Y - r.Y) < r.Height * 0.4 && r.Left - band.Right < r.Height * 2 && band.Left - r.Right < r.Height * 2;
            if (!isSame && !band.IsEmpty) yield return band;
            band = isSame ? Rect.Union(band, r) : r;
        }
        if (!band.IsEmpty) yield return band;
    }

    /// <summary>Everywhere the words are on this page.</summary>
    public List<int> Find(string words) => BookSearch.Find(BookSearch.Plain(Text), words);
}

/// <summary>A place where the words were found, with some of the text around it.</summary>
internal sealed class BookHit
{
    public Place Place;
    public string Before = "", Words = "", After = "";
}

/// <summary>Looks for words as people write them: "zolw" finds "żółw".</summary>
internal static class BookSearch
{
    private const int Around = 32;

    /// <summary>Signs of Latin letters, without them: made once.</summary>
    private static readonly char[] Table = Enumerable.Range(0, 0x2000).Select(n => PlainOf((char)n)).ToArray();

    private static char PlainOf(char c)
    {
        if (char.IsWhiteSpace(c)) return ' ';
        if (c is >= '\u00C0' and <= '\u024F' or >= '\u1E00' and <= '\u1EFF')
        {
            c = c switch { 'ł' or 'Ł' => 'l', 'đ' or 'Đ' => 'd', 'ø' or 'Ø' => 'o', 'ħ' or 'Ħ' => 'h', _ => c };
            string bare = c.ToString().Normalize(NormalizationForm.FormD);
            return char.ToLower(bare[0], CultureInfo.InvariantCulture);
        }
        return char.ToLower(c, CultureInfo.InvariantCulture);
    }

    /// <summary>Small, and without signs above and below. It has as many letters as before.</summary>
    public static string Plain(string text)
    {
        var plain = new char[text.Length];
        for (int n = 0; n < plain.Length; n++) plain[n] = text[n] is var c && c < Table.Length ? Table[c] : c is '’' or '‘' ? '\'' : char.ToLower(c, CultureInfo.InvariantCulture);
        return new string(plain);
    }

    /// <summary>What is looked for. Empty when it is too short: one sign of Chinese is a word, one letter is not.</summary>
    public static string Words(string text) => Plain(text.Trim()) is var words && (words.Length > 2 || words.Any(c => c > '\u2E7F')) ? words : "";

    public static List<int> Find(string plain, string words)
    {
        var all = new List<int>();
        for (int at = 0; words.Length > 0 && (at = plain.IndexOf(words, at, StringComparison.Ordinal)) >= 0; at += words.Length) all.Add(at);
        return all;
    }

    public static void Search(string text, int block, string words, List<BookHit> hits)
    {
        foreach (int at in Find(Plain(text), words))
        {
            string Part(int from, int to) => string.Concat(text.Substring(from, to - from).Select(c => char.IsWhiteSpace(c) ? ' ' : c));
            int from = Math.Max(0, at - Around), end = at + words.Length, to = Math.Min(text.Length, end + 2 * Around);
            // Whole words look better than halves
            if (from > 0 && text.IndexOfAny(new[] { ' ', '\n' }, from, at - from) is >= 0 and var space) from = space + 1;
            hits.Add(new BookHit { Place = new Place(block, at), Before = (from > 0 ? "…" : "") + Part(from, at), Words = Part(at, end), After = Part(end, to) + (to < text.Length ? "…" : "") });
        }
    }
}
