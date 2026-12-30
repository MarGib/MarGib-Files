using System.Globalization;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;

namespace MarGibFiles.Servers;

/// <summary>
/// The files of an old server that knows SSH and nothing newer than SCP: plain commands of its shell over one connection.
/// Every answer ends with a random mark, so neither a greeting nor the contents of a file can be taken for the end.
/// </summary>
public sealed class ShellFiles : IWebsiteFiles
{
    private const int Piece = 16 << 10, CheckedAfter = 1 << 20;
    /// <summary>How long the first answer may take, in milliseconds.</summary>
    public static int Patience = 15_000;

    private static readonly Encoding Bytes = Encoding.GetEncoding(28591); // one letter for each byte

    private readonly Stream _in, _out;
    private readonly IDisposable _carrier;
    private readonly object _line = new();
    private readonly string _mark = Guid.NewGuid().ToString("N"), _style = "";
    private byte[] _rest = Array.Empty<byte>();
    private volatile bool _isLost;

    /// <exception cref="IOException">The other side is no shell.</exception>
    public ShellFiles(Stream from, Stream to, IDisposable carrier)
    {
        (_in, _out, _carrier) = (from, to, carrier);
        Send("LC_ALL=C; TZ=UTC0; export LC_ALL TZ; e=0\n");
        try
        {
            using var stop = new CancellationTokenSource(Patience);
            if (Run("pwd", stop.Token).Code != 0) throw new ServerException(ServerTrouble.NoSftp);
        }
        catch (OperationCanceledException) { throw new ServerException(ServerTrouble.NoSftp); }
        // Seconds from the programs of GNU, or a full time from BusyBox; elsewhere there are only minutes
        foreach (string style in new[] { "--time-style=+%s ", "--full-time " })
            if (Run($"ls -land {style}/") is { Code: 0 } shown && Parse(shown.Said.TrimEnd('\n')) is { } top && top.Exact > DateTime.MinValue) { _style = style; break; }
    }

    public bool IsAlive => !_isLost;

    public void Dispose()
    {
        _isLost = true;
        _carrier.Dispose();
    }

    // ── Commands ──

    private void Send(string script)
    {
        byte[] bytes = Bytes.GetBytes(script);
        try
        {
            _out.Write(bytes, 0, bytes.Length);
            _out.Flush();
        }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException) { throw Lost(ex); }
    }

    private ServerException Lost(Exception? why = null)
    {
        Dispose();
        return new ServerException(ServerTrouble.Lost, "", why);
    }

    /// <summary>A path as the shell takes it, whatever letters it has.</summary>
    private static string Quote(string path) => "'" + Bytes.GetString(ServerText.Encode(path)).Replace("'", "'\\''") + "'";

    /// <param name="got">Gets the output instead of the answer, and the output has no words of errors then.</param>
    private (int Code, string Said) Run(string command, CancellationToken cancel = default, Action<byte[], int, int>? got = null)
    {
        cancel.ThrowIfCancellationRequested();
        lock (_line)
        {
            if (_isLost) throw new ServerException(ServerTrouble.Lost);
            // What is on its way cannot be called back, so stopping ends the connection
            using var stop = cancel.Register(Dispose);
            try
            {
                Send($"( {command}\n) </dev/null {(got == null ? "2>&1" : "2>/dev/null")}; printf '\\n%s %s\\n' {_mark} $?\n");
                var said = got == null ? new MemoryStream() : null;
                int code = Take(got ?? ((b, at, size) => said!.Write(b, at, size)));
                return (code, said == null ? "" : Bytes.GetString(said.ToArray()));
            }
            catch (ServerException) when (cancel.IsCancellationRequested) { throw new OperationCanceledException(cancel); }
        }
    }

    /// <summary>Reads up to the mark.</summary>
    private int Take(Action<byte[], int, int> got)
    {
        byte[] mark = Bytes.GetBytes("\n" + _mark + " "), buffer = new byte[Math.Max(64 << 10, _rest.Length)];
        int size = _rest.Length;
        _rest.CopyTo(buffer, 0);
        for (int looked = 0; ;)
        {
            int at = Find(buffer, looked, size, mark), end = at < 0 ? -1 : Array.IndexOf(buffer, (byte)'\n', at + mark.Length, size - at - mark.Length);
            if (end >= 0)
            {
                if (at > 0) got(buffer, 0, at);
                _rest = buffer.Skip(end + 1).Take(size - end - 1).ToArray();
                return int.Parse(Bytes.GetString(buffer, at + mark.Length, end - at - mark.Length), CultureInfo.InvariantCulture);
            }
            // All that cannot be a part of the mark goes on
            int sure = at >= 0 ? at : Math.Max(0, size - mark.Length + 1);
            if (sure > 0)
            {
                got(buffer, 0, sure);
                Buffer.BlockCopy(buffer, sure, buffer, 0, size -= sure);
            }
            int more;
            try { more = _in.Read(buffer, size, buffer.Length - size); }
            catch (Exception ex) when (ex is IOException or ObjectDisposedException) { throw Lost(ex); }
            if (more <= 0) throw Lost();
            size += more;
        }
    }

    private static int Find(byte[] where, int from, int size, byte[] what)
    {
        for (int i = from; (i = Array.IndexOf(where, what[0], i, size - i)) >= 0 && i <= size - what.Length; i++)
        {
            int n = 1;
            while (n < what.Length && where[i + n] == what[n]) n++;
            if (n == what.Length) return i;
        }
        return -1;
    }

    private string Do(string command, CancellationToken cancel = default)
    {
        var (code, said) = Run(command, cancel);
        return code == 0 ? said : throw Trouble(said);
    }

    private static ServerException Trouble(string said)
    {
        bool Has(string words) => said.IndexOf(words, StringComparison.OrdinalIgnoreCase) >= 0;
        var trouble = Has("not empty") ? ServerTrouble.NotEmpty : Has("File exists") ? ServerTrouble.Taken : Has("No such file") || Has("nonexistent") ? ServerTrouble.Missing
            : Has("ermission denied") || Has("not permitted") || Has("Read-only") ? ServerTrouble.Denied : Has("not found") ? ServerTrouble.Unsupported : ServerTrouble.Failed;
        return new ServerException(trouble, ServerText.Decode(Bytes.GetBytes(said), 0, said.Length).Trim());
    }

    private static string Exists(string path) => $"{{ [ -e {Quote(path)} ] || [ -L {Quote(path)} ]; }}";

    // ── Lists ──

    private static readonly Regex Line = new(@"^([-dlbcps])([-r][-w][-xsS][-r][-w][-xsS][-r][-w][-xtT])\S?\s+\d+\s+\S+\s+\S+\s+(\d+)(?:,\s*\d+)?\s+" +
        @"(?:(-?\d{5,})|(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)(?:\.\d+)?(?: [-+]\d{4})?|([A-Z][a-z]{2} +\d{1,2}) +(\d{1,2}:\d\d|\d{4})) (.+)$", RegexOptions.CultureInvariant | RegexOptions.Singleline);

    private static ServerEntry? Parse(string line)
    {
        var m = Line.Match(line);
        if (!m.Success) return null;
        char kind = m.Groups[1].Value[0];
        string letters = m.Groups[2].Value, name = m.Groups[8].Value;
        int rights = 0;
        for (int i = 0; i < 9; i++) if (letters[i] is not ('-' or 'S' or 'T')) rights |= 1 << (8 - i);
        if (letters[2] is 's' or 'S') rights |= 0x800;
        if (letters[5] is 's' or 'S') rights |= 0x400;
        if (letters[8] is 't' or 'T') rights |= 0x200;
        if (kind == 'l' && name.IndexOf(" -> ", StringComparison.Ordinal) is > 0 and var arrow) name = name.Substring(0, arrow);
        var entry = new ServerEntry
        {
            Name = ServerText.Decode(Bytes.GetBytes(name), 0, name.Length), Size = long.Parse(m.Groups[3].Value, CultureInfo.InvariantCulture), Rights = rights, IsFolder = kind == 'd',
            IsLink = kind is not ('d' or '-'), IsBroken = kind is not ('d' or '-' or 'l') // a device is nothing to read
        };
        const DateTimeStyles Utc = DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal | DateTimeStyles.AllowWhiteSpaces;
        if (m.Groups[4].Success)
        {
            long seconds = long.Parse(m.Groups[4].Value, CultureInfo.InvariantCulture);
            if (seconds is > -60_000_000_000 and < 250_000_000_000) entry.Exact = DateTimeOffset.FromUnixTimeSeconds(seconds).UtcDateTime;
        }
        else if (m.Groups[5].Success) { if (DateTime.TryParse(m.Groups[5].Value, CultureInfo.InvariantCulture, Utc, out var exact)) entry.Exact = exact; }
        else
        {
            // Without a year it is one of the last months
            bool hasYear = m.Groups[7].Value.IndexOf(':') < 0;
            string text = m.Groups[6].Value + " " + (hasYear ? m.Groups[7].Value : DateTime.UtcNow.Year + " " + m.Groups[7].Value);
            if (!DateTime.TryParse(text, CultureInfo.InvariantCulture, Utc, out var time) && !DateTime.TryParse(m.Groups[6].Value + " " + (DateTime.UtcNow.Year - 1) + " " + m.Groups[7].Value, CultureInfo.InvariantCulture, Utc, out time)) return entry;
            if (!hasYear && time > DateTime.UtcNow.AddDays(1)) time = time.AddYears(-1);
            entry.Modified = time.ToLocalTime();
            return entry;
        }
        if (entry.Exact > DateTime.MinValue) entry.Modified = entry.Exact.ToLocalTime();
        return entry;
    }

    public List<ServerEntry> List(string folder, CancellationToken cancel = default)
    {
        string inside = folder.TrimEnd('/') + "/.";
        var (code, said) = Run($"ls -lan {_style}{Quote(inside)}", cancel);
        var all = said.Split('\n').Select(Parse).Where(e => e != null).Select(e => e!).ToList();
        if (code != 0 && all.Count == 0) throw Trouble(said);
        all.RemoveAll(e => e.Name is "." or ".." or "" || e.Name.IndexOf('/') >= 0);
        if (!all.Exists(e => e is { IsLink: true, IsBroken: false })) return all;

        // Where links lead
        var kinds = Run($"cd {Quote(inside)} && for f in * .*; do if [ -L \"$f\" ]; then if [ -d \"$f\" ]; then printf 'd%s\\n' \"$f\"; elif [ ! -e \"$f\" ]; then printf 'b%s\\n' \"$f\"; fi; fi; done", cancel).Said
            .Split('\n').Where(l => l.Length > 1).ToLookup(l => ServerText.Decode(Bytes.GetBytes(l), 1, l.Length - 1), l => l[0]);
        foreach (var link in all.Where(e => e.IsLink)) (link.IsFolder, link.IsBroken) = (kinds[link.Name].Contains('d'), link.IsBroken || kinds[link.Name].Contains('b'));
        return all;
    }

    public ServerEntry? Look(string path, CancellationToken cancel = default)
    {
        var (code, said) = Run($"if {Exists(path)}; then ls -land {_style}{Quote(path)}; else (exit 9); fi", cancel);
        if (code == 9) return null;
        if (code != 0) throw Trouble(said);
        // The name may have more than one line
        var entry = Parse(said.TrimEnd('\n')) ?? throw new ServerException(ServerTrouble.Failed, said.Trim());
        entry.Name = path.Substring(path.LastIndexOf('/') + 1);
        return entry;
    }

    public List<ServerEntry> ListExactly(string folder, CancellationToken cancel = default) => List(folder, cancel);
    public ServerEntry? LookExactly(string path, CancellationToken cancel = default) => Look(path, cancel);

    public long SizeOf(string path) => Run($"ls -landL {_style}{Quote(path)}") is { Code: 0 } shown && Parse(shown.Said.TrimEnd('\n')) is { IsFolder: false } entry ? entry.Size : -1;

    public string FullPath(string path, CancellationToken cancel = default)
    {
        string said = Do(path.Length == 0 ? "pwd -P" : $"cd {Quote(path)} && pwd -P", cancel);
        if (said.EndsWith("\n", StringComparison.Ordinal)) said = said.Substring(0, said.Length - 1);
        return ServerText.Decode(Bytes.GetBytes(said), 0, said.Length);
    }

    public string PlaceOf(string folder, CancellationToken cancel = default) => FullPath(folder, cancel);

    public string RealPath(string path, CancellationToken cancel = default)
    {
        for (int links = 0; links < 20; links++)
        {
            if (Run($"[ -d {Quote(path)} ]", cancel).Code == 0) return FullPath(path, cancel);
            int slash = path.LastIndexOf('/');
            string folder = FullPath(slash <= 0 ? "/" : path.Substring(0, slash), cancel).TrimEnd('/') + "/";
            path = folder + path.Substring(slash + 1);
            var (code, said) = Run($"[ -L {Quote(path)} ] && ls -ld {Quote(path)}", cancel);
            if (code != 0) return path;
            string arrow = Bytes.GetString(ServerText.Encode(path)) + " -> ";
            int at = said.IndexOf(arrow, StringComparison.Ordinal);
            if (at < 0) return path;
            said = said.Substring(at + arrow.Length).TrimEnd('\n');
            string target = ServerText.Decode(Bytes.GetBytes(said), 0, said.Length);
            path = target.StartsWith("/", StringComparison.Ordinal) ? target : folder + target;
        }
        throw new ServerException(ServerTrouble.Missing);
    }

    // ── Changes ──

    public void NewFolder(string path) => Do($"mkdir {Quote(path)} && chmod 755 {Quote(path)}");

    public void Rename(string from, string to) => Do($"if {Exists(to)}; then echo 'File exists'; exit 1; fi; mv {Quote(from)} {Quote(to)}");

    public void DeleteFile(string path) => Do($"if {Exists(path)}; then rm -f {Quote(path)}; else echo 'No such file'; exit 1; fi");

    public void DeleteFolder(string path) => Do($"rmdir {Quote(path)}");

    /// <summary>Into a folder the file would go inside, and that is no replacing.</summary>
    public bool Replace(string from, string to)
    {
        Do($"if [ -d {Quote(to)} ]; then echo 'File exists'; exit 1; fi; mv -f {Quote(from)} {Quote(to)}");
        return true;
    }

    public bool SetAbout(string path, int rights, DateTime modified)
    {
        bool isSet = rights < 0 || Run($"chmod {Convert.ToString(rights, 8)} {Quote(path)}").Code == 0;
        if (modified > DateTime.MinValue) Run($"touch -t {modified.ToUniversalTime().ToString("yyyyMMddHHmm.ss", CultureInfo.InvariantCulture)} {Quote(path)}");
        return isSet;
    }

    public bool SetRights(string path, int rights) => SetAbout(path, rights, DateTime.MinValue);
    public bool CopyInside(string from, string to, CancellationToken cancel) => false;
    public long FreeSpace(string folder) => -1;

    // ── Contents ──

    public void Read(string path, long from, long size, Stream to, Action<int> got, CancellationToken cancel)
    {
        Do($"[ -r {Quote(path)} ] || cat {Quote(path)}", cancel); // says why not
        Exception? trouble = null;
        var (code, _) = Run(from == 0 ? $"cat {Quote(path)}" : $"tail -c +{from + 1} {Quote(path)}", cancel, (bytes, at, count) =>
        {
            if (trouble != null) return;
            try
            {
                to.Write(bytes, at, count);
                got(count);
            }
            catch (Exception ex)
            {
                // The rest is still on its way, and when it is long the connection is not worth it
                trouble = ex;
                if (size - from > CheckedAfter) Dispose();
            }
        });
        if (trouble != null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(trouble).Throw();
        if (code != 0) throw new ServerException(ServerTrouble.Failed);
    }

    public void Write(string path, Stream from, long at, Action<int> sent, CancellationToken cancel)
    {
        if (at == 0) Do($"umask 077; set -C; : > {Quote(path)}", cancel);
        else if (SizeOf(path) != at) throw new ServerException(ServerTrouble.Failed);
        Append(path, from, sent, cancel);
    }

    public void WriteOver(string path, Stream from, Action<int> sent, CancellationToken cancel)
    {
        Do($": > {Quote(path)}", cancel);
        Append(path, from, sent, cancel);
    }

    /// <summary>
    /// The contents go as text of the commands themselves: every shell knows printf, and how much a program would take
    /// from the same connection cannot be told on old systems.
    /// </summary>
    private void Append(string path, Stream from, Action<int> sent, CancellationToken cancel)
    {
        string to = Quote(path);
        var piece = new byte[Piece];
        var text = new StringBuilder(Piece * 2);
        lock (_line)
        {
            Send("e=0\n");
            long since = 0;
            for (int size; (size = from.Read(piece, 0, piece.Length)) > 0;)
            {
                cancel.ThrowIfCancellationRequested();
                text.Clear().Append("[ $e = 0 ] && { printf '");
                for (int i = 0; i < size; i++)
                    if (piece[i] is >= 32 and < 127 and not ((byte)'\'' or (byte)'\\' or (byte)'%')) text.Append((char)piece[i]);
                    else text.Append('\\').Append((char)('0' + (piece[i] >> 6))).Append((char)('0' + (piece[i] >> 3 & 7))).Append((char)('0' + (piece[i] & 7)));
                Send(text.Append("' >> ").Append(to).Append("; } 2>/dev/null || e=1\n").ToString());
                sent(size);
                if ((since += size) >= CheckedAfter) { Check(); since = 0; }
            }
            Check();
        }

        void Check()
        {
            if (Run("[ $e = 0 ]", cancel).Code == 0) return;
            Do($": >> {to}", cancel); // says why, if it still can
            throw new ServerException(ServerTrouble.Failed);
        }
    }
}
