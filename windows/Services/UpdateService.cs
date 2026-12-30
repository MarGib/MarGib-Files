using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>
/// Installs a new version, which Releases finds and checks. File operations that run are waited for, then the .exe is swapped
/// in its place. Windows allows renaming a running .exe, so no helper script is needed: the old version starts the new one,
/// waits until its window works, and only then exits. The new version deletes the .bak copy. If it does not start, the old one returns.
/// </summary>
public static class UpdateService
{
    /// <summary>The program with its number, as the user sees it.</summary>
    public static string ProgramAndVersion => "MarGib Files " + CurrentVersion;

    /// <summary>The version in the project file, the only place where it is written.</summary>
    public static readonly string CurrentVersion = typeof(UpdateService).Assembly.GetName().Version.ToString(3);

    public static string NameOf(ReleasePlace place) => place switch { ReleasePlace.Own => T("Own server"), ReleasePlace.Server => T("Author’s server"), _ => "GitHub" };

    // Contract between versions: every future version must accept this argument and report back.
    private const string UpdatedFromArg = "--updated-from";
    private static readonly TimeSpan StartTimeout = TimeSpan.FromSeconds(60);
    private static string ReadyEventName(int oldPid) => $@"Local\MarGibFiles.Update.{oldPid}";

    /// <summary>
    /// Takes the new version, then replaces the running one.
    /// Returns Ok when the new version is running and this process should exit.
    /// </summary>
    /// <param name="found">The places that have the version.</param>
    /// <param name="waitUntilIdle">Completes when no file operation runs and no dialog is open.</param>
    /// <param name="savePreferences">Writes the settings to disk before returning.</param>
    public static async Task<(bool Ok, string Message)> InstallAsync(IReadOnlyList<Release> found, Func<Task> waitUntilIdle, Action savePreferences, Action<string> onProgress)
    {
        string exePath = Process.GetCurrentProcess().MainModule.FileName, version = found[0].Version;
        string tempNew = exePath + ".new";
        bool installed = false;
        try
        {
            onProgress(T("Downloading v{0}…", version));
            File.Delete(tempNew);
            bool? taken = await Task.Run(() => Releases.Take(found, tempNew, CurrentVersion));
            if (taken != true) ProblemLog.Error("update", taken == null ? "signature" : "download", "", "", "", ("version", version));
            if (taken != true) return (false, T(taken == null ? "The downloaded file is not the one that the author published. Nothing was replaced." : "The new version cannot be downloaded now. Try again later."));

            // No new file operations from here on; let the running ones finish
            FileWorkGate.Close();
            await waitUntilIdle();

            // The new version reads the settings at start, so they must be on disk first
            savePreferences();

            // Swap the files and keep the old version until the new one reports that it works
            onProgress(T("Starting v{0}…", version));
            installed = await Task.Run(() => SwapAndStart(exePath, tempNew));
            if (!installed) ProblemLog.Error("update", "start", "", "", "", ("version", version));
            return installed ? (true, "") : (false, T("The new version did not start. The previous version has been restored."));
        }
        catch (Exception ex)
        {
            ProblemLog.Error("update", ex);
            return (false, ex.Message);
        }
        finally
        {
            if (!installed)
            {
                try { File.Delete(tempNew); } catch { }
                FileWorkGate.Open();
            }
        }
    }

    /// <summary>
    /// Called once the main window works: tells the old version it may exit, then removes its .bak copy.
    /// </summary>
    public static void ConfirmStarted()
    {
        string exePath = Process.GetCurrentProcess().MainModule?.FileName ?? "";
        if (string.IsNullOrEmpty(exePath)) return;

        string[] args = Environment.GetCommandLineArgs();
        int idx = Array.IndexOf(args, UpdatedFromArg);
        int oldPid = idx >= 0 && idx + 1 < args.Length && int.TryParse(args[idx + 1], out int pid) ? pid : 0;

        Task.Run(() =>
        {
            Process? old = null;
            if (oldPid != 0)
            {
                try { old = Process.GetProcessById(oldPid); } catch (ArgumentException) { }
                if (EventWaitHandle.TryOpenExisting(ReadyEventName(oldPid), out var ready))
                    using (ready) ready.Set();
            }

            try
            {
                using (old) old?.WaitForExit(30_000);
                string backup = exePath + ".bak";
                if (File.Exists(backup)) Retry(() => File.Delete(backup));
            }
            catch { } // still used by another open window; the next start removes it
        });
    }

    private static bool SwapAndStart(string exePath, string newPath)
    {
        string backup = exePath + ".bak";
        if (File.Exists(backup)) Retry(() => File.Delete(backup));

        Retry(() => File.Move(exePath, backup));
        bool started = false;
        try
        {
            Retry(() => File.Move(newPath, exePath));
            started = StartAndWaitUntilReady(exePath);
        }
        finally
        {
            if (!started)
            {
                try
                {
                    Retry(() => File.Delete(exePath));
                    Retry(() => File.Move(backup, exePath));
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { throw new IOException(T("The previous version could not be put back. It is here: {0}", backup), ex); }
            }
        }
        return started;
    }

    private static bool StartAndWaitUntilReady(string exePath)
    {
        int pid = Process.GetCurrentProcess().Id;
        using var ready = new EventWaitHandle(false, EventResetMode.ManualReset, ReadyEventName(pid));

        Process? started;
        try
        {
            started = Process.Start(new ProcessStartInfo(exePath, $"{UpdatedFromArg} {pid}")
            {
                UseShellExecute = false,
                WorkingDirectory = Path.GetDirectoryName(exePath)!
            });
        }
        catch (Win32Exception) { return false; } // not a runnable program, or blocked by Windows
        if (started == null) return false;

        using (started)
        {
            var clock = Stopwatch.StartNew();
            while (clock.Elapsed < StartTimeout)
            {
                if (ready.WaitOne(200)) return true;
                if (started.HasExited) return false;
            }
            try { started.Kill(); started.WaitForExit(5000); } catch { }
            return false;
        }
    }

    /// <summary>Antivirus and OneDrive hold fresh files for a moment, so file changes get about 5 seconds.</summary>
    private static void Retry(Action action)
    {
        for (int attempt = 1; ; attempt++)
        {
            try { action(); return; }
            catch (Exception ex) when (attempt < 20 && (ex is IOException or UnauthorizedAccessException))
            {
                Thread.Sleep(250);
            }
        }
    }
}
