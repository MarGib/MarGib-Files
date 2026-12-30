using System.Diagnostics;
using System.IO.Compression;
using System.Text;
using MarGibFiles.Archives;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>Changes inside a ZIP, and bringing the earlier versions back.</summary>
internal static class ArchiveChangeChecks
{
    private const string Password = "zażółć 写真";

    private static void InFolder(Action<string> work)
    {
        string folder = Path.Combine(Path.GetTempPath(), "MarGibFilesTest-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        try { work(folder); }
        finally { Directory.Delete(DirectoryReader.LongPath(folder), true); }
    }

    private static string Make(string path, string text)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
        return path;
    }

    private static Archive Open(string zip, string? password = null) => Archive.Open(zip, new ArchivePasswords(), (_, _) => password, null, default);

    /// <summary>All files with their contents, and folders, as the program that reads archives finds them.</summary>
    private static string Inside(string zip, string? password = null)
    {
        string to = zip + "." + Guid.NewGuid().ToString("N");
        var archive = Open(zip, password);
        var done = archive.Unpack(archive.Below(new string[0]), to, new UnpackHelp { Password = (_, wasWrong) => wasWrong ? null : password }, default);
        Check.Same(null, done.EndedBy, zip);
        Check.Same(0, done.Skipped.Count, zip);
        string all = string.Join(" ", Directory.GetFileSystemEntries(to, "*", SearchOption.AllDirectories).OrderBy(p => p, StringComparer.Ordinal)
            .Select(p => p.Substring(to.Length + 1).Replace('\\', '/') + (Directory.Exists(p) ? "/" : "=" + File.ReadAllText(p))));
        Directory.Delete(to, true);
        return all;
    }

    private static string Change(string zip, Action<ArchivePlan> plan, string? password = null)
    {
        var (wish, skipped) = (new ArchivePlan(), new List<(string, Exception?)>());
        plan(wish);
        string id = Open(zip, password).Change(wish, password, skipped, (_, _, _) => { }, default);
        Check.Same(0, skipped.Count);
        return id;
    }

    private static PackItem Item(string path, string name) => new() { Path = path, Name = name, Size = new FileInfo(path).Length, Time = File.GetLastWriteTimeUtc(path) };

    private static string Sample(string folder, string? password = null)
    {
        string from = Path.Combine(folder, "from"), zip = Path.Combine(folder, "a.zip");
        Make(Path.Combine(from, @"lato\morze.txt"), "sea");
        Make(Path.Combine(from, @"lato\góry\szczyt.txt"), "top");
        Make(Path.Combine(from, @"zima\śnieg.txt"), "snow");
        Make(Path.Combine(from, "a.txt"), "a");
        ArchivePack.Pack(Directory.GetFileSystemEntries(from), zip, new PackWish { Password = password }, default);
        Directory.Delete(from, true);
        return zip;
    }

    public static void EveryChange() => InFolder(folder =>
    {
        foreach (string? password in new[] { null, Password })
        {
            string zip = Sample(folder, password), start = Inside(zip, password);
            Check.Same("a.txt=a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze.txt=sea zima/ zima/śnieg.txt=snow", start);
            Change(zip, p => p.Remove.Add("lato"), password);
            Check.Same("a.txt=a zima/ zima/śnieg.txt=snow", Inside(zip, password));
            Change(zip, p => { p.Rename["ZIMA"] = "zażółć"; p.Rename["a.txt"] = "b.txt"; p.Folders.Add("nowy"); }, password);
            Check.Same("b.txt=a nowy/ zażółć/ zażółć/śnieg.txt=snow", Inside(zip, password));
            // The only file of a folder goes out, and the folder stays
            Change(zip, p => p.Rename["zażółć/śnieg.txt"] = "nowy/lód.txt", password);
            Check.Same("b.txt=a nowy/ nowy/lód.txt=snow zażółć/", Inside(zip, password));
            string one = Make(Path.Combine(folder, "1.txt"), "one"), two = Make(Path.Combine(folder, "2.txt"), "two");
            Change(zip, p => p.Add.AddRange(new[] { Item(one, "B.TXT"), Item(two, "nowy/dwa.txt") }), password);
            Check.Same("B.TXT=one nowy/ nowy/dwa.txt=two nowy/lód.txt=snow zażółć/", Inside(zip, password));
            // Names change places, and one only changes the size of its letters
            Change(zip, p => { p.Rename["nowy/dwa.txt"] = "nowy/lód.txt"; p.Rename["nowy/lód.txt"] = "nowy/dwa.txt"; p.Rename["b.txt"] = "b.txt"; }, password);
            Check.Same("b.txt=one nowy/ nowy/dwa.txt=snow nowy/lód.txt=two zażółć/", Inside(zip, password));
            if (password != null) Check.True(Open(zip, password).Entries.Where(e => !e.IsFolder).All(e => e.IsEncrypted), "every file has a password");
            Check.Same("1.txt 2.txt a.zip", string.Join(" ", Directory.GetFileSystemEntries(folder).Select(Path.GetFileName)));
            ArchiveVersions.Forget(zip);
            File.Delete(zip);
        }
    });

    public static void ThereAndBack() => InFolder(folder =>
    {
        string zip = Sample(folder);
        File.SetLastWriteTimeUtc(zip, new DateTime(2024, 1, 2, 3, 4, 5, DateTimeKind.Utc));
        var states = new List<byte[]> { File.ReadAllBytes(zip) };
        var steps = new List<string>();
        foreach (string name in new[] { "x1", "x2", "x3" })
        {
            steps.Add(Change(zip, p => p.Folders.Add(name)));
            states.Add(File.ReadAllBytes(zip));
        }
        // To the beginning and to the end, two times
        for (int turn = 0; turn < 2; turn++)
        {
            for (int n = 2; n >= 0; n--)
            {
                steps[n] = ArchiveVersions.GoBack(steps[n]);
                Check.True(File.ReadAllBytes(zip).SequenceEqual(states[n]), $"back to {n}");
            }
            Check.Same(new DateTime(2024, 1, 2, 3, 4, 5), File.GetLastWriteTimeUtc(zip));
            for (int n = 0; n < 3; n++)
            {
                steps[n] = ArchiveVersions.GoBack(steps[n]);
                Check.True(File.ReadAllBytes(zip).SequenceEqual(states[n + 1]), $"forward to {n + 1}");
            }
        }
        Check.Same("a.zip", string.Join(" ", Directory.GetFileSystemEntries(folder).Select(Path.GetFileName)));
        // Somebody else has changed it meanwhile
        File.AppendAllText(zip, "!");
        Check.Same(ArchiveTrouble.ChangedMeanwhile, TroubleOf(() => ArchiveVersions.GoBack(steps[2])));
        ArchiveVersions.Forget(zip);
        Check.Same(ArchiveTrouble.NoOldVersion, TroubleOf(() => ArchiveVersions.GoBack(steps[2])));
        // The folder can go although old versions were open
        var again = Sample(Path.Combine(folder, "in"));
        Change(again, p => p.Folders.Add("y"));
        Directory.Delete(Path.Combine(folder, "in"), true);
        ArchiveVersions.Forget(again);
        // Only so many are kept
        zip = Sample(Path.Combine(folder, "many"));
        steps = Enumerable.Range(0, 12).Select(n => Change(zip, p => p.Folders.Add("n" + n))).ToList();
        for (int n = 11; n > 1; n--) ArchiveVersions.GoBack(steps[n]);
        Check.Same(ArchiveTrouble.NoOldVersion, TroubleOf(() => ArchiveVersions.GoBack(steps[1])));
        ArchiveVersions.Forget(zip);
    });

    private static ArchiveTrouble TroubleOf(Action work)
    {
        try { work(); return ArchiveTrouble.None; }
        catch (ArchiveException ex) { return ex.Trouble; }
    }

    public static void WhatIsRefused() => InFolder(folder =>
    {
        string zip = Sample(folder), other = Make(Path.Combine(folder, "o.txt"), "o");
        var before = File.ReadAllBytes(zip);
        foreach (var plan in new Action<ArchivePlan>[]
        {
            p => p.Folders.Add("LATO"), p => p.Rename["a.txt"] = "lato", p => p.Rename["lato"] = "lato/w środku", p => p.Rename["lato/morze.txt"] = "a.txt",
            p => p.Add.Add(Item(other, "zima")), p => p.Add.Add(Item(other, "a.txt/x")), p => { p.Rename["a.txt"] = "q"; p.Rename["lato"] = "q"; }
        }) Check.Same(ArchiveTrouble.Taken, TroubleOf(() => Change(zip, plan)));
        try { Change(zip, p => p.Remove.Add("nie ma")); Check.True(false, "it is not there"); } catch (FileNotFoundException) { }
        // Changed after it was opened
        var archive = Open(zip);
        File.SetLastWriteTimeUtc(zip, DateTime.UtcNow.AddMinutes(-9));
        var wish = new ArchivePlan();
        wish.Folders.Add("z");
        Check.Same(ArchiveTrouble.ChangedMeanwhile, TroubleOf(() => archive.Change(wish, null, new(), (_, _, _) => { }, default)));
        // A file that cannot be read is told, and cancelling leaves everything as it was
        using (new FileStream(other, FileMode.Open, FileAccess.Read, FileShare.None))
        {
            var skipped = new List<(string, Exception?)>();
            wish = new ArchivePlan { Add = { new PackItem { Path = other, Name = "bad.txt", Size = 1 }, Item(zip, "good.bin") } };
            var stop = new CancellationTokenSource();
            try { Open(zip).Change(wish, null, skipped, (_, _, _) => stop.Cancel(), stop.Token); Check.True(false, "it was not cancelled"); }
            catch (OperationCanceledException) { }
            Check.Same("o.txt", string.Join(" ", skipped.Select(s => Path.GetFileName(s.Item1))));
        }
        Check.True(File.ReadAllBytes(zip).SequenceEqual(before), "it is as it was");
        Check.Same("a.zip o.txt", string.Join(" ", Directory.GetFileSystemEntries(folder).Select(Path.GetFileName)));

        Check.Same(ArchiveLock.Open, Open(zip).LookAtLock());
        string odd = Path.Combine(folder, "odd.zip");
        File.WriteAllBytes(odd, Encoding.ASCII.GetBytes("MZ something before").Concat(before).ToArray());
        Check.Same(ArchiveLock.ReadOnly, Open(odd).LookAtLock());
        File.WriteAllBytes(odd, before);
        Change(odd, p => p.Folders.Add("META-INF"));
        Change(odd, p => p.Add.Add(Item(other, "META-INF/CERT.RSA")));
        Check.Same(ArchiveLock.Signed, Open(odd).LookAtLock());
        string seven = Path.Combine(folder, "a.7z");
        ArchivePack.Pack(new[] { other }, seven, new PackWish { Format = PackFormat.SevenZip }, default);
        Check.Same(ArchiveLock.ReadOnly, Open(seven).LookAtLock());
        ArchiveVersions.Forget(odd);
    });

    /// <summary>Archives of other programs: written on the way, with a comment, with rights and names of their own.</summary>
    public static void MadeByOthers() => InFolder(folder =>
    {
        string zip = Path.Combine(folder, "stream.zip"), one = Make(Path.Combine(folder, "1.txt"), "one");
        using (var to = new OneWay(File.Create(zip)))
        using (var made = new ZipArchive(to, ZipArchiveMode.Create))
            foreach (string name in new[] { "a/b.txt", "a/c.txt", "ąę/d.txt" })
                using (var w = new StreamWriter(made.CreateEntry(name).Open())) w.Write(name);
        var bytes = File.ReadAllBytes(zip);
        bytes[bytes.Length - 2] = 5;
        File.WriteAllBytes(zip, bytes.Concat(Encoding.ASCII.GetBytes("hello")).ToArray());
        Check.Same(ArchiveLock.Open, Open(zip).LookAtLock());
        Change(zip, p => { p.Remove.Add("a/b.txt"); p.Rename["ąę"] = "x"; p.Add.Add(Item(one, "a/1.txt")); });
        Check.Same("a/ a/1.txt=one a/c.txt=a/c.txt x/ x/d.txt=ąę/d.txt", Inside(zip));
        Check.True(Encoding.ASCII.GetString(File.ReadAllBytes(zip)).EndsWith("hello", StringComparison.Ordinal), "the comment stays");
        using (var other = ZipFile.OpenRead(zip)) // another reader finds the same
            Check.Same("a/c.txt=a/c.txt x/d.txt=ąę/d.txt a/1.txt=one", string.Join(" ", other.Entries.Where(e => e.Name.Length > 0).Select(e => { using var r = new StreamReader(e.Open()); return e.FullName + "=" + r.ReadToEnd(); })));
        ArchiveVersions.Forget(zip);

        foreach (string from in Directory.GetFiles(@"shared\archives\cases", "*.zip"))
        {
            string name = Path.GetFileName(from), copy = Path.Combine(folder, name);
            File.Copy(from, copy);
            Archive archive;
            try { archive = Archive.Open(copy, new ArchivePasswords(), (_, _) => null, null, default); }
            catch (Exception ex) when (ex is ArchiveException or OperationCanceledException) { continue; }
            if (archive.LookAtLock() != ArchiveLock.Open) continue;
            string Listed(Archive of) => string.Join("|", of.Entries.Where(e => !e.IsFolder).Select(e => $"{e.Path} {e.Size} {e.Crc} {e.Time}"));
            string before = Listed(archive);
            var plan = new ArchivePlan();
            plan.Folders.Add("added by this program");
            try { archive.Change(plan, null, new(), (_, _, _) => { }, default); }
            catch (ArchiveException ex) { Check.Same("", ex.Message, name); }
            Check.Same(before, Listed(Open(copy)), name);
            Done.Add(name);
            ArchiveVersions.Forget(copy);
        }
        Check.True(Done.Count > 8, string.Join(" ", Done));
        Done.Clear();
    });

    private static readonly List<string> Done = new();

    /// <summary>A stream without a way back.</summary>
    private sealed class OneWay : Stream
    {
        private readonly Stream _to;
        public OneWay(Stream to) => _to = to;
        public override bool CanRead => false;
        public override bool CanSeek => false;
        public override bool CanWrite => true;
        public override long Length => throw new NotSupportedException();
        private long _at;
        public override long Position { get => _at; set => throw new NotSupportedException(); }
        public override void Flush() => _to.Flush();
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) { _to.Write(buffer, offset, count); _at += count; }
        protected override void Dispose(bool isSure) { _to.Dispose(); base.Dispose(isSure); }
    }

    /// <summary>More entries than the old kind of list can count.</summary>
    public static void Many() => InFolder(folder =>
    {
        string zip = Path.Combine(folder, "many.zip");
        using (var made = ZipFile.Open(zip, ZipArchiveMode.Create))
            for (int n = 0; n < 70_000; n++) made.CreateEntry($"f{n % 100}/{n}.txt", CompressionLevel.NoCompression);
        var archive = Open(zip);
        Check.Same(ArchiveLock.Open, archive.LookAtLock());
        var clock = Stopwatch.StartNew();
        var plan = new ArchivePlan();
        plan.Remove.Add("f7");
        plan.Rename["f8"] = "ósmy";
        archive.Change(plan, null, new(), (_, _, _) => { }, default);
        Console.WriteLine($"  70 000 entries changed in {clock.ElapsedMilliseconds} ms");
        var after = Open(zip);
        Check.Same(69_300, after.Entries.Count(e => !e.IsFolder));
        Check.Same(700, after.Entries.Count(e => e.Path.StartsWith("ósmy/", StringComparison.Ordinal)));
        ArchiveVersions.Forget(zip);
    });

    /// <summary>The program that reads archives always answers to the end, also when many of them share the processor.</summary>
    public static void TheReaderEndsWell()
    {
        int count = int.TryParse(Environment.GetEnvironmentVariable("RUNS"), out int wanted) ? wanted : 400;
        var clock = Stopwatch.StartNew();
        var cases = Directory.GetFiles(Path.GetFullPath(@"shared\archives\cases")).Where(f => Path.GetFileName(f) is "deflate.zip" or "lzma2.7z" or "gzip.tar.gz" or "disc.iso" or "blake5.rar").ToList();
        Check.Same(5, cases.Count);
        int cut = 0, runs = 0;
        Parallel.For(0, count, new ParallelOptions { MaxDegreeOfParallelism = 4 * Environment.ProcessorCount }, n =>
        {
            var parts = new[] { cases[n % cases.Count] };
            using var reader = new ArchiveReader(n / 5 % 2 == 0 ? "list" : "test", parts, null, null, default);
            try { while (reader.Next() != 'Q') { } Interlocked.Increment(ref runs); }
            catch (ArchiveException) when (reader.WasCut) { Interlocked.Increment(ref cut); }
            catch (Exception ex) { lock (Done) Done.Add(parts[0] + " " + ex); }
        });
        Console.WriteLine($"  the reader ran {count} times in {clock.ElapsedMilliseconds} ms");
        Check.Same("", string.Join("\n", Done.Take(3)));
        Check.Same($"{count} 0", $"{runs} {cut}");
    }
}
