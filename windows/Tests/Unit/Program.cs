using System.Reflection;

namespace MarGibFiles.Tests;

/// <summary>Runs every public method of the classes whose names end with "Checks", and ends with 1 when any of them fails. The name of a class, and of one of its methods, limits it to them.</summary>
internal static class Program
{
    private static int Main(string[] args)
    {
        Console.OutputEncoding = System.Text.Encoding.UTF8;
        if (args.Length > 1 && args[0] == "sound") { SoundChecks.Describe(args.Skip(1).ToArray()); return 0; }
        // The phone checks that take long, and the program that they end suddenly
        if (args.Length == 3 && args[0] == "phone") return PhoneChecks.Copy(args[1], int.Parse(args[2]));
        if (args.Length == 3 && args[0] == "phone-kill") { PhoneChecks.Kill(int.Parse(args[1]), int.Parse(args[2])); Console.WriteLine("The same after every sudden end."); return 0; }
        if (args.Length == 3 && args[0] == "phone-large") { PhoneChecks.Large(args[1], int.Parse(args[2])); return 0; }
        if (args.Length == 3 && args[0] == "phone-soak") { for (int seed = int.Parse(args[1]); seed < int.Parse(args[2]); seed++) PhoneChecks.Soak(seed, 0.12); Console.WriteLine("Every file the same."); return 0; }
        string? only = args.FirstOrDefault(), one = args.ElementAtOrDefault(1);
        int failed = 0, passed = 0;
        foreach (var type in Assembly.GetExecutingAssembly().GetTypes().Where(t => t.Name.EndsWith("Checks", StringComparison.Ordinal) && (only == null || t.Name == only)))
            foreach (var check in type.GetMethods(BindingFlags.Public | BindingFlags.Static | BindingFlags.DeclaredOnly).Where(m => m.GetParameters().Length == 0 && (one == null || m.Name == one)))
                try
                {
                    var watch = System.Diagnostics.Stopwatch.StartNew();
                    check.Invoke(null, null);
                    if (watch.Elapsed.TotalSeconds > 5) Console.WriteLine($"{type.Name}.{check.Name} took {watch.Elapsed.TotalSeconds:0} s");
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
