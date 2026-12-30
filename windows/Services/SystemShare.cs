using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;

namespace MarGibFiles.Services;

/// <summary>The ways of Windows to give files to others: its own window, mail programs and Bluetooth.</summary>
internal static class SystemShare
{
    // ── Programs ──

    /// <summary>Whether a program on this computer has registered this kind of address.</summary>
    public static bool Opens(string scheme) => Ask(scheme, 4).Length > 0;

    public static bool HasBrowser => Ask("https", 2).Length > 0 || Ask("https", 20).Length > 0;

    /// <param name="what">2 the program, 4 its name, 20 its registration.</param>
    private static string Ask(string scheme, int what)
    {
        var text = new StringBuilder(1024);
        int size = text.Capacity;
        return AssocQueryStringW(0x1000, what, scheme, null, text, ref size) == 0 ? text.ToString() : "";
    }

    /// <summary>Only addresses from our list, or what the user has entered.</summary>
    /// <returns>Null when it worked.</returns>
    public static string? Open(string address)
    {
        try { Process.Start(new ProcessStartInfo(address) { UseShellExecute = true })?.Dispose(); return null; }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException or FileNotFoundException) { return ex.Message; }
    }

    // ── The window of Windows ──

    /// <summary>Shows it over the window. The files are given to a program only when the user has chosen one there.</summary>
    /// <returns>Null when it worked.</returns>
    public static async Task<string?> ShowAsync(IntPtr window, IReadOnlyList<string> files, string title)
    {
        try
        {
            var items = await Task.Run(() => files.Select(f => (IStorageItem)PdfFile.Wait(StorageFile.GetFileFromPathAsync(f))).ToList());
            var windows = (ISharing)WindowsRuntimeMarshal.GetActivationFactory(typeof(DataTransferManager));
            var id = new Guid("a5caee9b-8708-49d1-8d36-67d25a8da00c");
            var pointer = windows.GetForWindow(window, ref id);
            var manager = (DataTransferManager)Marshal.GetObjectForIUnknown(pointer);
            Marshal.Release(pointer);
            void Give(DataTransferManager sender, DataRequestedEventArgs e)
            {
                manager.DataRequested -= Give;
                e.Request.Data.Properties.Title = title;
                e.Request.Data.SetStorageItems(items);
            }
            manager.DataRequested += Give;
            windows.ShowShareUIForWindow(window);
            return null;
        }
        catch (Exception ex) { return ex.Message; } // whatever a part of Windows says
    }

    [ComImport, Guid("3A3DCD6C-3EAB-43DC-BCDE-45671CE800C8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ISharing
    {
        IntPtr GetForWindow(IntPtr window, ref Guid id);
        void ShowShareUIForWindow(IntPtr window);
    }

    // ── Mail ──

    /// <summary>The mail program takes files from others. The new Outlook does not, and a browser neither.</summary>
    public static bool HasMailProgram
    {
        get
        {
            string program = Path.GetFileName(Ask("mailto", 2)).ToLowerInvariant();
            if (program == "olk.exe" || program.Length > 0 && program == Path.GetFileName(Ask("https", 2)).ToLowerInvariant()) return false;
            foreach (var root in new[] { Registry.CurrentUser, Registry.LocalMachine })
            {
                using var list = root.OpenSubKey(@"Software\Clients\Mail");
                if (list?.GetValue("") is not string { Length: > 0 } name) continue;
                using var client = list.OpenSubKey(name) ?? Registry.LocalMachine.OpenSubKey($@"Software\Clients\Mail\{name}");
                return client?.GetValue("DLLPathEx") is string || client?.GetValue("DLLPath") is string;
            }
            return false;
        }
    }

    /// <summary>A program that writes messages is set, whatever it can do.</summary>
    public static bool HasMailAddress => Path.GetFileName(Ask("mailto", 2)) is var program && !program.Equals("OpenWith.exe", StringComparison.OrdinalIgnoreCase) && Opens("mailto")
        && (program.Length == 0 || !program.Equals(Path.GetFileName(Ask("https", 2)), StringComparison.OrdinalIgnoreCase));

    /// <summary>Opens a new message with the files. It belongs to another program, so it gets a thread of its own.</summary>
    /// <returns>False when the program did not take them. A message that the user closed is no failure.</returns>
    public static Task<bool> MailAsync(IReadOnlyList<string> files)
    {
        var end = new TaskCompletionSource<bool>();
        var thread = new Thread(() =>
        {
            int size = Marshal.SizeOf(typeof(MailFile));
            var list = Marshal.AllocHGlobal(size * files.Count);
            try
            {
                for (int i = 0; i < files.Count; i++) Marshal.StructureToPtr(new MailFile { Position = -1, Path = files[i], Name = Path.GetFileName(files[i]) }, list + i * size, false);
                var message = new MailMessage { FileCount = files.Count, Files = list };
                const int login = 1, shown = 8, cancelled = 1;
                end.TrySetResult(MAPISendMailW(IntPtr.Zero, IntPtr.Zero, ref message, login | shown, 0) is 0 or cancelled);
                for (int i = 0; i < files.Count; i++) Marshal.DestroyStructure(list + i * size, typeof(MailFile));
            }
            catch (Exception) { end.TrySetResult(false); } // a library of somebody else
            finally { Marshal.FreeHGlobal(list); }
        }) { IsBackground = true, Name = "Mail" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        return end.Task;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct MailFile
    {
        public int Reserved, Flags, Position;
        [MarshalAs(UnmanagedType.LPWStr)] public string Path;
        [MarshalAs(UnmanagedType.LPWStr)] public string Name;
        public IntPtr Type;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MailMessage
    {
        public int Reserved;
        public IntPtr Subject, Text, Type, Date, Conversation;
        public int Flags;
        public IntPtr From;
        public int ToCount;
        public IntPtr To;
        public int FileCount;
        public IntPtr Files;
    }

    // ── Bluetooth ──

    private static string Wizard => Path.Combine(Environment.SystemDirectory, "fsquirt.exe");

    /// <summary>The computer has Bluetooth, and it is on.</summary>
    public static bool HasBluetooth
    {
        get
        {
            if (!File.Exists(Wizard)) return false;
            try
            {
                int size = 4;
                var search = BluetoothFindFirstRadio(ref size, out var radio);
                if (search == IntPtr.Zero) return false;
                CloseHandle(radio);
                BluetoothFindRadioClose(search);
                return true;
            }
            catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException) { return false; }
        }
    }

    /// <summary>The wizard asks for the files itself.</summary>
    public static string? OpenBluetooth()
    {
        try { Process.Start(new ProcessStartInfo(Wizard, "-send") { UseShellExecute = false })?.Dispose(); return null; }
        catch (System.ComponentModel.Win32Exception ex) { return ex.Message; }
    }

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
    private static extern int AssocQueryStringW(int flags, int what, string scheme, string? extra, StringBuilder text, ref int size);
    [DllImport("mapi32.dll", CharSet = CharSet.Unicode)]
    private static extern int MAPISendMailW(IntPtr session, IntPtr window, ref MailMessage message, int flags, int reserved);
    [DllImport("bthprops.cpl")]
    private static extern IntPtr BluetoothFindFirstRadio(ref int size, out IntPtr radio);
    [DllImport("bthprops.cpl")]
    private static extern bool BluetoothFindRadioClose(IntPtr search);
    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);
}
