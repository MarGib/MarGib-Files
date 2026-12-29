using System.IO;

namespace MarGibFiles.Git;

public enum GitDanger
{
    /// <summary>Files go back to what is recorded.</summary>
    Discard,
    /// <summary>Files that Git does not know are deleted.</summary>
    Clean,
    /// <summary>Files are deleted from the disk and from Git.</summary>
    Remove,
    /// <summary>The branch of a server is written over.</summary>
    Force,
    /// <summary>Branches or tags disappear from a server.</summary>
    ServerDelete,
    /// <summary>Branches of this computer are deleted or moved.</summary>
    Branch,
    Tag, Stash,
    /// <summary>Commits that a server has are written anew.</summary>
    Rewrite,
    /// <summary>The data from which Git finds lost commits.</summary>
    Rescue,
    /// <summary>Nobody knows.</summary>
    Unknown
}

/// <summary>What a typed command would take away, so that the user is told before it runs.</summary>
public sealed class GitLosses
{
    /// <summary>So many commits are read; more are only "and others".</summary>
    public const int Most = 200;

    public readonly GitDanger Danger;

    /// <summary>Files that lose changes, or that are deleted, from the folder of the repository.</summary>
    public List<string> Files = new();

    /// <summary>Files that Git does not know and would write over. They go to the Recycle Bin first.</summary>
    public List<string> Covered = new();
    public List<GitCommit> Commits = new();

    /// <summary>Branches, tags or descriptions of put aside changes.</summary>
    public List<string> Names = new();

    /// <summary>So many of the commits are on a server.</summary>
    public int Sent;

    /// <summary>Commits at which the server stands now.</summary>
    public List<string> Ends = new();

    /// <summary>It could not be found out completely.</summary>
    public bool IsUnknown;

    /// <summary>Whether it can be taken back afterwards.</summary>
    public bool CanUndo;

    /// <summary>The commit with all changes that get lost.</summary>
    internal string? Copy;

    internal GitLosses(GitDanger danger, bool canUndo = true) => (Danger, CanUndo) = (danger, canUndo);

    internal static GitLosses Unknown(GitDanger danger = GitDanger.Unknown) => new(danger, false) { IsUnknown = true };

    /// <summary>The same text for the same losses, because a yes is only good for what was shown.</summary>
    internal string Print => string.Join("\0", new[] { Danger.ToString(), Sent.ToString(), IsUnknown.ToString(), CanUndo.ToString() }.Concat(Files).Concat(new[] { "" }).Concat(Covered).Concat(new[] { "" }).Concat(Names).Concat(new[] { "" }).Concat(Ends).Concat(Commits.Select(c => c.Id)));
}

public sealed partial class GitRepository
{
    /// <summary>What a command takes away, or null when no question is needed. A command that cannot be judged is asked about as well.</summary>
    public GitLosses? Losses(GitOrder order, string folder)
    {
        if (order.IsHelp) return null;
        try { return new Here(this, folder, order).Judge(); }
        // The question of trust goes on; whatever else went wrong, nobody knows
        catch (GitException ex) when (ex.Reason != GitReason.NotTrusted) { return GitLosses.Unknown(); }
        catch (IOException) { return GitLosses.Unknown(); }
    }

    /// <summary>A copy of all changes in known files, as a commit that nothing points to yet. Null when Git cannot make one.</summary>
    private string? CopyChanges()
    {
        var answer = Act("-c", "commit.gpgsign=false", "stash", "create").AsProgram().Answer();
        string copy = answer.Text.Trim();
        // Whether it really has everything
        return answer.Code == 0 && copy.Length > 0 && Ask("diff", "--quiet", "--no-ext-diff", "--ignore-submodules=all", copy, "--").Answer().Code == 0 ? copy : null;
    }

    private static string WholeName(string name, string under) => name.StartsWith("refs/", StringComparison.Ordinal) ? name : under + name;
    private static string Without(string name, params string[] starts) => starts.FirstOrDefault(s => name.StartsWith(s, StringComparison.Ordinal)) is { } start ? name.Substring(start.Length) : name;

    /// <summary>A command in the folder in which it runs, and with the options of Git in front of it.</summary>
    private sealed class Here
    {
        private const string TagsStart = "refs/tags/";
        private static readonly string[] Names = { "--name-only", "-z", "--no-renames", "--no-ext-diff" };

        private readonly GitRepository _of;
        private readonly string _folder;
        private readonly GitOrder _order;
        private readonly GitWords _p;

        public Here(GitRepository of, string folder, GitOrder order) => (_of, _folder, _order, _p) = (of, folder, order, order.Parts);

        private GitCall Ask(params string[] arguments) => _of.Within(_folder, GitAccess.Look, _order.Before.Concat(arguments));
        private List<string> Listed(IEnumerable<string> arguments, IEnumerable<string>? within = null) =>
            Ask(arguments.Concat(within ?? new string[0]).ToArray()).Run().Text.Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries).ToList();

        /// <summary>The word "-" stands for the branch before.</summary>
        private string? Commit(string name) => _of.CommitAt(name == "-" ? "@{-1}" : name);

        private static bool IsThere(string path) => File.Exists(path) || Directory.Exists(path);

        /// <summary>A name with signs that no file can have stands for many of them.</summary>
        private bool IsThereHere(string name) => name.IndexOfAny(Path.GetInvalidPathChars()) < 0 && name.IndexOfAny(new[] { '*', '?' }) < 0 && IsThere(Path.Combine(_folder, name));

        /// <summary>Known files that differ from a commit, or from what is prepared.</summary>
        private List<string> Changed(string? from, IEnumerable<string>? within = null) =>
            Listed(new[] { "diff" }.Concat(Names).Concat(new[] { "--ignore-submodules=dirty" }).Concat(from == null ? new string[0] : new[] { from }).Concat(new[] { "--" }), within);

        private IEnumerable<string> Prepared(params string[] more) => new[] { "diff", "--cached" }.Concat(Names).Concat(more).Concat(new[] { "--" });

        /// <summary>Files on the disk that Git does not know, and that a commit has.</summary>
        private List<string> Covered(string tree, IEnumerable<string>? within = null) => Listed(Prepared("--diff-filter=D", tree), within).Where(f => File.Exists(_of.Place.Full(f))).ToList();

        private List<GitCommit> Log(IEnumerable<string> range) =>
            GitCommit.Parse(_of.Ask(new[] { "log", "-z", "--no-show-signature", "--no-color", "--encoding=UTF-8", "--max-count=" + GitLosses.Most, "--format=" + GitCommit.Fields }.Concat(range).Concat(new[] { "--" }).ToArray()).Run().Text);

        /// <summary>Commits that are left behind when the present branch goes to another one, and how many of them are sent.</summary>
        private (List<GitCommit> Commits, int Sent) Left(string from, params string[] target)
        {
            var not = new[] { from, "--not" }.Concat(target).ToList();
            var all = target.Length == 0 ? Log(new[] { from }) : Log(not);
            return (all, all.Count == 0 ? 0 : all.Count - Log(not.Concat(new[] { "--remotes" })).Count);
        }

        /// <summary>Commits that only these names lead to.</summary>
        private List<GitCommit> OnlyIn(List<string> names, params string?[] kept)
        {
            if (names.Count == 0) return new();
            IEnumerable<string> Others(string under) => names.Where(n => n.StartsWith(under, StringComparison.Ordinal)).Select(n => "--exclude=" + n).Concat(new[] { $"--glob={under}*" });
            var words = names.Concat(new[] { "--not" }).Concat(Others(HeadsStart)).Concat(Others(TagsStart)).Concat(new[] { "--remotes" }).Concat(kept.OfType<string>());
            // The present branch keeps its own commits, unless it is the one that moves
            return Log(names.Contains(_of.Present) ? words : words.Concat(new[] { "HEAD" }));
        }

        private bool IsReference(string name) => _of.TargetOf(name) != null;

        public GitLosses? Judge()
        {
            string first = _p.Plain.FirstOrDefault() ?? "";
            if (_p.Value("--output") is { } output && IsThereHere(output)) return GitLosses.Unknown();
            GitLosses? Lost(GitDanger danger) => new(danger, false);
            switch (_order.Name)
            {
                case "reset": return Reset();
                case "checkout" or "switch": return Checkout(_order.Name == "switch");
                case "restore": return Restore();
                case "clean": return Clean();
                case "push": return Push();
                case "branch": return Branch();
                case "tag": return Tag();
                case "stash": return Stash();
                case "rm": return Remove();
                case "commit" when _p.Has("", "--amend") && !_p.Has("", "--dry-run"):
                    return Commit("HEAD") is { } head && _of.IsSent(head) ? new(GitDanger.Rewrite) { Commits = Log(new[] { "--max-count=1", head }), Sent = 1 } : null;
                case "rebase" when !_p.Has("", "--continue", "--abort", "--skip", "--quit", "--show-current-patch"): return Rebase();
                case "reflog" when first is "expire" or "delete" && !_p.Has("n", "--dry-run"):
                case "gc" when _p.Has("", "--prune"):
                case "prune" when !_p.Has("n", "--dry-run"):
                case "update-ref" when _p.Has("d", "--stdin"):
                    return Lost(GitDanger.Rescue);
                case "worktree" when first == "remove" && _p.Has("f", "--force"):
                case "submodule" when first is "deinit" or "update" && _p.Has("f", "--force"):
                case "mv" or "checkout-index" or "apply" when _p.Has("f", "--force", "--unsafe-paths"):
                case "read-tree" when _p.Has("u", "--reset"):
                case "sparse-checkout" or "replace" when _p.Has("f", "--force"):
                case "archive" or "format-patch" when _p.Has("o") && _p.Plain.Count > 0 && IsThereHere(first):
                case "bundle" when _p.Plain.Count > 1 && IsThereHere(_p.Plain[1]):
                    return GitLosses.Unknown();
                default: return null;
            }
        }

        /// <summary>Adds whether there is a copy, and leaves out what loses nothing.</summary>
        private GitLosses? Discard(List<string> files, List<string> covered, List<GitCommit>? commits = null, int sent = 0)
        {
            if (files.Count + covered.Count + (commits?.Count ?? 0) == 0) return null;
            string? copy = files.Count == 0 ? null : _of.CopyChanges();
            return new(GitDanger.Discard, files.Count == 0 || copy != null) { Files = files, Covered = covered, Commits = commits ?? new(), Sent = sent, Copy = copy };
        }

        private GitLosses? Reset()
        {
            bool isHard = _p.Has("", "--hard");
            if (Commit("HEAD") is not { } head) return isHard ? GitLosses.Unknown(GitDanger.Discard) : null;
            if (_p.Paths?.Count > 0 || _p.Plain.Count > 1 || Commit(_p.Plain.FirstOrDefault() ?? "HEAD") is not { } to) return null;
            var (commits, sent) = Left(head, to);
            if (!isHard && !_p.Has("", "--merge")) return sent > 0 ? new(GitDanger.Rewrite) { Commits = commits, Sent = sent } : null;
            return Discard(isHard ? Changed("HEAD") : Listed(Prepared("HEAD")), Covered(to), commits, sent);
        }

        private GitLosses? Checkout(bool isSwitch)
        {
            string? created = isSwitch ? _p.Value("-C", "--force-create") : _p.Value("-B");
            bool isForced = _p.Has("f", "--force", "--discard-changes");
            if (created != null && !isForced && WholeName(created, HeadsStart) is var name && IsReference(name))
            {
                // The branch with this name goes somewhere else
                var commits = OnlyIn(new() { name }, Commit(_p.Plain.FirstOrDefault() ?? "HEAD"));
                if (commits.Count > 0) return new(GitDanger.Branch) { Names = { created }, Commits = commits };
            }
            if (_p.Has("", "--pathspec-from-file")) return GitLosses.Unknown(GitDanger.Discard);
            string? tree = _p.Plain.Count > 0 ? Commit(_p.Plain[0]) : null;
            var files = isSwitch || created != null || _p.Has("bdt", "--orphan", "--detach", "--track") ? new()
                : _p.Paths ?? (tree != null ? _p.Plain.Skip(1).ToList()
                // The branch of a server with this name is meant when there is no such file
                : _p.Plain.Count == 1 && !IsThereHere(_p.Plain[0]) && _p.Plain[0].IndexOfAny(new[] { '*', '?', ':', '[' }) < 0 ? new() : _p.Plain);
            if (files.Count > 0) return FromTree(tree, files);
            return isForced ? Discard(Changed("HEAD"), tree == null ? new() : Covered(tree)) : null;
        }

        /// <summary>Files that are taken from a commit, or from what is prepared.</summary>
        private GitLosses? FromTree(string? tree, List<string> within)
        {
            if (tree == null) return Discard(Changed(null, within), new());
            var different = new HashSet<string>(Changed(tree, within));
            return Discard(Changed("HEAD", within).Where(different.Contains).ToList(), Covered(tree, within));
        }

        private GitLosses? Restore()
        {
            bool isStaged = _p.Has("S", "--staged");
            if (isStaged && !_p.Has("W", "--worktree")) return null;
            if (_p.Has("", "--pathspec-from-file")) return GitLosses.Unknown(GitDanger.Discard);
            if (_p.All.Count == 0) return null;
            string? source = _p.Value("-s", "--source") ?? (isStaged ? "HEAD" : null);
            return FromTree(source == null ? null : Commit(source) ?? source, _p.All);
        }

        private GitLosses? Clean()
        {
            if (_p.Has("n", "--dry-run") || !_p.Has("f", "--force") && _of.Ask("config", "--type=bool", "--get", "clean.requireForce").Answer().Text.Trim() != "false") return null;
            // With --quiet nothing is listed
            var losses = new GitLosses(GitDanger.Clean, false) { IsUnknown = _p.Has("q", "--quiet") };
            const string start = "Would remove ";
            foreach (string line in Ask(new[] { "-c", "core.quotePath=false", "clean", "-n" }.Concat(_order.Rest).ToArray()).Run().Text.Split('\n'))
            {
                if (!line.StartsWith(start, StringComparison.Ordinal)) continue;
                // No name in Windows has signs that Git would write in another way
                string? file = line[start.Length] == '"' ? null : _of.Place.Relative(Path.GetFullPath(Path.Combine(_folder, line.Substring(start.Length).TrimEnd('/'))));
                if (file is { Length: > 0 }) losses.Files.Add(file);
                else losses.IsUnknown = true;
            }
            return losses.Files.Count > 0 || losses.IsUnknown ? losses : null;
        }

        private GitLosses? Remove()
        {
            // Where Git refuses, there is nothing to ask about
            if (_p.Has("n", "--cached", "--dry-run") || Ask(new[] { "rm", "-n" }.Concat(_order.Rest).ToArray()).Answer().Code != 0) return null;
            if (_p.Has("", "--pathspec-from-file")) return GitLosses.Unknown(GitDanger.Remove);
            var files = Listed(new[] { "ls-files", "-z", "--full-name", "--" }, _p.All).Where(f => IsThere(_of.Place.Full(f))).ToList();
            return files.Count > 0 ? new(GitDanger.Remove) { Files = files } : null;
        }

        private GitLosses? Rebase()
        {
            if (Commit(_p.Plain.Count > 1 ? _p.Plain[1] : "HEAD") is not { } head) return null;
            var (commits, sent) = (new List<GitCommit>(), 0);
            if (_p.Has("", "--root")) (commits, sent) = Left(head);
            else if (Commit(_p.Plain.FirstOrDefault() ?? "@{upstream}") is not { } to) return null;
            // Nothing is written anew when the branch stands on the other one already
            else if (_of.Parting(to, head) != to || _p.Has("f", "--force-rebase", "--no-ff", "--onto")) (commits, sent) = Left(head, to);
            return sent > 0 ? new(GitDanger.Rewrite) { Commits = commits, Sent = sent } : null;
        }

        private GitLosses? Stash()
        {
            string first = _p.Plain.FirstOrDefault() ?? "";
            if (first is not ("clear" or "drop")) return null;
            var names = _of.Shelved().Select(e => e.Words).ToList();
            if (first == "drop")
            {
                string which = _p.Plain.Count > 1 ? _p.Plain[1] : "0";
                if (which.StartsWith("stash@{", StringComparison.Ordinal)) which = which.Substring(7).TrimEnd('}');
                if (!int.TryParse(which, out int n) || n < 0 || n >= names.Count) return null;
                names = new() { names[n] };
            }
            return names.Count > 0 ? new(GitDanger.Stash) { Names = names } : null;
        }

        private GitLosses? Tag()
        {
            bool isDeleted = _p.Has("d", "--delete");
            if (!isDeleted && !_p.Has("f", "--force")) return null;
            var names = _p.Plain.Take(isDeleted ? int.MaxValue : 1).Select(n => WholeName(n, TagsStart)).Where(IsReference).ToList();
            if (names.Count == 0) return null;
            var commits = OnlyIn(names, isDeleted ? null : Commit(_p.Plain.Count > 1 ? _p.Plain[1] : "HEAD"));
            return isDeleted || commits.Count > 0 ? new(GitDanger.Tag) { Names = names.Select(n => Without(n, TagsStart)).ToList(), Commits = commits } : null;
        }

        private GitLosses? Branch()
        {
            // What is remembered of a server comes back with the next fetch
            if (_p.Has("r", "--remotes")) return null;
            bool isForced = _p.Has("f", "--force"), isDeleted = _p.Short.Contains('D') || isForced && _p.Has("d", "--delete");
            var names = new List<string>();
            string? kept = null;
            if (isDeleted) names = _p.Plain;
            else if (_p.Plain.Count == 0) return null;
            else if (_p.Has("MC") || isForced && _p.Has("mc", "--move", "--copy"))
            {
                names.Add(_p.Plain[_p.Plain.Count - 1]);
                // The one that takes the name stays
                kept = Commit(_p.Plain.Count > 1 ? _p.Plain[0] : "HEAD");
            }
            else if (isForced && !_p.Has("", "--list"))
            {
                names.Add(_p.Plain[0]);
                kept = Commit(_p.Plain.Count > 1 ? _p.Plain[1] : "HEAD");
            }
            names = names.Select(n => WholeName(n, HeadsStart)).Where(IsReference).ToList();
            var commits = OnlyIn(names, kept);
            return isDeleted && names.Count > 0 || commits.Count > 0 ? new(GitDanger.Branch) { Names = names.Select(n => Without(n, HeadsStart)).ToList(), Commits = commits } : null;
        }

        private GitLosses? Push()
        {
            bool isLease = _p.Has("", "--force-with-lease"), isMirror = _p.Has("", "--mirror"), isWhole = isMirror || _p.Has("", "--prune"), isDeleted = _p.Has("d", "--delete");
            bool isForced = isLease || _p.Short.Contains('f') || _p.Long.Any(l => l.Length > 2 && "--force".StartsWith(l, StringComparison.Ordinal));
            var pushed = _p.Plain.Skip(1).ToList();
            if (_p.Has("n", "--dry-run") || !isForced && !isWhole && !isDeleted && !pushed.Any(w => w[0] is '+' or ':')) return null;
            var config = _of.Place.Config;
            string present = _of.Place.Head.Branch ?? "", server = _p.Plain.FirstOrDefault() ?? _p.Value("--repo") ?? config.RemoteFor(present)?.Name ?? "", known = $"refs/remotes/{server}/";
            var all = _of.Ask("for-each-ref", "--format=%(refname)", known, HeadsStart).Run().Text.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries).Where(l => !l.EndsWith("/HEAD", StringComparison.Ordinal)).ToList();
            List<string> Under(string start) => all.Where(n => n.StartsWith(start, StringComparison.Ordinal)).Select(n => n.Substring(start.Length)).ToList();
            var (heads, there) = (Under(HeadsStart), Under(known));

            // What goes where: the commit here, or nothing for a deletion
            var moves = new List<(string? From, string To)>();
            var gone = new List<string>();
            bool isUnknown = !config.Remotes.Any(r => r.Name == server);
            foreach (string typed in pushed)
            {
                bool isPlus = typed[0] == '+';
                string word = isPlus ? typed.Substring(1) : typed;
                isUnknown |= word.Contains("*");
                int at = word.IndexOf(':');
                if (at == 0 && word.Length > 1) gone.Add(word.Substring(1));
                else if (at == 0) continue;
                else if (isDeleted) gone.Add(word);
                else if (!isForced && !isPlus) continue;
                else if (at > 0) moves.Add((Commit(word.Substring(0, at)), word.Substring(at + 1)));
                else moves.Add((Commit(word), word == "HEAD" ? present : word));
            }
            if (isWhole) gone.AddRange(there.Except(heads));
            if (isMirror || isForced && _p.Has("", "--all", "--branches")) moves.AddRange(heads.Select(h => (Commit(HeadsStart + h), h)));
            else if (isForced && pushed.Count == 0 && !isWhole && present.Length > 0) moves.Add((Commit("HEAD"), config.Upstream(present) is var (remote, to) && remote == server ? to : present));
            bool isDeleting = gone.Count > 0 || isMirror;
            if (!isDeleting && moves.Count == 0) return isUnknown && (isForced || isWhole) ? GitLosses.Unknown(GitDanger.Force) : null;

            var losses = new GitLosses(isDeleting ? GitDanger.ServerDelete : GitDanger.Force, false) { IsUnknown = isUnknown };
            string Tracked(string name) => known + Without(name, HeadsStart);
            foreach (string name in gone)
            {
                losses.Names.Add(Without(name, HeadsStart, TagsStart));
                if (Commit(Tracked(name)) is { } end) losses.Ends.Add(end);
            }
            var moved = new HashSet<string>(gone.Concat(moves.Select(m => m.To)).Select(n => Without(n, HeadsStart)));
            // What still leads to a commit after the command: the other branches of the server and what is sent
            var kept = there.Where(n => !moved.Contains(n)).Select(Tracked).Concat(moves.Select(m => m.From).OfType<string>()).ToList();
            foreach (var (from, to) in moves)
            {
                if (!isDeleting) losses.Names.Add(Without(to, HeadsStart));
                // Nothing is known about a branch that was never fetched; with a lease Git finds out itself
                if (Commit(Tracked(to)) is not { } end) losses.IsUnknown |= !isLease;
                else if (from != end) losses.Ends.Add(end);
            }
            if (losses.Ends.Count > 0) losses.Commits = Log(losses.Ends.Concat(new[] { "--not" }).Concat(kept));
            // With a lease Git itself makes sure that nothing unseen gets lost
            return isDeleting || losses.Commits.Count > 0 || !isLease ? losses : null;
        }
    }
}
