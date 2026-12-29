using System;
using System.Diagnostics;
using System.Threading;

namespace MarGibFiles.Services;

/// <summary>
/// Keeps one job to the speed that the user allows, also when many threads copy for it. Windows wakes a thread later than it
/// asked, so what was late is made up for, but never more than one second of it: after a pause nothing rushes.
/// </summary>
public sealed class Pace
{
    private const double MostLate = 1000;
    private readonly Stopwatch _clock = Stopwatch.StartNew();
    private readonly Func<double> _limit;
    private double _due;

    /// <param name="limit">In megabytes a second; zero for none.</param>
    public Pace(Func<double> limit) => _limit = limit;

    /// <summary>Comes back when so many more bytes were allowed.</summary>
    public void Wait(long bytes, CancellationToken cancel)
    {
        double limit = _limit(), due;
        if (limit <= 0 || bytes <= 0) return;
        lock (_clock) due = _due = Math.Max(_due, _clock.Elapsed.TotalMilliseconds - MostLate) + bytes / 1048576.0 / limit * 1000;
        // In parts, because the user may choose another limit meanwhile
        while (due - _clock.Elapsed.TotalMilliseconds is > 10 and var left && _limit() == limit)
            if (cancel.WaitHandle.WaitOne((int)Math.Min(250, left))) cancel.ThrowIfCancellationRequested();
        if (_limit() != limit) lock (_clock) _due = Math.Min(_due, _clock.Elapsed.TotalMilliseconds);
    }
}
