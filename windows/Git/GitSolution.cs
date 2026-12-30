using MarGibFiles.Editing;

namespace MarGibFiles.Git;

/// <summary>What was decided about one conflict.</summary>
public enum GitDecision
{
    None, Mine, Other, Both,
    /// <summary>The user has written it.</summary>
    Own
}

/// <summary>One conflict and its place in the three texts.</summary>
public sealed class GitSpot
{
    public readonly GitPiece Piece;

    /// <summary>Lines in both versions, which are filled up to the same length.</summary>
    public readonly int SideFrom, SideTo;

    /// <summary>Lines of the result. They move with everything that is written.</summary>
    public int From { get; internal set; }
    public int To { get; internal set; }
    public GitDecision Decision { get; internal set; }

    /// <summary>Goes to the end of the file, where the last line may have no end.</summary>
    internal readonly bool IsLast;

    internal GitSpot(GitPiece piece, int sideFrom, int sideTo, int from, bool isLast) => (Piece, SideFrom, SideTo, From, IsLast) = (piece, sideFrom, sideTo, from, isLast);
}

/// <summary>
/// The two versions of a text with conflicts, and what becomes of it. The result begins with both versions, one after
/// the other, and can be written like any other text; what was decided is seen from it, also after something was undone.
/// </summary>
public sealed class GitSolution
{
    public readonly TextDocument Document;
    public readonly List<GitSpot> Spots = new();

    /// <summary>Lines of mine and of the other one, at the same height.</summary>
    public readonly List<DiffLine> Mine = new(), Other = new();

    /// <summary>The result as it was before the last change.</summary>
    private readonly List<string> _lines;

    /// <summary>What was decided, and where, after each change that can be undone.</summary>
    private readonly Dictionary<object, (int From, int To, GitDecision Decision)[]> _past = new();
    private readonly object _start = new();
    private object _now;

    public GitSolution(IReadOnlyList<GitPiece> pieces)
    {
        var text = new System.Text.StringBuilder();
        int line = 0;
        for (int i = 0; i < pieces.Count; i++)
        {
            var piece = pieces[i];
            string[] mine = Lines(piece.Same ?? piece.Mine), other = piece.Same != null ? mine : Lines(piece.Other);
            int from = Mine.Count, height = Math.Max(mine.Length, other.Length);
            foreach (var (side, lines, isMine) in new[] { (Mine, mine, true), (Other, other, false) })
            {
                int number = side.FindLast(l => l.Kind == LineKind.Same) is { } last ? (last.Old ?? last.New)!.Value : 0;
                for (int n = 0; n < height; n++)
                    side.Add(n >= lines.Length ? new DiffLine { Kind = LineKind.None } : new DiffLine { Kind = LineKind.Same, Text = lines[n], Old = isMine ? number + n + 1 : null, New = isMine ? null : number + n + 1 });
            }
            string put = piece.Same ?? piece.Both;
            if (piece.Same == null) Spots.Add(new GitSpot(piece, from, from + height, line, i == pieces.Count - 1));
            text.Append(put);
            line += Lines(put).Length;
            if (piece.Same == null) Spots[Spots.Count - 1].To = line;
        }
        Document = new TextDocument(text.ToString());
        _lines = Document.Lines(0, Document.Count).ToList();
        foreach (var spot in Spots.Where(s => s.IsLast)) spot.To = Document.Count;
        _now = _start;
        Keep();
        Document.Changed += Move;
    }

    private void Keep() => _past[_now] = Spots.Select(s => (s.From, s.To, s.Decision)).ToArray();

    /// <summary>What is written into the file, with simple ends of lines.</summary>
    public string Text => Document.GetText().Replace("\r\n", "\n");

    /// <summary>Something is decided everywhere.</summary>
    public bool IsDone => Spots.All(s => s.Decision != GitDecision.None);

    private static string[] Lines(string text) => text.Length == 0 ? new string[0] : (text[text.Length - 1] == '\n' ? text.Substring(0, text.Length - 1) : text).Split('\n');

    private string TextOf(GitSpot spot) =>
        spot.IsLast ? Document.GetText(new Place(spot.From, 0), Document.End, "\n") : string.Concat(Document.Lines(spot.From, spot.To - spot.From).Select(l => l + "\n"));

    /// <summary>Reads from the text what was decided.</summary>
    public void Look()
    {
        foreach (var spot in Spots)
        {
            string text = TextOf(spot);
            if (text == (spot.Decision switch { GitDecision.Mine => spot.Piece.Mine, GitDecision.Other => spot.Piece.Other, GitDecision.Own => null, _ => spot.Piece.Both })) continue;
            spot.Decision = text == spot.Piece.Mine ? GitDecision.Mine : text == spot.Piece.Other ? GitDecision.Other : text == spot.Piece.Both ? GitDecision.None : GitDecision.Own;
        }
        Keep();
    }

    /// <summary>Puts one version, or both, in the places of these conflicts.</summary>
    public void Decide(IReadOnlyCollection<GitSpot> spots, GitDecision decision)
    {
        Document.Do(() =>
        {
            foreach (var spot in spots)
            {
                string text = decision switch { GitDecision.Mine => spot.Piece.Mine, GitDecision.Other => spot.Piece.Other, _ => spot.Piece.Both };
                spot.Decision = decision;
                if (TextOf(spot) == text) continue;
                if (spot.IsLast) Document.Replace(new Place(spot.From, 0), Document.End, text);
                else Document.ReplaceLines(spot.From, spot.To - spot.From, Lines(text));
            }
        });
        Look();
    }

    /// <summary>The places follow a change of the text.</summary>
    private void Move(int first, int removed, int added)
    {
        var last = _now;
        _now = Document.LastChange ?? _start;
        if (_now != last && _past.TryGetValue(_now, out var known)) foreach (var (spot, was) in Spots.Zip(known, (s, w) => (s, w))) (spot.From, spot.To, spot.Decision) = was;
        else Follow(first, removed, added);
        _lines.RemoveRange(first, removed);
        _lines.InsertRange(first, Document.Lines(first, added));
        Keep();
    }

    private void Follow(int first, int removed, int added)
    {
        int Same(bool fromEnd, int most)
        {
            int n = 0;
            while (n < most && n < added && (fromEnd ? _lines[first + removed - 1 - n] == Document[first + added - 1 - n] : _lines[first + n] == Document[first + n])) n++;
            return n;
        }
        int end = first + removed, by = added - removed;
        foreach (var spot in Spots)
        {
            // Whole lines without any others come only from a decision, or from taking it back
            bool grows = removed == 0 && first >= spot.From && first == spot.To;
            if (spot.From > first) spot.From = spot.From >= end ? spot.From + by : first + Same(false, spot.From - first);
            if (grows) spot.To += by;
            else if (spot.To > first) spot.To = spot.To >= end ? spot.To + by : first + added - Same(true, end - spot.To);
            if (spot.IsLast) (spot.From, spot.To) = (Math.Min(spot.From, Document.Count - 1), Document.Count);
            else spot.To = Math.Max(spot.From, spot.To);
        }
    }
}
