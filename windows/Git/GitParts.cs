using System.IO;

namespace MarGibFiles.Git;

/// <summary>A file that is recorded only in part.</summary>
public sealed class GitChosen
{
    public GitChange Change = new();

    /// <summary>Both versions as the user has seen them.</summary>
    public GitPair Seen = new();

    /// <summary>Numbers of the parts, from 0, as <see cref="GitComparison.Parts"/> counts them.</summary>
    public HashSet<int> Parts = new();
}

/// <summary>Whether the last commit can be corrected.</summary>
public enum GitLast
{
    None,
    Free,
    Sent,
    /// <summary>It joins two branches.</summary>
    Merge
}

/// <summary>Records only some parts of a file, and corrects the last commit.</summary>
public sealed partial class GitRepository
{
    /// <summary>What the correction of the last commit would begin with.</summary>
    public (GitLast Last, string Words) LastCommit()
    {
        if (CommitAt("HEAD") is not { } id) return (GitLast.None, "");
        string text = Ask("log", "--max-count=1", "--no-show-signature", "--no-color", "--encoding=UTF-8", "--format=%P%n%B", id, "--").Run().Text;
        int end = text.IndexOf('\n');
        if (text.IndexOf(' ', 0, end) >= 0) return (GitLast.Merge, "");
        return IsSent(id) ? (GitLast.Sent, "") : (GitLast.Free, text.Substring(end).Trim());
    }

    /// <summary>
    /// Whether single parts of a file can be chosen. Not of files that are new or renamed, nor where Git keeps something
    /// else than what stands on the disk.
    /// </summary>
    public bool HasParts(GitChange change, GitPair pair)
    {
        if (change.Sign != GitSign.Changed || change.From != null || change.IsPartlyPrepared || change.IsFolder || pair.IsBinary || pair.Before == null || pair.After == null) return false;
        if (new[] { pair.Before, pair.After }.Any(b => b.Length > 1 && (b[0], b[1]) is (0xFF, 0xFE) or (0xFE, 0xFF))) return false;
        var said = Ask("check-attr", "-z", "filter", "working-tree-encoding", "ident").Paths(new[] { change.Path }).Run().Text.Split('\0');
        return said.Where((_, i) => i % 3 == 2).All(v => v is "unspecified" or "unset");
    }

    /// <summary>Records whole files together with parts of others. The files on the disk are not touched.</summary>
    /// <param name="amends">The last commit is corrected, also with nothing but other words.</param>
    public void Commit(string message, IReadOnlyCollection<GitChange> whole, IReadOnlyCollection<GitChosen> chosen, bool amends)
    {
        if (amends && LastCommit().Last != GitLast.Free) throw new GitException(GitReason.Unknown);
        // Git keeps them no more, but they are still on the disk, where a commit would find them again
        var dropped = whole.Where(c => c.Sign == GitSign.Deleted && File.Exists(Place.Full(c.Path))).ToList();
        if (chosen.Count == 0 && !amends && dropped.Count == 0)
        {
            Commit(message, whole);
            return;
        }
        CheckFinished();
        if (message.Trim().Length == 0 || !amends && whole.Count + chosen.Count == 0) throw new GitException(GitReason.Unknown);
        var arguments = new List<string> { "-c", "user.useConfigOnly=true", "commit", "--quiet", "--cleanup=whitespace", "--message=" + message.Replace("\r\n", "\n") };
        if (amends) arguments.Add("--amend");
        var operation = amends ? GitOperation.Amend : GitOperation.Commit;
        if (whole.Count + chosen.Count == 0)
        {
            Recorded(operation, () => Act(arguments.Concat(new[] { "--only" }).ToArray()).Run());
            return;
        }
        Check(GitAccess.Change);
        string index = Path.Combine(Place.Own, "margib-index");
        try
        {
            // Made from the usual list, so that Git need not read all files again
            string usual = Path.Combine(Place.Own, "index");
            if (File.Exists(usual)) File.Copy(usual, index, true);
            Act(CommitAt("HEAD") != null ? new[] { "read-tree", "-m", "HEAD" } : new[] { "read-tree", "--empty" }).In(index).Run();
            var kept = whole.Except(dropped).SelectMany(c => c.Paths).ToList();
            if (kept.Count > 0) Act(new[] { "add", "--force" }.Concat(FromInput).ToArray()).In(index).SendPaths(kept).Run();
            if (dropped.Count > 0) Act(new[] { "rm", "--quiet", "--cached", "--force" }.Concat(FromInput).ToArray()).In(index).SendPaths(dropped.Select(c => c.Path)).Run();
            if (chosen.Count > 0) Act("update-index", "-z", "--index-info").In(index).Send(string.Concat(chosen.Select(WritePart))).Run();
            Recorded(operation, () => Act(arguments.ToArray()).In(index).Run());
        }
        finally
        {
            foreach (string file in new[] { index, index + ".lock" })
                try { File.Delete(file); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
        // Otherwise the usual list would seem to take the recorded parts back
        Act(new[] { "reset", "--quiet" }.Concat(FromInput).ToArray()).SendPaths(whole.Concat(chosen.Select(c => c.Change)).SelectMany(c => c.Paths)).Run();
    }

    /// <summary>Gives Git the content with only the chosen parts, and tells how it stands in a list of files.</summary>
    private string WritePart(GitChosen file)
    {
        var now = Read("HEAD", null, file.Change);
        static bool Same(byte[]? a, byte[]? b) => a != null && b != null && a.SequenceEqual(b);
        if (!Same(now.Before, file.Seen.Before) || !Same(now.After, file.Seen.After) || !HasParts(file.Change, now)) throw GitException.Changed(file.Change.Path);
        string mode = Ask("ls-tree", "--full-tree", "HEAD").Paths(new[] { file.Change.Path }).Run().Text.Split(' ')[0];
        // With the path Git writes the ends of lines as it always does for this file
        string id = Act("hash-object", "-w", "--stdin", "--path=" + file.Change.Path).Send(GitComparison.Choose(now.Before!, now.After!, file.Parts)).Run().Text.Trim();
        return $"{mode} {id}\t{file.Change.Path}\0";
    }
}
