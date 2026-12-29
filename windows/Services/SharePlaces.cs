using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>What sharing remembers.</summary>
internal static class ShareOptions
{
    public static bool IsSmall = true;

    /// <summary>The last place that is not among those seen at once.</summary>
    public static string LastPlace = "";

    /// <summary>What opens for a message: "gmail", "outlook", an address, "program", or nothing yet.</summary>
    public static string Mail = "";
}

internal enum PlaceGroup { Messenger, Public, Notes, Own }

internal sealed class SharePlace
{
    public readonly string Id, Name;
    public readonly PlaceGroup Group;
    private readonly string _program;

    /// <summary>The address of the page, or the path of a program that the user chose.</summary>
    public readonly string Page;

    /// <param name="program">The address that the program of this place has registered, such as "whatsapp:".</param>
    public SharePlace(string id, string name, PlaceGroup group, string program, string page) => (Id, Name, Group, _program, Page) = (id, name, group, program, page);

    public string Title => Id == "photos" ? T("Google Photos") : Name;
    public string Symbol => Group switch { PlaceGroup.Messenger => "chat", PlaceGroup.Notes => "notes", _ => "web" };

    private bool HasProgram => _program.Length > 0 && SystemShare.Opens(_program.TrimEnd(':'));
    public bool IsPage => !HasProgram && Page.StartsWith("https://", StringComparison.Ordinal);
    public bool CanOpen => Page.Length > 0 || HasProgram;
    public string Address => HasProgram ? _program : Page;
    public string Word => !CanOpen ? T("not installed") : IsPage ? T("page|web") : T("program");
}

/// <summary>Where pictures can be taken to: messengers and pages. The program only opens them, it never signs in or sends.</summary>
internal sealed class SharePlaces
{
    /// <summary>So many are shown at once.</summary>
    public const int Most = 6;

    private static string FilePath => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "places.ini");

    private static readonly SharePlace[] Known =
    {
        new("messenger", "Messenger", PlaceGroup.Messenger, "", "https://www.facebook.com/messages"),
        new("whatsapp", "WhatsApp", PlaceGroup.Messenger, "whatsapp:", "https://web.whatsapp.com/"),
        new("telegram", "Telegram", PlaceGroup.Messenger, "tg:", "https://web.telegram.org/"),
        new("discord", "Discord", PlaceGroup.Messenger, "discord:", "https://discord.com/app"),
        new("signal", "Signal", PlaceGroup.Messenger, "sgnl:", ""),
        new("viber", "Viber", PlaceGroup.Messenger, "viber:", ""),
        new("teams", "Teams", PlaceGroup.Messenger, "msteams:", "https://teams.microsoft.com/"),
        new("facebook", "Facebook", PlaceGroup.Public, "", "https://www.facebook.com/"),
        new("instagram", "Instagram", PlaceGroup.Public, "", "https://www.instagram.com/"),
        new("x", "X", PlaceGroup.Public, "", "https://x.com/compose/post"),
        new("linkedin", "LinkedIn", PlaceGroup.Public, "", "https://www.linkedin.com/feed/"),
        new("tiktok", "TikTok", PlaceGroup.Public, "", "https://www.tiktok.com/upload"),
        new("pinterest", "Pinterest", PlaceGroup.Public, "", "https://www.pinterest.com/pin-creation-tool/"),
        new("threads", "Threads", PlaceGroup.Public, "", "https://www.threads.com/"),
        new("keep", "Google Keep", PlaceGroup.Notes, "", "https://keep.google.com/"),
        new("photos", "Google Photos", PlaceGroup.Notes, "", "https://photos.google.com/")
    };

    public List<SharePlace> All { get; } = Known.ToList();

    /// <summary>Those that the user wants to see at once, in this order.</summary>
    public List<string> Chosen { get; } = new();

    public static SharePlaces Load()
    {
        try { return Read(File.Exists(FilePath) ? File.ReadAllLines(FilePath) : Array.Empty<string>()); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return Read(Array.Empty<string>()); }
    }

    /// <summary>"+", name and address for a place of the user, "*" and the id for one that is chosen.</summary>
    public static SharePlaces Read(IReadOnlyCollection<string> lines)
    {
        var places = new SharePlaces();
        foreach (var parts in lines.Select(l => l.Split('\t')))
        {
            if (parts.Length == 3 && parts[0] == "+") places.Add(parts[1], parts[2]);
            else if (parts.Length == 2 && parts[0] == "*" && places.Chosen.Count < Most && places.Find(parts[1]) != null && !places.Chosen.Contains(parts[1])) places.Chosen.Add(parts[1]);
        }
        if (lines.Count == 0) places.Chosen.AddRange(new[] { "messenger", "whatsapp", "facebook", "instagram", "x", "keep" });
        return places;
    }

    /// <summary>The first line is there so that a file without any chosen place is not empty.</summary>
    public List<string> Lines() => new[] { "places" }.Concat(All.Where(p => p.Group == PlaceGroup.Own).Select(p => $"+\t{p.Name}\t{p.Page}")).Concat(Chosen.Select(id => $"*\t{id}")).ToList();

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            File.WriteAllLines(FilePath, Lines());
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    public SharePlace? Find(string id) => All.Find(p => p.Id == id);

    public static bool IsPage(string address) =>
        address.StartsWith("https://", StringComparison.Ordinal) && !address.Any(c => char.IsControl(c) || c == ' ') && Uri.TryCreate(address, UriKind.Absolute, out var uri) && uri.Host.Length > 0;

    /// <summary>Only a page with a safe address, or a program on this computer. False when it is neither.</summary>
    public bool Add(string name, string address)
    {
        (name, address) = (name.Trim(), address.Trim().Trim('"'));
        bool isProgram = address.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) && address.IndexOfAny(Path.GetInvalidPathChars()) < 0 && Path.GetPathRoot(address)?.Length == 3;
        if (name.Length == 0 || name.Any(char.IsControl) || !isProgram && !IsPage(address)) return false;
        if (Find(address) == null) All.Add(new SharePlace(address, name, PlaceGroup.Own, "", address));
        return true;
    }

    public void Remove(string id)
    {
        All.RemoveAll(p => p.Id == id && p.Group == PlaceGroup.Own);
        Chosen.Remove(id);
    }

    /// <summary>Adds it to the chosen ones or takes it away. False when there are six already.</summary>
    public bool Toggle(string id)
    {
        if (Chosen.Remove(id)) return true;
        if (Chosen.Count >= Most) return false;
        Chosen.Add(id);
        return true;
    }

    /// <summary>Puts a chosen place where another one stands.</summary>
    public void Put(string id, int at)
    {
        if (Chosen.Remove(id)) Chosen.Insert(Math.Max(0, Math.Min(at, Chosen.Count)), id);
    }
}
