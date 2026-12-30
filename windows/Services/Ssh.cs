using System.Collections;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Reflection;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using MarGibFiles.Servers;

namespace MarGibFiles.Services;

/// <summary>
/// The ssh program of Windows, which knows the keys, the agent and the settings of the user. What it has to ask comes to
/// this program: ssh starts it once more as its helper, and that one hands the question over and prints the answer.
/// </summary>
public static class Ssh
{
    private const string PipeVariable = "MARGIB_FILES_ASK";

    /// <summary>Null when Windows has no ssh.</summary>
    public static string? Program => new[]
    {
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "OpenSSH", "ssh.exe"), // a newer one that the user has installed
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "OpenSSH", "ssh.exe")
    }.FirstOrDefault(File.Exists);

    /// <param name="answer">Gets each question of ssh and gives the answer. Null means that the user gave up, and then nothing more is sent to the server.</param>
    /// <exception cref="OperationCanceledException">Stopped, or given up by the user.</exception>
    /// <param name="more">Further settings, used only by the checks.</param>
    public static IServerFiles Connect(string host, int port, string user, Func<string, string?> answer, CancellationToken cancel, params string[] more) => Connect(host, port, user, answer, false, cancel, more);

    /// <param name="isOld">The server has no SFTP, and commands of its shell do instead.</param>
    public static IServerFiles Connect(string host, int port, string user, Func<string, string?> answer, bool isOld, CancellationToken cancel, params string[] more)
    {
        if (Program is not { } ssh) throw new ServerException(ServerTrouble.NoSsh);
        string name = "MarGibFiles-" + Guid.NewGuid().ToString("N");
        using var helper = new Helper();
        using var ended = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        using var questions = new Questions(name, q =>
        {
            string? text = answer(q);
            // Without an answer ssh would send an empty password
            if (text == null) ended.Cancel();
            return text;
        }, ended.Token);

        var arguments = new List<string>
        {
            "-oNumberOfPasswordPrompts=1", "-oConnectTimeout=10", "-oServerAliveInterval=15", "-oServerAliveCountMax=2", "-oStrictHostKeyChecking=ask",
            "-oRemoteCommand=none", "-oForwardAgent=no", "-oForwardX11=no", "-oPermitLocalCommand=no", "-oClearAllForwardings=yes"
        };
        arguments.AddRange(more);
        if (port != 22) arguments.Add("-p" + port); // a port given here would win over the one that the user has set for this server
        arguments.AddRange(new[] { isOld ? "-T" : "-s", "--", user.Length > 0 ? user + "@" + host : host, isOld ? "exec sh" : "sftp" });

        var environment = Environment.GetEnvironmentVariables().Cast<DictionaryEntry>().ToDictionary(e => (string)e.Key, e => (string)e.Value!, StringComparer.OrdinalIgnoreCase);
        environment["SSH_ASKPASS"] = helper.Path;
        environment["SSH_ASKPASS_REQUIRE"] = "force";
        environment["DISPLAY"] = ":0"; // an older ssh does not know the line above
        environment[PipeVariable] = name;
        // The way in which the programs of this ssh tell each other what they hand over: the first pipe can be read without
        // waiting, the other two cannot. Without it ssh takes 2 KB at a time, and sending is several times slower
        environment["c28fc6f98a2c44abbbd89d6a3037d0d9_POSIX_FD_STATE"] = Convert.ToBase64String(new byte[] { 0, 0, 0, 0, 2, 3, 3, 0 });

        var process = ChildProcess.OpenHelper(ssh, arguments, helper.Folder, environment);
        using var stop = ended.Token.Register(process.Dispose);
        try { return isOld ? new ShellFiles(process.Output!, process.Input, process) : new Sftp(process.Output!, process.Input, process); }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException)
        {
            ended.Token.ThrowIfCancellationRequested();
            string said = process.Said();
            process.Dispose();
            var why = ex is ServerException { Trouble: ServerTrouble.NoSftp } ? ServerTrouble.NoSftp : SshTalk.WhyEnded(said);
            throw new ServerException(why, said.Trim(), ex);
        }
    }

    // ── Questions ──

    /// <summary>
    /// How ssh finds this program. It cannot start a helper whose path has letters outside of ASCII, so then a copy
    /// stands for a moment in a folder of its own, which is the working folder of ssh. In that folder nothing else lies
    /// that a setting of the user could start by mistake.
    /// </summary>
    private sealed class Helper : IDisposable
    {
        private readonly string? _copy;
        public readonly string Path, Folder;

        public Helper()
        {
            string me = Assembly.GetExecutingAssembly().Location;
            (Path, Folder) = (me, Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
            if (me.All(c => c < 128)) return;
            _copy = Folder = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "MarGibFiles", "ask-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(Folder);
            File.Copy(me, System.IO.Path.Combine(Folder, "ask.exe"));
            Path = @".\ask.exe";
        }

        public void Dispose()
        {
            if (_copy == null) return;
            var folder = _copy;
            // The helper may be ending just now
            Task.Run(async () =>
            {
                for (int i = 0; i < 20 && Directory.Exists(folder); i++)
                    try { Directory.Delete(folder, true); }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { await Task.Delay(500); }
            });
        }
    }

    /// <summary>Waits for the helpers of one connection. Only the same user can reach it, and only until the connection stands.</summary>
    private sealed class Questions : IDisposable
    {
        private readonly CancellationTokenSource _stop;

        public Questions(string name, Func<string, string?> answer, CancellationToken cancel)
        {
            _stop = CancellationTokenSource.CreateLinkedTokenSource(cancel);
            var token = _stop.Token;
            var rights = new PipeSecurity();
            rights.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid, null), PipeAccessRights.FullControl, AccessControlType.Deny));
            rights.AddAccessRule(new PipeAccessRule(WindowsIdentity.GetCurrent().User!, PipeAccessRights.FullControl, AccessControlType.Allow));
            // Made here, so that it stands before ssh starts
            var first = Next();
            Task.Factory.StartNew(() =>
            {
                for (var pipe = first; !token.IsCancellationRequested; pipe = Next())
                    using (pipe)
                        try
                        {
                            pipe.WaitForConnectionAsync(token).GetAwaiter().GetResult();
                            using var from = new BinaryReader(pipe, Encoding.UTF8, true);
                            using var to = new BinaryWriter(pipe, Encoding.UTF8, true);
                            if (answer(from.ReadString()) is not { } text) return;
                            to.Write(text);
                            to.Flush();
                            pipe.WaitForPipeDrain();
                        }
                        catch (Exception ex) when (ex is IOException or OperationCanceledException or ObjectDisposedException) { }
            }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);

            NamedPipeServerStream Next() => new(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous, 0, 0, rights);
        }

        public void Dispose() => _stop.Cancel();
    }

    /// <summary>
    /// The helper. It ends before anything of the program is made, and the number that it ends with tells ssh whether there
    /// was an answer. Null when this start of the program is an ordinary one.
    /// </summary>
    public static int? AnswerSsh(string[] arguments)
    {
        if (Environment.GetEnvironmentVariable(PipeVariable) is not { Length: > 0 } name || arguments.Length == 0) return null;
        try
        {
            using var pipe = new NamedPipeClientStream(".", name, PipeDirection.InOut);
            pipe.Connect(5000);
            using var to = new BinaryWriter(pipe, Encoding.UTF8, true);
            using var from = new BinaryReader(pipe, Encoding.UTF8, true);
            to.Write(string.Join(" ", arguments));
            to.Flush();
            var answer = Encoding.UTF8.GetBytes(from.ReadString() + "\n");
            using var output = Console.OpenStandardOutput();
            output.Write(answer, 0, answer.Length);
            return 0;
        }
        catch (Exception ex) when (ex is IOException or TimeoutException or UnauthorizedAccessException) { return 1; }
    }
}
