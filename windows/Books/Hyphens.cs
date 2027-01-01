using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Linq;

namespace MarGibFiles.Books;

/// <summary>
/// Where a word may be divided: the patterns of Franklin Liang, as in TeX. Each language has a file of its own in
/// shared/reader/hyphens. Several threads may ask at once.
/// </summary>
internal sealed class Hyphens
{
    private const int Shortest = 5, MostKnown = 60_000;
    private static readonly ConcurrentDictionary<string, Hyphens?> All = new();

    /// <summary>Letters, and the numbers between them: an odd one allows a division, a larger one wins.</summary>
    private readonly Dictionary<string, byte[]> _patterns = new(6000, StringComparer.Ordinal);
    private readonly int _longest;

    /// <summary>Fewest letters before and after a division.</summary>
    private readonly int _before, _after;

    /// <summary>Words that were asked for before. A book has the same ones again and again.</summary>
    private readonly ConcurrentDictionary<string, byte[]> _known = new(StringComparer.Ordinal);

    /// <summary>Null when there are no patterns for the language.</summary>
    /// <param name="read">Gives the text of a file with patterns.</param>
    public static Hyphens? Of(string language, Func<string, string> read) => language.Split('-', '_')[0].ToLowerInvariant() switch
    {
        "pl" or "pol" => All.GetOrAdd("pl", name => new Hyphens(read(name), 2, 2)),
        "en" or "eng" => All.GetOrAdd("en", name => new Hyphens(read(name), 2, 3)),
        _ => null
    };

    public Hyphens(string text, int before, int after)
    {
        (_before, _after) = (before, after);
        foreach (string line in text.Split('\n').Where(l => !l.StartsWith("%", StringComparison.Ordinal)))
            foreach (string pattern in line.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries))
            {
                var letters = new char[pattern.Length];
                var numbers = new byte[pattern.Length + 1];
                int count = 0;
                foreach (char c in pattern)
                    if (c is >= '0' and <= '9') numbers[count] = (byte)(c - '0');
                    else letters[count++] = c;
                Array.Resize(ref numbers, count + 1);
                _patterns[new string(letters, 0, count)] = numbers;
                _longest = Math.Max(_longest, count);
            }
    }

    /// <summary>After how many letters the word may be divided. It has only letters.</summary>
    internal byte[] Divide(string word)
    {
        if (word.Length > 100) return Array.Empty<byte>();
        string whole = $".{word.ToLowerInvariant()}.";
        var numbers = new byte[whole.Length + 1];
        for (int from = 0; from < whole.Length; from++)
            for (int size = 1; size <= Math.Min(_longest, whole.Length - from); size++)
                if (_patterns.TryGetValue(whole.Substring(from, size), out var own))
                    for (int n = 0; n < own.Length; n++) numbers[from + n] = Math.Max(numbers[from + n], own[n]);
        return Enumerable.Range(0, word.Length).Where(n => n >= _before && word.Length - n >= _after && numbers[n + 1] % 2 == 1).Select(n => (byte)n).ToArray();
    }

    /// <summary>Adds the places in a text where a word may be divided. Addresses, names with digits and the like stay whole.</summary>
    public void Find(string text, List<int> places)
    {
        for (int at = 0; at < text.Length;)
        {
            int end = at;
            while (end < text.Length && !IsEnd(text[end])) end++;
            var (from, to) = (at, end);
            at = end + 1;
            while (from < to && !char.IsLetter(text[from])) from++;
            while (to > from && !char.IsLetter(text[to - 1])) to--;
            if (to - from < Shortest || !AreLetters(text, from, to)) continue;
            string word = text.Substring(from, to - from);
            if (!_known.TryGetValue(word, out var own))
            {
                own = Divide(word);
                if (_known.Count < MostKnown) _known[word] = own;
            }
            foreach (byte n in own) places.Add(from + n);
        }
    }

    private static bool IsEnd(char c) => char.IsWhiteSpace(c) || c is '—' or '–';

    private static bool AreLetters(string text, int from, int to)
    {
        for (int n = from; n < to; n++) if (!char.IsLetter(text[n])) return false;
        return true;
    }
}
