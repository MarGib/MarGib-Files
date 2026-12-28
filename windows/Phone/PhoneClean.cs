using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;

namespace MarGibFiles.Phone;

public enum PhoneCleanEnd
{
    Done, Cancelled,
    /// <summary>The phone went away or locked itself. Nothing goes on by itself afterwards.</summary>
    PhoneLost,
    DiskLost,
    /// <summary>The phone refused three times in a row.</summary>
    Refused
}

/// <summary>
/// Deletes from a phone the files whose copies were read from the disk again and are the same. Just before every single
/// file it is asked once more whether everything is still true, and whatever is not known is a refusal. The consent of the
/// user is for an exact list and for one time.
/// </summary>
public sealed class PhoneClean
{
    private const int Sample = 64 << 10, MostRefusals = 3;

    private readonly PhoneLine _line;
    private readonly PhoneDisk _disk;
    private readonly PhoneJournal _journal;
    private readonly bool _isLocal;
    private readonly CancellationToken _cancel;

    /// <summary>Told before every unit: how many files are done, and of how many.</summary>
    public Action<int, int> Report = (_, _) => { };
    public int Deleted { get; private set; }
    public long Freed { get; private set; }

    /// <summary>What the phone says about its free space, before and after.</summary>
    public long FreeBefore { get; private set; } = -1;
    public long FreeAfter { get; private set; } = -1;

    /// <param name="line">A line of its own, whose connections may delete.</param>
    /// <param name="isLocal">The copies are on a disk of this computer, and not on the network or in a folder of a cloud.</param>
    public PhoneClean(PhoneLine line, PhoneDisk disk, PhoneJournal journal, bool isLocal, CancellationToken cancel = default) =>
        (_line, _disk, _journal, _isLocal, _cancel) = (line, disk, journal, isLocal, cancel);

    private sealed class StopException : Exception
    {
        public readonly PhoneCleanEnd End;
        public StopException(PhoneCleanEnd end) => End = end;
    }

    /// <summary>What is known without asking the phone. The window counts with it before it asks the user.</summary>
    public static DeleteFacts FactsOf(PhoneEntry? e, PhoneRoute route, bool isLocal) => new()
    {
        RouteAllows = route == PhoneRoute.Cable,
        SystemAllows = true,
        CloudIsOff = route == PhoneRoute.IPhone ? null : true, // nobody can tell from here whether an iPhone keeps its photos in iCloud
        TargetIsLocalDisk = isLocal,
        TargetIsConnected = true,
        SumIsOfPhoneBytes = e is { State: PhoneCopyState.Copied, IsConverted: false } && e.Hash.Length > 0,
        CopyWasReadFromDisk = e is { IsCheckedNow: true, WasReadFromDisk: true },
        SumsAreEqual = e?.IsChecked,
        CopyIsUnchanged = true, SizeOnPhoneIsSame = true, DateOnPhoneIsSame = true, IsOnlyOneWithPath = true, UnitIsWhole = true, IsConfirmedNow = true
    };

    public PhoneCleanEnd Run(ISet<string> confirmed)
    {
        try
        {
            var (route, mayDelete, files) = Ask((s, call) =>
            {
                if (s.Look() != PhoneState.Ready) throw new PhoneException(PhoneReason.Away);
                FreeBefore = s.Free;
                var list = new List<PhoneFile>();
                s.List(f => { call.Beat(); list.Add(f); }, _cancel);
                return (s.Route, s.MayDelete, list);
            });
            files = PhoneChoice.Distinct(files);
            Settle(files);
            var units = PhoneChoice.Units(files).Where(u => u.Files.Any(f => confirmed.Contains(f.Path))).ToList();
            int all = units.Sum(u => u.Files.Count), done = 0, refusals = 0;
            foreach (var unit in units)
            {
                _cancel.ThrowIfCancellationRequested();
                Report(done, all);
                var answers = unit.Files.Select(f => (File: f, Why: Decide(f, route, mayDelete, confirmed))).ToList();
                bool isWhole = answers.All(a => a.Why == PhoneRules.Allowed);
                foreach (var (file, why) in answers)
                {
                    _cancel.ThrowIfCancellationRequested();
                    done++;
                    if (_journal.Find(file.Path) is not { } entry) continue;
                    if (!isWhole) { _journal.Kept(entry, "#" + (why == PhoneRules.Allowed ? "para" : why)); continue; }
                    if (Delete(file, entry)) refusals = 0;
                    else if (++refusals >= MostRefusals) throw new StopException(PhoneCleanEnd.Refused);
                }
            }
            Report(all, all);
            FreeAfter = Ask((s, _) => s.Free);
            return PhoneCleanEnd.Done;
        }
        catch (StopException ex) { return ex.End; }
        catch (OperationCanceledException) { return PhoneCleanEnd.Cancelled; }
        catch (PhoneException) { return PhoneCleanEnd.PhoneLost; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return PhoneCleanEnd.DiskLost; }
    }

    private T Ask<T>(Func<IPhoneSource, PhoneCall, T> work) => _line.Ask(PhoneUrgency.Copy, work, _cancel);

    /// <summary>What happened to a file when the connection broke in the middle is told by the list, and never by deleting it again.</summary>
    private void Settle(List<PhoneFile> files)
    {
        if (files.Count == 0 && _line.Ask(PhoneUrgency.Presence, (s, _) => s.Look(), _cancel) != PhoneState.Ready) throw new PhoneException(PhoneReason.Away);
        var there = new HashSet<string>(files.Select(f => f.Path), StringComparer.Ordinal);
        foreach (var e in _journal.Entries.Where(e => e.IsDeleting))
            if (there.Contains(e.Path)) _journal.Kept(e, "#przerwane");
            else _journal.Deleted(e);
    }

    /// <summary>Everything is looked at anew: the disk, the copy and the file on the phone.</summary>
    private string Decide(PhoneFile file, PhoneRoute route, bool mayDelete, ISet<string> confirmed)
    {
        var entry = _journal.Find(file.Path);
        var facts = FactsOf(entry, route, _isLocal);
        facts.SystemAllows = mayDelete;
        facts.IsOnlyOneWithPath = !file.IsAmbiguous;
        facts.IsConfirmedNow = confirmed.Contains(file.Path);
        if (!_disk.IsHere()) throw new StopException(PhoneCleanEnd.DiskLost);
        if (PhoneRules.MayDelete(facts) is var early && early != PhoneRules.Allowed) return early;

        var copy = _disk.Look(entry!.Copy);
        facts.CopyIsUnchanged = copy != null && copy.Length == entry.CheckedSize && copy.LastWriteTime == entry.CheckedTime && copy.Length == file.Size;
        var now = Ask((s, _) => s.Stat(file));
        facts.SizeOnPhoneIsSame = now != null && now.Size == entry.Size && file.Size == entry.Size;
        facts.DateOnPhoneIsSame = now != null && now.Modified == entry.Modified && file.Modified == entry.Modified;
        if (PhoneRules.MayDelete(facts) is var why && why != PhoneRules.Allowed) return why;
        // The sums are of an earlier day. The file on the phone could have been changed without a new date
        return entry.IsCopiedNow || SamplesAreSame(file, entry) ? why : "telefon-zmieniony";
    }

    private bool SamplesAreSame(PhoneFile file, PhoneEntry entry)
    {
        using var copy = new FileStream(_disk.PathOf(entry.Copy), FileMode.Open, FileAccess.Read, FileShare.Read);
        foreach (long at in new[] { 0, file.Size / 2, Math.Max(0, file.Size - Sample) }.Distinct())
        {
            int count = (int)Math.Min(Sample, file.Size - at);
            var phone = Ask((s, call) =>
            {
                // Where only whole files can be read, the beginning would come instead, and that is no answer
                if (!s.GivesParts) return null;
                using var stream = s.Open(file, at, out long begins);
                return begins == at ? Fill(stream, count, call.Beat) : null;
            });
            copy.Position = at;
            if (phone == null || phone.Length != count || !phone.SequenceEqual(Fill(copy, count, () => { }))) return false;
        }
        return true;
    }

    private static byte[] Fill(Stream stream, int count, Action beat)
    {
        var bytes = new byte[count];
        int at = 0;
        for (int n; at < count && (n = stream.Read(bytes, at, count - at)) > 0; at += n) beat();
        return at == count ? bytes : Array.Empty<byte>();
    }

    /// <summary>False when the phone refused.</summary>
    private bool Delete(PhoneFile file, PhoneEntry entry)
    {
        _journal.Deleting(entry);
        bool isChanged = false;
        bool isGone = Ask((s, _) =>
        {
            // The parts of a unit go one after another, so this one is looked at once more
            isChanged = s.Stat(file) is not { } now || now.Size != entry.Size || now.Modified != entry.Modified;
            if (isChanged) return false;
            try { s.Delete(file); }
            catch (PhoneException)
            {
                if (s.Look() != PhoneState.Ready) throw;
                // It refused. Whether the file is still there is asked below
            }
            return s.Stat(file) == null;
        });
        if (!isGone)
        {
            _journal.Kept(entry, isChanged ? "#telefon-zmieniony" : "#odmowa");
            return isChanged;
        }
        _journal.Deleted(entry);
        Deleted++;
        Freed += file.Size;
        return true;
    }
}
