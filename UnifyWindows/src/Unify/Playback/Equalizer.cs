namespace Unify;

/// A preset of the equalizer: a gain in decibels for each of its bands.
public sealed record EqualizerPreset(string Name, double[] Gains)
{
    public static readonly EqualizerPreset Flat = new("Flat", new double[10]);
    public static readonly IReadOnlyList<EqualizerPreset> All =
    [
        Flat,
        new("Bass Boost", [6, 5, 4, 2.5, 1, 0, 0, 0, 0, 0]),
        new("Bass Reducer", [-6, -5, -4, -2.5, -1, 0, 0, 0, 0, 0]),
        new("Treble Boost", [0, 0, 0, 0, 0, 1, 2.5, 4, 5, 6]),
        new("Treble Reducer", [0, 0, 0, 0, 0, -1, -2.5, -4, -5, -6]),
        new("Vocal Boost", [-2, -1.5, -1, 1, 3, 3.5, 3, 1.5, 0, -1]),
        new("Loudness", [6, 4, 0, 0, -2, 0, -1, -4, 5, 1]),
        new("Electronic", [4.5, 4, 1, 0, -2, 2, 1, 1.5, 4, 5]),
        new("Hip-Hop", [5, 4, 1.5, 3, -1, -1, 1.5, -0.5, 2, 3]),
        new("Rock", [5, 4, 3, 1.5, -0.5, -1, 0.5, 2.5, 3.5, 4.5]),
        new("Acoustic", [4.5, 4.5, 3.5, 1, 2, 1.5, 3.5, 4, 3.5, 2]),
    ];
}

/// What the audio thread reads of the equalizer; a new one is made whenever a setting changes.
public sealed record EqualizerSettings(bool Enabled, double[] Gains);

/// The equalizer as set in Settings, kept between launches. Everything Unify plays runs through it.
public sealed class Equalizer
{
    /// The centre of each band, in hertz: one octave apart.
    public static readonly double[] Frequencies = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
    public const double Lowest = -12, Highest = 12;
    // After what it is made with.
    public static readonly Equalizer Shared = new(Settings.Shared);

    private readonly State<bool> enabled;
    private readonly State<double[]> gains;
    private readonly Settings settings;

    /// Read by the audio thread without waiting on the UI thread.
    public EqualizerSettings Live { get; private set; } = new(false, EqualizerPreset.Flat.Gains);

    public Equalizer(Settings settings)
    {
        this.settings = settings;
        var saved = settings.Get<double[]>(Preferences.EqualizerGains);
        enabled = new(settings.Get<bool>(Preferences.EqualizerEnabled));
        gains = new(saved?.Length == Frequencies.Length ? saved.Select(Clamped).ToArray() : EqualizerPreset.Flat.Gains);
        Live = new(enabled.Peek, gains.Peek);
    }

    public bool Enabled
    {
        get => enabled.Value;
        set { enabled.Value = value; Publish(); }
    }

    public IReadOnlyList<double> Gains => gains.Value;

    /// The preset the gains are set to, null when they were set by hand.
    public EqualizerPreset? Preset => EqualizerPreset.All.FirstOrDefault(preset => preset.Gains.SequenceEqual(Gains));

    public void Apply(EqualizerPreset preset) { gains.Value = preset.Gains; Publish(); }

    /// Sets one band, in half decibels.
    public void SetGain(double gain, int band)
    {
        if (band < 0 || band >= Frequencies.Length) return;
        var next = gains.Peek.ToArray();
        next[band] = Clamped(Math.Round(gain * 2, MidpointRounding.AwayFromZero) / 2);
        gains.Value = next;
        Publish();
    }

    private static double Clamped(double gain) => Math.Clamp(gain, Lowest, Highest);

    private void Publish()
    {
        settings.Set(Preferences.EqualizerEnabled, enabled.Peek);
        settings.Set(Preferences.EqualizerGains, gains.Peek);
        Live = new(enabled.Peek, gains.Peek);
    }
}

/// The equalizer's filters for one stream of audio: a low shelf, peaking filters an octave wide, and a high
/// shelf, run in series on each channel, after enough attenuation that a boost cannot clip. Its state
/// belongs to one voice; it runs on the audio thread.
public sealed class EqualizerFilter(double sampleRate, int channels)
{
    private struct Band { public double B0, B1, B2, A1, A2; public bool Active; }

    private readonly Band[] bands = new Band[Equalizer.Frequencies.Length];
    /// Two delays per band per channel (transposed direct form II).
    private readonly double[] state = new double[Equalizer.Frequencies.Length * channels * 2];
    private EqualizerSettings? configured;
    private double preamp = 1;
    private bool enabled;

    /// Runs interleaved 32-bit float audio through the filters, in place.
    public void Process(Span<float> samples, EqualizerSettings settings)
    {
        if (!ReferenceEquals(settings, configured)) Configure(settings);
        if (!enabled) return;
        for (var channel = 0; channel < channels; channel++)
        {
            var lane = channel * bands.Length * 2;
            for (var index = channel; index < samples.Length; index += channels)
            {
                var value = samples[index] * preamp;
                for (var band = 0; band < bands.Length; band++)
                {
                    ref var c = ref bands[band];
                    if (!c.Active) continue;
                    var z = lane + band * 2;
                    var output = c.B0 * value + state[z];
                    state[z] = c.B1 * value - c.A1 * output + state[z + 1];
                    state[z + 1] = c.B2 * value - c.A2 * output;
                    value = output;
                }
                samples[index] = (float)value;
            }
        }
    }

    private void Configure(EqualizerSettings settings)
    {
        var was = enabled;
        configured = settings;
        enabled = settings.Enabled && settings.Gains.Any(gain => gain != 0);
        for (var band = 0; band < bands.Length; band++) bands[band] = Coefficients(band, settings.Gains[band]);
        // As much attenuation as the largest boost, so the loudest passage stays below full scale.
        preamp = Math.Pow(10, -Math.Max(0, settings.Gains.Max()) / 20);
        if (enabled && !was) Array.Clear(state);
    }

    /// The Audio EQ Cookbook's filters (R. Bristow-Johnson): shelves at the ends, peaks between.
    private Band Coefficients(int band, double gain)
    {
        var frequency = Equalizer.Frequencies[band];
        if (gain == 0 || frequency >= sampleRate / 2 * 0.95) return default;
        var a = Math.Pow(10, gain / 40);
        var w0 = 2 * Math.PI * frequency / sampleRate;
        var (sine, cosine) = Math.SinCos(w0);
        double b0, b1, b2, a0, a1, a2;
        if (band == 0 || band == bands.Length - 1)
        {
            // Shelf slope 1.
            var root = 2 * Math.Sqrt(a) * (sine / 2 * Math.Sqrt(2));
            // The high shelf is the low one mirrored.
            var side = band == 0 ? 1 : -1;
            b0 = a * (a + 1 - side * (a - 1) * cosine + root);
            b1 = side * 2 * a * (a - 1 - side * (a + 1) * cosine);
            b2 = a * (a + 1 - side * (a - 1) * cosine - root);
            a0 = a + 1 + side * (a - 1) * cosine + root;
            a1 = side * -2 * (a - 1 + side * (a + 1) * cosine);
            a2 = a + 1 + side * (a - 1) * cosine - root;
        }
        else
        {
            // An octave wide.
            var alpha = sine / (2 * 1.41);
            b0 = 1 + alpha * a;
            b1 = -2 * cosine;
            b2 = 1 - alpha * a;
            a0 = 1 + alpha / a;
            a1 = -2 * cosine;
            a2 = 1 - alpha / a;
        }
        return new Band { B0 = b0 / a0, B1 = b1 / a0, B2 = b2 / a0, A1 = a1 / a0, A2 = a2 / a0, Active = true };
    }
}

/// Measures the decoded signal as it is played, after the equalizer. A moving position or the playing state
/// does not prove there is sound; this does.
public sealed class SignalMeter
{
    private readonly Lock gate = new();
    private double sumOfSquares;
    private long samples;

    /// The RMS level (0…1) of what was played since the last call, and how many samples it covers.
    public (double Rms, long Samples) Take()
    {
        lock (gate)
        {
            var result = (samples > 0 ? Math.Sqrt(sumOfSquares / samples) : 0, samples);
            (sumOfSquares, samples) = (0, 0);
            return result;
        }
    }

    public void Add(ReadOnlySpan<float> values)
    {
        double sum = 0;
        foreach (var value in values) sum += (double)value * value;
        lock (gate) { sumOfSquares += sum; samples += values.Length; }
    }
}
