using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using MarGibFiles.Services;

namespace MarGibFiles.Phone;

/// <summary>A phone or a camera on a cable. A connection only reads, unless it was made for changes.</summary>
public sealed class CablePhone : IPhoneSource
{
    private const int NoSuchObject = unchecked((int)0x80042009);

    private readonly string _device;
    private readonly PortableDevices.Connection _connection;

    /// <param name="serial">Empty for any phone; otherwise this very one is looked for, in whatever socket it is now.</param>
    /// <param name="writes">Asks Windows for the right to change the phone, which copying never does.</param>
    public CablePhone(string device, string serial = "", bool writes = false)
    {
        PortableDevices.Connection? found = null;
        foreach (var d in PortableDevices.List().OrderBy(d => d.Id != device))
        {
            if (serial.Length == 0 && d.Id != device) continue;
            found = Try(() => new PortableDevices.Connection(d.Id, writes && PhoneRules.ChangesPhones));
            if (serial.Length == 0 || SerialOf(found, d.Id) == serial) { _device = d.Id; Name = d.Name; break; }
            found.Dispose();
            found = null;
        }
        _connection = found ?? throw new PhoneException(PhoneReason.Away);
        _device ??= device;
        Name ??= "";
        Serial = SerialOf(_connection, _device);
        // Pictures only, instead of files, is another way of talking
        Route = IsApple(_device) ? PhoneRoute.IPhone : _connection.DeviceText(6).StartsWith("PTP", StringComparison.OrdinalIgnoreCase) ? PhoneRoute.CableImages : PhoneRoute.Cable;
    }

    // Only files that Android gives over a cable: what an iPhone does with its photos in the cloud cannot be known here
    public bool MayDelete => _connection.MayWrite && Route == PhoneRoute.Cable;
    public void Delete(PhoneFile file) => Try(() => { _connection.Delete(file.Id); return true; });
    public void Send(string folder, string name, DateTime modified, long size, Func<byte[], int> read) => Try(() => { _connection.Send(NumberOf(folder), name, modified, size, read); return true; });
    public void Rename(PhoneFile file, string name) => Try(() => { _connection.Rename(file.Id, name); return true; });
    public void NewFolder(string parent, string name) => Try(() => { _connection.NewFolder(NumberOf(parent), name); return true; });
    private string NumberOf(string folder) => Find(folder) ?? throw new PhoneException(PhoneReason.Gone);

    /// <summary>Null only when the phone is there and says that it does not have this file.</summary>
    public PhoneFile? Stat(PhoneFile file)
    {
        if (Try(() => _connection.Look(file.Id)) is { } e) return FileOf(e, file.Path);
        if (!Try(() => _connection.Read(PortableDevices.Connection.Root).Any(s => s.IsFolder))) throw new PhoneException(PhoneReason.Away);
        return null;
    }

    public long Free => Try(() => _connection.Read(PortableDevices.Connection.Root).Where(e => e.IsFolder).ToList().Sum(s => _connection.SpaceOf(s.Id).Free));

    /// <summary>The storages, each with its free space and its size.</summary>
    public List<(string Name, long Free, long Total)> Spaces() => Try(() => _connection.Read(PortableDevices.Connection.Root).Where(e => e.IsFolder).ToList()
        .Select(s => _connection.SpaceOf(s.Id) is var space ? (s.Name, space.Free, space.Total) : default).ToList());

    public static bool IsApple(string device) => device.IndexOf("vid_05ac", StringComparison.OrdinalIgnoreCase) >= 0;

    /// <summary>Some cameras have no number of their own, and then the socket has to do.</summary>
    private static string SerialOf(PortableDevices.Connection connection, string device) => connection.DeviceText(9) is { Length: > 0 } serial ? serial : device;

    public string Name { get; }
    public string Serial { get; }
    public PhoneRoute Route { get; }
    public bool MayConvert => Route == PhoneRoute.IPhone;
    public bool GivesParts => _connection.GivesParts;

    private static T Try<T>(Func<T> work)
    {
        try { return work(); }
        catch (IOException ex) when (ex is not PhoneException) { throw new PhoneException(ex.Message, ex); }
    }

    public PhoneState Look()
    {
        if (PortableDevices.List().All(d => d.Id != _device)) return PhoneState.Gone;
        // A phone that is locked, or that is only being charged, is there but shows no storage
        return Try(() => _connection.Read(PortableDevices.Connection.Root).Any(e => e.IsFolder)) ? PhoneState.Ready : Route == PhoneRoute.IPhone ? PhoneState.Locked : PhoneState.Charging;
    }

    public void List(Action<PhoneFile> found, CancellationToken cancel) => Try(() =>
    {
        var storages = _connection.Read(PortableDevices.Connection.Root).Where(e => e.IsFolder).ToList();
        foreach (var storage in storages)
        {
            var folders = new Stack<(string Id, string Path)>();
            folders.Push((storage.Id, storage.Name));
            while (folders.Count > 0)
            {
                cancel.ThrowIfCancellationRequested();
                var (id, path) = folders.Pop();
                foreach (var e in id == storage.Id ? Top(id) : Entries(id))
                {
                    // Thumbnails and the bin of Android begin with a dot. Folders of programs cannot be read by anybody
                    if (e.Name.StartsWith(".", StringComparison.Ordinal)) continue;
                    string full = path + "/" + e.Name;
                    if (!e.IsFolder) { if (PhoneMedia.KindOf(e.Name) != MediaKind.Other) found(FileOf(e, full)); }
                    else if (!full.EndsWith("/Android/data", StringComparison.OrdinalIgnoreCase) && !full.EndsWith("/Android/obb", StringComparison.OrdinalIgnoreCase)) folders.Push((e.Id, full));
                }
            }
        }
        // A phone whose cable comes out just ends its lists, without an error, and they look whole
        if (Look() != PhoneState.Ready) throw new PhoneException(PhoneReason.Away);
        foreach (var storage in storages) Top(storage.Id);
        return true;
    });

    /// <summary>The numbers of folders seen in this connection.</summary>
    private readonly Dictionary<string, string> _folders = new(StringComparer.Ordinal) { [""] = PortableDevices.Connection.Root };

    public List<PhoneFile>? Browse(string path) => Try(() => Find(path) is { } id ? ReadFolder(path, id) : null);

    private List<PhoneFile> ReadFolder(string path, string id)
    {
        var all = new List<PhoneFile>();
        foreach (var e in path.Length == 0 ? _connection.Read(id).Where(e => e.IsFolder).ToList() : path.IndexOf('/') < 0 ? Top(id) : Entries(id))
        {
            var file = FileOf(e, path.Length == 0 ? e.Name : path + "/" + e.Name);
            if (file.IsFolder) _folders[file.Path] = e.Id;
            all.Add(file);
        }
        return all;
    }

    private string? Find(string path)
    {
        if (_folders.TryGetValue(path, out string known)) return known;
        int at = path.LastIndexOf('/');
        string parent = at < 0 ? "" : path.Substring(0, at);
        if (Find(parent) is not { } id) return null;
        ReadFolder(parent, id);
        return _folders.TryGetValue(path, out known) ? known : null;
    }

    private static PhoneFile FileOf(PortableDevices.Entry e, string path) => new() { Path = path, Id = e.Id, Name = e.Name, Size = e.Size, Modified = e.Modified, IsFolder = e.IsFolder };

    /// <summary>What a storage holds. While another program copies from the phone, all its lists are empty, without an error.</summary>
    private List<PortableDevices.Entry> Top(string storage)
    {
        var all = Entries(storage);
        if (all.Count == 0 && _connection.SpaceOf(storage) is var space && (space.Total == 0 || space.Total - space.Free > 64 << 20)) throw new PhoneException(PhoneReason.Busy);
        return all;
    }

    private List<PortableDevices.Entry> Entries(string folder)
    {
        try { return _connection.ReadAtOnce(folder, _ => { }) ?? _connection.Read(folder).ToList(); }
        catch (IOException ex) when (ex.InnerException?.HResult == NoSuchObject) { return new List<PortableDevices.Entry>(); } // it was deleted this very moment
    }

    public Stream Open(PhoneFile file, long from, out long begins)
    {
        long start = begins = 0;
        if (GivesParts)
        {
            begins = from;
            return new Parts(_connection, file, from);
        }
        var stream = Try(() => _connection.Open(file.Id, from, out start));
        begins = start;
        return stream;
    }

    public void Interrupt() => _connection.Interrupt();
    public void Dispose() => _connection.Dispose();

    /// <summary>A file read with short questions, each of them answered to its end, so that it may be left at any time.</summary>
    private sealed class Parts : Stream
    {
        private readonly PortableDevices.Connection _connection;
        private readonly PhoneFile _file;
        private long _at;

        public Parts(PortableDevices.Connection connection, PhoneFile file, long at) { _connection = connection; _file = file; _at = at; }

        public override int Read(byte[] buffer, int offset, int count) => Try(() =>
        {
            count = (int)Math.Min(Math.Min(count, 8 << 20), _file.Size - _at);
            if (count <= 0)
            {
                // The end of the file as it was in the list. It may have grown since
                if (_connection.SizeOf(_file.Id) != _file.Size) throw new PhoneException(PhoneReason.Changed);
                return 0;
            }
            int n = _connection.ReadPart(_file.Id, _at, buffer, offset, count);
            _at += n;
            return n;
        });

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => _file.Size;
        public override long Position { get => _at; set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}

/// <summary>A memory card, a camera with a letter, or any folder.</summary>
public sealed class FolderPhone : IPhoneSource
{
    private readonly string _folder;

    // On a memory card files are deleted in the panel, as on every disk
    public bool MayDelete => false;
    public void Delete(PhoneFile file) => throw new NotSupportedException();
    public void Send(string folder, string name, DateTime modified, long size, Func<byte[], int> read) => throw new NotSupportedException();
    public void Rename(PhoneFile file, string name) => throw new NotSupportedException();
    public void NewFolder(string parent, string name) => throw new NotSupportedException();
    public PhoneFile? Stat(PhoneFile file) => new FileInfo(PhoneDisk.Long(file.Id)) is { Exists: true } f ? new PhoneFile { Path = file.Path, Id = file.Id, Name = file.Name, Size = f.Length, Modified = f.LastWriteTime } : null;
    public long Free => -1;

    public FolderPhone(string folder) => _folder = Path.GetFullPath(folder);

    public string Name => _folder;
    public string Serial => (PhoneDisk.VolumeOf(Path.GetPathRoot(_folder)) ?? "") + _folder.Substring(Path.GetPathRoot(_folder).Length).ToUpperInvariant();
    public PhoneRoute Route => IsPhoneLink(_folder) ? PhoneRoute.CrossDevice : PhoneRoute.Folder;
    public bool MayConvert => false;
    public bool GivesParts => true;

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern uint GetFinalPathNameByHandleW(Microsoft.Win32.SafeHandles.SafeFileHandle file, System.Text.StringBuilder path, int size, uint flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(string path, uint access, FileShare share, IntPtr security, FileMode mode, uint flags, IntPtr template);

    public static string PhoneLinkFolder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "CrossDevice");

    /// <summary>
    /// A folder in which Phone Link shows a phone over the network. It looks like the phone itself, but it is slow, reading
    /// often fails, and what is read stays on the disk of the system.
    /// </summary>
    public static bool IsPhoneLink(string path)
    {
        if (IsInside(path)) return true;
        // A link may lead there
        using var folder = CreateFileW(path, 0, FileShare.ReadWrite | FileShare.Delete, IntPtr.Zero, FileMode.Open, 0x02000000, IntPtr.Zero);
        if (folder.IsInvalid) return false;
        var real = new System.Text.StringBuilder(2048);
        return GetFinalPathNameByHandleW(folder, real, real.Capacity, 0) > 0 && IsInside(real.ToString().Replace(@"\\?\", ""));

        static bool IsInside(string p) => (p.TrimEnd('\\') + "\\").StartsWith(PhoneLinkFolder + "\\", StringComparison.OrdinalIgnoreCase);
    }

    public PhoneState Look() => Directory.Exists(_folder) ? PhoneState.Ready : PhoneState.Gone;

    public void List(Action<PhoneFile> found, CancellationToken cancel)
    {
        if (!Directory.Exists(_folder)) throw new PhoneException(PhoneReason.Away);
        var folders = new Stack<(string Full, string Path)>();
        folders.Push((_folder, Top));
        while (folders.Count > 0)
        {
            cancel.ThrowIfCancellationRequested();
            var (full, path) = folders.Pop();
            List<FileSystemInfo> all;
            try { all = new DirectoryInfo(PhoneDisk.Long(full)).EnumerateFileSystemInfos().ToList(); }
            catch (UnauthorizedAccessException) { continue; }
            catch (IOException ex) { throw new PhoneException(ex.Message, ex); }
            foreach (var e in all)
            {
                if (e.Name.StartsWith(".", StringComparison.Ordinal)) continue;
                if (e is FileInfo f) { if (PhoneMedia.KindOf(f.Name) != MediaKind.Other) found(new PhoneFile { Path = path + "/" + f.Name, Id = Path.Combine(full, f.Name), Name = f.Name, Size = f.Length, Modified = f.LastWriteTime }); }
                else if ((e.Attributes & FileAttributes.ReparsePoint) == 0) folders.Push((Path.Combine(full, e.Name), path + "/" + e.Name));
            }
        }
    }

    private string Top => Path.GetFileName(_folder) is { Length: > 0 } name ? name : _folder.TrimEnd('\\', ':');

    public List<PhoneFile>? Browse(string path)
    {
        if (path.Length == 0) return new List<PhoneFile> { new() { Path = Top, Id = _folder, Name = Top, IsFolder = true } };
        string folder = Path.Combine(_folder, path.Substring(Math.Min(path.Length, Top.Length)).TrimStart('/').Replace('/', '\\'));
        try
        {
            return new DirectoryInfo(PhoneDisk.Long(folder)).EnumerateFileSystemInfos().Select(e => new PhoneFile
            {
                Path = path + "/" + e.Name, Id = Path.Combine(folder, e.Name), Name = e.Name, IsFolder = e is DirectoryInfo, Size = (e as FileInfo)?.Length ?? 0, Modified = e.LastWriteTime
            }).ToList();
        }
        catch (DirectoryNotFoundException) { return null; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { throw new PhoneException(ex.Message, ex); }
    }

    public Stream Open(PhoneFile file, long from, out long begins)
    {
        begins = from;
        try
        {
            var stream = new FileStream(PhoneDisk.Long(file.Id), FileMode.Open, FileAccess.Read, FileShare.Read, 1, FileOptions.SequentialScan) { Position = from };
            if (stream.Length == file.Size) return stream;
            stream.Dispose();
            throw new PhoneException(PhoneReason.Changed);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException && ex is not PhoneException) { throw new PhoneException(ex.Message, ex); }
    }

    public void Interrupt() { }
    public void Dispose() { }
}

/// <summary>What is connected, also when it cannot be read yet.</summary>
public static class PhoneFinder
{
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    private static extern int CM_Get_Device_ID_List_SizeW(out int length, string filter, uint flags);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    private static extern int CM_Get_Device_ID_ListW(string filter, [Out] char[] list, int length, uint flags);

    // Samsung, Google, Apple, Xiaomi, Huawei, Honor, Motorola, Sony, LG, OnePlus, OPPO, vivo, HTC, Nokia and HMD, ZTE
    private static readonly string[] Makers = { "04E8", "18D1", "05AC", "2717", "12D1", "339B", "22B8", "0FCE", "1004", "2A70", "22D9", "2D95", "0BB4", "0421", "2E04", "19D2" };

    /// <summary>
    /// A device of a maker of phones is on the cable. Makers have other things too, so this is only a guess, for the words
    /// that help to connect a phone.
    /// </summary>
    public static bool IsAnythingLikeAPhoneOnUsb()
    {
        const uint ofUsb = 1, present = 0x100;
        if (CM_Get_Device_ID_List_SizeW(out int length, "USB", ofUsb | present) != 0 || length < 2) return false;
        var list = new char[length];
        return CM_Get_Device_ID_ListW("USB", list, length, ofUsb | present) == 0
            && new string(list).ToUpperInvariant().Split('\0').Any(id => Makers.Any(m => id.StartsWith(@"USB\VID_" + m, StringComparison.Ordinal)));
    }

    /// <summary>The names of phones that Phone Link shows now.</summary>
    public static List<string> OnPhoneLink()
    {
        try
        {
            return new DirectoryInfo(FolderPhone.PhoneLinkFolder).EnumerateDirectories().Where(d => (d.Attributes & FileAttributes.ReparsePoint) != 0)
                .Select(d => System.Text.RegularExpressions.Regex.Replace(d.Name, @" \(\d+\)$", "")).Distinct().ToList();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return new List<string>(); }
    }

    /// <summary>Memory cards and cameras with a letter: the folder with their photos.</summary>
    public static List<string> Cards()
    {
        var found = new List<string>();
        foreach (var d in DriveInfo.GetDrives())
            try
            {
                if (d.DriveType != DriveType.Removable || !d.IsReady) continue;
                string photos = Path.Combine(d.RootDirectory.FullName, "DCIM");
                if (Directory.Exists(photos)) found.Add(photos);
            }
            catch (IOException) { }
        return found;
    }
}
