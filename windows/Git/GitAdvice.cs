namespace MarGibFiles.Git;

/// <summary>What makes sense to do next in a repository. One button is colored for it; no button changes its place or its meaning.</summary>
public enum GitAdvice
{
    None,
    Resolve,
    Finish,
    Pull,
    Commit,
    Push,
    /// <summary>The branch is not on the server yet.</summary>
    PushBranch
}

public static class GitAdvisor
{
    /// <summary>The first of the conditions that is true.</summary>
    public static GitAdvice For(GitStatus? status, Unfinished? unfinished, bool hasServer)
    {
        if (status?.Changes.Any(c => c.Sign == GitSign.Conflict) == true) return GitAdvice.Resolve;
        if (unfinished != null) return GitAdvice.Finish;
        if (status == null) return GitAdvice.None;
        var (ahead, behind) = status.Distance ?? (0, 0);
        if (hasServer && behind > 0) return GitAdvice.Pull;
        if (status.Changes.Count > 0) return GitAdvice.Commit;
        if (!hasServer) return GitAdvice.None;
        return ahead > 0 ? GitAdvice.Push : IsNewBranch(status) ? GitAdvice.PushBranch : GitAdvice.None;
    }

    /// <summary>There is something to send that no server has a branch for.</summary>
    public static bool IsNewBranch(GitStatus status) => status is { Distance: null, Commit: not null, Branch: not null };
}
