using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using MarGibFiles.Models;

namespace MarGibFiles.Services;

/// <summary>The list of servers that the user has saved. Passwords are not in it.</summary>
public static class SavedServers
{
    private static string SitesPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "MarGibFiles", "sites.ini");

    public static List<RemoteSite> Load()
    {
        var list = new List<RemoteSite>();
        try
        {
            if (!File.Exists(SitesPath)) return list;
            foreach (string raw in File.ReadAllLines(SitesPath, Encoding.UTF8))
            {
                var p = raw.Split('|');
                if (p.Length < 5 || p[2].Trim().Length == 0) continue;
                list.Add(new RemoteSite
                {
                    Name = p[0], Protocol = p[1], Host = p[2],
                    Port = int.TryParse(p[3], out int port) ? port : 21,
                    Username = p[4],
                    RemotePath = p.Length > 5 && (p[5].Length > 0 || p[1] == "SFTP") ? p[5] : "/",
                    PassiveMode = p.Length <= 6 || p[6] != "0"
                });
            }
        }
        catch (IOException) { }
        return list;
    }

    public static void Save(List<RemoteSite> sites)
    {
        static string Clean(string s) => s.Replace("|", "/").Replace("\r", "").Replace("\n", "");
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(SitesPath)!);
            File.WriteAllLines(SitesPath, sites.Select(s => string.Join("|", Clean(s.Name), s.Protocol, Clean(s.Host), s.Port, Clean(s.Username), Clean(s.RemotePath), s.PassiveMode ? "1" : "0")), Encoding.UTF8);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }
}
