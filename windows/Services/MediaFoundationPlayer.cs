using System;
using System.Runtime.InteropServices;
using System.Windows.Interop;

namespace MarGibFiles.Services;

/// <summary>
/// Lightweight, zero-dependency native Windows Media Foundation (MFPlay) video player
/// hosted in a WPF HwndHost. Uses installed Media Foundation codecs such as
/// Microsoft.HEVCVideoExtension to play iPhone .mov (HEVC / hvc1) and large .mp4 files
/// with full Unicode path support (including macOS PUA characters like U+F028 on exFAT).
/// </summary>
public sealed class MediaFoundationPlayer : HwndHost
{
    private IntPtr _hwndChild = IntPtr.Zero;
    private IMFPMediaPlayer? _player;
    private readonly string _pendingPath;
    private readonly int _voice, _voices;
    private bool _isPlaying;
    private bool _isMuted;
    private volatile bool _disposed;
    private float _volume = 0.85f;
    private float _rate = 1.0f;

    public bool IsPlayerReady => _player != null && !_disposed;
    public bool IsPlaying => _isPlaying;
    public string? LastError { get; private set; }

    /// <summary>
    /// The film opens and waits for the start. With <paramref name="voice"/> below zero Windows chooses its sound, otherwise
    /// Windows has to know as many voices as the film has.
    /// </summary>
    public MediaFoundationPlayer(string path, int voice, int voices) => (_pendingPath, _voice, _voices) = (path, voice, voices);

    /// <summary>The film is open and waits for the start.</summary>
    public bool IsWaiting => IsPlayerReady && _player!.GetState(out int state) >= 0 && state == 1;

    protected override HandleRef BuildWindowCore(HandleRef hwndParent)
    {
        _hwndChild = CreateWindowEx(
            0, "STATIC", "",
            WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_CLIPSIBLINGS,
            0, 0, Math.Max(1, (int)ActualWidth), Math.Max(1, (int)ActualHeight),
            hwndParent.Handle, IntPtr.Zero, GetModuleHandle(null), IntPtr.Zero);

        try
        {
            int hr = MFPCreateMediaPlayer(
                null,
                false, // fStartPlayback
                MFP_CREATION_OPTIONS.None,
                IntPtr.Zero,
                _hwndChild,
                out _player);

            if (hr == 0 && _player != null) hr = Open(_player);
            if (hr == 0 && _player != null)
            {
                _isPlaying = true;
                try { _player.SetVolume(_volume); } catch { }
            }
            else
            {
                LastError = $"MFPCreateMediaPlayer failed (HRESULT 0x{hr:X8})";
            }
        }
        catch (Exception ex)
        {
            LastError = ex.Message;
        }

        return new HandleRef(this, _hwndChild);
    }

    /// <summary>Another voice has to be chosen before the film is given to the player.</summary>
    private int Open(IMFPMediaPlayer player)
    {
        int hr = player.CreateMediaItemFromURL(_pendingPath, true, UIntPtr.Zero, out var item);
        if (hr < 0) return hr;
        var film = (IMFPMediaItem)Marshal.GetObjectForIUnknown(item);
        IntPtr value = Marshal.AllocCoTaskMem(24);
        try
        {
            film.GetNumberOfStreams(out int count);
            int voice = 0;
            for (int i = 0; i < count && _voice >= 0; i++)
            {
                ZeroMemory24(value);
                if (film.GetStreamAttribute(i, MF_MT_MAJOR_TYPE, value) < 0 || Marshal.ReadInt16(value) != 72) continue; // VT_CLSID
                bool isSound = Marshal.PtrToStructure<Guid>(Marshal.ReadIntPtr(value, 8)) == MFMediaType_Audio;
                PropVariantClear(value);
                if (isSound) film.SetStreamSelection(i, voice++ == _voice);
            }
            return _voice < 0 || voice == _voices ? player.SetMediaItem(item) : -1;
        }
        finally
        {
            Marshal.FreeCoTaskMem(value);
            Marshal.ReleaseComObject(film);
            Marshal.Release(item);
        }
    }

    protected override void OnWindowPositionChanged(System.Windows.Rect rcBoundingBox)
    {
        base.OnWindowPositionChanged(rcBoundingBox);
        UpdateVideo();
    }

    public void Play()
    {
        if (!IsPlayerReady) return;
        try { _player!.Play(); _isPlaying = true; } catch { }
    }

    public void Pause()
    {
        if (!IsPlayerReady) return;
        try { _player!.Pause(); _isPlaying = false; } catch { }
    }

    public void Stop()
    {
        if (!IsPlayerReady) return;
        try { _player!.Stop(); _isPlaying = false; } catch { }
    }

    public void SetVolume(double vol)
    {
        _volume = (float)Math.Max(0.0, Math.Min(1.0, vol));
        if (!IsPlayerReady) return;
        try { _player!.SetVolume(_volume); } catch { }
    }

    public void SetMute(bool mute)
    {
        _isMuted = mute;
        if (!IsPlayerReady) return;
        try { _player!.SetMute(_isMuted); } catch { }
    }

    public void SetRate(double rate)
    {
        _rate = (float)Math.Max(0.25, Math.Min(4.0, rate));
        if (!IsPlayerReady) return;
        try { _player!.SetRate(_rate); } catch { }
    }

    public TimeSpan Position
    {
        get
        {
            if (!IsPlayerReady) return TimeSpan.Zero;
            IntPtr pvPtr = Marshal.AllocCoTaskMem(24);
            try
            {
                ZeroMemory24(pvPtr);
                var posType = MFP_POSITIONTYPE_100NS;
                int hr = _player!.GetPosition(ref posType, pvPtr);
                if (hr == 0)
                {
                    ushort vt = (ushort)Marshal.ReadInt16(pvPtr, 0);
                    if (vt == 20 || vt == 21) // VT_I8 or VT_UI8
                    {
                        long ticks = Marshal.ReadInt64(pvPtr, 8);
                        if (ticks >= 0) return TimeSpan.FromTicks(ticks);
                    }
                }
            }
            catch { }
            finally { Marshal.FreeCoTaskMem(pvPtr); }
            return TimeSpan.Zero;
        }
        set
        {
            if (!IsPlayerReady) return;
            IntPtr pvPtr = Marshal.AllocCoTaskMem(24);
            try
            {
                ZeroMemory24(pvPtr);
                Marshal.WriteInt16(pvPtr, 0, 20); // VT_I8
                Marshal.WriteInt64(pvPtr, 8, Math.Max(0L, value.Ticks));
                var posType = MFP_POSITIONTYPE_100NS;
                _player!.SetPosition(ref posType, pvPtr);
            }
            catch { }
            finally { Marshal.FreeCoTaskMem(pvPtr); }
        }
    }

    public TimeSpan Duration
    {
        get
        {
            if (!IsPlayerReady) return TimeSpan.Zero;
            IntPtr pvPtr = Marshal.AllocCoTaskMem(24);
            try
            {
                ZeroMemory24(pvPtr);
                var posType = MFP_POSITIONTYPE_100NS;
                int hr = _player!.GetDuration(ref posType, pvPtr);
                if (hr == 0)
                {
                    ushort vt = (ushort)Marshal.ReadInt16(pvPtr, 0);
                    if (vt == 20 || vt == 21) // VT_I8 or VT_UI8
                    {
                        long ticks = Marshal.ReadInt64(pvPtr, 8);
                        if (ticks > 0) return TimeSpan.FromTicks(ticks);
                    }
                }
            }
            catch { }
            finally { Marshal.FreeCoTaskMem(pvPtr); }
            return TimeSpan.Zero;
        }
    }

    private static void ZeroMemory24(IntPtr ptr)
    {
        Marshal.WriteInt64(ptr, 0, 0);
        Marshal.WriteInt64(ptr, 8, 0);
        Marshal.WriteInt64(ptr, 16, 0);
    }

    public void UpdateVideo()
    {
        if (!IsPlayerReady || _hwndChild == IntPtr.Zero) return;
        try { _player!.UpdateVideo(); } catch { }
    }

    public void ShutdownPlayer()
    {
        if (_disposed) return;
        _disposed = true;
        var p = _player;
        _player = null;
        _isPlaying = false;
        if (p != null)
        {
            // Release COM directly without calling IMFPMediaPlayer::Shutdown(), which hits
            // an AccessViolationException (0xC0000005) at mfplay.dll+0x3663d on Windows 11 24H2.
            try { p.Stop(); } catch { }
            try { Marshal.ReleaseComObject(p); } catch { }
        }
    }

    protected override void DestroyWindowCore(HandleRef hwnd)
    {
        ShutdownPlayer();
        if (_hwndChild != IntPtr.Zero)
        {
            try { DestroyWindow(_hwndChild); } catch { }
            _hwndChild = IntPtr.Zero;
        }
    }

    // ────────────────────────── Native MFPlay / Win32 Interop ──────────────────────────

    private static readonly Guid MFP_POSITIONTYPE_100NS = Guid.Empty;
    private static readonly Guid MF_MT_MAJOR_TYPE = new("48EBA18E-F8C9-4687-BF11-0A74C9F96A8F"), MFMediaType_Audio = new("73647561-0000-0010-8000-00AA00389B71");
    private const int WS_CHILD = 0x40000000;
    private const int WS_VISIBLE = 0x10000000;
    private const int WS_CLIPCHILDREN = 0x02000000;
    private const int WS_CLIPSIBLINGS = 0x04000000;

    [Flags]
    private enum MFP_CREATION_OPTIONS : uint
    {
        None = 0
    }

    [DllImport("mfplay.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
    private static extern int MFPCreateMediaPlayer(
        [MarshalAs(UnmanagedType.LPWStr)] string? pwszURL,
        [MarshalAs(UnmanagedType.Bool)] bool fStartPlayback,
        MFP_CREATION_OPTIONS creationOptions,
        IntPtr pCallback,
        IntPtr hWnd,
        out IMFPMediaPlayer ppMediaPlayer);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateWindowEx(
        int dwExStyle, string lpClassName, string lpWindowName, int dwStyle,
        int x, int y, int nWidth, int nHeight,
        IntPtr hWndParent, IntPtr hMenu, IntPtr hInstance, IntPtr lpParam);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DestroyWindow(IntPtr hWnd);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr GetModuleHandle(string? lpModuleName);

    [DllImport("ole32.dll")]
    private static extern int PropVariantClear(IntPtr value);

    [ComImport]
    [Guid("90EB3E6B-ECBF-45CC-B1DA-C6FE3EA70D57")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFPMediaItem
    {
        void GetMediaPlayer(); void GetURL(); void GetObject(); void GetUserData(); void SetUserData(); void GetStartStopPosition(); void SetStartStopPosition();
        void HasVideo(); void HasAudio(); void IsProtected(); void GetDuration();
        [PreserveSig] int GetNumberOfStreams(out int count);
        void GetStreamSelection();
        [PreserveSig] int SetStreamSelection(int stream, [MarshalAs(UnmanagedType.Bool)] bool selected);
        [PreserveSig] int GetStreamAttribute(int stream, in Guid attribute, IntPtr value);
    }

    [ComImport]
    [Guid("A714590A-58AF-430A-85BF-44F5EC838D85")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFPMediaPlayer
    {
        [PreserveSig] int Play();
        [PreserveSig] int Pause();
        [PreserveSig] int Stop();
        [PreserveSig] int FrameStep();
        [PreserveSig] int SetPosition(ref Guid guidPositionType, IntPtr pvPositionValue);
        [PreserveSig] int GetPosition(ref Guid guidPositionType, IntPtr pvPositionValue);
        [PreserveSig] int GetDuration(ref Guid guidPositionType, IntPtr pvDurationValue);
        [PreserveSig] int SetRate(float flRate);
        [PreserveSig] int GetRate(out float pflRate);
        [PreserveSig] int GetSupportedRates([MarshalAs(UnmanagedType.Bool)] bool fForwardDirection, out float pflSlowestRate, out float pflFastestRate);
        [PreserveSig] int GetState(out int peState);
        [PreserveSig] int CreateMediaItemFromURL([MarshalAs(UnmanagedType.LPWStr)] string pwszURL, [MarshalAs(UnmanagedType.Bool)] bool fSync, UIntPtr dwUserData, out IntPtr ppMediaItem);
        [PreserveSig] int CreateMediaItemFromObject([MarshalAs(UnmanagedType.IUnknown)] object pIUnknownObj, [MarshalAs(UnmanagedType.Bool)] bool fSync, UIntPtr dwUserData, out IntPtr ppMediaItem);
        [PreserveSig] int SetMediaItem(IntPtr pIMFPMediaItem);
        [PreserveSig] int ClearMediaItem();
        [PreserveSig] int GetMediaItem(out IntPtr ppIMFPMediaItem);
        [PreserveSig] int GetVolume(out float pflVolume);
        [PreserveSig] int SetVolume(float flVolume);
        [PreserveSig] int GetMute([MarshalAs(UnmanagedType.Bool)] out bool pfMute);
        [PreserveSig] int SetMute([MarshalAs(UnmanagedType.Bool)] bool fMute);
        [PreserveSig] int GetNativeVideoSize(out long pszVideo, out long pszARVideo);
        [PreserveSig] int GetIdealVideoSize(out long pszMin, out long pszMax);
        [PreserveSig] int SetVideoSourceRect(IntPtr pnrcSource);
        [PreserveSig] int GetVideoSourceRect(IntPtr pnrcSource);
        [PreserveSig] int SetAspectRatioMode(uint dwAspectRatioMode);
        [PreserveSig] int GetAspectRatioMode(out uint pdwAspectRatioMode);
        [PreserveSig] int GetVideoWindow(out IntPtr phwndVideo);
        [PreserveSig] int UpdateVideo();
        [PreserveSig] int SetBorderColor(uint Clr);
        [PreserveSig] int GetBorderColor(out uint pClr);
        [PreserveSig] int InsertEffect([MarshalAs(UnmanagedType.IUnknown)] object pEffect, [MarshalAs(UnmanagedType.Bool)] bool fOptional);
        [PreserveSig] int RemoveEffect([MarshalAs(UnmanagedType.IUnknown)] object pEffect);
        [PreserveSig] int RemoveAllEffects();
        [PreserveSig] int Shutdown();
    }
}
