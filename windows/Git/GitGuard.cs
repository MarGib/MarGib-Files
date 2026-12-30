using System.IO;
using System.Text;
using System.Text.RegularExpressions;

namespace MarGibFiles.Git;

/// <summary>What to know before a commit: keys inside of files, files to ignore, and descriptions used before.</summary>
public static class GitGuard
{
    /// <summary>A short list of sure signs, because false alarms teach to pass over warnings. Git reads them too, to find files that may have one.</summary>
    internal const string Keys = "-----BEGIN [A-Z ]*PRIVATE KEY-----|gh[pos]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9]|AKIA[A-Z0-9]{16}";
    private static readonly Regex Key = new(Keys, RegexOptions.CultureInvariant);

    public static bool HasKey(string line) => Key.IsMatch(line);

    /// <summary>A line for ".gitignore" that means just this path.</summary>
    public static string Pattern(string path) => "/" + Escaped(path);

    /// <summary>All files with the ending of this one; null without an ending.</summary>
    public static string? Ending(string path)
    {
        string name = path.Substring(path.LastIndexOf('/') + 1);
        int dot = name.LastIndexOf('.');
        return dot > 0 && dot < name.Length - 1 ? "*" + Escaped(name.Substring(dot)) : null;
    }

    private static string Escaped(string name)
    {
        var text = new StringBuilder();
        int end = name.TrimEnd(' ').Length; // spaces at the end would be left out
        for (int i = 0; i < name.Length; i++) (i >= end || @"\*?[]".IndexOf(name[i]) >= 0 ? text.Append('\\') : text).Append(name[i]);
        return text.ToString();
    }

    /// <summary>A description without the lines that a template explains itself with.</summary>
    public static string WithoutComments(string text) => string.Join("\n", text.Replace("\r\n", "\n").Split('\n').Where(l => !l.StartsWith("#", StringComparison.Ordinal))).Trim();
}

public sealed partial class GitRepository
{
    /// <summary>Larger files are not searched for keys, nor more than so much in all of them together.</summary>
    private const long MostSearched = 2 << 20, MostTogether = 64 << 20;

    /// <summary>Files with a key in what was added.</summary>
    public HashSet<string> WithKeys(IEnumerable<GitChange> changes, CancellationToken cancel = default)
    {
        const int atOnce = 100; // Windows takes no longer commands
        long left = MostTogether;
        List<GitChange> fresh = new(), known = new();
        foreach (var change in changes.Where(c => c.Sign != GitSign.Deleted && !c.IsFolder))
        {
            long size = SizeOf(change.Path);
            if (size > MostSearched || size > left) continue;
            left -= size;
            (change.IsUntracked ? fresh : known).Add(change);
        }
        var found = new HashSet<string>();
        foreach (var change in fresh)
        {
            cancel.ThrowIfCancellationRequested();
            try
            {
                if (GitDiff.Added(Place.Full(change.Path)).Lines.Any(l => GitGuard.HasKey(l.Text))) found.Add(change.Path);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } // the commit will say so itself
        }
        string? from = known.Count > 0 ? Base() : null;
        for (int i = 0; i < known.Count; i += atOnce)
        {
            var some = known.Skip(i).Take(atOnce).ToDictionary(c => c.Path);
            var call = Ask(DiffOptions.Concat(new[] { "--name-only", "-z", "-G" + GitGuard.Keys, from! }).ToArray()).Paths(some.Values.SelectMany(c => c.Paths));
            call.Cancel = cancel;
            // It may also be a line that was removed
            foreach (string path in call.Run().Text.Split('\0'))
                if (some.TryGetValue(path, out var change) && Diff(from, null, change).Lines.Any(l => l.Kind == LineKind.Added && GitGuard.HasKey(l.Text))) found.Add(path);
        }
        return found;
    }

    /// <summary>Adds a line to ".gitignore" at the top of the repository. False when Git keeps the file all the same.</summary>
    public bool Ignore(string pattern, string path)
    {
        // A line cannot hold the end of a line
        if (pattern.IndexOfAny(new[] { '\n', '\r' }) >= 0) throw new GitException(GitReason.Unknown);
        string file = Path.Combine(Place.Root, ".gitignore");
        // Every byte stays as it is, whatever the file is written in
        string old = File.Exists(file) ? Encoding.UTF8.GetString(File.ReadAllBytes(file)) : "";
        if (!old.Split('\n').Any(l => l.TrimEnd('\r') == pattern))
        {
            string end = old.Contains("\r\n") ? "\r\n" : "\n";
            var line = Encoding.UTF8.GetBytes((old.Length > 0 && !old.EndsWith("\n", StringComparison.Ordinal) ? end : "") + pattern + end);
            using var stream = new FileStream(file, FileMode.Append, FileAccess.Write, FileShare.Read);
            stream.Write(line, 0, line.Length);
        }
        return !IsKept(path);
    }

    /// <summary>Whether Git keeps a file already, so that ignoring it changes nothing.</summary>
    public bool IsKept(string path) => Ask("ls-files", "-z").Paths(new[] { path }).Run().Text.Length > 0;

    /// <summary>Git keeps the file no more, and it stays on the disk.</summary>
    public void StopKeeping(string path) => Act(new[] { "rm", "--quiet", "-r", "--cached", "--force" }.Concat(FromInput).ToArray()).SendPaths(new[] { path }).Run();

    /// <summary>Descriptions that the user has written here before, the newest first.</summary>
    public List<string> Descriptions()
    {
        if (Author() is not { } author || author.LastIndexOf('<') is not (>= 0 and var at) || CommitAt("HEAD") == null) return new();
        return Ask("log", "-z", "--max-count=20", "--no-show-signature", "--no-color", "--encoding=UTF-8", "--fixed-strings", "--author=" + author.Substring(at), "--format=%B", "HEAD", "--")
            .Run().Text.Split('\0').Select(t => t.Trim()).Where(t => t.Length > 0).Distinct().ToList();
    }

    /// <summary>What the settings of Git want a description to begin with; null without such a file.</summary>
    public string? Template()
    {
        var answer = Ask("config", "--type=path", "--get", "commit.template").Answer();
        string path = answer.Text.TrimEnd('\n');
        if (answer.Code != 0 || path.Length == 0) return null;
        try { return GitPlace.Read(Path.Combine(Place.Root, path)) is { } bytes ? Encoding.UTF8.GetString(bytes) : null; }
        catch (ArgumentException) { return null; }
    }
}
