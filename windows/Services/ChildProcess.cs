using System.ComponentModel;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace MarGibFiles.Services;

/// <summary>
/// Runs one program without a window and without a shell. It is started inside a job, so that helpers which it starts
/// itself end together with it, and only the three pipes meant for it are handed over.
/// </summary>
internal sealed class ChildProcess : IDisposable
{
    private readonly IntPtr _process, _job;
    private readonly StringBuilder _said = new();
    private readonly Thread _listener;
    private int _isClosed;

    /// <summary>What the program reads and what it writes.</summary>
    public readonly Stream Input, Output;

    public ChildProcess(string program, IEnumerable<string> arguments, string folder, IDictionary<string, string> environment)
    {
        // A pipe that the program can read without waiting for it. Only pipes with a name can do that, and one that is
        // opened by .NET belongs to the threads of this program
        string name = "MarGibFiles-" + Guid.NewGuid().ToString("N");
        var stdin = new NamedPipeServerStream(name, PipeDirection.Out, 1, PipeTransmissionMode.Byte, PipeOptions.None, 0, 1 << 18);
        var inherited = new SecurityAttributes { Size = Marshal.SizeOf<SecurityAttributes>(), IsInherited = 1 };
        var read = CreateFileW(@"\\.\pipe\" + name, 0x80000000, 0, ref inherited, 3, 0x40100000, IntPtr.Zero); // reading, overlapped, and without lending the rights of the user
        var stdout = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable, 1 << 18);
        var stderr = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable, 1 << 12);
        try
        {
            Check(!read.IsInvalid);
            stdin.WaitForConnection();
            var handles = new SafeHandle[] { read, stdout.ClientSafePipeHandle, stderr.ClientSafePipeHandle }.Select(h => h.DangerousGetHandle()).ToArray();
            (_process, _job) = Start(program, string.Join(" ", arguments.Select(Quote)), folder, environment, handles);
        }
        catch
        {
            foreach (var pipe in new Stream[] { stdin, stdout, stderr }) pipe.Dispose();
            throw;
        }
        finally
        {
            read.Dispose();
            stdout.DisposeLocalCopyOfClientHandle();
            stderr.DisposeLocalCopyOfClientHandle();
        }
        (Input, Output) = (stdin, stdout);
        _listener = new Thread(() =>
        {
            using (stderr)
                try
                {
                    var part = new byte[1 << 12];
                    for (int size; (size = stderr.Read(part, 0, part.Length)) > 0;)
                        lock (_said) if (_said.Length < 1 << 16) _said.Append(Encoding.UTF8.GetString(part, 0, size));
                }
                catch (IOException) { }
        }) { IsBackground = true };
        _listener.Start();
    }

    /// <summary>What the program wrote as its second output. Waits a moment for the end of it.</summary>
    public string Said()
    {
        _listener.Join(2000);
        lock (_said) return _said.ToString();
    }

    /// <summary>Stops the program and everything that it has started.</summary>
    public void Dispose()
    {
        if (Interlocked.Exchange(ref _isClosed, 1) != 0) return;
        TerminateJobObject(_job, 1);
        try { Input.Dispose(); } catch (IOException) { }
        Output.Dispose();
        CloseHandle(_process);
        CloseHandle(_job);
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

    private static (IntPtr Process, IntPtr Job) Start(string program, string arguments, string folder, IDictionary<string, string> environment, IntPtr[] handles)
    {
        // Without any console: ssh would wait for ever for an answer in one that nobody sees
        const uint suspended = 0x4, detached = 0x8, unicode = 0x400, extended = 0x80000;
        const int useHandles = 0x100;
        var handleList = new IntPtr(0x20002);
        var block = new StringBuilder();
        foreach (var pair in environment.OrderBy(p => p.Key, StringComparer.OrdinalIgnoreCase)) block.Append(pair.Key).Append('=').Append(pair.Value).Append('\0');
        block.Append('\0');

        IntPtr size = IntPtr.Zero;
        InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref size);
        IntPtr attributes = Marshal.AllocHGlobal(size), text = Marshal.StringToHGlobalUni(block.ToString());
        var pinned = GCHandle.Alloc(handles, GCHandleType.Pinned);
        try
        {
            Check(InitializeProcThreadAttributeList(attributes, 1, 0, ref size));
            Check(UpdateProcThreadAttribute(attributes, 0, handleList, pinned.AddrOfPinnedObject(), new IntPtr(IntPtr.Size * handles.Length), IntPtr.Zero, IntPtr.Zero));
            var info = new StartupInfo { Flags = useHandles, StdIn = handles[0], StdOut = handles[1], StdErr = handles[2], Attributes = attributes };
            info.Size = Marshal.SizeOf(info);
            IntPtr job = CreateJobObjectW(IntPtr.Zero, null);
            // When this program ends in any way, its helpers end too
            var limits = new JobLimits { Flags = 0x2000 };
            SetInformationJobObject(job, 9, ref limits, Marshal.SizeOf(limits));
            Check(CreateProcessW(program, new StringBuilder($"\"{program}\" {arguments}"), IntPtr.Zero, IntPtr.Zero, true, suspended | unicode | extended | detached, text, folder, ref info, out var made));
            AssignProcessToJobObject(job, made.Process);
            ResumeThread(made.Thread);
            CloseHandle(made.Thread);
            return (made.Process, job);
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
    [DllImport("kernel32.dll")]
    private static extern void DeleteProcThreadAttributeList(IntPtr list);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateJobObjectW(IntPtr security, string? name);
    [DllImport("kernel32.dll")]
    private static extern bool SetInformationJobObject(IntPtr job, int kind, ref JobLimits limits, int size);
    [DllImport("kernel32.dll")]
    private static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
    [DllImport("kernel32.dll")]
    private static extern bool TerminateJobObject(IntPtr job, uint code);
    [DllImport("kernel32.dll")]
    private static extern uint ResumeThread(IntPtr thread);
    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);
}
