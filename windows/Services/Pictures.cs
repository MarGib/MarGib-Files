using System;
using System.IO;
using System.Threading;
using System.Windows.Media.Imaging;
using Windows.Data.Pdf;
using Windows.Foundation;
using Windows.Storage;
using Windows.Storage.Streams;

namespace MarGibFiles.Services;

/// <summary>Reads pictures and pages of PDF files, no larger than they are shown. Everything here may run in the background.</summary>
internal static class Pictures
{
    /// <summary>A larger one would take more memory than anybody can see.</summary>
    private const double MostPixels = 50e6;

    /// <summary>The picture as the camera was held, or null when it is damaged or Windows has no codec for it.</summary>
    /// <param name="size">The full size in pixels, such as "4032 × 3024".</param>
    public static BitmapSource? Load(string path, int maxWidth, out string size)
    {
        var picture = Read(path, maxWidth, out var whole);
        size = whole.Width > 0 ? $"{whole.Width} × {whole.Height}" : "";
        return picture;
    }

    /// <param name="whole">The full size in pixels, turned as the camera was held.</param>
    public static BitmapSource? Read(string path, int maxWidth, out System.Windows.Size whole)
    {
        whole = default;
        try
        {
            using var file = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var frame = BitmapDecoder.Create(file, BitmapCreateOptions.DelayCreation | BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.None).Frames[0];
            int width = frame.PixelWidth, height = frame.PixelHeight, turn = Turn(frame);
            whole = turn % 180 == 0 ? new(width, height) : new(height, width);

            maxWidth = (int)Math.Min(maxWidth, Math.Sqrt(MostPixels * width / height));
            file.Position = 0;
            var picture = new BitmapImage();
            picture.BeginInit();
            picture.StreamSource = file;
            if (width > maxWidth) picture.DecodePixelWidth = maxWidth;
            picture.Rotation = (Rotation)(turn / 90);
            picture.CacheOption = BitmapCacheOption.OnLoad;
            picture.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
            picture.EndInit();
            picture.Freeze();
            return picture;
        }
        catch (Exception ex) { ProblemLog.Error("preview", ex, path); return null; } // every codec has errors of its own
    }

    /// <summary>A picture from a book, no larger than it is shown. Null when Windows cannot read it, such as an SVG drawing.</summary>
    public static BitmapSource? Read(byte[] content, int maxWidth, int maxHeight)
    {
        try
        {
            using var stream = new MemoryStream(content);
            var frame = BitmapDecoder.Create(stream, BitmapCreateOptions.DelayCreation | BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.None).Frames[0];
            int width = frame.PixelWidth, height = frame.PixelHeight, turn = Turn(frame);
            double by = turn % 180 == 0 ? Math.Min((double)maxWidth / width, (double)maxHeight / height) : Math.Min((double)maxWidth / height, (double)maxHeight / width);
            stream.Position = 0;
            var picture = new BitmapImage();
            picture.BeginInit();
            picture.StreamSource = stream;
            if (by < 1) picture.DecodePixelWidth = Math.Max(1, (int)Math.Ceiling(width * by));
            picture.Rotation = (Rotation)(turn / 90);
            picture.CacheOption = BitmapCacheOption.OnLoad;
            picture.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
            picture.EndInit();
            picture.Freeze();
            return picture;
        }
        catch (Exception) { return null; } // every codec has errors of its own
    }

    /// <summary>How the camera was held, in degrees.</summary>
    internal static int Turn(BitmapFrame frame)
    {
        try
        {
            return frame.Metadata is BitmapMetadata m && m.GetQuery("System.Photo.Orientation") is ushort o ? o switch { 3 => 180, 6 => 90, 8 => 270, _ => 0 } : 0;
        }
        catch (Exception ex) when (ex is NotSupportedException or InvalidOperationException or ArgumentException or IOException) { return 0; }
    }
}

/// <summary>
/// A PDF file, drawn by Windows itself. Windows keeps a file that it opens by its path until .NET tidies its memory, and until
/// then nobody can delete, move or rename it. So the program opens the file, and closes it when it is no longer shown.
/// </summary>
internal sealed class PdfFile : IDisposable
{
    /// <summary>A smaller file is read at once and is not in use even while it is shown.</summary>
    private const long LargestInMemory = 32 << 20;

    private readonly PdfDocument _document;
    private readonly IRandomAccessStream _content;
    private PdfFile(PdfDocument document, IRandomAccessStream content) => (_document, _content) = (document, content);

    public void Dispose()
    {
        _content.Dispose();
        Free(_document);
        Free(_content);
    }

    /// <summary>
    /// Gives back at once what Windows keeps for a file or a page. That is tens of megabytes, of which .NET does not know, so it
    /// would keep them until it tidies its memory, and every file that is opened would add more.
    /// </summary>
    private static void Free(object from) => System.Runtime.InteropServices.Marshal.FinalReleaseComObject(from);

    public int PageCount => (int)_document.PageCount;

    /// <summary>Null when the file is damaged, has no pages or needs a password.</summary>
    public static PdfFile? Open(string path) => Open(path, out _);

    public static PdfFile? Open(string path, out bool needsPassword)
    {
        const int wrongPassword = unchecked((int)0x8007052B);
        needsPassword = false;
        IRandomAccessStream? content = null;
        try
        {
            content = ContentOf(path);
            var document = Wait(PdfDocument.LoadFromStreamAsync(content));
            if (document.PageCount > 0) return new PdfFile(document, content);
        }
        catch (Exception ex)
        {
            needsPassword = ex.HResult == wrongPassword;
            ProblemLog.Error("preview", ex, path);
        }
        content?.Dispose();
        return null;
    }

    private static IRandomAccessStream ContentOf(string path)
    {
        using var file = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        if (file.Length > LargestInMemory) return Wait(Wait(StorageFile.GetFileFromPathAsync(Path.GetFullPath(path))).OpenReadAsync());
        var bytes = new byte[file.Length];
        for (int read, at = 0; at < bytes.Length; at += read)
            if ((read = file.Read(bytes, at, bytes.Length - at)) == 0) throw new EndOfStreamException();
        var content = new InMemoryRandomAccessStream();
        using var writer = new DataWriter(content);
        writer.WriteBytes(bytes);
        Wait(writer.StoreAsync());
        writer.DetachStream(); // otherwise the content would be closed with the writer
        content.Seek(0);
        return content;
    }

    /// <summary>A page in points of a screen that is not enlarged, so 100% is its real size.</summary>
    public System.Windows.Size SizeOf(int index)
    {
        using var page = _document.GetPage((uint)index);
        // The compiler does not know the type of this size without one more library, which every Windows has but no SDK
        var size = typeof(PdfPage).GetProperty("Size")!.GetValue(page) as IFormattable;
        var sides = size?.ToString(null, System.Globalization.CultureInfo.InvariantCulture).Split(',');
        return sides?.Length == 2 && Side(sides[0]) is > 0 and var width && Side(sides[1]) is > 0 and var height ? new(width, height) : new(794, 1123);
        static double Side(string text) => double.TryParse(text, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out double side) ? Math.Min(side, 20000) : 0;
    }

    /// <param name="height">As many points as the width asks for when it is 0.</param>
    public BitmapSource? Draw(int index, int width, int height = 0)
    {
        try
        {
            using var page = new Freed<PdfPage>(_document.GetPage((uint)index));
            using var picture = new Freed<InMemoryRandomAccessStream>(new InMemoryRandomAccessStream());
            var drawing = page.Value.RenderToStreamAsync(picture.Value, height > 0 ? new PdfPageRenderOptions { DestinationWidth = (uint)width, DestinationHeight = (uint)height } : new PdfPageRenderOptions { DestinationWidth = (uint)width });
            using (var done = new ManualResetEventSlim())
            {
                drawing.Completed = (_, _) => done.Set();
                done.Wait();
                drawing.GetResults();
            }
            Free(drawing);
            using var input = new Freed<IInputStream>(picture.Value.GetInputStreamAt(0));
            using var reader = new DataReader(input.Value);
            var loading = reader.LoadAsync((uint)picture.Value.Size);
            using (var done = new ManualResetEventSlim())
            {
                loading.Completed = (_, _) => done.Set();
                done.Wait();
                loading.GetResults();
            }
            var bytes = new byte[picture.Value.Size];
            reader.ReadBytes(bytes);
            using var file = new MemoryStream(bytes);
            // Only its points: a frame keeps the whole file it was read from as long as it lives
            var points = new WriteableBitmap(BitmapFrame.Create(file, BitmapCreateOptions.None, BitmapCacheOption.None));
            points.Freeze();
            return points;
        }
        catch (Exception) { return null; }
    }

    /// <summary>Something of Windows that is closed and given back at the end of a block.</summary>
    private readonly struct Freed<T> : IDisposable where T : class, IDisposable
    {
        public readonly T Value;
        public Freed(T value) => Value = value;
        public void Dispose()
        {
            Value.Dispose();
            Free(Value);
        }
    }

    internal static T Wait<T>(IAsyncOperation<T> operation)
    {
        using var done = new ManualResetEventSlim();
        operation.Completed = (_, _) => done.Set();
        done.Wait();
        return operation.GetResults();
    }
}
