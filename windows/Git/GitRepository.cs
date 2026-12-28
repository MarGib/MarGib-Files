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

    private List<GitPlace> Links(string root)
    {
        var list = new GitCall(this, root, GitAccess.Look, new[] { "ls-files", "--stage", "-z" }).RunUnchecked();
        var found = new List<GitPlace>();
        foreach (string line in list.Text.Split('\0'))
            if (line.StartsWith("160000 ", StringComparison.Ordinal) && line.IndexOf('\t') is > 0 and var tab
                && GitPlace.At(Path.Combine(root, line.Substring(tab + 1).Replace('/', '\\'))) is { } place) found.Add(place);
        return found;
    }

    /// <summary>Nothing may be recorded or switched in the middle of a merge that another program has begun.</summary>
    private void CheckFinished()
    {
        if (Place.Unfinished is { } what) throw new GitException(what);
    }
}
