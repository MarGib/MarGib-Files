using MarGibFiles.Services;

namespace MarGibFiles.Tests;

internal static class PartChecks
{
    private static string Look(params string[] names) { var (count, missing) = FileParts.Find("film.mkv", names); return count + ":" + string.Join(",", missing); }

    public static void AllParts() => Check.Same("3:", Look("film.mkv.001", "FILM.MKV.002", "film.mkv.003", "film.mkv", "film.mkv.txt", "other.mkv.009", "film.mkv.1234"));
    public static void MissingInside() => Check.Same("4:film.mkv.002,film.mkv.003", Look("film.mkv.001", "film.mkv.004"));
    public static void MissingFirst() => Check.Same("2:film.mkv.001", Look("film.mkv.002"));
}
