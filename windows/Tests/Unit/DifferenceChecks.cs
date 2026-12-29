using System.Diagnostics;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

internal static class DifferenceChecks
{
    private static readonly DateTime Day = new(2026, 6, 24, 12, 0, 0);

    /// <summary>Makes files from lines "left|right/path|size|seconds" and tells what was found.</summary>
    private static string Look(string[] files, bool withHidden = false, Action<string>? more = null, TimeSpan? limit = null)
    {
        string root = Path.Combine(Path.GetTempPath(), "margib-differences-" + Guid.NewGuid().ToString("N"));
        try
        {
            foreach (string side in new[] { "l", "r" }) Directory.CreateDirectory(Path.Combine(root, side));
            foreach (string file in files)
            {
                string[] p = file.Split('|');
                string path = Path.Combine(root, p[0].Replace('/', '\\'));
                if (p.Length == 1) { Directory.CreateDirectory(path); continue; }
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                File.WriteAllBytes(path, new byte[int.Parse(p[1])]);
                File.SetLastWriteTime(path, Day.AddSeconds(p.Length > 2 ? int.Parse(p[2]) : 0));
                if (Path.GetFileName(path)[0] == '.') File.SetAttributes(path, FileAttributes.Hidden);
            }
            more?.Invoke(root);
            var found = FolderDifferences.Find(Path.Combine(root, "l"), Path.Combine(root, "r"), withHidden, default, limit);
            return string.Join(" ", found.List.OrderBy(d => d.Name, StringComparer.Ordinal).Select(d => $"{d.Name}:{d.Reason}{(d.Count > 0 ? d.Count : "")}{(d.CanBeCopied ? d.IsToRight ? ">" : "<" : "")}"))
                + (found.Hidden > 0 ? $" hidden {found.Hidden}" : "") + (found.Links > 0 ? $" links {found.Links}" : "") + (found.IsLate ? " late" : "");
        }
        finally
        {
            Cmd($"rmdir \"{Path.Combine(root, "l", "up")}\"");
            Cmd($"icacls \"{root}\" /reset /T /Q");
            Directory.Delete(root, true);
        }
    }

    private static void Cmd(string line)
    {
        using var p = Process.Start(new ProcessStartInfo("cmd.exe", "/d /c \"" + line + "\"") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true })!;
        p.StandardOutput.ReadToEndAsync();
        p.StandardError.ReadToEnd();
        p.WaitForExit();
    }

    public static void OneLevel() => Check.Same("a:Missing> b:Missing< c:Newer> d:Newer<", Look(new[] { "l/a|1", "r/b|1", "l/c|1|60", "r/c|1", "l/d|1", "r/d|2|60", "l/e|1", "r/E|1|2" }));
    public static void SameDateOtherSize() => Check.Same("a:SameDate>", Look(new[] { "l/a|1", "r/a|2|2" }));
    public static void FileAndFolder() => Check.Same("a:OtherKind s:Inside1", Look(new[] { "l/a|1", "r/a", "l/s/x", "r/s/x|5" }));
    public static void DeepInside() => Check.Same("s:Inside3", Look(new[] { "l/s/t/u/a|1", "r/s/t/u/b|1", "l/s/whole/1|1", "l/s/whole/2|1", "r/s/t/u/c|1", "l/s/t/u/c|1" }));
    public static void SameInside() => Check.Same("", Look(new[] { "l/s/t/a|1", "r/s/t/a|1" }));
    public static void Hidden() => Check.Same(" hidden 3", Look(new[] { "l/.a|1", "l/s/.b|1", "r/s", "l/s/t/.c|1", "r/s/t" }));
    public static void HiddenShown() => Check.Same(".a:Missing> s:Inside2", Look(new[] { "l/.a|1", "l/s/.b|1", "r/s", "l/s/t/.c|1", "r/s/t" }, withHidden: true));

    /// <summary>A link to the folder above would go round for ever, and "the same" would not be true.</summary>
    public static void LinkToAbove() => Check.Same(" links 1", Look(new[] { "l/a|1", "r/a|1" }, more: root => Cmd($"mklink /J \"{root}\\l\\up\" \"{root}\\l\"")));

    public static void Unreadable() => Check.Same("s:Unread", Look(new[] { "l/s/t/a|1", "r/s/t/a|1" }, more: root => Cmd($"icacls \"{root}\\r\\s\\t\" /deny {Environment.UserName}:(RD) /Q")));

    /// <summary>A folder without an answer makes no row.</summary>
    public static void NoTime() => Check.Same(" late", Look(new[] { "l/s/a|1", "r/s" }, limit: TimeSpan.FromSeconds(-1)));
}
