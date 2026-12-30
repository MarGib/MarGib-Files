using System.IO;
using System.Text;

namespace MarGibFiles.Servers;

/// <summary>
/// SFTP in its version 3, spoken over two streams. Requests have numbers and many of them travel at once, so a server
/// far away is not much slower than one near by. One thread reads all answers.
/// </summary>
public sealed class Sftp : IWebsiteFiles
{
    private const int Ahead = 32, FoldersAhead = 8, SmallPiece = 32 << 10, LargestAnswer = 1 << 20;

    private const byte Init = 1, Version = 2, Open = 3, Close = 4, ReadFile = 5, WriteFile = 6, LStat = 7, SetStat = 9, OpenDir = 11, ReadDir = 12, Remove = 13, MkDir = 14, RmDir = 15,
        RealPathOf = 16, Stat = 17, RenameTo = 18, Status = 101, HandleOf = 102, Data = 103, Names = 104, Attributes = 105, Extended = 200, ExtendedReply = 201;
    private const int NoMoreData = 1, NoFile = 2, NoRight = 3, Failure = 4, Unknown = 8;
    private const uint ForReading = 1, ForWriting = 2, Creating = 8, Emptying = 16, OnlyNew = 32;

    private readonly Stream _in, _out;
    private readonly IDisposable? _carrier;
    private readonly Dictionary<uint, Answer> _waiting = new();
    private readonly Dictionary<string, string> _extensions = new(StringComparer.Ordinal);
    private readonly object _sending = new();
    private readonly int _readPiece = SmallPiece, _writePiece = SmallPiece;
    private uint _number;
    private bool _isLost;

    /// <summary>Waits for the greeting of the server. An <see cref="IOException"/> means that there was none.</summary>
    /// <param name="carrier">Ends together with the connection.</param>
    public Sftp(Stream from, Stream to, IDisposable? carrier = null)
    {
        (_in, _out, _carrier) = (from, to, carrier);
        Send(new Packet(Init).Number(3));
        var hello = ReadPacket() ?? throw new ServerException(ServerTrouble.Lost);
        if (hello.Byte() != Version) throw new ServerException(ServerTrouble.NoSftp);
        hello.Number();
        while (hello.HasMore) _extensions[hello.Text()] = hello.Text();
        new Thread(Listen) { IsBackground = true, Name = "SFTP" }.Start();
        if (!Has("limits@openssh.com")) return;
        try
        {
            var limits = Ask(Extension("limits@openssh.com"), ExtendedReply);
            long packet = limits.Long(), read = limits.Long(), write = limits.Long();
            if (packet is 0 or > 80 << 10)
            {
                if (read > SmallPiece) _readPiece = (int)Math.Min(read, 256 << 10);
                if (write > SmallPiece) _writePiece = (int)Math.Min(write, 256 << 10);
            }
        }
        catch (ServerException ex) when (!ex.EndsAll) { }
    }

    public bool IsAlive { get { lock (_waiting) return !_isLost; } }

    public void Dispose()
    {
        Lose();
        _carrier?.Dispose();
        try { _out.Dispose(); } catch (IOException) { }
        _in.Dispose();
    }

    // ── Folders ──

    public string FullPath(string path, CancellationToken cancel = default) => NamesOf(Ask(new Packet(RealPathOf).Text(path.Length == 0 ? "." : path), Names, cancel))[0].Name;

    public string RealPath(string path, CancellationToken cancel = default) => FullPath(path, cancel);
    public string PlaceOf(string folder, CancellationToken cancel = default) => FullPath(folder, cancel);

    public List<ServerEntry> List(string folder, CancellationToken cancel = default)
    {
        var all = new List<ServerEntry>();
        byte[] handle = OpenHandle(new Packet(OpenDir).Text(folder), cancel);
        try
        {
            var line = new Queue<Answer>();
            for (bool isEnd = false; !isEnd || line.Count > 0;)
            {
                while (!isEnd && line.Count < FoldersAhead) line.Enqueue(Begin(new Packet(ReadDir).Bytes(handle)));
                var answer = Wait(line.Dequeue(), cancel);
                if (IsEnd(answer)) isEnd = true; // the others in line say the same
                else if (!isEnd) all.AddRange(NamesOf(Expect(answer, Names)));
            }
        }
        finally { End(handle); }
        all.RemoveAll(e => e.Name is "." or ".." or "" || e.Name.IndexOf('/') >= 0);

        // Where links lead. All questions go out together
        string start = folder.TrimEnd('/') + "/";
        var links = all.Where(e => e.IsLink).ToList();
        for (int i = 0; i < links.Count; i += Ahead)
            foreach (var (link, asked) in links.Skip(i).Take(Ahead).Select(e => (e, Begin(new Packet(Stat).Text(start + e.Name)))).ToList())
                try
                {
                    var real = AttributesOf(Expect(Wait(asked, cancel), Attributes));
                    (link.IsFolder, link.Size) = (real.IsFolder, real.Size);
                    if (real.Modified > DateTime.MinValue) (link.Modified, link.Exact) = (real.Modified, real.Exact);
                }
                catch (ServerException ex) when (!ex.EndsAll) { link.IsBroken = true; }
        return all;
    }

    public ServerEntry? Look(string path, CancellationToken cancel = default)
    {
        try
        {
            var entry = AttributesOf(Ask(new Packet(LStat).Text(path), Attributes, cancel));
            entry.Name = path.Substring(path.LastIndexOf('/') + 1);
            return entry;
        }
        catch (ServerException ex) when (ex.Trouble == ServerTrouble.Missing) { return null; }
    }

    public long SizeOf(string path)
    {
        try { return AttributesOf(Ask(new Packet(Stat).Text(path), Attributes)).Size; }
        catch (ServerException ex) when (!ex.EndsAll) { return -1; }
    }

    public void NewFolder(string path) => Do(new Packet(MkDir).Text(path).Rights(Convert.ToInt32("755", 8)), () => Look(path) != null ? ServerTrouble.Taken : null);

    /// <summary>Servers of this kind say only "failure", whatever the reason was, so it is looked up.</summary>
    public void Rename(string from, string to)
    {
        // Some servers would put the file in place of another one without a word
        bool isTaken = from.Equals(to, StringComparison.OrdinalIgnoreCase)
            ? List(to.Substring(0, to.LastIndexOf('/') + 1)).Exists(e => e.Name == to.Substring(to.LastIndexOf('/') + 1)) // the same file where capital letters make no difference
            : Look(to) != null;
        if (isTaken) throw new ServerException(ServerTrouble.Taken);
        Do(new Packet(RenameTo).Text(from).Text(to), () => Look(from) == null ? ServerTrouble.Missing : Look(to) != null ? ServerTrouble.Taken : null);
    }

    public void DeleteFile(string path) => Do(new Packet(Remove).Text(path));

    public void DeleteFolder(string path) => Do(new Packet(RmDir).Text(path), () => List(path).Count > 0 ? ServerTrouble.NotEmpty : null);

    // ── Files ──

    public void Read(string path, long from, long size, Stream to, Action<int> got, CancellationToken cancel)
    {
        byte[] handle = OpenHandle(new Packet(Open).Text(path).Number(ForReading).Number(0), cancel);
        try
        {
            var line = new Queue<(Answer Answer, long At, int Size)>();
            long next = from;
            for (bool isEnd = false; !isEnd || line.Count > 0;)
            {
                // Beyond the size that is known only one question, to learn whether the file has grown
                while (!isEnd && line.Count < Ahead && (next < size || line.Count == 0))
                {
                    line.Enqueue((Begin(Part(handle, next, _readPiece)), next, _readPiece));
                    next += _readPiece;
                }
                if (line.Count == 0) break;
                var (asked, at, wanted) = line.Dequeue();
                while (wanted > 0)
                {
                    var answer = Wait(asked, cancel);
                    if (IsEnd(answer)) { isEnd = true; break; }
                    var part = Expect(answer, Data).Block();
                    if (part.Count == 0 || part.Count > wanted) throw new ServerException(ServerTrouble.Failed);
                    to.Write(part.Array!, part.Offset, part.Count);
                    (at, wanted) = (at + part.Count, wanted - part.Count);
                    got(part.Count);
                    // A server may give less than was asked for, and the rest is asked for again
                    if (wanted > 0) asked = Begin(Part(handle, at, wanted));
                }
            }
        }
        finally { End(handle); }

        static Packet Part(byte[] handle, long at, int size) => new Packet(ReadFile).Bytes(handle).Long(at).Number((uint)size);
    }

    public void Write(string path, Stream from, long at, Action<int> sent, CancellationToken cancel) => Write(path, at > 0 ? ForWriting : ForWriting | Creating | OnlyNew, from, at, sent, cancel);
    public void WriteOver(string path, Stream from, Action<int> sent, CancellationToken cancel) => Write(path, ForWriting | Emptying, from, 0, sent, cancel);

    private void Write(string path, uint way, Stream from, long at, Action<int> sent, CancellationToken cancel)
    {
        byte[] handle = OpenHandle(new Packet(Open).Text(path).Number(way).Rights(Convert.ToInt32("600", 8)), cancel);
        bool isWhole = false;
        try
        {
            var line = new Queue<(Answer Answer, int Size)>();
            var part = new byte[from.CanSeek ? (int)Math.Min(_writePiece, Math.Max(1, from.Length - from.Position)) : _writePiece];
            for (int size = 1; size > 0 || line.Count > 0;)
            {
                while (size > 0 && line.Count < Ahead)
                {
                    size = 0;
                    for (int n; size < part.Length && (n = from.Read(part, size, part.Length - size)) > 0;) size += n;
                    if (size == 0) break;
                    line.Enqueue((Begin(new Packet(WriteFile, size + 64).Bytes(handle).Long(at).Bytes(part, size)), size));
                    at += size;
                }
                if (line.Count == 0) break;
                var (asked, done) = line.Dequeue();
                Check(Wait(asked, cancel));
                sent(done);
            }
            isWhole = true;
        }
        finally
        {
            // A disk that is full may be reported only here
            if (isWhole) Do(new Packet(Close).Bytes(handle)); else End(handle);
        }
    }

    public bool Replace(string from, string to)
    {
        if (!Has("posix-rename@openssh.com")) return false;
        Do(Extension("posix-rename@openssh.com").Text(from).Text(to));
        return true;
    }

    public bool SetAbout(string path, int rights, DateTime modified)
    {
        uint seconds = (uint)Math.Max(0, Math.Min(uint.MaxValue, (modified.ToUniversalTime() - Epoch).TotalSeconds));
        bool hasTime = modified > DateTime.MinValue;
        if (rights < 0 && !hasTime) return true;
        var about = new Packet(SetStat).Text(path).Number((rights < 0 ? 0u : 4u) | (hasTime ? 8u : 0u));
        if (rights >= 0) about.Number((uint)rights);
        if (hasTime) about.Number(seconds).Number(seconds);
        return Try(about) || rights < 0;
    }

    public List<ServerEntry> ListExactly(string folder, CancellationToken cancel = default) => List(folder, cancel);
    public ServerEntry? LookExactly(string path, CancellationToken cancel = default) => Look(path, cancel);
    public bool SetRights(string path, int rights) => SetAbout(path, rights, DateTime.MinValue);

    public bool CopyInside(string from, string to, CancellationToken cancel)
    {
        if (!Has("copy-data")) return false;
        byte[] source = OpenHandle(new Packet(Open).Text(from).Number(ForReading).Number(0), cancel);
        try
        {
            byte[] target = OpenHandle(new Packet(Open).Text(to).Number(ForWriting | Creating | OnlyNew).Rights(Convert.ToInt32("600", 8)), cancel);
            try { Check(Wait(Begin(Extension("copy-data").Bytes(source).Long(0).Long(0).Bytes(target).Long(0)), cancel)); }
            finally { End(target); }
            return true;
        }
        finally { End(source); }
    }

    public long FreeSpace(string folder)
    {
        if (!Has("statvfs@openssh.com")) return -1;
        try
        {
            var about = Ask(Extension("statvfs@openssh.com").Text(folder), ExtendedReply);
            about.Long();
            long block = about.Long();
            about.Long();
            about.Long();
            return about.Long() * block;
        }
        catch (ServerException ex) when (!ex.EndsAll) { return -1; }
    }

    // ── Questions and answers ──

    private sealed class Answer
    {
        public readonly ManualResetEventSlim Came = new();
        public uint Number;
        public Packet? What;

        /// <summary>Nobody waits any more. A file that the server opened in the meantime has to be closed.</summary>
        public bool IsForgotten;
    }

    private bool Has(string extension) => _extensions.ContainsKey(extension);
    private static Packet Extension(string name) => new Packet(Extended).Text(name);

    private Answer Begin(Packet question)
    {
        var answer = new Answer();
        lock (_waiting)
        {
            if (_isLost) throw new ServerException(ServerTrouble.Lost);
            question.SetNumber(answer.Number = ++_number);
            _waiting[_number] = answer;
        }
        Send(question);
        return answer;
    }

    private Packet Wait(Answer answer, CancellationToken cancel)
    {
        try { answer.Came.Wait(cancel); }
        catch (OperationCanceledException)
        {
            lock (_waiting)
            {
                answer.IsForgotten = true;
                if (answer.What is { } came) CloseForgotten(came);
            }
            throw;
        }
        return answer.What ?? throw new ServerException(ServerTrouble.Lost);
    }

    private Packet Ask(Packet question, byte kind, CancellationToken cancel = default) => Expect(Wait(Begin(question), cancel), kind);

    private byte[] OpenHandle(Packet question, CancellationToken cancel) => Ask(question, HandleOf, cancel).Block().ToArray();

    /// <summary>Closes something without waiting for the answer.</summary>
    private void End(byte[] handle)
    {
        try { Begin(new Packet(Close).Bytes(handle)); }
        catch (ServerException) { }
    }

    private void CloseForgotten(Packet came)
    {
        if (came.Kind == HandleOf) ThreadPool.QueueUserWorkItem(_ => End(Expect(came, HandleOf).Block().ToArray()));
    }

    /// <param name="reason">Looks for the reason when the server gives none.</param>
    private void Do(Packet question, Func<ServerTrouble?>? reason = null)
    {
        try { Check(Wait(Begin(question), default)); }
        catch (ServerException ex) when (ex.Trouble == ServerTrouble.Failed && reason != null)
        {
            ServerTrouble? found = null;
            try { found = reason(); } catch (ServerException) { }
            if (found is { } known) throw new ServerException(known, ex.Said, ex);
            throw;
        }
    }

    private bool Try(Packet question)
    {
        try { Do(question); return true; }
        catch (ServerException ex) when (!ex.EndsAll) { return false; }
    }

    private static bool IsEnd(Packet answer) => answer.Kind == Status && new Packet(answer).SkipHead().Number() == NoMoreData;

    /// <summary>Goes to the content of the answer, or throws what the server says.</summary>
    private static Packet Expect(Packet answer, byte kind)
    {
        var content = new Packet(answer).SkipHead();
        if (answer.Kind == kind) return content;
        if (answer.Kind != Status) throw new ServerException(ServerTrouble.Failed);
        uint code = content.Number();
        string said = content.HasMore ? content.Text() : "";
        throw new ServerException(code switch { NoFile => ServerTrouble.Missing, NoRight => ServerTrouble.Denied, Unknown => ServerTrouble.Unsupported, 6 or 7 => ServerTrouble.Lost, _ => ServerTrouble.Failed }, said);
    }

    private static void Check(Packet answer)
    {
        if (answer.Kind != Status || new Packet(answer).SkipHead().Number() != 0) Expect(answer, 0);
    }

    private void Send(Packet packet)
    {
        try
        {
            lock (_sending)
            {
                var bytes = packet.Finish();
                _out.Write(bytes.Array!, 0, bytes.Count);
                _out.Flush();
            }
        }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException)
        {
            Lose();
            throw new ServerException(ServerTrouble.Lost, "", ex);
        }
    }

    private void Listen()
    {
        try
        {
            while (ReadPacket() is { } packet)
            {
                packet.Byte();
                uint number = packet.Number();
                lock (_waiting)
                {
                    if (!_waiting.TryGetValue(number, out var answer)) continue;
                    _waiting.Remove(number);
                    answer.What = packet;
                    if (answer.IsForgotten) CloseForgotten(packet);
                    answer.Came.Set();
                }
            }
        }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException) { }
        Lose();
    }

    private void Lose()
    {
        lock (_waiting)
        {
            _isLost = true;
            foreach (var answer in _waiting.Values) answer.Came.Set();
            _waiting.Clear();
        }
    }

    private Packet? ReadPacket()
    {
        var head = new byte[4];
        if (!Fill(head)) return null;
        int size = head[0] << 24 | head[1] << 16 | head[2] << 8 | head[3];
        if (size is < 5 or > LargestAnswer) throw new ServerException(ServerTrouble.NoSftp); // a script of the login has written something
        var body = new byte[size];
        return Fill(body) ? new Packet(body) : null;
    }

    private bool Fill(byte[] bytes)
    {
        for (int at = 0; at < bytes.Length;)
        {
            int n = _in.Read(bytes, at, bytes.Length - at);
            if (n <= 0) return false;
            at += n;
        }
        return true;
    }

    // ── Content of answers ──

    private static readonly DateTime Epoch = new(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);

    private static List<ServerEntry> NamesOf(Packet packet)
    {
        var list = new List<ServerEntry>();
        for (uint left = packet.Number(); left > 0; left--)
        {
            string name = packet.Text();
            packet.Block(); // the same as "ls -l" would show
            var entry = AttributesOf(packet);
            entry.Name = name;
            list.Add(entry);
        }
        return list;
    }

    private static ServerEntry AttributesOf(Packet packet)
    {
        var entry = new ServerEntry();
        uint has = packet.Number();
        if ((has & 1) != 0) entry.Size = packet.Long();
        if ((has & 2) != 0) { packet.Number(); packet.Number(); }
        if ((has & 4) != 0)
        {
            uint mode = packet.Number();
            entry.Rights = (int)(mode & 0xFFF);
            entry.IsFolder = (mode & 0xF000) == 0x4000;
            entry.IsLink = (mode & 0xF000) == 0xA000;
        }
        if ((has & 8) != 0)
        {
            packet.Number();
            entry.Exact = Epoch.AddSeconds(packet.Number());
            entry.Modified = entry.Exact.ToLocalTime();
        }
        if ((has & 0x80000000) != 0) for (uint left = packet.Number(); left > 0; left--) { packet.Block(); packet.Block(); }
        return entry;
    }

    /// <summary>A packet that is being written or read.</summary>
    private sealed class Packet
    {
        private byte[] _bytes;
        private int _at;

        // Writing: four bytes for the length and the kind, then the number, which is set later
        public Packet(byte kind, int room = 256)
        {
            _bytes = new byte[room];
            _bytes[4] = kind;
            _at = kind == Init ? 5 : 9;
        }

        // Reading: without the length
        public Packet(byte[] bytes) => _bytes = bytes;
        public Packet(Packet other) => _bytes = other._bytes;

        public byte Kind => _bytes[0];
        public bool HasMore => _at < _bytes.Length;
        public Packet SkipHead() { _at = 5; return this; }

        public void SetNumber(uint number) => Put(number, 5);

        public ArraySegment<byte> Finish()
        {
            Put((uint)(_at - 4), 0);
            return new ArraySegment<byte>(_bytes, 0, _at);
        }

        private void Put(uint value, int at)
        {
            for (int i = 0; i < 4; i++) _bytes[at + i] = (byte)(value >> 24 - 8 * i);
        }

        private void Room(int size) { if (_at + size > _bytes.Length) Array.Resize(ref _bytes, Math.Max(_bytes.Length * 2, _at + size)); }

        public Packet Number(uint value) { Room(4); Put(value, _at); _at += 4; return this; }
        public Packet Long(long value) => Number((uint)(value >> 32)).Number((uint)value);
        public Packet Rights(int rights) => Number(4).Number((uint)rights);
        public Packet Text(string text) => Bytes(ServerText.Encode(text));
        public Packet Bytes(byte[] bytes, int size = -1)
        {
            if (size < 0) size = bytes.Length;
            Number((uint)size);
            Room(size);
            Buffer.BlockCopy(bytes, 0, _bytes, _at, size);
            _at += size;
            return this;
        }

        private int Take(long size)
        {
            if (size < 0 || size > _bytes.Length - _at) throw new ServerException(ServerTrouble.Lost);
            int at = _at;
            _at += (int)size;
            return at;
        }

        public byte Byte() => _bytes[Take(1)];
        public uint Number() { int at = Take(4); return (uint)(_bytes[at] << 24 | _bytes[at + 1] << 16 | _bytes[at + 2] << 8 | _bytes[at + 3]); }
        public long Long() => (long)Number() << 32 | Number();
        public ArraySegment<byte> Block() { uint size = Number(); return new ArraySegment<byte>(_bytes, Take(size), (int)size); }
        public string Text() { var part = Block(); return ServerText.Decode(part.Array!, part.Offset, part.Count); }
    }
}

/// <summary>
/// Names on servers are bytes, mostly UTF-8. A byte that does not fit is kept as half of a pair of characters, which is
/// shown as "�" and becomes the same byte again, so that such files can be renamed and deleted too.
/// </summary>
public static class ServerText
{
    private static readonly UTF8Encoding Strict = new(false, true);

    public static string Decode(byte[] bytes, int at, int size)
    {
        try { return Strict.GetString(bytes, at, size); }
        catch (DecoderFallbackException) { }
        var text = new StringBuilder();
        for (int end = at + size; at < end;)
        {
            int length = bytes[at] < 0x80 ? 1 : bytes[at] < 0xE0 ? 2 : bytes[at] < 0xF0 ? 3 : 4;
            try
            {
                if (at + length <= end) { text.Append(Strict.GetString(bytes, at, length)); at += length; continue; }
            }
            catch (DecoderFallbackException) { }
            text.Append((char)(0xDC00 + bytes[at++]));
        }
        return text.ToString();
    }

    public static byte[] Encode(string text)
    {
        try { return Strict.GetBytes(text); }
        catch (EncoderFallbackException) { }
        var bytes = new List<byte>();
        for (int i = 0; i < text.Length; i++)
            if (text[i] is >= '\uDC80' and <= '\uDCFF') bytes.Add((byte)(text[i] - 0xDC00));
            else if (char.IsHighSurrogate(text[i]) && i + 1 < text.Length && char.IsLowSurrogate(text[i + 1])) bytes.AddRange(Strict.GetBytes(text.Substring(i++, 2)));
            else bytes.AddRange(Encoding.UTF8.GetBytes(text.Substring(i, 1)));
        return bytes.ToArray();
    }
}
