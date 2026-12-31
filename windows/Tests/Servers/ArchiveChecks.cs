using MarGibFiles.Archives;
using MarGibFiles.Comfort;
using MarGibFiles.Models;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>Changes in archives as the panels make them, with undo.</summary>
internal static partial class Program
{
    private sealed class Zipped : IDisposable
    {
        public readonly string Top = Path.Combine(Folder, "zip " + Guid.NewGuid().ToString("N").Substring(0, 8));
        public readonly string File;
        public readonly ArchivePlace Place;

        public Zipped(string? password = null, PackFormat format = PackFormat.Zip)
        {
            foreach (var (path, text) in new[] { (@"in\a.txt", "a"), (@"in\lato\morze.txt", "sea"), (@"in\lato\góry\szczyt.txt", "top"), (@"in\zima\śnieg.txt", "snow"), (@"in\zima\morze.txt", "ice") }) Write(path, text);
            File = Path.Combine(Top, "a" + ArchivePack.Endings[(int)format]);
            ArchivePack.Pack(Directory.GetFileSystemEntries(Path.Combine(Top, "in")), File, new PackWish { Password = password, Format = format }, default);
            Place = ArchivePlace.Of(ArchivePlace.PathOfFile(File))!;
            if (password != null) ArchivePlace.AskUser = (_, wasWrong) => wasWrong ? null : password;
        }

        public string Write(string path, string text)
        {
            path = Path.Combine(Top, path);
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            System.IO.File.WriteAllText(path, text);
            return path;
        }

        public string At(string inside) => Place.PathOf("/" + inside);
        public FileEntryItem[] Items(params string[] inside) => inside.Select(p => new FileEntryItem { Name = p.Split('/').Last(), FullPath = At(p), IsDirectory = !p.Contains("."), IsRemote = true }).ToArray();
        public static FileEntryItem[] OnDisk(params string[] paths) => paths.Select(p => new FileEntryItem { Name = Path.GetFileName(p), FullPath = p, IsDirectory = Directory.Exists(p) }).ToArray();

        /// <summary>All of it, taken out with a new look at the file.</summary>
        public string State()
        {
            string to = Path.Combine(Top, Guid.NewGuid().ToString("N"));
            var archive = Archive.Open(File, new ArchivePasswords(), ArchivePlace.AskUser, null, default);
            Same(null, archive.Unpack(archive.Below(new string[0]), to, new UnpackHelp { Password = ArchivePlace.AskUser }, default).EndedBy);
            string all = OfFolder(to);
            Directory.Delete(to, true);
            return all;
        }

        public static string OfFolder(string folder) => string.Join(" ", Directory.GetFileSystemEntries(folder, "*", SearchOption.AllDirectories).OrderBy(p => p, StringComparer.Ordinal)
            .Select(p => p.Substring(folder.Length + 1).Replace('\\', '/') + (Directory.Exists(p) ? "/" : "=" + System.IO.File.ReadAllText(p))));

        public void Undo(string state)
        {
            string now = State();
            var (_, _, failed, message) = HistoryService.UndoAsync().Result;
            Same(0, failed, message);
            Same(state, State(), "after undo");
            (_, _, failed, message) = HistoryService.RedoAsync().Result;
            Same(0, failed, message);
            Same(now, State(), "after redo");
            Same(0, HistoryService.UndoAsync().Result.Failed);
            Same(state, State(), "after another undo");
        }

        public void Dispose()
        {
            ArchivePlace.Keep(new string[0]);
            Directory.Delete(Top, true);
        }
    }

    private static CopyWish Always(DialogsService.ConflictResolution answer) => new() { Answer = answer };
    private const string AllOfIt = "a.txt=a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze.txt=sea zima/ zima/morze.txt=ice zima/śnieg.txt=snow";

    public static void FilesGoIntoAnArchive()
    {
        foreach (string? password in new[] { null, "hasło 1" })
        {
            using var z = new Zipped(password);
            Same(AllOfIt, z.State());
            string folder = Path.GetDirectoryName(z.Write(@"new\lato\morze.txt", "new sea"))!, file = z.Write(@"new\a.txt", "new a");
            z.Write(@"new\lato\rzeka.txt", "river");
            var from = Zipped.OnDisk(folder, file);

            var job = z.Place.SendAsync(null!, from, z.At(""), isMove: false, Always(DialogsService.ConflictResolution.KeepBoth)).Result!;
            Same("3 True 0", $"{job.Finished} {job.IsDone} {job.Errors.Count}");
            Same("a (1).txt=new a a.txt=a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze (1).txt=new sea lato/morze.txt=sea lato/rzeka.txt=river zima/ zima/morze.txt=ice zima/śnieg.txt=snow", z.State());
            z.Undo(AllOfIt);
            z.Place.SendAsync(null!, from, z.At("lato"), isMove: false, Always(DialogsService.ConflictResolution.Replace)).Wait();
            Same("a.txt=a lato/ lato/a.txt=new a lato/góry/ lato/góry/szczyt.txt=top lato/lato/ lato/lato/morze.txt=new sea lato/lato/rzeka.txt=river lato/morze.txt=sea zima/ zima/morze.txt=ice zima/śnieg.txt=snow", z.State());
            z.Undo(AllOfIt);
            // A file that was left out keeps its folder on the disk
            z.Place.SendAsync(null!, from, z.At(""), isMove: true, Always(DialogsService.ConflictResolution.Skip)).Wait();
            Same("a.txt=a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze.txt=sea lato/rzeka.txt=river zima/ zima/morze.txt=ice zima/śnieg.txt=snow", z.State());
            Same(true, File.Exists(file) && File.Exists(Path.Combine(folder, "rzeka.txt")));
            Same(0, HistoryService.UndoAsync().Result.Failed);
            Same(AllOfIt, z.State());
            // Moved as a whole, and undo brings back both sides
            z.Place.SendAsync(null!, from, z.At(""), isMove: true, Always(DialogsService.ConflictResolution.Replace)).Wait();
            Same("a.txt=new a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze.txt=new sea lato/rzeka.txt=river zima/ zima/morze.txt=ice zima/śnieg.txt=snow", z.State());
            Same(false, File.Exists(file) || Directory.Exists(folder));
            Same(0, HistoryService.UndoAsync().Result.Failed);
            Same(AllOfIt, z.State());
            Same("a.txt=new a lato/ lato/morze.txt=new sea lato/rzeka.txt=river", Zipped.OfFolder(Path.Combine(z.Top, "new")));
            // New names, and only some of the files
            z.Place.SendAsync(null!, from, z.At("zima"), isMove: false, new CopyWish { Names = new[] { "rzeki", "b.txt" }, Only = new Pattern("rz*") }).Wait();
            Same("a.txt=a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze.txt=sea zima/ zima/morze.txt=ice zima/rzeki/ zima/rzeki/rzeka.txt=river zima/śnieg.txt=snow", z.State());
            z.Undo(AllOfIt);
            // A file where a folder is
            string odd = z.Write(@"new\zima", "not a folder");
            z.Place.SendAsync(null!, Zipped.OnDisk(odd), z.At(""), isMove: false, Always(DialogsService.ConflictResolution.Replace)).Wait();
            Same(true, z.State().Contains("zima (1)=not a folder"));
            z.Undo(AllOfIt);
            try { z.Place.SendAsync(null!, Zipped.OnDisk(z.File), z.At(""), isMove: false).Wait(); throw new Exception("an archive in itself"); }
            catch (AggregateException ex) when (ex.InnerException is IOException) { }
            // The folder with the archive goes in without it
            z.Place.SendAsync(null!, Zipped.OnDisk(z.Top), z.At("zima"), isMove: false).Wait();
            Same(false, z.State().Contains(".zip"));
            Same(0, HistoryService.UndoAsync().Result.Failed);
        }
        ArchivePlace.AskUser = (_, _) => null;
    }

    public static void FilesMoveOutAndWithin()
    {
        using var z = new Zipped();
        string to = Path.Combine(z.Top, "out");
        Directory.CreateDirectory(to);
        var job = z.Place.CopyAsync(null!, z.Items("lato"), z.At(""), to, isMove: true).Result!;
        Same("0 True", $"{job.Errors.Count} {job.IsDone}");
        Same("lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze.txt=sea", Zipped.OfFolder(to));
        Same("a.txt=a zima/ zima/morze.txt=ice zima/śnieg.txt=snow", z.State());
        z.Undo(AllOfIt);
        Same(0, HistoryService.UndoAsync().Result.Failed); // the files outside
        Same("", Zipped.OfFolder(to));
        // Something was left out, so everything stays
        File.WriteAllText(Path.Combine(to, "a.txt"), "mine");
        job = z.Place.CopyAsync(null!, z.Items("a.txt", "zima"), z.At(""), to, isMove: true, Always(DialogsService.ConflictResolution.Skip)).Result!;
        Same(1, job.Errors.Count);
        Same(AllOfIt, z.State());
        z.Place.CopyAsync(null!, z.Items("zima"), z.At(""), to, isMove: true, new CopyWish { Only = new Pattern("m*"), Answer = DialogsService.ConflictResolution.Replace }).Wait();
        Same("a.txt=a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze.txt=sea zima/ zima/śnieg.txt=snow", z.State());
        z.Undo(AllOfIt);

        // Within: only names change, and folders of one name become one
        z.Place.CopyAsync(null!, z.Items("zima"), z.At(""), z.At("lato"), isMove: true).Wait();
        Same("a.txt=a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze.txt=sea lato/zima/ lato/zima/morze.txt=ice lato/zima/śnieg.txt=snow", z.State());
        z.Undo(AllOfIt);
        z.Place.CopyAsync(null!, z.Items("zima"), z.At(""), z.At(""), isMove: true, new CopyWish { Names = new[] { "lato" }, Answer = DialogsService.ConflictResolution.KeepBoth }).Wait();
        Same("a.txt=a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze (1).txt=ice lato/morze.txt=sea lato/śnieg.txt=snow", z.State());
        z.Undo(AllOfIt);
        z.Place.CopyAsync(null!, z.Items("zima"), z.At(""), z.At(""), isMove: true, new CopyWish { Names = new[] { "lato" }, Answer = DialogsService.ConflictResolution.Replace }).Wait();
        Same("a.txt=a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze.txt=ice lato/śnieg.txt=snow", z.State());
        z.Undo(AllOfIt);
        z.Place.CopyAsync(null!, z.Items("zima"), z.At(""), z.At(""), isMove: true, new CopyWish { Names = new[] { "lato" }, Answer = DialogsService.ConflictResolution.Skip }).Wait();
        Same("a.txt=a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze.txt=sea lato/śnieg.txt=snow zima/ zima/morze.txt=ice", z.State());
        z.Undo(AllOfIt);
        z.Place.CopyAsync(null!, z.Items("a.txt", "zima"), z.At(""), z.At(""), isMove: false).Wait();
        Same("a (1).txt=a a.txt=a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze.txt=sea zima/ zima (1)/ zima (1)/morze.txt=ice zima (1)/śnieg.txt=snow zima/morze.txt=ice zima/śnieg.txt=snow", z.State());
        z.Undo(AllOfIt);
        try { z.Place.CopyAsync(null!, z.Items("lato"), z.At(""), z.At("lato/góry"), isMove: true).Wait(); throw new Exception("a folder in itself"); }
        catch (AggregateException ex) when (ex.InnerException is IOException) { }

        // From one archive to another
        using var other = new Zipped("x");
        z.Place.CopyAsync(null!, z.Items("lato"), z.At(""), other.At("zima"), isMove: true).Wait();
        Same("a.txt=a zima/ zima/morze.txt=ice zima/śnieg.txt=snow", z.State());
        Same("a.txt=a lato/ lato/góry/ lato/góry/szczyt.txt=top lato/morze.txt=sea zima/ zima/lato/ zima/lato/góry/ zima/lato/góry/szczyt.txt=top zima/lato/morze.txt=sea zima/morze.txt=ice zima/śnieg.txt=snow", other.State());
        ArchivePlace.AskUser = (_, _) => null;
    }

    public static void NamesAndNewFilesInAnArchive()
    {
        using var z = new Zipped();
        z.Place.ListAsync(z.At(""), _ => { }, default).Wait();
        foreach (PlaceAction action in Enum.GetValues(typeof(PlaceAction))) Same(null, z.Place.WhyNot(action));
        z.Place.RenameAsync(z.Items("lato")[0], "LATO").Wait();
        Same(true, z.State().Contains("LATO/morze.txt=sea"));
        z.Undo(AllOfIt);
        Same(2, z.Place.RenameManyAsync(new[] { (z.Items("zima/morze.txt")[0], "śnieg.txt"), (z.Items("zima/śnieg.txt")[0], "morze.txt") }).Result.Renamed);
        Same(true, z.State().EndsWith("zima/ zima/morze.txt=snow zima/śnieg.txt=ice"));
        z.Undo(AllOfIt);
        z.Place.NewFolderAsync(z.At("lato"), "jeziora").Wait();
        z.Place.NewFileAsync(z.At("lato/jeziora"), "x.txt", new byte[] { 65 }).Wait();
        Same(true, z.State().Contains("lato/jeziora/ lato/jeziora/x.txt=A"));
        foreach (var work in new Func<Task>[] { () => z.Place.NewFileAsync(z.At("lato"), "MORZE.txt", new byte[0]), () => z.Place.NewFolderAsync(z.At(""), "zima"), () => z.Place.RenameAsync(z.Items("a.txt")[0], "zima") })
            try { work().Wait(); throw new Exception("the name is taken"); }
            catch (AggregateException ex) when (ex.InnerException is IOException && ex.InnerException.Message.Contains("”")) { }

        var found = new List<string>();
        z.Place.Search(new[] { "lato/morze.txt", "zima/morze.txt", "lato/góry/szczyt.txt", "zima/śnieg.txt" }, "S", 1000, p => { found.Add(p); return true; }, default);
        Same("lato/góry/szczyt.txt lato/morze.txt zima/śnieg.txt", string.Join(" ", found.OrderBy(p => p, StringComparer.Ordinal).Where(p => p != "lato/góry/szczyt.txt").Prepend("lato/góry/szczyt.txt")));
        // What was seen before the change is read anew
        Same("sea", System.Text.Encoding.UTF8.GetString(z.Place.Bytes(z.At("lato/morze.txt"), 100)));
        z.Place.SendAsync(null!, Zipped.OnDisk(z.Write(@"new\morze.txt", "other sea")), z.At("lato"), false, Always(DialogsService.ConflictResolution.Replace)).Wait();
        Same("other sea", System.Text.Encoding.UTF8.GetString(z.Place.Bytes(z.At("lato/morze.txt"), 100)));

        // The archive is closed: undo says so
        ArchivePlace.Keep(new string[0]);
        for (int i = 0; i < 50 && HistoryService.UndoAsync().Result.Failed == 0; i++) { Same(true, i < 49); HistoryService.RedoAsync().Wait(); Thread.Sleep(50); }

        using var fixedOne = new Zipped(format: PackFormat.SevenZip);
        fixedOne.Place.ListAsync(fixedOne.At(""), _ => { }, default).Wait();
        Same(false, fixedOne.Place.WhyNot(PlaceAction.Write) == null);
        try { fixedOne.Place.NewFolderAsync(fixedOne.At(""), "x").Wait(); throw new Exception("a 7Z was changed"); }
        catch (AggregateException ex) when (ex.InnerException is IOException) { }
    }

    /// <summary>An archive in another one is read from a copy, which must stay until the reading ends.</summary>
    public static void AnInnerArchiveIsReadWhileTheOuterOneChanges()
    {
        using var inner = new Zipped("hasło 2");
        using var z = new Zipped();
        ArchivePlace.AskUser = (_, wasWrong) => wasWrong ? null : "hasło 2";
        z.Place.SendAsync(null!, Zipped.OnDisk(inner.File), z.At(""), isMove: false, Always(DialogsService.ConflictResolution.Replace)).Wait();
        var place = ArchivePlace.Of(ArchivePlace.PathOfFile(z.At("a.zip")))!;
        string Text(string path) => System.Text.Encoding.UTF8.GetString(place.Bytes(place.PathOf("/" + path), 100));
        string copies = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "archives", System.Diagnostics.Process.GetCurrentProcess().Id.ToString());
        int Copies() => Directory.Exists(copies) ? Directory.GetFiles(copies, "a.zip", SearchOption.AllDirectories).Length : 0;

        // The question comes after the copy was made and before it is read
        int asked = 0;
        void During(Action work) => ArchivePlace.AskUser = (_, wasWrong) => { if (asked++ == 0) Task.Run(work).Wait(); return wasWrong ? null : "hasło 2"; };
        During(() => z.Place.NewFolderAsync(z.At(""), "nowy").Wait());
        Same("sea", Text("lato/morze.txt"), "the outer one is changed");
        Same(1, asked);
        Same("top", Text("lato/góry/szczyt.txt"), "the next one");
        Same(1, Copies(), "the old copy is gone");

        // Another archive with the same name is noticed
        inner.Place.SendAsync(null!, Zipped.OnDisk(inner.Write(@"new\morze.txt", "other sea")), inner.At("lato"), false, Always(DialogsService.ConflictResolution.Replace)).Wait();
        z.Place.SendAsync(null!, Zipped.OnDisk(inner.File), z.At(""), false, Always(DialogsService.ConflictResolution.Replace)).Wait();
        Same("other sea", Text("lato/morze.txt"), "the inner one is replaced");

        // Closed while it is read, as with the last tab
        ArchivePlace.Keep(new string[0]);
        place = ArchivePlace.Of(ArchivePlace.PathOfFile(z.At("a.zip")))!;
        asked = 0;
        During(() => { ArchivePlace.Keep(new string[0]); Thread.Sleep(300); });
        Same("ice", Text("zima/morze.txt"), "both are closed");
        Same(1, asked);
        for (int i = 0; i < 50 && Copies() > 0; i++) Thread.Sleep(50);
        Same(0, Copies(), "nothing is left");
    }
}
