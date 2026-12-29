using MarGibFiles.Phone;

namespace MarGibFiles.Tests;

/// <summary>Changes on a phone. Whatever is interrupted, there is the old file or the new one, whole and under its name.</summary>
internal static class PhoneWriteChecks
{
    private const string Folder = "I/DCIM/MarGibTest";

    private sealed class Table : IDisposable
    {
        public readonly FakePhone Phone = new() { LetsDelete = true, AwayFor = 1, FreeNow = 1L << 40 };
        public readonly string Home = Path.Combine(Path.GetTempPath(), "margib-write-" + Guid.NewGuid().ToString("N"));
        public string Local => Path.Combine(Home, "new.jpg");
        public string Backups => Path.Combine(Home, "old");
        public string Journal => Path.Combine(Home, "changes");
        public readonly byte[] New = new byte[230_000];
        private readonly List<PhoneLine> _lines = new();

        public Table()
        {
            Directory.CreateDirectory(Home);
            new Random(5).NextBytes(New);
            File.WriteAllBytes(Local, New);
            foreach (string f in new[] { "I", "I/DCIM", Folder }) Phone.Items.Add(new FakePhone.Item { Path = f, IsFolder = true });
        }

        public PhoneWrite Writer(CancellationToken cancel = default)
        {
            var line = new PhoneLine(Phone.Connect, TimeSpan.FromMilliseconds(300), TimeSpan.FromMilliseconds(200));
            _lines.Add(line);
            return new PhoneWrite(line, Journal, Backups, cancel) { Pause = TimeSpan.FromMilliseconds(1) };
        }

        public FakePhone.Item Old() { var item = Phone.Add(Folder + "/a.jpg", 90_000); return item; }
        public List<FakePhone.Item> At(string name) => Phone.Items.FindAll(i => i.Path == Folder + "/" + name);
        public bool IsNew(FakePhone.Item i) => i.Data != null && i.Data.SequenceEqual(New);

        public PhoneFile FileOf(string name)
        {
            var i = At(name).Single();
            return new PhoneFile { Path = i.Path, Name = i.Name, Size = i.Size, Modified = i.Modified, IsFolder = i.IsFolder };
        }

        public void Clean()
        {
            Check.Same(0, Phone.Items.Count(i => i.Name.StartsWith(".mg-")), "leftovers");
            Check.True(!File.Exists(Journal), "the journal is empty");
            if (Phone.Violation != null) throw new CheckException(Phone.Violation);
        }

        public void Dispose()
        {
            foreach (var line in _lines) { line.Dispose(); line.WaitForEnd(TimeSpan.FromSeconds(5)); }
            Directory.Delete(Home, true);
        }
    }

    private static string Refusal(Action work)
    {
        try { work(); }
        catch (PhoneException ex) { return ex.Message; }
        throw new CheckException("It should have been refused.");
    }

    public static void SendsAndReplaces()
    {
        using var t = new Table();
        t.Writer().Send(t.Local, Folder, "b.jpg");
        Check.True(t.IsNew(t.At("b.jpg").Single()), "a new file");
        t.Old();
        t.Writer().Send(t.Local, Folder, "a.jpg", t.FileOf("a.jpg"));
        Check.True(t.IsNew(t.At("a.jpg").Single()), "a replaced file");
        Check.Same(90_000L, new FileInfo(Directory.GetFiles(t.Backups, "a.jpg", SearchOption.AllDirectories).Single()).Length, "the old one is on the computer");
        t.Clean();
    }

    public static void NothingIsReplacedWithoutBeingToldTo()
    {
        using var t = new Table();
        t.Old();
        Check.Same(PhoneReason.Taken, Refusal(() => t.Writer().Send(t.Local, Folder, "A.JPG")));
        var known = t.FileOf("a.jpg");
        t.At("a.jpg")[0].Modified = t.At("a.jpg")[0].Modified.AddMinutes(1);
        Check.Same(PhoneReason.Changed, Refusal(() => t.Writer().Send(t.Local, Folder, "a.jpg", known)), "it changed in the meantime");
        t.Phone.FreeNow = 200_000;
        Check.Same(PhoneReason.Full, Refusal(() => t.Writer().Send(t.Local, Folder, "c.jpg")));
        Check.Same(90_000L, t.At("a.jpg").Single().Size, "the old one stays");
        t.Clean();
    }

    /// <summary>The cable comes loose at every moment, and the program goes on by itself or was closed and starts again.</summary>
    public static void ABreakAtEveryMoment()
    {
        foreach (bool replaces in new[] { true, false })
            foreach (bool isClosed in new[] { true, false })
                for (int moment = 0; ; moment++)
                {
                    using var t = new Table();
                    t.Phone.CutsAt.Add(moment);
                    if (replaces) t.Old();
                    var known = replaces ? t.FileOf("a.jpg") : null;
                    using var closed = new CancellationTokenSource();
                    var writer = t.Writer(closed.Token);
                    if (isClosed) writer.Waiting = isWaiting => { if (isWaiting) closed.Cancel(); };
                    bool isDone = true;
                    try { writer.Send(t.Local, Folder, "a.jpg", known); }
                    catch (OperationCanceledException) when (isClosed) { isDone = false; }
                    var parts = t.Phone.Items.FindAll(i => i.Name.StartsWith(".mg-"));
                    Check.True(!replaces || t.At("a.jpg").Count == 1 || parts.Any(t.IsNew), $"moment {moment}: the old one, or a whole new one");
                    if (!isDone) SettleWhenBack(t);
                    var there = t.At("a.jpg");
                    Check.True(there.Count == 1 || !replaces && !isDone && there.Count == 0, $"moment {moment}: files with the name: {there.Count}");
                    Check.True(there.All(i => t.IsNew(i) || !isDone && replaces && i.Size == 90_000), $"moment {moment}: whole");
                    t.Clean();
                    if (t.Phone.Moments <= moment) { Check.True(moment > 5, "there were moments"); break; }
                }
    }

    private static void SettleWhenBack(Table t)
    {
        for (int i = 0; ; i++)
            try { t.Writer().Settle(); return; }
            catch (PhoneException) when (i < 20) { }
    }

    public static void ManyBreaks()
    {
        for (int seed = 0; seed < 40; seed++)
        {
            using var t = new Table();
            var random = new Random(seed);
            for (int i = 0; i < 40; i++) if (random.Next(5) == 0) t.Phone.CutsAt.Add(i);
            t.Old();
            t.Writer().Send(t.Local, Folder, "a.jpg", t.FileOf("a.jpg"));
            Check.True(t.IsNew(t.At("a.jpg").Single()), $"{seed}: sent in the end");
            t.Clean();
        }
    }

    public static void AWrongByteIsFound()
    {
        using var t = new Table();
        t.Phone.SpoilsNext = 1;
        t.Writer().Send(t.Local, Folder, "a.jpg");
        Check.True(t.IsNew(t.At("a.jpg").Single()), "sent again");
        t.Phone.SpoilsNext = 100;
        var known = t.FileOf("a.jpg");
        Check.Same(PhoneReason.Different, Refusal(() => t.Writer().Send(t.Local, Folder, "a.jpg", known)));
        Check.True(t.IsNew(t.At("a.jpg").Single()), "the old one stays");
        t.Clean();
    }

    public static void CancellingInTheMiddle()
    {
        using var t = new Table();
        t.Old();
        using var stop = new CancellationTokenSource();
        var writer = t.Writer(stop.Token);
        writer.Report = (done, _) => { if (done > 100_000) stop.Cancel(); };
        try { writer.Send(t.Local, Folder, "a.jpg", t.FileOf("a.jpg")); throw new CheckException("It was not cancelled."); }
        catch (OperationCanceledException) { }
        t.Writer().Settle(); // the call that was going on may have ended later than the cancel
        Check.Same(90_000L, t.At("a.jpg").Single().Size);
        t.Clean();
    }

    public static void NamesFoldersAndDeleting()
    {
        using var t = new Table();
        t.Old();
        t.Phone.Add(Folder + "/b.jpg", 10);
        t.Writer().Rename(t.FileOf("a.jpg"), "c.jpg");
        Check.Same(PhoneReason.Taken, Refusal(() => t.Writer().Rename(t.FileOf("c.jpg"), "B.jpg")));
        t.Writer().Rename(t.FileOf("c.jpg"), "C.jpg");
        t.Writer().NewFolder(Folder, "sub");
        Check.Same(PhoneReason.Taken, Refusal(() => t.Writer().NewFolder(Folder, "SUB")));
        var sub = t.FileOf("sub");
        t.Phone.Add(Folder + "/sub/.hidden", 1);
        Check.Same(PhoneReason.NotEmpty, Refusal(() => t.Writer().Delete(sub)));
        t.Phone.Items.RemoveAll(i => i.Name == ".hidden");
        t.Writer().Delete(sub);
        var known = t.FileOf("b.jpg");
        t.At("b.jpg")[0].Size = 11;
        Check.Same(PhoneReason.Changed, Refusal(() => t.Writer().Delete(known)));
        t.Writer().Delete(t.FileOf("b.jpg"));
        Check.Same(1, t.Phone.Items.Count(i => i.Path.StartsWith(Folder + "/")), "only C.jpg is left");
        t.Clean();
    }

    /// <summary>The phone lets the old file go and refuses the name. The new one waits for the next time.</summary>
    public static void ARefusedNameLosesNothing()
    {
        using var t = new Table();
        t.Old();
        bool refuses = true;
        t.Phone.Refuses = path => refuses && path.EndsWith("/a.jpg") && t.At("a.jpg").Count == 0;
        Refusal(() => t.Writer().Send(t.Local, Folder, "a.jpg", t.FileOf("a.jpg")));
        Check.True(t.Phone.Items.Any(t.IsNew), "the new one is there");
        refuses = false;
        Check.Same(1, t.Writer().Settle().Count, "ended later");
        Check.True(t.IsNew(t.At("a.jpg").Single()), "with its name");
        t.Clean();
    }
}
