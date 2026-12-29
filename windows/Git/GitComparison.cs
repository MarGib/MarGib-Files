using MarGibFiles.Editing;

namespace MarGibFiles.Git;

/// <summary>Two versions of a text, ready to be shown in one column or side by side.</summary>
public sealed class GitComparison
{
    /// <summary>So many equal lines stay around every change.</summary>
    private const int Around = 3;

    /// <summary>In larger places nobody looks for single words.</summary>
    private const int MostMarked = 3000;

    private readonly List<string> _left, _right;
    private readonly List<ComparedRow> _rows;

    public GitComparison(string left, string right, bool ignoresSpace)
    {
        (_left, _right) = (TextCompare.LinesOf(left), TextCompare.LinesOf(right));
        _rows = TextCompare.Lines(_left, _right, ignoresSpace);
        foreach (var row in _rows.Where(r => !r.IsSame))
        {
            if (row.Right >= 0) Added++;
            if (row.Left >= 0) Removed++;
        }
        AreOnlyEndsDifferent = Added + Removed == 0 && left != right && string.Join("\n", _left) == string.Join("\n", _right);
    }

    public int Added { get; }
    public int Removed { get; }

    /// <summary>All lines are equal, and only the signs that end them are not.</summary>
    public bool AreOnlyEndsDifferent { get; }

    /// <summary>One line under another: first what went, then what came.</summary>
    /// <param name="opened">Hidden parts that were opened, by their <see cref="DiffLine.Fold"/>.</param>
    public List<DiffLine> InOneColumn(ISet<int> opened)
    {
        var lines = new List<DiffLine>();
        foreach (var (from, to, isSame) in Parts())
        {
            if (isSame)
            {
                foreach (var line in Folded(from, to, opened, i => new DiffLine { Old = _rows[i].Left + 1, New = _rows[i].Right + 1, Text = _right[_rows[i].Right] })) lines.Add(line);
                continue;
            }
            var came = new List<DiffLine>();
            for (int i = from; i < to; i++)
            {
                var (left, right) = Pair(i, to - from);
                if (left != null) lines.Add(left);
                if (right != null) came.Add(right);
            }
            lines.AddRange(came);
        }
        return lines;
    }

    /// <summary>Two lists of the same length; where one side has nothing there is an empty line.</summary>
    public (List<DiffLine> Left, List<DiffLine> Right) SideBySide(ISet<int> opened)
    {
        List<DiffLine> before = new(), after = new();
        foreach (var (from, to, isSame) in Parts())
        {
            if (isSame)
            {
                before.AddRange(Folded(from, to, opened, i => new DiffLine { Old = _rows[i].Left + 1, Text = _left[_rows[i].Left] }));
                after.AddRange(Folded(from, to, opened, i => new DiffLine { New = _rows[i].Right + 1, Text = _right[_rows[i].Right] }));
                continue;
            }
            for (int i = from; i < to; i++)
            {
                var (left, right) = Pair(i, to - from);
                before.Add(left ?? new DiffLine { Kind = LineKind.None });
                after.Add(right ?? new DiffLine { Kind = LineKind.None });
            }
        }
        return (before, after);
    }

    private IEnumerable<(int From, int To, bool IsSame)> Parts()
    {
        for (int i = 0; i < _rows.Count;)
        {
            int from = i;
            while (i < _rows.Count && _rows[i].IsSame == _rows[from].IsSame) i++;
            yield return (from, i, _rows[from].IsSame);
        }
    }

    private (DiffLine? Left, DiffLine? Right) Pair(int i, int count)
    {
        var row = _rows[i];
        var left = row.Left < 0 ? null : new DiffLine { Kind = LineKind.Removed, Old = row.Left + 1, Text = _left[row.Left] };
        var right = row.Right < 0 ? null : new DiffLine { Kind = LineKind.Added, New = row.Right + 1, Text = _right[row.Right] };
        if (left != null && right != null && count <= MostMarked) (left.Marks, right.Marks) = TextCompare.Words(left.Text, right.Text);
        return (left, right);
    }

    private IEnumerable<DiffLine> Folded(int from, int to, ISet<int> opened, Func<int, DiffLine> make)
    {
        int first = from == 0 ? from : from + Around, last = to == _rows.Count ? to : to - Around;
        bool folds = last - first > 1 && !opened.Contains(from);
        for (int i = from; i < to; i++)
        {
            if (!folds || i < first || i >= last) { yield return make(i); continue; }
            var next = make(last < to ? last : first);
            var hidden = Enumerable.Range(first, last - first).Select(k => make(k).Text).ToList();
            yield return new DiffLine { Kind = LineKind.Gap, Fold = from, Hidden = hidden, Old = next.Old, New = next.New };
            i = last - 1;
        }
    }

    // ── Parts that can be chosen one by one ──

    /// <summary>Changes with no more than a few equal lines between them, which are shown together, as numbers of rows.</summary>
    private List<(int From, int To)> Groups()
    {
        var groups = new List<(int From, int To)>();
        foreach (var (from, to, isSame) in Parts())
            if (isSame) continue;
            // As long as nothing between two changes is hidden
            else if (groups.Count > 0 && from - groups[groups.Count - 1].To <= 2 * Around + 1) groups[groups.Count - 1] = (groups[groups.Count - 1].From, to);
            else groups.Add((from, to));
        return groups;
    }

    /// <summary>The first line of each part: in the old version, or in the new one where nothing went.</summary>
    public List<(int? Old, int? New)> Starts() =>
        Groups().Select(g => _rows[g.From] is var r && r.Left >= 0 ? ((int?)r.Left + 1, (int?)null) : (null, r.Right + 1)).ToList();

    /// <summary>The first version with only some parts of the second one. Every other byte stays as it was.</summary>
    internal static byte[] Choose(byte[] before, byte[] after, ICollection<int> parts)
    {
        List<byte[]> left = Cut(before), right = Cut(after);
        // One sign for a byte, because only the lines and what they are equal to matter
        static string Text(byte[] bytes) => System.Text.Encoding.GetEncoding(28591).GetString(bytes);
        var comparison = new GitComparison(Text(before), Text(after), false);
        var lines = new List<byte[]>();
        int at = 0, part = 0;
        void Same(int end)
        {
            for (; at < end; at++) lines.Add(left[comparison._rows[at].Left]);
        }
        foreach (var (from, to) in comparison.Groups())
        {
            Same(from);
            bool isChosen = parts.Contains(part++);
            for (; at < to; at++)
            {
                var row = comparison._rows[at];
                if (row.IsSame) lines.Add(left[row.Left]);
                else if (!isChosen) { if (row.Left >= 0) lines.Add(left[row.Left]); }
                else if (row.Right >= 0) lines.Add(right[row.Right]);
            }
        }
        Same(comparison._rows.Count);
        // A last line without an end can stand in the middle now
        var all = new List<byte>();
        byte[] end = left.Concat(right).FirstOrDefault(l => l[l.Length - 1] == '\n') is { Length: > 1 } first && first[first.Length - 2] == '\r' ? new[] { (byte)'\r', (byte)'\n' } : new[] { (byte)'\n' };
        for (int i = 0; i < lines.Count; i++)
        {
            all.AddRange(lines[i]);
            if (i < lines.Count - 1 && lines[i][lines[i].Length - 1] is not ((byte)'\n' or (byte)'\r')) all.AddRange(end);
        }
        return all.ToArray();
    }

    /// <summary>The same lines as <see cref="TextCompare.LinesOf"/>, with their ends.</summary>
    private static List<byte[]> Cut(byte[] bytes)
    {
        var lines = new List<byte[]>();
        for (int from = 0, i = 0; i < bytes.Length; i++)
        {
            bool isEnd = bytes[i] == '\n' || bytes[i] == '\r' && (i + 1 == bytes.Length || bytes[i + 1] != '\n');
            if (!isEnd && i < bytes.Length - 1) continue;
            var line = new byte[i + 1 - from];
            Array.Copy(bytes, from, line, 0, line.Length);
            lines.Add(line);
            from = i + 1;
        }
        return lines;
    }
}
