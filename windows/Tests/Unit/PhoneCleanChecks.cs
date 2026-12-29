using MarGibFiles.Phone;
using static MarGibFiles.Tests.PhoneChecks;

namespace MarGibFiles.Tests;

/// <summary>Deleting from a phone. Whatever happens, a file that has left the phone has a good copy.</summary>
internal static class PhoneCleanChecks
{
    private static HashSet<string> All(Bench b) => new(b.Phone.Items.Where(i => i.Path.Length > 0).Select(i => i.Path));

    private static PhoneCleanEnd Clean(Bench b, ISet<string> confirmed, bool isLocal = true, CancellationToken cancel = default)
    {
        b.Phone.LetsDelete = true;
        var line = new PhoneLine(b.Phone.Connect, TimeSpan.FromMilliseconds(300), TimeSpan.FromMilliseconds(200));
        var end = new PhoneClean(line, b.Disk, b.Journal!, isLocal, cancel).Run(confirmed);
        line.Dispose();
        line.WaitForEnd(TimeSpan.FromSeconds(5));
        b.Phone.LetsDelete = false;
        foreach (var gone in b.Phone.Deleted)
        {
            var e = b.Journal!.Find(gone.Path);
            Check.True(e != null && confirmed.Contains(gone.Path) && IsSame(gone, Path.Combine(b.Target, e.Copy)), $"{gone.Path} is gone and has a good copy");
        }
        if (b.Phone.Violation != null) throw new CheckException(b.Phone.Violation);
        return end;
    }

    private static Bench Copied(int files = 12, Action<FakePhone>? more = null)
    {
        var b = new Bench();
        for (int i = 0; i < files; i++) b.Phone.Add($"I/DCIM/Camera/{i:00}.jpg", 1000 + i * 70_000);
        more?.Invoke(b.Phone);
        b.Run();
        return b;
    }

    public static void DeletesWhatHasAGoodCopy()
    {
        using var b = Copied();
        var chosen = new HashSet<string>(All(b).Take(9));
        Check.Same(PhoneCleanEnd.Done, Clean(b, chosen));
        Check.Same(9, b.Phone.Deleted.Count, "deleted");
        Check.Same(9, b.Journal!.Entries.Count(e => e.IsDeleted), "in the journal");
        Check.Same(3, All(b).Count, "the others stay");
        // Another run copies nothing again
        b.Reload();
        b.Run();
        Check.Same(PhoneEnd.Done, b.End);
        Check.Same(12, b.FilesInTarget);
    }

    public static void NothingWithoutConsentOrOnAnotherWay()
    {
        using var b = Copied(3);
        Clean(b, new HashSet<string>());
        Clean(b, All(b), isLocal: false);
        foreach (var route in new[] { PhoneRoute.CableImages, PhoneRoute.IPhone, PhoneRoute.CrossDevice, PhoneRoute.Folder })
        {
            b.Phone.Route = route;
            Clean(b, All(b));
        }
        Check.Same(0, b.Phone.DeleteCalls);
    }

    public static void AfterANewStartTheCopiesAreReadAgain()
    {
        using var b = Copied(4);
        b.Reload();
        Clean(b, All(b));
        Check.Same(0, b.Phone.DeleteCalls, "nothing was read since the start");
        // The date and the size are the same, but the file is not
        string changed = b.Phone.Items[1].Path;
        b.Phone.Items[1].Seed = 12345;
        b.Run();
        Clean(b, All(b));
        Check.Same(3, b.Phone.Deleted.Count, "the changed one stays");
        Check.Same("#telefon-zmieniony", b[changed].Reason);
    }

    public static void ChangesJustBeforeDeleting()
    {
        using var b = Copied(6);
        b.Phone.Items[0].Modified = b.Phone.Items[0].Modified.AddSeconds(1);
        b.Phone.Items[1].Size++;
        File.Delete(Path.Combine(b.Target, b[b.Phone.Items[2].Path].Copy));
        string copy = Path.Combine(b.Target, b[b.Phone.Items[3].Path].Copy);
        File.WriteAllBytes(copy, new byte[new FileInfo(copy).Length]);
        // One more changes at the very last moment, when the one before it goes
        b.Phone.BeforeDelete = item => { if (item == b.Phone.Items[4]) b.Phone.Items[5].Size += 5; };
        Clean(b, All(b));
        Check.Same("I/DCIM/Camera/04.jpg", string.Join(" ", b.Phone.Deleted.Select(i => i.Path)));
    }

    public static void AUnitStaysTogether()
    {
        using var b = Copied(1, p =>
        {
            foreach (string name in new[] { "IMG_0001", "IMG_0002" })
            {
                p.Add($"I/DCIM/Camera/{name}.heic", 5000);
                p.Add($"I/DCIM/Camera/{name}.mov", 9000);
            }
        });
        // Its description came to the phone later and has no copy
        b.Phone.Add("I/DCIM/Camera/IMG_0002.aae", 100);
        Clean(b, All(b));
        Check.Same("I/DCIM/Camera/00.jpg I/DCIM/Camera/IMG_0001.heic I/DCIM/Camera/IMG_0001.mov", string.Join(" ", b.Phone.Deleted.Select(i => i.Path).OrderBy(x => x, StringComparer.Ordinal)));
        Check.Same("#para", b["I/DCIM/Camera/IMG_0002.heic"].Reason);
    }

    public static void TwoFilesWithOnePathStay()
    {
        using var b = Copied(1, p =>
        {
            p.Add("I/DCIM/x.jpg", 1000);
            p.Add("I/DCIM/x.jpg", 2000);
        });
        Clean(b, new HashSet<string>(b.Journal!.Entries.Select(e => e.Path)));
        Check.Same(1, b.Phone.Deleted.Count);
    }

    public static void APhoneThatRefuses()
    {
        using var b = Copied(20);
        b.Phone.RefusesEvery = 5;
        Check.Same(PhoneCleanEnd.Done, Clean(b, All(b)));
        Check.Same(16, b.Phone.Deleted.Count);
        Check.Same(4, b.Journal!.Entries.Count(e => e.Reason == "#odmowa"), "named as refused");

        using var c = Copied(20);
        c.Phone.RefusesEvery = 1;
        Check.Same(PhoneCleanEnd.Refused, Clean(c, All(c)));
        Check.Same(3, c.Phone.DeleteCalls, "stops after three");
    }

    public static void ABrokenCableDuringDeleting()
    {
        foreach (bool isAfter in new[] { false, true })
        {
            using var b = Copied(8);
            if (isAfter) b.Phone.CutAfterDelete = 4; else b.Phone.CutBeforeDelete = 4;
            Check.Same(PhoneCleanEnd.PhoneLost, Clean(b, All(b)));
            Check.Same(isAfter ? 4 : 3, b.Phone.Deleted.Count, "nothing goes on by itself");
            Check.Same(1, b.Journal!.Entries.Count(e => e.IsDeleting), "not known yet");
            for (int i = 0; i < 5; i++) try { b.Phone.Connect(); } catch (PhoneException) { }
            var left = new HashSet<string>(b.Journal.Entries.Select(e => e.Path));
            Check.Same(PhoneCleanEnd.Done, Clean(b, left));
            Check.Same(8, b.Phone.Deleted.Count);
            Check.Same(8, b.Journal.Entries.Count(e => e.IsDeleted), "the list has told what happened");
            Check.Same(isAfter ? 8 : 9, b.Phone.DeleteCalls, "no file is deleted twice");
        }
    }

    public static void ADiskThatGoesAwayStopsDeleting()
    {
        using var b = Copied(8);
        b.Phone.BeforeDelete = _ => b.Disk.TakeAway();
        var all = All(b);
        b.Phone.LetsDelete = true;
        using var line = new PhoneLine(b.Phone.Connect);
        Check.Same(PhoneCleanEnd.DiskLost, new PhoneClean(line, b.Disk, b.Journal!, true).Run(all));
        Check.Same(1, b.Phone.Deleted.Count);
    }

    public static void ConvertedPhotosAreNeverDeleted()
    {
        using var b = new Bench();
        b.Phone.IsConverting = true;
        b.Phone.Add("I/DCIM/100APPLE/IMG_0001.jpg", 5000).Sent = 9000;
        b.Run();
        Clean(b, All(b));
        Check.Same(0, b.Phone.DeleteCalls);
    }

    public static void WhatWasThereIsComparedWhenAsked()
    {
        using var b = new Bench();
        var same = b.Phone.Add("I/DCIM/Camera/a.jpg", 50_000);
        b.Phone.Add("I/DCIM/Camera/b.jpg", 50_000);
        Directory.CreateDirectory(Path.Combine(b.Target, "old"));
        var bytes = new byte[50_000];
        FakePhone.Fill(same, 0, bytes, 0, bytes.Length);
        File.WriteAllBytes(Path.Combine(b.Target, @"old\a.jpg"), bytes);
        File.WriteAllBytes(Path.Combine(b.Target, @"old\b.jpg"), new byte[50_000]);
        b.Run();
        Clean(b, All(b));
        Check.Same(0, b.Phone.DeleteCalls, "the same name and size are not enough");
        b.Compares = true;
        b.Run().Verify();
        Check.Same(@"old\a.jpg", b[same.Path].Copy);
        Check.Same(3, b.FilesInTarget, "the other one was something else, so it was copied");
        Clean(b, All(b));
        Check.Same(2, b.Phone.Deleted.Count);
    }

    /// <summary>Everything at once and by chance: only the invariant is asked.</summary>
    public static void AnythingWhileDeleting()
    {
        for (int seed = 1; seed <= 40; seed++)
        {
            var random = new Random(seed);
            using var b = Copied(15, p => { for (int i = 0; i < 5; i++) { p.Add($"I/DCIM/L/IMG_{i:0000}.heic", 3000 + i); p.Add($"I/DCIM/L/IMG_{i:0000}.mov", 4000 + i); } });
            b.Phone.RefusesEvery = random.Next(0, 6);
            b.Phone.CutAfterDelete = random.Next(1, 40);
            b.Phone.CutBeforeDelete = random.Next(1, 40);
            b.Phone.BeforeDelete = now =>
            {
                var item = b.Phone.Items[random.Next(b.Phone.Items.Count)];
                if (item != now && item.Path.Length > 0 && random.Next(4) == 0) { if (random.Next(2) == 0) item.Size += 3; else item.Modified = item.Modified.AddMinutes(1); }
            };
            var all = new HashSet<string>(b.Journal!.Entries.Select(e => e.Path).Where(_ => random.Next(8) > 0));
            for (int round = 0; round < 4; round++)
            {
                Clean(b, all);
                for (int i = 0; i < 5; i++) try { b.Phone.Connect(); } catch (PhoneException) { }
            }
        }
    }
}
