using System.Text;
using System.Text.RegularExpressions;

namespace MarGibFiles.Websites;

/// <summary>
/// Files of a website that are never sent. "*.log" fits in every folder, "/stats" only at the top. Capital letters make no
/// difference, because a file with passwords is one under any of its names.
/// </summary>
public sealed class Skip
{
    private static readonly string[] Secrets = { ".env*", "*.pem", "*.key", "*.p12", "*.pfx", "id_rsa*", "id_ed25519*" };

    public static readonly Skip Usual = new(new[] { ".git", ".svn", ".hg", "node_modules" }.Concat(Secrets).Concat(new[]
    {
        ".DS_Store", "._*", "Thumbs.db", "desktop.ini", ".idea", ".vscode", "*.swp", "*.swo", "*~", ".#*", "*.tmp", "*.part", "*.mgpart", ".mg-*.part"
    }));

    private static readonly Skip Passwords = new(Secrets);

    private readonly Regex? _names, _paths;

    public Skip(IEnumerable<string> rules)
    {
        var list = new List<string>();
        foreach (string rule in rules.Select(Tidy)) if (rule.Length > 0 && !list.Contains(rule, StringComparer.OrdinalIgnoreCase)) list.Add(rule);
        Rules = list;
        _names = OneOf(list.Where(r => r.IndexOf('/') < 0));
        _paths = OneOf(list.Where(r => r.IndexOf('/') >= 0).Select(r => r.TrimStart('/')));
    }

    public IReadOnlyList<string> Rules { get; }

    /// <summary>With a slash inside of it a rule begins at the top as well.</summary>
    private static string Tidy(string rule)
    {
        rule = rule.Trim().Replace('\\', '/').TrimEnd('/');
        return rule.IndexOf('/') > 0 ? "/" + rule : rule == "/" ? "" : rule;
    }

    private static Regex? OneOf(IEnumerable<string> rules)
    {
        string all = string.Join("|", rules.Select(r => Regex.Escape(r).Replace(@"\*", "[^/]*").Replace(@"\?", "[^/]")));
        return all.Length == 0 ? null : new Regex($"^(?:{all})$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    }

    /// <summary>One file or folder. Whether a folder above it is left out is not looked at.</summary>
    public bool Has(string path) => _names?.IsMatch(path.Substring(path.LastIndexOf('/') + 1)) == true || _paths?.IsMatch(path) == true;

    /// <summary>The path or any folder that it lies in.</summary>
    public bool HasWithin(string path)
    {
        for (int at = path.IndexOf('/'); at >= 0; at = path.IndexOf('/', at + 1)) if (Has(path.Substring(0, at))) return true;
        return Has(path);
    }

    /// <summary>Files that usually hold passwords or keys.</summary>
    public static bool HoldsPasswords(string path) => Passwords.Has(path);

    /// <summary>A rule that keeps such files here.</summary>
    public static bool IsAboutPasswords(string rule) => Secrets.Contains(rule, StringComparer.OrdinalIgnoreCase) || HoldsPasswords(rule.TrimStart('/'));
}

/// <summary>Names of files as both sides of a website know them.</summary>
public static class WebNames
{
    /// <summary>One letter can be written in two ways, and a Mac gives back the other one.</summary>
    public static string KeyOf(string path)
    {
        try { return path.IsNormalized(NormalizationForm.FormC) ? path : path.Normalize(NormalizationForm.FormC); }
        catch (ArgumentException) { return path; } // a name that is not text at all
    }

    public static string FolderOf(string path) => path.LastIndexOf('/') is > 0 and var at ? path.Substring(0, at) : "";
    public static string NameOf(string path) => path.Substring(path.LastIndexOf('/') + 1);
    public static string Join(string folder, string name) => folder.Length == 0 ? name : name.Length == 0 ? folder : folder.TrimEnd('/') + "/" + name;
}
