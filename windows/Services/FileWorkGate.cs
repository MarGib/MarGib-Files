using System;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>
/// Counts running file operations and lets the updater stop new ones from starting,
/// so the program is never replaced in the middle of a copy.
/// </summary>
public static class FileWorkGate
{
    private static readonly object Sync = new();
    private static int _running;
    private static bool _closed;

    /// <summary>Registers an operation until the result is disposed; null while an update is being installed.</summary>
    public static IDisposable? TryEnter()
    {
        lock (Sync)
        {
            if (_closed) return null;
            _running++;
            return new Pass();
        }
    }

    public static void Close() { lock (Sync) _closed = true; }
    public static void Open() { lock (Sync) _closed = false; }
    public static bool IsIdle { get { lock (Sync) return _running == 0; } }

    public static string BlockedMessage => T("An update is being installed. Try again after the restart.");

    private sealed class Pass : IDisposable
    {
        private bool _released;

        public void Dispose()
        {
            lock (Sync)
            {
                if (_released) return;
                _released = true;
                _running--;
            }
        }
    }
}
