using System.Runtime.InteropServices;
using MarGibFiles.Backups;
using MarGibFiles.Services;
using MarGibFiles.Websites;

namespace MarGibFiles.Tests;

/// <summary>Copies into folders that stand in for clouds. No real cloud is touched.</summary>
internal static partial class Program
{
    private sealed class Clouds : IDisposable
    {
        public readonly string Top = Path.Combine(Folder, "backup " + Guid.NewGuid().ToString("N").Substring(0, 8));
        public Backup Backup;
        public string? Password;

        public Clouds(int clouds = 1)
        {
            Directory.CreateDirectory(Here(""));
            for (int i = 0; i < clouds; i++) Directory.CreateDirectory(Cloud(i));
            Backup = Backup.Of("Work", @"Copies\PC\Work", "Earlier versions", new[] { Here("") }).With(targets: Enumerable.Range(0, clouds).Select(i => new BackupTarget(Backup.NewId(), "Cloud " + i, "Dropbox", Cloud(i), false)), copiesSecrets: false);
            BackupCopy.Reserve = _ => 0;
        }

        public string Here(string path) => Path.Combine(Top, "Documents", path).TrimEnd('\\');
        public string Cloud(int i) => Path.Combine(Top, "cloud" + i);
        public string There(string path, int cloud = 0) => Path.Combine(Cloud(cloud), @"Copies\PC\Work\Documents", path);
        public string Earlier(int cloud = 0) => Path.Combine(Cloud(cloud), @"Copies\PC\Work\Earlier versions");

        /// <summary>Read from the disk every time, as after a new start of the program.</summary>
        public List<WebBooks> Books => Backup.Targets.Select(t => new WebBooks(Backup.MemoryOf(t))).ToList();

        public void Write(string path, string text, int minutes = 0)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, text);
            File.SetLastWriteTimeUtc(path, new DateTime(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddMinutes(minutes));
        }

        public BackupSurvey Look() => BackupLook.Survey(Backup, Books);

        public List<BackupTask> Copy(Func<BackupCell, bool>? which = null, Action<BackupCopy>? set = null)
        {
            var survey = Look();
            var tasks = survey.Rows.Where(r => r.Here != null).SelectMany(r => Enumerable.Range(0, r.Cells.Length).Where(i => r.Cells[i] is { } c && (which?.Invoke(c) ?? c.IsToCopy)).Select(i => new BackupTask(r, i))).ToList();
            var copy = new BackupCopy(Backup, Books, Password == null ? null : Encryption.Key.Of(Password, Backup.Salt), default);
            set?.Invoke(copy);
            copy.Run(tasks);
            return tasks;
        }

        public string States(int cloud = 0) => string.Join(", ", Look().Rows.Select(r => r.Path.Substring(r.Path.IndexOf('/') + 1) + " " + r.Cells[cloud]?.State));
        public string Past(int cloud = 0) => Directory.Exists(Earlier(cloud)) ? string.Join(",", Directory.GetFiles(Earlier(cloud), "*", SearchOption.AllDirectories).Select(File.ReadAllText).OrderBy(t => t)) : "";

        public void Dispose() { if (Directory.Exists(Backup.OwnMemory)) Directory.Delete(Backup.OwnMemory, true); }
    }

    public static void ABackupIsDueWhenItShouldBe()
    {
        using var c = new Clouds(2);
        var start = new DateTime(2026, 5, 10, 8, 0, 0, DateTimeKind.Utc);
        DateTime At(double minutes) => start.AddMinutes(minutes);
        var never = default(DateTime);
        var diary = new BackupDiary(c.Backup.OwnMemory);
        bool Due(BackupWhen when, DateTime tried, DateTime changed, double now, bool isApproved = true, bool isPaused = false) =>
            BackupTime.IsDue(c.Backup.With(when: when, isApproved: isApproved, isPaused: isPaused), diary, start, tried, changed, At(now));

        Same(false, Due(BackupWhen.Daily, never, never, 1), "just started");
        Same(true, Due(BackupWhen.Daily, never, never, 3));
        Same(false, Due(BackupWhen.Daily, never, never, 3, isApproved: false), "never without the first preview");
        Same(false, Due(BackupWhen.Daily, never, never, 3, isPaused: true));
        Same(false, Due(BackupWhen.ByHand, never, never, 3));
        Same(false, Due(BackupWhen.Daily, At(3), never, 30), "it was tried not long ago");
        Same(true, Due(BackupWhen.Daily, At(3), never, 64));
        diary.Write(c.Backup.Targets[0], "", At(4));
        Same(true, Due(BackupWhen.Daily, never, never, 5), "one cloud has no copy of today");
        diary.Write(c.Backup.Targets[1], "", At(4));
        Same(false, Due(BackupWhen.Daily, never, never, 5));
        Same(true, Due(BackupWhen.Daily, At(4), never, 24 * 60 + 5), "the next day");

        Same(true, Due(BackupWhen.AfterChanges, never, never, 3), "what changed while the program was closed");
        Same(false, Due(BackupWhen.AfterChanges, At(3), never, 500), "nothing has changed");
        Same(false, Due(BackupWhen.AfterChanges, At(3), At(20), 25), "somebody still works");
        Same(true, Due(BackupWhen.AfterChanges, At(3), At(20), 31));
        diary.Write(c.Backup.Targets[1], "no cloud", At(32));
        Same(false, Due(BackupWhen.AfterChanges, At(32), never, 60));
        Same(true, Due(BackupWhen.AfterChanges, At(32), never, 93), "a cloud that failed gets another try");
    }

    public static void AFolderIsKeptWithAllThatIsInIt()
    {
        using var c = new Clouds();
        c.Write(c.Here(@"in\deep\b.txt"), "b");
        foreach (bool isHere in new[] { true, false })
        {
            Same(0, BackupDisk.KeepAll(c.Here(""), true, isHere));
            foreach (string path in new[] { "", "in", @"in\deep", @"in\deep\b.txt" }) Same(isHere ? 0x80000 : 0x100000, (int)File.GetAttributes(c.Here(path)) & 0x180000, path);
        }
        Same(1, BackupDisk.KeepAll(c.Here("nothing"), false, true));
    }

    public static void TheDiaryOfABackupStays()
    {
        using var c = new Clouds(2);
        var day = new DateTime(2026, 5, 10, 8, 0, 0, DateTimeKind.Utc);
        BackupDiary Read() => new(c.Backup.OwnMemory);
        Same(DateTime.MinValue, Read().Last(c.Backup));
        Read().Write(c.Backup.Targets[0], "", day);
        Read().Write(c.Backup.Targets[1], "a\tb\r\nc", day);
        Read().Write(c.Backup.Targets[1], "d", day.AddDays(2));
        Same(day.ToLocalTime(), Read().Last(c.Backup));
        var page = Read().Of(c.Backup.Targets[1]);
        Same(day, page.Failing, "since the first time");
        Same("d", page.Why);
        Same(false, Read().IsWorthTelling(c.Backup, false, day.AddDays(2)));
        Same(true, Read().IsWorthTelling(c.Backup, false, day.AddDays(3)));
        Same(false, Read().IsWorthTelling(c.Backup, true, day.AddDays(3.5)), "once a day");
        Same(true, Read().IsWorthTelling(c.Backup, true, day.AddDays(4)));
        Read().Write(c.Backup.Targets[1], "", day.AddDays(5));
        Same(false, Read().IsWorthTelling(c.Backup, false, day.AddDays(9)));
        File.WriteAllText(Path.Combine(c.Backup.OwnMemory, "diary.txt"), "broken\n\t\nx\ty\nz\t1\t2");
        Same(DateTime.MinValue, Read().Last(c.Backup), "a broken diary is an empty one");
    }

    /// <summary>Windows takes a folder of the check for a cloud, and the check says what its program would say.</summary>
    public static void OnlyTheCloudItselfConfirmsACopy()
    {
        using var c = new Clouds();
        var target = c.Backup.Targets[0];
        c.Write(c.Here("a.txt"), "one");
        c.Write(c.Here("b.txt"), "two");
        int Left() => BackupState.LeftIn(c.Backup, target, c.Books[0]);
        Same(-1, Left(), "a common folder tells nothing");
        var root = new SyncRoot { Size = Marshal.SizeOf<SyncRoot>(), Name = "MarGib Files check", Version = "1", Provider = new Guid("5F0E3C1B-7D0C-4B0E-9C57-0B6C3B1D9A11") };
        var rules = new SyncRules { Size = Marshal.SizeOf<SyncRules>(), Hydration = 3, Population = 3 };
        string within = Path.Combine(target.Path, "Documents", "Other cloud");
        Directory.CreateDirectory(within);
        Same(0, CfRegisterSyncRoot(target.Path, ref root, ref rules, 0));
        try
        {
            Same(-1, Left(), "nothing was copied yet");
            foreach (var t in c.Copy()) Same(true, t.IsDone, t.Stop + t.Said);
            Same(2, Left());
            Confirm(c.There("a.txt"));
            Same(1, Left());
            Confirm(c.There("b.txt"));
            Same(0, Left());
            Same(true, BackupDisk.Tells(within));
            Same(false, BackupDisk.TellsItself(within), "a cloud in the folder of another one");
            c.Write(c.Here("a.txt"), "three", 5);
            foreach (var t in c.Copy()) Same(true, t.IsDone, t.Stop + t.Said);
            Same(1, Left(), "a new version");
            // Space is freed file by file, and never for one that the cloud has not confirmed
            bool IsFreed(string path) => ((int)File.GetAttributes(c.There(path)) & 0x100000) != 0;
            Same(false, IsFreed("a.txt") || IsFreed("b.txt"), "nobody has asked for it");
            var frees = c.Backup.With(freesSpace: true);
            Same(1, BackupState.LeftIn(frees, target, c.Books[0]));
            Same("False True", IsFreed("a.txt") + " " + IsFreed("b.txt"));
            Confirm(c.There("a.txt"));
            Same(0, BackupState.LeftIn(frees, target, c.Books[0]));
            Same(true, IsFreed("a.txt"));

            // A copy that is stopped takes back what was said about the one before
            var state = new BackupState(c.Backup);
            state.Diary.Write(target, "", DateTime.UtcNow);
            state.Diary.Of(target).IsSent = true;
            state.Diary.Save();
            c.Write(c.Here("c.txt"), "four");
            state.LookAsync().Wait();
            state.CopyAsync(BackupState.TasksOf(state.Survey!), false, begun: run => run.Stop.Cancel()).Wait();
            state.Stop();
            Same(false, new BackupDiary(c.Backup.OwnMemory).Of(target).IsSent, "stopped");

            File.Delete(c.There("b.txt"));
            Same(1, Left(), "a file that is gone");
            state.Diary.Of(target).IsSent = true;
            state.LookAsync().Wait();
            Same(false, new BackupDiary(c.Backup.OwnMemory).Of(target).IsSent, "sent, but a file is gone");
        }
        finally { CfUnregisterSyncRoot(target.Path); }
    }

    /// <summary>"Copied" and "sent" are only said when every file is in the cloud, whatever the reason is that one is not.</summary>
    public static void CopiedMeansEveryFile()
    {
        using var c = new Clouds(2);
        var state = new BackupState(c.Backup);
        string Of(int cloud) => state.StandingOf(cloud).Color + " " + state.StandingOf(cloud).Sign;
        void Look() => state.LookAsync().Wait();
        foreach (var t in c.Backup.Targets) state.Diary.Write(t, "", DateTime.UtcNow);
        Same("TextSecondary –", Of(0), "nobody has looked yet");
        c.Write(c.Here("a.txt"), "one");
        c.Write(c.Here("b.txt"), "two");
        c.Copy();
        Look();
        Same("True 0 0", $"{state.Survey!.IsCopied} {string.Join(" ", state.Survey.Missing)}");
        Same("TextSecondary ✓", Of(0));
        // Gone there, after it was confirmed
        state.Diary.Of(c.Backup.Targets[0]).IsSent = true;
        Same("AccentGreen ✓", Of(0));
        File.Delete(c.There("a.txt"));
        Look();
        Same("True False 1 0", $"{state.Survey.IsWhole} {state.Survey.IsCopied} {string.Join(" ", state.Survey.Missing)}");
        Same(0, BackupState.TasksOf(state.Survey).Count, "the user decides about it");
        Same("AccentAmber ! TextSecondary ✓", Of(0) + " " + Of(1));
        Same(false, state.Diary.Of(c.Backup.Targets[0]).IsSent);
        // Another file with the same name
        c.Write(c.There("a.txt"), "other", 9);
        Look();
        Same("AccentAmber !", Of(0));
        // A name that this cloud does not take
        c.Write(c.There("a.txt"), "one");
        Look();
        Same("TextSecondary ✓", Of(0));
        state.Stop();
        var one = c.Backup.Targets[0];
        c.Backup = c.Backup.With(targets: new[] { new BackupTarget(one.Id, one.Name, "OneDrive", one.Path, false) });
        c.Write(c.Here("a_vti_b.txt"), "refused");
        c.Copy();
        state = new BackupState(c.Backup);
        Look();
        Same("False 1 1", $"{state.Survey!.IsCopied} {state.Survey.Missing[0]} {state.Survey.Refused.Count}");
        Same("AccentAmber !", Of(0));
        state.Stop();
    }

    private static void Confirm(string file)
    {
        using var f = new FileStream(file, FileMode.Open, FileAccess.ReadWrite);
        Same(0, CfConvertToPlaceholder(f.SafeFileHandle, new byte[] { 1 }, 1, 1, IntPtr.Zero, IntPtr.Zero), file);
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct SyncRoot { public int Size; public string Name, Version; public IntPtr Identity; public int IdentitySize; public IntPtr File; public int FileSize; public Guid Provider; }
    [StructLayout(LayoutKind.Sequential)]
    private struct SyncRules { public int Size; public short Hydration, HydrationMore, Population, PopulationMore; public int InSync, HardLinks, Placeholders; }
    [DllImport("cldapi.dll", CharSet = CharSet.Unicode)] private static extern int CfRegisterSyncRoot(string path, ref SyncRoot root, ref SyncRules rules, int flags);
    [DllImport("cldapi.dll", CharSet = CharSet.Unicode)] private static extern int CfUnregisterSyncRoot(string path);
    [DllImport("cldapi.dll")] private static extern int CfConvertToPlaceholder(Microsoft.Win32.SafeHandles.SafeFileHandle file, byte[] identity, int size, int flags, IntPtr usn, IntPtr overlapped);

    public static void ABackupCopiesAndKeepsWhatItReplaces()
    {
        using var c = new Clouds();
        c.Write(c.Here("a.txt"), "one");
        c.Write(c.Here(@"in\b.txt"), "b");
        c.Write(c.Here(".env"), "secret");
        c.Write(c.Here("~$a.docx"), "lock");
        Same("a.txt New, in/b.txt New", c.States());
        Same(1, c.Look().Secrets.Count);
        Same(true, c.Copy().All(t => t.IsDone));
        Same("", c.States(), "after the first copy");
        Same("b", File.ReadAllText(c.There(@"in\b.txt")));
        Same(false, File.Exists(c.There(".env")));
        Same(File.GetLastWriteTimeUtc(c.Here("a.txt")), File.GetLastWriteTimeUtc(c.There("a.txt")));
        c.Write(c.Here("a.txt"), "two!", 5);
        Same("a.txt Changed", c.States());
        c.Copy();
        Same("two!", File.ReadAllText(c.There("a.txt")));
        Same("one", c.Past());
        // Another time alone is no change
        c.Write(c.Here("a.txt"), "two!", 50);
        Same("", c.States());
        c.Write(c.There("a.txt"), "two!", 70);
        Same("", c.States(), "another time in the cloud");
        Same(0, Directory.GetFiles(Path.Combine(c.Backup.OwnMemory, "parts")).Length);
        Same(0, Directory.GetFiles(c.Cloud(0), "*.mgpart", SearchOption.AllDirectories).Length);
    }

    public static void WhatOthersChangedInACloudIsNotReplacedByItself()
    {
        using var c = new Clouds();
        foreach (string name in new[] { "a", "b", "d", "e", "f" }) c.Write(c.Here(name), "1");
        c.Write(c.There("other"), "x");
        c.Write(c.There("f"), "12");
        c.Copy();
        c.Write(c.There("a"), "theirs", 9);
        c.Write(c.There("b"), "theirs", 9);
        c.Write(c.Here("b"), "mine", 10);
        File.Delete(c.There("d"));
        File.Delete(c.Here("e"));
        Same("a Newer, b Both, d DeletedThere, e DeletedHere, f Differs, other OnlyThere", c.States());
        c.Copy();
        Same("theirs", File.ReadAllText(c.There("b")));
        // Left as it is until something changes
        foreach (var row in c.Look().Rows.Where(r => r.Group == BackupGroup.ChangedThere).ToList()) new BackupCopy(c.Backup, c.Books, null, default).Leave(row);
        Same("e DeletedHere, other OnlyThere", c.States(), "left");
        c.Write(c.Here("a"), "mine now", 20);
        c.Write(c.Here("d"), "mine now", 20);
        Same("a Changed, d New, e DeletedHere, other OnlyThere", c.States());
        c.Copy();
        Same("theirs", c.Past());
        // Only with a wish of its own
        var copy = new BackupCopy(c.Backup, c.Books, null, default);
        copy.Retire(c.Look().Rows.Where(r => r.Group == BackupGroup.DeletedHere).Select(r => new BackupTask(r, 0)).ToList());
        Same("other OnlyThere", c.States());
        Same("1,theirs", c.Past());
    }

    public static void AFileThatChangedInTheCloudAfterTheLookIsLeft()
    {
        using var c = new Clouds();
        c.Write(c.Here("a"), "1");
        c.Copy();
        c.Write(c.Here("a"), "22", 5);
        var tasks = c.Copy(set: copy => copy.Begun = _ => c.Write(c.There("a"), "theirs", 6));
        Same(BackupStop.ChangedThere, tasks[0].Stop);
        Same("theirs", File.ReadAllText(c.There("a")));
    }

    public static void AFileThatIsBusyComesAtTheEnd()
    {
        using var c = new Clouds();
        c.Write(c.Here("a"), "1");
        c.Write(c.Here("b"), "2");
        var open = new FileStream(c.Here("a"), FileMode.Open, FileAccess.Read, FileShare.None);
        try
        {
            var tasks = c.Copy();
            Same(BackupStop.Busy, tasks[0].Stop);
            Same(true, tasks[1].IsDone);
            Same(true, c.Copy(set: copy => copy.Begun = t => open.Dispose())[0].IsDone);
        }
        finally { open.Dispose(); }
        // Changed while it was read: once more
        c.Write(c.Here("a"), new string('x', 3 << 20), 1);
        bool isFirst = true;
        Same(true, c.Copy(set: copy => copy.Moved = _ => { if (isFirst) { isFirst = false; File.SetLastWriteTimeUtc(c.Here("a"), DateTime.UtcNow); } })[0].IsDone);
        Same("", c.States());
    }

    public static void ACloudThatIsAwayOrFullDoesNotStopTheOthers()
    {
        using var c = new Clouds(3);
        c.Write(c.Here("a"), "1");
        c.Copy();
        c.Write(c.Here("a"), "22", 5);
        Directory.Move(c.Cloud(1), c.Cloud(1) + " away");
        Directory.Delete(Path.Combine(c.Cloud(2), "Copies"), true);
        var survey = c.Look();
        Same("None,NoCloud,Emptied", string.Join(",", survey.Clouds));
        Same(true, c.Copy().Single().IsDone);
        Same(false, Directory.Exists(c.Cloud(1)), "a folder of a cloud is never made");
        // It was deleted during the copy
        Directory.Move(c.Cloud(1) + " away", c.Cloud(1));
        var tasks = c.Copy(set: copy => copy.Begun = _ => { if (Directory.Exists(c.Cloud(1))) Directory.Move(c.Cloud(1), c.Cloud(1) + " away"); });
        Same(BackupStop.NoCloud, tasks.Single().Stop);
        Same(false, Directory.Exists(c.Cloud(1)));
        // No room
        BackupCopy.Reserve = _ => long.MaxValue / 2;
        c.Write(c.Here("a"), "333", 6);
        Same(BackupStop.Full, c.Copy().Single().Stop);
        Same("22", File.ReadAllText(c.There("a")));
    }

    public static void AMissingFolderIsNotADeletedOne()
    {
        using var c = new Clouds();
        c.Write(c.Here("a"), "1");
        c.Copy();
        Directory.Move(c.Here(""), c.Here("") + "2");
        Same("", c.States());
        Same(1, c.Look().Away.Count);
        Directory.CreateDirectory(c.Here(""));
        Same("", c.States(), "empty");
        Same(1, c.Look().Away.Count);
    }

    public static void AnEncryptedBackupOpensWithTheCommandOfTheProgram()
    {
        using var c = new Clouds();
        c.Password = "zażółć";
        c.Backup = c.Backup.With(salt: Encryption.Key.Of(c.Password).SaltText);
        c.Write(c.Here("a.txt"), "content");
        c.Write(c.Here("empty"), "");
        Same(true, c.Copy().All(t => t.IsDone));
        Same("", c.States());
        string there = c.There("a.txt.mgenc");
        Same(Encryption.SizeOf(7), new FileInfo(there).Length);
        Same(false, File.ReadAllText(there).Contains("content"));
        Encryption.DecryptAsync(there, Path.Combine(c.Top, "back.txt"), c.Password).Wait();
        Same("content", File.ReadAllText(Path.Combine(c.Top, "back.txt")));
        File.SetLastWriteTimeUtc(there, DateTime.UtcNow);
        Same("", c.States(), "only another time");
        c.Write(c.Here("a.txt"), "content 2", 3);
        Thread.Sleep(1100);
        c.Copy();
        var pieces = BackupPast.AsOf(c.Backup, c.Backup.Targets[0], c.Books[0], BackupPast.Stamps(c.Backup, c.Backup.Targets[0]).Last().At, default);
        Same(0, BackupPast.Restore(pieces, Path.Combine(c.Top, "old"), c.Password, null, default).Count);
        Same("content", File.ReadAllText(Path.Combine(c.Top, @"old\Documents\a.txt")));
        Same(2, BackupPast.Restore(pieces, Path.Combine(c.Top, "wrong"), "other", null, default).Count);
        try { new BackupCopy(c.Backup, c.Books, null, default).Run(new List<BackupTask>()); throw new Exception("copied without a key"); }
        catch (InvalidOperationException) { }
    }

    /// <summary>Every new password begins from nothing in a folder of its own, however often it changes.</summary>
    public static void EveryPasswordHasAFolderOfItsOwn()
    {
        foreach (bool copiesBetween in new[] { true, false })
        {
            using var c = new Clouds(2);
            c.Write(c.Here("a.txt"), "content");
            c.Write(c.Here(@"in\b.txt"), "more");
            var folders = new List<string>();
            string old = "";
            foreach (string password in new[] { "", "one", "two", "three", "four", "one" })
            {
                if (folders.Count > 0)
                {
                    // As in the window: the list of copies knows only the one that is replaced
                    c.Dispose();
                    c.Backup = c.Backup.Anew().With(copiesSecrets: false, salt: password.Length > 0 ? Encryption.Key.Of(password).SaltText : "").InOwnFolder(new[] { c.Backup.Folder }, new[] { c.Backup.Folder }, isOther: true);
                }
                c.Password = password.Length > 0 ? password : null;
                Same(false, folders.Contains(c.Backup.Folder), c.Backup.Folder);
                folders.Add(c.Backup.Folder);
                if (!copiesBetween && password is "two" or "three") continue;
                Same(4, c.Copy().Count(t => t.IsDone), "everything is copied again");
                Same("", c.States());
                for (int cloud = 0; cloud < 2; cloud++)
                {
                    var pieces = BackupPast.AsOf(c.Backup, c.Backup.Targets[cloud], c.Books[cloud], null, default);
                    Same(2, pieces.Count);
                    string back = Path.Combine(c.Top, "back " + Guid.NewGuid().ToString("N"));
                    Same(0, BackupPast.Restore(pieces, back, c.Password, null, default).Count);
                    Same("content more", File.ReadAllText(Path.Combine(back, @"Documents\a.txt")) + " " + File.ReadAllText(Path.Combine(back, @"Documents\in\b.txt")));
                    if (password.Length > 0) Same(2, BackupPast.Restore(pieces, back + "x", old + "!", null, default).Count);
                }
                old = password;
            }
            // Files of another password in the folder, as when the records were lost: nothing goes there
            c.Dispose();
            c.Backup = c.Backup.Anew().With(copiesSecrets: false, salt: Encryption.Key.Of("other").SaltText);
            Same("OtherPassword OtherPassword", string.Join(" ", BackupLook.Survey(c.Backup, c.Books).Clouds));
            // A new copy of the same name does not come into a folder with encrypted files, but finds readable ones again
            var fresh = Backup.Of("Work", @"Copies\PC\Work", "Earlier versions", new[] { c.Here("") }).With(targets: c.Backup.Targets);
            Same(@"Copies\PC\Work", fresh.InOwnFolder(new string[0], folders, isOther: false).Folder);
            Same(false, Directory.Exists(fresh.With(salt: Encryption.Key.Of("x").SaltText).InOwnFolder(new string[0], new string[0], isOther: false) is var locked ? locked.BaseOf(locked.Targets[0]) : ""));
        }
    }

    public static void ABackupBringsBackTheFilesOfAnEarlierDay()
    {
        using var c = new Clouds();
        c.Write(c.Here("a"), "a1");
        c.Write(c.Here("b"), "b1");
        c.Copy();
        Thread.Sleep(1100);
        c.Write(c.Here("a"), "a2 ", 2);
        c.Write(c.Here("new"), "n", 2);
        c.Copy();
        Thread.Sleep(1100);
        c.Write(c.Here("a"), "a3  ", 3);
        c.Copy();
        var stamps = BackupPast.Measured(c.Backup, c.Backup.Targets[0], default);
        Same("1 3,1 2", string.Join(",", stamps.Select(s => s.Files + " " + s.Size)));
        string Text(DateTime? at) => string.Join(",", BackupPast.AsOf(c.Backup, c.Backup.Targets[0], c.Books[0], at, default).Select(p => Path.GetFileName(p.Path) + "=" + File.ReadAllText(p.File)));
        Same("a=a3  ,b=b1,new=n", Text(null));
        Same("a=a2 ,b=b1,new=n", Text(stamps[0].At));
        Same("a=a1,b=b1", Text(stamps[1].At));
        BackupPast.Clear(c.Backup, c.Backup.Targets[0], stamps.Skip(1), default);
        Same("a2 ", c.Past());
    }

    public static void AnotherComputerFindsTheSameFiles()
    {
        using var c = new Clouds();
        c.Write(c.Here("a"), "1");
        c.Write(c.Here("b"), "1");
        c.Copy();
        c.Dispose();
        c.Write(c.Here("b"), "1", 30);
        Same("b Differs", c.States());
        Same(null, c.Books[0].Find("Documents/b"));
        Same(1L, c.Books[0].Find("Documents/a")!.Size);
    }

    public static void ManyChangesAtOnceRingABell()
    {
        using var c = new Clouds();
        for (int i = 0; i < 100; i++) c.Write(c.Here($"f{i}.txt"), "1");
        c.Copy();
        for (int i = 0; i < 25; i++) c.Write(c.Here($"f{i}.txt"), "22", 1);
        Same(null, c.Look().Alarm);
        for (int i = 0; i < 40; i++) c.Write(c.Here($"f{i}.txt"), "22", 1);
        Same((40, 100, ""), c.Look().Alarm is { } a ? (a.Files, a.Of, a.Ending) : default);
        for (int i = 0; i < 40; i++) c.Write(c.Here($"f{i}.txt"), "1");
        for (int i = 0; i < 25; i++) File.Move(c.Here($"f{i}.txt"), c.Here($"f{i}.txt.locked"));
        Same((25, 100, ".locked"), c.Look().Alarm is { } b ? (b.Files, b.Of, b.Ending) : default);
    }

    /// <summary>The program ended at any place: the old file or the new one is there, whole, and the old one is not lost.</summary>
    public static void AnInterruptedBackupIsRepaired()
    {
        using var c = new Clouds();
        c.Write(c.Here("a"), "old");
        c.Copy();
        // Between the two moves of a disk without second names
        string earlier = Path.Combine(c.Earlier(), "2026-01-01 00-00-00", "Documents", "a"), part = Path.Combine(c.Backup.OwnMemory, "parts", "x.mgpart");
        Directory.CreateDirectory(Path.GetDirectoryName(earlier)!);
        var books = c.Books;
        books[0].Begin(part);
        books[0].Begin("swap|" + c.There("a") + "|" + earlier);
        File.WriteAllText(part, "half");
        File.Move(c.There("a"), earlier);
        BackupCopy.Repair(c.Backup, c.Books);
        Same("old", File.ReadAllText(c.There("a")));
        Same(false, File.Exists(part) || File.Exists(earlier));
        Same("", c.States());
        // Stopped in the middle of a file
        c.Write(c.Here("a"), new string('n', 5 << 20), 5);
        try { c.Copy(set: copy => copy.Moved = _ => throw new OperationCanceledException()); throw new Exception("not stopped"); }
        catch (OperationCanceledException) { }
        Same("old", File.ReadAllText(c.There("a")));
        Same("a Changed", c.States());
        Same("", c.Past());
    }

    public static void ABackupIsReadBackFromItsLine()
    {
        var one = Backup.Of("My \"copy\"", @"Copies\PC\x", "Earlier", new[] { @"C:\a\Pictures", @"C:\b\Pictures", @"C:\c\b\Pictures", @"C:\a\Earlier", @"D:\", @"C:\A\pictures\" }).With(targets: new[] { new BackupTarget(Backup.NewId(), "OneDrive, Firma", "OneDrive", @"C:\Users\a\OneDrive", true) }, when: BackupWhen.AfterChanges, salt: "00112233445566778899aabbccddeeff", copiesSecrets: true);
        Same("Pictures,Pictures (b),Pictures (2),Earlier (a),D", string.Join(",", one.Sources.Select(s => s.Name)));
        Same(one, Backup.FromLine(one.Write())!);
        Same(null, Backup.FromLine(one.With(folder: @"..\x").Write()));
        Same(null, Backup.FromLine(one.With(folder: @"C:\x").Write()));
        Same(null, Backup.FromLine(one.With(salt: "00").Write()));
        Same("a-b", Backup.FolderName(" a:b. "));
        Same(true, BackupLook.Takes("Dropbox", "a/~$b") && BackupLook.Takes("OneDrive", "a/b.c") && !BackupLook.Takes("OneDrive", "a/~$b") && !BackupLook.Takes("OneDrive", "a/con.txt") && !BackupLook.Takes("OneDrive", new string('a', 200) + "/" + new string('b', 201)));
    }

    public static void ManyFilesAreComparedQuickly()
    {
        using var c = new Clouds();
        for (int i = 0; i < 5_000; i++) foreach (string path in new[] { c.Here($@"d{i / 200}\f{i}"), c.There($@"d{i / 200}\f{i}") }) c.Write(path, "1");
        for (int n = 0; n < 2; n++)
        {
            var watch = System.Diagnostics.Stopwatch.StartNew();
            Same(5_000, c.Look().Same);
            if (watch.ElapsedMilliseconds > 2000) throw new Exception($"a look takes {watch.ElapsedMilliseconds} ms");
        }
    }

    /// <summary>A file that is only in the account may not be fetched by a look.</summary>
    public static void FilesOnlyInTheCloudAreNotRead()
    {
        using var c = new Clouds();
        c.Write(c.Here("a"), "1");
        c.Write(c.Here("b"), "1");
        c.Copy();
        c.Write(c.There("a"), "2", 9);
        Mark(c.There("a"));
        Mark(c.Here("b"));
        using (new FileStream(c.There("a"), FileMode.Open, FileAccess.Read, FileShare.None)) // reading would fail
        {
            var survey = c.Look();
            Same("Documents/a", survey.Rows.Single().Path);
            Same(true, survey.Rows[0].Cells[0]!.IsMaybe && survey.Rows[0].Cells[0]!.IsFar);
            Same("Documents/b", survey.OnlyInCloud.Single());
        }
        static void Mark(string file) { if (!SetFileAttributesW(file, 0x1000)) throw new Exception("not marked"); }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern bool SetFileAttributesW(string file, int attributes);
}
