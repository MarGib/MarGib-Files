namespace MarGibFiles.Git;

/// <summary>A piece of a line in the graph, from the top of a row to its middle or from there to the bottom.</summary>
public readonly struct GitLine
{
    public GitLine(int from, int to, int color, bool isTop) => (From, To, Color, IsTop) = ((short)from, (short)to, (byte)color, isTop);
    public short From { get; }
    public short To { get; }
    public byte Color { get; }
    public bool IsTop { get; }
}

/// <summary>One row of the graph.</summary>
public sealed class GitGraphRow
{
    public int Lane, Color;
    public GitLine[] Lines = new GitLine[0];

    /// <summary>How many lanes the row takes.</summary>
    public int Width;
}

/// <summary>
/// Gives commits their places in the graph, in one pass from the latest to the first. A lane is open as long as it waits
/// for a commit. This needs an order in which no commit comes after its parent.
/// </summary>
public sealed class GitLanes
{
    public const int Colors = 6;
    private readonly List<string?> _waiting = new();
    private readonly List<int> _colors = new();
    private readonly string _head;
    private int _last;

    /// <param name="head">The commit of the present branch, whose line has the first color.</param>
    public GitLanes(string head) => _head = head;

    public GitGraphRow Add(string id, IReadOnlyList<string> parents)
    {
        var lines = new List<GitLine>();
        int lane = _waiting.IndexOf(id);
        bool isNew = lane < 0;
        if (isNew) lane = Open(id);
        int width = _waiting.Count;
        int above = _colors[lane];
        if (id == _head) _colors[lane] = 0;
        int color = _colors[lane];
        for (int i = 0; i < _waiting.Count; i++)
        {
            if (_waiting[i] == null) continue;
            bool ends = _waiting[i] == id;
            if (!(isNew && i == lane)) lines.Add(new GitLine(i, ends ? lane : i, i == lane ? above : _colors[i], true));
            if (!ends) lines.Add(new GitLine(i, i, _colors[i], false));
            else if (i != lane) _waiting[i] = null;
        }
        // The first parent stays in the lane, every other one gets the first free lane
        _waiting[lane] = parents.Count > 0 ? parents[0] : null;
        if (parents.Count > 0) lines.Add(new GitLine(lane, lane, color, false));
        foreach (string parent in parents.Skip(1).Distinct())
        {
            if (parent == parents[0]) continue;
            int to = Open(parent);
            lines.Add(new GitLine(lane, to, _colors[to], false));
        }
        width = Math.Max(width, _waiting.Count);
        while (_waiting.Count > 0 && _waiting[_waiting.Count - 1] == null) { _waiting.RemoveAt(_waiting.Count - 1); _colors.RemoveAt(_colors.Count - 1); }
        return new GitGraphRow { Lane = lane, Color = color, Lines = lines.ToArray(), Width = width };
    }

    private int Open(string id)
    {
        int lane = _waiting.IndexOf(null);
        if (lane < 0) { lane = _waiting.Count; _waiting.Add(null); _colors.Add(-1); }
        _waiting[lane] = id;
        // The first color belongs to the present branch, and lanes beside one another differ
        int color = _last;
        do color = color % (Colors - 1) + 1;
        while (ColorAt(lane - 1) == color || ColorAt(lane + 1) == color);
        return Paint(lane, _last = color);
    }

    private int ColorAt(int lane) => lane >= 0 && lane < _waiting.Count && _waiting[lane] != null ? _colors[lane] : -1;

    private int Paint(int lane, int color) { _colors[lane] = color; return lane; }
}
