using System.IO;

namespace MarGibFiles.Git;

/// <summary>
/// A repository together with the program that works on it. Before every call its settings are looked at again.
/// All methods wait for Git, so they are called in the background.
/// </summary>
public sealed partial class GitRepository
{
    public readonly GitPlace Place;
    internal readonly GitProgram Program;
    private readonly GitTrusted _trusted;

    public GitRepository(GitPlace place, GitProgram program, GitTrusted trusted) => (Place, Program, _trusted) = (place, program, trusted);

    /// <summary>Reads and leaves no trace, so it never stands in the way of another program.</summary>
    private GitCall Ask(params string[] arguments) => new(this, Place.Root, GitAccess.Look, arguments);

    /// <summary>Changes something, or speaks with the server.</summary>
    private GitCall Act(params string[] arguments) => new(this, Place.Root, GitAccess.Change, arguments);

    private static readonly string[] FromInput = { "--pathspec-from-file=-", "--pathspec-file-nul" };

    /// <summary>Fails with what was found when Git may not be run here before the user agrees.</summary>
    /// <param name="forChange">Hooks and repositories near this one count as well.</param>
    public void Check(bool forChange) => Check(forChange ? GitAccess.Change : GitAccess.Look);

    internal void Check(GitAccess access)
    {
        var found = GitTrust.Look(Place);
        if (found.Count > 0 && !_trusted.Has(Place, found)) throw new GitException(found);
        if (access == GitAccess.Look) return;
        int settings = found.Count;
        found.AddRange(GitTrust.Hooks(Place));
        foreach (var near in Near()) found.AddRange(GitTrust.LookNear(near));
        if (found.Count > settings && !_trusted.Has(Place, found)) throw new GitException(found);
    }

    /// <summary>After a yes to what <see cref="Check(bool)"/> has found.</summary>
    public void Trust(List<GitFound> found) => _trusted.Add(Place, found);

    /// <summary>
    /// Repositories inside of this one, and those on this computer that stand in for a server. A change can make Git
    /// work in them as well, and run programs from their settings.
    /// </summary>
    private List<GitPlace> Near()
    {
        var all = new List<GitPlace>();
        var waiting = new Stack<GitPlace>(Links(Place.Root));
        while (waiting.Count > 0)
        {
            var next = waiting.Pop();
            if (all.Contains(next)) continue;
            all.Add(next);
            // Inside of an unusual one nothing is run, and it will be asked about anyway
            if (GitTrust.Look(next).Count > 0) continue;
            foreach (var inside in Links(next.Root)) waiting.Push(inside);
        }
        foreach (string url in Place.Config.Addresses)
        {
            var address = GitAddress.From(url);
            if (address.Kind != ServerKind.Folder) continue;
            try
            {
                string folder = Path.GetFullPath(Path.Combine(Place.Root, address.Name));
                if ((GitPlace.At(folder) ?? GitPlace.Bare(folder)) is { } server) all.Add(server);
            }
            catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException) { }
        }
        return all;
    }

    /// <summary>Folders with repositories inside of a folder, as long as its list of files stays the same.</summary>
    private static readonly System.Collections.Concurrent.ConcurrentDictionary<string, (long Time, long Size, string[] Paths)> KnownLinks = new(StringComparer.OrdinalIgnoreCase);

    private List<GitPlace> Links(string root)
    {
        if (GitPlace.At(root) is not { } place) return new();
        var index = new FileInfo(Path.Combine(place.Own, "index"));
        var (time, size) = index.Exists ? (index.LastWriteTimeUtc.Ticks, index.Length) : (0, 0);
        // Two changes in one moment could not be told apart. Some disks only know whole seconds, and FAT every second one.
        bool isSettled = DateTime.UtcNow.Ticks - time > (time % TimeSpan.TicksPerSecond == 0 ? 3 * TimeSpan.TicksPerSecond : 50 * TimeSpan.TicksPerMillisecond);
        if (!KnownLinks.TryGetValue(root, out var known) || (known.Time, known.Size) != (time, size) || !isSettled) KnownLinks[root] = known = (isSettled ? time : -1, size, ReadLinks(root));
        return known.Paths.Select(p => GitPlace.At(Path.Combine(root, p))).OfType<GitPlace>().ToList();
    }

    private string[] ReadLinks(string root)
    {
        var list = new GitCall(this, root, GitAccess.Look, new[] { "ls-files", "--stage", "-z" }).RunUnchecked();
        var found = new List<string>();
        foreach (string line in list.Text.Split('\0'))
            if (line.StartsWith("160000 ", StringComparison.Ordinal) && line.IndexOf('\t') is > 0 and var tab) found.Add(line.Substring(tab + 1).Replace('/', '\\'));
        return found.ToArray();
    }

    /// <summary>Nothing may be recorded or switched in the middle of a merge that another program has begun.</summary>
    private void CheckFinished()
    {
        if (Place.Unfinished is { } what) throw new GitException(what);
    }
}
