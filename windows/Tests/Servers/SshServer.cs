using System.Net;
using System.Net.Sockets;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;
using Out = MarGibFiles.Tests.SftpServer.Out;
using In = MarGibFiles.Tests.SftpServer.In;

namespace MarGibFiles.Tests;

/// <summary>A server for SSH on this computer only, just enough for the ssh of Windows to bring files through it. Never meant for anything else.</summary>
internal sealed class SshServer : IDisposable
{
    private readonly TcpListener _listener;
    private readonly RSACng _key = new(2048);
    private readonly List<TcpClient> _clients = new();

    public readonly SftpServer Files = new();
    public string Password = "zażółć gęślą";
    public bool HasSftp = true, AsksForCode, TakesKeys;

    /// <summary>Gives commands of a real shell to those who log in.</summary>
    public Func<System.Diagnostics.Process>? Shell;

    /// <summary>What the client tried, one word for each time.</summary>
    public readonly List<string> Tries = new();
    public int Port => ((IPEndPoint)_listener.LocalEndpoint).Port;
    public int Connections { get { lock (_clients) return _clients.Count(c => c.Connected); } }

    public SshServer(int port = 0)
    {
        _listener = new TcpListener(IPAddress.Loopback, port);
        _listener.Start();
        new Thread(() =>
        {
            try
            {
                while (true)
                {
                    var client = _listener.AcceptTcpClient();
                    client.NoDelay = true;
                    lock (_clients) _clients.Add(client);
                    new Thread(() =>
                    {
                        try { new Session(this, client.GetStream()).Run(); }
                        catch (Exception ex) when (ex is IOException or ObjectDisposedException or SocketException) { }
                        catch (Exception ex) { Console.WriteLine("the server: " + ex); }
                        client.Close();
                    }) { IsBackground = true }.Start();
                }
            }
            catch (Exception ex) when (ex is SocketException or ObjectDisposedException) { }
        }) { IsBackground = true }.Start();
    }

    public void Break() { lock (_clients) { foreach (var c in _clients) c.Close(); _clients.Clear(); } }
    public void Dispose() { _listener.Stop(); Break(); _key.Dispose(); }

    private byte[] KeyBlob { get { var k = _key.ExportParameters(false); return new Out().Text("ssh-rsa").Block(Positive(k.Exponent)).Block(Positive(k.Modulus)).ToArray(); } }
    public string Fingerprint { get { using var sha = SHA256.Create(); return "SHA256:" + Convert.ToBase64String(sha.ComputeHash(KeyBlob)).TrimEnd('='); } }

    private static byte[] Positive(byte[] number)
    {
        number = number.SkipWhile(b => b == 0).ToArray();
        return number.Length == 0 || number[0] >= 128 ? new byte[] { 0 }.Concat(number).ToArray() : number;
    }

    private static BigInteger Big(byte[] number) => new(number.Reverse().Concat(new byte[] { 0 }).ToArray());
    private static byte[] Small(BigInteger number) => Positive(number.ToByteArray().Reverse().ToArray());

    // The group 14 of RFC 3526
    private static readonly BigInteger P = BigInteger.Parse("0FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3BE39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA051015728E5A8AACAA68FFFFFFFFFFFFFFFF", System.Globalization.NumberStyles.HexNumber);

    private sealed class Cipher
    {
        private readonly ICryptoTransform _aes;
        private readonly byte[] _counter;
        private byte[] _stream = new byte[0];
        private int _at;

        public Cipher(byte[] key, byte[] start)
        {
            var aes = new AesCng { Mode = CipherMode.ECB, Padding = PaddingMode.None, Key = key };
            _aes = aes.CreateEncryptor();
            _counter = start.Take(16).ToArray();
        }

        public void Mix(byte[] bytes, int from, int size)
        {
            for (int i = from; i < from + size; i++)
            {
                if (_at == _stream.Length)
                {
                    var blocks = new byte[1 << 14];
                    for (int b = 0; b < blocks.Length; b += 16)
                    {
                        Buffer.BlockCopy(_counter, 0, blocks, b, 16);
                        for (int j = 15; j >= 0 && ++_counter[j] == 0; j--) { }
                    }
                    if (_stream.Length == 0) _stream = new byte[blocks.Length];
                    _aes.TransformBlock(blocks, 0, blocks.Length, _stream, 0);
                    _at = 0;
                }
                bytes[i] ^= _stream[_at++];
            }
        }
    }

    private sealed class Session
    {
        private readonly SshServer _server;
        private readonly Stream _net;
        private readonly object _sending = new();
        private Cipher? _reads, _writes;
        private HMACSHA256? _readSign, _writeSign;
        private uint _readCount, _writeCount;
        private readonly SemaphoreSlim _windowGrew = new(0);
        private long _window;

        public Session(SshServer server, Stream net) => (_server, _net) = (server, net);

        private void Fill(byte[] bytes, int at, int size) { for (int n; size > 0; at += n, size -= n) if ((n = _net.Read(bytes, at, size)) <= 0) throw new IOException("closed"); }

        private byte[] Get()
        {
            while (true)
            {
                var head = new byte[16];
                Fill(head, 0, 16);
                _reads?.Mix(head, 0, 16);
                int length = (int)new In(head).Number();
                var all = new byte[length + 8]; // with the number of the packet in front, as it is signed
                new Out().Number(_readCount++).Raw(head).ToArray().CopyTo(all, 0);
                Fill(all, 20, length - 12);
                _reads?.Mix(all, 20, length - 12);
                if (_readSign != null)
                {
                    var sign = new byte[32];
                    Fill(sign, 0, 32);
                    if (!sign.SequenceEqual(_readSign.ComputeHash(all))) throw new IOException("signature");
                }
                var content = new byte[length - 1 - all[8]];
                Buffer.BlockCopy(all, 9, content, 0, content.Length);
                if (content[0] is 2 or 3 or 4 or 7) continue;
                if (content[0] == 20 && _reads != null) throw new Exception("new keys are not known here");
                return content;
            }
        }

        private void Put(byte[] content)
        {
            lock (_sending)
            {
                int pad = 16 - (content.Length + 5) % 16;
                if (pad < 4) pad += 16;
                var all = new Out().Number(_writeCount++).Number((uint)(content.Length + 1 + pad)).Byte((byte)pad).Raw(content).Raw(new byte[pad]).ToArray();
                var sign = _writeSign?.ComputeHash(all);
                _writes?.Mix(all, 4, all.Length - 4);
                _net.Write(all, 4, all.Length - 4);
                if (sign != null) _net.Write(sign, 0, 32);
            }
        }

        public void Run()
        {
            const string me = "SSH-2.0-MarGibTest";
            var hello = Encoding.ASCII.GetBytes(me + "\r\n");
            _net.Write(hello, 0, hello.Length);
            string you = "";
            for (var one = new byte[1]; ;) { Fill(one, 0, 1); if (one[0] == 10) break; if (one[0] != 13) you += (char)one[0]; }

            var o = new Out().Byte(20).Raw(new byte[16]);
            foreach (string s in new[] { "diffie-hellman-group14-sha256", "rsa-sha2-256", "aes128-ctr", "aes128-ctr", "hmac-sha2-256", "hmac-sha2-256", "none", "none", "", "" }) o.Text(s);
            byte[] mine = o.Byte(0).Number(0).ToArray();
            Put(mine);
            byte[] yours = Get();
            var p = new In(Get());
            p.Byte();
            byte[] e = p.Block().ToArray();
            var random = new byte[48];
            using (var source = RandomNumberGenerator.Create()) source.GetBytes(random);
            var secret = Big(random);
            byte[] f = Small(BigInteger.ModPow(2, secret, P)), k = Small(BigInteger.ModPow(Big(e), secret, P));
            using var sha = SHA256.Create();
            byte[] key = _server.KeyBlob;
            byte[] h = sha.ComputeHash(new Out().Text(you).Text(me).Block(yours).Block(mine).Block(key).Block(e).Block(f).Block(k).ToArray());
            byte[] sign;
            lock (_server._key) sign = _server._key.SignData(h, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
            Put(new Out().Byte(31).Block(key).Block(f).Block(new Out().Text("rsa-sha2-256").Block(sign).ToArray()).ToArray());
            Put(new byte[] { 21 });
            byte[] Key(char c) => sha.ComputeHash(new Out().Block(k).Raw(h).Byte((byte)c).Raw(h).ToArray());
            (_writes, _writeSign) = (new Cipher(Key('D').Take(16).ToArray(), Key('B')), new HMACSHA256(Key('F')));
            Get();
            (_reads, _readSign) = (new Cipher(Key('C').Take(16).ToArray(), Key('A')), new HMACSHA256(Key('E')));

            Get();
            Put(new Out().Byte(6).Text("ssh-userauth").ToArray());
            LogIn();
            Channel();
        }

        private void LogIn()
        {
            string methods = _server.AsksForCode ? "keyboard-interactive" : "publickey,password";
            while (true)
            {
                var p = new In(Get());
                if (p.Byte() != 50) throw new IOException("not a login");
                p.Text();
                p.Text();
                string method = p.Text();
                bool isGood = false;
                if (method == "password")
                {
                    p.Byte();
                    isGood = p.Text() == SftpServer.Raw(_server.Password);
                }
                else if (method == "keyboard-interactive")
                {
                    Put(new Out().Byte(60).Text("").Text("").Text("").Number(1).Text("Verification code: ").Byte(1).ToArray());
                    p = new In(Get());
                    p.Byte();
                    p.Number();
                    isGood = p.Text() == "123456";
                }
                else if (method == "publickey" && _server.TakesKeys)
                {
                    isGood = p.Byte() != 0; // any key will do, and its signature is not looked at
                    if (!isGood) { Put(new Out().Byte(60).Text(p.Text()).Block(p.Block().ToArray()).ToArray()); continue; }
                }
                lock (_server.Tries) _server.Tries.Add(method + (method == "none" ? "" : isGood ? " good" : " bad"));
                if (isGood) { Put(new byte[] { 52 }); return; }
                Put(new Out().Byte(51).Text(methods).Byte(0).ToArray());
            }
        }

        private void Channel()
        {
            uint channel = 0;
            long owed = 0;
            var input = new Pipe();
            System.Diagnostics.Process? shell = null;
            try
            {
                while (true)
                {
                    var p = new In(Get());
                    switch (p.Byte())
                    {
                        case 90:
                            p.Text();
                            channel = p.Number();
                            _window = p.Number();
                            Put(new Out().Byte(91).Number(channel).Number(0).Number(1 << 21).Number(32768).ToArray());
                            break;
                        case 98:
                            p.Number();
                            bool isSftp = p.Text() == "subsystem", isAsked = p.Byte() != 0, isGood = !isSftp || _server.HasSftp;
                            if (isAsked) Put(new Out().Byte((byte)(isGood ? 99 : 100)).Number(channel).ToArray());
                            if (!isSftp && _server.Shell != null)
                            {
                                shell = _server.Shell();
                                new Thread(() => { try { shell.StandardOutput.BaseStream.CopyTo(new Output(this, channel)); } catch (IOException) { } }) { IsBackground = true }.Start();
                                new Thread(() => { try { var to = shell.StandardInput.BaseStream; var bytes = new byte[32768]; for (int n; (n = input.Read(bytes, 0, bytes.Length)) > 0; to.Flush()) to.Write(bytes, 0, n); to.Close(); } catch (IOException) { } }) { IsBackground = true }.Start();
                            }
                            if (isSftp && isGood) new Thread(() => _server.Files.Serve(input, new Output(this, channel))) { IsBackground = true }.Start();
                            break;
                        case 93:
                            p.Number();
                            Interlocked.Add(ref _window, p.Number());
                            _windowGrew.Release();
                            break;
                        case 94:
                            p.Number();
                            var data = p.Block();
                            input.Add(data);
                            if ((owed += data.Count) > 1 << 19) { Put(new Out().Byte(93).Number(channel).Number((uint)owed).ToArray()); owed = 0; }
                            break;
                        case 80: Put(new byte[] { 82 }); break;
                        case 96: input.Dispose(); break;
                        case 1: case 97: return;
                    }
                }
            }
            finally
            {
                input.Dispose();
                if (shell is { HasExited: false }) shell.Kill();
                _windowGrew.Release();
            }
        }

        private sealed class Output : NoStream
        {
            private readonly Session _session;
            private readonly uint _channel;
            public Output(Session session, uint channel) => (_session, _channel) = (session, channel);

            public override void Write(byte[] bytes, int at, int size)
            {
                while (size > 0)
                {
                    while (Interlocked.Read(ref _session._window) <= 0) if (!_session._windowGrew.Wait(30_000)) throw new IOException("the window is closed");
                    int part = (int)Math.Min(Math.Min(size, 32000), Interlocked.Read(ref _session._window));
                    Interlocked.Add(ref _session._window, -part);
                    _session.Put(new Out().Byte(94).Number(_channel).Block(bytes, at, part).ToArray());
                    (at, size) = (at + part, size - part);
                }
            }

            protected override void Dispose(bool all)
            {
                try { _session.Put(new Out().Byte(96).Number(_channel).ToArray()); _session.Put(new Out().Byte(97).Number(_channel).ToArray()); }
                catch (Exception ex) when (ex is IOException or ObjectDisposedException) { }
            }
        }
    }
}

internal abstract class NoStream : Stream
{
    public override bool CanRead => true;
    public override bool CanSeek => false;
    public override bool CanWrite => true;
    public override long Length => throw new NotSupportedException();
    public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
    public override void Flush() { }
    public override int Read(byte[] bytes, int at, int size) => throw new NotSupportedException();
    public override void Write(byte[] bytes, int at, int size) => throw new NotSupportedException();
    public override long Seek(long at, SeekOrigin from) => throw new NotSupportedException();
    public override void SetLength(long size) => throw new NotSupportedException();
}

/// <summary>What one thread writes, another one reads.</summary>
internal sealed class Pipe : NoStream
{
    private readonly Queue<ArraySegment<byte>> _parts = new();
    private bool _isClosed;
    private int _read;

    public void Add(ArraySegment<byte> part) { lock (_parts) { _parts.Enqueue(part); Monitor.PulseAll(_parts); } }

    public override void Write(byte[] bytes, int at, int size)
    {
        lock (_parts) if (_isClosed) throw new IOException("closed");
        var part = new byte[size];
        Buffer.BlockCopy(bytes, at, part, 0, size);
        Add(new ArraySegment<byte>(part));
    }

    public override int Read(byte[] bytes, int at, int size)
    {
        lock (_parts)
        {
            while (_parts.Count == 0) { if (_isClosed) return 0; Monitor.Wait(_parts); }
            var whole = _parts.Peek();
            int n = Math.Min(size, whole.Count - _read);
            Buffer.BlockCopy(whole.Array!, whole.Offset + _read, bytes, at, n);
            if ((_read += n) == whole.Count) { _parts.Dequeue(); _read = 0; }
            return n;
        }
    }

    protected override void Dispose(bool all) { lock (_parts) { _isClosed = true; Monitor.PulseAll(_parts); } }
}
