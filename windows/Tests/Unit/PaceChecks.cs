using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>4 MB with a limit of 5 MB/s take 0.8 s, in whatever parts and by however many threads they come.</summary>
internal static class PaceChecks
{
    private static double _limit;

    private static void Takes(double from, double to, Action<Pace> work)
    {
        _limit = 5;
        var pace = new Pace(() => _limit);
        var watch = Stopwatch.StartNew();
        work(pace);
        double took = watch.Elapsed.TotalSeconds;
        Check.Same(true, took >= from && took <= to, $"{took:0.00} s");
    }

    private static void Copy(Pace pace, int parts, int size) { for (int i = 0; i < parts; i++) pace.Wait(size, default); }

    public static void SmallParts() => Takes(0.75, 0.95, p => Copy(p, 256, 16 << 10));
    public static void OneLargePart() => Takes(0.75, 0.95, p => Copy(p, 1, 4 << 20));
    public static void ManyThreads() => Takes(0.75, 0.95, p => Task.WaitAll(Enumerable.Range(0, 16).Select(_ => Task.Factory.StartNew(() => Copy(p, 4, 64 << 10), TaskCreationOptions.LongRunning)).ToArray()));
    public static void NoRushAfterAPause() => Takes(2.5, 3.0, p => { Thread.Sleep(2000); Copy(p, 128, 64 << 10); }); // 8 MB are 1.6 s, of which 1 s is made up for

    public static void AnotherLimitCounts() => Takes(0, 0.6, p =>
    {
        _ = Task.Run(async () => { await Task.Delay(200); _limit = 0; });
        Copy(p, 64, 1 << 20);
    });
}
