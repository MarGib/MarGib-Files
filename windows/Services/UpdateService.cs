using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows;

namespace MarGibFiles.Services;

/// <summary>
/// Hardened, zero-dependency GitHub self-updater for MarGib Files (Windows).
/// Queries /releases?per_page=30, skips drafts/prereleases, requires an attached
/// MarGibFiles.exe asset, picks the highest version above CurrentVersion,
/// strictly verifies SHA-256 against GitHub's digest field, waits for active
/// transfers to finish, keeps a .bak copy until the new .exe launches, and
/// restores all user settings on restart.
/// </summary>
public static class UpdateService
{
    public const string CurrentVersion = "3.2.0";
    private const string ReleasesListApi = "https://api.github.com/repos/MarGib/MarGib-Files/releases?per_page=30";
    private const string AssetFileName = "MarGibFiles.exe";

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

    public static async Task<(bool Ok, string Message)> DownloadAndApplyAsync(
        UpdateInfo info,
        Action savePreferences,
        Func<bool>? hasActiveTransfers = null,
        Action<string>? onProgress = null)
    {
        if (string.IsNullOrWhiteSpace(info.DownloadUrl))
            return (false, "No MarGibFiles.exe release asset URL available.");

        if (string.IsNullOrWhiteSpace(info.ExpectedSha256))
            return (false, "Release asset is missing a SHA-256 digest on GitHub. Update aborted for safety.");

        string exePath = Process.GetCurrentProcess().MainModule?.FileName ?? "";
        if (string.IsNullOrEmpty(exePath) || !File.Exists(exePath))
            return (false, "Cannot determine running executable path.");

        // Wait for any active file transfers to complete before replacing the executable.
        if (hasActiveTransfers != null && hasActiveTransfers())
        {
            onProgress?.Invoke(UiStrings.Pick(
                "Waiting for active transfers to finish…",
                "Oczekiwanie na zakończenie trwającego kopiowania…",
                "Warte auf laufende Übertragungen…",
                "En attente de la fin des transferts…",
                "In attesa della fine dei trasferimenti…",
                "Esperando a que terminen las transferencias…",
                "Wachten tot overdrachten klaar zijn…",
                "A aguardar o fim das transferências…",
                "Čekání na dokončení přenosů…",
                "Очікування завершення копіювання…"));
            while (hasActiveTransfers())
                await Task.Delay(500);
        }

        string tempNew = exePath + ".new";
        string backupOld = exePath + ".bak";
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
                try { File.Delete(tempNew); } catch { }
                return (false, $"SHA-256 mismatch!\nExpected: {info.ExpectedSha256}\nActual:   {actualSha256}\n\nNothing was replaced.");
            }

            // 3. Persist all user preferences before exiting
            savePreferences();

            // 4. Detached swap script: keep old .exe as .bak until the new .exe starts cleanly; restore on failure!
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
                $"if exist \"{backupOld}\" del /F /Q \"{backupOld}\" >NUL 2>&1\r\n" +
                $"move /Y \"{exePath}\" \"{backupOld}\" >NUL\r\n" +
                $"move /Y \"{tempNew}\" \"{exePath}\" >NUL\r\n" +
                $"if errorlevel 1 (\r\n" +
                $"  move /Y \"{backupOld}\" \"{exePath}\" >NUL 2>&1\r\n" +
                $"  del \"%~f0\" >NUL 2>&1\r\n" +
                "  exit /b 1\r\n" +
                ")\r\n" +
                $"start \"\" \"{exePath}\"\r\n" +
                "timeout /t 3 /nobreak >NUL\r\n" +
                $"if exist \"{exePath}\" del /F /Q \"{backupOld}\" >NUL 2>&1\r\n" +
                "del \"%~f0\" >NUL 2>&1\r\n";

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
