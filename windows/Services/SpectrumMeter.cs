using System;

namespace MarGibFiles.Services;

/// <summary>
/// Turns sound into the heights of moving bars. The numbers are the same on macOS, Windows and Ubuntu:
/// 56 bands from 40 Hz to 16 kHz, equal steps on a logarithmic scale; Hann window of 4096 samples; a sine of full
/// strength is 0 dB; 3.5 dB per octave are added above 1 kHz and taken away below, because music has less of the high tones.
/// </summary>
public sealed class SpectrumMeter
{
    public const int Bands = 56, Window = 4096;
    public const double Lowest = 40, Highest = 16000, Tilt = 3.5, Range = 48, Usual = 0.72;

    /// <summary>The loudest quarter of the bands is kept at the usual height; it adapts to the recording in seconds, not in beats.</summary>
    private const double Louder = 1.5, Quieter = 5, First = 0.3, QuietestReference = -66, LoudestReference = -14, Silence = -84;
    private const double Rise = 0.045, Fall = 0.22, CapRest = 0.6, CapFall = 0.7, Knee = 0.85;

    private readonly float[] _re = new float[Window], _im = new float[Window];
    private readonly double[] _power = new double[Window / 2], _level = new double[Bands], _sorted = new double[Bands], _rest = new double[Bands];
    private double _reference = -34, _heard;

    /// <summary>From 0 to 1.</summary>
    public double[] Heights { get; } = new double[Bands];
    /// <summary>The marks of the highest places, which stay for a moment and then come down.</summary>
    public double[] Caps { get; } = new double[Bands];
    public bool IsAtRest { get; private set; } = true;

    /// <summary>One picture further.</summary>
    /// <param name="samples">The last 4096 samples, or null when nothing is playing.</param>
    /// <param name="gain">Undoes the volume of the player, so the bars do not depend on it.</param>
    public void Step(float[]? samples, int rate, double seconds, double gain = 1)
    {
        seconds = Math.Min(0.1, Math.Max(0, seconds));
        if (samples != null) Measure(samples, rate, gain); else for (int b = 0; b < Bands; b++) _level[b] = -200;
        Adapt(seconds);
        double rise = 1 - Math.Exp(-seconds / Rise), fall = 1 - Math.Exp(-seconds / Fall);
        IsAtRest = true;
        for (int b = 0; b < Bands; b++)
        {
            double h = Math.Max(0, Usual + (_level[b] - _reference) / Range);
            if (h > Knee) h = Knee + (1 - Knee) * (1 - Math.Exp(-(h - Knee) / (1 - Knee))); // the very top is only approached
            Heights[b] += (h - Heights[b]) * (h > Heights[b] ? rise : fall);
            if (Heights[b] < 0.002) Heights[b] = 0;
            if (Heights[b] >= Caps[b]) { Caps[b] = Heights[b]; _rest[b] = CapRest; }
            else if ((_rest[b] -= seconds) <= 0) Caps[b] = Math.Max(Heights[b], Caps[b] - CapFall * seconds);
            if (Caps[b] > 0) IsAtRest = false;
        }
    }

    private void Measure(float[] samples, int rate, double gain)
    {
        for (int i = 0; i < Window; i++)
        {
            _re[i] = samples[i] * Hann[i];
            _im[i] = 0;
        }
        Transform(_re, _im);
        double scale = gain * 4 / Window; // half of the window's sum, and half of the strength is in the mirrored part
        for (int i = 0; i < _power.Length; i++) _power[i] = 20 * Math.Log10(Math.Sqrt((double)_re[i] * _re[i] + (double)_im[i] * _im[i]) * scale + 1e-10);

        double step = Math.Log(Highest / Lowest) / Bands, bin = (double)rate / Window;
        for (int b = 0; b < Bands; b++)
        {
            double from = Lowest * Math.Exp(b * step) / bin, to = Lowest * Math.Exp((b + 1) * step) / bin, middle = (from + to) / 2;
            // Low bands are narrower than one step of the transform, so they are read between two of them
            double best = middle + 1 < _power.Length ? At(middle) : -200;
            for (int k = (int)Math.Ceiling(from); k < to && k < _power.Length; k++) best = Math.Max(best, _power[k]);
            _level[b] = best + Tilt * Math.Log(middle * bin / 1000, 2);
        }
    }

    private double At(double place)
    {
        int k = (int)place;
        return _power[k] + (_power[k + 1] - _power[k]) * (place - k);
    }

    private void Adapt(double seconds)
    {
        Array.Copy(_level, _sorted, Bands);
        Array.Sort(_sorted);
        double sum = 0;
        for (int i = Bands - Bands / 4; i < Bands; i++) sum += _sorted[i];
        // A single tone fills few bands, so its own strength counts as well
        double now = Math.Max(sum / (Bands / 4), _sorted[Bands - 1] - 8);
        if (now < Silence) return;
        _heard += seconds;
        double time = _heard < 1 ? First : now > _reference ? Louder : Quieter;
        _reference += (now - _reference) * (1 - Math.Exp(-seconds / time));
        _reference = Math.Max(QuietestReference, Math.Min(LoudestReference, _reference));
    }

    // ── Fourier transform ──

    private static readonly float[] Hann = MakeWindow();
    private static readonly float[] Cos = new float[Window / 2], Sin = new float[Window / 2];

    static SpectrumMeter()
    {
        for (int i = 0; i < Window / 2; i++) (Cos[i], Sin[i]) = ((float)Math.Cos(2 * Math.PI * i / Window), (float)-Math.Sin(2 * Math.PI * i / Window));
    }

    private static float[] MakeWindow()
    {
        var w = new float[Window];
        for (int i = 0; i < Window; i++) w[i] = (float)(0.5 - 0.5 * Math.Cos(2 * Math.PI * i / Window));
        return w;
    }

    private static void Transform(float[] re, float[] im)
    {
        int n = re.Length;
        for (int i = 1, j = 0; i < n; i++)
        {
            int bit = n >> 1;
            for (; (j & bit) != 0; bit >>= 1) j ^= bit;
            j ^= bit;
            if (i >= j) continue;
            (re[i], re[j]) = (re[j], re[i]);
            (im[i], im[j]) = (im[j], im[i]);
        }
        for (int size = 2; size <= n; size <<= 1)
        {
            int half = size / 2, step = n / size;
            for (int i = 0; i < n; i += size)
                for (int j = 0, t = 0; j < half; j++, t += step)
                {
                    int a = i + j, b = a + half;
                    float x = re[b] * Cos[t] - im[b] * Sin[t], y = re[b] * Sin[t] + im[b] * Cos[t];
                    re[b] = re[a] - x;
                    im[b] = im[a] - y;
                    re[a] += x;
                    im[a] += y;
                }
        }
    }
}
