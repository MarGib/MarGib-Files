using System.Globalization;
using System.Text;

namespace MarGibFiles.Git;

public enum ServerKind { OnlyHere, GitHub, Server, Folder }

/// <summary>Addresses of servers. Names and passwords inside of them are never shown and never leave this file.</summary>
public sealed class GitAddress
{
    private static readonly string[] Schemes = { "https", "http", "ssh", "git", "file" };

    public ServerKind Kind { get; private set; }

    /// <summary>Owner/name on GitHub, the name of another server, or a folder on a disk.</summary>
    public string Name { get; private set; } = "";

    /// <summary>The page of the repository, when it is likely to have one.</summary>
    public string? Page { get; private set; }

    /// <summary>Whether Git only connects to an address. "ext::command" would run a program, and a dash would be an option.</summary>
    public static bool IsPlain(string url)
    {
        int at = url.IndexOf("://", StringComparison.Ordinal);
        return url.Length > 0 && url[0] != '-' && !url.Contains("::") && !url.Any(char.IsControl) && (at < 0 || Schemes.Contains(url.Substring(0, at)));
    }

    public static GitAddress OnlyHere => new();

    public static GitAddress From(string url)
    {
        string scheme, host, path;
        int at = url.IndexOf("://", StringComparison.Ordinal);
        if (at >= 0)
        {
            scheme = url.Substring(0, at);
            string rest = url.Substring(at + 3);
            if (scheme == "file")
            {
                // file:///C:/folder, and file://computer/folder
                if (rest.Length > 2 && rest[0] == '/' && IsDrive(rest.Substring(1))) rest = rest.Substring(1);
                else if (rest.Length > 0 && rest[0] != '/') rest = "//" + rest;
                return Folder(rest);
            }
            int slash = rest.IndexOf('/');
            (host, path) = slash < 0 ? (rest, "") : (rest.Substring(0, slash), rest.Substring(slash + 1));
        }
        else
        {
            // "git@github.com:owner/name", but "./a:b" and "C:\folder" are folders
            int colon = url.IndexOf(':');
            if (colon < 0 || IsDrive(url) || url.IndexOfAny(new[] { '/', '\\' }, 0, colon) >= 0) return Folder(url);
            (scheme, host, path) = ("ssh", url.Substring(0, colon), url.Substring(colon + 1));
        }
        host = host.Substring(host.LastIndexOf('@') + 1);
        string bare = host.StartsWith("[", StringComparison.Ordinal) && host.IndexOf(']') is > 0 and var end ? host.Substring(0, end + 1) : host.Split(':')[0];
        bare = bare.ToLowerInvariant();
        path = path.Split('?', '#')[0].Trim('/');
        if (path.EndsWith(".git", StringComparison.Ordinal)) path = path.Substring(0, path.Length - 4);
        var parts = path.Split('/');
        if (bare is "github.com" or "www.github.com" or "ssh.github.com" && parts.Length == 2)
            return new GitAddress { Kind = ServerKind.GitHub, Name = path, Page = "https://github.com/" + Escape(path) };
        return new GitAddress { Kind = ServerKind.Server, Name = bare, Page = scheme == "https" && path.Length > 0 ? $"https://{host.ToLowerInvariant()}/{path}" : null };
    }

    private static GitAddress Folder(string path) => new() { Kind = ServerKind.Folder, Name = path };

    private static bool IsDrive(string path) => path.Length >= 2 && path[1] == ':' && path[0] is (>= 'A' and <= 'Z') or (>= 'a' and <= 'z');

    /// <summary>The page of a file or a folder at a commit or on a branch. Only for GitHub, others have pages of their own form.</summary>
    public string? PageOf(string version, string path, bool isFolder)
    {
        if (Kind != ServerKind.GitHub) return null;
        string page = $"{Page}/{(isFolder ? "tree" : "blob")}/{Escape(version)}";
        return path.Length == 0 ? page : page + "/" + Escape(path);
    }

    public string? BranchPage(string name) => PageOf(name, "", true);
    public string? CommitPage(string id) => Kind == ServerKind.GitHub ? $"{Page}/commit/{id}" : null;

    private static string Escape(string text)
    {
        var result = new StringBuilder();
        foreach (byte b in Encoding.UTF8.GetBytes(text))
            if (b is >= (byte)'a' and <= (byte)'z' or >= (byte)'A' and <= (byte)'Z' or >= (byte)'0' and <= (byte)'9' || "-._~/".IndexOf((char)b) >= 0) result.Append((char)b);
            else result.Append('%').Append(b.ToString("X2", CultureInfo.InvariantCulture));
        return result.ToString();
    }

    /// <summary>A message of Git without names and passwords in addresses.</summary>
    public static string Clean(string text)
    {
        var result = new StringBuilder();
        int from = 0;
        for (int at; (at = text.IndexOf("://", from, StringComparison.Ordinal)) >= 0;)
        {
            result.Append(text, from, at + 3 - from);
            from = at + 3;
            int end = from;
            while (end < text.Length && text[end] is not ('/' or '\'' or '"') && !char.IsWhiteSpace(text[end])) end++;
            int secret = end > from ? text.LastIndexOf('@', end - 1, end - from) : -1;
            if (secret >= 0) from = secret + 1;
        }
        return result.Append(text, from, text.Length - from).ToString();
    }
}
