using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using MarGibFiles.Phone;

namespace MarGibFiles.Websites;

/// <summary>A folder here and the one on a server that belongs to it, as the user has described them. It never changes; a change makes another one.</summary>
public sealed class Website : IEquatable<Website>
{
    public string Id { get; private set; } = Guid.NewGuid().ToString("N").Substring(0, 16);
    public string Name { get; private set; } = "";

    /// <summary>The folder on this computer.</summary>
    public string Here { get; private set; } = "";

    /// <summary>The beginning of all paths on the server, such as "sftp://jan@example.org".</summary>
    public string Server { get; private set; } = "";

    /// <summary>The folder on the server, which begins with a slash.</summary>
    public string There { get; private set; } = "/";

    /// <summary>Where visitors find it; empty when the user has not said it.</summary>
    public string Address { get; private set; } = "";
    public Skip Skip { get; private set; } = Skip.Usual;

    /// <summary>Every saved file goes to the server.</summary>
    public bool AtOnce { get; private set; }

    /// <summary>Both panels show the same folder of it.</summary>
    public bool Together { get; private set; } = true;

    /// <summary>The user has allowed to write straight into files where the server cannot replace them.</summary>
    public bool IsDirect { get; private set; }

    /// <summary>Kept in the list. Two folders that are only compared are a website too, but nobody sees it.</summary>
    public bool IsSaved { get; private set; }

    public static Website Of(string name, string here, string server, string there) => new() { Name = name, Here = Trim(here), Server = server, There = there.Length > 1 ? there.TrimEnd('/') is { Length: > 0 } t ? t : "/" : "/" };

    /// <summary>The same two folders have the same record the next time, also without being saved.</summary>
    public static Website Unsaved(string name, string here, string server, string there)
    {
        var site = Of(name, here, server, there);
        using var sha = SHA256.Create();
        site.Id = BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes($"{site.Server}\n{site.There}\n{site.Here.ToUpperInvariant()}")), 0, 8).Replace("-", "").ToLowerInvariant();
        return site;
    }

    private static string Trim(string folder) => folder.Length > 3 ? folder.TrimEnd('\\') : folder;

    public Website With(string? name = null, string? here = null, string? there = null, string? address = null, Skip? skip = null, bool? atOnce = null, bool? together = null, bool? isDirect = null, bool? isSaved = null)
    {
        var other = (Website)MemberwiseClone();
        (other.Name, other.Here, other.There) = (name ?? Name, Trim(here ?? Here), there == null ? There : there.Length > 1 ? there.TrimEnd('/') is { Length: > 0 } t ? t : "/" : "/");
        (other.Address, other.Skip, other.AtOnce, other.Together, other.IsDirect, other.IsSaved) = (address ?? Address, skip ?? Skip, atOnce ?? AtOnce, together ?? Together, isDirect ?? IsDirect, isSaved ?? IsSaved);
        return other;
    }

    // ── In a file ──

    public const string Kind = "website";

    public string Write() => JsonLine.Write(("kind", Kind), ("id", Id), ("name", Name), ("path", Here), ("server", Server), ("folder", There), ("address", Address), ("skip", string.Join("\n", Skip.Rules)), ("atOnce", AtOnce), ("together", Together), ("direct", IsDirect));

    public static Website? FromLine(string line) => JsonLine.Read(line) is { } fields ? Read(fields) : null;

    internal static Website? Read(Dictionary<string, object> fields)
    {
        string Word(string key) => fields.TryGetValue(key, out var value) && value is string word ? word : "";
        bool Is(string key) => fields.TryGetValue(key, out var value) && value is true;
        // The name of a folder is made of the number, so nothing else may stand there
        if (Word("kind") != Kind || Word("id") is not { Length: 16 } id || !id.All(Uri.IsHexDigit) || Word("path").Length < 3 || Word("server").IndexOf("://", StringComparison.Ordinal) < 3 || !Word("folder").StartsWith("/", StringComparison.Ordinal)) return null;
        return new Website { Id = id, IsSaved = true }.With(Word("name"), Word("path"), Word("folder"), Word("address"), fields.ContainsKey("skip") ? new Skip(Word("skip").Split('\n')) : null, Is("atOnce"), Is("together"), Is("direct")).At(Word("server"));
    }

    private Website At(string server) { Server = server; return this; }

    public bool Equals(Website? other) => other != null && other.IsSaved == IsSaved && other.Write() == Write();
    public override bool Equals(object? obj) => Equals(obj as Website);
    public override int GetHashCode() => Id.GetHashCode();

    /// <summary>Neither another server nor another folder.</summary>
    public bool IsSamePlace(Website other) => other.Server == Server && other.There == There && other.Here.Equals(Here, StringComparison.OrdinalIgnoreCase);

    // ── Places in it ──

    /// <summary>The place inside of the folder here, with slashes; null when the path leads somewhere else.</summary>
    public string? InsideHere(string path)
    {
        path = Trim(path);
        if (path.Equals(Here, StringComparison.OrdinalIgnoreCase)) return "";
        string start = Here.TrimEnd('\\') + "\\";
        return path.StartsWith(start, StringComparison.OrdinalIgnoreCase) ? path.Substring(start.Length).Replace('\\', '/') : null;
    }

    /// <param name="address">A whole path of a server, such as "sftp://jan@example.org/www".</param>
    public string? InsideThere(string address)
    {
        if (!address.StartsWith(Server, StringComparison.Ordinal) || address.Length > Server.Length && address[Server.Length] != '/') return null;
        string path = address.Substring(Server.Length).TrimEnd('/');
        if (path == There.TrimEnd('/')) return "";
        string start = There.TrimEnd('/') + "/";
        return path.StartsWith(start, StringComparison.Ordinal) ? path.Substring(start.Length) : null;
    }

    public string PathHere(string inside) => inside.Length == 0 ? Here : Path.Combine(Here, inside.Replace('/', '\\'));
    public string PathThere(string inside) => inside.Length == 0 ? There : There.TrimEnd('/') + "/" + inside;

    /// <summary>The page of a file in the browser, and null when the address is not known.</summary>
    public string? PageOf(string inside)
    {
        if (Address.Length == 0) return null;
        string name = WebNames.NameOf(inside), end = name.LastIndexOf('.') is >= 0 and var dot ? name.Substring(dot).ToLowerInvariant() : "";
        bool isPage = end is ".html" or ".htm" or ".php" or ".xhtml";
        // What is no page itself leads to the beginning
        string path = !isPage ? "" : name.StartsWith("index.", StringComparison.OrdinalIgnoreCase) ? WebNames.FolderOf(inside) is { Length: > 0 } folder ? folder + "/" : "" : inside;
        return Address.TrimEnd('/') + "/" + string.Join("/", path.Split('/').Select(Uri.EscapeDataString));
    }

    /// <summary>What a browser opens as a page, from what was typed; null for everything else.</summary>
    public static string? AddressIn(string text)
    {
        text = text.Trim();
        if (text.Length == 0) return null;
        if (text.IndexOf("://", StringComparison.Ordinal) < 0) text = "https://" + text;
        return Uri.TryCreate(text, UriKind.Absolute, out var address) && address.Scheme is "http" or "https" && address.Host.Length > 0 && text.IndexOf(' ') < 0 ? text : null;
    }
}
