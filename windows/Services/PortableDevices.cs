using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;
using System.Threading;

namespace MarGibFiles.Services;

/// <summary>
/// iPhones, phones with Android (MTP or PTP) and cameras, which Windows does not show as disks. They are read
/// through Windows Portable Devices, a part of Windows. Only a connection made for changes can change anything.
/// </summary>
internal static class PortableDevices
{
    public sealed class Device
    {
        public Device(string id, string name) { Id = id; Name = name; }
        public string Id { get; }
        public string Name { get; }
    }

    private static readonly Dictionary<string, DateTime> Seen = new();

    /// <summary>How long the program has known that this device is connected.</summary>
    public static TimeSpan SeenFor(string id) { lock (Seen) return Seen.TryGetValue(id, out var since) ? DateTime.UtcNow - since : TimeSpan.Zero; }

    /// <summary>The devices that are connected now, without memory sticks and disks, which have a letter. May take a moment.</summary>
    public static List<Device> List()
    {
        var found = new List<Device>();
        IPortableDeviceManager? manager = null;
        try
        {
            manager = (IPortableDeviceManager)new PortableDeviceManagerClass();
            manager.RefreshDeviceList();
            int count = 0;
            manager.GetDevices(null, ref count);
            if (count == 0) return found;
            var ids = new IntPtr[count];
            manager.GetDevices(ids, ref count);
            foreach (string id in ids.Take(count).Select(TakeString))
            {
                if (id.IndexOf("wpdbusenum", StringComparison.OrdinalIgnoreCase) >= 0 || id.IndexOf("usbstor", StringComparison.OrdinalIgnoreCase) >= 0) continue;
                found.Add(new Device(id, NameOf(manager, id)));
            }
            lock (Seen)
            {
                foreach (string gone in Seen.Keys.Except(found.Select(d => d.Id)).ToList()) Seen.Remove(gone);
                foreach (var d in found) if (!Seen.ContainsKey(d.Id)) Seen[d.Id] = DateTime.UtcNow;
            }
        }
        catch (Exception ex) when (IsDeviceError(ex)) { } // editions of Windows without media features do not have this part
        finally { Release(manager); }
        return found;
    }

    private static string NameOf(IPortableDeviceManager manager, string id)
    {
        foreach (bool friendly in new[] { true, false })
        {
            int size = 0;
            int code = friendly ? manager.GetDeviceFriendlyName(id, null, ref size) : manager.GetDeviceDescription(id, null, ref size);
            if (size <= 1) continue;
            var text = new StringBuilder(size);
            code = friendly ? manager.GetDeviceFriendlyName(id, text, ref size) : manager.GetDeviceDescription(id, text, ref size);
            if (code >= 0 && text.Length > 0) return text.ToString();
        }
        return "MTP";
    }

    private static string TakeString(IntPtr memory)
    {
        if (memory == IntPtr.Zero) return "";
        string text = Marshal.PtrToStringUni(memory) ?? "";
        Marshal.FreeCoTaskMem(memory);
        return text;
    }

    /// <summary>.NET turns some codes of COM into exceptions of its own.</summary>
    private static bool IsDeviceError(Exception ex) => ex is COMException or ArgumentException or UnauthorizedAccessException or NotImplementedException or InvalidOperationException or IOException;

    private static void Release(object? com)
    {
        if (com != null) Marshal.ReleaseComObject(com);
    }

    /// <summary>One file or folder on a device.</summary>
    public sealed class Entry
    {
        public string Id = "", Name = "";
        public bool IsFolder;
        public long Size;
        public DateTime Modified;
    }

    /// <summary>An open connection. It may be used from any thread of the background, one call at a time.</summary>
    public sealed class Connection : IDisposable
    {
        private static readonly PropertyKey
            ObjectId = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 2), ParentId = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 3), Format = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 6),
            ObjectName = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 4), ContentType = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 7),
            ObjectSize = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 11), FileName = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 12),
            Created = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 18), Modified = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 19), Authored = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 20),
            ClientName = new("204D9F0C-2292-4080-9F42-40664E70F859", 2), ClientVersion = new("204D9F0C-2292-4080-9F42-40664E70F859", 3), DesiredAccess = new("204D9F0C-2292-4080-9F42-40664E70F859", 9),
            WholeFile = new("E81E79BE-34F0-41BF-B53F-F1A06AE87842", 0);

        private static readonly Guid Folder = new("27E2E392-A111-48E0-AB0C-E17705A05F85"), Storage = new("99ED0160-17FF-4C44-9D98-1D7A6F941921"), File = new("0085E0A6-8D34-45D7-BC5C-447E59C73D48"), AllFormats = new("C1F62EB2-4BB3-479C-9CFA-05B5F3A57B22");
        private const int GenericRead = unchecked((int)0x80000000), GenericWrite = 0x40000000, NotFound = unchecked((int)0x80070490), NoSuchFile = unchecked((int)0x80070002), NoSuchHandle = unchecked((int)0x80042009);

        public const string Root = "DEVICE";

        private readonly IPortableDevice _device;
        private readonly IPortableDeviceContent _content;
        private readonly IPortableDeviceProperties _properties;
        private readonly IPortableDeviceResources _resources;
        private readonly IPortableDeviceKeyCollection _wanted;

        /// <exception cref="IOException">The device is busy, locked or gone.</exception>
        /// <param name="writes">Also the right to change files. Without it the device refuses every change.</param>
        public Connection(string id, bool writes = false)
        {
            try
            {
                var client = (IPortableDeviceValues)new PortableDeviceValuesClass();
                client.SetStringValue(ClientName, "MarGib Files");
                client.SetUnsignedIntegerValue(ClientVersion, 3);
                client.SetUnsignedIntegerValue(DesiredAccess, unchecked((uint)(writes ? GenericRead | GenericWrite : GenericRead)));
                MayWrite = writes;
                _device = (IPortableDevice)new PortableDeviceFTMClass();
                _device.Open(id, client);
                _device.Content(out _content);
                _content.Properties(out _properties);
                _content.Transfer(out _resources);
                _wanted = (IPortableDeviceKeyCollection)new PortableDeviceKeyCollectionClass();
                foreach (var key in new[] { ObjectId, ObjectName, ContentType, ObjectSize, FileName, Created, Modified, Authored }) _wanted.Add(key);
            }
            catch (Exception ex) when (IsDeviceError(ex)) { throw new IOException(ex.Message, ex); }
        }

        public bool MayWrite { get; }

        /// <summary>A file as it is now, and null when the device says that there is none.</summary>
        public Entry? Look(string id)
        {
            try { return Describe(id) is { Name.Length: > 0 } entry ? entry : null; }
            catch (IOException ex) when (ex.InnerException?.HResult is NotFound or NoSuchFile or NoSuchHandle) { return null; }
        }

        /// <summary>Deletes one file, and never a folder with something in it.</summary>
        public void Delete(string id)
        {
            var ids = (IPortableDevicePropVariantCollection)new PortableDevicePropVariantCollectionClass();
            var text = new PropVariant { Type = 31, Value = Marshal.StringToCoTaskMemUni(id).ToInt64() };
            try
            {
                ids.Add(text);
                _content.Delete(0, ids, IntPtr.Zero);
            }
            catch (Exception ex) when (IsDeviceError(ex)) { throw new IOException(ex.Message, ex); }
            finally
            {
                PropVariantClear(ref text);
                Release(ids);
            }
        }

        /// <summary>Makes a file with all its bytes. The device is told the size first and waits for all of them.</summary>
        public void Send(string folder, string name, DateTime modified, long size, Func<byte[], int> read)
        {
            var values = NewObject(folder, name, File);
            values.SetUnsignedLargeIntegerValue(ObjectSize, (ulong)size);
            var date = new PropVariant { Type = 7, Value = BitConverter.DoubleToInt64Bits(modified.ToOADate()) };
            values.SetValue(Modified, date);
            IStream? stream = null;
            try
            {
                int block = 0;
                _content.CreateObjectWithPropertiesAndData(values, out stream, ref block, IntPtr.Zero);
                var bytes = new byte[Math.Max(1 << 16, Math.Min(block, 1 << 20))];
                long left = size;
                try
                {
                    for (int n; left > 0; left -= n)
                    {
                        if ((n = read(bytes)) <= 0 || n > left) throw new IOException("The size of the file has changed.");
                        stream.Write(bytes, n, IntPtr.Zero);
                    }
                }
                catch (Exception) when (left > 0)
                {
                    // Without this the device would wait for the rest
                    try { ((IPortableDeviceDataStream)stream).Cancel(); }
                    catch (Exception ex) when (IsDeviceError(ex)) { }
                    throw;
                }
                stream.Commit(0);
            }
            catch (Exception ex) when (IsDeviceError(ex) && ex is not IOException) { throw new IOException(ex.Message, ex); }
            finally { Release(stream); Release(values); }
        }

        public void NewFolder(string parent, string name)
        {
            var values = NewObject(parent, name, Folder);
            try { _content.CreateObjectWithPropertiesOnly(values, IntPtr.Zero); }
            catch (Exception ex) when (IsDeviceError(ex)) { throw new IOException(ex.Message, ex); }
            finally { Release(values); }
        }

        public void Rename(string id, string name)
        {
            var values = (IPortableDeviceValues)new PortableDeviceValuesClass();
            IPortableDeviceValues? answer = null;
            try
            {
                values.SetStringValue(FileName, name);
                _properties.SetValues(id, values, out answer);
                if (answer.GetErrorValue(FileName, out int code) >= 0 && code < 0) throw new IOException(Marshal.GetExceptionForHR(code)?.Message, code);
            }
            catch (Exception ex) when (IsDeviceError(ex) && ex is not IOException) { throw new IOException(ex.Message, ex); }
            finally { Release(answer); Release(values); }
        }

        private static IPortableDeviceValues NewObject(string parent, string name, Guid type)
        {
            var values = (IPortableDeviceValues)new PortableDeviceValuesClass();
            values.SetStringValue(ParentId, parent);
            values.SetStringValue(ObjectName, name);
            values.SetStringValue(FileName, name);
            values.SetGuidValue(ContentType, type);
            if (type != Folder) values.SetGuidValue(Format, new Guid("30000000-AE6C-4804-98BA-C57B46965FE7")); // a file of no special kind
            return values;
        }

        public (long Free, long Total) SpaceOf(string storage)
        {
            return (Number(5), Number(4));

            long Number(int number)
            {
                var key = new PropertyKey("01A3057A-74D6-4E80-BEA7-DC4C212CE50A", number);
                var values = ValuesOf(storage, key);
                try { return values != null && values.GetUnsignedLargeIntegerValue(key, out ulong size) >= 0 ? (long)size : 0; }
                finally { Release(values); }
            }
        }

        /// <summary>A text about the device itself: 6 is the way it talks, 8 the model, 9 its number.</summary>
        public string DeviceText(int number)
        {
            var key = new PropertyKey("26D4979A-E643-4626-9E2B-736DC0C92FDC", number);
            var values = ValuesOf(Root, key);
            try { return values != null && values.GetStringValue(key, out var text) >= 0 ? TakeString(text) : ""; }
            finally { Release(values); }
        }

        /// <summary>The size of a file now, and -1 when it is not there any more.</summary>
        public long SizeOf(string id)
        {
            var values = ValuesOf(id, ObjectSize);
            try { return values != null && values.GetUnsignedLargeIntegerValue(ObjectSize, out ulong size) >= 0 ? (long)size : -1; }
            finally { Release(values); }
        }

        private IPortableDeviceValues? ValuesOf(string id, PropertyKey key)
        {
            var keys = (IPortableDeviceKeyCollection)new PortableDeviceKeyCollectionClass();
            keys.Add(key);
            try
            {
                _properties.GetValues(id, keys, out var values);
                return values;
            }
            catch (Exception ex) when (IsDeviceError(ex)) { return null; }
            finally { Release(keys); }
        }

        /// <summary>What is in a folder, or the storages of the device for <see cref="Root"/>.</summary>
        public IEnumerable<Entry> Read(string folder)
        {
            IEnumPortableDeviceObjectIDs objects;
            try { _content.EnumObjects(0, folder, null, out objects); }
            catch (Exception ex) when (IsDeviceError(ex)) { throw new IOException(ex.Message, ex); }
            try
            {
                var ids = new IntPtr[64];
                while (true)
                {
                    int code = objects.Next(ids.Length, ids, out int count);
                    if (code < 0) throw new IOException(Marshal.GetExceptionForHR(code)?.Message);
                    foreach (string id in ids.Take(count).Select(TakeString).ToList()) yield return Describe(id);
                    if (code != 0 || count == 0) yield break;
                }
            }
            finally { Release(objects); }
        }

        private Entry Describe(string id)
        {
            IPortableDeviceValues values;
            try { _properties.GetValues(id, _wanted, out values); }
            catch (Exception ex) when (IsDeviceError(ex)) { throw new IOException(ex.Message, ex); }
            try { return EntryOf(values, id); }
            finally { Release(values); }
        }

        private static Entry EntryOf(IPortableDeviceValues values, string id)
        {
            string Text(PropertyKey key) => values.GetStringValue(key, out var text) >= 0 ? TakeString(text) : "";
            string name = Text(FileName);
            bool typed = values.GetGuidValue(ContentType, out var type) >= 0;
            return new Entry
            {
                Id = id.Length > 0 ? id : Text(ObjectId), Name = name.Length > 0 ? name : Text(ObjectName),
                IsFolder = typed && (type == Folder || type == Storage),
                Size = values.GetUnsignedLargeIntegerValue(ObjectSize, out ulong size) >= 0 ? (long)size : 0,
                Modified = new[] { Modified, Created, Authored }.Select(k => DateOf(values, k)).FirstOrDefault(d => d > DateTime.MinValue)
            };
        }

        /// <summary>
        /// The same as <see cref="Read"/>, with one question for the whole folder instead of one for each file. Null when the
        /// device does not know such questions.
        /// </summary>
        public List<Entry>? ReadAtOnce(string folder, Action<int> found)
        {
            if (_properties is not IPortableDevicePropertiesBulk bulk) return null;
            var answer = new BulkAnswer(folder, found);
            try
            {
                bulk.QueueGetValuesByObjectFormat(AllFormats, folder, 1, _wanted, answer, out var question);
                bulk.Start(question);
                answer.Ended.WaitOne();
            }
            catch (Exception ex) when (IsDeviceError(ex)) { return null; }
            return answer.Code >= 0 ? answer.Entries : null;
        }

        private sealed class BulkAnswer : IPortableDevicePropertiesBulkCallback
        {
            private readonly string _folder;
            private readonly Action<int> _found;
            private readonly Dictionary<string, Entry> _known = new();
            public readonly List<Entry> Entries = new();
            public readonly ManualResetEvent Ended = new(false);
            public int Code;

            public BulkAnswer(string folder, Action<int> found) { _folder = folder; _found = found; }

            public int OnStart(in Guid question) => 0;

            public int OnProgress(in Guid question, IPortableDeviceValuesCollection results)
            {
                results.GetCount(out uint count);
                for (uint i = 0; i < count; i++)
                {
                    results.GetAt(i, out var values);
                    var part = EntryOf(values, "");
                    Release(values);
                    if (part.Id.Length == 0 || part.Id == _folder) continue; // the folder itself is in the answer too
                    // A phone sends one property of all files, then the next one, so each file comes in several parts
                    if (!_known.TryGetValue(part.Id, out var entry)) { _known[part.Id] = part; Entries.Add(part); continue; }
                    if (entry.Name.Length == 0) entry.Name = part.Name;
                    if (part.Size > 0) entry.Size = part.Size;
                    if (part.Modified > DateTime.MinValue) entry.Modified = part.Modified;
                    entry.IsFolder |= part.IsFolder;
                }
                _found(Entries.Count);
                return 0;
            }

            public int OnEnd(in Guid question, int code)
            {
                Code = code;
                Ended.Set();
                return 0;
            }
        }

        private static DateTime DateOf(IPortableDeviceValues values, PropertyKey key)
        {
            if (values.GetValue(key, out var v) < 0) return DateTime.MinValue;
            try
            {
                const ushort date = 7, wideText = 31, fileTime = 64;
                switch (v.Type)
                {
                    case date: return DateTime.FromOADate(BitConverter.Int64BitsToDouble(v.Value));
                    case fileTime: return DateTime.FromFileTime(v.Value);
                    case wideText:
                        // "2026/12/28:14:05:33.000", as some drivers write it
                        string text = Marshal.PtrToStringUni(new IntPtr(v.Value)) ?? "";
                        return text.Length >= 19 && DateTime.TryParseExact(text.Substring(0, 19), "yyyy/MM/dd:HH:mm:ss", null, System.Globalization.DateTimeStyles.None, out var d) ? d : DateTime.MinValue;
                    default: return DateTime.MinValue;
                }
            }
            catch (ArgumentException) { return DateTime.MinValue; } // a date that cannot be
            finally { PropVariantClear(ref v); }
        }

        /// <summary>The content of a file from the given place, or from the beginning when the device cannot start in the middle.</summary>
        public Stream Open(string id, long from, out long begins)
        {
            try
            {
                int block = 0;
                _resources.GetStream(id, WholeFile, 0, ref block, out var stream);
                begins = 0;
                if (from > 0)
                {
                    try { stream.Seek(from, 0, IntPtr.Zero); begins = from; }
                    catch (Exception ex) when (IsDeviceError(ex))
                    {
                        // Its place is now unknown, so it is opened anew
                        Release(stream);
                        _resources.GetStream(id, WholeFile, 0, ref block, out stream);
                    }
                }
                return new DeviceStream(stream, Math.Max(1 << 16, Math.Min(block, 1 << 22)));
            }
            catch (Exception ex) when (IsDeviceError(ex)) { throw new IOException(ex.Message, ex); }
        }

        // ── A part of a file: the way of Android ──

        private const uint GetPartialObject64 = 0x95C1, IsFine = 0x2001;
        private bool? _givesParts;

        /// <summary>
        /// Android gives any part of a file in one short question. Reading a stream and leaving it in the middle would make
        /// the device send all the rest first, and nothing else could be asked for minutes.
        /// </summary>
        public bool GivesParts
        {
            get
            {
                if (_givesParts is { } known) return known;
                try
                {
                    var answer = Ask(11);
                    _givesParts = false;
                    if (answer.GetIPortableDevicePropVariantCollectionValue(new PropertyKey(Mtp, 1005), out var codes) < 0) return false;
                    codes.GetCount(out uint count);
                    for (uint i = 0; i < count; i++)
                    {
                        codes.GetAt(i, out var code);
                        if ((uint)code.Value == GetPartialObject64) _givesParts = true;
                    }
                }
                catch (IOException) { _givesParts = false; }
                return _givesParts == true;
            }
        }

        /// <summary>
        /// Reads bytes from a place of a file. The caller never asks for more than there is, because many phones hang then.
        /// </summary>
        public int ReadPart(string id, long from, byte[] bytes, int offset, int count)
        {
            // Phones of Samsung hang when an answer ends exactly with a packet of USB. The byte left out comes with the next question
            if ((count + 12) % 512 == 0) count--;
            var numbers = (IPortableDevicePropVariantCollection)new PortableDevicePropVariantCollectionClass();
            foreach (uint n in new[] { Convert.ToUInt32(id.Substring(1), 16), (uint)from, (uint)(from >> 32), (uint)count }) numbers.Add(new PropVariant { Type = 19, Value = n });
            var begun = Ask(13, v =>
            {
                v.SetUnsignedIntegerValue(new PropertyKey(Mtp, 1001), GetPartialObject64);
                v.SetIPortableDevicePropVariantCollectionValue(new PropertyKey(Mtp, 1002), numbers);
            });
            if (begun.GetStringValue(new PropertyKey(Mtp, 1006), out var text) < 0) throw new IOException("MTP");
            string context = TakeString(text);
            begun.GetUnsignedLargeIntegerValue(new PropertyKey(Mtp, 1007), out ulong total);
            int read = 0, wanted = (int)Math.Min(total, (ulong)count);
            try
            {
                var space = new byte[Math.Min(1 << 20, Math.Max(1, wanted))];
                while (read < wanted)
                {
                    int part = Math.Min(space.Length, wanted - read);
                    var answer = Ask(15, v =>
                    {
                        v.SetStringValue(new PropertyKey(Mtp, 1006), context);
                        v.SetUnsignedIntegerValue(new PropertyKey(Mtp, 1008), (uint)part);
                        v.SetBufferValue(new PropertyKey(Mtp, 1012), space, (uint)part);
                    });
                    answer.GetUnsignedIntegerValue(new PropertyKey(Mtp, 1009), out uint got);
                    if (answer.GetBufferValue(new PropertyKey(Mtp, 1012), out var memory, out uint size) < 0) break;
                    int n = (int)Math.Min(got, Math.Min(size, (uint)part));
                    Marshal.Copy(memory, bytes, offset + read, n);
                    Marshal.FreeCoTaskMem(memory);
                    if (n == 0) break;
                    read += n;
                }
            }
            finally
            {
                var end = Ask(17, v => v.SetStringValue(new PropertyKey(Mtp, 1006), context));
                if (end.GetUnsignedIntegerValue(new PropertyKey(Mtp, 1003), out uint code) >= 0 && code != IsFine) throw new IOException($"MTP 0x{code:X4}");
            }
            return read;
        }

        private const string Mtp = "4D545058-1A2E-4106-A357-771E0819FC56", Common = "F0422A9C-5DC8-4440-B5BD-5DF28835658A";

        /// <summary>Tells Windows that a command changes nothing, so that a connection for reading may send it.</summary>
        private static readonly PropertyKey ReadsOnly = new("10E54A3E-052D-4777-A13C-DE7614BE2BC4", 3);

        private IPortableDeviceValues Ask(uint command, Action<IPortableDeviceValues>? fill = null)
        {
            try
            {
                var question = (IPortableDeviceValues)new PortableDeviceValuesClass();
                question.SetGuidValue(new PropertyKey(Common, 1001), new Guid(Mtp));
                question.SetUnsignedIntegerValue(new PropertyKey(Common, 1002), command);
                question.SetUnsignedIntegerValue(ReadsOnly, 1);
                fill?.Invoke(question);
                _device.SendCommand(0, question, out var answer);
                if (answer.GetErrorValue(new PropertyKey(Common, 1003), out int code) >= 0 && code < 0) throw new IOException(Marshal.GetExceptionForHR(code)?.Message, code);
                return answer;
            }
            catch (Exception ex) when (IsDeviceError(ex) && ex is not IOException) { throw new IOException(ex.Message, ex.HResult); }
        }

        /// <summary>Ends a call that is waiting for the device. The only method that may be used at the same time as another.</summary>
        public void Interrupt()
        {
            try { _device.Cancel(); }
            catch (Exception ex) when (IsDeviceError(ex)) { }
        }

        public void Dispose()
        {
            try { _device.Close(); }
            catch (Exception ex) when (IsDeviceError(ex)) { }
            foreach (object com in new object[] { _wanted, _resources, _properties, _content, _device }) Release(com);
        }
    }

    /// <summary>Reads a file of a device. .NET has no such wrapper of its own.</summary>
    private sealed class DeviceStream : Stream
    {
        private readonly IStream _stream;
        private readonly byte[] _block;
        private readonly IntPtr _count = Marshal.AllocCoTaskMem(4);
        private int _at, _filled;

        public DeviceStream(IStream stream, int block) { _stream = stream; _block = new byte[block]; }

        public override int Read(byte[] buffer, int offset, int count)
        {
            if (_at == _filled)
            {
                // Devices are fastest with blocks of the size they ask for
                try { _stream.Read(_block, _block.Length, _count); }
                catch (Exception ex) when (IsDeviceError(ex)) { throw new IOException(ex.Message, ex); }
                _at = 0;
                _filled = Marshal.ReadInt32(_count);
                if (_filled == 0) return 0;
            }
            int n = Math.Min(count, _filled - _at);
            Buffer.BlockCopy(_block, _at, buffer, offset, n);
            _at += n;
            return n;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) { Release(_stream); Marshal.FreeCoTaskMem(_count); }
            base.Dispose(disposing);
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    // ── PortableDeviceApi.dll. The order of the methods is the interface, so also unused ones are listed. ──

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    internal readonly struct PropertyKey
    {
        public PropertyKey(string group, int number) { _group = new Guid(group); _number = number; }
        private readonly Guid _group;
        private readonly int _number;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct PropVariant
    {
        public ushort Type;
        private readonly ushort _r1, _r2, _r3;
        public long Value;
        private readonly IntPtr _rest;
    }

    [DllImport("ole32.dll")]
    private static extern int PropVariantClear(ref PropVariant value);

    [ComImport, Guid("0AF10CEC-2ECD-4B92-9581-34F6AE0637F3")] private class PortableDeviceManagerClass { }
    [ComImport, Guid("F7C0039A-4762-488A-B4B3-760EF9A1BA9B")] private class PortableDeviceFTMClass { }
    [ComImport, Guid("0C15D503-D017-47CE-9016-7B3F978721CC")] internal class PortableDeviceValuesClass { }
    [ComImport, Guid("DE2D022D-2480-43BE-97F0-D1FA2CF98F4F")] internal class PortableDeviceKeyCollectionClass { }

    [ComImport, Guid("A1567595-4C2F-4574-A6FA-ECEF917B9A40"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPortableDeviceManager
    {
        void GetDevices([In, Out, MarshalAs(UnmanagedType.LPArray)] IntPtr[]? ids, ref int count);
        void RefreshDeviceList();
        [PreserveSig] int GetDeviceFriendlyName([MarshalAs(UnmanagedType.LPWStr)] string id, [Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder? name, ref int size);
        [PreserveSig] int GetDeviceDescription([MarshalAs(UnmanagedType.LPWStr)] string id, [Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder? name, ref int size);
    }

    [ComImport, Guid("625E2DF8-6392-4CF0-9AD1-3CFA5F17775C"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPortableDevice
    {
        void Open([MarshalAs(UnmanagedType.LPWStr)] string id, IPortableDeviceValues client);
        void SendCommand(int flags, IPortableDeviceValues parameters, out IPortableDeviceValues results);
        void Content(out IPortableDeviceContent content);
        void Capabilities([MarshalAs(UnmanagedType.IUnknown)] out object capabilities);
        void Cancel();
        void Close();
    }

    [ComImport, Guid("6A96ED84-7C73-4480-9938-BF5AF477D426"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPortableDeviceContent
    {
        void EnumObjects(int flags, [MarshalAs(UnmanagedType.LPWStr)] string parent, IPortableDeviceValues? filter, out IEnumPortableDeviceObjectIDs objects);
        void Properties(out IPortableDeviceProperties properties);
        void Transfer(out IPortableDeviceResources resources);
        void CreateObjectWithPropertiesOnly(IPortableDeviceValues values, IntPtr id);
        void CreateObjectWithPropertiesAndData(IPortableDeviceValues values, out IStream data, ref int block, IntPtr cookie);
        void Delete(int options, IPortableDevicePropVariantCollection ids, IntPtr results);
    }

    [ComImport, Guid("10ECE955-CF41-4728-BFA0-41EEDF1BBF19"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IEnumPortableDeviceObjectIDs
    {
        [PreserveSig] int Next(int wanted, [Out, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 0)] IntPtr[] ids, out int count);
    }

    [ComImport, Guid("7F6D695C-03DF-4439-A809-59266BEEE3A6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPortableDeviceProperties
    {
        void GetSupportedProperties([MarshalAs(UnmanagedType.LPWStr)] string id, out IPortableDeviceKeyCollection keys);
        void GetPropertyAttributes([MarshalAs(UnmanagedType.LPWStr)] string id, in PropertyKey key, out IPortableDeviceValues attributes);
        void GetValues([MarshalAs(UnmanagedType.LPWStr)] string id, IPortableDeviceKeyCollection keys, out IPortableDeviceValues values);
        void SetValues([MarshalAs(UnmanagedType.LPWStr)] string id, IPortableDeviceValues values, out IPortableDeviceValues results);
    }

    [ComImport, Guid("88E04DB3-1012-4D64-9996-F703A950D3F4"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPortableDeviceDataStream
    {
        // The methods of IStream come first
        void Read(IntPtr bytes, int count, IntPtr read);
        void Write(IntPtr bytes, int count, IntPtr written);
        void Seek(long offset, int origin, IntPtr position);
        void SetSize(long size);
        void CopyTo(IntPtr stream, long count, IntPtr read, IntPtr written);
        void Commit(int flags);
        void Revert();
        void LockRegion(long offset, long count, int type);
        void UnlockRegion(long offset, long count, int type);
        void Stat(IntPtr statistics, int flags);
        void Clone(IntPtr stream);
        void GetObjectID(out IntPtr id);
        void Cancel();
    }

    [ComImport, Guid("08A99E2F-6D6D-4B80-AF5A-BAF2BCBE4CB9")] internal class PortableDevicePropVariantCollectionClass { }

    [ComImport, Guid("89B2E422-4F1B-4316-BCEF-A44AFEA83EB3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPortableDevicePropVariantCollection
    {
        void GetCount(out uint count);
        void GetAt(uint index, out PropVariant value);
        void Add(in PropVariant value);
    }

    [ComImport, Guid("482B05C0-4056-44ED-9E0F-5E23B009DA93"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPortableDevicePropertiesBulk
    {
        void QueueGetValuesByObjectList([MarshalAs(UnmanagedType.IUnknown)] object ids, IPortableDeviceKeyCollection keys, IPortableDevicePropertiesBulkCallback callback, out Guid question);
        void QueueGetValuesByObjectFormat(in Guid format, [MarshalAs(UnmanagedType.LPWStr)] string parent, uint depth, IPortableDeviceKeyCollection keys, IPortableDevicePropertiesBulkCallback callback, out Guid question);
        void QueueSetValuesByObjectList([MarshalAs(UnmanagedType.IUnknown)] object values, IPortableDevicePropertiesBulkCallback callback, out Guid question);
        void Start(in Guid question);
        void Cancel(in Guid question);
    }

    [ComImport, Guid("9DEACB80-11E8-40E3-A9F3-F557986A7845"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPortableDevicePropertiesBulkCallback
    {
        [PreserveSig] int OnStart(in Guid question);
        [PreserveSig] int OnProgress(in Guid question, IPortableDeviceValuesCollection results);
        [PreserveSig] int OnEnd(in Guid question, int code);
    }

    [ComImport, Guid("6E3F2D79-4E07-48C4-8208-D8C2E5AF4A99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPortableDeviceValuesCollection
    {
        void GetCount(out uint count);
        void GetAt(uint index, out IPortableDeviceValues values);
    }

    [ComImport, Guid("FD8878AC-D841-4D17-891C-E6829CDB6934"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPortableDeviceResources
    {
        void GetSupportedResources([MarshalAs(UnmanagedType.LPWStr)] string id, out IPortableDeviceKeyCollection keys);
        void GetResourceAttributes([MarshalAs(UnmanagedType.LPWStr)] string id, in PropertyKey key, out IPortableDeviceValues attributes);
        void GetStream([MarshalAs(UnmanagedType.LPWStr)] string id, in PropertyKey key, int mode, ref int block, out IStream stream);
    }

    [ComImport, Guid("DADA2357-E0AD-492E-98DB-DD61C53BA353"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPortableDeviceKeyCollection
    {
        void GetCount(out int count);
        void GetAt(int index, out PropertyKey key);
        void Add(in PropertyKey key);
    }

    [ComImport, Guid("6848F6F2-3155-4F86-B6F5-263EEEAB3143"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPortableDeviceValues
    {
        void GetCount(out int count);
        void GetAt(int index, out PropertyKey key, out PropVariant value);
        void SetValue(in PropertyKey key, in PropVariant value);
        [PreserveSig] int GetValue(in PropertyKey key, out PropVariant value);
        void SetStringValue(in PropertyKey key, [MarshalAs(UnmanagedType.LPWStr)] string value);
        [PreserveSig] int GetStringValue(in PropertyKey key, out IntPtr value);
        void SetUnsignedIntegerValue(in PropertyKey key, uint value);
        [PreserveSig] int GetUnsignedIntegerValue(in PropertyKey key, out uint value);
        void SetSignedIntegerValue(in PropertyKey key, int value);
        [PreserveSig] int GetSignedIntegerValue(in PropertyKey key, out int value);
        void SetUnsignedLargeIntegerValue(in PropertyKey key, ulong value);
        [PreserveSig] int GetUnsignedLargeIntegerValue(in PropertyKey key, out ulong value);
        void SetSignedLargeIntegerValue(in PropertyKey key, long value);
        [PreserveSig] int GetSignedLargeIntegerValue(in PropertyKey key, out long value);
        void SetFloatValue(in PropertyKey key, float value);
        [PreserveSig] int GetFloatValue(in PropertyKey key, out float value);
        void SetErrorValue(in PropertyKey key, int value);
        [PreserveSig] int GetErrorValue(in PropertyKey key, out int value);
        void SetKeyValue(in PropertyKey key, in PropertyKey value);
        [PreserveSig] int GetKeyValue(in PropertyKey key, out PropertyKey value);
        void SetBoolValue(in PropertyKey key, int value);
        [PreserveSig] int GetBoolValue(in PropertyKey key, out int value);
        void SetIUnknownValue(in PropertyKey key, [MarshalAs(UnmanagedType.IUnknown)] object value);
        [PreserveSig] int GetIUnknownValue(in PropertyKey key, out IntPtr value);
        void SetGuidValue(in PropertyKey key, in Guid value);
        [PreserveSig] int GetGuidValue(in PropertyKey key, out Guid value);
        void SetBufferValue(in PropertyKey key, [MarshalAs(UnmanagedType.LPArray)] byte[] value, uint size);
        [PreserveSig] int GetBufferValue(in PropertyKey key, out IntPtr value, out uint size);
        void SetIPortableDeviceValuesValue(in PropertyKey key, IPortableDeviceValues value);
        [PreserveSig] int GetIPortableDeviceValuesValue(in PropertyKey key, out IPortableDeviceValues value);
        void SetIPortableDevicePropVariantCollectionValue(in PropertyKey key, IPortableDevicePropVariantCollection value);
        [PreserveSig] int GetIPortableDevicePropVariantCollectionValue(in PropertyKey key, out IPortableDevicePropVariantCollection value);
    }
}
