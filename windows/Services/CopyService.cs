using System.Collections.Generic;
using System.Collections.Specialized;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using static MarGibFiles.Services.LocalizationService;
using Clipboard = System.Windows.Clipboard;
using DataFormats = System.Windows.DataFormats;
using DataObject = System.Windows.DataObject;
using Effects = System.Windows.DragDropEffects;

namespace MarGibFiles.Services;

/// <summary>Puts files, or only what a picture shows, on the clipboard. Whatever is returned is to be told to the user.</summary>
internal static class CopyService
{
    /// <summary>Tells Explorer and other programs whether files are copied or moved.</summary>
    public const string EffectFormat = "Preferred DropEffect";

    /// <summary>Null when it worked.</summary>
    public static string? Put(System.Windows.IDataObject data, bool cut)
    {
        data.SetData(EffectFormat, new MemoryStream(BitConverter.GetBytes((int)(cut ? Effects.Move : Effects.Copy | Effects.Link))));
        return Put(data);
    }

    private static string? Put(System.Windows.IDataObject data)
    {
        // Files that are made only when somebody takes them must not be made now
        try { Clipboard.SetDataObject(data is FilesOnDemand ? new DataObject(data) : data, copy: data is not FilesOnDemand); return null; }
        catch (ExternalException ex) { return ex.Message; } // held by another program
    }

    /// <summary>The file itself, for a folder, a messenger or a page.</summary>
    public static string File(string path) => Files(new[] { path });

    public static string Files(IEnumerable<string> paths)
    {
        var data = new DataObject();
        var list = new StringCollection();
        list.AddRange(paths.ToArray());
        data.SetFileDropList(list);
        return Put(data, cut: false) ?? Done;
    }

    /// <summary>The paths as a window for opening files takes them.</summary>
    public static string Paths(IReadOnlyList<string> paths)
    {
        var data = new DataObject();
        data.SetText(paths.Count == 1 ? paths[0] : string.Join(" ", paths.Select(p => $"\"{p}\"")));
        return Put(data) ?? Done;
    }

    /// <summary>What the picture shows, in its full size, without its name and the data of the camera.</summary>
    public static async Task<string> ImageAsync(string path) =>
        await Task.Run(() => ImageOf(path)) is { } data ? Put(data) ?? Done : T("There is no preview for this kind of file.");

    internal static string Done => T("Copied. Paste with {0}", "Ctrl+V");

    internal static DataObject? ImageOf(string path)
    {
        if (Pictures.Load(path, int.MaxValue, out _) is not { } picture) return null;
        try
        {
            var data = new DataObject();
            var plain = OnWhite(picture);
            data.SetImage(plain);
            if (plain == picture) return data;
            // Only this one keeps what can be seen through. For a photo it would take seconds and give nothing.
            var png = new MemoryStream();
            var writer = new PngBitmapEncoder();
            writer.Frames.Add(BitmapFrame.Create(picture));
            writer.Save(png);
            data.SetData("PNG", png);
            return data;
        }
        catch (Exception ex) when (ex is OutOfMemoryException or NotSupportedException or COMException or IOException or OverflowException) { return null; }
    }

    /// <summary>Programs that know only plain pictures would show black where there is nothing.</summary>
    private static BitmapSource OnWhite(BitmapSource picture)
    {
        if (picture.Palette == null && !new[] { PixelFormats.Bgra32, PixelFormats.Pbgra32, PixelFormats.Rgba64, PixelFormats.Prgba64 }.Contains(picture.Format)) return picture;
        var ready = new FormatConvertedBitmap(picture, PixelFormats.Pbgra32, null, 0);
        int row = ready.PixelWidth * 4;
        var points = new byte[row * ready.PixelHeight];
        ready.CopyPixels(points, row, 0);
        for (int i = 0; i < points.Length; i += 4)
        {
            int white = 255 - points[i + 3];
            for (int c = 0; c < 3; c++) points[i + c] = (byte)Math.Min(255, points[i + c] + white);
        }
        var result = BitmapSource.Create(ready.PixelWidth, ready.PixelHeight, picture.DpiX, picture.DpiY, PixelFormats.Bgr32, null, points, row);
        result.Freeze();
        return result;
    }
}
