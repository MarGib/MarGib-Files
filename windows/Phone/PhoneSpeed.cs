using System;
using System.Collections.Generic;
using System.Diagnostics;

namespace MarGibFiles.Phone;

/// <summary>The speed of the last half a minute, and from it the time that is left.</summary>
public sealed class PhoneSpeed
{
    private readonly Queue<(double Time, long Bytes, int Files)> _marks = new();
    private readonly Func<double> _clock;
    private double _began, _last;
    private long _bytes;
    private int _files;

    public PhoneSpeed(Func<double>? clock = null)
    {
        var watch = Stopwatch.StartNew();
        _clock = clock ?? (() => watch.Elapsed.TotalSeconds);
        Forget();
    }

    /// <summary>After a pause the old speed says nothing.</summary>
    public void Forget()
    {
        _marks.Clear();
        _began = _last = _clock();
        _marks.Enqueue((_began, _bytes, _files));
    }

    public void Add(long bytes) { _bytes += bytes; Mark(); }
    public void FileDone() { _files++; Mark(); }

    private void Mark()
    {
        double now = _clock();
        if (now - _last >= 0.5) { _marks.Enqueue((now, _bytes, _files)); _last = now; }
        while (_marks.Count > 2 && now - _marks.Peek().Time > 30) _marks.Dequeue();
    }

    public double Now => _clock() - _marks.Peek().Time is > 1 and var time ? (_bytes - _marks.Peek().Bytes) / time : 0;

    /// <summary>
    /// Null in the first 20 seconds. Many small files take longer than a large one of the same size, because the phone needs
    /// time to open each of them, so that time is counted by files and the rest by bytes.
    /// </summary>
    public TimeSpan? Left(long bytes, int files)
    {
        const double opening = 0.04;
        double now = _clock(), time = now - _marks.Peek().Time;
        long moved = _bytes - _marks.Peek().Bytes;
        int ended = _files - _marks.Peek().Files;
        if (now - _began < 20 || time <= 0 || moved == 0) return null;
        double forFiles = Math.Min(time * 0.8, ended * opening), perFile = ended > 0 ? forFiles / ended : opening;
        return TimeSpan.FromSeconds(Math.Min(3_000_000, bytes * (time - forFiles) / moved + files * perFile));
    }
}
