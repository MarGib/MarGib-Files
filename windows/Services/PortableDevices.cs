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
/// through Windows Portable Devices, a part of Windows; nothing is ever written to them.
/// </summary>
internal static class PortableDevices
{
    public sealed class Device
    {
        public Device(string id, string name) { Id = id; Name = name; }
        public string Id { get; }
        public string Name { get; }
    }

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
            ObjectName = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 4), ContentType = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 7),
            ObjectSize = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 11), FileName = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 12),
            Created = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 18), Modified = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 19), Authored = new("EF6B490D-5CD8-437A-AFFC-DA8B60EE4A3C", 20),
            ClientName = new("204D9F0C-2292-4080-9F42-40664E70F859", 2), ClientVersion = new("204D9F0C-2292-4080-9F42-40664E70F859", 3), DesiredAccess = new("204D9F0C-2292-4080-9F42-40664E70F859", 9),
            WholeFile = new("E81E79BE-34F0-41BF-B53F-F1A06AE87842", 0);

        private static readonly Guid Folder = new("27E2E392-A111-48E0-AB0C-E17705A05F85"), Storage = new("99ED0160-17FF-4C44-9D98-1D7A6F941921");
        private const int GenericRead = unchecked((int)0x80000000);

        public const string Root = "DEVICE";

        private readonly IPortableDevice _device;
        private readonly IPortableDeviceContent _content;
        private readonly IPortableDeviceProperties _properties;
        private readonly IPortableDeviceResources _resources;
        private readonly IPortableDeviceKeyCollection _wanted;

        /// <exception cref="IOException">The device is busy, locked or gone.</exception>
        public Connection(string id)
        {
            try
            {
                var client = (IPortableDeviceValues)new PortableDeviceValuesClass();
                client.SetStringValue(ClientName, "MarGib Files");
                client.SetUnsignedIntegerValue(ClientVersion, 3);
                client.SetUnsignedIntegerValue(DesiredAccess, unchecked((uint)GenericRead));
                _device = (IPortableDevice)new PortableDeviceFTMClass();
                _device.Open(id, client);
                _device.Content(out _content);
                _content.Properties(out _properties);
                _content.Transfer(out _resources);
                _wanted = (IPortableDeviceKeyCollection)new PortableDeviceKeyCollectionClass();
                foreach (var key in new[] { ObjectName, ContentType, ObjectSize, FileName, Created, Modified, Authored }) _wanted.Add(key);
            }
            catch (Exception ex) when (IsDeviceError(ex)) { throw new IOException(ex.Message, ex); }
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
            try
            {
                string Text(PropertyKey key) => values.GetStringValue(key, out var text) >= 0 ? TakeString(text) : "";
                string name = Text(FileName);
                bool typed = values.GetGuidValue(ContentType, out var type) >= 0;
                return new Entry
                {
                    Id = id, Name = name.Length > 0 ? name : Text(ObjectName),
                    IsFolder = typed && (type == Folder || type == Storage),
                    Size = values.GetUnsignedLargeIntegerValue(ObjectSize, out ulong size) >= 0 ? (long)size : 0,
                    Modified = new[] { Modified, Created, Authored }.Select(k => DateOf(values, k)).FirstOrDefault(d => d > DateTime.MinValue)
                };
            }
            finally { Release(values); }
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
    }
}
