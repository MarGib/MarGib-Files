using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;

namespace MarGibFiles.Editing;

/// <summary>Two lines side by side, counted from 0; -1 where one side has nothing.</summary>
public readonly struct ComparedRow
{
    public ComparedRow(int left, int right, bool isSame) => (Left, Right, IsSame) = (left, right, isSame);
    public int Left { get; }
    public int Right { get; }
    public bool IsSame { get; }
}

/// <summary>
/// Finds what is the same in two texts, first by lines and then by words. Short ways from one text to the other are found
/// exactly; very different texts are divided first at the lines that stand once in each of them.
/// </summary>
public static class TextCompare
{
    /// <summary>More steps than this are not tried at once.</summary>
    private const int MostSteps = 700;
    private const int LongestMarked = 2000;

    /// <summary>The lines of a text. An end of line at the very end begins no line of its own.</summary>
    public static List<string> LinesOf(string text)
    {
        var lines = text.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n').ToList();
        if (lines[lines.Count - 1].Length == 0) lines.RemoveAt(lines.Count - 1);
        return lines;
    }

    /// <param name="ignoresSpace">Spaces and tabs do not count, wherever they stand.</param>
    public static List<ComparedRow> Lines(IReadOnlyList<string> left, IReadOnlyList<string> right, bool ignoresSpace = false)
    {
        var numbers = new Dictionary<string, int>(StringComparer.Ordinal);
        int[] Numbers(IReadOnlyList<string> lines) => lines.Select(l =>
        {
            string key = ignoresSpace ? WithoutSpace(l) : l;
            return numbers.TryGetValue(key, out int n) ? n : numbers[key] = numbers.Count;
        }).ToArray();
        int[] a = Numbers(left), b = Numbers(right), pairs = Pairs(a, b);
        SlideDown(a, b, pairs);

        var rows = new List<ComparedRow>(Math.Max(a.Length, b.Length));
        for (int i = 0, j = 0; i < a.Length || j < b.Length;)
        {
            if (i < a.Length && pairs[i] == j) { rows.Add(new ComparedRow(i++, j++, true)); continue; }
            int endA = i, endB = j;
            while (endA < a.Length && pairs[endA] < 0) endA++;
            endB = endA < a.Length ? pairs[endA] : b.Length;
            // Lines that went and lines that came at the same place stand side by side
            for (; i < endA || j < endB;) rows.Add(new ComparedRow(i < endA ? i++ : -1, j < endB ? j++ : -1, false));
        }
        return rows;
    }

    private static string WithoutSpace(string s)
    {
        var text = new StringBuilder(s.Length);
        foreach (char c in s) if (!char.IsWhiteSpace(c)) text.Append(c);
        return text.ToString();
    }

    /// <summary>What differs inside of two lines. Nothing when they have too little in common to be one line that was changed.</summary>
    public static (List<(int Start, int Length)> Left, List<(int Start, int Length)> Right) Words(string left, string right)
    {
        var nothing = (new List<(int, int)>(), new List<(int, int)>());
        if (left.Length > LongestMarked || right.Length > LongestMarked) return nothing;
        var (a, b) = (Divide(left), Divide(right));
        var numbers = new Dictionary<string, int>(StringComparer.Ordinal);
        int[] Numbers(string line, List<(int Start, int Length)> parts) => parts.Select(p => line.Substring(p.Start, p.Length)).Select(w => numbers.TryGetValue(w, out int n) ? n : numbers[w] = numbers.Count).ToArray();
        int[] pairs = Pairs(Numbers(left, a), Numbers(right, b));
        int same = 0;
        var isKept = new bool[b.Count];
        for (int i = 0; i < pairs.Length; i++)
        {
            if (pairs[i] < 0) continue;
            isKept[pairs[i]] = true;
            if (!char.IsWhiteSpace(left[a[i].Start])) same += a[i].Length;
        }
        int all = left.Count(c => !char.IsWhiteSpace(c)) + right.Count(c => !char.IsWhiteSpace(c));
        return all == 0 || same * 2 < all * 0.35 ? nothing : (Join(left, a, i => pairs[i] < 0), Join(right, b, i => !isKept[i]));
    }

    /// <summary>Words, spaces between them, and single signs.</summary>
    private static List<(int Start, int Length)> Divide(string line)
    {
        static int KindOf(char c) => char.IsLetterOrDigit(c) || c == '_' || char.IsSurrogate(c) || char.GetUnicodeCategory(c) == System.Globalization.UnicodeCategory.NonSpacingMark ? 1 : char.IsWhiteSpace(c) ? 2 : 0;
        var parts = new List<(int, int)>();
        for (int i = 0; i < line.Length;)
        {
            int start = i, kind = KindOf(line[i++]);
            while (kind > 0 && i < line.Length && KindOf(line[i]) == kind) i++;
            parts.Add((start, i - start));
        }
        return parts;
    }

    /// <summary>Changed words with only a space between them are one place.</summary>
    private static List<(int Start, int Length)> Join(string line, List<(int Start, int Length)> parts, Func<int, bool> isChanged)
    {
        var places = new List<(int Start, int Length)>();
        for (int i = 0; i < parts.Count; i++)
        {
            if (!isChanged(i)) continue;
            var (start, length) = parts[i];
            if (places.Count > 0 && places[places.Count - 1] is var last && line.Substring(last.Start + last.Length, start - last.Start - last.Length).Trim().Length == 0)
                places[places.Count - 1] = (last.Start, start + length - last.Start);
            else places.Add((start, length));
        }
        // Spaces at the ends of a place say nothing, unless there is nothing else
        for (int i = 0; i < places.Count; i++)
        {
            var (start, length) = places[i];
            string words = line.Substring(start, length);
            if (words.Trim().Length > 0) places[i] = (start + length - words.TrimStart().Length, words.Trim().Length);
        }
        return places;
    }

    // ── The longest common part ──

    /// <summary>For every number on the left its place on the right, or -1.</summary>
    private static int[] Pairs(int[] a, int[] b)
    {
        var pairs = Enumerable.Repeat(-1, a.Length).ToArray();
        var waiting = new Stack<(int, int, int, int)>();
        waiting.Push((0, a.Length, 0, b.Length));
        while (waiting.Count > 0)
        {
            var (fromA, toA, fromB, toB) = waiting.Pop();
            while (fromA < toA && fromB < toB && a[fromA] == b[fromB]) pairs[fromA++] = fromB++;
            while (fromA < toA && fromB < toB && a[toA - 1] == b[toB - 1]) pairs[--toA] = --toB;
            if (fromA == toA || fromB == toB || Walk(a, fromA, toA, b, fromB, toB, pairs)) continue;
            int lastA = fromA, lastB = fromB;
            foreach (var (i, j) in Single(a, fromA, toA, b, fromB, toB))
            {
                pairs[i] = j;
                waiting.Push((lastA, i, lastB, j));
                (lastA, lastB) = (i + 1, j + 1);
            }
            // Without such a line nothing in this part is the same
            if (lastA > fromA) waiting.Push((lastA, toA, lastB, toB));
        }
        return pairs;
    }

    /// <summary>The shortest way from one part to the other, after E. Myers. False when it is too long.</summary>
    private static bool Walk(int[] a, int fromA, int toA, int[] b, int fromB, int toB, int[] pairs)
    {
        int n = toA - fromA, m = toB - fromB, most = Math.Min(n + m, MostSteps);
        var reached = new int[2 * most + 3];
        int middle = most + 1;
        var steps = new List<int[]>();
        for (int d = 0; d <= most; d++)
        {
            var before = new int[2 * d + 1]; // what was reached with one step less, from -d to d
            Array.Copy(reached, middle - d, before, 0, before.Length);
            steps.Add(before);
            for (int k = -d; k <= d; k += 2)
            {
                int x = k == -d || k != d && reached[middle + k - 1] < reached[middle + k + 1] ? reached[middle + k + 1] : reached[middle + k - 1] + 1, y = x - k;
                while (x < n && y < m && a[fromA + x] == b[fromB + y]) { x++; y++; }
                reached[middle + k] = x;
                if (x < n || y < m) continue;
                // Back along the same way
                for (; d > 0; d--)
                {
                    before = steps[d];
                    int Before(int diagonal) => before[diagonal + d];
                    k = x - y;
                    int from = k == -d || k != d && Before(k - 1) < Before(k + 1) ? k + 1 : k - 1, wasX = Before(from), wasY = wasX - from;
                    while (x > wasX && y > wasY) pairs[fromA + --x] = fromB + --y;
                    (x, y) = (wasX, wasY);
                }
                while (x > 0) pairs[fromA + --x] = fromB + --y;
                return true;
            }
        }
        return false;
    }

    /// <summary>Lines that stand once in both parts and in the same order, as many as possible.</summary>
    private static List<(int A, int B)> Single(int[] a, int fromA, int toA, int[] b, int fromB, int toB)
    {
        var places = new Dictionary<int, (int A, int B)>(); // -1 for none, -2 for many
        for (int i = fromA; i < toA; i++) places[a[i]] = places.ContainsKey(a[i]) ? (-2, -1) : (i, -1);
        for (int j = fromB; j < toB; j++) if (places.TryGetValue(b[j], out var p)) places[b[j]] = (p.A, p.B == -1 ? j : -2);
        var found = places.Values.Where(p => p.A >= 0 && p.B >= 0).OrderBy(p => p.A).ToList();
        // The longest row of them that rises on the right side as well
        var ends = new List<int>();
        var previous = new int[found.Count];
        for (int i = 0; i < found.Count; i++)
        {
            int low = 0, high = ends.Count;
            while (low < high) { int at = (low + high) / 2; if (found[ends[at]].B < found[i].B) low = at + 1; else high = at; }
            previous[i] = low > 0 ? ends[low - 1] : -1;
            if (low == ends.Count) ends.Add(i); else ends[low] = i;
        }
        var row = new List<(int, int)>();
        for (int i = ends.Count > 0 ? ends[ends.Count - 1] : -1; i >= 0; i = previous[i]) row.Add(found[i]);
        row.Reverse();
        return row;
    }

    /// <summary>Of several equal places for lines that came or went the last one is taken, so that a new block ends where it ends in the text.</summary>
    private static void SlideDown(int[] a, int[] b, int[] pairs)
    {
        var back = Enumerable.Repeat(-1, b.Length).ToArray();
        for (int i = 0; i < pairs.Length; i++) if (pairs[i] >= 0) back[pairs[i]] = i;
        Slide(a, pairs, back);
        Slide(b, back, pairs);

        static void Slide(int[] text, int[] pairs, int[] others)
        {
            for (int start = 0; start < text.Length; start++)
            {
                if (pairs[start] >= 0) continue;
                int end = start;
                while (end < text.Length && pairs[end] < 0) end++;
                // Only where nothing came or went on the other side
                int before = start == 0 ? -1 : pairs[start - 1], after = end < text.Length ? pairs[end] : -1;
                if (after == before + 1)
                    while (end < text.Length && pairs[end] >= 0 && text[start] == text[end] && (end + 1 == text.Length || pairs[end + 1] < 0 || pairs[end + 1] == pairs[end] + 1))
                    {
                        (pairs[start], pairs[end]) = (pairs[end], -1);
                        others[pairs[start]] = start;
                        start++;
                        end++;
                    }
                start = end;
            }
        }
    }
}
