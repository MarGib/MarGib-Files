using System.IO;

namespace MarGibFiles.Git;

/// <summary>Why an address cannot be used.</summary>
public enum GitRefusal
{
    None,
    /// <summary>Not an address that Git takes from a server.</summary>
    Form,
    /// <summary>It would stay readable in the settings of the repository.</summary>
    Password
}

/// <summary>Brings a whole repository from a server, or begins a new one.</summary>
public static class GitClone
{
    /// <summary>Everything else can run programs or read files of this computer.</summary>
    internal const string Allowed = "https:ssh";
    private static readonly string[] Known = { "github.com", "gitlab.com", "bitbucket.org", "codeberg.org" };

    /// <summary>The address in the form that Git gets it, also out of a copied command.</summary>
    public static (string Address, GitRefusal Refusal) AddressIn(string text)
    {
        const string command = "git clone ";
        string url = text.Trim();
        if (url.StartsWith(command, StringComparison.Ordinal)) url = url.Substring(command.Length);
        url = url.Trim().Trim('"', '\'');
        string user, host, path;
        int at = url.IndexOf("://", StringComparison.Ordinal);
        if (at >= 0)
        {
            string rest = url.Substring(at + 3);
            int slash = rest.IndexOf('/');
            if (url.Substring(0, at) is not ("https" or "ssh") || slash < 0) return ("", GitRefusal.Form);
            (host, path) = (rest.Substring(0, slash), rest.Substring(slash + 1));
            int sign = host.LastIndexOf('@');
            (user, host) = sign < 0 ? ("", host) : (host.Substring(0, sign), host.Substring(sign + 1));
        }
        else
        {
            int colon = url.IndexOf(':'), sign = url.IndexOf('@');
            if (sign < 1 || colon < sign) return ("", GitRefusal.Form);
            (user, host, path) = (url.Substring(0, sign), url.Substring(sign + 1, colon - sign - 1), url.Substring(colon + 1));
        }
        if (user.Contains(":") || GitGuard.HasKey(url)) return ("", GitRefusal.Password);
        bool isOdd = url.Any(char.IsWhiteSpace) || user.StartsWith("-", StringComparison.Ordinal) || host.StartsWith("-", StringComparison.Ordinal) || host.Contains("/");
        return isOdd || host.Length == 0 || path.Trim('/').Length == 0 || !GitAddress.IsPlain(url) ? ("", GitRefusal.Form) : (url, GitRefusal.None);
    }

    /// <summary>The name that the folder gets, and nothing when the address gives none that Windows takes.</summary>
    public static string NameOf(string address)
    {
        string path = address.Split('?', '#')[0].TrimEnd('/'), name = path.Substring(path.LastIndexOfAny(new[] { '/', ':' }) + 1);
        if (name.EndsWith(".git", StringComparison.Ordinal)) name = name.Substring(0, name.Length - 4);
        return name.Trim('.', ' ').Length == 0 || Phone.PhonePlace.SafeName(name) != name ? "" : name;
    }

    /// <summary>Whether what was copied is surely meant for this, and not only the address of some page.</summary>
    public static bool IsLikely(string text)
    {
        const string start = "https://";
        var (url, refusal) = text.Length > 2000 ? ("", GitRefusal.Form) : AddressIn(text);
        if (refusal != GitRefusal.None) return false;
        if (!url.StartsWith(start, StringComparison.Ordinal)) return true;
        var parts = url.Substring(start.Length).TrimEnd('/').Split('/');
        return url.TrimEnd('/').EndsWith(".git", StringComparison.Ordinal) || parts.Length == 3 && Known.Contains(parts[0]);
    }

    /// <summary>Runs outside of every repository, so nobody's settings but those of the user count.</summary>
    private static GitCall Call(GitProgram git, string folder, string[] arguments)
    {
        string near = Path.GetDirectoryName(folder.TrimEnd('\\'))!;
        var call = new GitCall(new GitRepository(new GitPlace(near, near, near), git, new GitTrusted()), near, GitAccess.Change, arguments) { IsOutside = true };
        call.More["GIT_ALLOW_PROTOCOL"] = Allowed;
        return call;
    }

    /// <summary>Into a new folder. When it does not work out, that folder goes away again and nothing else.</summary>
    public static void Clone(GitProgram git, string address, string folder, CancellationToken cancel, Action<GitProgress>? onProgress = null)
    {
        cancel.ThrowIfCancellationRequested();
        if (Directory.Exists(folder) || File.Exists(folder)) throw new IOException(folder);
        Directory.CreateDirectory(folder);
        bool isDone = false;
        try
        {
            var call = Call(git, folder, new[] { "clone", "--progress", "--no-recurse-submodules", "--", address, folder });
            (call.Cancel, call.OnProgress) = (cancel, onProgress);
            var answer = call.RunUnchecked();
            if (answer.Code != 0) throw answer.Problem();
            isDone = true;
        }
        finally { if (!isDone) Remove(folder); }
    }

    /// <summary>Files of Git can only be read, and Windows does not delete such ones.</summary>
    private static void Remove(string folder)
    {
        try
        {
            foreach (var file in new DirectoryInfo(folder).EnumerateFiles("*", SearchOption.AllDirectories)) file.Attributes = FileAttributes.Normal;
            Directory.Delete(folder, true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } // somebody looks into it; the next try says that it is there
    }

    /// <summary>Begins a repository in a folder with or without files. They stay as they are.</summary>
    public static void Create(GitProgram git, string folder)
    {
        if (GitPlace.Find(folder) is { } place) throw new GitException(GitReason.Refused, place.Root);
        var answer = Call(git, folder, new[] { "-c", "init.defaultBranch=main", "init", "--quiet", "--", folder }).RunUnchecked();
        if (answer.Code != 0) throw answer.Problem();
    }
}

public sealed partial class GitRepository
{
    /// <summary>Older ones could write outside of the folder while they bring submodules.</summary>
    private static readonly Version SafeSubmodules = new(2, 57);

    /// <summary>Whether other repositories belong into this one that are not here yet.</summary>
    public bool WantsSubmodules => File.Exists(Path.Combine(Place.Root, ".gitmodules"));
    public bool IsSafeForSubmodules => Program.Version >= SafeSubmodules;

    public void GetSubmodules(CancellationToken cancel, Action<GitProgress>? onProgress = null)
    {
        var call = Act("submodule", "update", "--init", "--recursive", "--progress");
        (call.IsLiteral, call.Cancel, call.OnProgress) = (false, cancel, onProgress);
        call.More["GIT_ALLOW_PROTOCOL"] = GitClone.Allowed;
        call.Run();
    }
}
