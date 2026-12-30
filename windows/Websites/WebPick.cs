using System.IO;
using MarGibFiles.Servers;
using MarGibFiles.Services;

namespace MarGibFiles.Websites;

/// <summary>
/// Files and folders that the user has chosen in a panel, as rows of the website. What was chosen by its name goes in any
/// case; the rules for files that are never sent hold for what lies inside of chosen folders.
/// </summary>
public sealed class WebPick
{
    /// <summary>What differs, with the state that it has now.</summary>
    public readonly List<WebRow> Rows = new();

    /// <summary>Folders without any file, and all folders on the server, the deepest last.</summary>
    public readonly List<string> Empty = new(), Folders = new();

    /// <summary>Links on the server. They are deleted themselves, and never followed.</summary>
    public readonly List<string> Links = new();
    public int Same;

    /// <summary>The other side has something that this computer has neither sent nor seen.</summary>
    public static bool IsDoubtful(WebRow row, bool isSending) => isSending
        ? row.There != null && row.State != WebState.Changed
        : row.Here != null && row.State != WebState.Newer;

    /// <param name="chosen">Paths inside of the website.</param>
    public static WebPick OnDisk(Website site, WebBooks books, IWebsiteFiles files, IEnumerable<(string Path, bool IsFolder)> chosen, CancellationToken cancel)
    {
        var pick = new WebPick();
        var there = new Dictionary<string, Dictionary<string, ServerEntry>>(StringComparer.Ordinal);
        foreach (var (path, isFolder) in chosen) if (isFolder) Folder(path); else File(path);
        return pick;

        void Folder(string folder)
        {
            cancel.ThrowIfCancellationRequested();
            bool isEmpty = true;
            foreach (var e in DirectoryReader.Read(site.PathHere(folder)))
            {
                string path = WebNames.Join(folder, e.Name);
                if (site.Skip.Has(path) || e.IsLink && e.IsDirectory) continue;
                isEmpty = false;
                if (e.IsDirectory) Folder(path); else File(path);
            }
            if (isEmpty) pick.Empty.Add(folder);
        }

        void File(string path)
        {
            cancel.ThrowIfCancellationRequested();
            var file = new FileInfo(SafeCopy.Long(site.PathHere(path)));
            if (!file.Exists) return;
            string place = books.Theirs?.PlaceFor(path) ?? path;
            var its = ListOf(WebNames.FolderOf(place)).TryGetValue(WebNames.KeyOf(WebNames.NameOf(place)), out var e) ? e : null;
            pick.Add(site, books, path, its == null ? place : WebNames.Join(WebNames.FolderOf(place), its.Name), (file.Length, file.LastWriteTimeUtc), its == null ? null : There.Of(its), cancel);
        }

        Dictionary<string, ServerEntry> ListOf(string folder)
        {
            if (there.TryGetValue(folder, out var known)) return known;
            var all = new Dictionary<string, ServerEntry>(StringComparer.Ordinal);
            try { foreach (var e in files.ListExactly(site.PathThere(folder), cancel)) all[WebNames.KeyOf(e.Name)] = e; }
            catch (ServerException ex) when (ex.Trouble == ServerTrouble.Missing) { }
            return there[folder] = all;
        }
    }

    /// <param name="withAll">For deleting: nothing is left out, and equal files are rows as well.</param>
    public static WebPick OnServer(Website site, WebBooks books, IWebsiteFiles files, IEnumerable<(string Path, bool IsFolder, bool IsLink)> chosen, bool withAll, CancellationToken cancel)
    {
        var pick = new WebPick();
        foreach (var group in chosen.GroupBy(c => WebNames.FolderOf(c.Path)))
        {
            var names = new HashSet<string>(group.Select(c => WebNames.NameOf(c.Path)), StringComparer.Ordinal);
            foreach (var e in files.ListExactly(site.PathThere(group.Key), cancel)) if (names.Contains(e.Name)) One(group.Key, e);
        }
        return pick;

        void One(string folder, ServerEntry e)
        {
            cancel.ThrowIfCancellationRequested();
            string path = WebNames.Join(folder, e.Name);
            if (e.IsLink) { pick.Links.Add(path); return; }
            if (!e.IsFolder)
            {
                string key = WebNames.KeyOf(path), here = books.Find(key)?.PathHere ?? path;
                var file = new FileInfo(SafeCopy.Long(site.PathHere(here)));
                pick.Add(site, books, here, path, file.Exists ? (file.Length, file.LastWriteTimeUtc) : null, There.Of(e), cancel, withAll);
                return;
            }
            // Where a link looks like a folder it is not followed
            if (!files.IsItself(site.PathThere(path), cancel)) { pick.Links.Add(path); return; }
            pick.Folders.Add(path);
            bool isEmpty = true;
            foreach (var inside in files.ListExactly(site.PathThere(path), cancel))
            {
                if (!withAll && site.Skip.Has(WebNames.Join(path, inside.Name))) continue;
                isEmpty = false;
                One(path, inside);
            }
            if (isEmpty) pick.Empty.Add(path);
        }
    }

    private void Add(Website site, WebBooks books, string here, string there, (long Size, DateTime Time)? mine, There? its, CancellationToken cancel, bool withSame = false)
    {
        string key = WebNames.KeyOf(here);
        var last = books.Find(key);
        var state = WebState.New;
        if (its == null) state = WebState.New;
        else if (mine == null) state = last == null ? WebState.OnlyThere : its.Value.IsSame(last.There) ? WebState.DeletedHere : WebState.DeletedHereChangedThere;
        else if (last == null) state = mine.Value.Size == its.Value.Size ? WebState.Unchecked : WebState.Differs;
        else
        {
            bool isMine = mine.Value.Size != last.Size || mine.Value.Time != last.Time && WebCompare.SumOf(site.PathHere(here), cancel) != last.Sum, isTheirs = !its.Value.IsSame(last.There);
            state = isMine ? isTheirs ? WebState.Both : WebState.Changed : isTheirs ? WebState.Newer : WebState.Same;
        }
        if (state == WebState.Same) { Same++; if (!withSame) return; }
        Rows.Add(new WebRow { Key = key, PathHere = here, PathThere = there, Here = mine, There = its, State = state });
    }
}
