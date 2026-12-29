using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

namespace MarGibFiles.Phone;

/// <summary>
/// Changes on a phone: files sent to it, other names, new folders and deleting without a copy. A phone cannot replace a
/// file, and it can go away at any moment. So a file comes under a name of its own, is read back, and only then gets its
/// name. A short journal knows what was going on, and <see cref="Settle"/> leaves the old file or the new one, never none.
/// </summary>
public sealed class PhoneWrite
{
    private const int MostTries = 3;

    private readonly PhoneLine _line;
    private readonly string _journal, _backups;
    private readonly CancellationToken _cancel;

    /// <summary>Bytes of the current file that were sent or read back, of twice its size.</summary>
    public Action<long, long> Report = (_, _) => { };

    /// <summary>True while the phone is away and everything waits for it.</summary>
    public Action<bool> Waiting = _ => { };
    public TimeSpan Pause = TimeSpan.FromSeconds(2);

    /// <param name="line">A line of its own, whose connections may change the phone.</param>
    /// <param name="journal">The file that remembers unfinished changes of this phone.</param>
    /// <param name="backups">Where files go that are replaced on the phone.</param>
    public PhoneWrite(PhoneLine line, string journal, string backups, CancellationToken cancel = default) => (_line, _journal, _backups, _cancel) = (line, journal, backups, cancel);

    private T Ask<T>(Func<IPhoneSource, PhoneCall, T> work) => _line.Ask(PhoneUrgency.Copy, work, _cancel);

    private static PhoneFile? In(IPhoneSource s, string folder, string name) => (s.Browse(folder) ?? throw Final(PhoneReason.Gone)).Find(f => f.Name == name);

    /// <summary>Android does not tell "A.jpg" from "a.jpg".</summary>
    private static bool IsTaken(IPhoneSource s, string folder, string name) => (s.Browse(folder) ?? throw Final(PhoneReason.Gone)).Exists(f => f.Name.Equals(name, StringComparison.OrdinalIgnoreCase));

    private static PhoneException Final(string reason) => new(reason) { IsFinal = true };

    private static void MustBeSame(PhoneFile? now, PhoneFile known)
    {
        if (now == null) throw Final(PhoneReason.Gone);
        if (!known.IsFolder && (now.Size != known.Size || now.Modified != known.Modified)) throw Final(PhoneReason.Changed);
    }

    // ── What may be interrupted anywhere ──

    /// <summary>Sends a file. When it takes the place of another one, that one is first kept on the computer.</summary>
    /// <exception cref="PhoneException">The file is not on the phone, and what was there is still there.</exception>
    /// <exception cref="IOException">The file of the computer could not be read, or the old one could not be kept.</exception>
    public void Send(string file, string folder, string name, PhoneFile? replaces = null)
    {
        for (int tries = 1; ; tries++)
            try
            {
                SendOnce(file, folder, name, replaces);
                return;
            }
            catch (PhoneException ex) when (!ex.IsFinal)
            {
                bool wasAway = WaitForPhone();
                while (true)
                    try { if (Settle().Contains(folder + "/" + name)) return; else break; }
                    catch (PhoneException) when (WaitForPhone()) { wasAway = true; } // it went away once more
                if (wasAway) tries = 0;
                if (tries >= MostTries) throw;
            }
            catch (Exception)
            {
                TrySettle();
                throw;
            }
    }

    private void SendOnce(string file, string folder, string name, PhoneFile? replaces)
    {
        string temp = ".mg-" + Guid.NewGuid().ToString("N").Substring(0, 8) + ".part", sum;
        using (var from = new FileStream(PhoneDisk.Long(file), FileMode.Open, FileAccess.Read, FileShare.Read, 1, FileOptions.SequentialScan))
        {
            long size = from.Length;
            Ask((s, _) =>
            {
                if (replaces == null && IsTaken(s, folder, name)) throw Final(PhoneReason.Taken);
                if (s.Free is >= 0 and var free && free < size + (16 << 20)) throw Final(PhoneReason.Full);
                return true;
            });
            Write(("do", "send"), ("folder", folder), ("temp", temp), ("name", name));
            using var sha = SHA256.Create();
            Exception? own = null;
            try
            {
                Ask((s, call) =>
                {
                    s.Send(folder, temp, File.GetLastWriteTime(file), size, bytes =>
                    {
                        if (_cancel.IsCancellationRequested || call.IsCancelled) throw new OperationCanceledException();
                        int n;
                        try { n = from.Read(bytes, 0, bytes.Length); }
                        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { own = ex; throw; }
                        sha.TransformBlock(bytes, 0, n, null, 0);
                        call.Beat();
                        Report(from.Position, size * 2);
                        return n;
                    });
                    return true;
                });
            }
            catch (PhoneException) when (own != null) { throw new IOException(own.Message, own); }
            sha.TransformFinalBlock(Array.Empty<byte>(), 0, 0);
            sum = Text(sha.Hash);
            if (SumOnPhone(folder, temp, size, n => Report(size + n, size * 2)) != sum) throw new PhoneException(PhoneReason.Different);
        }
        if (replaces != null) Keep(replaces);
        // From here on the new file is whole. Without the old one it gets its name also after a break
        Write(("do", "ready"), ("temp", temp));
        Ask((s, _) =>
        {
            if (replaces != null)
            {
                var old = In(s, folder, name);
                MustBeSame(old, replaces);
                s.Delete(old!);
            }
            if (IsTaken(s, folder, name)) throw Final(PhoneReason.Taken);
            s.Rename(In(s, folder, temp) ?? throw new PhoneException(PhoneReason.Gone), name);
            if (In(s, folder, name) == null || In(s, folder, temp) != null) throw new PhoneException(PhoneReason.Refused);
            return true;
        });
        Write(("do", "end"), ("temp", temp));
        Forget();
    }

    private string SumOnPhone(string folder, string name, long size, Action<long> done) => Ask((s, call) =>
    {
        var there = In(s, folder, name);
        if (there == null || there.Size != size) return "";
        using var sha = SHA256.Create();
        ReadAll(s, there, call, (bytes, n, at) => { sha.TransformBlock(bytes, 0, n, null, 0); done(at); });
        sha.TransformFinalBlock(Array.Empty<byte>(), 0, 0);
        return Text(sha.Hash);
    });

    private void ReadAll(IPhoneSource s, PhoneFile file, PhoneCall call, Action<byte[], int, long> take)
    {
        using var stream = s.Open(file, 0, out _);
        var bytes = new byte[1 << 20];
        long at = 0;
        for (int n; at < file.Size && (n = stream.Read(bytes, 0, bytes.Length)) > 0;)
        {
            call.Beat();
            take(bytes, n, at += n);
            if (s.GivesParts && _cancel.IsCancellationRequested) throw new OperationCanceledException();
        }
        if (at != file.Size) throw new PhoneException(PhoneReason.Ended);
    }

    /// <summary>A copy of the file that is going to be replaced.</summary>
    private void Keep(PhoneFile old)
    {
        string folder = Path.Combine(_backups, DateTime.Now.ToString("yyyy-MM-dd HH-mm-ss-fff"));
        Directory.CreateDirectory(folder);
        string target = Path.Combine(folder, PhonePlace.SafeName(old.Name));
        Exception? own = null;
        try
        {
            using var to = new FileStream(target, FileMode.CreateNew, FileAccess.Write, FileShare.None);
            Ask((s, call) =>
            {
                to.SetLength(0);
                var now = In(s, old.Folder, old.Name);
                MustBeSame(now, old);
                ReadAll(s, now!, call, (bytes, n, _) =>
                {
                    try { to.Write(bytes, 0, n); }
                    catch (IOException ex) { own = ex; throw; }
                });
                return true;
            });
            to.Flush(true);
        }
        catch (PhoneException) when (own != null) { throw new IOException(own.Message, own); }
    }

    /// <summary>Waits until the phone can be read again. False when it never went away.</summary>
    private bool WaitForPhone()
    {
        for (bool wasAway = false; ; wasAway = true)
        {
            try { if (_line.Ask(PhoneUrgency.Presence, (s, _) => s.Look(), _cancel) == PhoneState.Ready) { Waiting(false); return wasAway; } }
            catch (PhoneException) { }
            _line.Renew();
            Waiting(true);
            if (_cancel.WaitHandle.WaitOne(Pause)) throw new OperationCanceledException(_cancel);
        }
    }

    // ── After a break ──

    /// <summary>
    /// Ends what was interrupted, also by a program that was closed. A whole new file gets its name when nothing is there any
    /// more; otherwise it goes and the old file stays. Gives the paths of the files that are in their places now.
    /// </summary>
    public List<string> Settle() => Settle(_cancel);

    private List<string> Settle(CancellationToken cancel)
    {
        var done = new List<string>();
        foreach (var (folder, temp, name, isReady) in Unfinished())
        {
            _line.Ask(PhoneUrgency.Copy, (s, _) =>
            {
                // Without the folder there is nothing of ours either
                if (s.Browse(folder) is not { } files) return true;
                var part = files.Find(f => f.Name == temp);
                bool isTaken = files.Exists(f => f.Name.Equals(name, StringComparison.OrdinalIgnoreCase));
                if (part == null) { if (isReady && isTaken) done.Add(folder + "/" + name); return true; }
                if (isReady && !isTaken) { s.Rename(part, name); done.Add(folder + "/" + name); }
                else
                {
                    // Written down first: after a break here the file with this name is the old one
                    Write(("do", "drop"), ("temp", temp));
                    s.Delete(part);
                }
                if (In(s, folder, temp) != null) throw new PhoneException(PhoneReason.Refused);
                return true;
            }, cancel);
            Write(("do", "end"), ("temp", temp));
        }
        Forget();
        return done;
    }

    /// <summary>After an error or a cancel, as far as the phone is still there.</summary>
    private void TrySettle()
    {
        try { Settle(CancellationToken.None); }
        catch (Exception ex) when (ex is PhoneException or OperationCanceledException) { }
    }

    public bool HasUnfinished => Unfinished().Count > 0;

    private List<(string Folder, string Temp, string Name, bool IsReady)> Unfinished()
    {
        var open = new List<(string Folder, string Temp, string Name, bool IsReady)>();
        if (!File.Exists(_journal)) return open;
        foreach (string text in File.ReadAllLines(_journal, Encoding.UTF8))
        {
            if (JsonLine.Read(text) is not { } line) continue; // the power went off in the middle of a line
            string Of(string key) => line.TryGetValue(key, out var v) ? v as string ?? "" : "";
            string temp = Of("temp");
            int i = open.FindIndex(o => o.Temp == temp);
            switch (Of("do"))
            {
                case "send" when temp.StartsWith(".mg-", StringComparison.Ordinal): open.Add((Of("folder"), temp, Of("name"), false)); break;
                case "ready" when i >= 0: open[i] = (open[i].Folder, temp, open[i].Name, true); break;
                case "drop" when i >= 0: open[i] = (open[i].Folder, temp, open[i].Name, false); break;
                case "end" when i >= 0: open.RemoveAt(i); break;
            }
        }
        return open;
    }

    private void Write(params (string, object?)[] line)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(_journal)!);
        using var file = new FileStream(_journal, FileMode.Append, FileAccess.Write, FileShare.Read);
        var bytes = new UTF8Encoding(false).GetBytes(JsonLine.Write(line) + "\n");
        file.Write(bytes, 0, bytes.Length);
        file.Flush(true);
    }

    private void Forget() { if (!HasUnfinished) File.Delete(_journal); }

    // ── One question each ──

    public void Rename(PhoneFile file, string name) => Ask((s, _) =>
    {
        var now = In(s, file.Folder, file.Name);
        MustBeSame(now, file);
        // Only the size of letters may change in the same place
        if (!name.Equals(file.Name, StringComparison.OrdinalIgnoreCase) && IsTaken(s, file.Folder, name)) throw Final(PhoneReason.Taken);
        s.Rename(now!, name);
        return In(s, file.Folder, name) != null ? true : throw Final(PhoneReason.Refused);
    });

    public void NewFolder(string parent, string name) => Ask((s, _) =>
    {
        if (IsTaken(s, parent, name)) throw Final(PhoneReason.Taken);
        s.NewFolder(parent, name);
        return In(s, parent, name) is { IsFolder: true } ? true : throw Final(PhoneReason.Refused);
    });

    /// <summary>Deletes a file, or a folder with nothing in it, that the user chose although there may be no copy.</summary>
    public void Delete(PhoneFile file) => Ask((s, _) =>
    {
        var now = In(s, file.Folder, file.Name);
        MustBeSame(now, file);
        if (now!.IsFolder != file.IsFolder) throw Final(PhoneReason.Changed);
        if (file.IsFolder && s.Browse(file.Path) is not { Count: 0 }) throw Final(PhoneReason.NotEmpty);
        s.Delete(now);
        return In(s, file.Folder, file.Name) == null ? true : throw Final(PhoneReason.Refused);
    });

    private static string Text(byte[] hash) => BitConverter.ToString(hash).Replace("-", "").ToLowerInvariant();
}
