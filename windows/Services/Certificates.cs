using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>A server showed a certificate that Windows cannot verify and that nobody has accepted yet.</summary>
public sealed class UnknownCertificateException : IOException
{
    public UnknownCertificateException(string server, X509Certificate2 certificate, string fingerprint, bool hasChanged)
        : base(T("The certificate of {0} is not trusted.", server))
    {
        Server = server;
        Subject = certificate.GetNameInfo(X509NameType.SimpleName, false);
        Expires = certificate.NotAfter;
        Fingerprint = fingerprint;
        HasChanged = hasChanged;
    }

    public string Server { get; }
    public string Subject { get; }
    public DateTime Expires { get; }
    public string Fingerprint { get; }

    /// <summary>Another certificate of this server was accepted before.</summary>
    public bool HasChanged { get; }
}

/// <summary>
/// Certificates of FTPS servers. One that Windows can verify is accepted at once. Any other ends the
/// connection until the user accepts its fingerprint, and then only that one and only for that server.
/// </summary>
public static class Certificates
{
    private static string FilePath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "MarGibFiles", "certificates.ini");

    private static readonly object Lock = new();
    private static readonly Dictionary<string, UnknownCertificateException> Refused = new(StringComparer.OrdinalIgnoreCase);
    private static Dictionary<string, string>? _trusted;

    /// <summary>.NET has one check for the whole program, so everything other than FTPS keeps the usual rule.</summary>
    public static void Watch() => ServicePointManager.ServerCertificateValidationCallback = Check;

    private static bool Check(object sender, X509Certificate? certificate, X509Chain? chain, SslPolicyErrors errors)
    {
        if (errors == SslPolicyErrors.None) return true;
        return sender is FtpWebRequest request && IsAccepted(request.RequestUri.Host, request.RequestUri.Port, certificate, errors);
    }

    internal static bool IsAccepted(string host, int port, X509Certificate? certificate, SslPolicyErrors errors)
    {
        if (errors == SslPolicyErrors.None) return true;
        if (certificate == null) return false;
        string server = $"{host}:{port}", fingerprint = FingerprintOf(certificate);
        lock (Lock)
        {
            string? known = Trusted.TryGetValue(server, out var f) ? f : null;
            if (known == fingerprint) return true;
            using var details = new X509Certificate2(certificate);
            Refused[server] = new UnknownCertificateException(server, details, fingerprint, known != null);
            return false;
        }
    }

    /// <summary>Why the last connection with this server was refused, if a certificate was the reason.</summary>
    internal static UnknownCertificateException? TakeRefused(string host, int port)
    {
        lock (Lock)
        {
            string server = $"{host}:{port}";
            if (Refused.TryGetValue(server, out var refused)) Refused.Remove(server);
            return refused;
        }
    }

    public static void Trust(UnknownCertificateException certificate)
    {
        lock (Lock)
        {
            Trusted[certificate.Server] = certificate.Fingerprint;
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
                File.WriteAllLines(FilePath, Trusted.Select(x => $"{x.Key}={x.Value}"), Encoding.UTF8);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } // it is asked again after a restart
        }
    }

    private static Dictionary<string, string> Trusted
    {
        get
        {
            if (_trusted != null) return _trusted;
            _trusted = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                if (File.Exists(FilePath))
                    foreach (string line in File.ReadAllLines(FilePath, Encoding.UTF8))
                        if (line.IndexOf('=') is var at && at > 0) _trusted[line.Substring(0, at)] = line.Substring(at + 1).Trim();
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            return _trusted;
        }
    }

    private static string FingerprintOf(X509Certificate certificate)
    {
        using var sha = SHA256.Create();
        return BitConverter.ToString(sha.ComputeHash(certificate.GetRawCertData())).Replace('-', ':');
    }
}
