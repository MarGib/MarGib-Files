using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>The moving bars: music moves in the middle of the window, and nothing stands at the top.</summary>
internal static class SoundChecks
{
    private const int Rate = 48000, Bands = SpectrumMeter.Bands;

    internal sealed class Result
    {
        public double[] Mean = new double[Bands], Spread = new double[Bands], AtTop = new double[Bands];
        public double Loudest, Highest;
    }

    /// <summary>Plays samples through the meter at 60 pictures per second and looks at the heights after the first seconds.</summary>
    internal static Result Play(float[] sound, int rate = Rate, double gain = 1, double skip = 3)
    {
        var meter = new SpectrumMeter();
        var window = new float[SpectrumMeter.Window];
        var sum = new double[Bands]; var squares = new double[Bands]; var top = new double[Bands];
        var r = new Result();
        int count = 0;
        for (double t = (double)window.Length / rate; t * rate < sound.Length; t += 1 / 60.0)
        {
            Array.Copy(sound, (int)(t * rate) - window.Length, window, 0, window.Length);
            meter.Step(window, rate, 1 / 60.0, gain);
            if (t < skip) continue;
            count++;
            for (int b = 0; b < Bands; b++)
            {
                double h = meter.Heights[b];
                sum[b] += h; squares[b] += h * h;
                if (h > 0.95) top[b]++;
                r.Highest = Math.Max(r.Highest, h);
            }
        }
        for (int b = 0; b < Bands; b++)
        {
            r.Mean[b] = sum[b] / count;
            r.Spread[b] = Math.Sqrt(Math.Max(0, squares[b] / count - r.Mean[b] * r.Mean[b]));
            r.AtTop[b] = top[b] / count;
        }
        r.Loudest = r.Mean.OrderByDescending(x => x).Take(Bands / 4).Average();
        return r;
    }

    // ── Sounds ──

    private static float[] Make(double seconds, Func<double, double> f)
    {
        var s = new float[(int)(seconds * Rate)];
        for (int i = 0; i < s.Length; i++) s[i] = (float)Math.Max(-1, Math.Min(1, f((double)i / Rate)));
        return s;
    }

    private static Func<double> PinkNoise(int seed)
    {
        var random = new Random(seed);
        var b = new double[7];
        return () =>
        {
            double w = random.NextDouble() * 2 - 1;
            b[0] = 0.99886 * b[0] + w * 0.0555179; b[1] = 0.99332 * b[1] + w * 0.0750759; b[2] = 0.969 * b[2] + w * 0.153852;
            b[3] = 0.8665 * b[3] + w * 0.3104856; b[4] = 0.55 * b[4] + w * 0.5329522; b[5] = -0.7616 * b[5] - w * 0.016898;
            double pink = b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + w * 0.5362;
            b[6] = w * 0.115926;
            return pink * 0.11;
        };
    }

    /// <summary>A drum, a bass, chords and cymbals at 120 beats per minute, pressed against the limit as loud records are.</summary>
    internal static float[] Song(double strength)
    {
        var noise = new Random(7);
        double[][] chords = { new[] { 220, 277.2, 329.6 }, new[] { 174.6, 220, 261.6 }, new[] { 196, 246.9, 293.7 }, new[] { 164.8, 207.7, 246.9 } };
        double last = 0;
        return Make(14, t =>
        {
            double beat = t % 0.5, half = (t + 0.25) % 0.5, w = noise.NextDouble() * 2 - 1, high = w - last;
            last = w;
            double drum = Math.Sin(2 * Math.PI * (50 * beat + 6 * (1 - Math.Exp(-beat * 30)))) * Math.Exp(-beat * 9);
            double snare = (t % 1) is >= 0.5 and < 0.75 ? w * Math.Exp(-(t % 1 - 0.5) * 18) * 0.5 : 0;
            var chord = chords[(int)(t / 2) % 4];
            double bass = Math.Sin(2 * Math.PI * chord[0] / 4 * t) + 0.4 * Math.Sin(2 * Math.PI * chord[0] / 2 * t), pad = 0;
            foreach (double f in chord) for (int k = 1; k <= 12; k++) pad += Math.Sin(2 * Math.PI * f * k * t + k) / k * (0.6 + 0.4 * Math.Sin(2 * Math.PI * t * (0.3 + k * 0.17)));
            double cymbal = high * Math.Exp(-half * 25) * 0.25;
            return Math.Tanh((drum * 1.1 + bass * 0.45 + pad * 0.16 + snare + cymbal) * 1.5) * strength;
        });
    }

    private static float[] Speech()
    {
        double phase = 0, last1 = 0, last2 = 0;
        var noise = PinkNoise(3);
        return Make(14, t =>
        {
            bool speaks = t % 2.6 < 2.0;
            double syllable = Math.Pow(Math.Max(0, Math.Sin(2 * Math.PI * 2.2 * t)), 0.6) * (speaks ? 1 : 0);
            phase += (115 + 20 * Math.Sin(t * 2.1)) / Rate;
            double pulse = phase % 1 < 0.06 ? 1 : 0;
            // One resonance that wanders like a vowel does
            double f = 500 + 700 * (0.5 + 0.5 * Math.Sin(t * 5.3)), r = 0.985, now = pulse + 2 * r * Math.Cos(2 * Math.PI * f / Rate) * last1 - r * r * last2;
            (last2, last1) = (last1, now);
            return now * syllable * 0.012 + noise() * 0.004;
        });
    }

    // ── Checks ──

    public static void LoudMusicMovesInTheMiddle()
    {
        var r = Play(Song(0.95));
        Check.True(r.Loudest is > 0.55 and < 0.82, $"the loudest quarter stands at {r.Loudest:0.00}");
        for (int b = 0; b < Bands; b++) Check.True(r.AtTop[b] < 0.02, $"bar {b} is at the top {r.AtTop[b]:P0} of the time");
        Check.True(r.Spread.Average() > 0.05, $"the bars move only by {r.Spread.Average():0.000}");
    }

    public static void QuietMusicMovesAsMuch()
    {
        var loud = Play(Song(0.95)); var quiet = Play(Song(0.95 * Math.Pow(10, -30 / 20.0)));
        Check.True(Math.Abs(loud.Loudest - quiet.Loudest) < 0.05, $"loud {loud.Loudest:0.00}, 30 dB less {quiet.Loudest:0.00}");
    }

    public static void VolumeDoesNotMatter()
    {
        var song = Song(0.95); var softer = song.Select(x => x * 0.2f).ToArray();
        var (a, b) = (Play(song, skip: 0), Play(softer, gain: 5, skip: 0));
        for (int i = 0; i < Bands; i++) Check.True(Math.Abs(a.Mean[i] - b.Mean[i]) < 0.005, $"bar {i}: {a.Mean[i]:0.00} and {b.Mean[i]:0.00}");
    }

    public static void PinkNoiseIsAlmostLevel()
    {
        var noise = PinkNoise(1);
        var r = Play(Make(12, _ => noise()));
        double low = r.Mean.Take(14).Average(), high = r.Mean.Skip(42).Average();
        Check.True(high - low is > 0 and < 0.25, $"low bands {low:0.00}, high bands {high:0.00}");
        Check.True(r.AtTop.Max() < 0.02, "noise stands at the top");
    }

    public static void SpeechMoves()
    {
        var r = Play(Speech());
        Check.True(r.AtTop.Max() < 0.15 && r.Spread.Max() > 0.12, $"top {r.AtTop.Max():P0}, movement {r.Spread.Max():0.00}");
    }

    public static void ToneIsOneHill()
    {
        var r = Play(Make(8, t => 0.5 * Math.Sin(2 * Math.PI * 1000 * t)));
        int peak = Array.IndexOf(r.Mean, r.Mean.Max());
        double expected = Math.Log(1000 / SpectrumMeter.Lowest) / Math.Log(SpectrumMeter.Highest / SpectrumMeter.Lowest) * Bands;
        Check.True(Math.Abs(peak - expected) <= 1, $"1000 Hz is in bar {peak}, expected {expected:0.0}");
        Check.True(r.Mean.Max() < 0.95, $"the tone stands at {r.Mean.Max():0.00}");
        Check.True(r.Mean.Count(h => h > 0.1) <= 6, $"{r.Mean.Count(h => h > 0.1)} bars show one tone");
    }

    public static void SilenceSinks()
    {
        var meter = new SpectrumMeter();
        var song = Song(0.95); var window = new float[SpectrumMeter.Window];
        for (int i = 0; i < 120; i++) { Array.Copy(song, i * 800, window, 0, window.Length); meter.Step(window, Rate, 1 / 60.0); }
        for (int i = 0; i < 240; i++) meter.Step(null, Rate, 1 / 60.0);
        Check.True(meter.IsAtRest, "bars are still up four seconds after the end");
        var hiss = new Random(1);
        for (int i = 0; i < 600; i++) { for (int k = 0; k < window.Length; k++) window[k] = (float)((hiss.NextDouble() - 0.5) * 2e-5); meter.Step(window, Rate, 1 / 60.0); }
        Check.True(meter.Heights.Max() < 0.5, $"hiss that nobody hears rises to {meter.Heights.Max():0.00}");
    }

    /// <summary>Prints the same numbers for WAV files (16 bits).</summary>
    internal static void Describe(string[] files)
    {
        foreach (string file in files)
        {
            var bytes = File.ReadAllBytes(file);
            int Part(string name)
            {
                int at = 12;
                while (System.Text.Encoding.ASCII.GetString(bytes, at, 4) != name) at += 8 + BitConverter.ToInt32(bytes, at + 4);
                return at + 8;
            }
            int channels = BitConverter.ToInt16(bytes, Part("fmt ") + 2), rate = BitConverter.ToInt32(bytes, Part("fmt ") + 4), start = Part("data");
            var sound = new float[(bytes.Length - start) / 2 / channels];
            for (int i = 0; i < sound.Length; i++) for (int c = 0; c < channels; c++) sound[i] += BitConverter.ToInt16(bytes, start + (i * channels + c) * 2) / 32768f / channels;
            var r = Play(sound, rate);
            Console.WriteLine($"{Path.GetFileName(file)}: loudest quarter {r.Loudest:0.00}, highest {r.Highest:0.00}, most time at the top {r.AtTop.Max():P1}, movement {r.Spread.Average():0.000}");
            Console.WriteLine("  " + string.Join(" ", r.Mean.Select(h => ((int)(h * 100)).ToString("00"))));
        }
    }
}
