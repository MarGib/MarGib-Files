using System;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media.Imaging;

namespace MarGibFiles.Services;

/// <summary>What Windows itself knows about a file.</summary>
internal static class ShellFile
{
    /// <summary>In the words of the system, such as "JPEG image", when it speaks the language of the program. Otherwise the extension.</summary>
    public static string Kind(string name)
    {
        string ending = Path.GetExtension(name).TrimStart('.').ToUpperInvariant();
        if (CultureInfo.InstalledUICulture.TwoLetterISOLanguageName != LocalizationService.CurrentCode) return ending;
        // The file itself is not touched, so its name is enough
        return SHGetFileInfo(name, 0x80, out var info, Marshal.SizeOf<FileInfoOfShell>(), 0x410) != IntPtr.Zero ? info.TypeName : ending;
    }

    /// <summary>A picture of the content as Explorer shows it, such as a frame of a film, or null, and what Windows knows about the film.</summary>
    /// <param name="isCloudOnly">Only what is on this computer already is taken, and the file stays in the cloud.</param>
    public static BitmapSource? Frame(string path, int size, out string dimensions, out string duration, bool isCloudOnly = false)
    {
        dimensions = duration = "";
        IntPtr bitmap = IntPtr.Zero;
        object? item = null;
        try
        {
            var id = typeof(IShellItemImageFactory).GUID;
            SHCreateItemFromParsingName(path, IntPtr.Zero, ref id, out item);
            if (!isCloudOnly && item is IShellItem2 about)
            {
                uint Fact(int number) => about.GetUInt32(new FactOfShell("64440491-4C8B-11D1-8B70-080036B11A03", number), out uint value) == 0 ? value : 0;
                var (width, height) = (Fact(3), Fact(4));
                if (width > 0 && height > 0) dimensions = Fact(99) is 90 or 270 ? $"{height} × {width}" : $"{width} × {height}"; // films of phones are often turned
                if (about.GetUInt64(new FactOfShell("64440490-4C8B-11D1-8B70-080036B11A03", 3), out ulong ticks) == 0 && ticks > 0) duration = Controls.PlayerView.Clock(ticks / 1e7);
            }
            if (((IShellItemImageFactory)item).GetImage(new SizeOfImage { Width = size, Height = size }, isCloudOnly ? 0x19 : 0x9, out bitmap) != 0) return null; // a picture of the content and never an icon, also a larger one
            var picture = Imaging.CreateBitmapSourceFromHBitmap(bitmap, IntPtr.Zero, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
            picture.Freeze();
            return picture;
        }
        catch (Exception ex) when (ex is COMException or IOException or UnauthorizedAccessException or ArgumentException or InvalidCastException) { return null; }
        finally
        {
            if (bitmap != IntPtr.Zero) DeleteObject(bitmap);
            if (item != null) Marshal.ReleaseComObject(item);
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct FileInfoOfShell
    {
        public IntPtr Icon;
        public int IconIndex;
        public uint Attributes;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string DisplayName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 80)] public string TypeName;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SizeOfImage { public int Width, Height; }

    [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItemImageFactory
    {
        [PreserveSig] int GetImage(SizeOfImage size, int flags, out IntPtr bitmap);
    }

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    private sealed class FactOfShell
    {
        public Guid Group;
        public int Number;
        public FactOfShell(string group, int number) { Group = new Guid(group); Number = number; }
    }

    [ComImport, Guid("7e9fb0d3-919f-4307-ab2e-9b1860310c93"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItem2
    {
        void BindToHandler(); void GetParent(); void GetDisplayName(); void GetAttributes(); void Compare(); // the order matters, these are not used
        void GetPropertyStore(); void GetPropertyStoreWithCreateObject(); void GetPropertyStoreForKeys(); void GetPropertyDescriptionList(); void Update(); void GetProperty();
        void GetCLSID(); void GetFileTime(); void GetInt32(); void GetString();
        [PreserveSig] int GetUInt32([In] FactOfShell key, out uint value);
        [PreserveSig] int GetUInt64([In] FactOfShell key, out ulong value);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SHGetFileInfo(string path, uint attributes, out FileInfoOfShell info, int size, uint flags);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    private static extern void SHCreateItemFromParsingName(string path, IntPtr context, ref Guid id, [MarshalAs(UnmanagedType.IUnknown)] out object item);
    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr handle);
}
