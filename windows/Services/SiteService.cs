using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using MarGibFiles.Models;
using MarGibFiles.Servers;
using MarGibFiles.Websites;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>A website that the program works with: what is known about it, for all windows that show it. Used only on the thread of the windows.</summary>
internal sealed class SiteState
{
    private const int MostChecked = 200;
    private const long MostCheckedSize = 50 << 20;

    private readonly WebBooks _books;
    private WebHost? _host;
    private CancellationTokenSource? _looking;
    private bool _isToldSoon;
    private int _found;
    private double _percent = -1;

    public SiteState(Website site)
    {
        Site = site;
        _books = new WebBooks(WebBooks.FolderOf(site.Id));
        Open();
    }

    public Website Site { get; private set; }
    public WebBooks Books => _books;

    /// <summary>Null after the user has disconnected the server.</summary>
    public WebHost? Host => _host;
    public WebSurvey? Survey => _host?.Survey;

    /// <summary>Something is different now.</summary>
    public event Action? Changed;

    /// <summary>The place of the server, with the name that the user gave it.</summary>
    public ServerPlace Place => Places.ServerOf(ServerPlace.SiteOf(Site.Server + "/")!);
    public string HostName => ServerPlace.SiteOf(Site.Server + "/")!.Host;

    // ── Its life ──

    private void Open()
    {
        var host = new WebHost(Site, _books, (isQuiet, cancel) =>
        {
            var files = Place.Server.ForCopying(cancel, isQuiet);
            return files as IWebsiteFiles ?? throw new ServerException(ServerTrouble.Unsupported);
        }, files => Place.Server.Release(files));
        host.Changed += TellSoon;
        _host = host;
    }

    /// <summary>The thread of the website says it many times in a second.</summary>
    private void TellSoon()
    {
        if (_isToldSoon) return;
        _isToldSoon = true;
        System.Windows.Application.Current?.Dispatcher.BeginInvoke(new Action(async () =>
        {
            await Task.Delay(40);
            _isToldSoon = false;
            Changed?.Invoke();
        }));
    }

    public void Tell() => Changed?.Invoke();

    public void Stop()
    {
        _looking?.Cancel();
        if (_host == null) return;
        _host.Changed -= TellSoon;
        _host.Dispose();
        _host = null;
        Changed?.Invoke();
    }

    public void Use(Website site)
    {
        bool isSkipping = !site.Skip.Rules.SequenceEqual(Site.Skip.Rules);
        Site = site;
        if (isSkipping) _books.Theirs = null; // files that were left out may be on the server
        if (_host != null) _host.Site = site;
        Changed?.Invoke();
    }

    public void Resume(bool sends)
    {
        if (_host == null) Open(); else _host.Resume(sends);
        Changed?.Invoke();
    }

    // ── Looking at the server ──

    public bool IsLooking => _looking != null || _host?.IsChecking == true;

    /// <summary>The user waits for it, and can stop it.</summary>
    public bool CanCancel => _looking != null;

    /// <summary>When the last look began, by the user or by itself.</summary>
    public DateTime LookedAt { get; private set; }

    /// <summary>Why the last look of the user has failed.</summary>
    public string LookProblem { get; private set; } = "";

    public string LookText => _percent >= 0 ? T("Comparing contents…") + $" {_percent:0} %" : _found > 0 ? T("Checking the server… files: {0}", _found) : T("Checking the server…");

    public void CancelLook() => _looking?.Cancel();

    /// <summary>Asks nobody for anything.</summary>
    public void LookQuietly()
    {
        if (IsLooking || _host == null) return;
        LookedAt = DateTime.UtcNow;
        _host.CheckServer();
    }

    /// <summary>Reads the server, with a question for the password when it is needed, and compares small files of which only the size is known.</summary>
    /// <returns>Whether all is known now.</returns>
    public async Task<bool> LookAsync()
    {
        if (_looking != null) return false;
        if (_host == null) Open();
        var host = _host!;
        var stop = _looking = new CancellationTokenSource();
        (_found, _percent, LookProblem, LookedAt) = (0, -1, "", DateTime.UtcNow);
        Changed?.Invoke();
        try
        {
            await Task.Run(() =>
            {
                var survey = host.Look(n => { _found = n; TellSoon(); }, stop.Token);
                var (count, size) = WebCompare.SmallUnchecked(survey);
                if (count is > 0 and <= MostChecked && size <= MostCheckedSize) Compare(host, survey, WebCompare.IsSmall, stop.Token);
            });
            return true;
        }
        catch (OperationCanceledException) { return false; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            LookProblem = Say(ex);
            return false;
        }
        finally
        {
            (_looking, _percent) = (null, -1);
            Changed?.Invoke();
        }
    }

    /// <summary>Compares files of the same size, also large ones, when the user wants it.</summary>
    public async Task CheckContentsAsync(HashSet<string> keys)
    {
        if (_looking != null || _host is not { Survey: { } survey } host) return;
        var stop = _looking = new CancellationTokenSource();
        (_percent, LookProblem) = (0, "");
        Changed?.Invoke();
        try { await Task.Run(() => Compare(host, survey, r => keys.Contains(r.Key), stop.Token)); }
        catch (OperationCanceledException) { }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { LookProblem = Say(ex); }
        finally
        {
            (_looking, _percent) = (null, -1);
            Changed?.Invoke();
        }
    }

    private void Compare(WebHost host, WebSurvey survey, Func<WebRow, bool> which, CancellationToken cancel)
    {
        _percent = 0;
        host.CheckContents(survey, which, p => { _percent = Math.Min(100, p); TellSoon(); }, cancel);
    }

    // ── How it stands ──

    public int ToSend => Survey?.ToSend ?? 0;
    public int Newer => Survey?.Count(WebWay.Down) ?? 0;
    public int ToDecide => Survey?.Count(WebWay.Both) ?? 0;

    /// <summary>The server was read in this run of the program.</summary>
    public bool IsKnown => Survey is { } s && s.CheckedAt > DateTime.MinValue;

    /// <summary>What stops the work, as a title and what can be done; null while all is well.</summary>
    /// <param name="isBad">Not only a pause: the connection or the folder is not there.</param>
    public (string Title, string More)? Notice(out bool isBad)
    {
        isBad = true;
        if (_host is not { } host) return (T("The server was disconnected."), "");
        if (host.FolderProblem is { Length: > 0 } folder)
            return folder == T("The folder of the website is not there") ? (folder, T("Is its disk connected? Nothing is deleted on the server.")) : (folder, "");
        if (host.IsLost) return (T("No connection"), T("The program tries again by itself."));
        isBad = false;
        if (host.Pause != WebPause.None)
        {
            var (from, to, files) = host.PauseAbout;
            return host.Pause switch
            {
                WebPause.ManyFiles => (T("Files changed at the same time: {0}", files), T("Nothing was sent yet.")),
                WebPause.Branch => (T("Files changed at the same time: {0}", files), T("The Git branch has changed: {0} → {1}.", from, to) + " " + T("Nothing was sent yet.")),
                WebPause.Stash => (T("Files changed at the same time: {0}", files), T("Nothing was sent yet.")),
                WebPause.Unfinished => (T("Git has not finished joining"), T("Nothing was sent yet.")),
                WebPause.NoSwap => (T("The server does not let a file be replaced safely."), T("Decide in “Compare and Send” how it should be done.")),
                _ => (T("Sign in to go on sending."), host.ServerProblem == null ? T("The server asks for a password or a code.") : Say(host.ServerProblem))
            };
        }
        if (LookProblem.Length > 0) { isBad = true; return (LookProblem, ""); }
        if (host.ServerProblem is { } problem && !IsLooking)
        {
            // Without a password nothing has failed yet; the user has only not signed in
            if (problem is ServerException { Trouble: ServerTrouble.NeedsLogin }) return (T("The server was not checked"), T("The server asks for a password or a code."));
            isBad = true;
            return (T("The server was not checked"), Say(problem));
        }
        int held = host.Held.Count;
        if (Site.AtOnce && held > 0) return (T("Files that wait for your decision: {0}", held), T("The other ones are sent."));
        return null;
    }

    public string CheckedText => Survey is not { } s || s.CheckedAt == DateTime.MinValue ? T("The server was not checked") : T("Server checked: {0}", Ago(s.CheckedAt.ToLocalTime()));

    public static string Ago(DateTime at)
    {
        var past = DateTime.Now - at;
        return past < TimeSpan.FromMinutes(1) ? T("just now") : past < TimeSpan.FromHours(1) ? T("{0} min ago", (int)past.TotalMinutes) : at.Date == DateTime.Today ? at.ToString("t") : at.ToString("g");
    }

    /// <summary>For a tooltip and a screen reader.</summary>
    public string About()
    {
        var lines = new List<string> { $"{HostName}: {Site.There}" };
        if (Notice(out _) is var (title, more)) lines.Add((title + " " + more).Trim());
        if (ToSend > 0) lines.Add(T("To send: {0}", ToSend));
        if (Newer > 0) lines.Add(T("Newer on the server: {0}", Newer));
        if (ToDecide > 0) lines.Add(T("Need your decision: {0}", ToDecide));
        if (IsKnown) lines.Add(CheckedText);
        if (Site.AtOnce) lines.Add(T("Changes are sent at once."));
        return string.Join("\n", lines);
    }

    // ── What the user reads about one file ──

    public string Say(Exception ex) => ex is WebStopException stop ? T(stop.Why switch
    {
        WebStop.ChangedThere => "Somebody has changed this file on the server",
        WebStop.ChangedHere => "The file was changing while it was being sent.",
        WebStop.TooLarge => "The file is too large to keep its earlier version here.",
        WebStop.NoSwap => "The server does not let a file be replaced safely.",
        WebStop.IsLink => "There is a link in place of a folder, and nothing is written through it.",
        WebStop.BadName => "A name cannot contain \\ / : * ? \" < > | or end with a dot.",
        _ => "It does not exist any more."
    }) : Place.Server.Say(ex);
}

/// <summary>All websites that the program knows.</summary>
internal static class SiteService
{
    private static readonly Dictionary<string, SiteState> States = new();
    private static Projects? _projects;

    /// <summary>Something is different in one of the websites.</summary>
    public static event Action<SiteState>? StateChanged;

    /// <summary>The list of websites is another one now.</summary>
    public static event Action? ListChanged;

    public static void Start(Projects projects) => _projects = projects;

    public static List<Website> Saved => _projects?.Websites ?? new();

    /// <summary>Everything that is open now, also two folders that are only compared.</summary>
    public static IEnumerable<SiteState> Open => States.Values.ToList();

    public static SiteState StateOf(Website site)
    {
        if (States.TryGetValue(site.Id, out var known)) return known;
        var state = States[site.Id] = new SiteState(site);
        state.Changed += () => StateChanged?.Invoke(state);
        return state;
    }

    /// <summary>The innermost saved website that a folder of a panel lies in, and the place in it.</summary>
    public static (SiteState State, string Inside, bool IsThere)? Of(string path, bool isServer)
    {
        (Website Site, string Inside)? best = null;
        foreach (var site in Saved)
            if ((isServer ? site.InsideThere(path) : site.InsideHere(path)) is { } inside && (best == null || inside.Length < best.Value.Inside.Length)) best = (site, inside);
        return best is { } b ? (StateOf(b.Site), b.Inside, isServer) : null;
    }

    /// <summary>Keeps the settings of a website that is in the list already, or of two folders that are only compared.</summary>
    public static SiteState Change(SiteState state, Website now, bool saves = false)
    {
        var before = state.Site;
        if (saves) now = now.With(isSaved: true);
        if (before.IsSamePlace(now)) state.Use(now);
        else
        {
            state.Stop();
            States.Remove(before.Id);
            // What was sent to another folder on the server says nothing about this one
            if (before.Server != now.Server || before.There != now.There)
            {
                now = Website.Of(now.Name, now.Here, now.Server, now.There).With(address: now.Address, skip: now.Skip, atOnce: now.AtOnce, together: now.Together, isDirect: now.IsDirect, isSaved: now.IsSaved);
                if (before.IsSaved) _projects!.Remove(before);
                WebBooks.Erase(before.Id);
            }
            state = StateOf(now);
        }
        if (now.IsSaved) _projects!.Put(now);
        ListChanged?.Invoke();
        return state;
    }

    public static void Remove(Website site)
    {
        if (States.TryGetValue(site.Id, out var state)) { state.Stop(); States.Remove(site.Id); }
        _projects!.Remove(site);
        WebBooks.Erase(site.Id);
        ListChanged?.Invoke();
    }

    /// <summary>Two folders that were only compared are not needed any more. Their record stays for the next time.</summary>
    public static void Leave(SiteState state)
    {
        if (state.Site.IsSaved) return;
        state.Stop();
        States.Remove(state.Site.Id);
    }

    /// <summary>The user has disconnected a server.</summary>
    public static void Disconnected(string server) { foreach (var state in Open.Where(s => s.Site.Server == server)) state.Stop(); }

    public static void Close()
    {
        foreach (var state in Open) state.Stop();
        States.Clear();
    }
}
