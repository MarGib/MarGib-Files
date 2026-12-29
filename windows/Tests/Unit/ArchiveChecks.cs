using System.IO;
using System.IO.Compression;
using System.Text;
using MarGibFiles.Archives;

namespace MarGibFiles.Tests;

/// <summary>What an archive is and what its names mean. Reading the contents has checks of its own, with the shared archives.</summary>
internal static class ArchiveChecks
{
    private static void InFolder(Action<string> work)
    {
        string folder = Path.Combine(Path.GetTempPath(), "MarGibFilesTest-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        try { work(folder); }
        finally { Directory.Delete(folder, true); }
    }

    public static void NamesWithoutEndings()
    {
        foreach (var (name, stem) in new[]
        {
            ("photos.zip", "photos"), ("photos.tar.gz", "photos"), ("photos.tgz", "photos"), ("photos.part2.rar", "photos"), ("photos.r00", "photos"), ("photos.7z.001", "photos"),
            ("photos.2024.zip", "photos.2024"), ("text.txt.gz", "text.txt"), (".zip", ".zip"), ("no ending", "no ending"), ("a.TAR.XZ", "a")
        }) Check.Same(stem, ArchiveFormat.Stem(@"C:\x\" + name), name);
        foreach (var (name, inside) in new[] { ("a.txt.gz", "a.txt"), ("a.tgz", "a.tar"), ("a.gz", "a"), (".gz", ".gz.out"), ("strange", "strange.out") })
            Check.Same(inside, ArchiveFormat.PackedName(name), name);
    }

    public static void Parts() => InFolder(folder =>
    {
        void Make(params string[] names) { foreach (string n in names) File.WriteAllText(Path.Combine(folder, n), "x"); }
        string Of(string name)
        {
            var (paths, missing) = ArchiveFormat.PartsOf(Path.Combine(folder, name));
            return string.Join(" ", paths.Select(Path.GetFileName)) + (missing == null ? "" : " -" + missing);
        }
        Make("a.part01.rar", "a.part02.rar", "a.part03.rar", "b.rar", "b.r00", "b.r01", "c.7z.001", "c.7z.003", "d.part2.rar", "e.zip", "e.z01", "f.zip", "g.zip.001", "g.zip.002", "other.part01.rar");
        Check.Same("a.part01.rar a.part02.rar a.part03.rar", Of("a.part02.rar"));
        Check.Same("b.rar b.r00 b.r01", Of("b.r01"));
        Check.Same("b.rar b.r00 b.r01", Of("b.rar"));
        Check.Same("c.7z.001 -c.7z.002", Of("c.7z.003"));
        Check.Same("g.zip.001 g.zip.002", Of("g.zip.001"));
        Check.Same("f.zip", Of("f.zip"));
        Check.Same("other.part01.rar", Of("other.part01.rar"));
        foreach (var (name, trouble) in new[] { ("d.part2.rar", ArchiveTrouble.PartMissing), ("e.zip", ArchiveTrouble.CutZip), ("e.z01", ArchiveTrouble.CutZip) })
            try { Of(name); Check.True(false, name); }
            catch (ArchiveException ex) { Check.Same(trouble, ex.Trouble, name); }
        Check.Same("a.part04.rar", ArchiveFormat.NextName(new[] { "a.part03.rar" }));
        Check.Same("b.s00", ArchiveFormat.NextName(new[] { "b.r99" }));
        Check.Same("b.r00", ArchiveFormat.NextName(new[] { "b.rar" }));
        Check.Same("c.7z.010", ArchiveFormat.NextName(new[] { "c.7z.009" }));
        Check.Same(null, ArchiveFormat.NextName(new[] { "f.zip" }));
    });

    public static void KnownByTheFirstBytes() => InFolder(folder =>
    {
        string Make(string name, byte[] bytes)
        {
            string path = Path.Combine(folder, name);
            File.WriteAllBytes(path, bytes);
            return path;
        }
        byte[] zip;
        using (var memory = new MemoryStream())
        {
            using (var made = new ZipArchive(memory, ZipArchiveMode.Create, true)) made.CreateEntry("a.txt");
            zip = memory.ToArray();
        }
        Check.True(ArchiveFormat.OpensAsFolder(Make("a.zip", zip)), "zip");
        Check.True(ArchiveFormat.OpensAsFolder(Make("no ending", zip)), "zip without an ending");
        Check.True(ArchiveFormat.IsArchive(Make("a.docx", zip)) && !ArchiveFormat.OpensAsFolder(Path.Combine(folder, "a.docx")), "a document stays one");
        Check.True(!ArchiveFormat.IsArchive(Make("false.zip", Encoding.ASCII.GetBytes("only text"))), "a wrong name");
        Check.True(!ArchiveFormat.IsArchive(Make("empty.zip", new byte[0])), "empty");
        Check.True(!ArchiveFormat.IsArchive(Path.Combine(folder, "not there.zip")), "not there");
        var tar = new byte[1024];
        Encoding.ASCII.GetBytes("a.txt").CopyTo(tar, 0);
        for (int i = 148; i < 156; i++) tar[i] = 32;
        Encoding.ASCII.GetBytes(Convert.ToString(tar.Take(512).Sum(b => b), 8).PadLeft(6, '0')).CopyTo(tar, 148);
        Check.True(ArchiveFormat.IsArchive(Make("old.tar", tar)), "TAR without a mark");
        Check.True(!ArchiveFormat.IsArchive(Make("zero.bin", new byte[40000])), "only zeros");
        var disc = new byte[0x8000 + 2048];
        Encoding.ASCII.GetBytes("\u0001CD001").CopyTo(disc, 0x8000);
        Check.True(ArchiveFormat.IsArchive(Make("disc", disc)), "ISO");
        foreach (string name in new[] { "a.zip", "a.7z.001", "a.r00", "a.TGZ", "a.iso" }) Check.True(ArchiveFormat.LooksLikeOne(name), name);
        foreach (string name in new[] { "a.txt", "zip", "a.docx", "a" }) Check.True(!ArchiveFormat.LooksLikeOne(name), name);
    });

    public static void NamesThatLeadOut()
    {
        foreach (string name in new[] { "../a", "a/../../b", @"..\a", @"C:\a", "c:/a", "C:", @"\\server\share\a", "//server/a", "a\0b" }) Check.Same(null, Archive.PlainPath(name), name);
        foreach (var (name, plain) in new[]
        {
            ("a/b.txt", "a/b.txt"), ("./a//b", "a/b"), ("/a/b/", "a/b"), (@"a\b", "a/b"), (".", ""), ("a/..b", "a/..b"), ("a:b", "a_b"), ("CON.txt", "_CON.txt"), ("a /b.", "a/b"), ("what?.txt", "what_.txt")
        }) Check.Same(plain, Archive.PlainPath(name), name);
    }
}
