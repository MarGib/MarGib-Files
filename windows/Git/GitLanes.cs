namespace MarGibFiles.Git;

/// <summary>Lines of one row of the graph, each with its place from the left and its color. No line ever moves to another place.</summary>
public sealed class GitGraphRow
{
    /// <summary>The place and the color of the commit.</summary>
    public int Lane, Color;

    /// <summary>From above into the commit, from the commit down, and past it.</summary>
    public (int Lane, int Color)[] Above = new (int, int)[0], Below = new (int, int)[0], Past = new (int, int)[0];

    /// <summary>How many places the row takes.</summary>
    public int Width => Above.Concat(Below).Concat(Past).Select(l => l.Lane).Concat(new[] { Lane }).Max() + 1;
}

/// <summary>
/// Gives commits their places in the graph, in one pass from the latest to the first. A lane is open as long as it waits
/// for a commit. This needs an order in which no commit comes after its parent. The rules are the same on all three systems.
/// </summary>
public sealed class GitLanes
{
    public const int Colors = 6;
    private readonly List<(string To, int Color)?> _lanes = new();
    private readonly string _head;

    /// <param name="head">The commit of the present branch, whose line has the first color.</param>
    public GitLanes(string head) => _head = head;

    public GitGraphRow Add(string id, IReadOnlyList<string> parents)
    {
        List<(int Lane, int Color)> above = new(), below = new(), past = new();
        for (int i = 0; i < _lanes.Count; i++)
        {
            if (_lanes[i] is not { } lane) continue;
            if (lane.To != id) { past.Add((i, lane.Color)); continue; }
            above.Add((i, lane.Color));
            _lanes[i] = null;
        }
        var (place, color) = above.Count > 0 ? above[0] : Free();
        if (id == _head || above.Any(a => a.Color == 0)) color = 0;
        for (int i = 0; i < parents.Count; i++)
        {
            // The first parent stays in the lane. To one that a lane waits for already, one line is enough
            var (to, its) = (place, color);
            if (i > 0)
            {
                int waiting = _lanes.FindIndex(l => l?.To == parents[i]);
                if (waiting >= 0) { below.Add((waiting, _lanes[waiting]!.Value.Color)); continue; }
                (to, its) = Free();
            }
            if (to == _lanes.Count) _lanes.Add(null);
            _lanes[to] = (parents[i], its);
            below.Add((to, its));
        }
        while (_lanes.Count > 0 && _lanes[_lanes.Count - 1] == null) _lanes.RemoveAt(_lanes.Count - 1);
        return new GitGraphRow { Lane = place, Color = color, Above = above.ToArray(), Below = below.ToArray(), Past = past.ToArray() };
    }

    /// <summary>The first free place, with a color that nothing else has or that is at least not next to it. The first color is kept for the present branch.</summary>
    private (int Lane, int Color) Free()
    {
        int place = _lanes.IndexOf(null);
        if (place < 0) place = _lanes.Count;
        int? ColorAt(int lane) => lane >= 0 && lane < _lanes.Count ? _lanes[lane]?.Color : null;
        var colors = Enumerable.Range(0, Colors - 1).Select(n => 1 + (place + n) % (Colors - 1)).ToList();
        int color = colors.Find(c => _lanes.All(l => l?.Color != c));
        if (color == 0) color = colors.Find(c => ColorAt(place - 1) != c && ColorAt(place + 1) != c);
        return (place, color == 0 ? 1 : color);
    }
}
