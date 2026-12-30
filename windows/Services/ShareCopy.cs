using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using MarGibFiles.Models;

namespace MarGibFiles.Services;

/// <summary>What will be given away of one file.</summary>
internal sealed class ShareCopy
{
    /// <summary>The longer side of a photo that is made smaller.</summary>
    private const int Small = 2048;

    /// <summary>Mail programs read an attachment only when the message is sent.</summary>
    private static readonly TimeSpan Kept = TimeSpan.FromHours(24);

    /// <summary>With another ending when it became a JPEG.</summary>
    public string Name { get; private set; } = "";
    public string Path { get; private set; } = "";
    public long Size { get; private set; }

    /// <summary>The file tells where it was taken, and so does the copy.</summary>
    public bool HadPlace { get; private set; }
    public bool HasPlace { get; private set; }

    /// <summary>Null when nothing about the file has to change.</summary>
    private byte[]? _bytes;
    public bool IsSame => _bytes == null;

    /// <summary>Whether the settings for copies mean anything for this file.</summary>
    public static bool IsPhoto(string path) => FileEntryItem.KindOf(EndingOf(path)) == "img" && EndingOf(path) is not ("svg" or "ico" or "icns");

    /// <summary>Whether it becomes a JPEG, because the one who gets it might not be able to open it.</summary>
    public static bool IsConverted(string path) => IsPhoto(path) && EndingOf(path) is not ("jpg" or "jpeg" or "jfif" or "png" or "gif");

    public static string EndingOf(string path) => System.IO.Path.GetExtension(path).TrimStart('.').ToLowerInvariant();

    /// <summary>Null when what has to be taken out cannot be taken out safely.</summary>
    public static ShareCopy? Prepare(string path, bool isSmall, bool isClean)
    {
        try { if (Make(path, isSmall, isClean) is { } made) return made; }
        catch (Exception ex) when (ex is not OutOfMemoryException || isClean) { } // every codec has errors of its own
        return isClean ? null : Same(path, false);
    }

    private static ShareCopy? Same(string path, bool hasPlace)
    {
        var file = new FileInfo(SafeCopy.Long(path));
        return file.Exists ? new ShareCopy { Name = file.Name, Path = path, Size = file.Length, HadPlace = hasPlace, HasPlace = hasPlace } : null;
    }

    private static ShareCopy? Make(string path, bool isSmall, bool isClean)
    {
        if (!IsPhoto(path)) return Same(path, false);
        var bytes = File.ReadAllBytes(SafeCopy.Long(path));
        var data = CleanCopy.DataOf(bytes);
        bool hadPlace = CleanCopy.HasPlace(data);
        ShareCopy? Made(string name, byte[] made)
        {
            // Not what was wanted counts, but what is in the copy
            bool hasPlace = CleanCopy.HasPlace(CleanCopy.DataOf(made));
            return hasPlace && isClean ? null : new ShareCopy { Name = name, Path = path, _bytes = made, Size = made.Length, HadPlace = hadPlace, HasPlace = hasPlace };
        }
        if (CleanCopy.IsGif(bytes)) return Same(path, false);

        string own = System.IO.Path.GetFileName(path);
        bool isMoving = CleanCopy.IsMoving(bytes), isJpeg = CleanCopy.IsJpeg(bytes), isPng = CleanCopy.IsPng(bytes);
        var (width, height) = SizeOf(bytes);
        bool isLarge = Math.Max(width, height) > Small;
        if (isMoving || (isJpeg || isPng) && !(isLarge && isSmall))
        {
            if (!isClean) return Same(path, hadPlace);
            if (CleanCopy.Of(bytes) is { } clean) return Made(own, clean);
            // A PNG that lies on its side is made anew
            if (isMoving || !isPng) return null;
        }
        var (made, isClear) = Convert(path, bytes, isSmall && isLarge ? width >= height ? Small : Math.Max(1, (int)((long)Small * width / height)) : int.MaxValue, isSmall ? 85 : 92);
        if (!isClear) made = CleanCopy.WithData(made, data, !isClean);
        bool isRight = isClear ? EndingOf(path) == "png" : EndingOf(path) is "jpg" or "jpeg" or "jfif";
        return Made(isRight ? own : $"{System.IO.Path.GetFileNameWithoutExtension(path)}.{(isClear ? "png" : "jpg")}", made);
    }

    private static BitmapFrame FrameOf(byte[] bytes) =>
        BitmapDecoder.Create(new MemoryStream(bytes, writable: false), BitmapCreateOptions.DelayCreation | BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.None).Frames[0];

    private static (int, int) SizeOf(byte[] bytes) => FrameOf(bytes) is var frame ? (frame.PixelWidth, frame.PixelHeight) : default;

    /// <summary>Writes the picture anew as a JPEG in the usual colors, or as a PNG when something can be seen through it.</summary>
    private static (byte[] Bytes, bool IsClear) Convert(string path, byte[] bytes, int width, int quality)
    {
        BitmapSource picture = Pictures.Read(path, width, out _) ?? throw new NotSupportedException();
        bool mayBeClear = picture.Palette != null || new[] { PixelFormats.Bgra32, PixelFormats.Pbgra32, PixelFormats.Rgba64, PixelFormats.Prgba64 }.Contains(picture.Format);
        var format = mayBeClear ? PixelFormats.Bgra32 : PixelFormats.Bgr24;
        picture = InUsualColors(picture, bytes, format) ?? new FormatConvertedBitmap(picture, format, null, 0);
        bool isClear = mayBeClear && IsClear(picture);
        BitmapEncoder writer = isClear ? new PngBitmapEncoder() : new JpegBitmapEncoder { QualityLevel = quality };
        writer.Frames.Add(BitmapFrame.Create(isClear || !mayBeClear ? picture : new FormatConvertedBitmap(picture, PixelFormats.Bgr24, null, 0), null, null, null));
        var made = new MemoryStream();
        writer.Save(made);
        return (made.ToArray(), isClear);
    }

    /// <summary>Phones write photos in colors that a page without a profile would show pale.</summary>
    private static BitmapSource? InUsualColors(BitmapSource picture, byte[] bytes, PixelFormat format)
    {
        try
        {
            if (FrameOf(bytes).ColorContexts is not { Count: > 0 } known) return null;
            var made = new ColorConvertedBitmap(picture, known[0], new ColorContext(PixelFormats.Bgra32), format);
            made.CopyPixels(new System.Windows.Int32Rect(0, 0, 1, 1), new byte[4], 4, 0); // errors come only when it is drawn
            return made;
        }
        catch (Exception ex) when (ex is not OutOfMemoryException) { return null; }
    }

    private static bool IsClear(BitmapSource picture)
    {
        int row = picture.PixelWidth * 4;
        var line = new byte[row];
        for (int y = 0; y < picture.PixelHeight; y++)
        {
            picture.CopyPixels(new System.Windows.Int32Rect(0, y, picture.PixelWidth, 1), line, row, 0);
            for (int i = 3; i < row; i += 4) if (line[i] < 255) return true;
        }
        return false;
    }

    // ── The folder with the copies ──

    private static string Base => System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "share");

    /// <summary>A new folder for one time of sharing.</summary>
    public static string NewFolder()
    {
        string wanted = System.IO.Path.Combine(Base, DateTime.Now.ToString("yyyy-MM-dd HH.mm.ss")), folder = wanted;
        for (int n = 2; Directory.Exists(folder); n++) folder = $"{wanted} {n}";
        return Directory.CreateDirectory(folder).FullName;
    }

    /// <summary>After "Cancel" nothing of the copies stays.</summary>
    public static void Remove(Lazy<string> folder)
    {
        if (!folder.IsValueCreated) return;
        try { Directory.Delete(folder.Value, true); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } // it goes with the old ones
    }

    /// <summary>Puts what was prepared on the disk. A file that did not change stays where it is.</summary>
    /// <param name="isBorrowed">The file was fetched only for a moment and will be deleted.</param>
    public string Write(Lazy<string> folder, bool isBorrowed)
    {
        if (IsSame && !isBorrowed) return Path;
        string path = System.IO.Path.Combine(folder.Value, Name);
        if (File.Exists(path)) path = TransferService.FreeName(path);
        try
        {
            if (_bytes != null) File.WriteAllBytes(path, _bytes);
            else File.Copy(SafeCopy.Long(Path), path);
        }
        catch { File.Delete(path); throw; }
        return path;
    }

    /// <summary>Deletes the copies that are older than a day. Nothing else lies in this folder.</summary>
    public static void Tidy()
    {
        try
        {
            if (!Directory.Exists(Base)) return;
            foreach (var folder in new DirectoryInfo(Base).GetDirectories())
            {
                if (DateTime.UtcNow - folder.CreationTimeUtc < Kept || (folder.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                try { folder.Delete(recursive: true); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } // still read by somebody
            }
            if (!Directory.EnumerateFileSystemEntries(Base).Any()) Directory.Delete(Base);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }
}

/// <summary>
/// Prepares the copies while the user still chooses where they go. At most two at a time, and they stay in the memory
/// until they are wanted. Belongs to the thread of the window.
/// </summary>
internal sealed class ShareWork
{
    public readonly bool IsSmall, IsClean;
    private readonly IReadOnlyList<string> _paths;
    private readonly ShareCopy?[] _made;
    private readonly TaskCompletionSource<bool> _end = new();
    private readonly Action _changed;
    private int _next;
    private bool _isStopped;

    public ShareWork(IReadOnlyList<string> paths, bool isSmall, bool isClean, Action changed)
    {
        (_paths, IsSmall, IsClean, _changed, _made) = (paths, isSmall, isClean, changed, new ShareCopy?[paths.Count]);
        for (int i = 0; i < Math.Min(2, paths.Count); i++) _ = RunAsync();
    }

    public int Done { get; private set; }
    public bool IsDone => Done == _paths.Count;

    private async Task RunAsync()
    {
        while (!_isStopped && _next < _paths.Count)
        {
            int n = _next++;
            var made = await Task.Run(() => ShareCopy.Prepare(_paths[n], IsSmall, IsClean));
            if (_isStopped) return;
            _made[n] = made;
            Done++;
            if (IsDone) _end.TrySetResult(true);
            _changed();
        }
    }

    /// <summary>All copies in the order of the files, or null when it was stopped.</summary>
    public async Task<ShareCopy?[]?> AllAsync() => await _end.Task ? _made : null;

    public void Stop()
    {
        if (IsDone) return;
        _isStopped = true;
        _end.TrySetResult(false);
    }

    /// <summary>Of what is ready: all bytes, and in how many files a place is written.</summary>
    public (long Size, int Places) Sum() => (_made.Sum(m => m?.Size ?? 0), _made.Count(m => m?.HadPlace == true));
}
