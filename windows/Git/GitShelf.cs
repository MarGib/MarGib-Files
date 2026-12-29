using System.IO;

namespace MarGibFiles.Git;

/// <summary>Changes that are put aside for later, which Git calls a stash. Its number changes when another program adds one, so it is always asked for by its identifier.</summary>
public sealed class GitShelved
{
    /// <summary>The subject is what the user wrote, or empty.</summary>
    public readonly GitCommit Commit;

    /// <summary>Where it was made, or empty without a branch.</summary>
    public readonly string Branch = "";

    /// <summary>The words of Git, with which it can be put back.</summary>
    internal readonly string Words;

    internal GitShelved(GitCommit commit)
    {
        (Commit, Words) = (commit, commit.Subject);
        foreach (string start in new[] { "On ", "WIP on " })
        {
            int end = Words.IndexOf(": ", StringComparison.Ordinal);
            if (!Words.StartsWith(start, StringComparison.Ordinal) || end < 0) continue;
            Branch = Words.Substring(start.Length, end - start.Length);
            if (Branch == "(no branch)") Branch = "";
            commit.Subject = start == "On " ? Words.Substring(end + 2) : "";
        }
    }

    /// <summary>The commit with files that Git did not know.</summary>
    internal string? NewFiles => Commit.Parents.Length > 2 ? Commit.Parents[2] : null;
}

public sealed partial class GitRepository
{
    private const string Shelf = "refs/stash";

    /// <summary>Data of this program about something that goes on.</summary>
    private string OwnFolder => Path.Combine(Place.Own, "margib");

    /// <summary>The file that says whose changes are in the conflict.</summary>
    private string ComingBackFile => Path.Combine(OwnFolder, "coming-back");

    /// <summary>The newest first.</summary>
    public List<GitShelved> Shelved() =>
        GitCommit.Parse(Ask("stash", "list", "-z", "--no-show-signature", "--format=%H%x1f%P%x1f%an%x1f%ae%x1f%ct%x1f%gs").Run().Text).Select(c => new GitShelved(c)).ToList();

    /// <summary>Whether something is prepared in other files than these. Git would put it aside together with them.</summary>
    public bool IsMorePrepared(IEnumerable<GitChange> chosen)
    {
        var own = new HashSet<string>(chosen.SelectMany(c => c.Paths));
        return Ask("diff", "--cached", "--name-only", "--no-renames", "--no-ext-diff", "-z", "--").Run().Text.Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries).Any(p => !own.Contains(p));
    }

    /// <summary>Puts these changes aside, or all of them. False when there was nothing to put aside.</summary>
    public bool Shelve(string words, IReadOnlyCollection<GitChange>? chosen)
    {
        CheckFinished();
        string? before = CommitAt(Shelf);
        var arguments = new List<string> { "stash", "push", "--quiet", "--include-untracked" };
        if (words.Trim().Length > 0) arguments.AddRange(new[] { "-m", words.Trim() });
        if (chosen == null)
        {
            // Git itself removes the new files then, by a path that is not meant word for word
            var call = Act(arguments.ToArray());
            call.IsLiteral = false;
            call.Run();
        }
        else if (chosen.Count == 0) return false;
        else
        {
            // Git finds no file by a name that is already gone from its list
            var moved = chosen.Where(c => c.From != null || c.Sign == GitSign.Deleted).SelectMany(c => c.Paths).ToList();
            if (moved.Count > 0) Act(new[] { "reset", "--quiet" }.Concat(FromInput).ToArray()).SendPaths(moved).Run();
            Act(arguments.Concat(FromInput).ToArray()).SendPaths(chosen.SelectMany(c => c.Paths)).Run();
        }
        return CommitAt(Shelf) != before;
    }

    /// <summary>Goes to a branch without the changes, which wait aside. When that fails too, they come back.</summary>
    public void ShelveAndSwitch(GitReference branch)
    {
        bool isDone = Shelve("", null);
        try { Switch(branch); }
        catch
        {
            if (isDone && Shelved().FirstOrDefault() is { } entry) Unshelve(entry, false);
            throw;
        }
    }

    /// <summary>Files of an entry, also those that Git did not know.</summary>
    public List<GitChange> FilesOf(GitShelved entry)
    {
        var files = Files(entry.Commit.Parents[0], entry.Commit.Id);
        if (entry.NewFiles is not { } id) return files;
        foreach (var file in Files(Nothing(), id))
        {
            file.IsUntracked = true;
            files.Add(file);
        }
        return files.OrderBy(f => f.Path, StringComparer.OrdinalIgnoreCase).ToList();
    }

    /// <summary>The two versions between which a file of an entry has changed.</summary>
    public (string Before, string After) VersionsOf(GitShelved entry, GitChange file) => file.IsUntracked && entry.NewFiles is { } id ? (Nothing(), id) : (entry.Commit.Parents[0], entry.Commit.Id);

    /// <summary>
    /// Brings the changes back. The entry goes away, unless it is to be kept or something did not fit. Gives back the
    /// files that have both versions in them now.
    /// </summary>
    public List<string> Unshelve(GitShelved entry, bool keeps)
    {
        var conflicts = Apply(entry);
        if (conflicts.Count == 0 && !keeps) DropShelved(entry);
        return conflicts;
    }

    /// <summary>Those that another operation has put aside for its own time. It is no step of the user to take back.</summary>
    private List<string> UnshelveUnseen(GitShelved entry)
    {
        var conflicts = Apply(entry);
        if (conflicts.Count == 0) Forget(entry.Commit.Id);
        return conflicts;
    }

    /// <summary>The number is asked for at the last moment.</summary>
    private void Forget(string id)
    {
        int number = Shelved().FindIndex(s => s.Commit.Id == id);
        if (number >= 0) Act("stash", "drop", "--quiet", $"stash@{{{number}}}").Run();
    }

    private List<string> Apply(GitShelved entry)
    {
        CheckFinished();
        if (Conflicts().Count > 0) throw new GitException(GitReason.Unknown);
        // Git would notice these only after it has changed the other files
        if (entry.NewFiles is { } id)
        {
            var there = Ask("ls-tree", "-r", "-z", "--name-only", "--full-tree", id).Run().Text.Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries)
                .Where(p => File.Exists(Place.Full(p)) || Directory.Exists(Place.Full(p))).ToList();
            if (there.Count > 0) throw new GitException(there, "");
        }
        try
        {
            try { Act("stash", "apply", "--quiet", "--index", entry.Commit.Id).Run(); }
            catch (GitException ex) when (ex.Reason == GitReason.Unknown && Conflicts().Count == 0)
            {
                // What was prepared does not fit any more, but the files themselves can
                Act("stash", "apply", "--quiet", entry.Commit.Id).Run();
            }
        }
        catch (GitException)
        {
            var files = Conflicts();
            if (files.Count == 0) throw;
            // Going back means all files of the entry, also those that did fit
            Directory.CreateDirectory(OwnFolder);
            File.WriteAllText(ComingBackFile, entry.Commit.Id);
            return files;
        }
        return new();
    }

    /// <summary>Files that have two versions in them.</summary>
    public List<string> Conflicts() =>
        Ask("ls-files", "--unmerged", "-z").Run().Text.Split('\0').Where(l => l.IndexOf('\t') > 0).Select(l => l.Substring(l.IndexOf('\t') + 1)).Distinct().ToList();

    /// <summary>The files of the entry whose changes did not fit.</summary>
    private List<GitChange> ComingBack()
    {
        string id = GitPlace.Read(ComingBackFile) is { } bytes ? System.Text.Encoding.UTF8.GetString(bytes).Trim() : "";
        return id.Length > 0 && Shelved().Find(s => s.Commit.Id == id) is { } entry ? FilesOf(entry) : new();
    }

    private void Unprepare(List<GitChange> files)
    {
        File.Delete(ComingBackFile);
        if (files.Count > 0) Act(new[] { "reset", "--quiet" }.Concat(FromInput).ToArray()).SendPaths(files.SelectMany(f => f.Paths)).Run();
    }

    /// <summary>After all conflicts are solved the changes stand in the files, not prepared, as they were before. The entry stays.</summary>
    private void FinishShelf() => Unprepare(ComingBack());

    /// <summary>Takes away everything that came from the entry. Its files had no other changes, or Git would have refused.</summary>
    private void AbortShelf(IGitBin bin)
    {
        var files = ComingBack();
        var known = Conflicts();
        foreach (var file in files)
            if (!file.IsUntracked && file.Sign != GitSign.New) known.Add(file.Path);
            else if (File.Exists(Place.Full(file.Path)) && !known.Contains(file.Path)) bin.Put(Place.Full(file.Path));
        var there = new HashSet<string>(Ask("ls-tree", "-r", "-z", "--name-only", "--full-tree", "HEAD").Run().Text.Split('\0'));
        // A file that both sides have added is not in the last version when only the entry has it
        foreach (string path in known.Where(p => !there.Contains(p)))
        {
            Act("rm", "--quiet", "--cached", "--ignore-unmatch").Paths(new[] { path }).Run();
            if (File.Exists(Place.Full(path))) bin.Put(Place.Full(path));
        }
        var old = known.Where(there.Contains).Distinct().ToList();
        if (old.Count > 0) Act(new[] { "restore", "--source=HEAD", "--staged", "--worktree" }.Concat(FromInput).ToArray()).SendPaths(old).Run();
        Unprepare(files);
    }

    /// <summary>Throws an entry away, with a way back.</summary>
    public void DropShelved(GitShelved entry)
    {
        if (CommitAt(Shelf) is { } before) RecordedAt(GitOperation.DropStash, Shelf, before, entry.Commit.Id, entry.Words, () => Forget(entry.Commit.Id));
    }
}
