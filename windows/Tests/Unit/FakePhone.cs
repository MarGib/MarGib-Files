using MarGibFiles.Phone;

namespace MarGibFiles.Tests;

/// <summary>What a fake phone does at a place of a file, once.</summary>
internal enum Fault
{
    /// <summary>The cable comes loose. The phone comes back after a while with other numbers of files.</summary>
    Cut,
    /// <summary>The call does not come back until it is interrupted.</summary>
    Hang,
    /// <summary>No call comes back until the cable is taken out and put in again.</summary>
    HangForGood,
    /// <summary>An error, with the phone still there.</summary>
    Error,
    /// <summary>The file ends here, as if this was its end.</summary>
    End,
    /// <summary>One wrong byte.</summary>
    Lie
}

/// <summary>A phone that breaks in the way it is told to. The content of its files is counted from their numbers and is kept nowhere.</summary>
internal sealed class FakePhone
{
    public sealed class Item
    {
        public string Path = "";
        public long Size, Told = -1;
        public ulong Seed;
        public DateTime Modified = new(2026, 7, 14, 10, 15, 12);
        public byte[]? Head;
        public bool IsFolder;

        /// <summary>What was sent to the phone; the content is then not counted.</summary>
        public byte[]? Data;

        /// <summary>What the phone sends when it converts the photo.</summary>
        public long Sent = -1;
        public string Name => Path.Substring(Path.LastIndexOf('/') + 1);
    }

    public readonly List<Item> Items = new();
    public readonly List<(string Path, long At, Fault Fault)> Faults = new();
    public readonly Queue<PhoneState> States = new();
    public PhoneRoute Route = PhoneRoute.Cable;
    public bool CannotGoOn, IsConverting;

    /// <summary>For faults at any time: how likely one is in a reading.</summary>
    public double Chance;
    public Random Random = new(1);
    public int MaxRead = int.MaxValue, Connections, AwayFor = 2;
    public Action<Item, long>? OnRead;
    public string? Violation;

    /// <summary>How many files the next lists have, as when a phone has just been connected.</summary>
    public readonly Queue<int> Shows = new();

    /// <summary>What was deleted, to be compared with the copies.</summary>
    public readonly List<Item> Deleted = new();
    public bool LetsDelete;
    public int DeleteCalls, RefusesEvery, CutBeforeDelete = -1, CutAfterDelete = -1;
    public Action<Item>? BeforeDelete;

    /// <summary>The cable comes loose at this moment of the changes, counted from 0: before and after each of them, and within a file.</summary>
    public readonly HashSet<int> CutsAt = new();
    public int Moments, SpoilsNext;
    public Func<string, bool>? Refuses;
    public long FreeNow = -1;

    private void Moment()
    {
        if (!CutsAt.Contains(Moments++)) return;
        Cut();
        throw new PhoneException("The device is not there.");
    }

    private int _away, _salt, _inside;
    private volatile bool _isStuck;
    private ManualResetEvent _replugged = new(false);

    /// <summary>What the user does when the program asks for it.</summary>
    public void Replug()
    {
        lock (Items)
        {
            _isStuck = false;
            _salt++;
            _replugged.Set();
            _replugged = new ManualResetEvent(false);
        }
    }

    private void WaitWhileStuck()
    {
        ManualResetEvent replugged;
        lock (Items) { if (!_isStuck) return; replugged = _replugged; }
        replugged.WaitOne();
        throw new PhoneException("The device is not there.");
    }

    public Item Add(string path, long size, ulong seed = 0)
    {
        var item = new Item { Path = path, Size = size, Seed = seed != 0 ? seed : (ulong)(Items.Count + 1) * 7919 };
        Items.Add(item);
        return item;
    }

    public IPhoneSource Connect()
    {
        lock (Items)
        {
            Connections++;
            if (_away > 0) { _away--; throw new PhoneException("not connected"); }
            return new Source(this, _salt);
        }
    }

    private void Cut() { lock (Items) { _away = AwayFor; _salt++; } }

    /// <summary>The bytes of a file from a place.</summary>
    public static void Fill(Item item, long at, byte[] bytes, int from, int count)
    {
        if (item.Data != null) { Array.Copy(item.Data, at, bytes, from, count); return; }
        for (int i = 0; i < count;)
        {
            long place = at + i;
            ulong word = (item.Seed + (ulong)(place >> 3)) * 0x9E3779B97F4A7C15UL;
            word ^= word >> 29;
            word *= 0xBF58476D1CE4E5B9UL;
            word ^= word >> 32;
            int skip = (int)(place & 7);
            for (int b = skip; b < 8 && i < count; b++, i++) bytes[from + i] = (byte)(word >> (b * 8));
        }
        if (item.Head != null && at < item.Head.Length) Array.Copy(item.Head, at, bytes, from, Math.Min(count, item.Head.Length - at));
    }

    private sealed class Source : IPhoneSource
    {
        private readonly FakePhone _phone;
        private readonly int _salt;
        private readonly ManualResetEvent _interrupted = new(false);
        private bool _isDisposed;

        public Source(FakePhone phone, int salt) { _phone = phone; _salt = salt; }

        public string Name => "Pixel 9";
        public string Serial => "FAKE-1";
        public PhoneRoute Route => _phone.Route;
        public bool MayConvert => _phone.IsConverting;
        public bool GivesParts => !_phone.CannotGoOn;

        private void Check()
        {
            if (_isDisposed) _phone.Violation ??= "A closed connection was used.";
            if (_salt != _phone._salt) throw new PhoneException("The device is not there.");
        }

        private T Inside<T>(Func<T> work)
        {
            _phone.WaitWhileStuck();
            if (Interlocked.Increment(ref _phone._inside) != 1) _phone.Violation ??= "Two calls at the same time.";
            try { return work(); }
            finally { Interlocked.Decrement(ref _phone._inside); }
        }

        public PhoneState Look() => Inside(() =>
        {
            Check();
            return _phone.States.Count > 0 ? _phone.States.Dequeue() : PhoneState.Ready;
        });

        public void List(Action<PhoneFile> found, CancellationToken cancel) => Inside(() =>
        {
            Check();
            if (_phone.States.Count > 0) return 0; // locked: it shows nothing
            var order = Enumerable.Range(0, _phone.Items.Count).OrderBy(i => (i * 31 + _salt * 17) % 101).ToList();
            foreach (int i in _phone.Shows.Count > 0 && _phone.Connections > 1 ? order.Take(_phone.Shows.Dequeue()) : order)
            {
                var item = _phone.Items[i];
                if (item.Path.Length > 0) found(new PhoneFile { Path = item.Path, Name = item.Name, Id = $"{_salt}:{i}", Size = item.Told >= 0 ? item.Told : item.Size, Modified = item.Modified });
            }
            return 0;
        });

        public List<PhoneFile>? Browse(string path) => Inside(() =>
        {
            Check();
            if (_phone.Items.Any(i => i.IsFolder) && !_phone.Items.Any(i => i.IsFolder && i.Path == path)) return null;
            var all = new List<PhoneFile>();
            for (int i = 0; i < _phone.Items.Count; i++)
            {
                var item = _phone.Items[i];
                if (item.Path.StartsWith(path + "/", StringComparison.Ordinal) && item.Path.IndexOf('/', path.Length + 1) < 0) all.Add(new PhoneFile { Path = item.Path, Name = item.Name, Id = $"{_salt}:{i}", Size = item.Size, Modified = item.Modified, IsFolder = item.IsFolder });
            }
            return all;
        });

        public Stream Open(PhoneFile file, long from, out long begins)
        {
            long start = _phone.CannotGoOn ? 0 : from;
            begins = start;
            return Inside(() =>
            {
                Check();
                var parts = file.Id.Split(':');
                if (parts[0] != _salt.ToString()) { _phone.Violation ??= "An old number of a file was used."; throw new PhoneException("No such object."); }
                var item = _phone.Items[int.Parse(parts[1])];
                if (item.Path.Length == 0) throw new PhoneException("No such object.");
                return new Content(this, item, start);
            });
        }

        public bool MayDelete => _phone.LetsDelete;
        public long Free => Inside(() => { Check(); return _phone.FreeNow >= 0 ? _phone.FreeNow : _phone.Deleted.Sum(i => i.Size); });

        private Item Of(PhoneFile file)
        {
            var parts = file.Id.Split(':');
            if (parts[0] == _salt.ToString()) return _phone.Items[int.Parse(parts[1])];
            _phone.Violation ??= "An old number of a file was used.";
            throw new PhoneException("No such object.");
        }

        public PhoneFile? Stat(PhoneFile file) => Inside(() =>
        {
            Check();
            var item = Of(file);
            return item.Path.Length == 0 ? null : new PhoneFile { Path = item.Path, Name = item.Name, Id = file.Id, Size = item.Size, Modified = item.Modified, IsFolder = item.IsFolder };
        });

        public void Delete(PhoneFile file) => Inside(() =>
        {
            Check();
            var item = Of(file);
            _phone.BeforeDelete?.Invoke(item);
            if (_phone.Refuses?.Invoke(item.Path) == true) throw new PhoneException("Access denied.");
            _phone.Moment();
            int call = ++_phone.DeleteCalls;
            if (call == _phone.CutBeforeDelete) { _phone.Cut(); throw new PhoneException("The device is not there."); }
            if (_phone.RefusesEvery > 0 && call % _phone.RefusesEvery == 0) throw new PhoneException("Access denied.");
            _phone.Deleted.Add(new Item { Path = item.Path, Size = item.Size, Seed = item.Seed, Head = item.Head });
            item.Path = "";
            _phone.Moment();
            if (call == _phone.CutAfterDelete) { _phone.Cut(); throw new PhoneException("The device is not there."); }
            return 0;
        });

        private void MustBeFree(string path)
        {
            if (!_phone.LetsDelete) _phone.Violation ??= "A change without the right to change.";
            if (_phone.Items.Any(i => i.Path.Equals(path, StringComparison.OrdinalIgnoreCase))) { _phone.Violation ??= "Something was already there."; throw new PhoneException("Exists."); }
            if (_phone.Refuses?.Invoke(path) == true) throw new PhoneException("Access denied.");
        }

        public void Send(string folder, string name, DateTime modified, long size, Func<byte[], int> read) => Inside(() =>
        {
            Check();
            MustBeFree(folder + "/" + name);
            _phone.Moment();
            // What has arrived stays there also after a break
            var item = new Item { Path = folder + "/" + name, Data = Array.Empty<byte>(), Modified = modified };
            _phone.Items.Add(item);
            var got = new MemoryStream();
            var bytes = new byte[50_000];
            while (got.Length < size)
            {
                int n = read(bytes);
                got.Write(bytes, 0, n);
                (item.Data, item.Size) = (got.ToArray(), got.Length);
                _phone.Moment();
            }
            if (_phone.SpoilsNext > 0) { _phone.SpoilsNext--; item.Data![item.Data.Length / 2] ^= 1; }
            return 0;
        });

        public void Rename(PhoneFile file, string name) => Inside(() =>
        {
            Check();
            var item = Of(file);
            string path = file.Folder + "/" + name;
            if (!path.Equals(item.Path, StringComparison.OrdinalIgnoreCase)) MustBeFree(path);
            _phone.Moment();
            item.Path = path;
            _phone.Moment();
            return 0;
        });

        public void NewFolder(string parent, string name) => Inside(() =>
        {
            Check();
            MustBeFree(parent + "/" + name);
            _phone.Items.Add(new Item { Path = parent + "/" + name, IsFolder = true });
            return 0;
        });

        public void Interrupt() => _interrupted.Set();
        public void Dispose() => _isDisposed = true;

        private sealed class Content : Stream
        {
            private readonly Source _source;
            private readonly Item _item;
            private long _at;

            public Content(Source source, Item item, long at) { _source = source; _item = item; _at = at; }

            public override int Read(byte[] buffer, int offset, int count) => _source.Inside(() =>
            {
                var phone = _source._phone;
                _source.Check();
                phone.OnRead?.Invoke(_item, _at);
                long size = phone.IsConverting && _item.Sent >= 0 ? _item.Sent : _item.Size;
                int n = (int)Math.Min(Math.Min(count, phone.MaxRead), Math.Max(0, size - _at));
                bool lies = false;
                Fault? fault = null;
                lock (phone.Faults)
                {
                    int i = phone.Faults.FindIndex(f => f.Path == _item.Path && f.At >= _at && f.At < _at + Math.Max(n, 1));
                    if (i >= 0)
                    {
                        var f = phone.Faults[i];
                        // The bytes before the place still arrive
                        if (f.At > _at && f.Fault != Fault.Lie) n = (int)(f.At - _at);
                        else { fault = f.Fault; phone.Faults.RemoveAt(i); }
                    }
                    else if (phone.Chance > 0 && phone.Random.NextDouble() < phone.Chance) fault = (Fault)phone.Random.Next(5);
                }
                switch (fault)
                {
                    case Fault.Cut: phone.Cut(); throw new PhoneException("The device is not there.");
                    case Fault.Hang: _source._interrupted.WaitOne(); throw new PhoneException("Interrupted.");
                    case Fault.HangForGood:
                        phone._isStuck = true;
                        Interlocked.Decrement(ref phone._inside);
                        try { phone.WaitWhileStuck(); }
                        finally { Interlocked.Increment(ref phone._inside); }
                        break;
                    case Fault.Error: throw new PhoneException("The device reports an error.");
                    case Fault.End: return 0;
                    case Fault.Lie: lies = true; break;
                }
                Fill(_item, _at, buffer, offset, n);
                if (lies) buffer[offset] ^= 1;
                _at += n;
                return n;
            });

            public override bool CanRead => true;
            public override bool CanSeek => false;
            public override bool CanWrite => false;
            public override long Length => throw new NotSupportedException();
            public override long Position { get => _at; set => throw new NotSupportedException(); }
            public override void Flush() { }
            public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
            public override void SetLength(long value) => throw new NotSupportedException();
            public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        }
    }
}

/// <summary>A folder on the real disk of the computer that behaves like a bad one.</summary>
internal sealed class FakeDisk : PhoneDisk
{
    /// <summary>How many bytes can be written before something happens; below zero for never.</summary>
    public long FullAfter = -1, GoneAfter = -1;
    public bool IsProtected;

    /// <summary>How many times the disk is asked for before it is there again.</summary>
    public int AwayFor = 3;

    /// <summary>Changes what is read from the disk; the number says which reading of this file it is.</summary>
    public Func<string, int, bool>? Lies;
    private readonly Dictionary<string, int> _readings = new();
    private int _away;
    private long _written;

    public FakeDisk(string target) : base(target, "fake") { }

    /// <summary>Called when the disk is there again; what was not yet written to it can be taken away here.</summary>
    public Action? WhenBack;

    public override bool IsInPlace => _away == 0;

    public override bool IsHere()
    {
        if (_away > 0 && --_away == 0) WhenBack?.Invoke();
        return _away == 0;
    }
    public void TakeAway() => _away = 1000;
    public override long Free => long.MaxValue;

    private void Check()
    {
        if (_away > 0) throw new IOException("The device is not ready.", unchecked((int)0x80070015));
    }

    public override Stream OpenPart(string part)
    {
        Check();
        if (IsProtected) throw new IOException("Protected.", Protected);
        return new Part(this, (FileStream)base.OpenPart(part));
    }

    public override void Flush(Stream part)
    {
        Check();
        ((Part)part).File.Flush(true);
    }

    /// <summary>Files whose names are only in the memory; a power failure takes them away.</summary>
    public readonly HashSet<string> Unsettled = new(StringComparer.OrdinalIgnoreCase);
    public bool NeverSettles;

    public override void Move(string part, string place) { Check(); base.Move(part, place); Unsettled.Add(place); }

    public override bool Settle(string place)
    {
        Check();
        if (NeverSettles || !base.Settle(place)) return false;
        Unsettled.Remove(place);
        return true;
    }

    public void PowerFails()
    {
        foreach (string place in Unsettled) System.IO.File.Delete(PathOf(place));
        Unsettled.Clear();
    }

    public override bool ReadFromDisk(string place, Action<byte[], int> take)
    {
        Check();
        _readings[place] = _readings.TryGetValue(place, out int n) ? n + 1 : 0;
        bool lies = Lies?.Invoke(place, _readings[place]) == true;
        return base.ReadFromDisk(place, (bytes, length) =>
        {
            if (lies) { bytes[length / 2] ^= 4; lies = false; }
            take(bytes, length);
        });
    }

    private sealed class Part : Stream
    {
        private readonly FakeDisk _disk;
        public readonly FileStream File;
        public Part(FakeDisk disk, FileStream file) { _disk = disk; File = file; }

        public override void Write(byte[] buffer, int offset, int count)
        {
            _disk.Check();
            if (_disk.FullAfter >= 0 && _disk._written + count > _disk.FullAfter)
            {
                int some = (int)(_disk.FullAfter - _disk._written);
                File.Write(buffer, offset, some);
                _disk._written += some;
                throw new IOException("Full.", Full);
            }
            if (_disk.GoneAfter >= 0 && _disk._written + count > _disk.GoneAfter)
            {
                (_disk.GoneAfter, _disk._away) = (-1, _disk.AwayFor);
                _disk.Check();
            }
            File.Write(buffer, offset, count);
            _disk._written += count;
        }

        public override bool CanRead => true;
        public override bool CanSeek => true;
        public override bool CanWrite => true;
        public override long Length => File.Length;
        public override long Position { get => File.Position; set => File.Position = value; }
        public override void Flush() => File.Flush();
        public override int Read(byte[] buffer, int offset, int count) => File.Read(buffer, offset, count);
        public override long Seek(long offset, SeekOrigin origin) => File.Seek(offset, origin);
        public override void SetLength(long value) => File.SetLength(value);
        protected override void Dispose(bool disposing) { if (disposing) File.Dispose(); }
    }
}
