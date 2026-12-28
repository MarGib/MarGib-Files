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

    /// <summary>A frame of a film as Explorer shows it, or null.</summary>
    public static BitmapSource? Frame(string path, int size)
    {
        IntPtr bitmap = IntPtr.Zero;
        object? item = null;
        try
        {
            var id = typeof(IShellItemImageFactory).GUID;
            SHCreateItemFromParsingName(path, IntPtr.Zero, ref id, out item);
            if (((IShellItemImageFactory)item).GetImage(new SizeOfImage { Width = size, Height = size }, 0x9, out bitmap) != 0) return null; // a picture of the content and never an icon, also a larger one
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

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SHGetFileInfo(string path, uint attributes, out FileInfoOfShell info, int size, uint flags);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    private static extern void SHCreateItemFromParsingName(string path, IntPtr context, ref Guid id, [MarshalAs(UnmanagedType.IUnknown)] out object item);
    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr handle);
}
