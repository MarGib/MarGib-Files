using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace MarGibFiles.Services;

/// <summary>
/// Runs one program without a window and without a shell. It is started inside a job, so that helpers which it starts
/// itself can be stopped together with it, and only the three pipes meant for it are handed over.
/// </summary>
internal sealed class ChildProcess : IDisposable
{
    /// <summary>How long a program may tidy up after it was asked to stop.</summary>
    private const int Patience = 5000;

    private readonly IntPtr _process, _job;
    private readonly uint _id;
    private readonly Reader? _out;
    private readonly Reader _err;
    private readonly bool _endsWithUs;

    private int _isClosed;

    /// <summary>What the program reads, for as long as somebody writes there.</summary>
    internal readonly Stream Input;

    /// <summary>The first output, when it is read little by little. A program that is far ahead of the reader waits.</summary>
    internal readonly Stream? Output;

    /// <param name="onLine">Gets every line of the second output, also those that replace one another.</param>
    /// <param name="most">How much of the first output is kept; null when <see cref="Output"/> is read instead.</param>
    /// <param name="isHelper">It ends together with this program, and has no console: ssh would wait for ever for an answer in one that nobody sees. Git needs one, or it could not be asked to stop.</param>
    /// <param name="tell">Gets both outputs in the order in which they come, and nothing of them is kept.</param>
    private ChildProcess(string program, string arguments, string folder, IDictionary<string, string> environment, int? most, Action<string>? onLine, bool isHelper, Action<byte[], int>? tell = null, long memory = 0, SafeHandle? into = null)
    {
        var (stdin, read) = isHelper ? QuietPipe() : UsualPipe();
        var stdout = into == null ? new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable, isHelper ? 1 << 18 : 1 << 16) : null;
        var stderr = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable, 1 << 16);
        try
        {
            var handles = new[] { read, into ?? stdout!.ClientSafePipeHandle, (tell == null ? stderr : stdout!).ClientSafePipeHandle }.Select(h => h.DangerousGetHandle()).ToArray();
            (_process, _job, _id) = Start(program, arguments, folder, environment, handles, isHelper, memory);
        }
        catch
        {
            foreach (var pipe in new[] { stdin, stdout, stderr }) pipe?.Dispose();
            throw;
        }
        finally
        {
            read.Dispose();
            stdout?.DisposeLocalCopyOfClientHandle();
            stderr.DisposeLocalCopyOfClientHandle();
        }
        (Input, _endsWithUs) = (stdin, isHelper || memory > 0);
        if (most is { } kept) _out = new Reader(stdout!, kept, null, tell);
        else Output = stdout;
        _err = new Reader(stderr, isHelper ? 1 << 16 : 1 << 20, onLine);
    }

    private static (Stream Write, SafeHandle Read) UsualPipe()
    {
        var pipe = new AnonymousPipeServerStream(PipeDirection.Out, HandleInheritability.Inheritable, 1 << 16);
        return (pipe, pipe.ClientSafePipeHandle);
    }

    /// <summary>
    /// A pipe that the program can read without waiting for it. Only pipes with a name can do that, and one that is opened
    /// by .NET belongs to the threads of this program.
    /// </summary>
    private static (Stream Write, SafeHandle Read) QuietPipe()
    {
        string name = "MarGibFiles-" + Guid.NewGuid().ToString("N");
        var pipe = new NamedPipeServerStream(name, PipeDirection.Out, 1, PipeTransmissionMode.Byte, PipeOptions.None, 0, 1 << 18);
        var inherited = new SecurityAttributes { Size = Marshal.SizeOf<SecurityAttributes>(), IsInherited = 1 };
        var read = CreateFileW(@"\\.\pipe\" + name, 0x80000000, 0, ref inherited, 3, 0x40100000, IntPtr.Zero); // reading, overlapped, and without lending the rights of the user
        try { Check(!read.IsInvalid); }
        catch { pipe.Dispose(); throw; }
        pipe.WaitForConnection();
        return (pipe, read);
    }

    private void Send(byte[] input) => new Thread(() =>
    {
        // A program may end before it has read everything, and that is no error of its own
        try { using (Input) Input.Write(input, 0, input.Length); }
        catch (IOException) { }
    }) { IsBackground = true }.Start();

    /// <summary>For an output that is read while the program works. Closing it stops the program.</summary>
    /// <param name="answers">The program gets its questions one by one through <see cref="Input"/>.</param>
    /// <param name="memory">The most that it may take; 0 for no limit. Such a program also ends together with this one.</param>
    internal static ChildProcess Open(string program, string arguments, string folder, IDictionary<string, string> environment, bool answers = false, long memory = 0)
    {
        var child = new ChildProcess(program, arguments, folder, environment, null, null, false, null, memory);
        if (!answers) child.Input.Dispose();
        return child;
    }

    /// <summary>For a program that writes a file, which has to be open for it. It ends together with this one.</summary>
    internal static ChildProcess OpenInto(SafeHandle file, string program, string arguments, string folder, IDictionary<string, string> environment) =>
        new(program, arguments, folder, environment, null, null, false, null, 1L << 40, file);

    /// <summary>A program that stands between this one and a server for as long as it is wanted.</summary>
    internal static ChildProcess OpenHelper(string program, IEnumerable<string> arguments, string folder, IDictionary<string, string> environment) =>
        new(program, string.Join(" ", arguments.Select(Quote)), folder, environment, null, null, true);

    /// <summary>What the program wrote as its second output. Waits a moment for the end of it.</summary>
    internal string Said()
    {
        _err.Join(2000);
        return Encoding.UTF8.GetString(_err.Bytes());
    }

    /// <summary>After the end of the output: how it ended and what it said.</summary>
    internal (int Code, string Err) Result() => Ended(Patience);

    /// <param name="limit">In milliseconds; -1 for a program that may go on working for as long as it likes.</param>
    internal (int Code, string Err) Ended(int limit = -1)
    {
        using (var ended = new ManualResetEvent(false) { SafeWaitHandle = new Microsoft.Win32.SafeHandles.SafeWaitHandle(_process, false) }) ended.WaitOne(limit);
        _err.Join(1000);
        GetExitCodeProcess(_process, out int code);
        return (code, Encoding.UTF8.GetString(_err.Bytes()));
    }

    /// <summary>Only for a program that changes nothing.</summary>
    internal void Stop() => TerminateJobObject(_job, 1);

    /// <summary>Why a program was stopped.</summary>
    internal enum End { ByItself, Enough, TooLong, Cancelled }

    /// <param name="limit">In milliseconds; -1 for none.</param>
    /// <param name="isGentle">Something may be half done, so the program is asked to stop and gets time for it.</param>
    internal static (int Code, byte[] Out, string Err, End End) Run(string program, string arguments, string folder, IDictionary<string, string> environment,
        byte[] input, int most, int limit, bool isGentle, CancellationToken cancel, Action<string>? onLine, Action<byte[], int>? tell = null)
    {
        using var child = new ChildProcess(program, arguments, folder, environment, most, onLine, false, tell);
        child.Send(input);
        var clock = Stopwatch.StartNew();
        var end = End.ByItself;
        using (var ended = new ManualResetEvent(false) { SafeWaitHandle = new Microsoft.Win32.SafeHandles.SafeWaitHandle(child._process, false) })
        {
            int which = WaitHandle.WaitAny(new[] { ended, child._out!.IsFull, cancel.WaitHandle }, limit);
            if (which != 0)
            {
                end = which switch { 1 => End.Enough, 2 => End.Cancelled, _ => End.TooLong };
                if (!isGentle || !Interrupt(child._id) || !ended.WaitOne(Patience)) TerminateJobObject(child._job, 1);
                ended.WaitOne(Patience);
            }
        }
        // Something that a hook left running can hold the outputs open for as long as it likes
        child._out.Join(1000);
        child._err.Join(1000);
        GetExitCodeProcess(child._process, out int code);
        // What was finished in spite of the wish to stop is finished
        if (code == 0 && end != End.Enough) end = End.ByItself;
        return (code, child._out.Bytes(), Encoding.UTF8.GetString(child._err.Bytes()), end);
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _isClosed, 1) != 0) return;
        if (_endsWithUs)
        {
            // Until it has ended it holds its files, and nobody could begin them again
            Stop();
            using var ended = new ManualResetEvent(false) { SafeWaitHandle = new Microsoft.Win32.SafeHandles.SafeWaitHandle(_process, false) };
            ended.WaitOne(Patience);
        }
        if (Output != null) try { Input.Dispose(); } catch (IOException) { } // otherwise it is closed when all is sent
        Output?.Dispose();
        CloseHandle(_process);
        CloseHandle(_job);
    }

    /// <summary>Collects an output in the background, so that the program never waits.</summary>
    private sealed class Reader
    {
        public readonly ManualResetEvent IsFull = new(false);
        private readonly MemoryStream _kept = new();
        private readonly Thread _thread;
        private readonly int _most;

        public Reader(Stream pipe, int most, Action<string>? onLine, Action<byte[], int>? tell = null)
        {
            _most = most;
            _thread = new Thread(() =>
            {
                using (pipe) Read(pipe, onLine, tell);
            }) { IsBackground = true };
            _thread.Start();
        }

        private void Read(Stream pipe, Action<string>? onLine, Action<byte[], int>? tell)
        {
            var part = new byte[1 << 16];
            var line = new List<byte>();
            try
            {
                for (int size; (size = pipe.Read(part, 0, part.Length)) > 0;)
                {
                    if (tell != null)
                    {
                        tell(part, size);
                        continue;
                    }
                    lock (_kept)
                        if (_kept.Length <= _most)
                        {
                            _kept.Write(part, 0, size);
                            if (_kept.Length > _most) IsFull.Set();
                        }
                    if (onLine == null) continue;
                    for (int i = 0; i < size; i++)
                        if (part[i] is not ((byte)'\r' or (byte)'\n')) line.Add(part[i]);
                        else
                        {
                            onLine(Encoding.UTF8.GetString(line.ToArray()));
                            line.Clear();
                        }
                }
            }
            catch (IOException) { } // the other end is gone
        }

        public void Join(int milliseconds) => _thread.Join(milliseconds);

        public byte[] Bytes()
        {
            lock (_kept)
            {
                if (_kept.Length > _most) _kept.SetLength(_most);
                return _kept.ToArray();
            }
        }
    }

    // ── Windows ──

    /// <summary>One argument, so that the program gets exactly these characters.</summary>
    internal static string Quote(string argument)
    {
        if (argument.Length > 0 && argument.IndexOfAny(new[] { ' ', '\t', '\n', '\v', '"' }) < 0) return argument;
        var text = new StringBuilder("\"");
        int slashes = 0;
        foreach (char c in argument)
        {
            if (c == '\\') { slashes++; continue; }
            text.Append('\\', c == '"' ? slashes * 2 + 1 : slashes).Append(c);
            slashes = 0;
        }
        return text.Append('\\', slashes * 2).Append('"').ToString();
    }

    private static (IntPtr Process, IntPtr Job, uint Id) Start(string program, string arguments, string folder, IDictionary<string, string> environment, IntPtr[] handles, bool isHelper, long memory)
    {
        const uint suspended = 0x4, detached = 0x8, unicode = 0x400, extended = 0x80000, noWindow = 0x0800_0000;
        const int useHandles = 0x100;
        var handleList = new IntPtr(0x20002);
        var block = new StringBuilder();
        foreach (var pair in environment.OrderBy(p => p.Key, StringComparer.OrdinalIgnoreCase)) block.Append(pair.Key).Append('=').Append(pair.Value).Append('\0');
        block.Append('\0');

        IntPtr size = IntPtr.Zero;
        InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref size);
        IntPtr attributes = Marshal.AllocHGlobal(size), text = Marshal.StringToHGlobalUni(block.ToString());
        // The same one twice would be refused
        var pinned = GCHandle.Alloc(handles.Distinct().ToArray(), GCHandleType.Pinned);
        try
        {
            Check(InitializeProcThreadAttributeList(attributes, 1, 0, ref size));
            Check(UpdateProcThreadAttribute(attributes, 0, handleList, pinned.AddrOfPinnedObject(), new IntPtr(IntPtr.Size * handles.Distinct().Count()), IntPtr.Zero, IntPtr.Zero));
            var info = new StartupInfo { Flags = useHandles, StdIn = handles[0], StdOut = handles[1], StdErr = handles[2], Attributes = attributes };
            info.Size = Marshal.SizeOf(info);
            // Whoever started this program may have switched off Ctrl+C, and Git would inherit it and could not be asked to stop
            SetConsoleCtrlHandler(null, false);
            IntPtr job = CreateJobObjectW(IntPtr.Zero, null);
            if (isHelper || memory > 0)
            {
                var limits = new JobLimits { Flags = 0x2000 }; // when this program ends in any way, its helpers end too
                if (memory > 0) (limits.Flags, limits.ProcessMemory) = (0x2100, (UIntPtr)memory);
                SetInformationJobObject(job, 9, ref limits, Marshal.SizeOf(limits));
            }
            Check(CreateProcessW(program, new StringBuilder($"\"{program}\" {arguments}"), IntPtr.Zero, IntPtr.Zero, true, suspended | unicode | extended | (isHelper ? detached : noWindow), text, folder, ref info, out var made));
            AssignProcessToJobObject(job, made.Process);
            ResumeThread(made.Thread);
            CloseHandle(made.Thread);
            return (made.Process, job, made.ProcessId);
        }
        finally
        {
            DeleteProcThreadAttributeList(attributes);
            pinned.Free();
            Marshal.FreeHGlobal(attributes);
            Marshal.FreeHGlobal(text);
        }
    }

    private static void Check(bool ok) { if (!ok) throw new Win32Exception(); }

    private delegate bool ConsoleHandler(uint what);
    private static readonly ConsoleHandler Ignore = _ => true;
    private static readonly object OneConsole = new();

    /// <summary>The same as Ctrl+C in a terminal, which lets Git remove its temporary files. False when it cannot be done.</summary>
    private static bool Interrupt(uint process)
    {
        lock (OneConsole)
        {
            if (!AttachConsole(process)) return false;
            SetConsoleCtrlHandler(Ignore, true);
            bool sent = GenerateConsoleCtrlEvent(0, 0);
            Thread.Sleep(50); // this program gets it as well
            FreeConsole();
            SetConsoleCtrlHandler(Ignore, false);
            return sent;
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct StartupInfo
    {
        public int Size;
        public string? Reserved, Desktop, Title;
        public int X, Y, Width, Height, Columns, Rows, Fill, Flags;
        public short Show, ReservedSize;
        public IntPtr ReservedData, StdIn, StdOut, StdErr, Attributes;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInformation { public IntPtr Process, Thread; public uint ProcessId, ThreadId; }

    [StructLayout(LayoutKind.Sequential)]
    private struct JobLimits
    {
        public long ProcessTime, JobTime;
        public uint Flags;
        public UIntPtr LeastMemory, MostMemory;
        public uint Processes;
        public UIntPtr Affinity;
        public uint Priority, Scheduling;
        public ulong Reads, Writes, Others, BytesRead, BytesWritten, BytesOther;
        public UIntPtr ProcessMemory, JobMemory, PeakProcess, PeakJob;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SecurityAttributes { public int Size; public IntPtr Descriptor; public int IsInherited; }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string name, uint access, uint sharing, ref SecurityAttributes security, uint making, uint flags, IntPtr template);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateProcessW(string program, StringBuilder command, IntPtr processSecurity, IntPtr threadSecurity, [MarshalAs(UnmanagedType.Bool)] bool inherits,
        uint flags, IntPtr environment, string folder, ref StartupInfo startup, out ProcessInformation made);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref IntPtr size);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool UpdateProcThreadAttribute(IntPtr list, uint flags, IntPtr attribute, IntPtr value, IntPtr size, IntPtr previous, IntPtr returned);

    [DllImport("kernel32.dll")] private static extern void DeleteProcThreadAttributeList(IntPtr list);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr CreateJobObjectW(IntPtr security, string? name);
    [DllImport("kernel32.dll")] private static extern bool SetInformationJobObject(IntPtr job, int kind, ref JobLimits limits, int size);
    [DllImport("kernel32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
    [DllImport("kernel32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool TerminateJobObject(IntPtr job, uint code);
    [DllImport("kernel32.dll")] private static extern uint ResumeThread(IntPtr thread);
    [DllImport("kernel32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool GetExitCodeProcess(IntPtr process, out int code);
    [DllImport("kernel32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool CloseHandle(IntPtr handle);

    [DllImport("kernel32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool AttachConsole(uint process);
    [DllImport("kernel32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool FreeConsole();
    [DllImport("kernel32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool GenerateConsoleCtrlEvent(uint what, uint group);
    [DllImport("kernel32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool SetConsoleCtrlHandler(ConsoleHandler? handler, [MarshalAs(UnmanagedType.Bool)] bool add);
}
