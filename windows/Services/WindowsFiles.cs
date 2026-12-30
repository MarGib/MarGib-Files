using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using DataPackage = System.Runtime.InteropServices.ComTypes.IDataObject;

namespace MarGibFiles.Services;

/// <summary>
/// Programs that Windows knows for a file, and its windows "Open with" and "Properties". Parts of other programs answer here and some
/// are slow, so all of it runs in a thread of its own and never in the one of the window.
/// </summary>
internal static class WindowsFiles
{
    /// <summary>Files of more kinds than this are seldom meant for one program.</summary>
    private const int MostKinds = 5, MostPrograms = 10;

    public sealed class Program
    {
        public string Title = "", Name = "";
        public bool IsDefault;
        public ImageSource? Icon;
    }

    private static Dispatcher? _shell;
    private static DispatcherOperation? _last;

    /// <summary>The next thread is made when the last one is still held by something.</summary>
    private static Task<T> InShell<T>(Func<T> work)
    {
        if (_shell == null || _last is { Status: DispatcherOperationStatus.Executing or DispatcherOperationStatus.Pending })
        {
            var ready = new TaskCompletionSource<Dispatcher>();
            var thread = new Thread(() => { ready.SetResult(Dispatcher.CurrentDispatcher); Dispatcher.Run(); }) { IsBackground = true, Name = "Windows files" };
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
            _shell = ready.Task.Result;
        }
        var operation = _shell.InvokeAsync(work);
        _last = operation;
        return operation.Task;
    }

    private static List<string> KindsOf(IEnumerable<string> names) => names.Select(n => Path.GetExtension(n).ToLowerInvariant()).Distinct().Take(MostKinds + 1).ToList();

    /// <summary>Programs that open all of these files, the usual one first. Only the names are looked at, so nothing is fetched from a cloud.</summary>
    public static Task<List<Program>> ProgramsForAsync(IReadOnlyList<string> names) => InShell(() =>
    {
        var kinds = KindsOf(names);
        if (kinds.Count > MostKinds || kinds.Contains("")) return new List<Program>();
        List<Program>? common = null;
        foreach (string kind in kinds)
        {
            string? usual = UsualFor(kind);
            var here = new List<Program>();
            foreach (var handler in HandlersFor(kind))
                if (handler.GetName(out string name) == 0 && handler.GetUIName(out string title) == 0 && title.Length > 0 && !here.Exists(p => p.Name == name))
                    here.Add(new Program { Name = name, Title = title, IsDefault = title == usual, Icon = common == null ? IconOf(handler) : null });
            if (common == null) common = here;
            else
            {
                common.RemoveAll(p => !here.Exists(h => h.Name == p.Name));
                foreach (var p in common) p.IsDefault &= here.Exists(h => h.Name == p.Name && h.IsDefault);
            }
        }
        return common!.OrderByDescending(p => p.IsDefault).Take(MostPrograms).ToList();
    });

    /// <summary>Opens files that exist on a disk. The names go to the program as a list and never as a line of text.</summary>
    /// <returns>What Windows says when it did not work.</returns>
    public static Task<string?> OpenAsync(Program program, IReadOnlyList<string> files) => InShell(() =>
    {
        foreach (var handler in HandlersFor(KindsOf(files)[0]))
            if (handler.GetName(out string name) == 0 && name == program.Name)
                return Problem(handler.Invoke(PackageOf(files)));
        return Problem(FileNotFound);
    });

    /// <summary>The window of Windows with all programs. The usual one stays as it is.</summary>
    public static Task<string?> ChooseAsync(string file) => InShell(() =>
    {
        var ask = new OpenAsInfo { File = file, Flags = 0x4 | 0x20 }; // start it, and do not offer to remember it
        return Problem(SHOpenWithDialog(IntPtr.Zero, ref ask));
    });

    /// <summary>False when Windows does not show its window.</summary>
    public static Task<bool> ShowPropertiesAsync(IReadOnlyList<string> files) => InShell(() =>
    {
        try { return files.Count == 1 ? SHObjectProperties(IntPtr.Zero, 2, files[0], null) : SHMultiFileProperties(PackageOf(files), 0) == 0; }
        catch (COMException) { return false; }
    });

    private const int FileNotFound = unchecked((int)0x80070002), Cancelled = unchecked((int)0x800704C7);

    private static string? Problem(int result) => result >= 0 || result == Cancelled ? null : (result & 0x7FFF0000) == 0x70000 ? new Win32Exception(result & 0xFFFF).Message : Marshal.GetExceptionForHR(result)?.Message;

    private static IEnumerable<IAssocHandler> HandlersFor(string kind)
    {
        if (SHAssocEnumHandlers(kind, 1, out var all) != 0) yield break; // only the recommended ones
        var one = new IAssocHandler[1];
        while (all.Next(1, one, out int count) == 0 && count == 1) yield return one[0];
    }

    private static string? UsualFor(string kind)
    {
        int length = 0;
        AssocQueryStringW(0, 4, kind, null, null, ref length);
        if (length <= 1) return null;
        var text = new StringBuilder(length);
        return AssocQueryStringW(0, 4, kind, null, text, ref length) == 0 ? text.ToString() : null;
    }

    private static DataPackage PackageOf(IReadOnlyList<string> files)
    {
        var ids = new IntPtr[files.Count];
        try
        {
            for (int i = 0; i < ids.Length; i++) Marshal.ThrowExceptionForHR(SHParseDisplayName(files[i], IntPtr.Zero, out ids[i], 0, IntPtr.Zero));
            Marshal.ThrowExceptionForHR(SHCreateShellItemArrayFromIDLists(ids.Length, ids, out var array));
            Guid package = new("B8C0BD9F-ED24-455c-83E6-D5390C4FE8C4"), wanted = typeof(DataPackage).GUID;
            Marshal.ThrowExceptionForHR(array.BindToHandler(IntPtr.Zero, ref package, ref wanted, out object data));
            return (DataPackage)data;
        }
        finally { foreach (var id in ids) Marshal.FreeCoTaskMem(id); }
    }

    private static ImageSource? IconOf(IAssocHandler handler)
    {
        try
        {
            if (handler.GetIconLocation(out string place, out int index) != 0 || place.Length == 0) return null;
            if (place[0] == '@')
            {
                var path = new StringBuilder(1024);
                if (SHLoadIndirectString(place, path, path.Capacity, IntPtr.Zero) != 0) return null;
                var picture = new BitmapImage();
                picture.BeginInit();
                (picture.CacheOption, picture.DecodePixelWidth, picture.UriSource) = (BitmapCacheOption.OnLoad, 32, new Uri(path.ToString()));
                picture.EndInit();
                picture.Freeze();
                return picture;
            }
            var small = new IntPtr[1];
            if (ExtractIconExW(Environment.ExpandEnvironmentVariables(place), index, null, small, 1) == 0 || small[0] == IntPtr.Zero) return null;
            try
            {
                var icon = System.Windows.Interop.Imaging.CreateBitmapSourceFromHIcon(small[0], System.Windows.Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
                icon.Freeze();
                return icon;
            }
            finally { DestroyIcon(small[0]); }
        }
        catch (Exception ex) when (ex is IOException or COMException or UriFormatException or NotSupportedException or UnauthorizedAccessException or ArgumentException) { return null; }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct OpenAsInfo
    {
        public string File;
        public string? Class;
        public int Flags;
    }

    [ComImport, Guid("973810ae-9599-4b88-9e4d-6ee98c9552da"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IEnumAssocHandlers
    {
        [PreserveSig] int Next(int count, [Out, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 0)] IAssocHandler[] handlers, out int fetched);
    }

    [ComImport, Guid("F04061AC-1659-4a3f-A954-775AA57FC083"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAssocHandler
    {
        [PreserveSig] int GetName([MarshalAs(UnmanagedType.LPWStr)] out string name);
        [PreserveSig] int GetUIName([MarshalAs(UnmanagedType.LPWStr)] out string title);
        [PreserveSig] int GetIconLocation([MarshalAs(UnmanagedType.LPWStr)] out string path, out int index);
        [PreserveSig] int IsRecommended();
        [PreserveSig] int MakeDefault([MarshalAs(UnmanagedType.LPWStr)] string description);
        [PreserveSig] int Invoke(DataPackage files);
    }

    [ComImport, Guid("b63ea76d-1f85-456f-a19c-48159efa858b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItemArray
    {
        [PreserveSig] int BindToHandler(IntPtr context, ref Guid handler, ref Guid wanted, [MarshalAs(UnmanagedType.IUnknown)] out object made);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern int SHAssocEnumHandlers(string kind, int filter, out IEnumAssocHandlers all);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern int SHOpenWithDialog(IntPtr window, ref OpenAsInfo ask);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool SHObjectProperties(IntPtr window, uint kind, string name, string? page);
    [DllImport("shell32.dll")] private static extern int SHMultiFileProperties(DataPackage files, int flags);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern int SHParseDisplayName(string name, IntPtr context, out IntPtr id, uint wanted, IntPtr found);
    [DllImport("shell32.dll")] private static extern int SHCreateShellItemArrayFromIDLists(int count, IntPtr[] ids, out IShellItemArray array);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern int ExtractIconExW(string file, int index, IntPtr[]? large, IntPtr[] small, int count);
    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)] private static extern int SHLoadIndirectString(string source, StringBuilder text, int size, IntPtr reserved);
    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)] private static extern int AssocQueryStringW(int flags, int what, string kind, string? extra, StringBuilder? text, ref int length);
    [DllImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool DestroyIcon(IntPtr icon);
}
