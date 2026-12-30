using System.IO;
using System.Text;
using MarGibFiles.Services;

namespace MarGibFiles.Git;

public enum GitSide { Mine, Other }

/// <summary>A file that both sides have changed. The sides are meant as the user sees them.</summary>
public sealed class GitConflicted
{
    /// <summary>The kind and the mark of the contents of a file on one side.</summary>
    public sealed class Version
    {
        public readonly int Mode;
        public readonly string Id;
        internal Version(int mode, string id) => (Mode, Id) = (mode, id);
        internal bool IsFile => (Mode & 0xF000) == 0x8000;
    }

    public readonly string Path;

    /// <summary>Null where the file was deleted.</summary>
    public Version? Mine, Base, Other;

    /// <summary>Git calls "ours" what it stands on, and then it stands on the other side.</summary>
    internal readonly bool IsTurned;

    internal GitConflicted(string path, bool isTurned) => (Path, IsTurned) = (path, isTurned);
    public Version? Of(GitSide side) => side == GitSide.Mine ? Mine : Other;

    /// <summary>A repository inside of this one. Which version of it is right can only be told in the terminal.</summary>
    public bool IsRepository => new[] { Mine, Base, Other }.Any(v => v?.Mode == 0xE000);
}

/// <summary>A part of a text on which both sides agree, or do not.</summary>
public sealed class GitPiece
{
    /// <summary>Null in a conflict.</summary>
    public readonly string? Same;
    public readonly string Mine = "", Base = "", Other = "";
    public GitPiece(string same) => Same = same;
    public GitPiece(string mine, string @base, string other) => (Mine, Base, Other) = (mine, @base, other);

    /// <summary>Mine and then the other one.</summary>
    public string Both => Mine + (Mine.Length == 0 || Mine.EndsWith("\n", StringComparison.Ordinal) || Other.Length == 0 ? "" : "\n") + Other;
}

/// <summary>Both versions of a text brought together as far as that is possible.</summary>
public sealed class GitMerged
{
    public readonly List<GitPiece> Pieces;
    internal readonly Encoding Encoding;
    internal readonly bool IsWide;

    /// <summary>When the file on the disk was written, and how long it was.</summary>
    internal readonly (DateTime, long)? Stamp;
    internal GitMerged(List<GitPiece> pieces, Encoding encoding, bool isWide, (DateTime, long)? stamp) => (Pieces, Encoding, IsWide, Stamp) = (pieces, encoding, isWide, stamp);

    /// <summary>The same places with the same words, so that what was decided about them still counts.</summary>
    public bool IsSame(GitMerged other) => IsWide == other.IsWide && Pieces.Count == other.Pieces.Count && Pieces.Zip(other.Pieces, (a, b) => a.Same == b.Same && a.Mine == b.Mine && a.Base == b.Base && a.Other == b.Other).All(x => x);

    /// <summary>The output of "git merge-file" with marks of this length, longer than anything like them in the text.</summary>
    internal static List<GitPiece> Parse(string output, int size, string mine, string @base, string other)
    {
        var marks = new[] { '<', '|', '=', '>' }.Select(c => new string(c, size)).ToList();
        var all = new List<GitPiece>();
        var same = new StringBuilder();
        StringBuilder[]? parts = null;
        int now = 0;
        void Agree()
        {
            if (same.Length > 0) all.Add(new GitPiece(same.ToString()));
            same.Clear();
        }
        for (int at = 0, end; at < output.Length; at = end)
        {
            end = output.IndexOf('\n', at) is >= 0 and var next ? next + 1 : output.Length;
            string line = output.Substring(at, end - at);
            int mark = line[0] is '<' or '|' or '=' or '>' ? marks.FindIndex(m => line.StartsWith(m, StringComparison.Ordinal)) : -1;
            if (mark == 0)
            {
                Agree();
                (parts, now) = (new StringBuilder[] { new(), new(), new() }, 0);
            }
            else if (mark == 3)
            {
                if (parts != null) all.Add(new GitPiece(parts[0].ToString(), parts[1].ToString(), parts[2].ToString()));
                parts = null;
            }
            else if (parts == null) same.Append(line);
            else if (mark > 0) now = mark;
            else parts[now].Append(line);
        }
        if (same.Length == 0 && all.Count > 0 && all[all.Count - 1] is { Same: null } last)
        {
            // Git ends the last line, even where the file does not
            static string Fit(string part, string whole) => !whole.EndsWith("\n", StringComparison.Ordinal) && part.EndsWith("\n", StringComparison.Ordinal) ? part.Substring(0, part.Length - 1) : part;
            all[all.Count - 1] = new GitPiece(Fit(last.Mine, mine), Fit(last.Base, @base), Fit(last.Other, other));
        }
        Agree();
        return all;
    }

    /// <summary>Text with simple ends of lines, and whether it had those of Windows. Null for what is better taken whole.</summary>
    internal static (string Text, Encoding Encoding, bool? IsWide)? TextOf(byte[] bytes)
    {
        bool hasMark = bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF;
        int start = hasMark ? 3 : 0;
        if (bytes.Length > GitRepository.LargestConflict || Array.IndexOf(bytes, (byte)0) >= 0) return null;
        string text;
        try { text = new UTF8Encoding(false, throwOnInvalidBytes: true).GetString(bytes, start, bytes.Length - start); }
        catch (DecoderFallbackException) { return null; }
        string plain = text.Replace("\r\n", "\n");
        int all = plain.Count(c => c == '\n'), wide = text.Length - plain.Length;
        if (plain.IndexOf('\r') >= 0 || wide != 0 && wide != all) return null;
        return (plain, new UTF8Encoding(hasMark), all > 0 ? wide > 0 : null);
    }

    /// <summary>Lines that begin like those with which Git marks a conflict.</summary>
    internal static bool HasMarks(string text) => text.Split('\n').Any(l => l.StartsWith("<<<<<<<", StringComparison.Ordinal) && l.TrimStart('<').StartsWith(" ", StringComparison.Ordinal));
}

public sealed partial class GitRepository
{
    /// <summary>Larger files are taken whole from one side.</summary>
    internal const int LargestConflict = 5 << 20;

    /// <summary>All files with a conflict.</summary>
    public List<GitConflicted> Conflicted()
    {
        bool isTurned = Place.Unfinished is null or Unfinished.Rebase;
        var all = new List<GitConflicted>();
        foreach (string line in Ask("ls-files", "--unmerged", "-z").Run().Text.Split('\0'))
        {
            int tab = line.IndexOf('\t');
            if (tab < 0 || line.Substring(0, tab).Split(' ') is not { Length: 3 } words) continue;
            string path = line.Substring(tab + 1);
            if (all.Count == 0 || all[all.Count - 1].Path != path) all.Add(new GitConflicted(path, isTurned));
            var file = all[all.Count - 1];
            var version = new GitConflicted.Version(Convert.ToInt32(words[0], 8), words[1]);
            if (words[2] == "1") file.Base = version;
            else if (words[2] == "2" != isTurned) file.Mine = version;
            else file.Other = version;
        }
        return all;
    }

    /// <summary>The contents of one side, for a look at it.</summary>
    public byte[] Contents(GitConflicted.Version version) => Ask("cat-file", "blob", version.Id).Run().Bytes;

    private static (DateTime, long)? StampOf(string path) => new FileInfo(path) is { Exists: true } file ? (file.LastWriteTimeUtc, file.Length) : null;

    /// <summary>The two texts brought together. Null for files that can only be taken whole.</summary>
    public GitMerged? Merged(GitConflicted file)
    {
        if (file.Mine is not { IsFile: true } mineVersion || file.Other is not { IsFile: true } otherVersion || file.Base is { IsFile: false }) return null;
        if (GitMerged.TextOf(Contents(mineVersion)) is not var (mine, encoding, isWide) || GitMerged.TextOf(file.Base == null ? new byte[0] : Contents(file.Base)) is not var (@base, _, _)
            || GitMerged.TextOf(Contents(otherVersion)) is not var (other, _, otherWide)) return null;
        string path = Place.Full(file.Path);
        var stamp = StampOf(path);
        var onDisk = stamp is var (_, size) && size <= 2 * LargestConflict && (File.GetAttributes(path) & FileAttributes.ReparsePoint) == 0 ? GitMerged.TextOf(File.ReadAllBytes(path)) : null;
        // The settings can ask for other ends on the disk than in the history
        bool wide = onDisk?.IsWide ?? isWide ?? otherWide ?? false;
        // Somebody has solved it in an editor
        if (onDisk is var (now, _, _) && !GitMerged.HasMarks(now)) return new GitMerged(new() { new GitPiece(now) }, encoding, wide, stamp);
        static int Run(string line)
        {
            int n = 0;
            while (n < line.Length && line[0] is '<' or '|' or '=' or '>' && line[n] == line[0]) n++;
            return n;
        }
        int marks = Math.Max(31, new[] { mine, @base, other }.SelectMany(t => t.Split('\n')).Max(l => l.Length == 0 ? 0 : Run(l))) + 1;
        Directory.CreateDirectory(OwnFolder);
        var names = new[] { "mine", "base", "other" }.Select(n => Path.Combine(OwnFolder, n)).ToArray();
        GitOutput answer;
        try
        {
            foreach (var (name, text) in names.Zip(new[] { mine, @base, other }, (n, t) => (n, t))) File.WriteAllText(name, text);
            // Without a common version the lines that both have are found only without it
            answer = Ask(new[] { "merge-file", "--stdout", "--marker-size=" + marks }.Concat(file.Base != null ? new[] { "--diff3" } : new string[0]).Concat(names).ToArray()).Answer();
        }
        finally { foreach (string name in names) File.Delete(name); }
        if (answer.Code is < 0 or > 127) throw answer.Problem();
        return new GitMerged(GitMerged.Parse(answer.Text, marks, mine, @base, other), encoding, wide, stamp);
    }

    private void Accept(GitConflicted file) => Act("add").Paths(new[] { file.Path }).Run();

    /// <summary>Writes the text that the user has decided on.</summary>
    public void Solve(GitConflicted file, GitMerged merged, string text)
    {
        string path = Place.Full(file.Path);
        if (!Equals(StampOf(path), merged.Stamp)) throw GitException.Changed(file.Path);
        Check(GitAccess.Change);
        TextFiles.Save(path, merged.IsWide ? text.Replace("\n", "\r\n") : text, merged.Encoding);
        Accept(file);
    }

    /// <summary>Takes the file as one side has it. Where that side has deleted it, it goes to the Recycle Bin.</summary>
    public void Take(GitConflicted file, GitSide side, IGitBin bin)
    {
        if (file.Of(side) != null)
        {
            Act("checkout", "--quiet", side == GitSide.Mine != file.IsTurned ? "--ours" : "--theirs").Paths(new[] { file.Path }).Run();
            Accept(file);
            return;
        }
        Check(GitAccess.Change);
        string path = Place.Full(file.Path);
        if (File.Exists(path)) bin.Put(path);
        Act("rm", "--quiet", "--cached").Paths(new[] { file.Path }).Run();
    }
}
