using System.Text;

namespace MarGibFiles.Git;

/// <summary>Why a command has to go to the terminal.</summary>
public enum GitWhy
{
    /// <summary>It opens an editor.</summary>
    Editor,
    /// <summary>It asks questions.</summary>
    Asks,
    /// <summary>It starts other programs, or has windows of its own.</summary>
    Programs
}

/// <summary>What becomes of a typed command.</summary>
public enum GitVerdict
{
    /// <summary>Nothing but options, or nothing at all.</summary>
    Nothing,
    Run,
    /// <summary>A program that does not belong to Git.</summary>
    Foreign,
    Terminal,
    /// <summary>These options lead to another repository or to other settings.</summary>
    Refused,
    NoSuch
}

/// <summary>What can stand where the cursor is.</summary>
public enum GitWanted
{
    Nothing, Command, Option, Branch,
    /// <summary>Branches, tags, then files.</summary>
    Version,
    Server,
    /// <summary>After the server.</summary>
    ServerBranch,
    Shelved, File
}

/// <summary>A command that is ready to run, after every alias was put into its own words.</summary>
public sealed class GitOrder
{
    /// <summary>Options of Git itself.</summary>
    public readonly List<string> Before;
    public readonly string Name;
    public readonly List<string> Rest;
    public readonly GitWords Parts;

    internal GitOrder(List<string> words, int at)
    {
        (Before, Name, Rest) = (words.GetRange(0, at), at < words.Count ? words[at] : "", words.Skip(at + 1).ToList());
        Parts = new GitWords(Name, Rest);
    }

    /// <summary>Only prints how the command is used, whatever else is there.</summary>
    public bool IsHelp => Rest.Count > 0 && (Rest[0] == "--help" || Rest.Count == 1 && Rest[0] == "-h");

    public IEnumerable<string> Words => Before.Concat(Name.Length > 0 ? new[] { Name } : new string[0]).Concat(Rest);
}

/// <summary>The words after the name of a command, taken apart.</summary>
public sealed class GitWords
{
    /// <summary>Each short option for itself.</summary>
    public readonly List<char> Short = new();

    /// <summary>As they were typed, with what follows after "=".</summary>
    public readonly List<string> Long = new();

    /// <summary>Neither options nor what belongs to them.</summary>
    public readonly List<string> Plain = new();

    /// <summary>Everything after "--".</summary>
    public readonly List<string>? Paths;

    /// <summary>Words of options that need one.</summary>
    public readonly List<(string Name, string Value)> Values = new();

    /// <summary>Options that are followed by a word of their own: the short ones, and the long ones.</summary>
    private static (string Short, string Long) WithWord(string command) => command switch
    {
        "commit" => ("mFCct", "--message --file --author --date --template --reuse-message --reedit-message --fixup --squash --trailer --cleanup"),
        "clean" => ("e", "--exclude"),
        "push" => ("o", "--push-option --repo --receive-pack --exec"),
        "checkout" => ("bB", "--orphan --conflict --pathspec-from-file"),
        "switch" => ("cC", "--create --force-create --orphan --conflict"),
        "restore" => ("s", "--source --conflict --pathspec-from-file"),
        "reset" or "rm" or "add" => ("", "--pathspec-from-file --chmod"),
        "branch" => ("u", "--set-upstream-to --sort --format --points-at"),
        "tag" => ("mFu", "--message --file --local-user --sort --format --cleanup"),
        "rebase" => ("sXxC", "--onto --strategy --strategy-option --exec --whitespace"),
        "merge" or "pull" => ("mFsX", "--message --file --strategy --strategy-option --cleanup --into-name"),
        "revert" or "cherry-pick" => ("msX", "--mainline --strategy --strategy-option --cleanup"),
        "stash" => ("m", "--message --pathspec-from-file"),
        "notes" => ("mFCc", "--ref --message --file"),
        _ => ("", "")
    };

    public GitWords(string command, IReadOnlyList<string> words)
    {
        var (shorts, longs) = WithWord(command);
        for (int i = 0; i < words.Count; i++)
        {
            string word = words[i];
            if (word == "--")
            {
                Paths = words.Skip(i + 1).ToList();
                return;
            }
            if (word.StartsWith("--", StringComparison.Ordinal))
            {
                Long.Add(word);
                if (word.IndexOf('=') is > 0 and var at) Values.Add((word.Substring(0, at), word.Substring(at + 1)));
                else if (longs.Split(' ').Contains(word) && i + 1 < words.Count) Values.Add((word, words[++i]));
            }
            else if (word.Length > 1 && word[0] == '-')
                for (int l = 1; l < word.Length; l++)
                {
                    Short.Add(word[l]);
                    if (shorts.IndexOf(word[l]) < 0) continue;
                    Values.Add(("-" + word[l], l + 1 < word.Length ? word.Substring(l + 1) : i + 1 < words.Count ? words[++i] : ""));
                    break;
                }
            else Plain.Add(word);
        }
    }

    /// <summary>Whether an option is there. Git also takes the beginning of a long name; what could be another one as well counts here too, because a question too many does no harm.</summary>
    public bool Has(string shorts, params string[] longs) => Short.Any(s => shorts.IndexOf(s) >= 0) || Long.Any(typed => IsLong(typed.Split('=')[0], longs));

    private static bool IsLong(string name, string[] longs) => longs.Any(l => l == name || name.Length > 2 && l.StartsWith(name, StringComparison.Ordinal));

    /// <summary>The word of the last one of these options.</summary>
    public string? Value(params string[] names) => Values.Where(v => IsLong(v.Name, names)).Select(v => v.Value).LastOrDefault();

    /// <summary>Paths before and after "--".</summary>
    public List<string> All => Paths == null ? Plain : Plain.Concat(Paths).ToList();
}

/// <summary>All names that this Git knows.</summary>
public sealed class GitCommands
{
    public HashSet<string> Own = new();

    /// <summary>Scripts that come with Git, and those of other people.</summary>
    public List<string> Others = new();

    /// <summary>Shown to the user.</summary>
    public List<string> Shown = new();
    public List<string> Aliases = new();

    internal string? Like(string name)
    {
        var (word, far) = GitTyped.Common.Concat(Aliases).Concat(Shown).Select(n => (n, Far: GitTyped.Distance(name, n))).OrderBy(p => p.Far).FirstOrDefault();
        return word != null && far <= (name.Length < 5 ? 1 : 2) ? word : null;
    }
}

/// <summary>
/// A command for Git that the user has typed: its words, and whether it can run here at all. No shell takes part, so
/// everything that would need one is told apart before anything runs.
/// </summary>
public static class GitTyped
{
    /// <summary>Commands that are used most, for guessing and at the top of the suggestions.</summary>
    public static readonly string[] Common =
    {
        "status", "log", "diff", "add", "commit", "push", "pull", "fetch", "switch", "branch", "checkout", "merge", "restore", "stash", "show",
        "rebase", "reset", "revert", "tag", "blame", "cherry-pick", "remote", "clean", "rm", "mv", "grep", "reflog", "bisect", "config", "worktree"
    };

    private const string Signs = "|><;&$`\n";

    /// <summary>A path of Windows keeps its backslashes, so one is only taken as a sign for the next letter where nothing else can be meant.</summary>
    private static bool Escapes(string text, int at) => text[at] == '\\' && at + 1 < text.Length && (char.IsWhiteSpace(text[at + 1]) || text[at + 1] is '\'' or '"' || Signs.IndexOf(text[at + 1]) >= 0);

    /// <summary>The words of a line, as a shell would pass them on. Null when a quotation mark has no other half or when there is a sign for a shell.</summary>
    /// <param name="sign">What only a shell understands.</param>
    /// <param name="isAlias">Git divides those by its own rules, in which every backslash is such a sign.</param>
    public static List<string>? Words(string text, out char sign, bool isAlias = false)
    {
        sign = '\0';
        var words = new List<string>();
        StringBuilder? word = null;
        text = text.Trim();
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            if (c is '\'' or '"')
            {
                word ??= new();
                for (i++; ; i++)
                {
                    if (i >= text.Length) return null;
                    if (text[i] == c) break;
                    // Between double quotation marks only these lose their meaning
                    if (c == '"' && text[i] == '\\' && i + 1 < text.Length && (isAlias || text[i + 1] is '"' or '\\' or '$' or '`')) i++;
                    word.Append(text[i]);
                }
            }
            else if (isAlias && c == '\\' && i + 1 < text.Length || Escapes(text, i)) (word ??= new()).Append(text[++i]);
            else if (Signs.IndexOf(c) >= 0)
            {
                sign = c;
                return null;
            }
            else if (!char.IsWhiteSpace(c)) (word ??= new()).Append(c);
            else if (word != null)
            {
                words.Add(word.ToString());
                word = null;
            }
        }
        if (word != null) words.Add(word.ToString());
        // Typed out of habit
        if (!isAlias && words.Count > 0 && words[0] == "git") words.RemoveAt(0);
        return words;
    }

    /// <summary>A word as it has to be typed.</summary>
    public static string Quoted(string word) =>
        word.Length > 0 && word.All(c => char.IsLetterOrDigit(c) || "-_./:@%+=,^~{}#[]*?!\\".IndexOf(c) >= 0) ? word : "'" + word.Replace("'", "'\\''") + "'";

    /// <summary>So many letters have to be changed to make one word of the other.</summary>
    internal static int Distance(string a, string b)
    {
        var rows = new[] { new int[b.Length + 1], Enumerable.Range(0, b.Length + 1).ToArray(), new int[b.Length + 1] };
        for (int i = 1; i <= a.Length; i++)
        {
            rows[2][0] = i;
            for (int j = 1; j <= b.Length; j++)
            {
                int least = Math.Min(Math.Min(rows[1][j], rows[2][j - 1]) + 1, rows[1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
                // Two letters in the wrong order are one mistake
                if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) least = Math.Min(least, rows[0][j - 2] + 1);
                rows[2][j] = least;
            }
            (rows[0], rows[1], rows[2]) = (rows[1], rows[2], rows[0]);
        }
        return rows[1][b.Length];
    }

    /// <summary>Whether a command would open an editor, ask something or start another program.</summary>
    internal static GitWhy? NeedsTerminal(GitOrder order)
    {
        if (order.IsHelp) return null;
        var (command, p) = (order.Name, order.Parts);
        string first = p.Plain.FirstOrDefault() ?? "";
        bool isEdited = p.Has("", "--edit") || p.Short.Contains('e'), hasWords = p.Has("mFC", "--message", "--file", "--reuse-message", "--no-edit", "--fixup");
        switch (command)
        {
            case "gui" or "gitk" or "citool" or "send-email" or "imap-send" or "instaweb" or "daemon" or "filter-branch" or "shell" or "web--browse" or "credential" or "cvsserver" or "request-pull" or "hook" or "for-each-repo":
            case "bisect" when first is "run" or "visualize" or "view":
            case "submodule" when first == "foreach":
            case "help" when p.Has("w", "--web"):
            case "rebase" when p.Has("x", "--exec"):
            case "grep" when p.Has("O", "--open-files-in-pager"):
            case "clone" when p.Has("u"):
                return GitWhy.Programs;
        }
        if (new[] { "credential-", "remote-", "sh-" }.Any(s => command.StartsWith(s, StringComparison.Ordinal)) || p.Has("", "--upload-pack", "--receive-pack", "--exec")) return GitWhy.Programs;
        switch (command)
        {
            case "mergetool" or "difftool" or "add--interactive":
            case "add" or "stage" when p.Has("pi", "--patch", "--interactive"):
            case "commit" when p.Has("p", "--patch", "--interactive"):
            case "checkout" or "restore" or "reset" or "stash" when p.Has("p", "--patch"):
            case "clean" or "am" when p.Has("i", "--interactive"):
                return GitWhy.Asks;
            case "commit" when isEdited || p.Has("c", "--reedit-message") || !hasWords && !p.Has("", "--dry-run"):
            case "rebase" when p.Has("i", "--interactive", "--edit-todo"):
            case "tag" when !hasWords && p.Has("asu", "--annotate", "--sign", "--local-user") || isEdited:
            case "config" when isEdited || first == "edit":
            case "notes" when first == "edit" || first is "add" or "append" && !p.Has("mFC", "--message", "--file"):
            case "branch" when p.Has("", "--edit-description"):
            case "add" or "stage" or "merge" or "pull" or "revert" or "cherry-pick" or "replace" when isEdited:
                return GitWhy.Editor;
        }
        return null;
    }

    /// <summary>What is being typed at the end of a text: the command, what can come here, where the last word begins, the word, and whether it stands after "--".</summary>
    public static (string Command, GitWanted Wanted, int Start, string Word, bool IsAfterDashes) Typing(string text)
    {
        // The start of the last word, outside of quotation marks
        int start = text.Length;
        char quote = '\0';
        bool isWord = false;
        var letters = new StringBuilder();
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            if (quote == '\0' && char.IsWhiteSpace(c))
            {
                (isWord, start) = (false, text.Length);
                letters.Clear();
                continue;
            }
            if (!isWord) (isWord, start) = (true, i);
            if (c == quote) quote = '\0';
            else if (quote == '\0' && c is '\'' or '"') quote = c;
            else letters.Append(quote == '\0' && Escapes(text, i) ? text[++i] : c);
        }
        string word = letters.ToString(), sofar = text.Substring(0, start);
        var before = Words(sofar, out _) ?? new();
        int at = before.FindIndex(w => !w.StartsWith("-", StringComparison.Ordinal));
        // At the beginning the habit is no command yet
        if (at < 0) return ("", word.StartsWith("-", StringComparison.Ordinal) || word == "git" && sofar.Trim().Length == 0 ? GitWanted.Nothing : GitWanted.Command, start, word, false);
        string command = before[at];
        var parts = new GitWords(command, before.Skip(at + 1).ToList());
        if (parts.Paths != null) return (command, GitWanted.File, start, word, true);
        var wanted = word.StartsWith("-", StringComparison.Ordinal) ? GitWanted.Option : command switch
        {
            "switch" or "merge" or "rebase" or "branch" or "cherry-pick" => GitWanted.Branch,
            "checkout" or "log" or "diff" or "show" or "reset" or "revert" or "tag" => GitWanted.Version,
            "push" or "fetch" or "pull" => parts.Plain.Count == 0 ? GitWanted.Server : GitWanted.ServerBranch,
            "stash" when parts.Plain.FirstOrDefault() is "apply" or "pop" or "drop" or "show" => GitWanted.Shelved,
            "add" or "restore" or "rm" or "mv" or "blame" or "commit" => GitWanted.File,
            _ => GitWanted.Nothing
        };
        return (command, wanted, start, word, false);
    }
}

public sealed partial class GitRepository
{
    /// <summary>Options before the command that change nothing but the look.</summary>
    private static readonly string[] PlainOptions =
    {
        "--no-pager", "-P", "-p", "--paginate", "--literal-pathspecs", "--glob-pathspecs", "--noglob-pathspecs", "--icase-pathspecs", "--no-replace-objects", "--no-optional-locks",
        "--version", "-v", "--help", "-h"
    };

    /// <summary>An alias inside of an alias inside of an alias; Git itself ends at a circle.</summary>
    private const int DeepestAlias = 10;

    /// <summary>In a folder inside of the repository, where the names of files mean what they mean in a terminal.</summary>
    private GitCall Within(string folder, GitAccess access, IEnumerable<string> arguments) => new(this, folder, access, arguments) { IsLiteral = false, Top = Place.Root };

    public GitCommands Commands()
    {
        List<string> Names(string what) => Ask("--list-cmds=" + what).Run().Text.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries).ToList();
        return new GitCommands { Own = new(Names("builtins")), Others = Names("others"), Shown = Names("list-mainporcelain"), Aliases = Names("alias") };
    }

    /// <summary>What becomes of a typed command.</summary>
    /// <param name="word">The option that was refused, or the name that does not exist.</param>
    /// <param name="like">What may have been meant.</param>
    public GitVerdict Judge(IReadOnlyList<string> typed, GitCommands known, out GitOrder? order, out GitWhy why, out string word, out string? like)
    {
        (order, why, word, like) = (null, GitWhy.Programs, "", null);
        var words = typed.ToList();
        for (int depth = 0; depth < DeepestAlias; depth++)
        {
            int at = words.FindIndex(w => !w.StartsWith("-", StringComparison.Ordinal));
            if (at < 0) at = words.Count;
            if (words.Take(at).FirstOrDefault(w => !PlainOptions.Contains(w)) is { } option)
            {
                word = option.Split('=')[0];
                return GitVerdict.Refused;
            }
            if (at == words.Count)
            {
                if (!words.Any(w => w is "--version" or "-v" or "--help" or "-h")) return GitVerdict.Nothing;
                order = new GitOrder(words, at);
                return GitVerdict.Run;
            }
            string name = words[at];
            if (!known.Own.Contains(name) && Ask("config", "--get", "alias." + name).Answer() is { Code: 0 } answer)
            {
                string alias = answer.Text.Trim();
                // Git divides it without a shell too, so a sign is only a letter there; here it is not let through
                if (alias.StartsWith("!", StringComparison.Ordinal) || GitTyped.Words(alias, out _, true) is not { } inner) return GitVerdict.Terminal;
                words.RemoveAt(at);
                words.InsertRange(at, inner);
                continue;
            }
            order = new GitOrder(words, at);
            if (GitTyped.NeedsTerminal(order) is { } needs)
            {
                why = needs;
                return GitVerdict.Terminal;
            }
            if (known.Own.Contains(name) || known.Shown.Contains(name)) return GitVerdict.Run;
            word = name;
            if (known.Others.Contains(name)) return GitVerdict.Foreign;
            like = known.Like(name);
            return GitVerdict.NoSuch;
        }
        return GitVerdict.Nothing;
    }

    /// <summary>The long options of a command. Only what belongs to Git itself is asked, because anything else could simply run.</summary>
    public List<string> OptionsOf(string command, GitCommands known)
    {
        string own = command switch
        {
            "log" or "show" => "--oneline --graph --all --stat --patch --author= --since= --until= --grep= --follow --reverse --max-count= --name-only --name-status --merges --no-merges --first-parent --decorate --abbrev-commit --format= --date= --word-diff",
            "submodule" => "--init --recursive --remote --quiet",
            _ => ""
        };
        if (own.Length == 0 && known.Own.Contains(command) && Ask(command, "--git-completion-helper").Answer() is { Code: 0 } answer) own = answer.Text;
        return own.Split(new[] { ' ', '\n' }, StringSplitOptions.RemoveEmptyEntries).Where(w => w.StartsWith("--", StringComparison.Ordinal) && w != "--").Distinct().ToList();
    }
}
