using System.Diagnostics;
using System.Text;
using MarGibFiles.Archives;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>Making archives, and reading them back.</summary>
internal static class PackChecks
{
    private static readonly DateTime Then = new(2024, 2, 29, 12, 34, 56, DateTimeKind.Utc);

    private static void InFolder(Action<string> work)
    {
        string folder = Path.Combine(Path.GetTempPath(), "MarGibFilesTest-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        try { work(folder); }
        finally { Directory.Delete(DirectoryReader.LongPath(folder), true); }
    }

    private static string Make(string folder, string name, byte[] bytes)
    {
        string path = Path.Combine(folder, name);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllBytes(path, bytes);
        File.SetLastWriteTimeUtc(path, Then);
        return path;
    }

    private static byte[] Noise(int size, int seed)
    {
        var bytes = new byte[size];
        new Random(seed).NextBytes(bytes);
        return bytes;
    }

    /// <summary>Everything in the archive with its path and contents, in one order.</summary>
    private static string Inside(string archive, string to, string? password = null)
    {
        int asked = 0;
        var opened = Archive.Open(archive, new ArchivePasswords(), (_, _) => asked++ == 0 ? password : null, null, default);
        var done = opened.Unpack(opened.Below(new string[0]), to, new UnpackHelp { Password = (_, _) => asked++ < 2 ? password : null }, default);
        Check.Same(null, done.EndedBy, archive);
        Check.Same(0, done.Skipped.Count, archive);
        return Tree(to);
    }

    private static string Tree(string folder) => string.Join("\n", Directory.GetFileSystemEntries(folder, "*", SearchOption.AllDirectories).OrderBy(p => p, StringComparer.Ordinal).Select(p =>
        p.Substring(folder.Length) + (Directory.Exists(p) ? "" : $" {new FileInfo(p).Length} {Convert.ToBase64String(System.Security.Cryptography.SHA256.Create().ComputeHash(File.ReadAllBytes(p)))} {(File.GetLastWriteTimeUtc(p) - Then).TotalSeconds / 2:0}")));

    public static void EveryFormat() => InFolder(folder =>
    {
        string from = Path.Combine(folder, "from");
        Make(from, @"zażółć\gęślą.txt", Encoding.UTF8.GetBytes(string.Join("\n", Enumerable.Range(0, 30_000))));
        Make(from, @"zażółć\写真.jpg", Noise(700_000, 1));
        Make(from, @"zażółć\empty.txt", new byte[0]);
        Directory.CreateDirectory(Path.Combine(from, @"zażółć\empty folder"));
        Make(from, "one byte", new byte[1]);
        Make(from, "just a piece.bin", new byte[1 << 18]);
        string all = Tree(from);
        foreach (PackFormat format in Enum.GetValues(typeof(PackFormat)))
            foreach (PackStrength strength in Enum.GetValues(typeof(PackStrength)))
                foreach (string? password in ArchivePack.CanHide(format) ? new[] { null, "zażółć 写真" } : new string?[] { null })
                {
                    string name = $"{format} {strength} {password}", target = Path.Combine(folder, "a" + ArchivePack.Endings[(int)format]);
                    long last = 0;
                    var skipped = ArchivePack.Pack(Directory.GetFileSystemEntries(from), target, new PackWish { Format = format, Strength = strength, Password = password, Progress = (done, _, _) => last = done }, default);
                    Check.Same(0, skipped.Count, name);
                    Check.True(last > 0, name);
                    Check.Same(all, Inside(target, Path.Combine(folder, "to"), password), name);
                    Check.Same("a" + ArchivePack.Endings[(int)format], string.Join(" ", Directory.GetFiles(folder).Select(Path.GetFileName)), name);
                    Directory.Delete(Path.Combine(folder, "to"), true);
                    File.Delete(target);
                }
    });

    public static void WhatIsLeftOut() => InFolder(folder =>
    {
        string from = Path.Combine(folder, "from"), target = Path.Combine(folder, "a.zip");
        string good = Make(from, "good.txt", Noise(1000, 2)), locked = Make(from, "locked.txt", Noise(1000, 3)), part = Make(from, "part.txt", Noise(3 << 18, 4));
        Make(from, ".DS_Store", new byte[1]);
        Make(from, "._good.txt", new byte[1]);
        using (new FileStream(locked, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
        using (var piece = new FileStream(part, FileMode.Open, FileAccess.ReadWrite, FileShare.ReadWrite))
        {
            piece.Lock(2 << 18, 100); // the beginning can be read, and the rest cannot
            var skipped = ArchivePack.Pack(new[] { from, good, Path.Combine(folder, "not there") }, target, new PackWish(), default);
            Check.Same("locked.txt not there part.txt", string.Join(" ", skipped.Select(s => Path.GetFileName(s.Path)).OrderBy(n => n, StringComparer.Ordinal)));
            Check.True(skipped.All(s => s.Why != null), "every one has a reason");
        }
        Check.Same("from good.txt", string.Join(" ", Archive.Open(target, new ArchivePasswords(), (_, _) => null, null, default).Entries.Select(e => e.Name)));
    });

    /// <summary>Nothing could be read: an empty archive would look like a copy of the files.</summary>
    public static void NothingIsNotPacked() => InFolder(folder =>
    {
        string locked = Make(Path.Combine(folder, "from"), "locked.txt", Noise(1000, 3)), target = Path.Combine(folder, "a.zip");
        using (new FileStream(locked, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            foreach (string chosen in new[] { locked, Path.GetDirectoryName(locked)!, Path.Combine(folder, "not there") })
            {
                try { ArchivePack.Pack(new[] { chosen }, target, new PackWish(), default); Check.True(false, "packed " + chosen); }
                catch (ArchiveException ex) { Check.True(ex.Trouble == ArchiveTrouble.NotMade && ex.Detail.Contains(Path.GetFileName(chosen == Path.GetDirectoryName(locked) ? locked : chosen) + ": "), ex.Message); }
                Check.Same("from", string.Join(" ", Directory.GetFileSystemEntries(folder).Select(Path.GetFileName)));
            }
        string empty = Directory.CreateDirectory(Path.Combine(folder, "empty")).FullName;
        ArchivePack.Pack(new[] { empty }, target, new PackWish(), default);
        Check.Same("empty", string.Join(" ", Archive.Open(target, new ArchivePasswords(), (_, _) => null, null, default).Entries.Select(e => e.Name)));
    });

    public static void SameNames() => InFolder(folder =>
    {
        string target = Path.Combine(folder, "a.7z");
        ArchivePack.Pack(new[] { Make(folder, @"a\x.txt", new byte[1]), Make(folder, @"b\x.txt", new byte[2]), Make(folder, @"b\y.txt", new byte[3]) }, target, new PackWish { Format = PackFormat.SevenZip }, default);
        Check.Same("a/x.txt b/x.txt y.txt", string.Join(" ", Archive.Open(target, new ArchivePasswords(), (_, _) => null, null, default).Entries.Where(e => !e.IsFolder).Select(e => e.Path).OrderBy(p => p, StringComparer.Ordinal)));
    });

    public static void CancelledAtOnce() => InFolder(folder =>
    {
        string big = Make(folder, "big.bin", Noise(60_000_000, 5)), target = Path.Combine(folder, "a.7z");
        var stop = new CancellationTokenSource();
        var clock = new Stopwatch();
        try
        {
            ArchivePack.Pack(new[] { big }, target, new PackWish { Format = PackFormat.SevenZip, Strength = PackStrength.Strong, Progress = (done, _, _) => { if (done > 5_000_000 && !clock.IsRunning) { clock.Start(); stop.Cancel(); } } }, stop.Token);
            Check.True(false, "it was not cancelled");
        }
        catch (OperationCanceledException) { }
        Check.True(clock.ElapsedMilliseconds < 3000, $"it took {clock.ElapsedMilliseconds} ms");
        Check.Same("big.bin", string.Join(" ", Directory.GetFiles(folder).Select(Path.GetFileName)));
    });

    public static void NamesAndFormats()
    {
        foreach (var (name, format, stem) in new (string, PackFormat?, string)[] { ("a.zip", PackFormat.Zip, "a"), ("a.b.TAR.GZ", PackFormat.TarGz, "a.b"), ("a.tar.zst", PackFormat.TarZst, "a"), ("a", null, "a"), ("a.gz", null, "a.gz") })
        {
            var known = ArchivePack.FormatOf(name);
            Check.Same(format, known.Format, name);
            Check.Same(stem, known.Stem, name);
        }
        Check.Same(@"C:\a", ArchivePack.CommonFolder(new[] { @"C:\a\b\c", @"C:\a\d" }));
        Check.Same(null, ArchivePack.CommonFolder(new[] { @"C:\a", @"D:\a" }));
    }
}
