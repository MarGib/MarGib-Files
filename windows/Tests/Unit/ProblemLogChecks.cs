using System.Globalization;
using System.Web.Script.Serialization;
using MarGibFiles.Comfort;

namespace MarGibFiles.Tests;

/// <summary>Lines of the problem log, with the cases that all systems share.</summary>
internal static class ProblemLogChecks
{
    private static IEnumerable<Dictionary<string, object>> Cases(string kind) =>
        ((object[])((Dictionary<string, object>)new JavaScriptSerializer().DeserializeObject(File.ReadAllText("shared/problem-log-cases.json")))[kind]).Cast<Dictionary<string, object>>();

    private static void Same(string expected, string actual, string what)
    {
        if (expected != actual) throw new InvalidOperationException($"{what}\nexpected {expected}\nis       {actual}");
    }

    public static void LinesAreWrittenAsOnOtherSystems()
    {
        foreach (var c in Cases("line"))
        {
            var fields = ((object[])c["fields"]).Cast<object[]>().Select(f => ((string)f[0], (string)f[1]));
            Same((string)c["expected"], ProblemLine.Of(DateTime.Parse((string)c["time"], CultureInfo.InvariantCulture), (string)c["kind"], (string)c["area"], fields), (string)c["name"]);
        }
    }

    public static void NamesAreHidden()
    {
        foreach (var c in Cases("hide")) Same(string.Join("\n", (object[])c["expected"]), ProblemLine.Hide(string.Join("\n", (object[])c["text"])), (string)c["name"]);
    }

    public static void TheCodeIsThatOfWindows()
    {
        var full = new IOException("full", unchecked((int)0x80070070));
        Same("IOException:0x80070070", ProblemLine.CodeOf(new IOException("in other words", full)), "inner");
        Same("Win32Exception:0x00000005", ProblemLine.CodeOf(new System.ComponentModel.Win32Exception(5)), "Win32");
        Same("app", ProblemLine.CodeOf(new IOException("own")), "own");
        Same("Archive:Damaged", ProblemLine.CodeOf(new Archives.ArchiveException(Archives.ArchiveTrouble.Damaged)), "archive");
    }
}
