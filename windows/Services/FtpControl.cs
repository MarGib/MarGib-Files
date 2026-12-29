using System;
using System.IO;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Text;
using MarGibFiles.Models;

namespace MarGibFiles.Services;

/// <summary>A connection for the commands of a server that .NET does not know. It is opened when it is needed first.</summary>
internal sealed class FtpControl : IDisposable
{
    private const int Patience = 15_000;
    private readonly RemoteSite _site;
    private readonly string _password;
    private TcpClient? _client;
    private Stream? _stream;
    private bool _isRefused;
    private string _said = "";
    private readonly object _line = new();

    public FtpControl(RemoteSite site, string? password) => (_site, _password) = (site, password ?? "");

    /// <summary>False when the server does not do it.</summary>
    public bool SetRights(string path, int rights)
    {
        int slash = path.LastIndexOf('/');
        // Servers take only a name here, not a whole path
        return Say("CWD " + (slash <= 0 ? "/" : path.Substring(0, slash)), $"SITE CHMOD {Convert.ToString(rights, 8)} {path.Substring(slash + 1)}") == true;
    }

    /// <summary>Null when the server cannot be asked.</summary>
    public bool? IsFolder(string path) => Say("CWD " + path);

    /// <summary>Where the server is after going into a folder. Null when it does not tell.</summary>
    public string? PlaceOf(string folder)
    {
        lock (_line)
        {
            if (SayNow(new[] { "CWD " + folder, "PWD" }) != true) return null;
            // The answer is 257 "/a folder" and any other words, with each " in the name written twice
            string said = Encoding.UTF8.GetString(Encoding.GetEncoding(28591).GetBytes(_said));
            int from = said.IndexOf('"'), to = said.LastIndexOf('"');
            return to > from ? said.Substring(from + 1, to - from - 1).Replace("\"\"", "\"") : null;
        }
    }

    /// <summary>Whether the server did all of it. Null without a connection.</summary>
    private bool? Say(params string[] commands)
    {
        lock (_line) return SayNow(commands);
    }

    private bool? SayNow(string[] commands)
    {
        if (_isRefused) return null;
        for (int attempt = 0; ; attempt++)
        {
            bool wasOpen = _stream != null;
            try
            {
                if (!wasOpen) Open();
                foreach (string command in commands) if (Ask(command) / 100 != 2) return false;
                return true;
            }
            catch (Exception ex) when (ex is IOException or SocketException or AuthenticationException or ObjectDisposedException or InvalidOperationException)
            {
                Dispose();
                // During a long file the server may have closed a connection that was silent
                if (wasOpen && attempt == 0) continue;
                _isRefused = true;
                return null;
            }
        }
    }

    private void Open()
    {
        _client = new TcpClient { SendTimeout = Patience, ReceiveTimeout = Patience };
        if (!_client.ConnectAsync(_site.Host, _site.Port).Wait(Patience)) throw new IOException();
        _stream = _client.GetStream();
        Expect(Answer(), 2);
        if (_site.Protocol == "FTPS")
        {
            Expect(Ask("AUTH TLS"), 2);
            var safe = new SslStream(_stream, false, (_, certificate, _, errors) => Certificates.IsAccepted(_site.Host, _site.Port, certificate, errors));
            _stream = safe;
            safe.AuthenticateAsClient(_site.Host, null, SslProtocols.Tls12, false);
        }
        Ask("OPTS UTF8 ON");
        int answer = Ask("USER " + _site.Username);
        if (answer == 331) answer = Ask("PASS " + _password);
        Expect(answer, 2);
    }

    private static void Expect(int answer, int kind) { if (answer / 100 != kind) throw new IOException(); }

    private int Ask(string command)
    {
        // A line inside of a name would be a command of its own
        if (command.IndexOfAny(new[] { '\r', '\n' }) >= 0) throw new IOException();
        var bytes = Encoding.UTF8.GetBytes(command + "\r\n");
        _stream!.Write(bytes, 0, bytes.Length);
        _stream.Flush();
        return Answer();
    }

    /// <summary>The number of an answer. One of many lines ends with the number and a space.</summary>
    private int Answer()
    {
        var line = new StringBuilder();
        while (true)
        {
            int next = _stream!.ReadByte();
            if (next < 0 || line.Length > 4096) throw new IOException();
            if (next != '\n') { line.Append((char)next); continue; }
            string text = line.ToString();
            line.Clear();
            if (text.Length >= 4 && text[3] == ' ' && int.TryParse(text.Substring(0, 3), out int number)) { _said = text; return number; }
        }
    }

    public void Dispose()
    {
        _stream?.Dispose();
        _client?.Close();
        (_stream, _client) = (null, null);
    }
}
