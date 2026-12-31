using System.Text.RegularExpressions;

namespace MarGibFiles.Comfort;

/// <summary>What was typed in the line under the panels.</summary>
internal static class TypedCommand
{
    private static readonly Regex Change = new(@"^cd(?=$|[\s\\/""]|\.\.?(?:$|[\\/]))\s*(?:/d(?=$|\s)\s*)?(.*)$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    /// <summary>The folder after "cd", empty for "cd" alone, null for any other command. "/d" is left out: the disk always changes too.</summary>
    public static string? Folder(string command) => Change.Match(command.Trim()) is { Success: true } change ? change.Groups[1].Value : null;
}
