using MarGibFiles.Models;
using MarGibFiles.Servers;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>
/// A server that the user has opened: one connection for all tabs, up to two for copying, and the password until the
/// program ends or the user disconnects. What has to be asked comes to the user through <see cref="Ask"/> and <see cref="Trust"/>.
/// </summary>
public sealed class Server
{
    /// <summary>Gets a question of ssh; null when the user gives up. Called on other threads than that of the windows.</summary>
    public static Func<Server, SshQuestion, string, string?> Ask = (_, _, _) => null;
    public static Func<UnknownCertificateException, bool> Trust = _ => false;

    private const int LinesForCopying = 2;
    private readonly object _line = new();
    private readonly SemaphoreSlim _copies = new(LinesForCopying);
    private readonly Dictionary<string, string> _passphrases = new();
    private readonly List<IServerFiles> _all = new();
    private CancellationTokenSource _open = new();
    private IServerFiles? _shown;
    private string? _password;
    private bool _asksEachTime, _isOld;

    private readonly Func<CancellationToken, IServerFiles>? _connect;

    /// <param name="connect">Another way to connect, used only by the checks.</param>
    public Server(RemoteSite site, string? password = null, Func<CancellationToken, IServerFiles>? connect = null) => (Site, _password, _connect) = (site, string.IsNullOrEmpty(password) ? null : password, connect);

    public RemoteSite Site { get; private set; }
    public bool IsSftp => Site.Protocol == "SFTP";

    /// <summary>Somebody uses it. The connection itself may have been lost and comes back with the next action.</summary>
    public bool IsOpen { get; private set; }

    /// <summary>Cancelled when the user disconnects.</summary>
    public CancellationToken Closing => _open.Token;

    /// <summary>Another password or name of the same server, from the window with servers.</summary>
    public void Use(RemoteSite site, string? password)
    {
        (Site, _password) = (site, string.IsNullOrEmpty(password) ? null : password);
        _passphrases.Clear();
    }

    /// <summary>The beginning of all paths on this server, without a slash at the end.</summary>
    public static string IdOf(RemoteSite s)
    {
        string protocol = s.Protocol.ToLowerInvariant(), host = s.Host.IndexOf(':') >= 0 ? $"[{s.Host}]" : s.Host;
        return $"{protocol}://{(s.Username.Length > 0 ? Uri.EscapeDataString(s.Username) + "@" : "")}{host.ToLowerInvariant()}{(s.Port == PortOf(s.Protocol) ? "" : ":" + s.Port)}";
    }

    public string PathOf(string inside) => IdOf(Site) + inside;

    /// <summary>For the problem log, which takes the name of the user out.</summary>
    public string Address => IdOf(Site);

    public static int PortOf(string protocol) => protocol == "SFTP" ? 22 : 21;

    // ── Connections ──

    /// <summary>
    /// Does something with the connection of the panels. When it was lost it is made anew, once. What must not happen twice
    /// gives in <paramref name="again"/> a way that first looks whether the server has done it already.
    /// </summary>
    public T Do<T>(Func<IServerFiles, T> work, CancellationToken cancel = default, Func<IServerFiles, T>? again = null)
    {
        var files = Shown(cancel);
        try { return work(files); }
        catch (ServerException ex) when (ex.Trouble is ServerTrouble.Lost or ServerTrouble.NoAnswer)
        {
            cancel.ThrowIfCancellationRequested();
            Closing.ThrowIfCancellationRequested();
            ProblemLog.Error("server", ex, server: Address);
            Forget(files);
            return (again ?? work)(Shown(cancel));
        }
    }

    public void Do(Action<IServerFiles> work, Action<IServerFiles>? again = null) =>
        Do(f => { work(f); return true; }, default, again == null ? null : f => { again(f); return true; });

    private IServerFiles Shown(CancellationToken cancel)
    {
        lock (_line)
        {
            if (_shown is { IsAlive: true }) return _shown;
            if (_shown != null) Forget(_shown);
            _shown = Connect(cancel);
            IsOpen = true;
            return _shown;
        }
    }

    public void Forget(IServerFiles files)
    {
        lock (_all) _all.Remove(files);
        if (ReferenceEquals(_shown, files)) _shown = null;
        files.Dispose();
    }

    /// <summary>A turn for copying, of which there are two. Without a wait when one is free.</summary>
    public IDisposable WaitForCopy(Action waits, CancellationToken cancel)
    {
        if (!_copies.Wait(0)) { waits(); _copies.Wait(cancel); }
        return new Turn(_copies);
    }

    private sealed class Turn : IDisposable
    {
        private readonly SemaphoreSlim _gate;
        public Turn(SemaphoreSlim gate) => _gate = gate;
        public void Dispose() => _gate.Release();
    }

    /// <summary>A connection for copying, so that panels stay quick. Where a login needs a new code each time there is only one for all.</summary>
    /// <param name="isQuiet">Nobody is asked for anything. When an answer is needed, this is <see cref="ServerTrouble.NeedsLogin"/>.</param>
    public IServerFiles ForCopying(CancellationToken cancel, bool isQuiet = false)
    {
        if (_asksEachTime) return isQuiet && _shown is not { IsAlive: true } ? throw new ServerException(ServerTrouble.NeedsLogin) : Shown(cancel);
        var files = Connect(cancel, isQuiet);
        IsOpen = true;
        return files;
    }

    public void Release(IServerFiles files) { if (!ReferenceEquals(files, _shown)) Forget(files); }

    private IServerFiles Connect(CancellationToken cancel, bool isQuiet = false)
    {
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(cancel, Closing);
        IServerFiles Once() => _connect != null ? _connect(stop.Token) : IsSftp ? ConnectSsh(stop.Token, isQuiet) : ConnectFtp(stop.Token, isQuiet);
        IServerFiles files;
        try
        {
            try { files = Once(); }
            catch (ServerException ex) when (ex.Trouble == ServerTrouble.Lost) { files = Once(); } // broken just now, and not a server that is away
        }
        catch (System.IO.IOException ex) { ProblemLog.Error("server", ex, server: Address); throw; }
        lock (_all) _all.Add(files);
        return files;
    }

    private IServerFiles ConnectFtp(CancellationToken cancel, bool isQuiet)
    {
        while (true)
        {
            var files = new FtpFiles(Site, _password);
            try
            {
                files.FullPath("", cancel);
                return files;
            }
            catch (UnknownCertificateException ex)
            {
                files.Dispose();
                if (isQuiet) throw new ServerException(ServerTrouble.NeedsLogin);
                if (!Trust(ex)) throw new OperationCanceledException();
                Certificates.Trust(ex);
            }
            catch (Exception ex)
            {
                files.Dispose();
                if (ex is not ServerException { Trouble: ServerTrouble.WrongLogin } || _password != null || Site.Username is "" or "anonymous") { Refused(ex); throw; }
                if (isQuiet) throw new ServerException(ServerTrouble.NeedsLogin);
                _password = Ask(this, SshQuestion.Password, "") ?? throw new OperationCanceledException();
            }
        }
    }

    private void Refused(Exception ex) { if (ex is ServerException { Trouble: ServerTrouble.WrongLogin }) _password = null; }

    private IServerFiles ConnectSsh(CancellationToken cancel, bool isQuiet)
    {
        bool needsLogin = false;
        string? AskNow(SshQuestion kind, string question)
        {
            if (!isQuiet) return Ask(this, kind, question);
            needsLogin = true;
            return null;
        }
        bool isSent = false, isRefused = false, asksEachTime = false;
        var opened = new Dictionary<string, string>();
        string? password = _password;
        try
        {
            var files = Ssh.Connect(Site.Host, Site.Port, Site.Username, question =>
            {
                var kind = SshTalk.KindOf(question);
                if (kind == SshQuestion.Password)
                {
                    // Asked for the second time it means that the first answer was wrong, and more of them could lock the account
                    if (isSent) { isRefused = true; return null; }
                    isSent = true;
                    return password ??= AskNow(kind, question);
                }
                string key = SshTalk.KeyIn(question);
                if (kind == SshQuestion.Passphrase && !opened.ContainsKey(key) && _passphrases.TryGetValue(key, out string known)) return opened[key] = known;
                if (kind == SshQuestion.Other) asksEachTime = true;
                string? answer = AskNow(kind, question);
                if (kind == SshQuestion.Passphrase && !string.IsNullOrEmpty(answer)) opened[key] = answer!;
                return answer;
            }, _isOld, cancel);
            _password = password;
            _asksEachTime |= asksEachTime;
            foreach (var (key, phrase) in opened.Select(o => (o.Key, o.Value))) _passphrases[key] = phrase;
            return files;
        }
        catch (OperationCanceledException) when (needsLogin) { throw new ServerException(ServerTrouble.NeedsLogin); }
        catch (OperationCanceledException) when (isRefused)
        {
            _password = null;
            throw new ServerException(ServerTrouble.WrongLogin);
        }
        catch (ServerException ex) when (ex.Trouble == ServerTrouble.NoSftp && !_isOld)
        {
            // The login was good, so the password is not asked for again
            (_password, _isOld) = (password, true);
            try { return ConnectSsh(cancel, isQuiet); }
            catch (ServerException) { _isOld = false; throw ex; }
        }
        catch (ServerException ex) { Refused(ex); throw; }
    }

    /// <summary>Ends everything with this server, also copies that go on.</summary>
    public void Disconnect()
    {
        _open.Cancel();
        List<IServerFiles> all;
        lock (_all) { all = _all.ToList(); _all.Clear(); }
        foreach (var files in all) files.Dispose();
        (_shown, _password, _asksEachTime, IsOpen) = (null, null, false, false);
        _passphrases.Clear();
        _open = new CancellationTokenSource();
    }

    /// <summary>After the computer has slept the old connections are dead, although nobody has noticed it yet.</summary>
    public void Renew()
    {
        List<IServerFiles> all;
        lock (_all) all = _all.ToList();
        if (IsSftp) foreach (var files in all) files.Dispose();
    }

    // ── What the user reads ──

    /// <summary>Empty when the user has stopped it, and knows why.</summary>
    public string Say(Exception ex)
    {
        if (ex is OperationCanceledException) return "";
        if (ex is not ServerException e) return ex.Message;
        string said = e.Said.Length > 0 && e.Said != e.Trouble.ToString() ? "\n" + e.Said : "";
        return e.Trouble switch
        {
            ServerTrouble.Missing => T("It is no longer on the server. Refresh the panel."),
            ServerTrouble.Denied => T("The server does not allow this.") + said,
            ServerTrouble.Taken => T("There is already something with this name on the server."),
            ServerTrouble.NotEmpty => T("The folder is not empty."),
            ServerTrouble.Unsupported => T("The server cannot do this.") + said,
            ServerTrouble.Lost => T("The connection with the server was lost."),
            ServerTrouble.NoAnswer => T("The server does not answer. Check the address, the port and the network.") + said,
            ServerTrouble.WrongLogin => T("The server refused the user name or the password."),
            ServerTrouble.NeedsLogin => T("The server asks for a password or a code."),
            ServerTrouble.ChangedKey => T("The key of the server {0} is not the same as before. Another computer may be pretending to be this server, or its owner has changed the key. Ask the owner before you connect.", Site.Host),
            ServerTrouble.RefusedKey => "",
            ServerTrouble.NoSftp => T("This server lets nobody in to files over SFTP."),
            ServerTrouble.NoSsh => T("Windows has no OpenSSH client."),
            _ => T("The server refused this.") + said
        };
    }
}
