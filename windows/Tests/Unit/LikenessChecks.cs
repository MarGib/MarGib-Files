using System.Text;
using MarGibFiles.Archives;

namespace MarGibFiles.Tests;

/// <summary>Comparing a file in an archive with one on a disk.</summary>
internal static class LikenessChecks
{
    private static readonly DateTime Noon = new(2024, 7, 1, 12, 0, 0);

    public static void Contents()
    {
        string file = Path.GetTempFileName();
        try
        {
            File.WriteAllBytes(file, Encoding.ASCII.GetBytes("123456789"));
            var there = new ArchiveLikeness.Side { Size = 9, Time = Noon, File = file };
            Check.True(ArchiveLikeness.IsSame(new() { Size = 9, Time = Noon.AddDays(3), Sum = 0xCBF43926 }, there, default, out bool isGuess) && !isGuess, "the same with another time");
            Check.True(!ArchiveLikeness.IsSame(new() { Size = 9, Time = Noon, Sum = 1 }, there, default, out isGuess) && !isGuess, "different with the same time");
            Check.True(!ArchiveLikeness.IsSame(new() { Size = 8, Time = Noon, Sum = 0xCBF43926 }, there, default, out isGuess) && !isGuess, "another size");
            Check.True(ArchiveLikeness.IsSame(there, new() { Size = 9, Time = Noon.AddHours(1) }, default, out isGuess) && isGuess, "no sum in the archive");
            Check.True(ArchiveLikeness.IsSame(new() { Size = 9, Sum = 5 }, new() { Size = 9, Sum = 5 }, default, out isGuess) && !isGuess, "two archives");
            Check.True(ArchiveLikeness.IsSame(new() { Size = 9, Time = Noon, Sum = 5 }, new() { Size = 9, Time = Noon }, default, out isGuess) && isGuess, "a server");
        }
        finally { File.Delete(file); }
    }

    public static void Times()
    {
        foreach (var (seconds, isSame) in new[] { (0, true), (2, true), (3, false), (3598, true), (-3602, true), (3603, false), (7200, false) })
            Check.Same(isSame, ArchiveLikeness.IsSameTime(Noon, Noon.AddSeconds(seconds)), $"{seconds} s");
        Check.True(ArchiveLikeness.IsSameTime(DateTime.MinValue, Noon), "a time that is not known");
    }
}
