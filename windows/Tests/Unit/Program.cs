using System.Reflection;

namespace MarGibFiles.Tests;

/// <summary>Runs every public method of the classes whose names end with "Checks", and ends with 1 when any of them fails. The name of a class, and of one of its methods, limits it to them.</summary>
internal static class Program
{
    private static int Main(string[] args)
    {
        Console.OutputEncoding = System.Text.Encoding.UTF8;
        if (args.Length > 1 && args[0] == "sound") { SoundChecks.Describe(args.Skip(1).ToArray()); return 0; }
        int failed = 0, passed = 0;
        foreach (var type in Assembly.GetExecutingAssembly().GetTypes().Where(t => t.Name.EndsWith("Checks", StringComparison.Ordinal) && (args.Length == 0 || t.Name == args[0])))
            foreach (var check in type.GetMethods(BindingFlags.Public | BindingFlags.Static | BindingFlags.DeclaredOnly).Where(m => m.GetParameters().Length == 0 && (args.Length < 2 || m.Name == args[1])))
                try
                {
                    check.Invoke(null, null);
                    passed++;
                }
                catch (TargetInvocationException ex)
                {
                    failed++;
                    Console.WriteLine($"error: {type.Name}.{check.Name}: {ex.InnerException!.Message}");
                    if (ex.InnerException is not CheckException) Console.WriteLine(ex.InnerException.StackTrace);
                }
        Console.WriteLine($"{passed} checks passed, {failed} failed.");
        return failed == 0 ? 0 : 1;
    }
}

internal sealed class CheckException : Exception { public CheckException(string message) : base(message) { } }

internal static class Check
{
    public static void Same<T>(T expected, T actual, string what = "")
    {
        if (!EqualityComparer<T>.Default.Equals(expected, actual)) throw new CheckException($"{what} expected <{Show(expected)}>, got <{Show(actual)}>");
    }

    public static void True(bool value, string what) { if (!value) throw new CheckException(what); }

    public static T Throws<T>(Action action) where T : Exception
    {
        try { action(); }
        catch (T ex) { return ex; }
        throw new CheckException($"no {typeof(T).Name}");
    }

    private static string Show<T>(T value) => (value?.ToString() ?? "null").Replace("\r", "\\r").Replace("\n", "\\n").Replace("\t", "\\t");
}
