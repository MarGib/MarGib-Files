using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Controls;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>
/// Films and photos of phones often need extensions that Windows does not have from the beginning. The file is asked first
/// what it needs, then Windows what it has, so nobody sees a black picture with sound, or is sent to a shop for nothing.
/// </summary>
internal static class Codecs
{
    /// <summary>The number of the extension in the Microsoft Store.</summary>
    private const string Hevc = "9NMZLZ57R3T7", Heif = "9PMMSR1CGPWG", Av1 = "9MVZQVXJBQ9V";

    /// <summary>The extensions that this file needs and that are not there. Reads a little of the file.</summary>
    public static List<string> MissingFor(string path)
    {
        var missing = new List<string>();
        try
        {
            using var file = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            switch (CodecOf(file))
            {
                case "heic":
                    if (!HasHeif()) missing.Add(Heif);
                    if (!HasDecoder("HEVC")) missing.Add(Hevc);
                    break;
                case "avif":
                    if (!HasHeif()) missing.Add(Heif);
                    if (!HasDecoder("AV01")) missing.Add(Av1);
                    break;
                case "hevc": if (!HasDecoder("HEVC")) missing.Add(Hevc); break;
                case "av1": if (!HasDecoder("AV01")) missing.Add(Av1); break;
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { }
        return missing;
    }

    // ── What the file needs ──

    /// <summary>"hevc", "av1", "heic", "avif", or empty for everything that needs no extension.</summary>
    internal static string CodecOf(Stream file)
    {
        long at = 0;
        for (int i = 0; i < 1000 && at + 16 <= file.Length; i++)
        {
            var head = Read(file, at, 16);
            long size = Number(head, 0, 4);
            if (size == 1) size = Number(head, 8, 8);
            else if (size == 0) size = file.Length - at;
            string name = Encoding.ASCII.GetString(head, 4, 4);
            if (i == 0 && name != "ftyp" && name != "moov" && name != "mdat" && name != "wide" && name != "free" && name != "skip") return "";
            if (size < 8) return "";
            if (name == "ftyp")
            {
                string brands = Encoding.ASCII.GetString(Read(file, at + 8, (int)Math.Min(size - 8, 256)));
                if (brands.Contains("avif") || brands.Contains("avis")) return "avif";
                if (new[] { "heic", "heix", "heim", "heis", "hevc", "hevx", "mif1" }.Any(b => brands.StartsWith(b, StringComparison.Ordinal))) return "heic";
            }
            if (name == "moov") return OfMovie(Read(file, at, (int)Math.Min(size, 16 << 20)));
            at += size;
        }
        return "";
    }

    /// <summary>The film is not whole, as far as the file tells.</summary>
    public static bool IsCut(string path)
    {
        try
        {
            using var file = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            return FilmEnd.IsCut(file);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { return false; }
    }

    /// <summary>Every track describes its samples in a part called "stsd", and the first word there is the codec.</summary>
    private static string OfMovie(byte[] b)
    {
        for (int i = 0; i + 20 <= b.Length; i++)
        {
            if (b[i] != 's' || b[i + 1] != 't' || b[i + 2] != 's' || b[i + 3] != 'd') continue;
            switch (Encoding.ASCII.GetString(b, i + 16, 4))
            {
                case "hvc1" or "hev1" or "dvh1" or "dvhe": return "hevc";
                case "av01": return "av1";
            }
        }
        return "";
    }

    /// <summary>The part of an MP4 or MOV that describes it; empty when there is none.</summary>
    internal static byte[] HeaderOf(string path)
    {
        using var file = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        long at = 0;
        for (int i = 0; i < 1000 && at + 16 <= file.Length; i++)
        {
            var head = Read(file, at, 16);
            long size = Number(head, 0, 4) is var n && n == 1 ? Number(head, 8, 8) : n;
            if (Encoding.ASCII.GetString(head, 4, 4) == "moov") return Read(file, at, (int)Math.Min(size, 16 << 20));
            if (size < 8) break;
            at += size;
        }
        return Array.Empty<byte>();
    }

    private static byte[] Read(Stream file, long from, int length)
    {
        file.Position = from;
        var bytes = new byte[Math.Max(0, Math.Min(length, file.Length - from))];
        for (int n, at = 0; at < bytes.Length && (n = file.Read(bytes, at, bytes.Length - at)) > 0;) at += n;
        return bytes;
    }

    private static long Number(byte[] b, int at, int length)
    {
        long n = 0;
        for (int i = 0; i < length; i++) n = n << 8 | b[at + i];
        return n;
    }

    // ── What Windows has ──

    [StructLayout(LayoutKind.Sequential)]
    private struct MediaType { public Guid Major, Sub; }

    [DllImport("mfplat.dll")]
    private static extern int MFTEnumEx(Guid category, uint flags, in MediaType input, IntPtr output, out IntPtr found, out int count);

    private static bool HasDecoder(string name)
    {
        const uint all = 0x1 | 0x2 | 0x4 | 0x10; // in software, in both ways of working, in hardware, and those of packages
        var type = new MediaType { Major = new("73646976-0000-0010-8000-00AA00389B71"), Sub = new(BitConverter.ToInt32(Encoding.ASCII.GetBytes(name), 0), 0, 0x10, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71) };
        try
        {
            if (MFTEnumEx(new Guid("D6C02D4B-6833-45B4-971A-05A4B04BAB91"), all, type, IntPtr.Zero, out var found, out int count) < 0) return true; // nobody knows, so the player tries
            for (int i = 0; i < count; i++) Marshal.Release(Marshal.ReadIntPtr(found, i * IntPtr.Size));
            Marshal.FreeCoTaskMem(found);
            return count > 0;
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException) { return false; } // Windows N without the media features
    }

    [ComImport, Guid("CACAF262-9370-4615-A13B-9F5539DA4C0A")] private class ImagingFactory { }

    [ComImport, Guid("EC5EC8A9-C395-4314-9C77-54D7A935FF70"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IImagingFactory
    {
        void CreateDecoderFromFilename();
        void CreateDecoderFromStream();
        void CreateDecoderFromFileHandle();
        void CreateComponentInfo();
        [PreserveSig] int CreateDecoder(in Guid format, IntPtr vendor, out IntPtr decoder);
    }

    private static bool HasHeif()
    {
        var factory = (IImagingFactory)new ImagingFactory();
        try
        {
            if (factory.CreateDecoder(new Guid("E1E62521-6787-405B-A339-500715B5763F"), IntPtr.Zero, out var decoder) < 0) return false;
            Marshal.Release(decoder);
            return true;
        }
        finally { Marshal.ReleaseComObject(factory); }
    }

    // ── What to say ──

    /// <summary>
    /// Says what is missing, with buttons that open the right pages of the Microsoft Store. When the user comes back and
    /// everything is there, the file opens by itself.
    /// </summary>
    public static FrameworkElement Explain(Window window, string path, List<string> missing, Action openElsewhere, Action retry)
    {
        bool isPhoto = missing.Contains(Heif) || Path.GetExtension(path).ToLowerInvariant() is ".heic" or ".heif" or ".avif";
        string kind = missing.Contains(Av1) ? isPhoto ? "AVIF" : "AV1" : isPhoto ? "HEIC" : "HEVC";
        var title = Ui.Text(isPhoto ? T("This photo is in the {0} format.", kind) : T("This video is in the {0} format.", kind), size: 15, bold: true);
        var text = Ui.Note(missing.Count > 1 ? T("Windows needs two extensions of Microsoft for it.") : T("Windows needs an extension of Microsoft for it."));
        if (missing.Contains(Hevc)) text.Text += " " + T("The Store may ask for a small fee for the HEVC extension.");
        title.TextAlignment = text.TextAlignment = TextAlignment.Center;
        text.Margin = new Thickness(0, 8, 0, 16);
        var buttons = new WrapPanel { HorizontalAlignment = System.Windows.HorizontalAlignment.Center };
        var panel = new StackPanel { MaxWidth = 540, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = System.Windows.HorizontalAlignment.Center, Margin = new Thickness(24) };
        foreach (string id in missing)
        {
            string name = id == Hevc ? "HEVC" : id == Heif ? "HEIF" : "AV1";
            buttons.Children.Add(Ui.Button(window, missing.Count > 1 ? T("Get {0} from the Microsoft Store", name) : T("Open the Microsoft Store"), () => OpenStore(id), main: buttons.Children.Count == 0));
        }
        buttons.Children.Add(Ui.Button(window, T("Open in another program"), openElsewhere));
        foreach (FrameworkElement b in buttons.Children) (b.Margin, b.Focusable) = (new Thickness(4), false);
        panel.Children.Add(title);
        panel.Children.Add(text);
        panel.Children.Add(buttons);

        // The Store may stand beside this window, so nobody waits until it is clicked
        var watch = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
        watch.Tick += (_, _) =>
        {
            var now = MissingFor(path);
            if (now.Count == missing.Count) return;
            watch.Stop();
            // After the first of two extensions the words are about the other one
            if (now.Count == 0) retry(); else if (panel.Parent is Decorator place) place.Child = Explain(window, path, now, openElsewhere, retry);
        };
        watch.Start();
        panel.Unloaded += (_, _) => watch.Stop();
        return panel;
    }

    private static void OpenStore(string id)
    {
        foreach (string address in new[] { "ms-windows-store://pdp/?ProductId=" + id, "https://apps.microsoft.com/detail/" + id })
            try { Process.Start(new ProcessStartInfo(address) { UseShellExecute = true }); return; }
            catch (System.ComponentModel.Win32Exception) { } // no Store on this computer
    }
}
