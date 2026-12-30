using System.Collections.Concurrent;
using System.Text;

namespace MarGibFiles.Tests;

/// <summary>
/// A server for SFTP that keeps its files in memory and can do what real ones do at a bad moment. Names are bytes, kept
/// as one character for each.
/// </summary>
internal sealed class SftpServer
{
    public sealed class Node
    {
        public MemoryStream Data = new();
        public uint Mode = 0x8000 | 0x1A4, Time = 1_700_000_000; // a file that others may read
        public string? Target;
        public bool IsFolder => (Mode & 0xF000) == 0x4000;
        public string Text { get { lock (Data) return Encoding.UTF8.GetString(Data.ToArray()); } }
    }

    public readonly SortedDictionary<string, Node> Files = new(StringComparer.Ordinal) { ["/"] = new Node { Mode = 0x4000 | 0x1ED } };
    public readonly HashSet<string> Extensions = new() { "posix-rename@openssh.com", "copy-data", "statvfs@openssh.com", "limits@openssh.com" };
    public readonly List<string> ExtraNames = new();

    /// <summary>Gives less than what was asked for.</summary>
    public int MostRead = int.MaxValue;

    /// <summary>The connection breaks after so many bytes of files, in both directions together.</summary>
    public long BreaksAfter = long.MaxValue;

    /// <summary>After so many further requests the connection breaks once. The last of them is done, but nobody learns it.</summary>
    public int BreaksIn = int.MaxValue;
    public long FreeBlocks = 500;

    /// <summary>Shows a link as what it leads to.</summary>
    public bool HidesLinks;

    /// <summary>From here on it takes questions and never answers.</summary>
    public volatile bool IsSilent;
    public long Room = long.MaxValue;
    public int Delay, OpenHandles, MostAtOnce;

    /// <summary>With it writing gives a file the time of a clock that is wrong by so much.</summary>
    public TimeSpan? Clock;

    /// <summary>Called after so many further requests, once.</summary>
    public (int In, Action Do)? Then;
    private long _moved;
    private int _atOnce;

    public static string Raw(string text) => Bytes(Encoding.UTF8.GetBytes(text));
    private static string Bytes(byte[] bytes) => Encoding.GetEncoding(28591).GetString(bytes);

    public Node Put(string path, string text = "", uint mode = 0x1A4)
    {
        var node = new Node { Mode = 0x8000 | mode };
        node.Data.Write(Encoding.UTF8.GetBytes(text), 0, Encoding.UTF8.GetByteCount(text));
        lock (Files) return Files[Raw(path)] = node;
    }

    public string RightsOf(string path) { lock (Files) return Convert.ToString(Files[Raw(path)].Mode & 0x1FF, 8); }
    public void Folder(string path, uint mode = 0x1ED) { lock (Files) Files[Raw(path)] = new Node { Mode = 0x4000 | mode }; }
    public void Link(string path, string target) { lock (Files) Files[Raw(path)] = new Node { Mode = 0xA000 | 0x1FF, Target = Raw(target) }; }
    public string? Get(string path) { lock (Files) return Files.TryGetValue(Raw(path), out var node) ? node.Text : null; }
    public string Names { get { lock (Files) return string.Join(" ", Files.Keys.Skip(1)); } }

    private static string Parent(string path) { int slash = path.LastIndexOf('/'); return slash <= 0 ? "/" : path.Substring(0, slash); }

    private string Clean(string path)
    {
        var parts = new List<string>();
        foreach (string part in ("/" + path).Split('/'))
            if (part == "..") { if (parts.Count > 0) parts.RemoveAt(parts.Count - 1); }
            else if (part.Length > 0 && part != ".") parts.Add(part);
        return "/" + string.Join("/", parts);
    }

    /// <summary>Follows links in the folders, and the last one when wanted.</summary>
    private string? Follow(string path, bool last = true, int depth = 0)
    {
        if (depth > 20) return null;
        string at = "";
        var parts = Clean(path).Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries);
        for (int i = 0; i < parts.Length; i++)
        {
            at += "/" + parts[i];
            if (!Files.TryGetValue(at, out var node)) return i == parts.Length - 1 ? at : null;
            if (node.Target == null || i == parts.Length - 1 && !last) continue;
            string? to = Follow(node.Target.StartsWith("/") ? node.Target : Parent(at) + "/" + node.Target, true, depth + 1);
            if (to == null) return null;
            at = to == "/" ? "" : to;
        }
        return at.Length == 0 ? "/" : at;
    }

    private Node? Find(string path, bool last = true) => Follow(path, last) is { } real && Files.TryGetValue(real, out var node) ? node : null;

    // ── Protocol ──

    private const uint Ok = 0, End = 1, Missing = 2, Denied = 3, Failure = 4, Unsupported = 8;

    private sealed class Handle { public Node? File; public Queue<string>? Names; public string Path = ""; public bool Writes; }

    public void Serve(Stream from, Stream to)
    {
        var handles = new ConcurrentDictionary<string, Handle>();
        int number = 0;
        var line = new BlockingCollection<(DateTime When, byte[] Answer)>();
        var sender = new Thread(() =>
        {
            try
            {
                foreach (var (when, answer) in line.GetConsumingEnumerable())
                {
                    var wait = when - DateTime.UtcNow;
                    if (wait > TimeSpan.Zero) Thread.Sleep(wait);
                    Interlocked.Decrement(ref _atOnce);
                    if (IsSilent) continue;
                    to.Write(new Out().Block(answer).ToArray(), 0, answer.Length + 4);
                    to.Flush();
                }
            }
            catch (Exception ex) when (ex is IOException or ObjectDisposedException) { }
        }) { IsBackground = true };
        sender.Start();
        try
        {
            while (Read(from) is { } packet)
            {
                byte kind = packet.Byte();
                MostAtOnce = Math.Max(MostAtOnce, Interlocked.Increment(ref _atOnce));
                uint id = packet.Number();
                if (kind == 1)
                {
                    var hello = new Out().Byte(2).Number(3);
                    foreach (string x in Extensions) hello.Text(x).Text("1");
                    line.Add((DateTime.UtcNow, hello.ToArray()));
                    continue;
                }
                byte[] answer;
                lock (Files)
                {
                    if (Then is { } then && (Then = (then.In - 1, then.Do)).Value.In < 0) { Then = null; then.Do(); }
                    answer = Answer(kind, id, packet);
                }
                if (_moved > BreaksAfter) return;
                if (BreaksIn != int.MaxValue && BreaksIn-- <= 0) { BreaksIn = int.MaxValue; return; }
                line.Add((DateTime.UtcNow.AddMilliseconds(Delay), answer));
            }
        }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException) { }
        finally
        {
            line.CompleteAdding();
            OpenHandles += handles.Count;
            sender.Join(1000);
            to.Dispose();
            from.Dispose();
        }

        byte[] Say(uint id, uint code) => new Out().Byte(101).Number(id).Number(code).Text("said by the server").Text("").ToArray();
        byte[] NewHandle(uint id, Handle handle)
        {
            string name = "h" + ++number;
            handles[name] = handle;
            return new Out().Byte(102).Number(id).Text(name).ToArray();
        }
        Out Attributes(Out o, Node node) => o.Number(0xF).Long(node.IsFolder ? 4096 : node.Target?.Length ?? node.Data.Length).Number(1000).Number(1000).Number(node.Mode).Number(node.Time).Number(node.Time);
        void Set(Node node, In p)
        {
            uint has = p.Number();
            if ((has & 1) != 0) p.Long();
            if ((has & 2) != 0) { p.Number(); p.Number(); }
            if ((has & 4) != 0) node.Mode = node.Mode & 0xF000 | p.Number() & 0xFFF;
            if ((has & 8) != 0) { p.Number(); node.Time = p.Number(); }
        }
        bool MayChange(string path) => Find(Parent(path)) is { } folder && (folder.Mode & 0x80) != 0;

        byte[] Answer(byte kind, uint id, In p)
        {
            switch (kind)
            {
                case 3: // open
                {
                    string path = p.Text();
                    uint how = p.Number();
                    string? real = Follow(path);
                    var node = Find(path);
                    if (node == null && ((how & 8) == 0 || real == null || Find(Parent(real)) == null)) return Say(id, Missing);
                    if (node != null && (how & 32) != 0) return Say(id, Failure);
                    if (node?.IsFolder == true) return Say(id, Failure);
                    if (node != null && ((how & 1) != 0 && (node.Mode & 0x100) == 0 || (how & 2) != 0 && (node.Mode & 0x80) == 0) || node == null && !MayChange(real!)) return Say(id, Denied);
                    if (node == null) Set(Files[real!] = node = new Node(), p);
                    else if ((how & 16) != 0) node.Data.SetLength(0);
                    return NewHandle(id, new Handle { File = node, Writes = (how & 2) != 0 });
                }
                case 4: return Say(id, handles.TryRemove(p.Text(), out _) ? Ok : Failure);
                case 5: // read
                {
                    var file = handles[p.Text()].File!;
                    long at = p.Long();
                    int size = (int)Math.Min(p.Number(), MostRead);
                    if (at >= file.Data.Length) return Say(id, End);
                    size = (int)Math.Min(size, file.Data.Length - at);
                    _moved += size;
                    return new Out().Byte(103).Number(id).Block(file.Data.GetBuffer(), (int)at, size).ToArray();
                }
                case 6: // write
                {
                    var handle = handles[p.Text()];
                    long at = p.Long();
                    var data = p.Block();
                    if (at + data.Count > Room) return Say(id, Failure);
                    _moved += data.Count;
                    handle.File!.Data.Position = at;
                    handle.File.Data.Write(data.Array!, data.Offset, data.Count);
                    if (Clock is { } wrong) handle.File.Time = (uint)(DateTime.UtcNow + wrong - new DateTime(1970, 1, 1)).TotalSeconds;
                    return Say(id, Ok);
                }
                case 7: case 17: // about a link itself, or where it leads
                    return Find(p.Text(), kind == 17 || HidesLinks) is { } found ? Attributes(new Out().Byte(105).Number(id), found).ToArray() : Say(id, Missing);
                case 9:
                {
                    if (Find(p.Text()) is not { } node) return Say(id, Missing);
                    Set(node, p);
                    return Say(id, Ok);
                }
                case 11:
                {
                    string? real = Follow(p.Text());
                    if (real == null || !Files.TryGetValue(real, out var folder)) return Say(id, Missing);
                    if (!folder.IsFolder) return Say(id, Failure);
                    if ((folder.Mode & 0x100) == 0) return Say(id, Denied);
                    string start = real == "/" ? "/" : real + "/";
                    var names = new[] { ".", ".." }.Concat(Files.Keys.Where(k => k.Length > start.Length && k.StartsWith(start, StringComparison.Ordinal) && k.IndexOf('/', start.Length) < 0).Select(k => k.Substring(start.Length))).Concat(ExtraNames);
                    return NewHandle(id, new Handle { Names = new Queue<string>(names), Path = real });
                }
                case 12:
                {
                    var handle = handles[p.Text()];
                    var some = new List<string>();
                    while (some.Count < 100 && handle.Names!.Count > 0) some.Add(handle.Names.Dequeue());
                    if (some.Count == 0) return Say(id, End);
                    var o = new Out().Byte(104).Number(id).Number((uint)some.Count);
                    foreach (string name in some) Attributes(o.Text(name).Text("-rw-r--r-- " + name), Find(handle.Path.TrimEnd('/') + "/" + name, HidesLinks) ?? new Node());
                    return o.ToArray();
                }
                case 13: case 15: // file, folder
                {
                    string path = Follow(p.Text(), false) ?? "";
                    if (!Files.TryGetValue(path, out var node)) return Say(id, Missing);
                    if (!MayChange(path)) return Say(id, Denied);
                    if (node.IsFolder != (kind == 15) || node.IsFolder && Files.Keys.Any(k => k.StartsWith(path + "/", StringComparison.Ordinal))) return Say(id, Failure);
                    Files.Remove(path);
                    return Say(id, Ok);
                }
                case 14:
                {
                    string? path = Follow(p.Text());
                    if (path == null || Find(Parent(path)) == null) return Say(id, Missing);
                    if (Files.ContainsKey(path)) return Say(id, Failure);
                    if (!MayChange(path)) return Say(id, Denied);
                    Set(Files[path] = new Node { Mode = 0x4000 }, p);
                    return Say(id, Ok);
                }
                case 16: return Follow(p.Text()) is { } full && (Files.ContainsKey(full) || Files.ContainsKey(Parent(full))) ? Attributes(new Out().Byte(104).Number(id).Number(1).Text(full).Text(full), new Node()).ToArray() : Say(id, Missing);
                case 18: return Move(p.Text(), p.Text(), false);
                case 200:
                    string what = p.Text();
                    if (!Extensions.Contains(what)) return Say(id, Unsupported);
                    switch (what)
                    {
                        case "posix-rename@openssh.com": return Move(p.Text(), p.Text(), true);
                        case "limits@openssh.com": return new Out().Byte(201).Number(id).Long(256 << 10).Long(255 << 10).Long(255 << 10).Long(1000).ToArray();
                        case "statvfs@openssh.com": return new Out().Byte(201).Number(id).Long(4096).Long(4096).Long(1000).Long(600).Long(FreeBlocks).Long(1).Long(1).Long(1).Long(1).Long(0).Long(255).ToArray();
                        default:
                            var source = handles[p.Text()].File!;
                            p.Long(); p.Long();
                            source.Data.WriteTo(handles[p.Text()].File!.Data);
                            return Say(id, Ok);
                    }
                default: return Say(id, Unsupported);
            }

            byte[] Move(string from, string to, bool replaces)
            {
                string a = Follow(from, false) ?? "", b = Follow(to, false) ?? "";
                if (!Files.ContainsKey(a) || Find(Parent(b)) == null || b == "") return Say(id, Missing);
                if (!MayChange(a) || !MayChange(b)) return Say(id, Denied);
                if (Files.ContainsKey(b) && (!replaces || Files[b].IsFolder)) return Say(id, Failure);
                foreach (string key in Files.Keys.Where(k => k == a || k.StartsWith(a + "/", StringComparison.Ordinal)).ToList())
                {
                    Files[b + key.Substring(a.Length)] = Files[key];
                    Files.Remove(key);
                }
                return Say(id, Ok);
            }
        }
    }

    private static In? Read(Stream from)
    {
        byte[]? Take(int size)
        {
            var bytes = new byte[size];
            for (int at = 0, n; at < size; at += n) if ((n = from.Read(bytes, at, size - at)) <= 0) return null;
            return bytes;
        }
        return Take(4) is { } head && Take((int)new In(head).Number()) is { } body ? new In(body) : null;
    }

    // ── Bytes ──

    internal sealed class Out
    {
        private readonly MemoryStream _to = new();
        public Out Byte(byte b) { _to.WriteByte(b); return this; }
        public Out Raw(byte[] bytes) { _to.Write(bytes, 0, bytes.Length); return this; }
        public Out Number(uint n) => Raw(new[] { (byte)(n >> 24), (byte)(n >> 16), (byte)(n >> 8), (byte)n });
        public Out Long(long n) => Number((uint)(n >> 32)).Number((uint)n);
        public Out Block(byte[] bytes, int at = 0, int size = -1) { Number((uint)(size < 0 ? size = bytes.Length : size)); _to.Write(bytes, at, size); return this; }
        public Out Text(string raw) => Block(Encoding.GetEncoding(28591).GetBytes(raw));
        public byte[] ToArray() => _to.ToArray();
    }

    internal sealed class In
    {
        private readonly byte[] _from;
        private int _at;
        public In(byte[] from) => _from = from;
        public byte Byte() => _from[_at++];
        public uint Number() => (uint)(Byte() << 24 | Byte() << 16 | Byte() << 8 | Byte());
        public long Long() => (long)Number() << 32 | Number();
        public ArraySegment<byte> Block() { int size = (int)Number(); _at += size; return new ArraySegment<byte>(_from, _at - size, size); }
        public string Text() => Bytes(Block().ToArray());
    }
}
