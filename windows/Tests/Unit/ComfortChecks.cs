using System.Diagnostics;
using System.Text;
using System.Web.Script.Serialization;
using MarGibFiles.Comfort;

namespace MarGibFiles.Tests;

using Case = Dictionary<string, object>;

/// <summary>The rules of comfort, with the cases shared by all systems.</summary>
internal static class ComfortChecks
{
    private static readonly Case All = (Case)new JavaScriptSerializer().DeserializeObject(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "shared", "comfort-cases.json")));

    private static IEnumerable<Case> Of(string kind) => ((object[])All[kind]).Cast<Case>();
    private static T? Get<T>(Case c, string key) => c.TryGetValue(key, out object? value) && value != null ? (T)Convert.ChangeType(value, typeof(T)) : default;
    private static string[] Texts(object list) => ((object[])list).Cast<string>().ToArray();
    private static string Show(object value) => new JavaScriptSerializer().Serialize(value);

    public static void Patterns()
    {
        foreach (var c in Of("patterns"))
        {
            bool part = (bool)c["part"];
            var pattern = new Pattern((string)c["pattern"], part);
            string got = pattern.Mistake != null && !part ? "null" : Show(Of("files").Where(f => pattern.Fits((string)f["name"], f.ContainsKey("size") ? Get<long>(f, "size") : null, f.ContainsKey("age") ? Get<double>(f, "age") : null)).Select(f => f["name"]));
            Check.Same(c["expect"] == null ? "null" : Show(c["expect"]), got, $"{c["pattern"]} ({c["why"]})");
        }
    }

    public static void GoTo()
    {
        var places = Of("places").Select(p => new GoToItem((GoToKind)Enum.Parse(typeof(GoToKind), (string)p["kind"], true), (string)p["name"], Get<string>(p, "path") ?? "")
            { Letter = Get<string>(p, "letter") ?? "", Visits = Get<int>(p, "visits"), Days = p.ContainsKey("days") ? Get<double>(p, "days") : null }).ToList();
        foreach (var c in Of("goto")) Check.Same(Show(c["expect"]), Show(GoToOrder.Find((string)c["text"], places).Select(p => p.Name)), $"{c["text"]} ({c["why"]})");
        Check.Same("0,2 5,3", string.Join(" ", GoToOrder.Hits("rok łó", "Łódź Rok 2026").Select(h => $"{h.Start},{h.Length}")));
    }

    public static void FolderOfATypedCommand()
    {
        foreach (var (typed, folder) in new (string, string?)[]
        {
            ("cd", ""), ("CD ", ""), ("cd /d", ""), ("cd ~", "~"), (@"cd ~\Desktop", @"~\Desktop"), (@"cd /d D:\", @"D:\"), (@"cd /D ""D:\My files""", @"""D:\My files"""), ("cd Trip", "Trip"),
            ("cd ..", ".."), ("cd..", ".."), (@"cd\", @"\"), (@"cd..\Trip", @"..\Trip"), ("cd /docs", "/docs"), (@"cd %TEMP%", "%TEMP%"),
            ("cdrecord x", null), ("cd.exe", null), ("dir", null), ("echo cd ~", null)
        }) Check.Same(folder ?? "null", TypedCommand.Folder(typed) ?? "null", typed);
    }

    public static void GoToIsFast()
    {
        var places = Enumerable.Range(0, 1000).Select(i => new GoToItem(GoToKind.Folder, $"Zdjęcia z wakacji {i}", $@"D:\Rodzina\Archiwum\Rok {2000 + i % 30}\Zdjęcia z wakacji {i}") { Visits = i % 9, Days = i % 50 }).ToList();
        GoToOrder.Find("wak", places);
        var clock = Stopwatch.StartNew();
        for (int i = 0; i < 10; i++) GoToOrder.Find("rok 201 wak", places);
        Check.True(clock.ElapsedMilliseconds < 300, $"ten searches took {clock.ElapsedMilliseconds} ms");
    }

    public static void TabInPaths()
    {
        foreach (var c in Of("complete"))
        {
            var (text, fitting) = PathCompletion.Complete((string)c["typed"], Texts(c["folders"]));
            Check.Same(Show(c["expect"]), Show(new object[] { text, fitting }), (string)c["why"]);
        }
        foreach (string path in new[] { @"C:\", "d:/x", @"\\nas\foto", "~", @"~\Documents" }) Check.True(PathCompletion.IsPath(path), path);
        foreach (string other in new[] { "", "projects", "C:", "a/b" }) Check.True(!PathCompletion.IsPath(other), other);
    }

    public static void Names()
    {
        foreach (var c in Of("names")) Check.Same(c["expect"] == null ? "null" : Show(c["expect"]), NewNames.Of((string)c["template"], Texts(c["names"])) is { } names ? Show(names) : "null", (string)c["why"]);
    }

    public static void CommanderText()
    {
        foreach (var c in Of("encoding"))
        {
            string hex = (string)c["hex"];
            byte[] raw = Enumerable.Range(0, hex.Length / 2).Select(i => Convert.ToByte(hex.Substring(2 * i, 2), 16)).ToArray();
            Check.Same((string)c["expect"], CommanderSettings.TextOf(raw, Encoding.GetEncoding(int.Parse(((string)c["page"]).Substring(2)))), (string)c["why"]);
        }
        Check.Same("", CommanderSettings.TextOf(new byte[0], Encoding.Default));
    }

    public static void CommanderBookmarks()
    {
        foreach (var c in Of("bookmarks"))
        {
            var environment = c.TryGetValue("environment", out object? given) ? new Dictionary<string, string>(((Case)given).ToDictionary(p => p.Key, p => (string)p.Value), StringComparer.OrdinalIgnoreCase) : new();
            var taken = new List<CommanderSettings.Bookmark>();
            var skipped = new List<string>();
            string? other = CommanderSettings.ReadBookmarks((string)c["ini"], name => environment.TryGetValue(name, out string? v) ? v : null, taken, skipped);
            var expect = (Case)c["expect"];
            Check.Same(Get<string>(expect, "redirect"), other, (string)c["why"]);
            if (other != null) continue;
            Check.Same(string.Join("; ", ((object[])expect["taken"]).Cast<Case>().Select(b => $"{b["name"]}|{b["path"]}|{b["letter"]}")), string.Join("; ", taken.Select(b => $"{b.Name}|{b.Path}|{b.Letter}")), (string)c["why"]);
            Check.Same(Show(expect["skipped"]), Show(skipped), (string)c["why"]);
        }
    }

    public static void CommanderServers()
    {
        foreach (var c in Of("servers"))
        {
            var taken = new List<CommanderSettings.Site>();
            string? other = CommanderSettings.ReadSites((string)c["ini"], taken);
            var expect = (Case)c["expect"];
            Check.Same(Get<string>(expect, "redirect"), other, (string)c["why"]);
            if (other != null) continue;
            Check.Same(string.Join("; ", ((object[])expect["taken"]).Cast<Case>().Select(s => $"{s["name"]}|{s["protocol"]}|{s["host"]}|{s["port"]}|{s["user"]}|{s["folder"]}|{s["passive"]}")),
                string.Join("; ", taken.Select(s => $"{s.Name}|{s.Protocol}|{s.Host}|{s.Port}|{s.User}|{s.Folder}|{s.IsPassive}")), (string)c["why"]);
        }
    }
}
