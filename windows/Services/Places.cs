using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using MarGibFiles.Models;

namespace MarGibFiles.Services;

/// <summary>What somebody may want to do in a place.</summary>
public enum PlaceAction { Write, Rename, Delete, NewFolder, Edit, SearchText }

/// <summary>
/// Something that a panel shows and that is not a folder of a disk: a phone, a server or a folder of the
/// past, later the inside of an archive. Panels, copying and the preview ask the place what it can do, and never what kind of place it is. The text of a
/// path tells the place, so tabs, history and bookmarks work as with folders.
/// </summary>
public interface IPlace
{
    // ── What it is ──

    string Title { get; }

    /// <summary>A short word beside the path, such as the way of the connection.</summary>
    string Badge { get; }

    /// <summary>The parts of a path, each with the whole path that it leads to.</summary>
    IReadOnlyList<(string Name, string Path)> Parts(string path);

    /// <summary>The folder above, which may lead out of the place, and the name to mark there. Null at the top of all.</summary>
    (string Path, string Select)? Above(string path);

    /// <summary>What stands at the right of the footer.</summary>
    string Footer(string path);

    // ── What is in it ──

    /// <summary>
    /// What is in a folder. Dates and sizes may be unknown: a date is then <see cref="DateTime.MinValue"/> and a size below
    /// zero. When the place is not ready, the message says what to do, and nothing is thrown.
    /// </summary>
    Task<(List<FileEntryItem> Items, string Message)> ListAsync(string path, Action<int> found, CancellationToken cancel);

    /// <summary>Everything in all subfolders at once, where this costs nothing; null elsewhere.</summary>
    Task<List<FileEntryItem>>? ListAll(string path);

    /// <summary>
    /// Files with real paths on the disk, for the preview and for programs that need one. The place chooses the order in which
    /// it reads many of them. A file that cannot be had comes with the reason.
    /// </summary>
    Task<List<(FileEntryItem Item, string? File, string? WhyNot)>> FetchAsync(IReadOnlyList<FileEntryItem> items, Action<long, long> progress, CancellationToken cancel);

    /// <summary>A question for the user when a file is so large that it takes time to come here; null for others.</summary>
    string? AskBeforeFetching(FileEntryItem item);

    /// <summary>The beginning of a file, where this is quicker than the whole one; null elsewhere.</summary>
    Task<byte[]?> StartOfAsync(FileEntryItem item, int size, CancellationToken cancel);

    // ── What can be done ──

    /// <summary>Null when it can be done, otherwise a sentence that says why not.</summary>
    string? WhyNot(PlaceAction action, FileEntryItem? item = null);

    /// <summary>The place copies with a method of its own, which only it can do well.</summary>
    bool CopiesItself { get; }

    /// <summary>Whether it understands new names and patterns.</summary>
    bool TakesWishes { get; }

    /// <summary>Copies with that method, and gives back when all is done. Null when the place shows by itself how it went.</summary>
    Task<TransferJob?> CopyAsync(Window owner, IReadOnlyList<FileEntryItem> items, string from, string to, bool isMove, CopyWish? wish = null);

    // Each of these throws an IOException with a sentence for the user when it cannot be done

    /// <summary>Brings files and folders of a disk into the place. The errors of single files are in the job. Null when the user gave up.</summary>
    Task<TransferJob?> SendAsync(Window owner, IReadOnlyList<FileEntryItem> items, string to, bool isMove, CopyWish? wish = null);
    Task RenameAsync(FileEntryItem item, string name);
    Task NewFolderAsync(string path, string name);
    Task NewFileAsync(string path, string name);

    /// <summary>Asks and deletes. True when the user wants to copy the files first.</summary>
    Task<bool> DeleteAsync(Window owner, IReadOnlyList<FileEntryItem> items);

    /// <summary>Edits a text, which goes back to its place after it was saved.</summary>
    Task EditAsync(Window owner, FileEntryItem item, Action<string> say);
}

public static class Places
{
    private static readonly Dictionary<string, IPlace> Known = new(StringComparer.Ordinal);

    /// <summary>The place that a path belongs to, and null for a folder of a disk.</summary>
    public static IPlace? Of(string path)
    {
        if (!path.StartsWith(PhoneInPanel.Scheme, StringComparison.Ordinal)) return PastPlace.Of(path) ?? ArchivePlace.Of(path) ?? (ServerPlace.SiteOf(path) is { } site ? ServerOf(site) : null);
        string id = PhoneInPanel.IdOf(path);
        return Known.TryGetValue(id, out var place) ? place : Known[id] = new PhoneInPanel(id);
    }

    /// <summary>The place of a server, with the name that the user gave it.</summary>
    internal static ServerPlace ServerOf(RemoteSite site)
    {
        string id = Server.IdOf(site);
        if (Known.TryGetValue(id, out var known)) return (ServerPlace)known;
        var saved = SavedServers.Load().Find(s => Server.IdOf(s) == id) ?? site;
        var place = new ServerPlace(id, new Server(saved, CredentialStore.Read(saved)));
        Known[id] = place;
        return place;
    }

    private static readonly Dictionary<string, FileEntryItem> Copies = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>A file of a place came to this computer only to be looked at.</summary>
    internal static void Remember(string copy, FileEntryItem item) => Copies[copy] = item;

    /// <summary>The file that such a copy was made of. A change belongs there, because the copy disappears. Null for a file of a disk.</summary>
    internal static FileEntryItem? RealOf(string path) => Copies.TryGetValue(path, out var item) ? item : null;

    /// <summary>Servers that are connected.</summary>
    internal static IEnumerable<ServerPlace> Servers => Known.Values.OfType<ServerPlace>().Where(p => p.Server.IsOpen);

    internal static IEnumerable<PhoneInPanel> Phones => Known.Values.OfType<PhoneInPanel>();
}
