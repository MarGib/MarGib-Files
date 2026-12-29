using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;

namespace MarGibFiles.Phone;

public enum PhoneStep { Listing, Copying, WaitingForPhone, WaitingForDisk, Checking }

/// <summary>How a task ended.</summary>
public enum PhoneEnd
{
    Done, Cancelled,
    /// <summary>The disk is full. What has arrived stays, also a part of a file.</summary>
    Full,
    /// <summary>The disk gave back something else than was written to it, twice.</summary>
    DiskLies,
    /// <summary>Nothing can be written to the disk.</summary>
    DiskFails
}

public sealed class PhoneProgress
{
    public PhoneStep Step;

    /// <summary>Why the phone is waited for.</summary>
    public PhoneState Missing;
    public int Files, FilesDone;
    public long Bytes, BytesDone;
    public string FileName = "";

    /// <summary>Bytes in a second in the last half a minute, and 0 when it is not known yet.</summary>
    public double Speed;
    public TimeSpan? Left;
}

/// <summary>
/// Copies the chosen files of a phone, whatever happens meanwhile: a cable that comes loose, a phone that locks itself or
/// stops answering, a computer that goes to sleep or is switched off. The sums of the bytes are counted before they are
/// written, and in the end every copy is read from the disk again and compared with them. Nothing is ever replaced.
/// </summary>
public sealed class PhoneCopy
{
    private const int Block = 4 << 20, BlocksInPiece = PhoneJournal.Piece / Block, Attempts = 3;
    private const long BytesBetweenFlushes = 64L << 20, NotSure = 512L << 20;

    private readonly PhoneLine _line;
    private readonly PhoneDisk _disk;
    private readonly PhoneJournal _journal;
    private readonly IReadOnlyList<PhoneJournal> _older;
    private readonly CancellationToken _cancel;
    private readonly ConcurrentBag<byte[]> _buffers = new();
    private readonly SHA256 _sha = new SHA256Cng();

    private Dictionary<string, PhoneFile> _onPhone = new(StringComparer.Ordinal);
    private int _session = -1;
    private bool _mayConvert;

    private readonly Dictionary<string, PhoneEntry> _byHash = new(StringComparer.Ordinal);
    private readonly Dictionary<string, DateTime> _unitDates = new(StringComparer.Ordinal);
    private PhoneKnown _known = null!;

    /// <summary>The file whose pieces were written by this very run, so they need not be read again before going on.</summary>
    private string _justWritten = "";

    private readonly PhoneProgress _now = new();
    private readonly PhoneSpeed _speed = new();
    private readonly Stopwatch _sinceReport = Stopwatch.StartNew();
    private long _doneBefore;

    /// <summary>How many times the disk went away.</summary>
    private int _losses;
    private Action<int>? _whenRead;

    /// <summary>Told about the work, at most a few times in a second.</summary>
    public Action<PhoneProgress> Report = _ => { };

    /// <summary>The pause before the phone is asked again, by the number of the try; shorter in checks.</summary>
    public Func<int, TimeSpan> Pause = n => TimeSpan.FromSeconds(n switch { 0 => 2, 1 => 5, 2 => 15, 3 => 30, _ => 60 });

    /// <summary>
    /// Files that were in the folder before are read from the phone too and compared. That takes as long as copying them, and
    /// only then are they known to be copies.
    /// </summary>
    public bool Compares;
    private readonly Dictionary<string, string> _candidates = new(StringComparer.Ordinal);

    /// <summary>What has to stay free on the disk.</summary>
    public long Reserve;

    /// <summary>The copies are read again and compared. The user may change that at any time.</summary>
    public volatile bool Checks = true;

    /// <summary>The sums of a file have changed on the way, so it has to come once more from the beginning.</summary>
    private sealed class StartAgainException : Exception { }

    private sealed class EnoughException : Exception { }

    /// <summary>The user does not want to wait for the comparison.</summary>
    private sealed class SkippedException : Exception { }

    /// <summary>The disk cannot be used any more.</summary>
    private sealed class DiskException : Exception
    {
        public readonly PhoneEnd End;
        public DiskException(PhoneEnd end, Exception? inner = null) : base(inner?.Message ?? "", inner) => End = end;
    }

    /// <param name="older">Journals of other tasks with the same phone.</param>
    public PhoneCopy(PhoneLine line, PhoneDisk disk, PhoneJournal journal, IReadOnlyList<PhoneJournal>? older = null, CancellationToken cancel = default)
    {
        _line = line;
        _disk = disk;
        _journal = journal;
        _older = older ?? Array.Empty<PhoneJournal>();
        _cancel = cancel;
    }

    public PhoneEnd Run()
    {
        try
        {
            // Another disk may have the letter now, and nothing is to be written there
            OnDisk(() => { if (!_disk.IsInPlace) throw PhoneDisk.Away(); _disk.Prepare(); return true; });
            _now.Step = PhoneStep.Listing;
            Tell(true);
            var wanted = _journal.Entries;
            if (wanted.Any(e => e.State is PhoneCopyState.None or PhoneCopyState.Begun or PhoneCopyState.Missed || Compares && e.State == PhoneCopyState.Present)) Learn();
            for (int losses = -1; losses != _losses;)
            {
                // A disk that went away may have lost files that had been written to it just before, so all are looked for again
                losses = _losses;
                var left = WhatIsLeft(wanted);
                (_now.Files, _now.FilesDone, _now.Bytes, _now.BytesDone, _doneBefore) = (left.Count, 0, left.Sum(f => f.Size), 0, 0);
                var later = Round(left, isLast: false);
                if (later.Count > 0)
                {
                    _line.Renew();
                    Round(later, isLast: true);
                }
            }
            if (Checks) CheckAll();
            CleanUp();
            _journal.Finish();
            return PhoneEnd.Done;
        }
        catch (OperationCanceledException) { return PhoneEnd.Cancelled; }
        catch (DiskException ex) { return Failed(ex.End, ex.InnerException); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return Failed(PhoneEnd.DiskFails, ex); }
    }

    private PhoneEnd Failed(PhoneEnd end, Exception? error)
    {
        if (error != null) _journal.Error($"{error.HResult:x8} {error.Message}");
        return end;
    }

    /// <summary>Removes the parts of this task that nobody needs any more, and never those of another one.</summary>
    private void CleanUp()
    {
        try
        {
            var ours = new HashSet<string>(_journal.Entries.Where(e => e.State != PhoneCopyState.Missed || e.Pieces.Count == 0).Select(e => PartOf(e.Path)), StringComparer.OrdinalIgnoreCase);
            foreach (string part in Directory.GetFiles(_disk.PathOf(PhoneDisk.PartFolder)).Select(p => PhoneDisk.PartFolder + "\\" + Path.GetFileName(p)).Where(ours.Contains)) _disk.Delete(part);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        _disk.CleanUp();
    }

    // ── The disk ──

    /// <summary>Work with the disk. When the disk is not there any more, it is waited for, and the work is done again.</summary>
    private T OnDisk<T>(Func<T> work)
    {
        while (true)
        {
            try { return work(); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException && ex is not PhoneException) { if (!WaitForDisk(ex)) throw; }
        }
    }

    /// <summary>False when the disk was there all the time, so something else is wrong.</summary>
    private bool WaitForDisk(Exception error)
    {
        _justWritten = "";
        if (error.HResult is PhoneDisk.Full or PhoneDisk.HandleFull) throw new DiskException(PhoneEnd.Full, error);
        if (error.HResult == PhoneDisk.Protected) throw new DiskException(PhoneEnd.DiskFails, error);
        if (_disk.IsHere())
        {
            // It may have been away for a moment only, and then the folders that were new are gone
            if (_disk.IsPrepared) return false;
            try { _disk.Prepare(); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
            Lost();
            return true;
        }
        var step = _now.Step;
        _now.Step = PhoneStep.WaitingForDisk;
        for (int n = 0; ; n++)
        {
            Tell(true);
            Sleep(Pause(n));
            if (_disk.IsHere()) break;
        }
        _now.Step = step;
        Lost();
        return true;
    }

    private void Lost()
    {
        _losses++;
        _speed.Forget();
        _journal.ForgetChecks(); // it could have been changed somewhere else
    }

    private void Sleep(TimeSpan time)
    {
        _cancel.WaitHandle.WaitOne(time);
        _cancel.ThrowIfCancellationRequested();
    }

    // ── The phone ──

    /// <summary>Waits until the phone answers. True when it was away, false when it had been there all the time.</summary>
    private bool WaitForPhone()
    {
        var step = _now.Step;
        for (int n = 0; ; n++)
        {
            _cancel.ThrowIfCancellationRequested();
            PhoneState state;
            try { state = _line.Ask(PhoneUrgency.Presence, (s, _) => s.Look(), _cancel); }
            catch (PhoneException ex) { state = ex.Message == PhoneReason.Silent ? PhoneState.Stuck : PhoneState.Gone; }
            if (state == PhoneState.Ready)
            {
                _now.Step = step;
                if (n > 0) _speed.Forget();
                return n > 0;
            }
            _line.Renew();
            if (n == 0) continue; // the connection may be dead while the phone is there again
            (_now.Step, _now.Missing) = (PhoneStep.WaitingForPhone, state);
            Tell(true);
            Sleep(Pause(n - 1));
        }
    }

    /// <summary>The longest list that this phone has given.</summary>
    private int _longest;

    /// <summary>Files that are really not on the phone any more.</summary>
    private readonly HashSet<string> _gone = new(StringComparer.Ordinal);

    /// <summary>
    /// Reads the list of the phone. After a new connection files have other numbers, but the same paths. For a while the
    /// phone may give only a part of them, so a file is called gone only when the list has stopped growing.
    /// </summary>
    private void Learn()
    {
        var step = _now.Step;
        int most = -1;
        for (int same = 0; ; same++)
        {
            Read();
            var missing = _journal.Entries.Where(e => e.State is (PhoneCopyState.None or PhoneCopyState.Begun or PhoneCopyState.Missed) && !_onPhone.ContainsKey(e.Path) && !_gone.Contains(e.Path)).Select(e => e.Path).ToList();
            if (_onPhone.Count > most) (most, same) = (_onPhone.Count, 0);
            _longest = Math.Max(_longest, _onPhone.Count);
            // A few files may well have been deleted, but hardly many at once
            if (missing.Count == 0 || same >= (missing.Count > 10 || _longest - _onPhone.Count > 10 ? 9 : 4)) { _gone.UnionWith(missing); break; }
            _now.Step = PhoneStep.Listing;
            Tell(true);
            Sleep(Pause(same));
            _line.Renew(); // Windows remembers the list of a connection
        }
        _now.Step = step;
    }

    private void Read()
    {
        for (int attempt = 0; ; attempt++)
        {
            try
            {
                int session = 0;
                var files = _line.Ask(PhoneUrgency.Copy, (s, call) =>
                {
                    session = _line.Session;
                    _mayConvert = s.MayConvert;
                    return PhoneChoice.ReadFor(_journal.Job, _journal.Entries, s, call, _cancel);
                }, _cancel);
                // An empty list often means that the phone has locked itself
                if (files.Count == 0 && WaitForPhone()) continue;
                PhoneChoice.Units(files);
                (_onPhone, _session) = (files.ToDictionary(f => f.Path, StringComparer.Ordinal), session);
                return;
            }
            catch (PhoneException)
            {
                if (WaitForPhone()) { attempt = 0; continue; }
                if (attempt > 0) _line.Renew();
                Sleep(Pause(attempt));
            }
        }
    }

    // ── What there is to do ──

    private List<PhoneFile> WhatIsLeft(List<PhoneEntry> wanted)
    {
        _known = OnDisk(() => new PhoneKnown(_disk, _older));
        foreach (var e in wanted.Where(e => e.State == PhoneCopyState.Copied)) Remember(e);

        // After a power failure the journal, which is on another disk, may know more than there is here. The last copies are read
        long recent = 0;
        var notSure = new HashSet<PhoneEntry>(wanted.Where(e => e.State == PhoneCopyState.Copied && !e.IsDeleted && !e.IsChecked).OrderByDescending(e => e.Order).TakeWhile(e => (recent += e.Size) <= NotSure || recent == e.Size));

        var left = new List<PhoneFile>();
        foreach (var e in wanted)
        {
            _cancel.ThrowIfCancellationRequested();
            if (e.IsDeleted || (e.State == PhoneCopyState.Copied || e.State == PhoneCopyState.Present && !Compares) && IsThere(e) && (!notSure.Contains(e) || HasContentOf(e.Copy, e))) continue;
            if (_onPhone.Count == 0) Learn();
            if (!_onPhone.TryGetValue(e.Path, out var file)) _journal.Missed(FileOf(e), PhoneReason.Gone);
            else if (_journal.Job.BaseFolder != null) left.Add(file); // the user has said where it goes, whatever is there elsewhere
            else if (_known.FromJournals(file) is { } known)
            {
                if (_known.IsUntouched(known) || HasContentOf(known.Copy, known)) { _journal.TakeOver(file, known); Remember(e); }
                else left.Add(file); // another photo is there now
            }
            else if (e.State == PhoneCopyState.Copied)
            {
                // The copy is not in its place. It may only have been moved, and the sums tell whether it is the same
                if (_known.Present(file, _mayConvert) is { } moved && HasContentOf(moved, e)) { _journal.Copied(file, moved, e.Hash, e.Taken, isConverted: e.IsConverted, isKnown: true); Remember(e); }
                else left.Add(file);
            }
            else if (e.State != PhoneCopyState.Begun && _known.Present(file, _mayConvert) is { } place && !Compares) _journal.Present(file, place);
            else
            {
                if (Compares && (e.State == PhoneCopyState.Present ? e.Copy : _known.Present(file, _mayConvert)) is { Length: > 0 } candidate) _candidates[file.Path] = candidate;
                left.Add(file);
            }
        }
        return PhoneChoice.Units(left).SelectMany(u => u.Files).ToList();
    }

    private static PhoneFile FileOf(PhoneEntry e) => new() { Path = e.Path, Size = e.Size, Modified = e.Modified };

    private bool IsThere(PhoneEntry e) => OnDisk(() => _disk.Look(e.Copy)) is { } copy && (e.State == PhoneCopyState.Present || e.Fits(copy.Length, copy.LastWriteTime) || HasContentOf(e.Copy, e));

    /// <summary>The file in this place has the same sums as the one that came from the phone.</summary>
    private bool HasContentOf(string place, PhoneEntry e) => OnDisk(() =>
    {
        if (_disk.Look(place) is not { } there || !e.IsConverted && there.Length != e.Size) return false;
        var sums = new List<string>();
        return ReadPieces(place, sums.Add) is var read && PhoneJournal.HashOf(sums, read.Length) == e.Hash;
    });

    private void Remember(PhoneEntry e)
    {
        _known.Take(e.Copy);
        if (e.Hash.Length > 0 && e.SameAs.Length == 0 && !_byHash.ContainsKey(e.Hash)) _byHash[e.Hash] = e;
    }

    // ── Copying ──

    /// <summary>Copies the files, and gives back those that did not succeed and are worth another try.</summary>
    private List<PhoneFile> Round(List<PhoneFile> files, bool isLast)
    {
        var later = new List<PhoneFile>();
        int inRow = 0, diskInRow = 0;
        _now.Step = PhoneStep.Copying;
        foreach (var chosen in files)
        {
            var (failure, isFinal, error) = CopyPatiently(chosen, isLast);
            if (failure == null)
            {
                inRow = diskInRow = 0;
                Count(chosen);
                continue;
            }
            if (isLast || isFinal) { _journal.Missed(chosen, failure); Count(chosen); }
            else later.Add(chosen);
            // Different files one after another: it is the disk or the connection that is ill, and not they
            if (error != null) { if (++diskInRow >= 3) throw new DiskException(PhoneEnd.DiskFails, error); }
            else if (!isFinal && ++inRow >= 3) { _line.Renew(); inRow = 0; }
        }
        return later;
    }

    /// <summary>One file. The answer says why it did not succeed, whether trying again makes sense, and whether the disk is to blame.</summary>
    private (string? Failure, bool IsFinal, Exception? Disk) CopyPatiently(PhoneFile file, bool isLast)
    {
        (string, bool, Exception?) failure = ("", false, null);
        int losses = 0;
        for (int attempt = 1; attempt <= Attempts; attempt++)
        {
            _cancel.ThrowIfCancellationRequested();
            _now.FileName = file.Name;
            try
            {
                if (_line.Session != _session) Learn();
                if (!_onPhone.TryGetValue(file.Path, out var fresh)) return (PhoneReason.Gone, true, null);
                file = fresh;
                Copy(file, isLast);
                return (null, false, null);
            }
            catch (StartAgainException) { failure = (PhoneReason.Different, false, null); }
            catch (PhoneException ex)
            {
                failure = (ex.Message, ex.IsFinal, null);
                // The time without the phone is no try of the file, unless it is this file that makes the phone go away
                if (WaitForPhone() && ++losses < (isLast ? 10 : 3)) { attempt = 0; continue; }
                if (ex.IsFinal) return failure;
                // The file may have changed or gone since the list was read
                if (attempt == 2) _session = -1;
                if (attempt < Attempts) Sleep(Pause(attempt - 1));
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                if (WaitForDisk(ex)) attempt = 0;
                else if (attempt < Attempts) Sleep(Pause(attempt - 1)); // a disk that has just come back needs a moment
                failure = (ex.Message, false, ex);
            }
        }
        return failure;
    }

    private void Count(PhoneFile file)
    {
        _now.FilesDone++;
        _doneBefore += file.Size;
        _now.BytesDone = _doneBefore;
        _speed.FileDone();
        Tell(false);
    }

    private string PartOf(string path) => PhoneDisk.PartFolder + "\\" + PhoneJournal.SumOf(_journal.Job.Serial + "\n" + path).Substring(0, 24) + ".part";

    private void Copy(PhoneFile file, bool isLast)
    {
        string part = PartOf(file.Path);
        var entry = _journal.Find(file.Path)!;
        int good = 0;
        if (entry.State is PhoneCopyState.Begun or PhoneCopyState.Missed && entry.Is(file))
        {
            if (_disk.Look(part) is { } there) good = _justWritten == file.Path && there.Length >= (long)(entry.Pieces.Count - 1) * PhoneJournal.Piece ? entry.Pieces.Count : GoodPieces(part, entry);
            else if (entry.Copy.Length > 0 && _disk.Look(entry.Copy)?.Length == file.Size && entry.Pieces.Count == PiecesOf(file.Size) && GoodPieces(entry.Copy, entry) == entry.Pieces.Count)
            {
                // The program ended just after the file had got its name
                _journal.Copied(file, entry.Copy, PhoneJournal.HashOf(entry.Pieces, file.Size), TakenOf(entry.Copy, file));
                Remember(entry);
                return;
            }
        }
        if (good == 0) _journal.Begin(file);
        if (_disk.Free < file.Size - (long)good * PhoneJournal.Piece + Reserve) throw new DiskException(PhoneEnd.Full);

        long length;
        using (var to = _disk.OpenPart(part)) length = Fetch(file, to, good, isLast);
        Finish(file, part, length);
        _justWritten = "";
    }

    private static int PiecesOf(long size) => (int)((size + PhoneJournal.Piece - 1) / PhoneJournal.Piece);

    /// <summary>How many pieces on the disk, from the first one, are the same as those that came from the phone.</summary>
    private int GoodPieces(string place, PhoneEntry entry)
    {
        int good = 0;
        bool isGood = true;
        ReadPieces(place, sum =>
        {
            if (isGood && good < entry.Pieces.Count && entry.Pieces[good] == sum) good++;
            else isGood = false;
        }, () => !isGood);
        return good;
    }

    /// <returns>The length, and whether the disk itself was read.</returns>
    private (long Length, bool IsDirect) ReadPieces(string place, Action<string> piece, Func<bool>? isEnough = null)
    {
        long length = 0;
        int inPiece = 0;
        bool isDirect = false;
        _sha.Initialize();
        try
        {
            isDirect = _disk.ReadFromDisk(place, (bytes, n) =>
            {
                _cancel.ThrowIfCancellationRequested();
                for (int at = 0; at < n;)
                {
                    int count = Math.Min(n - at, PhoneJournal.Piece - inPiece);
                    _sha.TransformBlock(bytes, at, count, null, 0);
                    at += count;
                    length += count;
                    if ((inPiece += count) == PhoneJournal.Piece) End();
                }
                _whenRead?.Invoke(n);
                if (isEnough?.Invoke() == true) throw new EnoughException();
            });
            if (inPiece > 0) End();
        }
        catch (EnoughException) { }
        return (length, isDirect);

        void End()
        {
            piece(EndSum());
            inPiece = 0;
        }
    }

    private string EndSum()
    {
        _sha.TransformFinalBlock(Array.Empty<byte>(), 0, 0);
        string sum = PhoneJournal.Hex(_sha.Hash);
        _sha.Initialize();
        return sum;
    }

    // ── One file: from the phone to a part ──

    private sealed class Blocks
    {
        public readonly BlockingCollection<(byte[] Bytes, int Length)> Queue = new(4);
        public long Begins = -1;

        /// <summary>The phone said that the file ends here, so it was not only let go for something more urgent.</summary>
        public volatile bool IsWhole;
    }

    /// <summary>Runs in the thread of the phone.</summary>
    private void ReadPhone(IPhoneSource source, PhoneCall call, PhoneFile file, long from, bool isGentle, Blocks blocks)
    {
        try { ReadBlocks(source, call, file, from, isGentle, blocks); }
        finally { blocks.Queue.CompleteAdding(); }
    }

    private void ReadBlocks(IPhoneSource source, PhoneCall call, PhoneFile file, long from, bool isGentle, Blocks blocks)
    {
        using var stream = source.Open(file, from, out long begins);
        call.Beat();
        blocks.Begins = begins;
        for (int count = 1; ; count++)
        {
            if (!_buffers.TryTake(out var buffer)) buffer = new byte[Block];
            int length = 0;
            // In the last try the phone is asked for less at once, which helps some of them
            for (int n; length < Block && (n = stream.Read(buffer, length, Math.Min(isGentle ? 64 << 10 : Block, Block - length))) > 0; length += n)
            {
                call.Beat();
                if (call.IsCancelled && source.GivesParts) return;
            }
            call.Beat();
            while (length > 0 && !call.IsCancelled && !blocks.Queue.TryAdd((buffer, length), 200)) call.Beat(); // it is the disk that is slow
            if (length < Block) { blocks.IsWhole = true; return; }
            // A picture that somebody wants to see goes first. A file that cannot be read in parts goes on to its end
            if (source.GivesParts && (call.IsCancelled || count % BlocksInPiece == 0 && _line.IsWantedBefore(PhoneUrgency.Copy))) return;
        }
    }

    private long Fetch(PhoneFile file, Stream to, int good, bool isLast)
    {
        bool mayDiffer = _mayConvert && file.Kind == MediaKind.Photo, isWhole = false;
        var known = _journal.Find(file.Path)!.Pieces.ToList();
        var pending = new List<string>();

        // The last good piece comes once more, to be sure that it is still the same file
        int index = Math.Max(0, good - 1), first = index, compared = good > 0 ? index : -1, inPiece = 0;
        long position = (long)index * PhoneJournal.Piece, sinceFlush = 0;
        try
        {
            while (!isWhole)
            {
                var blocks = new Blocks();
                long from = position;
                bool hasBegun = false;
                inPiece = 0;
                _sha.Initialize();
                var call = _line.Start(PhoneUrgency.Copy, (s, c) => ReadPhone(s, c, file, from, isLast, blocks));
                try
                {
                    while (true)
                    {
                        if (!blocks.Queue.TryTake(out var block, 50, _cancel))
                        {
                            if (!call.IsEnded && !blocks.Queue.IsCompleted) { Tell(false); continue; }
                            if (!blocks.Queue.TryTake(out block)) break;
                        }
                        if (!hasBegun)
                        {
                            hasBegun = true;
                            if (blocks.Begins != from)
                            {
                                // This phone gives files only from the beginning
                                (position, index, first, compared) = (0, 0, 0, -1);
                                pending.Clear();
                            }
                            if (compared != index) to.SetLength(position);
                            to.Position = position;
                        }
                        if (position + block.Length > file.Size && !mayDiffer) throw new PhoneException(PhoneReason.Size);
                        // The sum is of the bytes in the memory, as they came, and not of those on the disk
                        var sum = Task.Run(() => _sha.TransformBlock(block.Bytes, 0, block.Length, null, 0));
                        try { if (compared != index) to.Write(block.Bytes, 0, block.Length); }
                        finally { sum.Wait(); }
                        _buffers.Add(block.Bytes);
                        position += block.Length;
                        inPiece += block.Length;
                        sinceFlush += block.Length;
                        _speed.Add(block.Length);
                        _now.BytesDone = _doneBefore + Math.Min(position, file.Size);
                        Tell(false);
                        if (inPiece == PhoneJournal.Piece) EndPiece();
                        if (sinceFlush >= BytesBetweenFlushes) Keep();
                    }
                }
                catch
                {
                    _line.Cancel(call);
                    throw;
                }
                _line.Wait(call, _cancel);
                isWhole = blocks.IsWhole;
            }
            if (inPiece > 0 && (position == file.Size || mayDiffer)) EndPiece();
            if (position == 0)
            {
                to.SetLength(0);
                if (file.Size > 0) throw new PhoneException(PhoneReason.Cloud);
            }
            if (position < file.Size && !mayDiffer) throw new PhoneException(PhoneReason.Ended);
        }
        catch (Exception ex) when (ex is PhoneException or OperationCanceledException)
        {
            // Whole pieces stay for the next try
            Keep();
            throw;
        }
        if (position != file.Size) ReadAgain(file, position, known.Take(first).Concat(pending).ToList());
        Keep();
        return position;

        void EndPiece()
        {
            string sum = EndSum();
            inPiece = 0;
            if (compared == index)
            {
                if (known[index] != sum)
                {
                    _journal.Begin(file);
                    throw new StartAgainException();
                }
                first = index + 1;
                compared = -1;
                to.SetLength(position);
                to.Position = position;
            }
            else pending.Add(sum);
            index++;
        }

        void Keep()
        {
            sinceFlush = 0;
            if (pending.Count == 0) return;
            _disk.Flush(to);
            _journal.AddPieces(file.Path, first, pending);
            known = known.Take(first).Concat(pending).ToList();
            first += pending.Count;
            pending.Clear();
            _justWritten = file.Path;
        }
    }

    /// <summary>
    /// An iPhone that converts photos tells the size before the conversion. Such a file is whole when it comes a second time
    /// and is the same.
    /// </summary>
    private void ReadAgain(PhoneFile file, long length, List<string> known)
    {
        var (again, sums) = _line.Ask(PhoneUrgency.Copy, (s, call) =>
        {
            using var stream = s.Open(file, 0, out _);
            using var sha = new SHA256Cng();
            var buffer = new byte[PhoneJournal.Piece];
            var pieces = new List<string>();
            for (long all = 0; ;)
            {
                int at = 0;
                for (int n; at < buffer.Length && !call.IsCancelled && (n = stream.Read(buffer, at, buffer.Length - at)) > 0; at += n) call.Beat();
                if (at == 0) return (all, pieces);
                pieces.Add(PhoneJournal.Hex(sha.ComputeHash(buffer, 0, at)));
                all += at;
            }
        }, _cancel);
        if (again != length || !sums.SequenceEqual(known)) throw new PhoneException(PhoneReason.Ended);
    }

    // ── One file: from a part to its place ──

    /// <summary>One date for a photo and all that belongs to it, so that they come to the same folder.</summary>
    private DateTime TakenOf(string place, PhoneFile file)
    {
        string unit = PhoneMedia.UnitOf(file);
        if (_unitDates.TryGetValue(unit, out var date)) return date;
        using (var content = new FileStream(_disk.PathOf(place), FileMode.Open, FileAccess.Read, FileShare.Read)) date = MediaDate.Read(content, file.Name) ?? file.Taken;
        return _unitDates[unit] = date;
    }

    private void Finish(PhoneFile file, string part, long length)
    {
        var entry = _journal.Find(file.Path)!;
        string hash = PhoneJournal.HashOf(entry.Pieces, length);
        var taken = TakenOf(part, file);
        bool isConverted = length != file.Size;

        // A file that was in the folder before, and that is now known to be the same
        if (_candidates.TryGetValue(file.Path, out string found) && _disk.Look(found)?.Length == length && GoodPieces(found, entry) == entry.Pieces.Count)
        {
            _journal.Copied(file, found, hash, taken, isConverted: isConverted);
            _disk.Delete(part);
            Remember(entry);
            return;
        }

        // The same picture sent twice needs no second copy. Descriptions of photos are often the same, and each photo needs its own
        if (!_journal.Job.KeepsDuplicates && file.Kind != MediaKind.Side && length > 0 && _byHash.TryGetValue(hash, out var same) && same.Path != file.Path && _disk.Look(same.Copy)?.Length == length)
        {
            _journal.Copied(file, same.Copy, hash, taken, same.Path, isConverted);
            _disk.Delete(part);
            return;
        }

        if (PhoneMedia.IsPossible(file.Modified)) _disk.SetTime(part, file.Modified);
        string folder = PhonePlace.FolderOf(_journal.Job, file, taken), name = PhonePlace.SafeName(file.Name), place;
        for (int n = 0; ; n++)
        {
            place = PhonePlace.Numbered(folder, name, n);
            if (_disk.Look(place) is { } other)
            {
                if (other.Length != length || _known.IsTaken(place) || GoodPieces(place, entry) != entry.Pieces.Count) continue;
                _disk.Delete(part);
                break;
            }
            if (Directory.Exists(_disk.PathOf(place))) continue;
            _journal.Naming(file, place);
            try
            {
                _disk.Move(part, place);
                break;
            }
            catch (IOException) when (_disk.Look(place) != null && _disk.Look(part) != null) { } // the name was taken this very moment
        }
        _journal.Copied(file, place, hash, taken, isConverted: isConverted);
        Remember(entry);
    }

    // ── Reading the copies again ──

    /// <summary>
    /// After all of them were written, and not after each: a disk that says it is larger than it is puts the last files over
    /// the first ones.
    /// </summary>
    private void CheckAll()
    {
        _speed.Forget();
        var copied = _journal.Entries.Where(e => e.State == PhoneCopyState.Copied && !e.IsDeleted).ToList();
        (_now.Step, _now.Files, _now.FilesDone) = (PhoneStep.Checking, copied.Count, 0);
        (_now.Bytes, _now.BytesDone, _doneBefore) = (copied.Where(e => e.SameAs.Length == 0).Sum(e => e.Size), 0, 0);
        var bad = new List<PhoneEntry>();
        _whenRead = n => { if (!Checks) throw new SkippedException(); _now.BytesDone += n; _speed.Add(n); Tell(false); };
        try
        {
            foreach (var group in copied.GroupBy(e => e.Copy, StringComparer.OrdinalIgnoreCase))
            {
                var entries = group.ToList();
                _now.FileName = Path.GetFileName(group.Key);
                Tell(false);
                if (!Check(entries)) bad.Add(entries[0]);
                _now.FilesDone += entries.Count;
                _speed.FileDone();
            }
        }
        catch (SkippedException) { return; }
        finally { _whenRead = null; }
        if (bad.Count > 0) Repair(bad, copied);
    }

    /// <summary>Compares a copy with the sums of the bytes that came from the phone. One copy may stand for several files.</summary>
    private bool Check(List<PhoneEntry> entries) => OnDisk(() =>
    {
        var before = _disk.Look(entries[0].Copy);
        var sums = new List<string>();
        (long Length, bool IsDirect) read = (-1, false);
        bool isSettled = before != null && _disk.Settle(entries[0].Copy);
        if (before != null)
            try { read = ReadPieces(entries[0].Copy, sums.Add); }
            catch (IOException) when (_disk.IsHere()) { } // a place on the disk that cannot be read
        bool isGood = true;
        foreach (var e in entries)
            if (read.Length >= 0 && sums.SequenceEqual(e.Pieces) && PhoneJournal.HashOf(sums, read.Length) == e.Hash) _journal.Checked(e, read.Length, before!.LastWriteTime, read.IsDirect && isSettled);
            else
            {
                _journal.Different(e);
                isGood = false;
            }
        return isGood;
    });

    /// <summary>A copy that is not the same comes from the phone once more. When that one is wrong too, the disk is to blame.</summary>
    private void Repair(List<PhoneEntry> bad, List<PhoneEntry> copied)
    {
        Learn();
        int losses = _losses;
        var again = new List<PhoneFile>();
        foreach (var e in bad)
        {
            string place = e.Copy;
            // Only what this program wrote and nobody has touched since is removed
            OnDisk(() =>
            {
                if (_disk.Look(place) is not { } copy || !e.IsConverted && copy.Length != e.Size || !PhoneMedia.IsPossible(e.Modified) || Math.Abs((copy.LastWriteTime - e.Modified).TotalSeconds) > 2) return false;
                try { _disk.Delete(place); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException && _disk.IsHere()) { } // it is open somewhere; the new copy gets another name
                return true;
            });
            _byHash.Remove(e.Hash);
            _known.Free(place);
            foreach (var one in copied.Where(o => string.Equals(o.Copy, place, StringComparison.OrdinalIgnoreCase)).ToList())
                if (_onPhone.TryGetValue(one.Path, out var file))
                {
                    _journal.Begin(file);
                    again.Add(file);
                }
                else _journal.Missed(FileOf(one), PhoneReason.Different);
        }
        (_now.Files, _now.FilesDone, _now.Bytes, _now.BytesDone, _doneBefore) = (again.Count, 0, again.Sum(f => f.Size), 0, 0);
        Round(again, isLast: true);
        _now.Step = PhoneStep.Checking;
        foreach (var group in again.Select(f => _journal.Find(f.Path)!).Where(e => e.State == PhoneCopyState.Copied).GroupBy(e => e.Copy, StringComparer.OrdinalIgnoreCase))
            if (!Check(group.ToList())) throw new DiskException(losses == _losses ? PhoneEnd.DiskLies : PhoneEnd.DiskFails);
    }

    private void Tell(bool isNow)
    {
        if (!isNow && _sinceReport.ElapsedMilliseconds < 150) return;
        _sinceReport.Restart();
        Report(new PhoneProgress
        {
            Step = _now.Step, Missing = _now.Missing, Files = _now.Files, FilesDone = _now.FilesDone, Bytes = _now.Bytes, BytesDone = _now.BytesDone, FileName = _now.FileName, Speed = _speed.Now,
            Left = _now.Step is PhoneStep.Copying or PhoneStep.Checking ? _speed.Left(_now.Bytes - _now.BytesDone, _now.Files - _now.FilesDone) : null
        });
    }
}
