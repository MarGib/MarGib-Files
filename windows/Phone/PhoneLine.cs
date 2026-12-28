using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Threading;
using Timer = System.Threading.Timer;

namespace MarGibFiles.Phone;

/// <summary>What is asked first when several things want the phone.</summary>
public enum PhoneUrgency { Presence = 1, Shown = 2, Copy = 3, LargePreview = 4, Ahead = 5 }

/// <summary>One thing asked from a phone.</summary>
public class PhoneCall
{
    internal readonly ManualResetEventSlim Ended = new();
    internal Action<IPhoneSource, PhoneCall>? Work;
    internal Exception? Error;
    internal PhoneUrgency Urgency;
    internal long Number, LastSign;
    internal bool IsInterrupted;
    private int _isClosed;

    public bool IsEnded => Ended.IsSet;

    /// <summary>Nobody waits for the answer any more.</summary>
    public volatile bool IsCancelled;

    /// <summary>Said after every answer of the phone, and while the call waits for something else than the phone.</summary>
    public void Beat() => Interlocked.Exchange(ref LastSign, Stopwatch.GetTimestamp());

    internal bool Close(Exception? error)
    {
        if (Interlocked.Exchange(ref _isClosed, 1) != 0) return false;
        Error = error;
        Ended.Set();
        return true;
    }
}

/// <summary>
/// The only way to a phone. A phone does one thing at a time, so everything goes through one thread, the most urgent
/// first. A call that does not come back is given up together with its thread, and a new connection is made in a new one.
/// </summary>
public sealed class PhoneLine : IDisposable
{
    private readonly Func<IPhoneSource> _connect;
    private readonly object _lock = new();
    private readonly List<PhoneCall> _waiting = new();
    private readonly Timer _watch;
    private readonly TimeSpan _silence, _patience;
    private PhoneCall? _current;
    private IPhoneSource? _source;
    private int _session;
    private long _numbers;
    private bool _isRunning, _isRenewing, _isDisposed;

    /// <summary>Threads that were given up and still hang. When there are several, a new one would only hang too.</summary>
    private int _lost;
    private const int MostLost = 2;
    private Thread? _thread;

    /// <param name="silence">How long a phone may say nothing before the call is interrupted.</param>
    /// <param name="patience">How long after that it is given up.</param>
    public PhoneLine(Func<IPhoneSource> connect, TimeSpan? silence = null, TimeSpan? patience = null)
    {
        _connect = connect;
        _silence = silence ?? TimeSpan.FromSeconds(45);
        _patience = patience ?? TimeSpan.FromSeconds(15);
        var step = TimeSpan.FromMilliseconds(Math.Max(5, Math.Min(500, _patience.TotalMilliseconds / 4)));
        _watch = new Timer(_ => Watch(), null, step, step);
    }

    /// <summary>Grows with every new connection. After that the numbers of files are not the same.</summary>
    public int Session { get { lock (_lock) return _session; } }

    /// <summary>Something more urgent than a copy is waiting, so the copy should let it go first.</summary>
    public bool IsWantedBefore(PhoneUrgency urgency) { lock (_lock) return _waiting.Any(c => c.Urgency < urgency); }

    public PhoneCall Start(PhoneUrgency urgency, Action<IPhoneSource, PhoneCall> work)
    {
        var call = new PhoneCall { Work = work, Urgency = urgency };
        lock (_lock)
        {
            if (_isDisposed || _lost > MostLost)
            {
                call.Close(_isDisposed ? new OperationCanceledException() : new PhoneException(PhoneReason.Silent));
                return call;
            }
            call.Number = ++_numbers;
            _waiting.Add(call);
            if (!_isRunning) Run();
            Monitor.PulseAll(_lock);
        }
        return call;
    }

    /// <exception cref="PhoneException">The phone did not answer, or answered with an error.</exception>
    public T Ask<T>(PhoneUrgency urgency, Func<IPhoneSource, PhoneCall, T> work, CancellationToken cancel = default)
    {
        T answer = default!;
        Wait(Start(urgency, (s, c) => answer = work(s, c)), cancel);
        return answer;
    }

    public void Wait(PhoneCall call, CancellationToken cancel = default)
    {
        try { call.Ended.Wait(cancel); }
        catch (OperationCanceledException) { Cancel(call); throw; }
        if (call.Error is OperationCanceledException) throw new OperationCanceledException(cancel);
        if (call.Error is { } error) throw new PhoneException(error.Message, error) { IsFinal = error is PhoneException { IsFinal: true } };
    }

    public void Cancel(PhoneCall call)
    {
        call.IsCancelled = true;
        bool isCurrent;
        lock (_lock) { _waiting.Remove(call); isCurrent = _current == call; }
        if (!isCurrent) call.Close(new OperationCanceledException());
    }

    /// <summary>The next call gets a new connection.</summary>
    public void Renew() { lock (_lock) _isRenewing = true; }

    private void Run()
    {
        _isRunning = true;
        int session = ++_session;
        _thread = new Thread(() => Work(session)) { IsBackground = true, Name = "Phone" };
        _thread.Start();
    }

    private void Work(int session)
    {
        IPhoneSource? source = null;
        try
        {
            while (true)
            {
                PhoneCall call;
                bool isNew;
                lock (_lock)
                {
                    while (_session == session && !_isDisposed && _waiting.Count == 0) Monitor.Wait(_lock);
                    if (_isDisposed || _session != session) return;
                    call = _waiting.OrderBy(c => c.Urgency).ThenBy(c => c.Number).First();
                    _waiting.Remove(call);
                    isNew = source == null || _isRenewing;
                    // The same thread, but another connection with other numbers of files
                    if (source != null && _isRenewing) session = ++_session;
                    _isRenewing = false;
                    if (isNew) _source = null;
                    _current = call;
                    call.Beat();
                }
                Exception? error = null;
                try
                {
                    if (isNew)
                    {
                        var old = source;
                        source = null;
                        old?.Dispose();
                        source = _connect();
                        lock (_lock) if (_session == session) _source = source;
                    }
                    if (!call.IsCancelled) call.Work!(source!, call); else error = new OperationCanceledException();
                }
                catch (Exception ex) { error = ex; }
                lock (_lock) if (_current == call) _current = null;
                call.Close(error);
            }
        }
        finally
        {
            try { source?.Dispose(); }
            catch (Exception) { }
            lock (_lock) if (_session != session && !_isDisposed) _lost--;
        }
    }

    private void Watch()
    {
        PhoneCall? call, dead = null;
        IPhoneSource? silent = null;
        lock (_lock)
        {
            call = _current;
            if (call == null || _isDisposed) return;
            var quiet = TimeSpan.FromSeconds((Stopwatch.GetTimestamp() - Interlocked.Read(ref call.LastSign)) / (double)Stopwatch.Frequency);
            if (quiet > _silence + _patience)
            {
                // The thread may hang for ever. It is left alone, and what it brings later is not used
                (dead, _current, _source) = (call, null, null);
                call.IsCancelled = true;
                _lost++;
                Run();
            }
            else if (quiet > _silence && !call.IsInterrupted) { call.IsInterrupted = true; silent = _source; }
        }
        dead?.Close(new PhoneException(PhoneReason.Silent));
        if (silent != null) ThreadPool.QueueUserWorkItem(_ => { try { silent.Interrupt(); } catch (Exception) { } });
    }

    /// <summary>
    /// Ends the connection. What the phone is sending now is taken to the end, because it could hang otherwise; that is less
    /// than a second when it gives files in parts.
    /// </summary>
    public void Dispose()
    {
        List<PhoneCall> left;
        lock (_lock)
        {
            if (_isDisposed) return;
            _isDisposed = true;
            left = _waiting.ToList();
            if (_current != null) { left.Add(_current); _current.IsCancelled = true; }
            _waiting.Clear();
            Monitor.PulseAll(_lock);
        }
        _watch.Dispose();
        foreach (var call in left) call.Close(new OperationCanceledException());
    }

    /// <summary>Waits after <see cref="Dispose"/> until the phone is left alone; false when that takes too long.</summary>
    public bool WaitForEnd(TimeSpan time) => _thread?.Join(time) != false;
}
