using System.IO;

namespace MarGibFiles.Servers;

/// <summary>Why something on a server did not work. What the user reads about it is chosen by the windows.</summary>
public enum ServerTrouble { Missing, Denied, Taken, NotEmpty, Failed, Unsupported, Lost, NoAnswer, WrongLogin, NeedsLogin, ChangedKey, RefusedKey, NoSftp, NoSsh }

public sealed class ServerException : IOException
{
    public ServerException(ServerTrouble trouble, string said = "", Exception? inner = null) : base(said.Length > 0 ? said : trouble.ToString(), inner) => (Trouble, Said) = (trouble, said);

    public ServerTrouble Trouble { get; }

    /// <summary>The words of the server or of the program that connects, in English and sometimes empty.</summary>
    public string Said { get; }

    /// <summary>Every further request would fail as well.</summary>
    public bool EndsAll => Trouble is ServerTrouble.Lost or ServerTrouble.NoAnswer or ServerTrouble.WrongLogin or ServerTrouble.NeedsLogin or ServerTrouble.ChangedKey or ServerTrouble.RefusedKey or ServerTrouble.NoSftp or ServerTrouble.NoSsh;
}

/// <summary>One file or folder on a server.</summary>
public sealed class ServerEntry
{
    public string Name = "";
    public long Size;
    public DateTime Modified;

    /// <summary>Also a link that leads to a folder.</summary>
    public bool IsFolder;
    public bool IsLink;

    /// <summary>A link that leads nowhere.</summary>
    public bool IsBroken;

    /// <summary>The last twelve bits of the rights, and -1 when the server does not tell them.</summary>
    public int Rights = -1;

    /// <summary>The time of the change in UTC and to the second; <see cref="DateTime.MinValue"/> when the server does not tell it so.</summary>
    public DateTime Exact;

    /// <summary>The time as a list shows it, when the exact one had to be asked for: often without seconds and in the zone of the server.</summary>
    public DateTime Listed;
}

/// <summary>A server where a website can live. It has to be known for certain what stands there and what was changed.</summary>
public interface IWebsiteFiles : IServerFiles
{
    /// <summary>With <see cref="ServerEntry.Exact"/> where the server can. A link is always shown as one.</summary>
    List<ServerEntry> ListExactly(string folder, CancellationToken cancel = default);

    /// <summary>One file in the same way; null when there is none.</summary>
    ServerEntry? LookExactly(string path, CancellationToken cancel = default);

    /// <summary>Writes into a file that is there already. When this is interrupted, only a part of it is new.</summary>
    void WriteOver(string path, Stream from, Action<int> sent, CancellationToken cancel);

    /// <summary>False when the server does not do it.</summary>
    bool SetRights(string path, int rights);
}

internal static class ServerLinks
{
    /// <summary>False when a folder leads to another one. Nothing goes into it then to move or delete files.</summary>
    /// <exception cref="ServerException">The server does not tell it.</exception>
    public static bool IsItself(this IServerFiles files, string folder, CancellationToken cancel = default)
    {
        folder = folder.TrimEnd('/');
        int slash = folder.LastIndexOf('/');
        if (slash < 0) return true;
        string above = files.PlaceOf(slash == 0 ? "/" : folder.Substring(0, slash), cancel), here = files.PlaceOf(folder, cancel);
        // One letter can be written in two ways, and a Mac gives back the other one
        return (above.TrimEnd('/') + folder.Substring(slash)).Normalize() == here.TrimEnd('/').Normalize();
    }
}

/// <summary>The files of a server. Paths begin with "/" and everything may be called from many threads.</summary>
public interface IServerFiles : IDisposable
{
    bool IsAlive { get; }

    /// <summary>The whole path of a folder, and of the one where the server begins when nothing was asked for.</summary>
    string FullPath(string path, CancellationToken cancel = default);
    List<ServerEntry> List(string folder, CancellationToken cancel = default);

    /// <summary>What stands at a path, a link itself and not where it leads; null when nothing does.</summary>
    ServerEntry? Look(string path, CancellationToken cancel = default);

    /// <summary>The size of a file, also at the end of a link; below zero when there is none or the server does not tell.</summary>
    long SizeOf(string path);

    /// <summary>Where a link leads in the end.</summary>
    string RealPath(string path, CancellationToken cancel = default);

    /// <summary>
    /// Where a folder really is, asked in another way than for links: some servers show a link to a folder as a plain
    /// folder.
    /// </summary>
    string PlaceOf(string folder, CancellationToken cancel = default);
    void NewFolder(string path);
    void Rename(string from, string to);
    void DeleteFile(string path);

    /// <summary>Only an empty one.</summary>
    void DeleteFolder(string path);

    /// <param name="got">Gets how many bytes were added each time, and may wait or throw to stop.</param>
    void Read(string path, long from, long size, Stream to, Action<int> got, CancellationToken cancel);

    /// <summary>Makes a new file that only the user may read, or goes on with one from a place in it.</summary>
    void Write(string path, Stream from, long at, Action<int> sent, CancellationToken cancel);

    /// <summary>Puts a file in the place of another one, which stays whole until then. False when the server cannot do this safely.</summary>
    bool Replace(string from, string to);

    /// <summary>The rights, unless they are below zero, and the time of a file. False when it did not get the rights.</summary>
    bool SetAbout(string path, int rights, DateTime modified);

    /// <summary>Copies on the server itself. False when it cannot, and then nothing was changed.</summary>
    bool CopyInside(string from, string to, CancellationToken cancel);

    /// <summary>Below zero when the server does not tell.</summary>
    long FreeSpace(string folder);
}
