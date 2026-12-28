using System;
using System.Runtime.InteropServices;
using System.Threading;

namespace MarGibFiles.Services;

/// <summary>
/// Listens to what the computer is playing (loopback of Windows Core Audio) and keeps the last moment of it.
/// </summary>
public sealed class WasapiLoopbackService : IDisposable
{
    private const int Kept = 1 << 13;
    private readonly object _lock = new();
    private readonly float[] _ring = new float[Kept];
    private Thread? _thread;
    private volatile bool _running;
    private int _next, _heard;

    public int Rate { get; private set; } = 48000;

    public void Start()
    {
        if (_running) return;
        _running = true;
        _heard = Environment.TickCount - 10_000;
        _thread = new Thread(CaptureLoop) { IsBackground = true, Name = "MarGibFilesLoopback" };
        _thread.Start();
    }

    public void Dispose()
    {
        _running = false;
        _thread?.Join(250);
    }

    /// <summary>The newest samples of all channels together; false when nothing has been heard for a while.</summary>
    public bool Read(float[] samples)
    {
        lock (_lock)
        {
            // Windows sends nothing at all while no program plays
            if (Environment.TickCount - _heard > 120) return false;
            for (int i = 0; i < samples.Length; i++) samples[i] = _ring[(_next - samples.Length + i) & (Kept - 1)];
            return true;
        }
    }

    private void CaptureLoop()
    {
        IAudioClient? audioClient = null;
        IAudioCaptureClient? captureClient = null;
        IntPtr formatPtr = IntPtr.Zero;
        try
        {
            var enumerator = (IMMDeviceEnumerator)new MMDeviceEnumeratorComObject();
            enumerator.GetDefaultAudioEndpoint(0 /* eRender */, 1 /* eMultimedia */, out var device);
            Guid iidAudioClient = typeof(IAudioClient).GUID;
            device.Activate(ref iidAudioClient, 1 /* CLSCTX_INPROC_SERVER */, IntPtr.Zero, out var objClient);
            audioClient = (IAudioClient)objClient;

            audioClient.GetMixFormat(out formatPtr);
            var fmt = Marshal.PtrToStructure<WAVEFORMATEX>(formatPtr);
            int channels = Math.Max(1, (int)fmt.nChannels);
            bool isFloat = fmt.wBitsPerSample == 32;
            Rate = (int)fmt.nSamplesPerSec;

            const uint AUDCLNT_STREAMFLAGS_LOOPBACK = 0x00020000;
            audioClient.Initialize(0 /* Shared */, AUDCLNT_STREAMFLAGS_LOOPBACK, 100_000_0 /* 100ms */, 0, formatPtr, Guid.Empty);

            Guid iidCapture = typeof(IAudioCaptureClient).GUID;
            audioClient.GetService(ref iidCapture, out var objCap);
            captureClient = (IAudioCaptureClient)objCap;
            audioClient.Start();

            var floats = Array.Empty<float>();
            var shorts = Array.Empty<short>();
            while (_running)
            {
                captureClient.GetNextPacketSize(out uint packet);
                if (packet == 0) { Thread.Sleep(8); continue; }
                captureClient.GetBuffer(out IntPtr data, out uint frames, out uint flags, out _, out _);
                int count = (int)frames * channels;
                bool silent = (flags & 2 /* AUDCLNT_BUFFERFLAGS_SILENT */) != 0 || data == IntPtr.Zero;
                if (!silent && isFloat)
                {
                    if (floats.Length < count) floats = new float[count];
                    Marshal.Copy(data, floats, 0, count);
                }
                else if (!silent)
                {
                    if (shorts.Length < count) shorts = new short[count];
                    Marshal.Copy(data, shorts, 0, count);
                }
                captureClient.ReleaseBuffer(frames);
                lock (_lock)
                {
                    for (int i = 0; i < count; i += channels)
                    {
                        float sum = 0;
                        if (!silent) for (int c = 0; c < channels; c++) sum += isFloat ? floats[i + c] : shorts[i + c] / 32768f;
                        _ring[_next] = sum / channels;
                        _next = (_next + 1) & (Kept - 1);
                    }
                    _heard = Environment.TickCount;
                }
            }
            audioClient.Stop();
        }
        catch (Exception ex) when (ex is COMException or InvalidCastException or ArgumentException) { } // no sound device: the bars stay at the bottom
        finally
        {
            if (formatPtr != IntPtr.Zero) Marshal.FreeCoTaskMem(formatPtr);
            if (captureClient != null) Marshal.ReleaseComObject(captureClient);
            if (audioClient != null) Marshal.ReleaseComObject(audioClient);
        }
    }

    // Minimal Core Audio COM Interfaces
    [StructLayout(LayoutKind.Sequential)]
    private struct WAVEFORMATEX
    {
        public ushort wFormatTag;
        public ushort nChannels;
        public uint nSamplesPerSec;
        public uint nAvgBytesPerSec;
        public ushort nBlockAlign;
        public ushort wBitsPerSample;
        public ushort cbSize;
    }

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    private class MMDeviceEnumeratorComObject { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceEnumerator
    {
        int EnumAudioEndpoints(int dataFlow, int dwStateMask, out IntPtr ppDevices);
        int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice ppEndpoint);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDevice
    {
        int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
    }

    [ComImport, Guid("1CB9AD4C-DBFA-4C32-B178-C2F568A703B2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioClient
    {
        int Initialize(int shareMode, uint streamFlags, long hnsBufferDuration, long hnsPeriodicity, IntPtr pFormat, Guid audioSessionGuid);
        int GetBufferSize(out uint pNumBufferFrames);
        int GetStreamLatency(out long phnsLatency);
        int GetCurrentPadding(out uint pNumPaddingFrames);
        int IsFormatSupported(int shareMode, IntPtr pFormat, out IntPtr ppClosestMatch);
        int GetMixFormat(out IntPtr ppDeviceFormat);
        int GetDevicePeriod(out long phnsDefaultDevicePeriod, out long phnsMinimumDevicePeriod);
        int Start();
        int Stop();
        int Reset();
        int SetEventHandle(IntPtr eventHandle);
        int GetService(ref Guid riid, [MarshalAs(UnmanagedType.IUnknown)] out object ppv);
    }

    [ComImport, Guid("C8ADBD64-E71E-48A0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioCaptureClient
    {
        int GetBuffer(out IntPtr ppData, out uint pNumFramesToRead, out uint pdwFlags, out ulong pu64DevicePosition, out ulong pu64QPCPosition);
        int ReleaseBuffer(uint numFramesRead);
        int GetNextPacketSize(out uint pNumFramesInNextPacket);
    }
}
