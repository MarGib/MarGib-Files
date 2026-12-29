using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace MarGibFiles.Services;

/// <summary>What the player needs from a way of playing films and sound.</summary>
internal interface IPlayback : IDisposable
{
    FrameworkElement View { get; }

    /// <summary>Subtitles and buttons can lie on top of the picture.</summary>
    bool AllowsOverlay { get; }
    TimeSpan Position { get; set; }

    /// <summary>Zero until the file is open.</summary>
    TimeSpan Duration { get; }
    void Play();
    void Pause();
    double Volume { set; }
    bool IsMuted { set; }
    double Speed { set; }

    /// <summary>In degrees; false when this way of playing cannot turn the picture.</summary>
    bool Rotate(int angle);
    event Action<string>? Failed;
    event Action? Ended;
}

/// <summary>The player of WPF: sound, and most films.</summary>
internal sealed class WpfPlayback : IPlayback
{
    private readonly MediaElement _media;
    private readonly DispatcherTimer _start = new() { Interval = TimeSpan.FromMilliseconds(200) };
    private bool _isPlaying;
    private int _tries, _stands, _jumps, _returns;
    private TimeSpan _from, _seen;

    public WpfPlayback(string path, bool isFilm)
    {
        _media = new MediaElement { Source = SafeAddress(path), LoadedBehavior = MediaState.Manual, UnloadedBehavior = MediaState.Close, Stretch = Stretch.Uniform, ScrubbingEnabled = true };
        _media.MediaFailed += (_, e) => Failed?.Invoke(e.ErrorException?.Message ?? "");
        _media.MediaEnded += (_, _) => Ended?.Invoke();
        _media.MediaOpened += (_, _) => { if (isFilm && !_media.HasVideo) Failed?.Invoke(""); }; // only sound came out of a film
        _media.MediaOpened += (_, _) => { if (_tries > 0 && _from > TimeSpan.Zero) _media.Position = _from; };
        _start.Tick += (_, _) => CheckStart();
    }

    /// <summary>
    /// In a program that has just started, Windows sometimes opens a file and then does not play it: the clock stands. The
    /// same happens after a jump in some MKV. Asking to play again changes nothing, opening the file again does.
    /// </summary>
    private void CheckStart()
    {
        if (Duration == TimeSpan.Zero) return; // still opening
        var now = _media.Position;
        if (now > _seen && IsBefore(now) && ++_returns <= 3) // it began from the start and forgot the place it was sent to
        {
            _media.Position = _from;
            (_seen, _jumps, _stands) = (_from, 3, 0);
            return;
        }
        bool moves = now != _seen && _jumps == 0; // a jump to another place changes the time too, and in films it takes a while
        _seen = now;
        if (_jumps > 0) _jumps--;
        if (moves) _tries = 0;
        if (!_isPlaying || _tries == 3 || moves) { _start.Stop(); return; }
        if (++_stands < (_from > TimeSpan.Zero ? 12 : 4)) return;
        _stands = 0;
        _tries++;
        _jumps = 1;
        var source = _media.Source;
        _media.Close();
        _media.Source = null;
        _media.Source = source;
        _media.Play();
    }

    private bool IsBefore(TimeSpan now) => now < _from - TimeSpan.FromSeconds(1);

    public event Action<string>? Failed;
    public event Action? Ended;
    public FrameworkElement View => _media;
    public bool AllowsOverlay => true;
    public TimeSpan Position { get => _start.IsEnabled && IsBefore(_media.Position) ? _from : _media.Position; set { _media.Position = _from = value; (_jumps, _stands, _returns) = (3, 0, 0); if (_isPlaying) _start.Start(); } }
    public TimeSpan Duration => _media.NaturalDuration.HasTimeSpan ? _media.NaturalDuration.TimeSpan : TimeSpan.Zero;
    public double Volume { set => _media.Volume = value; }
    public bool IsMuted { set => _media.IsMuted = value; }
    public double Speed { set => _media.SpeedRatio = value; }
    public void Play() { _isPlaying = true; _media.Play(); (_seen, _jumps, _stands) = (_media.Position, 0, 0); _start.Start(); }
    public void Pause() { _isPlaying = false; _media.Pause(); }
    public bool Rotate(int angle) { _media.LayoutTransform = angle == 0 ? Transform.Identity : new RotateTransform(angle); return true; }
    public void Dispose() { _start.Stop(); _media.Stop(); _media.Close(); }

    [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
    private static extern int GetShortPathNameW(string path, StringBuilder result, int size);

    /// <summary>MediaElement does not open names with characters that mean something in an address, so it gets the short name.</summary>
    private static Uri SafeAddress(string path)
    {
        if (path.IndexOfAny(new[] { '#', '%', '?', ';' }) >= 0)
        {
            var name = new StringBuilder(1024);
            int length = GetShortPathNameW(path, name, name.Capacity);
            if (length > 0 && length < name.Capacity) return new Uri(name.ToString());
        }
        return new Uri(path);
    }
}

/// <summary>Nothing plays, because Windows has no codec for the file.</summary>
internal sealed class NoPlayback : IPlayback
{
    public FrameworkElement View { get; } = new Border();
    public bool AllowsOverlay => true;
    public TimeSpan Position { get; set; }
    public TimeSpan Duration => TimeSpan.Zero;
    public double Volume { set { } }
    public bool IsMuted { set { } }
    public double Speed { set { } }
    public void Play() { }
    public void Pause() { }
    public bool Rotate(int angle) => true;
    public event Action<string>? Failed { add { } remove { } }
    public event Action? Ended { add { } remove { } }
    public void Dispose() { }
}

/// <summary>Media Foundation in a window of its own: films of phones (HEVC) that WPF does not open.</summary>
internal sealed class NativePlayback : IPlayback
{
    private readonly MediaFoundationPlayer _player;
    private readonly DispatcherTimer _watch = new() { Interval = TimeSpan.FromMilliseconds(250) };
    private int _waited;
    private bool _opened, _playing = true, _ended, _started;
    private TimeSpan? _wanted; // a place to go to before the start

    public NativePlayback(string path, int voice, int voices)
    {
        _player = new MediaFoundationPlayer(path, voice, voices);
        _watch.Tick += (_, _) => Watch();
        _watch.Start();
    }

    public event Action<string>? Failed;
    public event Action? Ended;
    public FrameworkElement View => _player;
    public bool AllowsOverlay => false; // a window inside a window lies above everything of WPF
    public TimeSpan Position { get => _wanted ?? _player.Position; set { _ended = false; if (_started) _player.Position = value; else _wanted = value; } }
    public TimeSpan Duration => _player.Duration;
    public double Volume { set => _player.SetVolume(value); }
    public bool IsMuted { set => _player.SetMute(value); }
    public double Speed { set => _player.SetRate(value); }
    public void Play() { _playing = true; if (_started) _player.Play(); }
    public void Pause() { _playing = false; if (_started) _player.Pause(); }
    public bool Rotate(int angle) => angle == 0;

    /// <summary>This player reports neither the end nor a failure, so both are looked for.</summary>
    private void Watch()
    {
        if (!_started && _player.IsWaiting)
        {
            _started = true;
            if (_wanted is { } place) (_player.Position, _wanted) = (place, null);
            if (_playing) _player.Play();
        }
        double duration = Duration.TotalSeconds;
        if (duration > 0)
        {
            _opened = true;
            if (_playing && !_ended && Position.TotalSeconds >= duration - 0.15) { _ended = true; _playing = false; Ended?.Invoke(); }
        }
        else if (_opened || _player.LastError != null || ++_waited > 40) // an open film loses its length when Windows gives it up
        {
            _watch.Stop();
            Failed?.Invoke(_player.LastError ?? "");
        }
    }

    public void Dispose() { _watch.Stop(); _player.Dispose(); }
}

/// <summary>Where films were stopped. Only a fingerprint of the path is kept, never a name.</summary>
internal static class PlaybackPositions
{
    private const int Kept = 200;

    private static string FilePath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "MarGibFiles", "positions.ini");

    private static string KeyOf(string path)
    {
        using var sha = SHA256.Create();
        return BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(path.ToUpperInvariant())), 0, 12).Replace("-", "");
    }

    private static List<string> Read()
    {
        try { return File.Exists(FilePath) ? File.ReadAllLines(FilePath).ToList() : new(); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return new(); }
    }

    public static double Get(string path)
    {
        string key = KeyOf(path) + "=";
        string? line = Read().FirstOrDefault(l => l.StartsWith(key, StringComparison.Ordinal));
        return line != null && double.TryParse(line.Substring(key.Length), NumberStyles.Float, CultureInfo.InvariantCulture, out double s) ? s : 0;
    }

    /// <summary>The very beginning and the end are not worth remembering.</summary>
    public static void Set(string path, double seconds, double duration)
    {
        string key = KeyOf(path) + "=";
        var lines = Read();
        int before = lines.RemoveAll(l => l.StartsWith(key, StringComparison.Ordinal));
        bool keep = seconds > 20 && seconds < duration - 20;
        if (!keep && before == 0) return;
        if (keep) lines.Insert(0, key + seconds.ToString("0.0", CultureInfo.InvariantCulture));
        Write(lines);
    }

    /// <summary>The file has another name now.</summary>
    public static void Move(string from, string to)
    {
        string old = KeyOf(from) + "=", now = KeyOf(to) + "=";
        var lines = Read();
        int at = lines.FindIndex(l => l.StartsWith(old, StringComparison.Ordinal));
        if (at < 0) return;
        lines[at] = now + lines[at].Substring(old.Length);
        Write(lines);
    }

    private static void Write(List<string> lines)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            File.WriteAllLines(FilePath, lines.Take(Kept));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }
}
