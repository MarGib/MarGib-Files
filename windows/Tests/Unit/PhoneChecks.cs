using System.Diagnostics;
using System.Text;
using System.Web.Script.Serialization;
using MarGibFiles.Phone;

namespace MarGibFiles.Tests;

/// <summary>
/// Copying from a phone that breaks in every way. After each of them a file is either the same as on the phone, or it is
/// named as missed.
/// </summary>
internal static class PhoneChecks
{
    private const int MB = 1 << 20, Piece = PhoneJournal.Piece;

    /// <summary>A phone, a folder and a journal for one check.</summary>
    internal sealed class Bench : IDisposable
    {
        public readonly string Folder = Path.Combine(Path.GetTempPath(), "MarGibPhone-" + Guid.NewGuid().ToString("N"));
        public readonly FakePhone Phone = new();
        public readonly PhoneJob Job;
        public FakeDisk Disk;
        public PhoneJournal? Journal;
        public PhoneEnd End;
        public readonly List<PhoneProgress> Told = new();
        public bool Compares;
        public string Target => Path.Combine(Folder, "photos");

        public Bench()
        {
            Disk = new FakeDisk(Target);
            Job = new PhoneJob { Id = "job", Serial = "FAKE-1", PhoneName = "Pixel 9", Volume = "fake", Target = Target, Layout = PhoneLayout.Month, NoDateFolder = "No date", Created = DateTime.Now };
        }

        public Bench Run(CancellationToken cancel = default, bool checks = true, params PhoneJournal[] older)
        {
            if (Journal == null)
            {
                Journal = PhoneJournal.Create(Path.Combine(Folder, "journal"), Job);
                Journal.Want(PhoneChoice.Distinct(Phone.Items.Select(i => new PhoneFile { Path = i.Path, Name = i.Name, Size = i.Told >= 0 ? i.Told : i.Size, Modified = i.Modified })));
            }
            var line = new PhoneLine(Phone.Connect, TimeSpan.FromMilliseconds(300), TimeSpan.FromMilliseconds(200));
            End = new PhoneCopy(line, Disk, Journal, older, cancel) { Pause = _ => TimeSpan.FromMilliseconds(1), Checks = checks, Compares = Compares, Report = p =>
            {
                Told.Add(p);
                if (p.Step == PhoneStep.WaitingForPhone && p.Missing == PhoneState.Stuck) Phone.Replug();
            } }.Run();
            line.Dispose();
            Check.True(line.WaitForEnd(TimeSpan.FromSeconds(5)), "the phone is left alone");
            if (Phone.Violation != null) throw new CheckException(Phone.Violation);
            return this;
        }

        /// <summary>As after a new start of the program.</summary>
        public void Reload()
        {
            string path = Journal!.FilePath;
            Journal.Dispose();
            Journal = PhoneJournal.Load(path)!;
        }

        public PhoneEntry this[string path] => Journal!.Find(path)!;

        /// <summary>Every file that is said to be copied is the same as on the phone, and the others are named.</summary>
        public int Verify(int missed = 0)
        {
            int bad = 0;
            foreach (var item in Phone.Items.Where(i => i.Path.Length > 0))
            {
                var e = Journal!.Find(item.Path);
                if (e == null) continue;
                if (e.State == PhoneCopyState.Missed) { bad++; Check.True(e.Reason.Length > 0, "a missed file has a reason"); continue; }
                Check.Same(PhoneCopyState.Copied, e.State, item.Path);
                Check.True(IsSame(item, Path.Combine(Target, e.Copy)), $"{item.Path} is the same");
            }
            Check.Same(missed, bad, "missed");
            Check.True(!Directory.Exists(Path.Combine(Target, PhoneDisk.PartFolder)) || End != PhoneEnd.Done || missed > 0, "the folder for parts is gone");
            return bad;
        }

        public int FilesInTarget => Directory.GetFiles(Target, "*", SearchOption.AllDirectories).Length;

        public void Dispose()
        {
            Journal?.Dispose();
            try { Directory.Delete(Folder, true); } catch (IOException) { }
        }
    }

    internal static bool IsSame(FakePhone.Item item, string path)
    {
        using var file = File.OpenRead(path);
        if (file.Length != item.Size) return false;
        byte[] a = new byte[MB], b = new byte[MB];
        for (long at = 0; at < item.Size;)
        {
            int n = file.Read(a, 0, a.Length);
            FakePhone.Fill(item, at, b, 0, n);
            for (int i = 0; i < n; i++) if (a[i] != b[i]) return false;
            at += n;
        }
        return true;
    }

    // ── A phone that works ──

    public static void CopiesAndChecks()
    {
        using var b = new Bench();
        b.Phone.Add("Internal/DCIM/Camera/20260714_101512.jpg", 3 * MB + 17);
        b.Phone.Add("Internal/DCIM/Camera/20250101_000000.mp4", 2 * Piece);
        b.Phone.Add("Internal/DCIM/Camera/empty.jpg", 0);
        b.Run().Verify();
        Check.Same(PhoneEnd.Done, b.End);
        Check.Same(@"2025-01\20250101_000000.mp4", b["Internal/DCIM/Camera/20250101_000000.mp4"].Copy);
        Check.True(b.Journal!.Entries.All(e => e.IsChecked && e.WasReadFromDisk), "read from the disk itself");
        Check.Same(new DateTime(2026, 7, 14, 10, 15, 12), File.GetLastWriteTime(Path.Combine(b.Target, @"2025-01\20250101_000000.mp4")), "the date of the phone");
        // Nothing comes a second time
        int connections = b.Phone.Connections;
        b.Reload();
        b.Run().Verify();
        Check.Same(connections, b.Phone.Connections, "connections");
    }

    public static void CutsAtEveryKindOfPlace()
    {
        long size = 2L * Piece + 3 * MB + 123;
        foreach (long at in new[] { 0, 1, 4 * MB, Piece - 1, Piece, Piece + 1, 2 * Piece - 1, 2 * Piece, size - 1, size })
        {
            using var b = new Bench();
            b.Phone.Add("I/DCIM/Camera/a.jpg", 1000);
            b.Phone.Add("I/DCIM/Camera/b.mp4", size);
            b.Phone.Add("I/DCIM/Camera/c.jpg", 1000);
            b.Phone.Faults.Add(("I/DCIM/Camera/b.mp4", at, Fault.Cut));
            b.Phone.Faults.Add(("I/DCIM/Camera/b.mp4", at, Fault.Cut));
            b.Run().Verify();
            Check.Same(0, b.Phone.Faults.Count, $"cut at {at}");
            Check.True(b.Told.Any(p => p.Step == PhoneStep.WaitingForPhone), "says that it waits");
        }
    }

    public static void GoesOnInTheMiddle()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/b.mp4", 6L * Piece);
        b.Phone.Faults.Add(("I/DCIM/Camera/b.mp4", 5L * Piece + 5, Fault.Cut));
        long first = -1;
        b.Phone.OnRead = (_, at) => { if (b.Phone.Faults.Count == 0 && first < 0) first = at; };
        b.Run().Verify();
        Check.Same(4L * Piece, first, "the last whole piece comes again, and not what is before it");
    }

    public static void SurvivesHangingCalls()
    {
        foreach (var fault in new[] { Fault.Hang, Fault.HangForGood, Fault.Error, Fault.End })
        {
            using var b = new Bench();
            b.Phone.Add("I/DCIM/Camera/a.mp4", Piece + 10);
            b.Phone.Add("I/DCIM/Camera/b.mp4", 2 * Piece);
            b.Phone.Faults.Add(("I/DCIM/Camera/a.mp4", Piece + 3, fault));
            b.Phone.Faults.Add(("I/DCIM/Camera/b.mp4", 5, fault));
            b.Run().Verify();
        }
    }

    public static void WaitsForALockedPhone()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/a.jpg", 1000);
        foreach (var state in new[] { PhoneState.Locked, PhoneState.Locked, PhoneState.Charging, PhoneState.Busy }) b.Phone.States.Enqueue(state);
        b.Run().Verify();
        Check.True(b.Told.Any(p => p.Missing == PhoneState.Charging), "says why");
    }

    public static void SizesThatAreNotTrue()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/good.jpg", 1000);
        b.Phone.Add("I/DCIM/Camera/zero.jpg", 1000).Told = 0;
        b.Phone.Add("I/DCIM/Camera/shorter.mp4", Piece + 5).Told = Piece;
        b.Phone.Add("I/DCIM/Camera/longer.mp4", Piece).Told = Piece + 5;
        b.Phone.Add("I/DCIM/Camera/unknown.mp4", Piece).Told = 0xFFFFFFFF;
        b.Phone.Add("I/DCIM/Camera/cloud.jpg", 0).Told = 5000;
        b.Run().Verify(missed: 5);
        Check.Same(1, b.FilesInTarget - Directory.GetFiles(Path.Combine(b.Target, PhoneDisk.PartFolder)).Length, "only the good file has a name");
        Check.Same(PhoneReason.Cloud, b["I/DCIM/Camera/cloud.jpg"].Reason);
        Check.Same(PhoneReason.Size, b["I/DCIM/Camera/shorter.mp4"].Reason);
        Check.Same(PhoneReason.Ended, b["I/DCIM/Camera/longer.mp4"].Reason);
    }

    public static void FewBytesAtOnce()
    {
        using var b = new Bench();
        b.Phone.MaxRead = 33_333;
        b.Phone.Add("I/DCIM/Camera/a.mp4", Piece + 12_345);
        b.Run().Verify();
    }

    public static void PhoneThatStartsOnlyFromTheBeginning()
    {
        using var b = new Bench();
        b.Phone.CannotGoOn = true;
        b.Phone.Add("I/DCIM/Camera/a.mp4", 3L * Piece + 1);
        b.Phone.Faults.Add(("I/DCIM/Camera/a.mp4", 2L * Piece + 1, Fault.Cut));
        b.Run().Verify();
    }

    public static void AFileThatChangesStartsAgain()
    {
        using var b = new Bench();
        var item = b.Phone.Add("I/DCIM/Camera/a.mp4", 3L * Piece);
        b.Phone.Faults.Add((item.Path, 2L * Piece + 1, Fault.Cut));
        b.Phone.OnRead = (_, at) => { if (at >= 2L * Piece) { b.Phone.OnRead = null; b.Phone.Faults.Clear(); b.Phone.Faults.Add((item.Path, at, Fault.Cut)); item.Seed = 99; } };
        b.Run().Verify();

        // Another size, while the same connection lasts
        using var c = new Bench();
        var grown = c.Phone.Add("I/DCIM/Camera/a.mp4", Piece);
        c.Phone.OnRead = (_, _) => { c.Phone.OnRead = null; grown.Size = Piece + 700; };
        c.Run().Verify();
    }

    public static void AFileThatDisappears()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/a.jpg", 1000);
        var gone = b.Phone.Add("I/DCIM/Camera/b.jpg", 2000);
        b.Phone.OnRead = (_, _) => gone.Path = "";
        b.Run().Verify();
        Check.Same(PhoneReason.Gone, b["I/DCIM/Camera/b.jpg"].Reason);
        Check.Same(PhoneCopyState.Copied, b["I/DCIM/Camera/a.jpg"].State);
    }

    /// <summary>The cable was out for a moment, and at first the phone gives only a part of its list.</summary>
    public static void AListThatGrows()
    {
        foreach (var shows in new[] { new[] { 1 }, new[] { 0, 3, 3, 3, 7 }, new[] { 5, 5, 5, 5, 5, 5, 5, 5, 5 } })
        {
            using var b = new Bench();
            for (int i = 0; i < 40; i++) b.Phone.Add($"I/DCIM/Camera/{i}.jpg", 1000 + i);
            b.Phone.Faults.Add(("I/DCIM/Camera/7.jpg", 5, Fault.Cut));
            foreach (int n in shows) b.Phone.Shows.Enqueue(n);
            b.Run().Verify();
            Check.Same(0, b.Phone.Shows.Count, "short lists");
        }
    }

    public static void OneBadFileDoesNotStopTheOthers()
    {
        using var b = new Bench();
        for (int i = 0; i < 6; i++) b.Phone.Add($"I/DCIM/Camera/{i}.jpg", 1000);
        for (int i = 0; i < 50; i++) b.Phone.Faults.Add(("I/DCIM/Camera/2.jpg", 10, Fault.Error));
        b.Run().Verify(missed: 1);
        Check.Same("The device reports an error.", b["I/DCIM/Camera/2.jpg"].Reason);

        // A file that makes the phone go away each time
        using var c = new Bench();
        for (int i = 0; i < 3; i++) c.Phone.Add($"I/DCIM/Camera/{i}.jpg", 1000);
        for (int i = 0; i < 100; i++) c.Phone.Faults.Add(("I/DCIM/Camera/0.jpg", 10, Fault.Cut));
        c.Run().Verify(missed: 1);
    }

    // ── Names and folders ──

    public static void SameNamesGetNumbers()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/100/IMG_0001.jpg", 1000);
        b.Phone.Add("I/DCIM/101/IMG_0001.jpg", 1000);
        b.Phone.Add("I/DCIM/102/img_0001.JPG", 2000);
        // Two objects with one path
        b.Phone.Add("I/DCIM/103/x.jpg", 1000);
        b.Phone.Add("I/DCIM/103/x.jpg", 3000);
        Directory.CreateDirectory(Path.Combine(b.Target, "2026-07"));
        File.WriteAllText(Path.Combine(b.Target, @"2026-07\IMG_0001.jpg"), "something else");
        b.Run();
        Check.Same(6, b.FilesInTarget, "files");
        Check.Same("something else", File.ReadAllText(Path.Combine(b.Target, @"2026-07\IMG_0001.jpg")), "what was there");
        Check.True(b.Journal!.Entries.All(e => e.IsChecked), "all are checked");
        Check.Same(5, b.Journal.Entries.Select(e => e.Copy.ToLowerInvariant()).Distinct().Count(), "different places");
    }

    public static void TheSameContentIsKeptOnce()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/a.jpg", 5000, seed: 5);
        b.Phone.Add("I/Pictures/WhatsApp/b.jpg", 5000, seed: 5);
        b.Phone.Add("I/DCIM/Camera/a.aae", 300, seed: 6);
        b.Phone.Add("I/DCIM/Camera/c.aae", 300, seed: 6);
        b.Run().Verify();
        Check.Same(3, b.FilesInTarget);
        Check.Same("I/DCIM/Camera/a.jpg", b["I/Pictures/WhatsApp/b.jpg"].SameAs);

        using var c = new Bench();
        c.Job.KeepsDuplicates = true;
        c.Phone.Add("I/DCIM/Camera/a.jpg", 5000, seed: 5);
        c.Phone.Add("I/Pictures/WhatsApp/a.jpg", 5000, seed: 5);
        c.Run().Verify();
        Check.Same(2, c.FilesInTarget);
    }

    public static void WhatWasThereIsNotCopied()
    {
        using var b = new Bench();
        var item = b.Phone.Add("I/DCIM/Camera/a.jpg", 5000);
        b.Phone.Add("I/DCIM/Camera/b.jpg", 5000).Modified = item.Modified;
        Directory.CreateDirectory(Path.Combine(b.Target, "old"));
        var bytes = new byte[5000];
        FakePhone.Fill(item, 0, bytes, 0, 5000);
        File.WriteAllBytes(Path.Combine(b.Target, @"old\A.JPG"), bytes);
        // The same name and date, but another size: 3.2.1 took it for a copy
        string shorter = Path.Combine(b.Target, @"old\b.jpg");
        File.WriteAllBytes(shorter, new byte[4000]);
        File.SetLastWriteTime(shorter, item.Modified);
        b.Run();
        Check.Same(PhoneCopyState.Present, b["I/DCIM/Camera/a.jpg"].State);
        Check.Same(@"old\A.JPG", b["I/DCIM/Camera/a.jpg"].Copy);
        Check.Same(PhoneCopyState.Copied, b["I/DCIM/Camera/b.jpg"].State);
        Check.True(!b["I/DCIM/Camera/a.jpg"].IsChecked, "nobody compared it");
    }

    public static void FilesFromThePanel()
    {
        using var b = new Bench();
        (b.Job.Layout, b.Job.BaseFolder, b.Job.KeepsDuplicates) = (PhoneLayout.FromPanel, "I/DCIM", true);
        b.Phone.Add("I/DCIM/Camera/a.jpg", 5000, seed: 5);
        b.Phone.Add("I/DCIM/Camera/2026/a.jpg", 5000, seed: 5);
        b.Phone.Add("I/DCIM/notes.txt", 77);
        Directory.CreateDirectory(Path.Combine(b.Target, "Camera"));
        File.WriteAllText(Path.Combine(b.Target, @"Camera\a.jpg"), "mine");
        b.Phone.Faults.Add(("I/DCIM/Camera/2026/a.jpg", 1000, Fault.Cut));
        b.Run().Verify();
        Check.Same(@"Camera\a (1).jpg Camera\2026\a.jpg notes.txt", string.Join(" ", b.Phone.Items.Select(i => b[i.Path].Copy)));
        Check.Same("mine", File.ReadAllText(Path.Combine(b.Target, @"Camera\a.jpg")));
    }

    public static void AnotherTaskKnowsTheSums()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/a.mp4", Piece + 5);
        b.Run().Verify();
        var first = b.Journal!;
        b.Job.Id = "second";
        b.Job.Layout = PhoneLayout.Flat;
        b.Phone.Add("I/DCIM/Camera/b.jpg", 500);
        b.Journal = null;
        int reads = 0;
        b.Phone.OnRead = (i, _) => { if (i.Name == "a.mp4") reads++; };
        b.Run(default, true, first).Verify();
        Check.Same(0, reads, "it does not come again");
        Check.True(b["I/DCIM/Camera/a.mp4"].IsChecked, "and it is compared");
        first.Dispose();
    }

    public static void ConvertedPhotosOfAnIPhone()
    {
        using var b = new Bench();
        b.Phone.IsConverting = true;
        b.Phone.Add("I/DCIM/100APPLE/IMG_0001.jpg", 5000).Sent = 9000;
        b.Phone.Add("I/DCIM/100APPLE/IMG_0002.jpg", 5000).Sent = 3000;
        b.Run();
        foreach (var e in b.Journal!.Entries)
        {
            Check.Same(PhoneCopyState.Copied, e.State, e.Reason);
            Check.True(e.IsConverted && e.IsChecked, "converted and checked");
        }
        Check.Same(9000L, new FileInfo(Path.Combine(b.Target, b["I/DCIM/100APPLE/IMG_0001.jpg"].Copy)).Length);
    }

    public static void ManyFilesOfOneDay()
    {
        using var b = new Bench();
        for (int i = 0; i < 500; i++) b.Phone.Add($"I/DCIM/Camera/{i % 50}/IMG_{i / 50:0000}.jpg", 100 + i % 7);
        b.Run().Verify();
        Check.Same(500, b.FilesInTarget);
    }

    // ── Disks ──

    public static void AFullDiskKeepsWhatArrived()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/a.mp4", Piece);
        b.Phone.Add("I/DCIM/Camera/b.mp4", 12L * Piece);
        b.Disk.FullAfter = 11L * Piece + 5;
        b.Run();
        Check.Same(PhoneEnd.Full, b.End);
        Check.Same(PhoneCopyState.Copied, b["I/DCIM/Camera/a.mp4"].State);
        Check.Same(8, b["I/DCIM/Camera/b.mp4"].Pieces.Count, "pieces that are safe on the disk");
        b.Disk = new FakeDisk(b.Target);
        b.Reload();
        long least = long.MaxValue;
        b.Phone.OnRead = (_, at) => least = Math.Min(least, at);
        b.Run().Verify();
        Check.Same(7L * Piece, least, "goes on");
    }

    public static void ADiskThatComesBack()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/a.mp4", 12L * Piece);
        b.Phone.Add("I/DCIM/Camera/b.jpg", 1000);
        b.Disk.GoneAfter = 9L * Piece + 100;
        b.Run().Verify();
        Check.True(b.Told.Any(p => p.Step == PhoneStep.WaitingForDisk), "says that it waits");
    }

    /// <summary>A loose cable of the disk: it is away for a moment, and what Windows had not written yet is gone.</summary>
    public static void ADiskThatLosesWhatWasNew()
    {
        foreach (bool checks in new[] { true, false })
        foreach (int awayFor in new[] { 1, 3 })
        {
            using var b = new Bench();
            b.Phone.Add("I/DCIM/Camera/a.jpg", 3000);
            b.Phone.Add("I/DCIM/Camera/b.jpg", 2000);
            b.Phone.Add("I/DCIM/Camera/c.mp4", Piece + 1000);
            b.Phone.Add("I/DCIM/Camera/d.jpg", 1000);
            (b.Disk.GoneAfter, b.Disk.AwayFor) = (5500, awayFor);
            b.Disk.WhenBack = () => { foreach (string folder in Directory.GetDirectories(b.Target)) Directory.Delete(folder, true); };
            b.Run(checks: checks).Verify();
            Check.Same(PhoneEnd.Done, b.End);
            Check.Same(4, b.FilesInTarget, "files");
        }
    }

    /// <summary>A disk whose letter changes: letters made for the check show folders, and only one of them is the disk.</summary>
    private sealed class LetterDisk : PhoneDisk
    {
        public static string Letter = "";
        public LetterDisk(string target) : base(target, "the disk") { }
        protected override string NumberOf(string root) => root.StartsWith(Letter, StringComparison.OrdinalIgnoreCase) ? "the disk" : "another";
    }

    [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    private static extern bool DefineDosDeviceW(int flags, string letter, string? folder);

    /// <summary>The disk is taken out in the middle and comes back with another letter, while another disk gets the first one.</summary>
    public static void ADiskWithAnotherLetter()
    {
        var used = Environment.GetLogicalDrives().Select(d => d[0]).ToList();
        var free = Enumerable.Range('G', 20).Select(c => (char)c).Where(c => c <= 'Z' && !used.Contains(c)).Take(2).Select(c => c + ":").ToArray();
        using var b = new Bench();
        string disk = Path.Combine(b.Folder, "disk"), other = Path.Combine(b.Folder, "other");
        Directory.CreateDirectory(disk);
        Directory.CreateDirectory(other);
        DefineDosDeviceW(0, free[0], disk);
        LetterDisk.Letter = free[0];
        try
        {
            for (int i = 0; i < 4; i++) b.Phone.Add($"I/DCIM/Camera/{i}.mp4", 2L * Piece + i);
            int reads = 0;
            b.Phone.OnRead = (_, _) =>
            {
                if (++reads != 9) return;
                DefineDosDeviceW(2, free[0], null);
                DefineDosDeviceW(0, free[0], other);
                DefineDosDeviceW(0, free[1], disk);
                LetterDisk.Letter = free[1];
            };
            b.Job.Volume = "the disk";
            var where = new LetterDisk(free[0] + @"\photos");
            b.Journal = PhoneJournal.Create(Path.Combine(b.Folder, "journal"), b.Job);
            b.Journal.Want(PhoneChoice.Distinct(b.Phone.Items.Select(i => new PhoneFile { Path = i.Path, Name = i.Name, Size = i.Size, Modified = i.Modified })));
            for (int run = 0; run < 2; run++) // the second one begins with the old letter, as after a new start of the program
            {
                var line = new PhoneLine(b.Phone.Connect, TimeSpan.FromMilliseconds(300), TimeSpan.FromMilliseconds(200));
                Check.Same(PhoneEnd.Done, new PhoneCopy(line, where, b.Journal) { Pause = _ => TimeSpan.FromMilliseconds(1) }.Run());
                line.Dispose();
                Check.Same(free[1] + @"\photos", where.Target);
                where = new LetterDisk(free[0] + @"\photos");
            }
            foreach (var item in b.Phone.Items) Check.True(IsSame(item, Path.Combine(disk, "photos", b[item.Path].Copy)), item.Path);
            Check.Same(4, Directory.GetFiles(disk, "*", SearchOption.AllDirectories).Length, "files");
            Check.True(b.Journal.Entries.All(e => e.IsChecked), "all are checked");
            Check.Same(0, Directory.GetFileSystemEntries(other).Length, "nothing on the other disk");
        }
        finally { foreach (string letter in free) DefineDosDeviceW(2, letter, null); }
    }

    /// <summary>The power went off: the journal knows the last copies, and on the disk they are cut, empty, full of zeros or not there.</summary>
    public static void APowerFailureSpoilsTheLastCopies()
    {
        foreach (bool checks in new[] { true, false })
        {
            using var b = new Bench();
            for (int i = 0; i < 8; i++) b.Phone.Add($"I/DCIM/Camera/{i}.jpg", 5000 + i);
            using var stop = new CancellationTokenSource();
            b.Phone.OnRead = (item, _) => { if (item.Name == "7.jpg") stop.Cancel(); };
            b.Run(stop.Token, checks);
            b.Phone.OnRead = null;
            string PathOf(int i) => Path.Combine(b.Target, b[$"I/DCIM/Camera/{i}.jpg"].Copy);
            void Spoil(int i, Action<string> how)
            {
                string path = PathOf(i);
                var time = File.GetLastWriteTime(path);
                how(path);
                if (File.Exists(path)) File.SetLastWriteTime(path, time);
            }
            Spoil(3, p => File.WriteAllBytes(p, new byte[5003]));
            Spoil(4, p => File.WriteAllBytes(p, new byte[100]));
            Spoil(5, p => File.WriteAllBytes(p, Array.Empty<byte>()));
            Spoil(6, File.Delete);
            b.Reload();
            b.Run(checks: checks).Verify();
            Check.Same(PhoneEnd.Done, b.End);
        }
    }

    /// <summary>The content is on the disk, and the names are not yet. What was checked has to survive, and the rest comes again.</summary>
    public static void APowerFailureTakesNewNames()
    {
        using var b = new Bench();
        for (int i = 0; i < 35; i++) b.Phone.Add($"I/DCIM/Camera/{i}.jpg", 3000 + i);
        using var stop = new CancellationTokenSource();
        b.Phone.OnRead = (item, _) => { if (item.Name == "34.jpg") stop.Cancel(); };
        b.Run(stop.Token);
        b.Phone.OnRead = null;
        Check.True(b.Disk.Unsettled.Count > 20, "names that were never written");
        b.Disk.PowerFails();
        b.Reload();
        b.Run().Verify();
        Check.Same(0, b.Disk.Unsettled.Count, "all names are written before the copies are called checked");
        b.Disk.PowerFails();
        b.Verify();
        Check.True(b.Journal!.Entries.All(e => e.WasReadFromDisk), "Windows allows it without an administrator");

        using var c = new Bench();
        c.Phone.Add("I/DCIM/Camera/a.jpg", 3000);
        c.Disk.NeverSettles = true;
        c.Run().Verify();
        Check.True(c["I/DCIM/Camera/a.jpg"] is { IsChecked: true, WasReadFromDisk: false }, "nothing is deleted from the phone when it is not known");
    }

    public static void AProtectedDisk()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/a.jpg", 1000);
        b.Disk.IsProtected = true;
        b.Run();
        Check.Same(PhoneEnd.DiskFails, b.End);
    }

    public static void ACopyThatIsWrongComesAgain()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/a.jpg", 1000);
        b.Phone.Add("I/DCIM/Camera/b.mp4", Piece + 1000);
        b.Disk.Lies = (place, n) => place.EndsWith("b.mp4", StringComparison.Ordinal) && n == 0;
        b.Run().Verify();
        Check.Same(PhoneEnd.Done, b.End);
        Check.True(b.Journal!.Entries.All(e => e.IsChecked), "in the end all are checked");

        using var c = new Bench();
        c.Phone.Add("I/DCIM/Camera/a.jpg", 1000);
        c.Phone.Add("I/DCIM/Camera/b.mp4", Piece + 1000);
        c.Disk.Lies = (place, _) => place.EndsWith("b.mp4", StringComparison.Ordinal);
        c.Run();
        Check.Same(PhoneEnd.DiskLies, c.End);
        Check.True(!c["I/DCIM/Camera/b.mp4"].IsChecked, "never called checked");
    }

    public static void ACopyChangedByTheUserStays()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/a.jpg", 1000);
        b.Run().Verify();
        string copy = Path.Combine(b.Target, b["I/DCIM/Camera/a.jpg"].Copy);
        File.WriteAllBytes(copy, new byte[1000]);
        b.Reload();
        b.Run().Verify();
        Check.Same(2, b.FilesInTarget, "the changed one and a new copy");
        Check.True(File.ReadAllBytes(copy).All(x => x == 0), "the changed one is as it was");
    }

    /// <summary>Another photo with the same name and size is where the copy was. It is no copy, whatever the journal says.</summary>
    public static void AnotherPhotoInThePlaceOfACopy()
    {
        foreach (bool isOtherTask in new[] { false, true })
        foreach (bool checks in new[] { true, false })
        {
            using var b = new Bench();
            b.Phone.Add("I/DCIM/Camera/a.jpg", 1000);
            b.Run().Verify();
            string copy = Path.Combine(b.Target, b["I/DCIM/Camera/a.jpg"].Copy);
            File.WriteAllBytes(copy, new byte[1000]);
            var known = new PhoneKnown(b.Disk, new[] { b.Journal! });
            Check.True(known.Look(PhoneChoice.Distinct(new[] { new PhoneFile { Path = "I/DCIM/Camera/a.jpg", Name = "a.jpg", Size = 1000, Modified = b["I/DCIM/Camera/a.jpg"].Modified } }).Single(), false).State is not (PhoneCopyKnown.Checked or PhoneCopyKnown.Copied), "the window does not call it copied");
            var first = b.Journal!;
            if (isOtherTask) { b.Job.Id = "second"; b.Journal = null; b.Run(default, checks, first); first.Dispose(); }
            else { b.Reload(); b.Run(default, checks); }
            b.Verify();
            Check.Same(2, b.FilesInTarget, "the other photo and a new copy");
            Check.True(File.ReadAllBytes(copy).All(x => x == 0), "the other photo is as it was");
        }
    }

    public static void ACopyMovedByTheUserIsFound()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/a.jpg", 1000);
        b.Run().Verify();
        Directory.CreateDirectory(Path.Combine(b.Target, "Holidays"));
        File.Move(Path.Combine(b.Target, b["I/DCIM/Camera/a.jpg"].Copy), Path.Combine(b.Target, @"Holidays\a.jpg"));
        int reads = 0;
        b.Phone.OnRead = (_, _) => reads++;
        b.Reload();
        b.Run().Verify();
        Check.Same(@"Holidays\a.jpg", b["I/DCIM/Camera/a.jpg"].Copy);
        Check.Same(0, reads, "it does not come again");
    }

    /// <summary>Two files of the phone point to one copy, and only one of them is the same.</summary>
    public static void EveryFileOfACopyIsCompared()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/a.jpg", 1000);
        b.Phone.Add("I/DCIM/Camera/b.jpg", 1000);
        b.Run().Verify();
        var (a, second) = (b["I/DCIM/Camera/a.jpg"], b["I/DCIM/Camera/b.jpg"]);
        Check.True(a.Copy != second.Copy, "different photos");
        b.Journal!.Copied(new PhoneFile { Path = second.Path, Name = "b.jpg", Size = 1000, Modified = second.Modified }, a.Copy, second.Hash, second.Taken);
        b.Reload();
        b.Run().Verify();
        Check.True(a.Copy.Length > 0 && b["I/DCIM/Camera/a.jpg"].Copy != b["I/DCIM/Camera/b.jpg"].Copy, "each has its own copy");
        Check.True(b.Journal!.Entries.All(e => e.IsChecked), "both are checked");
    }

    // ── Stopping and starting ──

    public static void StopsAtOnceAndGoesOn()
    {
        using var b = new Bench();
        for (int i = 0; i < 5; i++) b.Phone.Add($"I/DCIM/Camera/{i}.mp4", 2L * Piece + i);
        for (int round = 0; round < 12; round++)
        {
            using var stop = new CancellationTokenSource();
            int reads = 0;
            b.Phone.OnRead = (_, _) => { if (++reads == round + 2) stop.Cancel(); };
            b.Run(stop.Token);
            b.Reload();
        }
        b.Phone.OnRead = null;
        b.Run().Verify();
    }

    public static void AnythingAtAnyTime()
    {
        for (int seed = 1; seed <= 5; seed++) Soak(seed, 0.12);
    }

    internal static void Soak(int seed, double chance)
    {
        using var b = new Bench();
        var random = new Random(seed);
        b.Phone.Random = new Random(seed * 31);
        for (int i = 0; i < 12; i++) b.Phone.Add($"I/DCIM/{i % 3}/IMG_{i / 2:0000}{(i % 2 == 0 ? ".heic" : ".mov")}", random.Next(4) switch { 0 => random.Next(1, 5000), 1 => Piece, 2 => 2 * Piece + 1, _ => random.Next(1, 3 * Piece) });
        b.Phone.MaxRead = random.Next(300_000, 5 * MB);
        b.Phone.Chance = chance;
        b.Run();
        Check.Same(PhoneEnd.Done, b.End, $"seed {seed}");
        b.Verify(b.Journal!.Entries.Count(e => e.State == PhoneCopyState.Missed));
        // What was missed comes when the phone is well again
        b.Phone.Chance = 0;
        b.Reload();
        b.Run().Verify();
    }

    /// <summary>The program is ended in any moment, as by a power cut, and in the end everything is as if nothing had happened.</summary>
    public static void SuddenEnds() => Kill(8, 1);

    internal static void Kill(int times, int seed)
    {
        string folder = Path.Combine(Path.GetTempPath(), "MarGibPhone-" + Guid.NewGuid().ToString("N"));
        var random = new Random(seed);
        try
        {
            int killed = 0;
            for (int i = 0; i < times; i++)
            {
                using var process = Process.Start(new ProcessStartInfo(System.Reflection.Assembly.GetExecutingAssembly().Location, $"phone \"{folder}\" {i / 10}") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true })!;
                process.StandardOutput.ReadLine();
                if (!process.WaitForExit(random.Next(0, 400))) { process.Kill(); killed++; }
                process.WaitForExit();
                // Each ten times a task begins anew, so that there is always something to interrupt
                if (i % 10 != 9 && i != times - 1) continue;
                Check.Same(0, Copy(folder, i / 10), "the end of the task");
                using var journal = PhoneJournal.Load(Path.Combine(folder, $"{i / 10}", "journal", "job.jsonl"))!;
                string target = Path.Combine(folder, $"{i / 10}", "photos");
                var phone = Sample(i / 10);
                foreach (var item in phone.Items)
                {
                    var e = journal.Find(item.Path)!;
                    Check.True(e.State == PhoneCopyState.Copied && e.IsChecked && IsSame(item, Path.Combine(target, e.Copy)), $"{item.Path} after a sudden end ({e.State})");
                }
                Check.Same(phone.Items.Count, Directory.GetFiles(target, "*", SearchOption.AllDirectories).Length, "no file is there twice");
                journal.Dispose();
                Directory.Delete(Path.Combine(folder, $"{i / 10}"), true);
            }
            Check.True(killed > times / 4, $"only {killed} of {times} were ended suddenly");
        }
        finally { try { Directory.Delete(folder, true); } catch (IOException) { } }
    }

    private static FakePhone Sample(int number)
    {
        var phone = new FakePhone();
        var random = new Random(number + 100);
        for (int i = 0; i < 150; i++) phone.Add($"I/DCIM/{i % 5}/IMG_{i / 5:0000}.jpg", random.Next(1, 60_000));
        for (int i = 0; i < 8; i++) phone.Add($"I/DCIM/Films/{i}.mp4", random.Next(Piece, 4 * Piece));
        return phone;
    }

    /// <summary>The other side of <see cref="Kill"/>: goes on with a task until it is done or the program is ended.</summary>
    internal static int Copy(string folder, int number)
    {
        folder = Path.Combine(folder, $"{number}");
        var phone = Sample(number);
        string target = Path.Combine(folder, "photos"), path = Path.Combine(folder, "journal", "job.jsonl");
        var journal = File.Exists(path) ? PhoneJournal.Load(path) : null;
        if (journal == null)
        {
            if (File.Exists(path)) File.Delete(path);
            journal = PhoneJournal.Create(Path.GetDirectoryName(path)!, new PhoneJob { Id = "job", Serial = "FAKE-1", Volume = "fake", Target = target, Layout = PhoneLayout.Month, NoDateFolder = "No date" });
        }
        if (journal.Entries.Count < phone.Items.Count) journal.Want(phone.Items.Where(i => journal.Find(i.Path) == null).Select(i => new PhoneFile { Path = i.Path, Name = i.Name, Size = i.Size, Modified = i.Modified }));
        Console.WriteLine("begins");
        using var line = new PhoneLine(phone.Connect);
        using (journal) return (int)new PhoneCopy(line, new FakeDisk(target), journal).Run();
    }

    // ── The parts of it ──

    public static void RulesOfDeleting()
    {
        var cases = new JavaScriptSerializer().Deserialize<List<Dictionary<string, object>>>(File.ReadAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "shared", "phone-delete-cases.json")));
        Check.Same(31, cases.Count, "cases");
        foreach (var one in cases)
        {
            var known = (Dictionary<string, object>)one["in"];
            bool? Of(string key) => known.TryGetValue(key, out var v) ? v as bool? : null;
            string answer = PhoneRules.MayDelete(new DeleteFacts
            {
                RouteAllows = Of("route_is_cable_mtp"), SystemAllows = Of("platform_can_delete"), CloudIsOff = Of("icloud_off"), TargetIsLocalDisk = Of("target_is_local_disk"), TargetIsConnected = Of("target_connected"),
                SumIsOfPhoneBytes = Of("copy_hash_from_phone_bytes"), CopyWasReadFromDisk = Of("copy_reread_uncached"), SumsAreEqual = Of("hashes_equal"), CopyIsUnchanged = Of("copy_unchanged_since_check"),
                SizeOnPhoneIsSame = Of("phone_size_same"), DateOnPhoneIsSame = Of("phone_date_same"), IsOnlyOneWithPath = Of("one_object_with_path"), UnitIsWhole = Of("unit_complete"), IsConfirmedNow = Of("confirmed_in_this_run")
            });
            Check.Same((string)one["expect"], answer, (string)one["name"]);
        }
    }

    public static void AJournalWithACutLine()
    {
        using var b = new Bench();
        b.Phone.Add("I/DCIM/Camera/zażółć \"gęślą\" \\ jaźń 😀.jpg", 1000);
        b.Run().Verify();
        string path = b.Journal!.FilePath;
        b.Journal.Dispose();
        byte[] whole = File.ReadAllBytes(path);
        for (int cut = 1; cut < whole.Length; cut += 7)
        {
            File.WriteAllBytes(path, whole.Take(whole.Length - cut).ToArray());
            using var journal = PhoneJournal.Load(path);
            if (journal == null) continue;
            long length = new FileInfo(path).Length;
            Check.True(length <= whole.Length - cut && (length == 0 || whole[length - 1] == '\n'), "ends with a whole line");
        }
        File.WriteAllBytes(path, whole);
        b.Journal = PhoneJournal.Load(path);
        Check.True(b.Journal!.Entries.Single().IsChecked, "all is read back");
        Check.Same("zażółć _gęślą_ _ jaźń 😀.jpg", Path.GetFileName(b.Journal.Entries.Single().Copy));
    }

    public static void NamesFromAPhone()
    {
        foreach (var (name, safe) in new[] { ("a.jpg", "a.jpg"), ("..", "_"), ("a/b\\c:d.jpg", "a_b_c_d.jpg"), ("con.jpg", "_con.jpg"), ("COM1", "_COM1"), ("x. ", "x"), ("a\0b", "a_b"), ("é.jpg", "é.jpg"), ("", "_"), ("\ud800.jpg", "_.jpg") })
            Check.Same(safe, PhonePlace.SafeName(name), name);
        Check.True(PhonePlace.SafeName(new string('a', 400) + ".jpg") is { Length: < 201 } cut && cut.EndsWith(".jpg", StringComparison.Ordinal), "long names");
    }

    public static void Folders()
    {
        var file = new PhoneFile { Path = "Internal/DCIM/Cam: era/a.mp4", Name = "a.mp4", IsFilm = true };
        var date = new DateTime(2026, 7, 14);
        var job = new PhoneJob { NoDateFolder = "No date" };
        Check.Same(@"2026\2026-07", PhonePlace.FolderOf(job, file, date));
        Check.Same("No date", PhonePlace.FolderOf(job, file, DateTime.MinValue));
        job.Layout = PhoneLayout.AsOnPhone;
        Check.Same(@"Internal\DCIM\Cam_ era", PhonePlace.FolderOf(job, file, date));
        (job.Layout, job.PhotosFolder, job.VideosFolder) = (PhoneLayout.Flat, "Photos", "Films");
        Check.Same("Films", PhonePlace.FolderOf(job, file, date));
        job.Layout = PhoneLayout.Year;
        Check.Same(@"Films\2026", PhonePlace.FolderOf(job, file, date));
    }

    public static void OneFolderForVideos()
    {
        string target = Path.Combine(Path.GetTempPath(), "videos " + Guid.NewGuid().ToString("N"));
        Check.Same("Filmy", PhonePlace.VideosFolderIn(target, "Filmy"));
        Directory.CreateDirectory(target + "\\Wideo");
        Check.Same("Wideo", PhonePlace.VideosFolderIn(target, "Filmy"));
        Directory.CreateDirectory(target + "\\Filmy");
        Check.Same("Filmy", PhonePlace.VideosFolderIn(target, "Filmy"));
        Directory.Delete(target, true);
    }

    public static void Units()
    {
        PhoneFile File(string path, int size = 10) => new() { Path = path, Name = path.Substring(path.LastIndexOf('/') + 1), Size = size, Modified = new DateTime(2026, 1, 1) };
        var units = PhoneChoice.Units(new[] { File("d/IMG_1234.HEIC"), File("d/IMG_1234.MOV"), File("d/IMG_E1234.jpg"), File("d/IMG_1234.aae"), File("d/IMG_1235.MOV"), File("e/IMG_1234.jpg"), File("d/a.dng"), File("d/a.jpg"), File("d/a.jpg.xmp") });
        Check.Same("d/IMG_1234.HEIC d/IMG_E1234.jpg d/IMG_1234.MOV d/IMG_1234.aae|d/IMG_1235.MOV|d/a.dng d/a.jpg d/a.jpg.xmp|e/IMG_1234.jpg",
            string.Join("|", units.OrderBy(u => u.Files[0].Path, StringComparer.Ordinal).Select(u => string.Join(" ", u.Files.Select(f => f.Path)))));
        Check.Same("d/IMG_1235.MOV", units.Single(u => u.IsFilm).Files.Single().Path, "the film of a photo is not a film");
        Check.Same(1, units.Count(u => PhoneChoice.Fits(u, WantedKind.Films, DateTime.MinValue, DateTime.MaxValue)));
    }

    public static void WhatFits()
    {
        var units = PhoneChoice.Units(Enumerable.Range(0, 100).Select(i => new PhoneFile { Path = $"d/2026010{i % 9 + 1}_{i:000000}.jpg", Name = $"2026010{i % 9 + 1}_{i:000000}.jpg", Size = 5000 }));
        var part = PhoneChoice.OldestThatFit(units, 100_000, 4096);
        Check.Same(12, part.Count, "8192 bytes each");
        Check.True(part.Last().Taken <= units[12].Taken, "without gaps");
        Check.Same(12L << 30, new PhoneSpace { Needed = 5L << 30, Free = 3L << 30, Reserve = PhoneSpace.ReserveOf(true) }.Short);
    }

    public static void Dates()
    {
        void Same(string name, string date) => Check.Same(date, PhoneMedia.DateInName(name)?.ToString("yyyy-MM-dd HH:mm:ss") ?? "", name);
        Same("20260714_101512.jpg", "2026-07-14 10:15:12");
        Same("IMG-20260714-WA0001.jpg", "2026-07-14 00:00:00");
        Same("Screenshot_2026-07-14-10-15-12.png", "2026-07-14 10:15:12");
        Same("IMG_20260231_101512.jpg", "");
        Same("IMG_1234.jpg", "");
        Same("20991231_101512.jpg", "");
        Same("1234567890123456.jpg", "");
    }

    public static void DatesInFiles()
    {
        byte[] Tiff(bool isLittle)
        {
            var b = new List<byte>(Encoding.ASCII.GetBytes(isLittle ? "II" : "MM"));
            void Two(int n) => b.AddRange(isLittle ? new[] { (byte)n, (byte)(n >> 8) } : new[] { (byte)(n >> 8), (byte)n });
            void Four(int n) { if (isLittle) { Two(n & 0xFFFF); Two(n >> 16); } else { Two(n >> 16); Two(n & 0xFFFF); } }
            Two(42); Four(8);
            Two(1); Two(0x8769); Two(4); Four(1); Four(26); Four(0);
            Two(1); Two(0x9003); Two(2); Four(20); Four(44); Four(0);
            b.AddRange(Encoding.ASCII.GetBytes("2019:03:05 07:08:09\0"));
            return b.ToArray();
        }
        var exif = Encoding.ASCII.GetBytes("Exif\0\0").Concat(Tiff(false)).ToArray();
        var jpeg = new byte[] { 0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 1, 2, 0xFF, 0xE1, 0, (byte)(exif.Length + 2) }.Concat(exif).Concat(new byte[] { 0xFF, 0xD9 }).Concat(new byte[20]).ToArray();
        var date = new DateTime(2019, 3, 5, 7, 8, 9);
        Check.Same(date, MediaDate.Read(new MemoryStream(jpeg), "a.jpg")!.Value, "JPEG");
        Check.Same(date, MediaDate.Read(new MemoryStream(Tiff(true).Concat(new byte[20]).ToArray()), "a.dng")!.Value, "DNG");
        Check.Same(date, MediaDate.Read(new MemoryStream(new byte[300].Concat(exif).Concat(new byte[20]).ToArray()), "a.heic")!.Value, "HEIC");
        Check.True(MediaDate.Read(new MemoryStream(new byte[300]), "a.jpg") == null, "nothing");

        uint seconds = (uint)(new DateTime(2019, 3, 5, 7, 8, 9, DateTimeKind.Utc) - new DateTime(1904, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
        byte[] Big(uint n) => new[] { (byte)(n >> 24), (byte)(n >> 16), (byte)(n >> 8), (byte)n };
        byte[] Atom(string name, byte[] content) => Big((uint)content.Length + 8).Concat(Encoding.ASCII.GetBytes(name)).Concat(content).ToArray();
        var film = Atom("ftyp", new byte[16]).Concat(Atom("mdat", new byte[5000])).Concat(Atom("moov", Atom("mvhd", new byte[4].Concat(Big(seconds)).Concat(new byte[90]).ToArray()))).ToArray();
        Check.Same(new DateTime(2019, 3, 5, 7, 8, 9, DateTimeKind.Utc).ToLocalTime(), MediaDate.Read(new MemoryStream(film), "a.mp4")!.Value, "MP4");

        // The film of a photo goes where the photo goes, whatever its own date is
        using var b = new Bench();
        b.Phone.Add("I/DCIM/1/IMG_0001.jpg", 5000).Head = jpeg;
        b.Phone.Add("I/DCIM/1/IMG_0001.mov", 5000);
        b.Phone.Add("I/DCIM/1/IMG_0001.aae", 100);
        b.Run().Verify();
        Check.True(b.Journal!.Entries.All(e => e.Copy.StartsWith("2019-03", StringComparison.Ordinal)), "together");
    }

    public static void TimeThatIsLeft()
    {
        double now = 0;
        var speed = new PhoneSpeed(() => now);
        for (; now < 19; now++) speed.Add(100);
        Check.True(speed.Left(1000, 0) == null, "not known at the beginning");
        for (; now < 60; now++) speed.Add(100);
        Check.Same(10, (int)Math.Round(speed.Left(1000, 0)!.Value.TotalSeconds), "seconds");
        Check.Same(100, (int)Math.Round(speed.Now / 10) * 10, "speed");
        speed.Forget();
        Check.True(speed.Left(1000, 0) == null, "after a pause");
    }

    // ── One line, many wishes ──

    public static void WhatIsShownGoesFirst()
    {
        using var b = new Bench();
        var film = b.Phone.Add("I/DCIM/Camera/film.mp4", 20L * Piece);
        b.Phone.Add("I/DCIM/Camera/photo.jpg", 50_000);
        b.Journal = PhoneJournal.Create(Path.Combine(b.Folder, "journal"), b.Job);
        b.Journal.Want(new[] { new PhoneFile { Path = film.Path, Name = film.Name, Size = film.Size, Modified = film.Modified } });
        using var line = new PhoneLine(b.Phone.Connect);
        var shown = new List<long>();
        var copy = Task.Run(() => new PhoneCopy(line, b.Disk, b.Journal) { Pause = _ => TimeSpan.Zero }.Run());
        for (int i = 0; i < 5 && !copy.IsCompleted; i++)
        {
            var watch = Stopwatch.StartNew();
            int length = line.Ask(PhoneUrgency.Shown, (s, _) =>
            {
                PhoneFile? photo = null;
                s.List(f => { if (f.Name == "photo.jpg") photo = f; }, default);
                using var stream = s.Open(photo!, 0, out long _);
                var bytes = new byte[100_000];
                return stream.Read(bytes, 0, bytes.Length);
            });
            Check.Same(50_000, length);
            shown.Add(watch.ElapsedMilliseconds);
            Thread.Sleep(20);
        }
        Check.Same(PhoneEnd.Done, copy.Result);
        if (b.Phone.Violation != null) throw new CheckException(b.Phone.Violation);
        b.Verify();
        Check.True(shown.Max() < 1500, $"shown after {shown.Max()} ms");
    }

    // ── Large ones, only when asked for ──

    /// <summary>Copies this many gigabytes to a real folder and tells the speed and the memory.</summary>
    internal static void Large(string target, int gigabytes)
    {
        var phone = new FakePhone();
        for (int i = 0; i < gigabytes; i++) phone.Add($"I/DCIM/Films/{i}.mp4", (1L << 30) + i);
        for (int i = 0; i < 2000; i++) phone.Add($"I/DCIM/Camera/IMG_{i:0000}.jpg", 3 * MB + i);
        string folder = Path.Combine(target, "MarGibPhone-large");
        using var journal = PhoneJournal.Create(Path.Combine(folder, "journal"), new PhoneJob { Id = "job", Serial = "FAKE-1", Volume = "x", Target = Path.Combine(folder, "photos"), Layout = PhoneLayout.Month, NoDateFolder = "-" });
        journal.Want(phone.Items.Select(i => new PhoneFile { Path = i.Path, Name = i.Name, Size = i.Size, Modified = i.Modified }));
        var watch = Stopwatch.StartNew();
        var buffer = new byte[4 * MB];
        for (int i = 0; i < 256; i++) FakePhone.Fill(phone.Items[0], (long)i * buffer.Length, buffer, 0, buffer.Length);
        Console.WriteLine($"the fake phone alone: {1024 / watch.Elapsed.TotalSeconds:0} MB/s");
        using var line = new PhoneLine(phone.Connect);
        var step = PhoneStep.Listing;
        watch.Restart();
        var end = new PhoneCopy(line, new PhoneDisk(Path.Combine(folder, "photos")), journal)
        {
            Report = p =>
            {
                if (p.Step == step) return;
                Console.WriteLine($"{watch.Elapsed.TotalSeconds:0.0} s: {p.Step}, memory {Process.GetCurrentProcess().PrivateMemorySize64 >> 20} MB");
                step = p.Step;
            }
        }.Run();
        Console.WriteLine($"{watch.Elapsed.TotalSeconds:0.0} s: {end}, checked {journal.Entries.Count(e => e.IsChecked && e.WasReadFromDisk)} of {phone.Items.Count}, memory {Process.GetCurrentProcess().PeakWorkingSet64 >> 20} MB at most");
        journal.Dispose();
        Directory.Delete(folder, true);
    }
}
