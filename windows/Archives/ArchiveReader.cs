using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using MarGibFiles.Services;

namespace MarGibFiles.Archives;

/// <summary>What the archive says about one entry.</summary>
internal sealed class ArchiveHeader
{
    public int Number;
    public byte Kind;
    public bool IsEncrypted;

    /// <summary>Below zero when the archive does not tell it.</summary>
    public long Size = -1;
    public DateTime? Time;
    public uint? Crc;
    public byte[] Name = Array.Empty<byte>(), Link = Array.Empty<byte>();
}

/// <summary>
/// The other side of the program that reads archives. It is a process of its own, because damaged and harmful archives are
/// common: it can be ended at any time, and has no way to write a file. Its protocol is in shared/archives/README.md.
/// </summary>
internal sealed class ArchiveReader : IDisposable
{
    /// <summary>The program tells about its progress all the time, so silence means that something harmful keeps it busy.</summary>
    private const int Silence = 30_000;

    /// <summary>No message is larger, and a wrong length must not take all memory.</summary>
    private const int Largest = 1 << 24;
    private const long MostMemory = 1L << 30;

    /// <summary>All that the program is told about this computer.</summary>
    internal static Dictionary<string, string> Surroundings => new() { ["SystemRoot"] = Environment.GetFolderPath(Environment.SpecialFolder.Windows) };

    private readonly ChildProcess _child;
    private readonly Stream _out;
    private readonly System.Threading.Timer _silence;
    private volatile bool _wasSilent;
    private readonly CancellationToken _cancel;
    private readonly CancellationTokenRegistration _onCancel;
    private readonly byte[] _head = new byte[5];

    // ── The last message ──

    /// <summary>A about, E entry, D data, Z end of an entry, P progress, Q the end of all.</summary>
    public char Kind { get; private set; }
    public byte[] Body { get; private set; } = new byte[1 << 18];
    public int Size { get; private set; }
    public ArchiveHeader Header { get; private set; } = new();

    /// <summary>With the end of an entry: its number, and what was wrong with it.</summary>
    public int Number { get; private set; }
    public ArchiveException? Failure { get; private set; }
    public (long Done, long All) Progress { get; private set; }

    /// <summary>The program ended all at once. When nothing in the archive was the reason, a second try goes well.</summary>
    public bool WasCut { get; private set; }
    public (bool IsPartMissing, string Format, string Filter) About { get; private set; } = (false, "", "");

    /// <summary>A book has messages of its own, and Books/BookReader.cs understands them.</summary>
    private readonly bool _isBook;

    /// <param name="command">"list", "read" or "test"; for books "cover" or "book".</param>
    /// <param name="numbers">The entries to read, growing; null for all.</param>
    public ArchiveReader(string command, IEnumerable<string> parts, string? password, IEnumerable<int>? numbers, CancellationToken cancel)
    {
        cancel.ThrowIfCancellationRequested();
        _isBook = command is "cover" or "book";
        using (var program = ArchiveEngine.Open())
        try
        {
            _child = ChildProcess.Open(program.Name, command, Environment.SystemDirectory, Surroundings, answers: true, MostMemory);
        }
        // For example when a virus scanner holds it
        catch (Win32Exception ex) { throw new ArchiveException(ArchiveTrouble.NoReader, ex.Message); }
        (_out, _cancel) = (new BufferedStream(_child.Output!, 1 << 16), cancel);
        _silence = new System.Threading.Timer(_ => { _wasSilent = true; _child.Stop(); });
        _onCancel = cancel.Register(_child.Stop);
        try
        {
            foreach (string part in parts) Send('F', Encoding.UTF8.GetBytes(part));
            if (password != null) Send('P', Encoding.UTF8.GetBytes(password));
            if (numbers != null) Send('N', numbers.SelectMany(BitConverter.GetBytes).ToArray());
            Send('G', Array.Empty<byte>());
            _child.Input.Flush();
        }
        catch (IOException) { } // it ended early, and its answer says why
    }

    private void Send(char kind, byte[] body)
    {
        _child.Input.WriteByte((byte)kind);
        _child.Input.Write(BitConverter.GetBytes(body.Length), 0, 4);
        _child.Input.Write(body, 0, body.Length);
    }

    private static ArchiveException Damaged() => new(ArchiveTrouble.Damaged);

    /// <summary>Waits for the next message. An error that ends the work is thrown.</summary>
    public char Next()
    {
        _cancel.ThrowIfCancellationRequested();
        _silence.Change(Silence, Timeout.Infinite);
        try
        {
            Fill(_head, 5);
            int size = BitConverter.ToInt32(_head, 1);
            if (size is < 0 or > Largest) throw Damaged();
            if (Body.Length < size) Body = new byte[size];
            Fill(Body, Size = size);
        }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException)
        {
            // It was ended for its silence, or something in the archive broke it
            _cancel.ThrowIfCancellationRequested();
            WasCut = !_wasSilent;
            throw Damaged();
        }
        finally { _silence.Change(Timeout.Infinite, Timeout.Infinite); }
        Kind = (char)_head[0];
        if (_isBook) return Kind;
        try { Understand(); }
        catch (ArgumentException) { throw Damaged(); }
        return Kind;
    }

    private void Fill(byte[] to, int size)
    {
        for (int at = 0, read; at < size; at += read)
            if ((read = _out.Read(to, at, size - at)) == 0) throw new EndOfStreamException();
    }

    private void Understand()
    {
        string Text(int at) => Encoding.UTF8.GetString(Body, at, Size - at);
        void Has(int size) { if (Size < size) throw Damaged(); }
        switch (Kind)
        {
            case 'D': case 'Q': break;
            case 'E': Has(40); Header = ReadHeader(); break;
            case 'Z': Has(5); (Number, Failure) = (BitConverter.ToInt32(Body, 0), Trouble(Body[4], Text(5))); break;
            case 'P': Has(16); Progress = (BitConverter.ToInt64(Body, 0), BitConverter.ToInt64(Body, 8)); break;
            case 'A':
                Has(1);
                var names = Text(1).Split('\0');
                About = ((Body[0] & 1) != 0, names[0], names.Length > 1 ? names[1] : "");
                break;
            case 'X': Has(1); throw Trouble(Body[0], Text(1)) ?? Damaged();
            default: throw Damaged();
        }
    }

    private static ArchiveException? Trouble(byte code, string detail)
    {
        if (code == 0) return null;
        var trouble = code <= (byte)ArchiveTrouble.TooMany ? (ArchiveTrouble)code : ArchiveTrouble.Damaged;
        // The name of the method helps to find another program for it
        int at = detail.LastIndexOfAny(new[] { '(', ':' });
        return new ArchiveException(trouble, trouble == ArchiveTrouble.Unsupported && at >= 0 && detail.Contains("method") ? detail.Substring(at + 1).Trim(' ', ')') : "");
    }

    private ArchiveHeader ReadHeader()
    {
        bool Has(int flag) => (Body[5] & flag) != 0;
        byte[] Bytes(int at, int size)
        {
            if (size < 0 || at + (long)size > Size) throw Damaged();
            var bytes = new byte[size];
            Buffer.BlockCopy(Body, at, bytes, 0, size);
            return bytes;
        }
        int name = BitConverter.ToInt32(Body, 32);
        var header = new ArchiveHeader
        {
            Number = BitConverter.ToInt32(Body, 0), Kind = Body[4], IsEncrypted = Has(1), Crc = Has(8) ? BitConverter.ToUInt32(Body, 28) : null, Name = Bytes(40, name),
            Link = Bytes(40 + name, BitConverter.ToInt32(Body, 36))
        };
        if (Has(2)) header.Size = BitConverter.ToInt64(Body, 8);
        // Only what Windows can keep as a date
        if (Has(4) && BitConverter.ToInt64(Body, 16) is > -11_644_473_600 and < 253_402_214_400 and var seconds) header.Time = DateTimeOffset.FromUnixTimeSeconds(seconds).LocalDateTime;
        if (Has(2) && header.Size < 0) throw Damaged();
        return header;
    }

    public void Dispose()
    {
        _onCancel.Dispose();
        _silence.Dispose();
        _child.Stop();
        _child.Result(); // the archive is free again only after the end
        _child.Dispose();
    }
}
