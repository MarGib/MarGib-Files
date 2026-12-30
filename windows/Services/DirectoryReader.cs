using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace MarGibFiles.Services;

/// <summary>One entry of a folder, with everything the list shows, from a single system call.</summary>
public readonly struct DirectoryEntry
{
    public DirectoryEntry(string name, FileAttributes attributes, long size, long lastWrite)
    {
        Name = name;
        Attributes = attributes;
        Size = size;
        _lastWrite = lastWrite;
    }

    private readonly long _lastWrite;
    public string Name { get; }
    public FileAttributes Attributes { get; }
    public long Size { get; }
    public DateTime Modified => _lastWrite > 0 ? DateTime.FromFileTime(_lastWrite) : DateTime.MinValue;
    public DateTime ModifiedUtc => _lastWrite > 0 ? DateTime.FromFileTimeUtc(_lastWrite) : DateTime.MinValue;
    public bool IsDirectory => (Attributes & FileAttributes.Directory) != 0;
    public bool IsHidden => (Attributes & FileAttributes.Hidden) != 0;

    /// <summary>A link to another place. Following it while walking a tree could go round in circles.</summary>
    public bool IsLink => (Attributes & FileAttributes.ReparsePoint) != 0 && !IsCloudOnly;

    // Offline, RecallOnOpen, RecallOnDataAccess: reading the content would download the file
    public bool IsCloudOnly => ((int)Attributes & (0x1000 | 0x40000 | 0x400000)) != 0;
}

/// <summary>
/// Reads folders with the Windows call that returns names, sizes, dates and attributes together,
/// in large blocks. The .NET 4.8 classes make an object and two strings more for every file,
/// and stop at paths longer than 260 characters.
/// </summary>
public static class DirectoryReader
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct FindData
    {
        public uint Attributes;
        public uint CreatedLow, CreatedHigh;
        public uint AccessedLow, AccessedHigh;
        public uint WrittenLow, WrittenHigh;
        public uint SizeHigh, SizeLow;
        public uint Reserved0, Reserved1;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string ShortName;
    }

    private sealed class FindHandle : SafeHandleZeroOrMinusOneIsInvalid
    {
        public FindHandle() : base(true) { }
        protected override bool ReleaseHandle() => FindClose(handle);
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern FindHandle FindFirstFileExW(string path, int infoLevel, out FindData data, int searchOp, IntPtr filter, int flags);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool FindNextFileW(FindHandle handle, out FindData data);

    [DllImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool FindClose(IntPtr handle);

    private const int BasicInfo = 1, LargeFetch = 2;
    private const int ErrorFileNotFound = 2, ErrorNoMoreFiles = 18;

    /// <summary>Reads folders of servers, whose paths are addresses. Throws the same as <see cref="Read"/>.</summary>
    public static Func<string, List<DirectoryEntry>> ReadServer = _ => new List<DirectoryEntry>();

    public static bool IsAddress(string path) => path.IndexOf("://", StringComparison.Ordinal) is 3 or 4;

    /// <summary>The number of an error after which a server answers no more, and going on through its folders has no sense.</summary>
    public const int Gone = -1;

    public static string ParentOf(string path) => IsAddress(path) ? path.TrimEnd('/') is var p ? p.Substring(0, p.LastIndexOf('/')) : "" : Path.GetDirectoryName(path.TrimEnd('\\'))?.TrimEnd('\\') ?? "";

    /// <summary>A folder to which names can be added.</summary>
    public static string Slashed(string folder) => IsAddress(folder) ? folder.TrimEnd('/') + "/" : folder.TrimEnd('\\') + "\\";

    /// <summary>Lists a folder. Throws <see cref="Win32Exception"/> with the Windows message when it cannot be read.</summary>
    public static List<DirectoryEntry> Read(string folder)
    {
        if (IsAddress(folder)) return ReadServer(folder);
        var result = new List<DirectoryEntry>();
        using var handle = FindFirstFileExW(LongPath(Path.Combine(folder, "*")), BasicInfo, out var data, 0, IntPtr.Zero, LargeFetch);
        if (handle.IsInvalid)
        {
            int error = Marshal.GetLastWin32Error();
            if (error == ErrorFileNotFound) return result; // an empty root folder has not even "."
            throw new Win32Exception(error);
        }
        do
        {
            if (data.Name == "." || data.Name == "..") continue;
            result.Add(new DirectoryEntry(data.Name, (FileAttributes)data.Attributes,
                ((long)data.SizeHigh << 32) | data.SizeLow, ((long)data.WrittenHigh << 32) | data.WrittenLow));
        }
        while (FindNextFileW(handle, out data));

        int last = Marshal.GetLastWin32Error();
        if (last != 0 && last != ErrorNoMoreFiles && result.Count == 0) throw new Win32Exception(last);
        return result;
    }

    /// <summary>The same as <see cref="Read"/>, but a folder that cannot be read counts as empty.</summary>
    public static List<DirectoryEntry> TryRead(string folder)
    {
        try { return Read(folder); }
        catch (Win32Exception ex) when (ex.NativeErrorCode != Gone) { return new List<DirectoryEntry>(); }
    }

    internal static string LongPath(string path)
    {
        if (path.Length < 248 || path.StartsWith(@"\\?\", StringComparison.Ordinal)) return path;
        return path.StartsWith(@"\\", StringComparison.Ordinal) ? @"\\?\UNC\" + path.Substring(2) : @"\\?\" + path;
    }
}
