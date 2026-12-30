using System.ComponentModel;
using System.IO;
using Microsoft.Win32;
using MarGibFiles.Services;

namespace MarGibFiles.Git;

public enum GitReason
{
    Unknown,
    /// <summary>The folder belongs to another user of the computer.</summary>
    NotOwner,
    /// <summary>Another program holds the repository.</summary>
    Busy,
    Login,
    /// <summary>The server is not known yet, or its key has changed.</summary>
    ServerKey,
    Unreachable,
    /// <summary>The server has something that is not here yet.</summary>
    Behind,
    /// <summary>Both the server and this computer have something new.</summary>
    BothSides,
    /// <summary>The server or a hook said no.</summary>
    Refused,
    NoAuthor,
    /// <summary>No server, or no branch to work with.</summary>
    NoServer,
    TooLong,
    /// <summary>The user has to agree first.</summary>
    NotTrusted,
    /// <summary>A merge or something like it was begun in another program.</summary>
    Unfinished,
    /// <summary>Files would lose changes that are not recorded.</summary>
    WouldOverwrite,
    /// <summary>A file is not what the user has seen any more.</summary>
    ChangedMeanwhile,
    /// <summary>Both sides have changed the same places. The operation waits for a decision.</summary>
    Conflict,
    /// <summary>The commits cannot be moved because branches were joined among them.</summary>
    HasMerges,
    /// <summary>A server has the commits already.</summary>
    Sent
}

/// <summary>Why something did not work. The window has the words for each reason, and the words of Git are only details.</summary>
public sealed class GitException : Exception
{
    public readonly GitReason Reason;
    public readonly List<GitFound> Found = new();
    public readonly List<string> Files = new();
    public readonly Unfinished? Unfinished;

    /// <summary>What Git was told to do, and the number that it ended with.</summary>
    public (string Command, int Code) Run;

    public GitException(GitReason reason, string details = "") : base(details) => Reason = reason;
    public GitException(List<GitFound> found) : this(GitReason.NotTrusted) => Found = found;
    public GitException(List<string> files, string details) : this(GitReason.WouldOverwrite, details) => Files = files;
    internal static GitException Changed(string path) => new(GitReason.ChangedMeanwhile) { Files = { path } };
    public GitException(Unfinished unfinished) : this(GitReason.Unfinished) => Unfinished = unfinished;
}

public enum GitStep { Preparing, Receiving, Sending, Finishing }

/// <summary>How far Git is, by its own count.</summary>
public readonly struct GitProgress
{
    public readonly GitStep Step;
    public readonly int Percent;
    private GitProgress(GitStep step, int percent) => (Step, Percent) = (step, percent);

    /// <summary>"Receiving objects:  45% (45/100), 1.2 MiB | 3 MiB/s"</summary>
    public static GitProgress? Parse(string line)
    {
        const string remote = "remote: ";
        if (line.StartsWith(remote, StringComparison.Ordinal)) line = line.Substring(remote.Length);
        int colon = line.IndexOf(':'), percent = colon < 0 ? -1 : line.IndexOf('%', colon);
        if (percent < 0 || !int.TryParse(line.Substring(colon + 1, percent - colon - 1), out int done) || done is < 0 or > 100) return null;
        GitStep? step = line.Substring(0, colon) switch
        {
            "Receiving objects" or "Unpacking objects" => GitStep.Receiving,
            "Writing objects" => GitStep.Sending,
            "Resolving deltas" or "Updating files" => GitStep.Finishing,
            "Enumerating objects" or "Counting objects" or "Compressing objects" => GitStep.Preparing,
            _ => null
        };
        return step is { } known ? new GitProgress(known, done) : null;
    }
}

/// <summary>The Git that is installed, new enough for this program.</summary>
public sealed class GitProgram
{
    /// <summary>The first version with all options that are used here.</summary>
    private static readonly Version Oldest = new(2, 26);

    internal readonly string Path;
    private readonly Dictionary<string, string> _more;
    public readonly Version Version;

    /// <summary>The version of a Git that is too old for this program, found in the last search.</summary>
    public static Version? TooOld { get; private set; }

    private GitProgram(string path, Version version, Dictionary<string, string> more) => (Path, Version, _more) = (path, version, more);

    /// <summary>Always a whole path: Windows would take a "git.exe" from the present folder before the real one.</summary>
    public static GitProgram? Find()
    {
        TooOld = null;
        foreach (var hive in new[] { RegistryHive.LocalMachine, RegistryHive.CurrentUser })
        {
            using var root = RegistryKey.OpenBaseKey(hive, RegistryView.Registry64);
            using var key = root.OpenSubKey(@"SOFTWARE\GitForWindows");
            if (key?.GetValue("InstallPath") is string folder && At(folder + @"\cmd\git.exe") is { } git) return git;
        }
        foreach (string folder in (System.Environment.GetEnvironmentVariable("PATH") ?? "").Split(';').Select(f => f.Trim().Trim('"')))
            if (folder.Length > 2 && (folder[1] == ':' || folder.StartsWith(@"\\", StringComparison.Ordinal)) && At(folder.TrimEnd('\\') + @"\git.exe") is { } git) return git;
        return null;
    }

    /// <param name="more">Added to the environment; the checks use it to be alone with their own settings.</param>
    public static GitProgram? At(string path, Dictionary<string, string>? more = null)
    {
        try
        {
            if (!File.Exists(path)) return null;
            var git = new GitProgram(path, Oldest, more ?? new());
            var answer = ChildProcess.Run(path, "--version", System.IO.Path.GetDirectoryName(path)!, git.Environment("", true), new byte[0], 1000, 10_000, false, CancellationToken.None, null);
            if (ParseVersion(System.Text.Encoding.UTF8.GetString(answer.Out)) is not { } version) return null;
            if (version >= Oldest) return new GitProgram(path, version, git._more);
            TooOld = version;
            return null;
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or ArgumentException) { return null; }
    }

    /// <summary>The manager of passwords that comes with Git for Windows and logs in with a browser.</summary>
    public bool HasManager
    {
        get
        {
            string top = System.IO.Path.GetDirectoryName(System.IO.Path.GetDirectoryName(Path)!) ?? "";
            return new[] { "mingw64", "ucrt64", "clangarm64" }.Any(f => File.Exists(System.IO.Path.Combine(top, f, "bin", "git-credential-manager.exe")));
        }
    }

    /// <summary>Opens the window of that manager. What is typed there never comes to this program.</summary>
    public void LogIn(CancellationToken cancel)
    {
        var (code, _, errors, end) = ChildProcess.Run(Path, "credential-manager github login", System.IO.Path.GetDirectoryName(Path)!, Environment("", false), new byte[0], 1 << 16, -1, false, cancel, null);
        if (end == ChildProcess.End.Cancelled) throw new OperationCanceledException(cancel);
        if (code != 0) throw new GitException(GitReason.Login, GitAddress.Clean(errors.Trim()));
    }

    /// <summary>"git version 2.47.1.windows.1"</summary>
    public static Version? ParseVersion(string text)
    {
        const string start = "git version ";
        text = text.Trim();
        if (!text.StartsWith(start, StringComparison.Ordinal)) return null;
        var parts = text.Substring(start.Length).Split('.', ' ', '-');
        return parts.Length > 1 && int.TryParse(parts[0], out int a) && int.TryParse(parts[1], out int b) ? new Version(a, b) : null;
    }

    /// <summary>What comes from the surroundings of this program cannot send Git to another repository.</summary>
    internal Dictionary<string, string> Environment(string ceiling, bool onlyLooks)
    {
        var all = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (System.Collections.DictionaryEntry e in System.Environment.GetEnvironmentVariables())
            if (e.Key is string name && !name.StartsWith("GIT_", StringComparison.OrdinalIgnoreCase)) all[name] = e.Value as string ?? "";
        all["GIT_TERMINAL_PROMPT"] = "0";
        all["LANGUAGE"] = "en";
        // SSH would wait for an answer in a console that nobody sees
        all["SSH_ASKPASS_REQUIRE"] = "force";
        // Git must not go on to a repository above, whose settings nobody has looked at
        if (ceiling.Length > 0) all["GIT_CEILING_DIRECTORIES"] = ceiling;
        if (onlyLooks) all["GIT_OPTIONAL_LOCKS"] = "0";
        foreach (var pair in _more) all[pair.Key] = pair.Value;
        return all;
    }

    // ── Words of Git ──

    private static readonly (GitReason Reason, string[] Signs)[] Signs =
    {
        (GitReason.NotOwner, new[] { "detected dubious ownership", "unsafe repository" }),
        (GitReason.Busy, new[] { ".lock': File exists" }),
        (GitReason.ServerKey, new[] { "Host key verification failed", "REMOTE HOST IDENTIFICATION HAS CHANGED" }),
        (GitReason.Login, new[] { "Authentication failed", "could not read Username", "could not read Password", "Permission denied (", "Repository not found", "returned error: 401", "returned error: 403" }),
        (GitReason.Unreachable, new[] { "Could not resolve host", "Failed to connect", "Connection refused", "Connection timed out", "Network is unreachable", "No route to host", "Connection reset" }),
        (GitReason.BothSides, new[] { "Not possible to fast-forward" }),
        (GitReason.NoAuthor, new[] { "Please tell me who you are", "no email was given", "no name was given", "empty ident name", "useConfigOnly" }),
        (GitReason.NoServer, new[] { "does not appear to be a git repository", "No configured push destination", "no upstream configured", "HEAD does not point to a branch" }),
        (GitReason.Refused, new[] { "hook declined", "protected branch" })
    };

    /// <summary>Knows an error by the English words of Git.</summary>
    public static GitReason ReasonOf(string text) => Signs.FirstOrDefault(s => s.Signs.Any(text.Contains)).Reason;

    /// <summary>Files in an error about changes that would be lost.</summary>
    public static List<string> Endangered(string text) =>
        text.Contains("would be overwritten by") || text.Contains("would be removed by") || text.Contains("would lose untracked files")
            ? text.Split('\n').Where(l => l.StartsWith("\t", StringComparison.Ordinal)).Select(l => l.Substring(1).TrimEnd('\r')).ToList()
            : new();

    internal static GitException Problem(string words)
    {
        var files = Endangered(words);
        string details = GitAddress.Clean(words.Trim());
        return files.Count > 0 ? new GitException(files, details) : new GitException(ReasonOf(words), details);
    }
}

internal enum GitAccess
{
    /// <summary>Only reads. No hook runs then.</summary>
    Look,
    Change
}

internal sealed class GitOutput
{
    public int Code;
    public byte[] Bytes = new byte[0];
    public string Errors = "", Command = "";

    /// <summary>There was more than was asked for.</summary>
    public bool IsCut;

    public string Text => System.Text.Encoding.UTF8.GetString(Bytes);
    public GitException Problem()
    {
        var problem = GitProgram.Problem(Errors);
        problem.Run = (Command, Code);
        return problem;
    }
}

/// <summary>One run of Git.</summary>
internal sealed class GitCall
{
    private readonly GitRepository _repository;
    private readonly string _folder;
    private readonly GitAccess _access;
    private readonly List<string> _arguments;
    private readonly List<byte> _input = new();

    /// <summary>In milliseconds.</summary>
    public int Limit = -1;

    /// <summary>Stops when more bytes than this came out.</summary>
    public int Most = int.MaxValue;

    /// <summary>One command refuses to take every path as it is.</summary>
    public bool IsLiteral = true;

    /// <summary>There is no repository yet.</summary>
    public bool IsOutside;

    /// <summary>The folder of the repository, for a call in a folder inside of it.</summary>
    public string? Top;

    /// <summary>Gets everything that Git prints, as it comes; nothing of it is kept then.</summary>
    public Action<byte[], int>? Tell;

    public CancellationToken Cancel = CancellationToken.None;
    public Action<GitProgress>? OnProgress;

    /// <summary>Added to the environment.</summary>
    public readonly Dictionary<string, string> More = new();

    public GitCall(GitRepository repository, string folder, GitAccess access, IEnumerable<string> arguments) =>
        (_repository, _folder, _access, _arguments) = (repository, folder, access, arguments.ToList());

    /// <summary>Adds "--" and paths, from the folder of the repository.</summary>
    public GitCall Paths(IEnumerable<string> paths)
    {
        _arguments.Add("--");
        _arguments.AddRange(paths.Select(p => p.Length == 0 ? "." : p)); // an empty path is the whole repository
        return this;
    }

    /// <summary>For a command that reads questions, one in a line.</summary>
    public GitCall Send(string text) => Send(System.Text.Encoding.UTF8.GetBytes(text));

    public GitCall Send(byte[] bytes)
    {
        _input.AddRange(bytes);
        return this;
    }

    /// <summary>Prepares files in a list of its own instead of the usual one.</summary>
    public GitCall In(string index)
    {
        More["GIT_INDEX_FILE"] = index;
        return this;
    }

    /// <summary>What the program writes down for itself never carries the name of the user.</summary>
    public GitCall AsProgram()
    {
        foreach (string who in new[] { "AUTHOR", "COMMITTER" }) (More[$"GIT_{who}_NAME"], More[$"GIT_{who}_EMAIL"]) = ("MarGib Files", "margib-files@localhost");
        return this;
    }

    /// <summary>Sends paths where Git reads them, because any number of them fits there.</summary>
    public GitCall SendPaths(IEnumerable<string> paths)
    {
        foreach (string path in paths)
        {
            _input.AddRange(System.Text.Encoding.UTF8.GetBytes(path));
            _input.Add(0);
        }
        return this;
    }

    /// <summary>What Git has printed. Anything but success is a problem.</summary>
    public GitOutput Run()
    {
        var answer = Answer();
        return answer.Code == 0 || answer.IsCut ? answer : throw answer.Problem();
    }

    /// <summary>For commands that say something with their code.</summary>
    public GitOutput Answer()
    {
        _repository.Check(_access);
        return RunUnchecked();
    }

    /// <summary>Only for the question whether a repository can be trusted.</summary>
    internal GitOutput RunUnchecked()
    {
        CheckAbove();
        return Start(_arguments);
    }

    /// <summary>Starts Git and leaves its output to be read little by little.</summary>
    /// <param name="answers">Git gets its questions one by one.</param>
    internal ChildProcess Open(bool answers = false)
    {
        _repository.Check(_access);
        CheckAbove();
        var git = _repository.Program;
        try { return ChildProcess.Open(git.Path, Line(_arguments), _folder, Surroundings, answers); }
        catch (Win32Exception ex) { throw new IOException(ex.Message, ex); }
    }

    private void CheckAbove()
    {
        if (IsOutside) return;
        string above = Path.GetDirectoryName(Top ?? _folder) ?? "";
        // A semicolon divides the folders that Git may not enter, and it never stops at the top of a disk
        if (above.Contains(";") || above.Length == 3 && (Directory.Exists(above + ".git") || File.Exists(above + ".git"))) CheckTop();
    }

    private Dictionary<string, string> Surroundings
    {
        get
        {
            var all = _repository.Program.Environment(IsOutside ? "" : Path.GetDirectoryName(Top ?? _folder) ?? "", _access == GitAccess.Look);
            foreach (var pair in More) all[pair.Key] = pair.Value;
            return all;
        }
    }

    private string Line(IEnumerable<string> arguments)
    {
        var all = new List<string>();
        if (_access == GitAccess.Look) all.Add("--no-optional-locks");
        if (IsLiteral) all.Add("--literal-pathspecs");
        all.AddRange(new[] { "--no-pager", "-c", "core.fsmonitor=false", "-c", "safe.bareRepository=explicit", "-c", "submodule.recurse=false" });
        all.AddRange(arguments);
        return string.Join(" ", all.Select(ChildProcess.Quote));
    }

    private GitOutput Start(IEnumerable<string> arguments)
    {
        Cancel.ThrowIfCancellationRequested();
        Action<string>? onLine = OnProgress == null ? null : line => { if (GitProgress.Parse(line) is { } p) OnProgress(p); };
        try
        {
            var (code, bytes, errors, end) = ChildProcess.Run(_repository.Program.Path, Line(arguments), _folder, Surroundings, _input.ToArray(), Most, Limit, _access != GitAccess.Look, Cancel, onLine, Tell);
            return end switch
            {
                ChildProcess.End.Cancelled => throw new OperationCanceledException(Cancel),
                ChildProcess.End.TooLong => throw new GitException(GitReason.TooLong),
                _ => new GitOutput { Code = code, Bytes = bytes, Errors = errors, Command = arguments.FirstOrDefault(a => !a.StartsWith("-", StringComparison.Ordinal)) ?? "", IsCut = end == ChildProcess.End.Enough }
            };
        }
        catch (Win32Exception ex) { throw new IOException(ex.Message, ex); }
    }

    /// <summary>Asks Git where it would work.</summary>
    private void CheckTop()
    {
        var answer = new GitCall(_repository, _folder, GitAccess.Look, new string[0]).Start(new[] { "rev-parse", "--show-toplevel" });
        if (answer.Code != 0 || !answer.Text.TrimEnd('\n').Replace('/', '\\').Equals(Top ?? _folder, StringComparison.OrdinalIgnoreCase)) throw answer.Problem();
    }
}
