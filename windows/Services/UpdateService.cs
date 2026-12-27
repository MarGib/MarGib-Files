using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;

namespace MarGibFiles.Services;

/// <summary>
/// Hardened, zero-dependency GitHub self-updater for MarGib Files (Windows).
/// Queries /releases?per_page=30, skips drafts/prereleases, requires an attached
/// MarGibFiles.exe asset, picks the highest version above CurrentVersion,
/// strictly verifies SHA-256 against GitHub's digest field, blocks new file
/// operations and waits for the running ones, then swaps the .exe in place.
/// Windows allows renaming a running .exe, so no helper script is needed: the old
/// version starts the new one, waits until its window works, and only then exits.
/// The new version deletes the .bak copy. If it does not start, the old one returns.
/// </summary>
public static class UpdateService
{
    public const string CurrentVersion = "3.2.0";
    private const string ReleasesListApi = "https://api.github.com/repos/MarGib/MarGib-Files/releases?per_page=30";
    private const string AssetFileName = "MarGibFiles.exe";

    // Contract between versions: every future version must accept this argument and report back.
    private const string UpdatedFromArg = "--updated-from";
    private static readonly TimeSpan StartTimeout = TimeSpan.FromSeconds(60);
    private static string ReadyEventName(int oldPid) => $@"Local\MarGibFiles.Update.{oldPid}";

    public sealed class UpdateInfo
    {
        public bool Available { get; set; }
        public string LatestVersion { get; set; } = CurrentVersion;
        public string DownloadUrl { get; set; } = "";
        public string ExpectedSha256 { get; set; } = "";
        public string ReleaseUrl { get; set; } = "https://github.com/MarGib/MarGib-Files/releases";
        public string? Error { get; set; }
    }

    public static Task<UpdateInfo> CheckForUpdateAsync()
    {
        return Task.Run(() =>
        {
            var best = new UpdateInfo();
            try
            {
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                var req = (HttpWebRequest)WebRequest.Create(ReleasesListApi);
                req.Method = "GET";
                req.UserAgent = $"MarGibFiles/{CurrentVersion}";
                req.Accept = "application/vnd.github+json";
                req.Timeout = 8000;
                req.ReadWriteTimeout = 8000;

                using var resp = (HttpWebResponse)req.GetResponse();
                using var reader = new StreamReader(resp.GetResponseStream()!);
                string json = reader.ReadToEnd();

                foreach (string relObj in SplitTopLevelJsonObjects(json))
                {
                    if (ReadJsonBool(relObj, "draft")) continue;
                    if (ReadJsonBool(relObj, "prerelease")) continue;

                    string tag = ReadJsonString(relObj, "tag_name");
                    if (string.IsNullOrWhiteSpace(tag)) continue;
                    string cleanVer = tag.Trim().TrimStart('v', 'V');

                    // Must contain an attached MarGibFiles.exe asset (no raw/main fallback!)
                    var assetsMatch = Regex.Match(relObj, "\"assets\"\\s*:\\s*\\[(.*)\\]", RegexOptions.Singleline);
                    if (!assetsMatch.Success) continue;

                    string? exeUrl = null;
                    string? exeSha256 = null;
                    foreach (string assetObj in SplitTopLevelJsonObjects("[" + assetsMatch.Groups[1].Value + "]"))
                    {
                        string name = ReadJsonString(assetObj, "name");
                        if (!string.Equals(name, AssetFileName, StringComparison.OrdinalIgnoreCase)) continue;
                        string url = ReadJsonString(assetObj, "browser_download_url");
                        string digest = ReadJsonString(assetObj, "digest");
                        if (!string.IsNullOrWhiteSpace(url))
                        {
                            exeUrl = url;
                            if (digest.StartsWith("sha256:", StringComparison.OrdinalIgnoreCase))
                                exeSha256 = digest.Substring(7).Trim();
                            break;
                        }
                    }

                    if (string.IsNullOrEmpty(exeUrl)) continue;

                    if (CompareVersions(cleanVer, best.LatestVersion) > 0)
                    {
                        best.LatestVersion = cleanVer;
                        best.DownloadUrl = exeUrl!;
                        best.ExpectedSha256 = exeSha256 ?? "";
                        string htmlUrl = ReadJsonString(relObj, "html_url");
                        if (!string.IsNullOrEmpty(htmlUrl)) best.ReleaseUrl = htmlUrl;
                        best.Available = CompareVersions(cleanVer, CurrentVersion) > 0;
                    }
                }
            }
            catch (WebException ex)
            {
                best.Error = ex.Message;
            }
            catch (Exception ex)
            {
                best.Error = ex.Message;
            }
            return best;
        });
    }

    /// <summary>
    /// Downloads and verifies the new version, then replaces the running one.
    /// Returns Ok when the new version is running and this process should exit.
    /// </summary>
    /// <param name="waitUntilIdle">Completes when no file operation runs and no dialog is open.</param>
    /// <param name="savePreferences">Writes the settings to disk before returning.</param>
    public static async Task<(bool Ok, string Message)> DownloadAndApplyAsync(
        UpdateInfo info,
        Func<Task> waitUntilIdle,
        Action savePreferences,
        Action<string>? onProgress = null)
    {
        if (string.IsNullOrWhiteSpace(info.DownloadUrl))
            return (false, "No MarGibFiles.exe release asset URL available.");

        if (string.IsNullOrWhiteSpace(info.ExpectedSha256))
            return (false, "Release asset is missing a SHA-256 digest on GitHub. Update aborted for safety.");

        string exePath = Process.GetCurrentProcess().MainModule?.FileName ?? "";
        if (string.IsNullOrEmpty(exePath) || !File.Exists(exePath))
            return (false, "Cannot determine running executable path.");

        string tempNew = exePath + ".new";
        bool installed = false;
        try
        {
            onProgress?.Invoke(UiStrings.Pick(
                $"Downloading v{info.LatestVersion}…",
                $"Pobieranie v{info.LatestVersion}…",
                $"Lade v{info.LatestVersion} herunter…",
                $"Téléchargement v{info.LatestVersion}…",
                $"Download v{info.LatestVersion}…",
                $"Descargando v{info.LatestVersion}…",
                $"Downloaden v{info.LatestVersion}…",
                $"A transferir v{info.LatestVersion}…",
                $"Stahování v{info.LatestVersion}…",
                $"Завантаження v{info.LatestVersion}…"));

            await Task.Run(() =>
            {
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                var req = (HttpWebRequest)WebRequest.Create(info.DownloadUrl);
                req.Method = "GET";
                req.UserAgent = $"MarGibFiles/{CurrentVersion}";
                req.AllowAutoRedirect = true;
                req.Timeout = 30000;
                req.ReadWriteTimeout = 30000;

                using var resp = (HttpWebResponse)req.GetResponse();
                using var inS = resp.GetResponseStream()!;
                using var outS = new FileStream(tempNew, FileMode.Create, FileAccess.Write, FileShare.None);
                inS.CopyTo(outS);
            });

            // 1. Basic PE check ("MZ" + sensible size)
            var fi = new FileInfo(tempNew);
            if (!fi.Exists || fi.Length < 100_000)
                throw new InvalidDataException("Downloaded file is too small.");

            using (var fs = File.OpenRead(tempNew))
            {
                int b0 = fs.ReadByte(), b1 = fs.ReadByte();
                if (b0 != 'M' || b1 != 'Z')
                    throw new InvalidDataException("Downloaded file is not a valid Windows executable.");
            }

            // 2. Strict SHA-256 verification against GitHub digest field
            string actualSha256 = ComputeSha256Hex(tempNew);
            if (!string.Equals(actualSha256, info.ExpectedSha256, StringComparison.OrdinalIgnoreCase))
            {
                return (false, $"SHA-256 mismatch!\nExpected: {info.ExpectedSha256}\nActual:   {actualSha256}\n\nNothing was replaced.");
            }

            // 3. No new file operations from here on; let the running ones finish
            FileWorkGate.Close();
            await waitUntilIdle();

            // 4. The new version reads the settings at start, so they must be on disk first
            savePreferences();

            // 5. Swap the files and keep the old version until the new one reports that it works
            onProgress?.Invoke(UiStrings.Pick(
                $"Starting v{info.LatestVersion}…",
                $"Uruchamianie v{info.LatestVersion}…",
                $"Starte v{info.LatestVersion}…",
                $"Démarrage de v{info.LatestVersion}…",
                $"Avvio di v{info.LatestVersion}…",
                $"Iniciando v{info.LatestVersion}…",
                $"v{info.LatestVersion} starten…",
                $"A iniciar v{info.LatestVersion}…",
                $"Spouštění v{info.LatestVersion}…",
                $"Запуск v{info.LatestVersion}…"));
            installed = await Task.Run(() => SwapAndStart(exePath, tempNew));
            return installed ? (true, "") : (false, UiStrings.Pick(
                "The new version did not start. The previous version has been restored.",
                "Nowa wersja nie uruchomiła się. Przywrócono poprzednią.",
                "Die neue Version ist nicht gestartet. Die vorherige wurde wiederhergestellt.",
                "La nouvelle version n’a pas démarré. La précédente a été rétablie.",
                "La nuova versione non si è avviata. È stata ripristinata la precedente.",
                "La nueva versión no se inició. Se ha restaurado la anterior.",
                "De nieuwe versie is niet gestart. De vorige is hersteld.",
                "A nova versão não arrancou. A anterior foi reposta.",
                "Nová verze se nespustila. Byla obnovena předchozí.",
                "Нова версія не запустилася. Відновлено попередню."));
        }
        catch (Exception ex)
        {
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
                Retry(() => File.Delete(exePath));
                Retry(() => File.Move(backup, exePath));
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

    private static string ComputeSha256Hex(string path)
    {
        using var sha = SHA256.Create();
        using var fs = File.OpenRead(path);
        byte[] hash = sha.ComputeHash(fs);
        return BitConverter.ToString(hash).Replace("-", "").ToLowerInvariant();
    }

    private static List<string> SplitTopLevelJsonObjects(string jsonArray)
    {
        var result = new List<string>();
        bool inString = false;
        bool escaped = false;
        int depth = 0;
        int objStart = -1;

        for (int i = 0; i < jsonArray.Length; i++)
        {
            char c = jsonArray[i];
            if (escaped) { escaped = false; continue; }
            if (c == '\\' && inString) { escaped = true; continue; }
            if (c == '"') { inString = !inString; continue; }
            if (inString) continue;

            if (c == '{')
            {
                if (depth == 0) objStart = i;
                depth++;
            }
            else if (c == '}')
            {
                depth--;
                if (depth == 0 && objStart >= 0)
                {
                    result.Add(jsonArray.Substring(objStart, i - objStart + 1));
                    objStart = -1;
                }
            }
        }
        return result;
    }

    private static string ReadJsonString(string obj, string key)
    {
        var m = Regex.Match(obj, $"\"{Regex.Escape(key)}\"\\s*:\\s*\"((?:\\\\.|[^\"])*)\"");
        if (!m.Success) return "";
        return m.Groups[1].Value.Replace("\\/", "/").Replace("\\\"", "\"").Replace("\\\\", "\\");
    }

    private static bool ReadJsonBool(string obj, string key)
    {
        var m = Regex.Match(obj, $"\"{Regex.Escape(key)}\"\\s*:\\s*(true|false)", RegexOptions.IgnoreCase);
        return m.Success && m.Groups[1].Value.Equals("true", StringComparison.OrdinalIgnoreCase);
    }

    private static int CompareVersions(string a, string b)
    {
        if (Version.TryParse(NormalizeVer(a), out var va) && Version.TryParse(NormalizeVer(b), out var vb))
            return va.CompareTo(vb);
        return string.Compare(a, b, StringComparison.OrdinalIgnoreCase);
    }

    private static string NormalizeVer(string v)
    {
        var m = Regex.Match(v ?? "", @"^\d+(\.\d+){0,3}");
        if (!m.Success) return "0.0.0";
        string[] parts = m.Value.Split('.');
        int p0 = parts.Length > 0 ? int.Parse(parts[0]) : 0;
        int p1 = parts.Length > 1 ? int.Parse(parts[1]) : 0;
        int p2 = parts.Length > 2 ? int.Parse(parts[2]) : 0;
        int p3 = parts.Length > 3 ? int.Parse(parts[3]) : 0;
        return $"{p0}.{p1}.{p2}.{p3}";
    }
}
