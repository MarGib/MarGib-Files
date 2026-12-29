using System;
using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace MarGibFiles.Services;

/// <summary>
/// Single pictures of a film for the time bar. The film is opened once more, in the background and in a small size, and
/// only the newest wish counts, so the pointer never waits.
/// </summary>
internal sealed class FilmFrames : IDisposable
{
    private readonly BlockingCollection<double> _wishes = new();

    public FilmFrames(string path, int width, Action<double, BitmapSource> show) => Task.Factory.StartNew(() =>
    {
        IMFSourceReader? film = null;
        try
        {
            film = Open(path, width);
            foreach (double wish in _wishes.GetConsumingEnumerable())
            {
                double seconds = wish;
                while (_wishes.TryTake(out double newer)) seconds = newer;
                if (film != null && At(film, seconds) is { } picture && !_wishes.IsAddingCompleted) show(seconds, picture);
            }
        }
        catch (Exception ex) when (ex is COMException or InvalidCastException or ArgumentException or DllNotFoundException or NotImplementedException or UnauthorizedAccessException or System.IO.IOException or OverflowException) { }
        finally { if (film != null) Marshal.ReleaseComObject(film); }
    }, TaskCreationOptions.LongRunning);

    public void Ask(double seconds) { if (!_wishes.IsAddingCompleted) _wishes.Add(seconds); }
    public void Dispose() => _wishes.CompleteAdding();

    private const int FirstVideo = unchecked((int)0xFFFFFFFC), AllStreams = unchecked((int)0xFFFFFFFE), Plain = 0x16;
    private static readonly Guid Video = new("73646976-0000-0010-8000-00AA00389B71"), Rgb = new(Plain, 0, 0x10, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71),
        MajorType = new("48EBA18E-F8C9-4687-BF11-0A74C9F96A8F"), SubType = new("F7E34C9A-42E8-4714-B74B-CB29D72C35E5"), FrameSize = new("1652C33D-D6B2-4012-B834-72030849A37D"),
        Shape = new("C6376A1E-8D0A-4027-BE45-6D9A0AD39BB6"), Processing = new("0F81DA2C-B537-4672-A8B2-A681B17307A3");

    private static IMFSourceReader? Open(string path, int width)
    {
        Check(MFStartup(0x20070, 1));
        Check(MFCreateAttributes(out var how, 1));
        how.SetUINT32(Processing, 1); // other colors and another size
        if (MFCreateSourceReaderFromURL(path, how, out var film) < 0) return null;
        film.SetStreamSelection(AllStreams, false);
        film.SetStreamSelection(FirstVideo, true);
        film.GetNativeMediaType(FirstVideo, 0, out var own);
        ((IMFAttributes)own).GetUINT64(FrameSize, out long size);
        int wide = (int)(size >> 32), high = (int)size;
        if (((IMFAttributes)own).GetUINT64(Shape, out long shape) >= 0 && (int)shape > 0) wide = (int)(wide * (shape >> 32) / (int)shape); // points that are not square
        double scale = Math.Min(1.0, (double)width / Math.Max(wide, high));
        Check(MFCreateMediaType(out var wanted));
        wanted.SetGUID(MajorType, Video);
        wanted.SetGUID(SubType, Rgb);
        wanted.SetUINT64(FrameSize, (long)Even(wide * scale) << 32 | (uint)Even(high * scale));
        film.SetCurrentMediaType(FirstVideo, IntPtr.Zero, wanted);
        return film;

        static int Even(double n) => Math.Max(2, (int)(n / 2) * 2);
    }

    /// <summary>The picture before that moment which needs no other one, so it comes quickly.</summary>
    private static BitmapSource? At(IMFSourceReader film, double seconds)
    {
        film.SetCurrentPosition(Guid.Empty, new Moment { Type = 20, Value = (long)(seconds * 1e7) }); // VT_I8
        for (int i = 0; i < 100; i++)
        {
            film.ReadSample(FirstVideo, 0, out _, out int flags, out _, out var sample);
            if ((flags & 0x3) != 0) return null; // an error or the end
            if (sample == null) continue;
            film.GetCurrentMediaType(FirstVideo, out var type);
            ((IMFAttributes)type).GetUINT64(FrameSize, out long size);
            int width = (int)(size >> 32), height = (int)size;
            sample.ConvertToContiguousBuffer(out var buffer);
            buffer.Lock(out var bytes, out _, out int length);
            try
            {
                if (length < width * height * 4) return null;
                var picture = BitmapSource.Create(width, height, 96, 96, PixelFormats.Bgr32, null, bytes, length, length / height);
                picture.Freeze();
                return picture;
            }
            finally
            {
                buffer.Unlock();
                Marshal.ReleaseComObject(buffer);
                Marshal.ReleaseComObject(sample);
            }
        }
        return null;
    }

    private static void Check(int result) { if (result < 0) throw new COMException("", result); }

    // ── Media Foundation ──

    [StructLayout(LayoutKind.Explicit, Size = 24)]
    private struct Moment { [FieldOffset(0)] public short Type; [FieldOffset(8)] public long Value; }

    [DllImport("mfplat.dll")] private static extern int MFStartup(int version, int flags);
    [DllImport("mfplat.dll")] private static extern int MFCreateAttributes(out IMFAttributes attributes, int count);
    [DllImport("mfplat.dll")] private static extern int MFCreateMediaType(out IMFAttributes type);
    [DllImport("mfreadwrite.dll", CharSet = CharSet.Unicode)] private static extern int MFCreateSourceReaderFromURL(string path, IMFAttributes how, out IMFSourceReader film);

    [ComImport, Guid("2CD2D921-C447-44A7-A13C-4ADABFC247E3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFAttributes
    {
        void GetItem(); void GetItemType(); void CompareItem(); void Compare(); void GetUINT32();
        [PreserveSig] int GetUINT64(in Guid key, out long value);
        void GetDouble(); void GetGUID(); void GetStringLength(); void GetString(); void GetAllocatedString(); void GetBlobSize(); void GetBlob(); void GetAllocatedBlob(); void GetUnknown();
        void SetItem(); void DeleteItem(); void DeleteAllItems();
        void SetUINT32(in Guid key, int value);
        void SetUINT64(in Guid key, long value);
        void SetDouble();
        void SetGUID(in Guid key, in Guid value);
    }

    [ComImport, Guid("70AE66F2-C809-4E4F-8915-BDCB406B7993"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFSourceReader
    {
        void GetStreamSelection();
        void SetStreamSelection(int stream, [MarshalAs(UnmanagedType.Bool)] bool selected);
        void GetNativeMediaType(int stream, int index, [MarshalAs(UnmanagedType.IUnknown)] out object type);
        void GetCurrentMediaType(int stream, [MarshalAs(UnmanagedType.IUnknown)] out object type);
        void SetCurrentMediaType(int stream, IntPtr reserved, IMFAttributes type);
        void SetCurrentPosition(in Guid format, in Moment position);
        void ReadSample(int stream, int control, out int actual, out int flags, out long time, out IMFSample? sample);
    }

    [ComImport, Guid("C40A00F2-B93A-4D80-AE8C-5A1C634F58E4"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFSample
    {
        void A01(); void A02(); void A03(); void A04(); void A05(); void A06(); void A07(); void A08(); void A09(); void A10(); // of IMFAttributes
        void A11(); void A12(); void A13(); void A14(); void A15(); void A16(); void A17(); void A18(); void A19(); void A20();
        void A21(); void A22(); void A23(); void A24(); void A25(); void A26(); void A27(); void A28(); void A29(); void A30();
        void GetSampleFlags(); void SetSampleFlags(); void GetSampleTime(); void SetSampleTime(); void GetSampleDuration(); void SetSampleDuration(); void GetBufferCount(); void GetBufferByIndex();
        void ConvertToContiguousBuffer(out IMFMediaBuffer buffer);
    }

    [ComImport, Guid("045FA593-8799-42B8-BC8D-8968C6453507"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFMediaBuffer
    {
        void Lock(out IntPtr bytes, out int room, out int length);
        void Unlock();
    }
}
