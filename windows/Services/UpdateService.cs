using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows;

namespace MarGibFiles.Services;

/// <summary>
/// Lightweight, zero-dependency GitHub self-updater for MarGib Files (Windows).
/// Checks the latest GitHub release in the background without blocking startup,
/// verifies downloaded .exe integrity (MZ PE header + minimum size), swaps in place
/// via a detached helper script, and restarts while preserving all user settings.
/// </summary>
public static class UpdateService
{
    public const string CurrentVersion = "3.0.5";
    private const string LatestReleaseApi = "https://api.github.com/repos/MarGib/MarGib-Files/releases/latest";
    private const string DirectExeFallback = "https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles.exe";

    public sealed class UpdateInfo
    {
        public bool Available { get; set; }
        public string LatestVersion { get; set; } = CurrentVersion;
        public string DownloadUrl { get; set; } = DirectExeFallback;
        public string ReleaseUrl { get; set; } = "https://github.com/MarGib/MarGib-Files/releases/latest";
        public string? Error { get; set; }
    }

    public static Task<UpdateInfo> CheckForUpdateAsync()
    {
        return Task.Run(() =>
        {
            var result = new UpdateInfo();
            try
            {
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                var req = (HttpWebRequest)WebRequest.Create(LatestReleaseApi);
                req.Method = "GET";
                req.UserAgent = $"MarGibFiles/{CurrentVersion}";
                req.Timeout = 6000;
                req.ReadWriteTimeout = 6000;

                using var resp = (HttpWebResponse)req.GetResponse();
                using var reader = new StreamReader(resp.GetResponseStream()!);
                string json = reader.ReadToEnd();

                var tagMatch = Regex.Match(json, "\"tag_name\"\\s*:\\s*\"([^\"]+)\"");
                if (!tagMatch.Success) return result;

                string rawTag = tagMatch.Groups[1].Value.Trim();
                string cleanTag = rawTag.TrimStart('v', 'V');
                result.LatestVersion = cleanTag;

                var htmlMatch = Regex.Match(json, "\"html_url\"\\s*:\\s*\"(https://github\\.com/MarGib/MarGib-Files/releases/tag/[^\"]+)\"");
                if (htmlMatch.Success) result.ReleaseUrl = htmlMatch.Groups[1].Value;

                var assetMatch = Regex.Match(json, "\"browser_download_url\"\\s*:\\s*\"([^\"]*MarGibFiles\\.exe[^\"]*)\"", RegexOptions.IgnoreCase);
                result.DownloadUrl = assetMatch.Success ? assetMatch.Groups[1].Value : DirectExeFallback;

                if (CompareVersions(cleanTag, CurrentVersion) > 0)
                    result.Available = true;
            }
            catch (WebException ex)
            {
                // 404 simply means no GitHub Release tag has been published yet — treat as up-to-date.
                if (ex.Response is HttpWebResponse h && h.StatusCode == HttpStatusCode.NotFound)
                    return result;
                result.Error = ex.Message;
            }
            catch (Exception ex)
            {
                result.Error = ex.Message;
            }
            return result;
        });
    }

    public static async Task<(bool Ok, string Message)> DownloadAndApplyAsync(
        UpdateInfo info,
        Action savePreferences,
        Action<string>? onProgress = null)
    {
        string exePath = Process.GetCurrentProcess().MainModule?.FileName ?? "";
        if (string.IsNullOrEmpty(exePath) || !File.Exists(exePath))
            return (false, "Cannot determine running executable path.");

        string tempNew = exePath + ".new";
        try
        {
            onProgress?.Invoke(UiStrings.Pick(
                $"Downloading v{info.LatestVersion}…",
                $"Pobieranie v{info.LatestVersion}…",
                $"Lade v{info.LatestVersion} herunter…",
                $"Téléchargement v{info.LatestVersion}…",
                $"Download v{info.LatestVersion}…",
                $"Descargando v{info.LatestVersion}…"));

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

            // Verify PE header ("MZ") and sensible file size (> 100 KB) before replacing!
            var fi = new FileInfo(tempNew);
            if (!fi.Exists || fi.Length < 100_000)
                throw new InvalidDataException("Downloaded file is too small.");

            using (var fs = File.OpenRead(tempNew))
            {
                int b0 = fs.ReadByte(), b1 = fs.ReadByte();
                if (b0 != 'M' || b1 != 'Z')
                    throw new InvalidDataException("Downloaded file is not a valid Windows executable.");
            }

            // Persist user settings before restart
            savePreferences();

            // Write detached batch helper to wait for exit, swap .exe atomically, relaunch & self-delete.
            int pid = Process.GetCurrentProcess().Id;
            string batPath = Path.Combine(Path.GetTempPath(), $"margib_update_{pid}.cmd");
            string script =
                "@echo off\r\n" +
                ":wait\r\n" +
                $"tasklist /FI \"PID eq {pid}\" 2>NUL | find /I \"{pid}\" >NUL\r\n" +
                "if not errorlevel 1 (\r\n" +
                "  timeout /t 1 /nobreak >NUL\r\n" +
                "  goto wait\r\n" +
                ")\r\n" +
                $"move /Y \"{tempNew}\" \"{exePath}\" >NUL\r\n" +
                $"start \"\" \"{exePath}\"\r\n" +
                $"del \"%~f0\" >NUL 2>&1\r\n";

            File.WriteAllText(batPath, script, System.Text.Encoding.Default);

            Process.Start(new ProcessStartInfo
            {
                FileName = "cmd.exe",
                Arguments = $"/C \"{batPath}\"",
                WindowStyle = ProcessWindowStyle.Hidden,
                CreateNoWindow = true,
                UseShellExecute = false
            });

            System.Windows.Application.Current.Shutdown();
            return (true, "Updating...");
        }
        catch (Exception ex)
        {
            try { if (File.Exists(tempNew)) File.Delete(tempNew); } catch { }
            return (false, ex.Message);
        }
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
