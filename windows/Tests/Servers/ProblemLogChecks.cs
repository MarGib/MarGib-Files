using System.Text;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>The problem log: what goes into it, and what it tells of the last end of the program.</summary>
internal static partial class Program
{
    /// <summary>The log of one run in a folder of its own.</summary>
    private static string Logged(string folder, Action work)
    {
        string before = ProblemLog.Folder;
        ProblemLog.Folder = folder;
        try
        {
            ProblemLog.Start("9.9.9");
            work();
            ProblemLog.End();
            return File.Exists(Path.Combine(folder, "log.txt")) ? File.ReadAllText(Path.Combine(folder, "log.txt")) : "";
        }
        finally
        {
            ProblemLog.End();
            ProblemLog.Folder = before;
        }
    }

    private static string[] LinesOf(string log) => log.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries);
    private static string OwnFolder(string name) => Path.Combine(Folder, "log " + name);

    public static void ManyProblemsTakeFewLines()
    {
        string folder = OwnFolder("many");
        var clock = System.Diagnostics.Stopwatch.StartNew();
        var lines = LinesOf(Logged(folder, () =>
        {
            for (int i = 0; i < 10_000; i++) ProblemLog.Error("copy", new IOException("full", unchecked((int)0x80070070)), $@"C:\a\{i}.txt", @"D:\b");
            if (clock.ElapsedMilliseconds > 2000) throw new InvalidOperationException($"slow: {clock.ElapsedMilliseconds} ms");
        }));
        Same("20", lines.Count(l => l.Contains(" error copy code=IOException:0x80070070 ")).ToString(), "in full");
        Same("True", lines.Any(l => l.EndsWith(" more copy code=IOException:0x80070070 count=9980")).ToString(), "counted");
        Same("start end", lines[0].Split(' ')[2] + " " + lines[lines.Length - 1].Split(' ')[2], "first and last");
        Same("0", Directory.GetFiles(folder, "running-*").Length.ToString(), "nothing runs");
    }

    public static void OnlyProblemsAreLoggedAndEachOnce()
    {
        string log = Logged(OwnFolder("once"), () =>
        {
            ProblemLog.Error("copy", new OperationCanceledException());
            ProblemLog.Error("server", new MarGibFiles.Servers.ServerException(MarGibFiles.Servers.ServerTrouble.WrongLogin));
            ProblemLog.Error("archive", new MarGibFiles.Archives.ArchiveException(MarGibFiles.Archives.ArchiveTrouble.WrongPassword));
            var problem = new IOException("no way");
            ProblemLog.Error("server", problem, server: "sftp://ola:TAJNE@example.com:2222");
            ProblemLog.Error("copy", new IOException("in other words", problem), @"C:\a.txt");
        });
        Same("3", LinesOf(log).Length.ToString(), "lines:\n" + log);
        Same("False", log.Contains("TAJNE").ToString(), "password");
        Same("True", log.Contains("error server code=app server=\"sftp://example.com:2222\" msg=\"no way\"").ToString(), "server");
    }

    public static void TheNextStartTellsOfACrash()
    {
        string folder = OwnFolder("crash");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, "running-999999"), DateTime.UtcNow.ToString("o") + "\n+delete\n-delete\n+copy\n");
        File.WriteAllText(Path.Combine(folder, "crash-999999.txt"), "2026-12-30 11:20:05 crash app code=app msg=\"x\"\n    at Some.Place()\n");
        int told = 0;
        void Tell() => told++;
        ProblemLog.CrashFound += Tell;
        try
        {
            var lines = LinesOf(Logged(folder, () => ProblemLog.Read()));
            Same("2026-12-30 11:20:05 crash app code=app msg=\"x\" doing=copy|    at Some.Place()", lines[0] + "|" + lines[1], "crash");
            Same("True", lines[2].EndsWith(" previous=crash").ToString(), lines[2]);
            Same("1", told.ToString(), "told");

            // The current went out: nothing is known, and nobody is told
            File.WriteAllText(Path.Combine(folder, "running-999999"), DateTime.UtcNow.ToString("o") + "\n");
            lines = LinesOf(Logged(folder, () => Thread.Sleep(3500)));
            Same("True", lines[lines.Length - 2].EndsWith(" previous=unknown").ToString(), lines[lines.Length - 2]);
            Same("1", told.ToString(), "told again");
            lines = LinesOf(Logged(folder, () => ProblemLog.Read()));
            Same("False", lines[lines.Length - 2].Contains("previous=").ToString(), "after a usual end");
        }
        finally { ProblemLog.CrashFound -= Tell; }
    }

    public static void AFolderThatNobodyMayWriteStopsNothing()
    {
        string folder = OwnFolder("closed");
        File.WriteAllText(folder, "a file in place of the folder");
        Same("", Logged(folder, () => { for (int i = 0; i < 3000; i++) ProblemLog.Error("copy", new IOException("x")); Same("", ProblemLog.Read(), "read"); }), "log");
    }

    public static void TheLogStaysSmallAndCanBeDeleted()
    {
        string folder = OwnFolder("size");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, "log.txt"), new string('x', 512 << 10) + "\n", new UTF8Encoding(false));
        Logged(folder, () =>
        {
            ProblemLog.Read();
            Same("True", (new FileInfo(Path.Combine(folder, "log.txt")).Length < 1000).ToString(), "a new file");
            Same("True", File.Exists(Path.Combine(folder, "log-old.txt")).ToString(), "the old one");
            ProblemLog.Clear();
            Same("", ProblemLog.Read(), "after deleting");
            Same("1", Directory.GetFiles(folder).Length.ToString(), "only what tells that the program runs");
        });
    }
}
