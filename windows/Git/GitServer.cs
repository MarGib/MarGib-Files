namespace MarGibFiles.Git;

/// <summary>Where the present branch is sent to.</summary>
public sealed class GitTarget
{
    public string Remote = "", Branch = "";

    /// <summary>The branch was not sent before.</summary>
    public bool IsNew;
}

/// <summary>Speaks with the server, and only when the user asks for it. Git logs in by itself; this program never sees a password.</summary>
public sealed partial class GitRepository
{
    /// <summary>The output of "git push --porcelain" for one branch: true when something was sent, false when the server had everything.</summary>
    public static bool? ParsePush(string output)
    {
        foreach (string line in output.Split('\n'))
        {
            var parts = line.TrimEnd('\r').Split('\t');
            if (parts.Length < 3) continue;
            switch (parts[0])
            {
                case "!": throw new GitException(parts[2].Contains("(fetch first)") || parts[2].Contains("(non-fast-forward)") ? GitReason.Behind : GitReason.Refused, parts[2]);
                case "=": return false;
                case " " or "*" or "+" or "-": return true;
            }
        }
        return null;
    }

    /// <summary>Null without a branch or without a server.</summary>
    public GitTarget? Target()
    {
        var config = Place.Config;
        string branch = Branch();
        if (branch.Length == 0) return null;
        if (config.Upstream(branch) is var (remote, name)) return new GitTarget { Remote = remote, Branch = name };
        return config.RemoteFor(branch) is { } first ? new GitTarget { Remote = first.Name, Branch = branch, IsNew = true } : null;
    }

    /// <summary>Asks the server what is new, and changes no files.</summary>
    public void Fetch(CancellationToken cancel, Action<GitProgress>? onProgress = null)
    {
        if (Place.Config.RemoteFor(Branch()) is not { } remote) throw new GitException(GitReason.NoServer);
        var call = Act("fetch", "--progress", "--no-recurse-submodules", "--", remote.Name);
        (call.Cancel, call.OnProgress) = (cancel, onProgress);
        call.Run();
    }

    /// <summary>Gets what is new on the server. When both sides have something new, no file changes.</summary>
    public void Pull(CancellationToken cancel, Action<GitProgress>? onProgress = null)
    {
        CheckFinished();
        if (Target() is not { IsNew: false }) throw new GitException(GitReason.NoServer);
        Fetch(cancel, onProgress);
        cancel.ThrowIfCancellationRequested();
        // From here on it is not stopped, so files are never left half changed
        Recorded(GitOperation.Pull, () => Act("merge", "--quiet", "--ff-only", "--no-stat", "@{upstream}").Run());
    }

    /// <summary>Sends commits of the present branch. What the server has and this computer has not is never overwritten.</summary>
    /// <returns>False when the server already had everything.</returns>
    public bool Push(CancellationToken cancel, Action<GitProgress>? onProgress = null)
    {
        if (Target() is not { } target) throw new GitException(GitReason.NoServer);
        return Send(target.IsNew ? new[] { "--set-upstream" } : new string[0], target.Remote, "HEAD:refs/heads/" + target.Branch, cancel, onProgress);
    }

    /// <summary>Removes a branch from the server. The name is the one there, without the name of the server.</summary>
    public void DeleteOnServer(string remote, string name, CancellationToken cancel, Action<GitProgress>? onProgress = null) =>
        Send(new[] { "--delete" }, remote, "refs/heads/" + name, cancel, onProgress);

    /// <returns>False when the server had the tag already.</returns>
    public bool SendTag(string name, CancellationToken cancel, Action<GitProgress>? onProgress = null)
    {
        if (Place.Config.RemoteFor(Branch()) is not { } remote) throw new GitException(GitReason.NoServer);
        return Send(new string[0], remote.Name, $"refs/tags/{name}:refs/tags/{name}", cancel, onProgress);
    }

    private bool Send(string[] how, string remote, string what, CancellationToken cancel, Action<GitProgress>? onProgress)
    {
        var call = Act(new[] { "push", "--porcelain", "--progress", "--no-recurse-submodules" }.Concat(how).Concat(new[] { "--", remote, what }).ToArray());
        (call.Cancel, call.OnProgress) = (cancel, onProgress);
        var answer = call.Answer();
        try
        {
            if (ParsePush(answer.Text) is { } sent && answer.Code == 0) return sent;
        }
        catch (GitException ex) { throw new GitException(ex.Reason, GitAddress.Clean($"{ex.Message}\n{answer.Errors}".Trim())); }
        // A hook on this computer says no before there is any answer
        if (GitProgram.ReasonOf(answer.Errors) == GitReason.Unknown && answer.Errors.Contains("failed to push some refs")) throw new GitException(GitReason.Refused, GitAddress.Clean(answer.Errors.Trim()));
        throw answer.Problem();
    }
}
