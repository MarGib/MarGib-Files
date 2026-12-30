using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace MarGibFiles.Phone;

/// <summary>
/// The folder for the copies, and the disk it is on. The disk is known by its own number, because another one can get the
/// same letter. All places are told from the folder.
/// </summary>
public class PhoneDisk
{
    public const string PartFolder = ".margib-part";
    public const int Full = unchecked((int)0x80070070), HandleFull = unchecked((int)0x80070027), Protected = unchecked((int)0x80070013);

    private readonly string _fromRoot;

    public string Target { get; private set; }
    public string Volume { get; }

    public PhoneDisk(string target, string volume = "")
    {
        Target = Path.GetFullPath(target).TrimEnd('\\');
        if (Target.EndsWith(":", StringComparison.Ordinal)) Target += "\\";
        string root = Path.GetPathRoot(Target);
        _fromRoot = Target.Substring(root.Length).TrimStart('\\');
        Volume = volume.Length > 0 ? volume : VolumeOf(root) ?? "";
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool GetVolumeInformationW(string root, StringBuilder? label, int labelSize, out uint serial, out uint longest, out uint flags, StringBuilder system, int systemSize);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool GetDiskFreeSpaceExW(string folder, out ulong free, out ulong total, out ulong allFree);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string path, uint access, FileShare share, IntPtr security, FileMode mode, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool ReadFile(SafeFileHandle file, IntPtr buffer, int size, out int read, IntPtr overlapped);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool FlushFileBuffers(SafeFileHandle file);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileSizeEx(SafeFileHandle file, out long size);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr VirtualAlloc(IntPtr address, UIntPtr size, uint type, uint protection);
    [DllImport("kernel32.dll")]
    private static extern bool VirtualFree(IntPtr address, UIntPtr size, uint type);

    /// <summary>The same folder of a disk, whatever letter the disk has now.</summary>
    public static bool IsSameFolder(string a, string b) => string.Equals(WithoutRoot(a), WithoutRoot(b), StringComparison.OrdinalIgnoreCase);
    private static string WithoutRoot(string path) => path.Substring(Path.GetPathRoot(path).Length).Trim('\\');

    /// <summary>The number of the disk with this root, and null when there is none.</summary>
    public static string? VolumeOf(string root)
    {
        if (!root.EndsWith("\\", StringComparison.Ordinal)) root += "\\";
        var system = new StringBuilder(64);
        if (!GetVolumeInformationW(root, null, 0, out uint serial, out _, out _, system, 64) || !GetDiskFreeSpaceExW(root, out _, out ulong total, out _)) return null;
        return $"{serial:x8}-{total:x}";
    }

    private static readonly string[] Clouds = { "OneDrive", "Dropbox", "Google Drive", "iCloud", "MEGA", "Nextcloud", "ownCloud", "pCloud", "Proton Drive" };

    /// <summary>What the rest of the program knows about clouds.</summary>
    public static Func<string, bool> IsKnownCloud = _ => false;

    /// <summary>A folder that is sent to the cloud, as far as its name or the name of its disk tell.</summary>
    public static bool IsCloud(string path)
    {
        if (IsKnownCloud(path)) return true;
        if (path.Split('\\').Any(p => Clouds.Any(c => p.StartsWith(c, StringComparison.OrdinalIgnoreCase)))) return true;
        try { return Path.GetPathRoot(path) is { Length: 3 } root && new DriveInfo(root) is { IsReady: true } d && Clouds.Any(c => d.VolumeLabel.StartsWith(c, StringComparison.OrdinalIgnoreCase)); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { return false; }
    }

    /// <summary>On a disk of this computer. Of a server or a cloud nobody knows what is really stored there.</summary>
    public bool IsLocal
    {
        get
        {
            try { return Path.GetPathRoot(Target) is { Length: 3 } root && new DriveInfo(root).DriveType is DriveType.Fixed or DriveType.Removable && !IsCloud(Target) && !FolderPhone.IsPhoneLink(Target); }
            catch (Exception ex) when (ex is IOException or ArgumentException) { return false; }
        }
    }

    public static string FormatOf(string root)
    {
        var system = new StringBuilder(64);
        return GetVolumeInformationW(root.TrimEnd('\\') + "\\", null, 0, out _, out _, out _, system, 64) ? system.ToString() : "";
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool GetDiskFreeSpaceW(string root, out uint sectors, out uint bytes, out uint free, out uint total);

    /// <summary>The unit in which a disk gives space to files.</summary>
    public static int ClusterOf(string root) => GetDiskFreeSpaceW(root.TrimEnd('\\') + "\\", out uint sectors, out uint bytes, out _, out _) && sectors * bytes is > 0 and var size ? (int)size : 4096;

    protected virtual string NumberOf(string root) => VolumeOf(root) ?? "";

    /// <summary>The disk has still the same letter, and it is not another one with this letter.</summary>
    public virtual bool IsInPlace => NumberOf(Path.GetPathRoot(Target)) == Volume;

    public static IOException Away() => new("The disk is not there.", unchecked((int)0x80070015));

    /// <summary>Looks for the same disk, also under another letter.</summary>
    public virtual bool IsHere()
    {
        if (IsInPlace) return true;
        string root = Path.GetPathRoot(Target);
        foreach (string drive in Environment.GetLogicalDrives())
            if (drive != root && Volume.Length > 0 && NumberOf(drive) == Volume) { Target = Path.Combine(drive, _fromRoot); return true; }
        return false;
    }

    public virtual long Free => GetDiskFreeSpaceExW(Path.GetPathRoot(Target), out ulong free, out _, out _) ? (long)free : 0;

    /// <summary>Paths longer than 260 signs need this form.</summary>
    public static string Long(string path) => path.StartsWith(@"\\?\", StringComparison.Ordinal) ? path : path.StartsWith(@"\\", StringComparison.Ordinal) ? @"\\?\UNC\" + path.Substring(2) : @"\\?\" + path;

    public string PathOf(string place) => Long(place.Length == 0 ? Target : Path.Combine(Target, place));

    public virtual void Prepare()
    {
        Directory.CreateDirectory(PathOf(""));
        new DirectoryInfo(PathOf(PartFolder)).Create();
        try { File.SetAttributes(PathOf(PartFolder), FileAttributes.Hidden | FileAttributes.Directory); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>False after a disk went away so suddenly that Windows could not write the new folders to it.</summary>
    public virtual bool IsPrepared => Directory.Exists(PathOf(PartFolder));

    /// <summary>Removes the folder for parts when nothing is in it.</summary>
    public void CleanUp()
    {
        try { Directory.Delete(PathOf(PartFolder)); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>Programs that look for viruses open a new file for a moment, and then nobody else may have it.</summary>
    internal static T WhenFree<T>(Func<T> work)
    {
        for (int n = 1; ; n++)
            try { return work(); }
            catch (IOException ex) when (n < 8 && ex.HResult is unchecked((int)0x80070020) or unchecked((int)0x80070021)) { System.Threading.Thread.Sleep(20 * n); }
    }

    public virtual Stream OpenPart(string part) => WhenFree(() => new FileStream(PathOf(part), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.Read, 1));
    public virtual void Flush(Stream part) => ((FileStream)part).Flush(true);

    /// <summary>Null when there is no such file. A disk that is away is an error, or all copies would seem to be lost.</summary>
    public FileInfo? Look(string place)
    {
        var info = new FileInfo(PathOf(place));
        return info.Exists ? info : IsInPlace ? null : throw Away();
    }

    public virtual void SetTime(string place, DateTime time) => WhenFree(() => { File.SetLastWriteTime(PathOf(place), time); return 0; });

    /// <summary>Gives a part its name. Fails when the name is taken in the meantime.</summary>
    public virtual void Move(string part, string place)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(PathOf(place))!);
        WhenFree(() => { File.Move(PathOf(part), PathOf(place)); return 0; });
    }

    /// <summary>
    /// Makes the disk write also the name of a file. Windows keeps new names in its memory for a while, and shows them from
    /// there, so reading the file again would not tell that a power failure can still take it away. False when it is not
    /// known to be written.
    /// </summary>
    public virtual bool Settle(string place)
    {
        const uint write = 0x40000000, folders = 0x02000000;
        string folder = Path.GetDirectoryName(PathOf(place))!;
        // A whole disk may be flushed only by an administrator, and a file and a folder by everybody
        if (_settled != folder && Flush(folder)) _settled = folder;
        return Flush(PathOf(place));

        static bool Flush(string path)
        {
            using var file = CreateFileW(path, write, FileShare.ReadWrite | FileShare.Delete, IntPtr.Zero, FileMode.Open, folders, IntPtr.Zero);
            return !file.IsInvalid && FlushFileBuffers(file);
        }
    }
    private string _settled = "";

    public virtual void Delete(string place) => WhenFree(() => { File.Delete(PathOf(place)); return 0; });

    /// <summary>All files in the folder, without the parts.</summary>
    public IEnumerable<(string Place, string Name, long Size, DateTime Modified)> Files()
    {
        var folders = new Stack<string>();
        folders.Push("");
        while (folders.Count > 0)
        {
            string folder = folders.Pop();
            List<FileSystemInfo> all;
            try { all = new DirectoryInfo(PathOf(folder)).EnumerateFileSystemInfos().ToList(); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException && IsInPlace) { continue; }
            foreach (var e in all)
            {
                string place = folder.Length == 0 ? e.Name : folder + "\\" + e.Name;
                if (e is FileInfo file) yield return (place, e.Name, file.Length, file.LastWriteTime);
                else if ((e.Attributes & FileAttributes.ReparsePoint) == 0 && e.Name != PartFolder) folders.Push(place);
            }
        }
    }

    /// <summary>
    /// Reads a file from the disk itself and not from the memory where Windows keeps what was just written. The answer says
    /// whether that was possible; a server on the network does not offer it.
    /// </summary>
    public virtual bool ReadFromDisk(string place, Action<byte[], int> take)
    {
        const uint noBuffering = 0x20000000, sequential = 0x08000000, read = 0x80000000;
        bool isDirect = true;
        var file = CreateFileW(PathOf(place), read, FileShare.ReadWrite | FileShare.Delete, IntPtr.Zero, FileMode.Open, noBuffering | sequential, IntPtr.Zero);
        if (file.IsInvalid)
        {
            int error = Marshal.GetLastWin32Error();
            if (error is not (1 or 50 or 87)) throw Error(error);
            isDirect = false;
            file = CreateFileW(PathOf(place), read, FileShare.ReadWrite | FileShare.Delete, IntPtr.Zero, FileMode.Open, sequential, IntPtr.Zero);
            if (file.IsInvalid) throw Error(Marshal.GetLastWin32Error());
        }
        // Whole sectors of every disk, and not more memory than a small file needs
        int size = GetFileSizeEx(file, out long length) && length < 4 << 20 ? (int)(length / 65536 + 1) * 65536 : 4 << 20;
        IntPtr memory = VirtualAlloc(IntPtr.Zero, (UIntPtr)size, 0x3000, 4);
        try
        {
            if (memory == IntPtr.Zero) throw new OutOfMemoryException();
            var bytes = new byte[size];
            while (true)
            {
                if (!ReadFile(file, memory, size, out int n, IntPtr.Zero))
                {
                    int error = Marshal.GetLastWin32Error();
                    if (error == 38) break; // the end
                    throw Error(error);
                }
                if (n == 0) break;
                Marshal.Copy(memory, bytes, 0, n);
                take(bytes, n);
                if (n % 4096 != 0) break; // the end; a next place would not be at the beginning of a sector
            }
        }
        finally
        {
            if (memory != IntPtr.Zero) VirtualFree(memory, UIntPtr.Zero, 0x8000);
            file.Dispose();
        }
        return isDirect;

        static IOException Error(int code) => new(new System.ComponentModel.Win32Exception(code).Message, unchecked((int)(0x80070000 | (uint)code)));
    }
}
