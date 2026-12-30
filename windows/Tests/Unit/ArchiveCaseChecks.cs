using System.Globalization;
using System.Web.Script.Serialization;
using MarGibFiles.Archives;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>Opens and unpacks the archives of shared/archives/cases with the program that reads them. The cases are shared with the versions for macOS and Ubuntu.</summary>
internal static class ArchiveCaseChecks
{
    private const string Folder = @"shared\archives\cases";
    private static readonly Dictionary<string, object> All =
        (Dictionary<string, object>)new JavaScriptSerializer { MaxJsonLength = int.MaxValue }.DeserializeObject(File.ReadAllText(Folder + @"\cases.json"));

    private static object[] List(object? value) => (object[]?)value ?? new object[0];
    private static object? Get(object of, string key) => ((Dictionary<string, object>)of).TryGetValue(key, out var value) ? value : null;
    private static string Text(object of, string key) => (string)Get(of, key)!;
    private static uint[] Table => _table ??= Enumerable.Range(0, 256).Select(n => { uint c = (uint)n; for (int k = 0; k < 8; k++) c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1; return c; }).ToArray();
    private static uint[]? _table;

    private static uint Crc(string file) => ~File.ReadAllBytes(LongPath(file)).Aggregate(0xFFFFFFFFu, (c, b) => Table[(c ^ b) & 255] ^ (c >> 8));
    private static string LongPath(string path) => DirectoryReader.LongPath(Path.GetFullPath(path));

    /// <summary>What Windows makes of a name; and two names that differ only in the letters of one sort cannot be both there.</summary>
    private static string NameHere(string path) => string.Join("/", path.Split('/').Select(p => Archive.PlainPath("x/" + p)!.Substring(2)));

    private static void InFolder(Action<string> work)
    {
        string folder = Path.Combine(Path.GetTempPath(), "MarGibFilesTest-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        try { work(folder); }
        finally { Delete(LongPath(folder)); }
    }

    /// <summary>The way of .NET does not know paths that are too long for old programs.</summary>
    private static void Delete(string folder)
    {
        foreach (string file in Directory.GetFiles(folder)) File.Delete(LongPath(file));
        foreach (string inner in Directory.GetDirectories(folder)) Delete(LongPath(inner));
        Directory.Delete(folder);
    }

    private static Archive Open(string file, string? password, List<string> asked) =>
        Archive.Open(Path.GetFullPath(file), new ArchivePasswords(), (name, _) => { asked.Add(name); return asked.Count == 1 ? "wrong" : password; }, null, default);

    public static void Cases()
    {
        var before = CultureInfo.CurrentCulture;
        var problems = new List<string>();
        try
        {
            foreach (var c in List(All["cases"]))
                foreach (string part in List(Get(c, "files")))
                {
                    CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo(Get(c, "language") as string ?? "en-US");
                    try { InFolder(to => One(c, Path.Combine(Folder, part), to)); }
                    catch (Exception ex) { problems.Add($"{part}: {ex.GetType().Name} {ex.Message}"); }
                }
        }
        finally { CultureInfo.CurrentCulture = before; }
        Check.True(problems.Count == 0, string.Join("\n  ", problems));
    }

    private static void One(object c, string file, string to)
    {
        var asked = new List<string>();
        string? password = Get(c, "password") as string;
        if (Get(c, "error") != null) { Check.Same(ArchiveTrouble.NoArchive, Check.Throws<ArchiveException>(() => Open(file, null, asked)).Trouble); return; }
        var archive = Open(file, password, asked);
        Check.Same(Get(c, "names_need_password") is true ? 2 : 0, asked.Count, "passwords for the names");
        Check.Same(Text(c, "format"), archive.Format);
        Check.Same(Get(c, "has_old_names") is true, archive.HasOldNames, "old names");
        Check.Same(Get(c, "unsafe") as int? ?? 0, archive.UnsafeNames.Count, "names that lead out");
        Check.Same(null, archive.Missing);

        var entries = List(Get(c, "entries") is string ? All["content"] : Get(c, "entries"));
        bool isRenumbered = Get(c, "same_names") is true;
        var fails = (Dictionary<string, object>?)Get(c, "fails");
        var here = archive.Entries.Where(e => e.Number != null).ToList();
        if (!isRenumbered) foreach (var e in entries.Where(e => Text(e, "kind") is "file" or "copy")) Check.True(here.Any(h => h.Path == NameHere(Text(e, "path"))), "not in the list: " + Text(e, "path"));
        foreach (var e in entries.Where(e => Get(e, "size") != null && !isRenumbered))
            Check.Same(Convert.ToInt64(Get(e, "size")), here.First(h => h.Path == NameHere(Text(e, "path"))).Size, Text(e, "path"));

        var done = archive.Unpack(archive.Below(new string[0]), to, new UnpackHelp { Password = (name, _) => { asked.Add(name); return asked.Count == 1 ? "wrong" : password; } }, default);
        if (password == null) Check.Same(0, asked.Count, "passwords");
        else Check.True(asked.Count == 2, "the password was asked for " + asked.Count + " times");
        Check.Same(null, done.EndedBy?.Message);
        var bad = done.Skipped.Where(s => s.Why != null).ToDictionary(s => s.Name, s => (s.Why as ArchiveException)?.Trouble.ToString().ToLowerInvariant() ?? s.Why!.Message);
        foreach (var fail in fails ?? new()) Check.Same((string)fail.Value, bad.TryGetValue(fail.Key, out string? why) ? why : null, fail.Key);
        // deflate64.zip has a third such file, which the list does not name
        Check.True(bad.Values.All(why => fails?.ContainsValue(why) == true), "left out: " + string.Join(", ", bad.Select(b => b.Key + ": " + b.Value)));

        var sums = entries.Where(e => Text(e, "kind") is "file" or "copy" && Get(e, "crc") != null && !bad.ContainsKey(Text(e, "path"))).ToList();
        if (isRenumbered)
            Check.Same(string.Join(" ", sums.Select(e => Convert.ToUInt32(Get(e, "crc"))).OrderBy(x => x)), string.Join(" ", done.Places.Values.Where(File.Exists).Select(Crc).OrderBy(x => x)), "sums");
        else
            foreach (var e in sums)
            {
                string path = Path.Combine(to, NameHere(Text(e, "path")).Replace('/', '\\'));
                Check.True(File.Exists(LongPath(path)), "not unpacked: " + Text(e, "path"));
                Check.Same(Convert.ToUInt32(Get(e, "crc")), Crc(path), Text(e, "path"));
                if (Get(e, "time") != null) Check.True(Math.Abs((File.GetLastWriteTimeUtc(LongPath(path)) - DateTimeOffset.FromUnixTimeSeconds(Convert.ToInt64(Get(e, "time"))).UtcDateTime).TotalHours) <= 14, "time of " + path);
            }
        Check.True(!Directory.EnumerateFiles(LongPath(to), "*.mgpart", SearchOption.AllDirectories).Any(), "a part was left");

        // Testing finds the same as unpacking
        Check.Same(bad.Count, archive.Test((_, wasWrong) => password, (_, _) => { }, default).Count, "tested");
    }

    public static void CancelledPasswordLeavesNothing() => InFolder(to =>
    {
        var archive = Archive.Open(Path.GetFullPath(Folder + @"\password.7z"), new ArchivePasswords(), (_, _) => null, null, default);
        var done = archive.Unpack(archive.Below(new string[0]), to, new UnpackHelp(), default);
        Check.True(done.EndedBy is OperationCanceledException && done.Made.Count == 0, "ended");
        Check.Same(0, Directory.GetFileSystemEntries(to).Length);
    });

    /// <summary>One byte is changed, or the end is missing. Whatever still comes out has to be right.</summary>
    public static void Damage()
    {
        var right = new HashSet<uint>(List(All["content"]).Where(e => Get(e, "crc") != null).Select(e => Convert.ToUInt32(Get(e, "crc"))));
        var problems = new List<string>();
        var damages = List(All["damage"]).Cast<string>().SelectMany(name => Enumerable.Range(0, 16).Select(n => (name, n)));
        System.Threading.Tasks.Parallel.ForEach(damages, new System.Threading.Tasks.ParallelOptions { MaxDegreeOfParallelism = 6 }, d => InFolder(to =>
        {
            var (name, n) = d;
            var c = List(All["cases"]).First(x => List(Get(x, "files")).Contains(name));
            var bytes = File.ReadAllBytes(Path.Combine(Folder, name));
            int at = (int)((n + 0.5) / 16 * bytes.Length);
            if (n % 4 == 3) Array.Resize(ref bytes, at); else bytes[at] ^= (byte)(1 << n % 8);
            string file = Path.Combine(to, name), result = Path.Combine(to, "out");
            File.WriteAllBytes(file, bytes);
            Directory.CreateDirectory(result);
            var watch = System.Diagnostics.Stopwatch.StartNew();
            string? password = Get(c, "password") as string;
            try
            {
                var archive = Archive.Open(file, new ArchivePasswords(), (_, wasWrong) => wasWrong ? null : password, null, default);
                var done = archive.Unpack(archive.Below(new string[0]), result, new UnpackHelp { Password = (_, wasWrong) => wasWrong ? null : password }, default);
                int wrong = done.Places.Values.Where(p => File.Exists(p) && !right.Contains(Crc(p))).Count();
                if (wrong > 0) lock (problems) problems.Add($"{name}, byte {at}: {wrong} wrong files without a word");
            }
            catch (Exception ex) when (ex is ArchiveException or OperationCanceledException) { }
            catch (Exception ex) { lock (problems) problems.Add($"{name}, byte {at}: {ex.GetType().Name} {ex.Message}"); }
            if (watch.Elapsed.TotalSeconds > 10) lock (problems) problems.Add($"{name}, byte {at}: took {watch.Elapsed.TotalSeconds:0} s");
        }));
        Check.True(problems.Count == 0, string.Join("\n  ", problems));
    }
}
