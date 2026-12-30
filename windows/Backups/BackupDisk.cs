using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using MarGibFiles.Services;

namespace MarGibFiles.Backups;

/// <summary>What Windows is asked about the folders of clouds.</summary>
public static class BackupDisk
{
    /// <summary>The disk on which a folder really lies, also behind a link; empty when it cannot be found.</summary>
    public static string VolumeOf(string path)
    {
        var volume = new StringBuilder(300);
        if (!GetVolumePathNameW(SafeCopy.Long(Final(path)), volume, volume.Capacity)) return "";
        var id = new StringBuilder(60);
        return GetVolumeNameForVolumeMountPointW(volume.ToString(), id, id.Capacity) ? id.ToString() : volume.ToString();
    }

    private static string Final(string path)
    {
        using var folder = CreateFileW(SafeCopy.Long(path), 0, FileShare.ReadWrite | FileShare.Delete, IntPtr.Zero, FileMode.Open, 0x02000000, IntPtr.Zero);
        var name = new StringBuilder(1024);
        return !folder.IsInvalid && GetFinalPathNameByHandleW(folder, name, name.Capacity, 0) is > 0 and < 1024 ? name.ToString() : path;
    }

    /// <summary>Null when the disk does not say it.</summary>
    public static (long Free, long Total)? SpaceOf(string path) => GetDiskFreeSpaceExW(SafeCopy.Long(path).TrimEnd('\\') + "\\", out long free, out long total, IntPtr.Zero) ? (free, total) : null;

    /// <summary>How much has to stay free: a full disk of the system stops the whole computer.</summary>
    public static long ReserveOf(long total) => Math.Max(5L << 30, total / 20);

    /// <summary>A second name for a file on the same disk. Not every disk can do that, nor every cloud with files that are only in the account.</summary>
    public static bool Link(string file, string name) => CreateHardLinkW(SafeCopy.Long(name), SafeCopy.Long(file), IntPtr.Zero);

    /// <summary>In one step, so there is always either the old file or the new one.</summary>
    public static void Replace(string file, string with)
    {
        if (!MoveFileExW(SafeCopy.Long(with), SafeCopy.Long(file), 0x1 | 0x8)) throw Error();
    }

    public static void Move(string file, string to)
    {
        if (!MoveFileExW(SafeCopy.Long(file), SafeCopy.Long(to), 0x8)) throw Error();
    }

    private static IOException Error() { int code = Marshal.GetLastWin32Error(); return new IOException(new Win32Exception(code).Message, unchecked((int)0x80070000) | code); }

    // ── What the program of a cloud has done ──

    /// <summary>The program of this cloud tells Windows about its files.</summary>
    public static bool Tells(string folder)
    {
        try { return CfGetSyncRootInfoByPath(SafeCopy.Long(folder), 0, new byte[16], 16, out _) == 0; }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException) { return false; }
    }

    /// <summary>The same, but not for a folder that only lies within another cloud, such as MEGA in Documents that OneDrive keeps: what the other one says is no word about this one.</summary>
    public static bool TellsItself(string folder) => Tells(folder) && !(Path.GetDirectoryName(Final(folder).TrimEnd('\\')) is { } above && Tells(above));

    /// <summary>Whether the account has the file as it is here. Only for a cloud that tells.</summary>
    public static bool IsSent(string file)
    {
        const uint inSync = 8, invalid = 0xFFFFFFFF;
        // Windows shows older programs these files as if they were common ones
        sbyte before = RtlSetThreadPlaceholderCompatibilityMode(2);
        try
        {
            using var found = FindFirstFileW(SafeCopy.Long(file), out var data);
            if (found.IsInvalid) return false;
            uint state = CfGetPlaceholderStateFromAttributeTag(data.Attributes, data.Tag);
            return state != invalid && (state & inSync) != 0;
        }
        finally { if (before >= 0) RtlSetThreadPlaceholderCompatibilityMode(before); }
    }

    /// <summary>Asks the program of the cloud to keep the content only in the account, or always here as well.</summary>
    public static void Keep(string path, bool isHere)
    {
        const int pinned = 0x80000, unpinned = 0x100000;
        int now = GetFileAttributesW(SafeCopy.Long(path));
        if (now == -1 || !SetFileAttributesW(SafeCopy.Long(path), isHere ? now & ~unpinned | pinned : now & ~pinned | unpinned)) throw Error();
    }

    /// <summary>The same for a folder with all that is in it.</summary>
    /// <returns>Files and folders that could not be changed.</returns>
    public static int KeepAll(string path, bool isFolder, bool isHere)
    {
        int failed = 0;
        try { Keep(path, isHere); }
        catch (IOException) { failed++; }
        if (!isFolder) return failed;
        foreach (var e in DirectoryReader.TryRead(path))
            if (!e.IsLink) failed += KeepAll(Path.Combine(path, e.Name), e.IsDirectory, isHere);
        return failed;
    }

    // ── Windows ──

    // Without the 4, the times would move everything after them, and the tag would be read from a wrong place
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode, Pack = 4)]
    private struct FindData
    {
        public uint Attributes;
        public long Created, Accessed, Written;
        public uint SizeHigh, SizeLow, Tag, Reserved;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string ShortName;
    }

    private sealed class FindHandle : Microsoft.Win32.SafeHandles.SafeHandleZeroOrMinusOneIsInvalid
    {
        public FindHandle() : base(true) { }
        protected override bool ReleaseHandle() => FindClose(handle);
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern FindHandle FindFirstFileW(string path, out FindData data);
    [DllImport("kernel32.dll")] private static extern bool FindClose(IntPtr handle);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool GetVolumePathNameW(string path, StringBuilder volume, int size);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool GetVolumeNameForVolumeMountPointW(string point, StringBuilder name, int size);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern int GetFinalPathNameByHandleW(Microsoft.Win32.SafeHandles.SafeFileHandle file, StringBuilder path, int size, int flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(string path, int access, FileShare share, IntPtr security, FileMode mode, int flags, IntPtr template);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool GetDiskFreeSpaceExW(string path, out long free, out long total, IntPtr all);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool CreateHardLinkW(string name, string file, IntPtr security);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool MoveFileExW(string from, string to, int flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern int GetFileAttributesW(string path);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool SetFileAttributesW(string path, int attributes);
    [DllImport("ntdll.dll")] private static extern sbyte RtlSetThreadPlaceholderCompatibilityMode(sbyte mode);
    [DllImport("cldapi.dll", CharSet = CharSet.Unicode)] private static extern int CfGetSyncRootInfoByPath(string path, int kind, byte[] info, int size, out int written);
    [DllImport("cldapi.dll")] private static extern uint CfGetPlaceholderStateFromAttributeTag(uint attributes, uint tag);
}
