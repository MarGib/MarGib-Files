using static MarGibFiles.Git.GitWords;

namespace MarGibFiles.Git;

public enum GitSuggested { Command, Option, Branch, ServerBranch, Tag, Server, Shelved, File }

/// <summary>Something that can come next in a command that is being typed.</summary>
public sealed class GitSuggestion
{
    public GitSuggested Kind;
    public string Name = "";

    /// <summary>The key of a text that says what it is for; or else who made the last commit and when; or else a text as it is.</summary>
    public string? Key, Text;
    public GitReference? Last;

    /// <summary>Where the typed text stands in the name.</summary>
    public int Found, FoundLength;

    /// <summary>The whole line after it was taken.</summary>
    public string Line = "";
}

/// <summary>What the window knows already, so that suggestions take only moments.</summary>
public sealed class GitKnown
{
    public GitCommands Names = new();
    public GitReferences References = new(new());

    /// <summary>Changed files, from the folder of the repository.</summary>
    public List<string> Changed = new();

    /// <summary>Descriptions of put aside changes, the newest first.</summary>
    public List<string> Shelf = new();

    /// <summary>How often the user has typed a command.</summary>
    public Dictionary<string, int> Counts = new();

    // Git needs a moment for these in a large repository, so they are asked for once
    private readonly Dictionary<string, List<string>> _options = new();
    private readonly object _lock = new();
    private (string Folder, string[] Names)? _files;

    /// <summary>The files may be others now.</summary>
    public void ForgetFiles() { lock (_lock) _files = null; }

    /// <summary>All files that Git knows under a folder, by the names that they have from there.</summary>
    internal string[] Files(string folder, Func<string[]> read)
    {
        lock (_lock)
        {
            if (_files is not { } kept || kept.Folder != folder) _files = kept = (folder, read());
            return kept.Names;
        }
    }

    internal List<string> Options(string command, Func<List<string>> read)
    {
        lock (_lock) return _options.TryGetValue(command, out var list) ? list : _options[command] = read();
    }
}

public sealed partial class GitRepository
{
    /// <summary>So many are shown.</summary>
    public const int MostSuggestions = 8;

    /// <summary>What the most used commands are for, in the order of their names.</summary>
    private static readonly string[] CommandWords =
    {
        T("show what has changed|git"),
        T("show the history|git"),
        T("show the differences line by line|git"),
        T("choose files for the next commit|git"),
        T("record the chosen changes|git"),
        T("send commits to the server|git"),
        T("get commits and take them over|git"),
        T("look what is new on the server|git"),
        T("change to another branch|git"),
        T("list, create or delete branches|git"),
        T("change to a branch or bring files back|git"),
        T("take over the work of a branch|git"),
        T("bring back files as they were|git"),
        T("put changes aside for later|git"),
        T("show a commit or a file in a version|git"),
        T("move commits onto another branch|git"),
        T("move the branch to another commit|git"),
        T("undo a commit with a new one|git"),
        T("mark a version|git"),
        T("show who changed each line|git"),
        T("take over single commits|git"),
        T("list or change servers|git"),
        T("delete files that Git does not know|git"),
        T("delete files, also from Git|git"),
        T("rename or move a file|git"),
        T("search in the files of the repository|git"),
        T("show where branches have been|git"),
        T("find the commit that broke something|git"),
        T("read or change settings|git"),
        T("more working folders for one repository|git"),
    };

    /// <summary>The most used options.</summary>
    private static readonly (string Command, string Name, string Key)[] OptionWords =
    {
        ("status", "--short", T("only one line for each file|git")),
        ("status", "--branch", T("with the branch and its distance|git")),
        ("status", "--ignored", T("with ignored files|git")),
        ("log", "--oneline", T("one line for each commit|git")),
        ("log", "--graph", T("with lines for the branches|git")),
        ("log", "--all", T("of all branches|git")),
        ("log", "--stat", T("with changed files|git")),
        ("log", "--patch", T("with all differences|git")),
        ("log", "--author=", T("only of one person|git")),
        ("log", "--since=", T("only from a date on|git")),
        ("log", "--grep=", T("with a word in the description|git")),
        ("log", "--follow", T("also from before a file was renamed|git")),
        ("show", "--stat", T("with changed files|git")),
        ("show", "--name-only", T("only names of files|git")),
        ("diff", "--staged", T("of what is prepared for the commit|git")),
        ("diff", "--stat", T("with changed files|git")),
        ("diff", "--name-only", T("only names of files|git")),
        ("diff", "--word-diff", T("word by word|git")),
        ("diff", "--ignore-all-space", T("without differences in spaces|git")),
        ("add", "--all", T("all changes, also deleted files|git")),
        ("add", "--update", T("only files that Git knows|git")),
        ("add", "--dry-run", T("only show what would happen|git")),
        ("commit", "--message=", T("with this description|git")),
        ("commit", "--all", T("all changes in known files|git")),
        ("commit", "--amend", T("correct the last commit|git")),
        ("commit", "--no-edit", T("keep the description|git")),
        ("push", "--set-upstream", T("remember the branch of the server|git")),
        ("push", "--force-with-lease", T("write over, unless there is something new|git")),
        ("push", "--force", T("write over whatever is there|git")),
        ("push", "--tags", T("with all tags|git")),
        ("push", "--delete", T("delete a branch on the server|git")),
        ("pull", "--rebase", T("own commits on top|git")),
        ("pull", "--ff-only", T("only if there is nothing to join|git")),
        ("fetch", "--all", T("from all servers|git")),
        ("fetch", "--prune", T("forget branches that were deleted there|git")),
        ("fetch", "--tags", T("with all tags|git")),
        ("switch", "--create", T("create a branch and change to it|git")),
        ("switch", "--detach", T("look at a version without a branch|git")),
        ("switch", "--discard-changes", T("throw changes away|git")),
        ("checkout", "--force", T("throw changes away|git")),
        ("branch", "--all", T("with branches of the server|git")),
        ("branch", "--delete", T("delete a branch that is taken over|git")),
        ("branch", "--move", T("rename a branch|git")),
        ("branch", "--merged", T("only those that are taken over|git")),
        ("merge", "--no-ff", T("always with a commit of its own|git")),
        ("merge", "--squash", T("as one change that is not recorded yet|git")),
        ("merge", "--abort", T("go back to where it began|git")),
        ("rebase", "--continue", T("go on after solving conflicts|git")),
        ("rebase", "--abort", T("go back to where it began|git")),
        ("rebase", "--onto", T("onto another commit|git")),
        ("restore", "--staged", T("take out of the next commit|git")),
        ("restore", "--source=", T("from another version|git")),
        ("reset", "--soft", T("keep files and what is prepared|git")),
        ("reset", "--mixed", T("keep files|git")),
        ("reset", "--hard", T("throw changes away|git")),
        ("stash", "--include-untracked", T("with new files|git")),
        ("tag", "--delete", T("delete a tag|git")),
        ("tag", "--list", T("only show|git")),
        ("clean", "--dry-run", T("only show what would happen|git")),
        ("rm", "--cached", T("only from Git, the file stays|git")),
    };

    /// <summary>Marks a text for the check of the languages. The window translates it.</summary>
    private static string T(string key) => key;

    /// <summary>All files that Git knows under a folder. The first time takes a moment in a large repository.</summary>
    public string[] ReadFiles(string folder, GitKnown known) =>
        known.Files(folder, () => Within(folder, GitAccess.Look, new[] { "ls-files", "-z" }).Run().Text.Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries));

    /// <summary>The best few for the end of a text.</summary>
    /// <param name="folder">Where the command would run.</param>
    public List<GitSuggestion> Suggest(string folder, string text, GitKnown known)
    {
        var (command, wanted, start, word, isAfterDashes) = GitTyped.Typing(text);
        // Hits at the beginning of a name come first, otherwise the order stays
        var (first, others) = (new List<GitSuggestion>(), new List<GitSuggestion>());
        string sofar = text.Substring(0, start);
        var refs = known.References;

        void Add(GitSuggested kind, string name, string? key = null, string? about = null, GitReference? last = null)
        {
            // More would never be seen
            if (first.Count >= MostSuggestions) return;
            string sought = kind == GitSuggested.File ? word.Replace('\\', '/') : word;
            int found = name.IndexOf(sought, StringComparison.OrdinalIgnoreCase);
            // The very same thing helps nobody
            if (found < 0 || name == word && kind != GitSuggested.Command) return;
            var list = found == 0 ? first : others;
            if (list.Count >= MostSuggestions) return;
            string dashes = kind == GitSuggested.File && name[0] == '-' && !isAfterDashes ? "-- " : "", line = sofar + dashes + GitTyped.Quoted(name) + (name[name.Length - 1] == '=' ? "" : " ");
            if (!list.Exists(s => s.Line == line)) list.Add(new() { Kind = kind, Name = name, Key = key, Text = about, Last = last, Found = found, FoundLength = sought.Length, Line = line });
        }

        void AddFiles()
        {
            string within = Place.Relative(folder) ?? "";
            foreach (string path in known.Changed) Add(GitSuggested.File, FromFolder(within, path), T("changed|git"));
            if (first.Count >= MostSuggestions) return;
            foreach (string name in ReadFiles(folder, known))
            {
                if (first.Count >= MostSuggestions) return;
                Add(GitSuggested.File, name);
            }
        }

        var servers = refs.All.Where(r => r.Kind == GitReferenceKind.Remote);
        switch (wanted)
        {
            case GitWanted.Command:
                var all = GitTyped.Common.Select((name, i) => (Name: name, Key: (string?)CommandWords[i]))
                    .Concat(known.Names.Aliases.Concat(known.Names.Shown).Concat(known.Names.Others).Except(GitTyped.Common).Select(n => (Name: n, Key: (string?)null)));
                foreach (var (name, key) in all.OrderByDescending(c => known.Counts.TryGetValue(c.Name, out int count) ? count : 0)) Add(GitSuggested.Command, name, key);
                break;
            case GitWanted.Option:
                foreach (var option in OptionWords) if (option.Command == command) Add(GitSuggested.Option, option.Name, option.Key);
                if (first.Count >= MostSuggestions) break;
                bool isNo = word.StartsWith("--no", StringComparison.Ordinal);
                foreach (string name in known.Options(command, () => OptionsOf(command, known.Names)))
                    if (isNo || !name.StartsWith("--no-", StringComparison.Ordinal)) Add(GitSuggested.Option, name);
                break;
            case GitWanted.Branch or GitWanted.Version:
                foreach (var b in refs.Branches) Add(GitSuggested.Branch, b.Name, last: b);
                foreach (var b in servers)
                    // Git finds a branch of the server by its name alone when it is changed to
                    Add(GitSuggested.ServerBranch, command is "switch" or "checkout" && !refs.Branches.Exists(h => h.Name == b.Name) ? b.Name : b.Shown, last: b);
                if (wanted == GitWanted.Version)
                {
                    foreach (var t in refs.Tags) Add(GitSuggested.Tag, t.Name, last: t);
                    if (command is "checkout" or "log" or "diff" or "show" && word.Length > 0) AddFiles();
                }
                // After the few branches that fit there is room for the most used options, which come before the word
                var some = first.Concat(others).Take(MostSuggestions).ToList();
                foreach (var option in OptionWords.Where(o => o.Command == command))
                {
                    if (some.Count >= MostSuggestions / 2 || sofar.Contains(option.Name)) break;
                    some.Add(new() { Kind = GitSuggested.Option, Name = option.Name, Key = option.Key, Line = sofar + option.Name + " " + text.Substring(start) });
                }
                return some;
            case GitWanted.Server:
                foreach (var r in Place.Config.Remotes) Add(GitSuggested.Server, r.Name, about: GitAddress.Clean(r.Url));
                break;
            case GitWanted.ServerBranch:
                if (command == "push") foreach (var b in refs.Branches) Add(GitSuggested.Branch, b.Name, last: b);
                else foreach (var b in servers) Add(GitSuggested.ServerBranch, b.Name, last: b);
                break;
            case GitWanted.Shelved:
                for (int n = 0; n < known.Shelf.Count; n++) Add(GitSuggested.Shelved, $"stash@{{{n}}}", about: known.Shelf[n]);
                break;
            case GitWanted.File: AddFiles(); break;
        }
        return first.Concat(others).Take(MostSuggestions).ToList();
    }

    /// <summary>A path as it is typed in a folder; both from the folder of the repository.</summary>
    internal static string FromFolder(string within, string path)
    {
        string[] inside = within.Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries), parts = path.Split('/');
        int shared = 0;
        while (shared < inside.Length && shared < parts.Length - 1 && inside[shared] == parts[shared]) shared++;
        return string.Join("/", Enumerable.Repeat("..", inside.Length - shared).Concat(parts.Skip(shared)));
    }
}
