using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.VisualBasic.FileIO;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>
/// Copies one file so that no interruption can lose data. The copy grows under a temporary name next to
/// its destination; an existing file is replaced only when the new one is complete, and the source of
/// a move is deleted only after the copy was written to the disk and compared with it.
/// Windows does the copying itself, so dates, attributes and additional streams are kept.
/// </summary>
public static class SafeCopy
{
    public const string PartSuffix = ".mgpart";

    private delegate uint ProgressRoutine(long total, long done, long streamSize, long streamDone, uint stream, uint reason, IntPtr source, IntPtr target, IntPtr data);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CopyFileExW(string source, string target, ProgressRoutine? progress, IntPtr data, ref int cancel, int flags);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool MoveFileExW(string source, string target, int flags);

    private const int CopyAllowDecryptedDestination = 0x8, MoveReplaceExisting = 0x1, MoveWriteThrough = 0x8;
    private const uint ProgressContinue = 0, ProgressCancel = 1;
    private const int ErrorRequestAborted = 1235;

    /// <param name="onProgress">Gets the number of bytes copied so far; may block to pause or slow down the copying.</param>
    /// <param name="replace">An existing target goes to the Recycle Bin where the disk has one.</param>
    public static bool Copy(string source, string target, bool replace, bool verify, Action<long>? onProgress, CancellationToken cancel)
    {
        string part = target + PartSuffix;
        int stop = 0;
        bool isSaved = false;
        try
        {
            uint Report(long total, long done, long a, long b, uint c, uint d, IntPtr e, IntPtr f, IntPtr g)
            {
                try { onProgress?.Invoke(done); }
                catch (OperationCanceledException) { return ProgressCancel; }
                return cancel.IsCancellationRequested ? ProgressCancel : ProgressContinue;
            }
            ProgressRoutine routine = Report;
            bool ok = CopyFileExW(Long(source), Long(part), routine, IntPtr.Zero, ref stop, CopyAllowDecryptedDestination);
            int error = Marshal.GetLastWin32Error();
            GC.KeepAlive(routine);
            cancel.ThrowIfCancellationRequested();
            if (!ok) throw error == ErrorRequestAborted ? new OperationCanceledException() : ErrorOf(error);

            long size = new FileInfo(Long(source)).Length;
            if (new FileInfo(Long(part)).Length != size) throw new IOException(T("The copy has a different size than the original."));
            if (verify) Verify(source, part, cancel);

            if (File.Exists(Long(target)))
            {
                if (!replace) throw new IOException(T("A file with this name has appeared in the meantime."));
                isSaved = MoveToRecycleBin(target);
            }
            if (!MoveFileExW(Long(part), Long(target), (replace ? MoveReplaceExisting : 0) | MoveWriteThrough))
                throw ErrorOf(Marshal.GetLastWin32Error());
            return isSaved;
        }
        catch
        {
            TryDelete(part);
            throw;
        }
    }

    /// <summary>Copies to another disk, checks the copy and only then deletes the original.</summary>
    public static bool Move(string source, string target, bool replace, Action<long>? onProgress, CancellationToken cancel)
    {
        bool isSaved = Copy(source, target, replace, verify: true, onProgress, cancel);
        var attributes = File.GetAttributes(Long(source));
        if ((attributes & FileAttributes.ReadOnly) != 0) File.SetAttributes(Long(source), attributes & ~FileAttributes.ReadOnly);
        File.Delete(Long(source));
        return isSaved;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    private struct FileInformation { public uint Attributes; public long Created, Read, Written; public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow; }

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle file, out FileInformation information);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(string path, int access, FileShare share, IntPtr security, FileMode mode, int flags, IntPtr template);

    /// <summary>
    /// Whether two paths lead to one file or folder: through a link, another letter of a disk or a share. In doubt this is an
    /// error, because the one that is replaced would be the only one.
    /// </summary>
    public static bool IsSame(string a, string b)
    {
        if (Ask(a) is not { } p || Ask(b) is not { } q) return false;
        bool isFar = IsFar(a) || IsFar(b);
        // Two shares of one server count as two disks
        if ((p.IndexHigh | p.IndexLow) != 0 && (p.IndexHigh, p.IndexLow, p.SizeHigh, p.SizeLow, p.Written) == (q.IndexHigh, q.IndexLow, q.SizeHigh, q.SizeLow, q.Written) && (isFar || p.Volume == q.Volume)) return true;
        if (!isFar) return false;
        // Not every server has numbers for its files, but what is put into a folder is there on every way to it
        if (Directory.Exists(Long(a))) return IsOneFolder(a, b);
        return string.Equals(Path.GetFileName(a), Path.GetFileName(b), StringComparison.OrdinalIgnoreCase) && IsOneFolder(Path.GetDirectoryName(a)!, Path.GetDirectoryName(b)!);
    }

    /// <returns>Nothing when it is not there, as behind a link that leads nowhere.</returns>
    private static FileInformation? Ask(string path)
    {
        const int notFound = 2, noPath = 3, evenAFolder = 0x02000000;
        using var file = CreateFileW(Long(path), 0, FileShare.ReadWrite | FileShare.Delete, IntPtr.Zero, FileMode.Open, evenAFolder, IntPtr.Zero);
        if (!file.IsInvalid && GetFileInformationByHandle(file, out var found)) return found;
        int error = Marshal.GetLastWin32Error();
        return error is notFound or noPath ? null : throw ErrorOf(error);
    }

    /// <summary>Another folder under the same name has another number. Nothing when it is not there.</summary>
    public static string? NumberOf(string path) => Ask(path) is { } p ? $"{p.Volume}-{p.IndexHigh}-{p.IndexLow}" : null;

    /// <summary>
    /// Windows remembers what a server has said, so looking for the file on the other way could find an old answer. Only the
    /// server itself can tell that a name is taken.
    /// </summary>
    public static bool IsOneFolder(string a, string b)
    {
        const int exists = unchecked((int)0x80070050), inUse = unchecked((int)0x80070020);
        string name = Guid.NewGuid().ToString("N") + PartSuffix;
        using var trial = Make(b);
        try { using (Make(a)) return false; }
        catch (IOException ex) when (ex.HResult is exists or inUse) { return true; }
        catch (UnauthorizedAccessException) { return File.Exists(Long(Path.Combine(a, name))); } // nothing can be moved out of there

        FileStream Make(string folder) => new(Long(Path.Combine(folder, name)), FileMode.CreateNew, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete, 1, FileOptions.DeleteOnClose);
    }

    /// <summary>On another computer in the network, also under the letter of a disk.</summary>
    public static bool IsFar(string path)
    {
        try { return path.StartsWith(@"\\", StringComparison.Ordinal) || new DriveInfo(Path.GetPathRoot(path)!).DriveType == DriveType.Network; }
        catch (ArgumentException) { return true; }
    }

    /// <summary>A folder that only leads to another one.</summary>
    public static bool IsLink(string folder) => new DirectoryEntry("", File.GetAttributes(Long(folder)), 0, 0).IsLink;

    /// <summary>A new name on the same disk. Nothing is copied, so nothing can be interrupted.</summary>
    public static void Rename(string source, string target)
    {
        if (!MoveFileExW(Long(source), Long(target), 0)) throw ErrorOf(Marshal.GetLastWin32Error());
    }

    private static IOException ErrorOf(int code) => new(new Win32Exception(code).Message, unchecked((int)0x80070000) | code);

    private static void Verify(string source, string copy, CancellationToken cancel)
    {
        using (var flush = new FileStream(Long(copy), FileMode.Open, FileAccess.ReadWrite, FileShare.Read)) flush.Flush(flushToDisk: true);
        using var a = new FileStream(Long(source), FileMode.Open, FileAccess.Read, FileShare.Read, 1, FileOptions.SequentialScan);
        using var b = new FileStream(Long(copy), FileMode.Open, FileAccess.Read, FileShare.Read, 1, FileOptions.SequentialScan);
        byte[] x = new byte[1 << 20], y = new byte[1 << 20];
        while (true)
        {
            cancel.ThrowIfCancellationRequested();
            int n = Fill(a, x), m = Fill(b, y);
            if (n != m || memcmp(x, y, (UIntPtr)n) != 0) throw new IOException(T("The copy differs from the original. The original was kept."));
            if (n == 0) return;
        }

        static int Fill(Stream s, byte[] buffer)
        {
            int total = 0, read;
            while (total < buffer.Length && (read = s.Read(buffer, total, buffer.Length - total)) > 0) total += read;
            return total;
        }
    }

    [DllImport("msvcrt.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int memcmp(byte[] a, byte[] b, UIntPtr count);

    /// <summary>Moves a file to the Recycle Bin when its disk has one. Otherwise it stays, to be replaced in one step.</summary>
    /// <returns>Whether it is there now.</returns>
    public static bool MoveToRecycleBin(string path)
    {
        try
        {
            string root = Path.GetPathRoot(path) ?? "";
            if (path.Length >= 248 || root.StartsWith(@"\\", StringComparison.Ordinal) || new DriveInfo(root).DriveType != DriveType.Fixed) return false;
            FileSystem.DeleteFile(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
            return !File.Exists(path);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OperationCanceledException or ArgumentException) { return false; }
    }

    private static void TryDelete(string path)
    {
        try { File.Delete(Long(path)); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>The form of a path that Windows accepts beyond 260 characters.</summary>
    public static string Long(string path)
    {
        if (path.Length < 240 || path.StartsWith(@"\\?\", StringComparison.Ordinal)) return path;
        return path.StartsWith(@"\\", StringComparison.Ordinal) ? @"\\?\UNC\" + path.Substring(2) : @"\\?\" + path;
    }
}
