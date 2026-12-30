using System.Globalization;
using System.Text;

namespace MarGibFiles.Git;

public sealed class GitRemote
{
    public string Name = "", Url = "";
}

/// <summary>
/// A careful reader of the settings of a repository. It understands only the plain form that Git itself writes for
/// ordinary settings. Whatever else is there makes the repository an unusual one, so a difference between this
/// reader and Git can lead to a needless question, never to a program that starts unasked.
/// </summary>
public sealed class GitConfig
{
    /// <summary>Settings that never start a program. A star stands for any name in quotes.</summary>
    private static readonly Dictionary<string, string[]> Harmless = new()
    {
        ["core"] = new[] { "repositoryformatversion", "filemode", "bare", "logallrefupdates", "ignorecase", "precomposeunicode", "symlinks", "autocrlf", "eol", "safecrlf", "longpaths", "quotepath", "worktree" },
        ["extensions"] = new[] { "objectformat", "refstorage", "worktreeconfig" },
        ["remote *"] = new[] { "url", "pushurl", "fetch", "tagopt", "prune", "gh-resolved" },
        ["branch *"] = new[] { "remote", "merge", "rebase", "description", "vscode-merge-base" },
        ["submodule *"] = new[] { "url", "active" },
        ["user"] = new[] { "name", "email" },
        ["pull"] = new[] { "rebase", "ff" },
        ["push"] = new[] { "default", "autosetupremote" },
        ["fetch"] = new[] { "prune" },
        ["init"] = new[] { "defaultbranch" },
        ["lfs"] = new[] { "repositoryformatversion" }
    };

    private static readonly char[] Blank = { ' ', '\t' };
    private static readonly UTF8Encoding Strict = new(false, true);
    private readonly Dictionary<string, (string Remote, string Merge)> _branches = new();

    /// <summary>In the order of the file.</summary>
    public readonly List<GitRemote> Remotes = new();

    /// <summary>All addresses, also the second one of a remote and those only for sending.</summary>
    public readonly List<string> Addresses = new();

    /// <summary>Settings that the program does not know as harmless, as they are written.</summary>
    public readonly List<string> Unusual = new();

    /// <summary>A repository without files, which is unusual only where there are files.</summary>
    public bool IsBare { get; private set; }

    /// <summary>The folder with the files, which a repository inside of another one names.</summary>
    public string? Worktree { get; private set; }

    /// <param name="bytes">Null when the file is too large or cannot be read.</param>
    public static GitConfig Parse(byte[]? bytes)
    {
        var config = new GitConfig();
        string text;
        try { text = Strict.GetString(bytes ?? throw new DecoderFallbackException()); }
        catch (DecoderFallbackException)
        {
            config.Unusual.Add("config");
            return config;
        }

        (string Kind, string Name)? now = null;
        foreach (string whole in text.Split('\n'))
        {
            string line = (whole.EndsWith("\r", StringComparison.Ordinal) ? whole.Substring(0, whole.Length - 1) : whole).Trim(Blank);
            if (line.Length == 0 || line[0] is '#' or ';') continue;
            if (line.Any(c => char.IsControl(c) && c != '\t')) config.Unusual.Add(Show(line));
            else if (line[0] == '[')
            {
                now = Section(line);
                if (now == null) config.Unusual.Add(line);
            }
            else if (now is not { } at || Setting(line) is not { } setting || !config.Take(at.Kind, at.Name, setting.Key, setting.Value))
                config.Unusual.Add((now is not { } of ? "" : of.Name.Length == 0 ? of.Kind + "." : $"{of.Kind}.{of.Name}.") + line);
        }
        // A branch can name an address in place of a remote
        config.Unusual.AddRange(config._branches.OrderBy(b => b.Key, StringComparer.Ordinal).Select(b => b.Value.Remote)
            .Where(r => r.Length > 0 && r != "." && config.Remotes.All(x => x.Name != r) && !IsWord(r)));
        return config;
    }

    /// <summary>[core] or [remote "origin"]</summary>
    private static (string, string)? Section(string line)
    {
        if (line[line.Length - 1] != ']') return null;
        string kind = line.Substring(1, line.Length - 2), name = "";
        int space = kind.IndexOf(' ');
        if (space >= 0)
        {
            name = kind.Substring(space + 1);
            kind = kind.Substring(0, space);
            if (name.Length < 2 || name[0] != '"' || name[name.Length - 1] != '"') return null;
            name = name.Substring(1, name.Length - 2);
        }
        return kind.Length > 0 && kind.All(IsKeyCharacter) && name.IndexOfAny(new[] { '"', '\\' }) < 0 ? (kind.ToLowerInvariant(), name) : null;
    }

    /// <summary>key = value</summary>
    private static (string Key, string Value)? Setting(string line)
    {
        int at = line.IndexOf('=');
        if (at < 0) return null;
        string key = line.Substring(0, at).Trim(Blank), value = line.Substring(at + 1).Trim(Blank);
        if (key.Length == 0 || !key.All(IsKeyCharacter) || key[0] is '-' or (>= '0' and <= '9')) return null;
        // Git writes every backslash of a Windows folder twice
        string plain = value.Replace(@"\\", "\0");
        return plain.IndexOfAny(new[] { '"', '\\', '#', ';' }) >= 0 ? null : (key.ToLowerInvariant(), plain.Replace('\0', '\\'));
    }

    private static bool IsKeyCharacter(char c) => c is >= 'a' and <= 'z' or >= 'A' and <= 'Z' or >= '0' and <= '9' or '-';

    /// <summary>Whether the setting is a harmless one.</summary>
    private bool Take(string kind, string name, string key, string value)
    {
        if (!Harmless.TryGetValue(name.Length == 0 ? kind : kind + " *", out var keys) || !keys.Contains(key)) return false;
        switch (kind + "." + key)
        {
            case "core.bare":
                IsBare = value.Equals("true", StringComparison.OrdinalIgnoreCase);
                return IsBare || value.Equals("false", StringComparison.OrdinalIgnoreCase);
            case "core.worktree":
                Worktree = value;
                return true;
            case "remote.url":
                if (Remotes.All(r => r.Name != name)) Remotes.Add(new GitRemote { Name = name, Url = value });
                Addresses.Add(value);
                return GitAddress.IsPlain(value) && name[0] != '-';
            case "remote.pushurl":
                Addresses.Add(value);
                return GitAddress.IsPlain(value);
            case "submodule.url":
                return GitAddress.IsPlain(value);
            case "branch.remote":
                _branches[name] = (value, _branches.TryGetValue(name, out var a) ? a.Merge : "");
                return true;
            case "branch.merge":
                _branches[name] = (_branches.TryGetValue(name, out var b) ? b.Remote : "", value);
                return true;
            default:
                return true;
        }
    }

    /// <summary>The remote that belongs to a branch, then the usual one, then any.</summary>
    public GitRemote? RemoteFor(string branch) =>
        (_branches.TryGetValue(branch, out var b) ? Remotes.Find(r => r.Name == b.Remote) : null) ?? Remotes.Find(r => r.Name == "origin") ?? Remotes.FirstOrDefault();

    /// <summary>The branch of the server that a branch follows.</summary>
    public (string Remote, string Branch)? Upstream(string branch)
    {
        const string heads = "refs/heads/";
        if (!_branches.TryGetValue(branch, out var b) || Remotes.All(r => r.Name != b.Remote) || !b.Merge.StartsWith(heads, StringComparison.Ordinal)) return null;
        return (b.Remote, b.Merge.Substring(heads.Length));
    }

    public GitAddress AddressFor(string branch) => RemoteFor(branch) is { } remote ? GitAddress.From(remote.Url) : GitAddress.OnlyHere;

    /// <summary>A name of a remote that is only not there any more.</summary>
    private static bool IsWord(string name) => name[0] != '-' && name.All(c => char.IsLetterOrDigit(c) || c is '-' or '_' or '.');

    private static string Show(string line)
    {
        var text = new StringBuilder();
        foreach (char c in line)
            if (c is '"' or '\'' or '\\') text.Append('\\').Append(c);
            else if (char.IsControl(c)) text.Append("\\u{").Append(((int)c).ToString("x", CultureInfo.InvariantCulture)).Append('}');
            else text.Append(c);
        return text.ToString();
    }
}
