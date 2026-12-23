namespace Unify.Tests;

/// The equalizer's filters and settings, checked on sine waves made here.
public class EqualizerTests : FolderTest
{
    private const int Rate = 44_100;

    /// The level of one second of a sine after the filter over its level before, in decibels, measured on
    /// the second half, once the filters settled.
    private static double Gain(double frequency, double[] gains, bool enabled = true, int channels = 2)
    {
        var samples = new float[Rate * channels];
        for (var at = 0; at < samples.Length; at++) samples[at] = (float)(0.5 * Math.Sin(2 * Math.PI * frequency * (at / channels) / Rate));
        double Level() => Math.Sqrt(samples.Skip(samples.Length / 2).Average(value => (double)value * value));
        var before = Level();
        new EqualizerFilter(Rate, channels).Process(samples, new(enabled, gains));
        return 20 * Math.Log10(Level() / before);
    }

    private static double[] Only(int band, double gain) { var gains = new double[10]; gains[band] = gain; return gains; }
    private static void Near(double expected, double actual, double within = 0.5) => Assert.InRange(actual, expected - within, expected + within);

    [Fact]
    public void BandsAreShaped()
    {
        Near(0, Gain(1000, new double[10]), 1e-4);
        Near(0, Gain(1000, Only(5, 12), enabled: false), 1e-4);
        // The whole signal is lowered by the largest boost, so the boosted band ends where it was.
        Near(0, Gain(1000, Only(5, 6)));
        Near(-6, Gain(125, Only(5, 6)));
        Near(-6, Gain(8000, Only(5, 6)));
        Near(-9, Gain(250, Only(3, -9)));
        Near(-9, Gain(250, Only(3, -9), channels: 1));
        Near(0, Gain(4000, Only(3, -9)));
        var ends = Only(0, -10);
        ends[9] = -10;
        Assert.True(Gain(20, ends) < -7 && Gain(18_000, ends) < -7);
        Near(0, Gain(1000, ends));
    }

    [Fact]
    public void SettingsAreKeptAndPresetsRecognised()
    {
        var settings = new Settings(() => In("s.json"));
        var equalizer = new Equalizer(settings);
        Assert.False(equalizer.Enabled);
        Assert.Equal(EqualizerPreset.Flat, equalizer.Preset);
        equalizer.Apply(EqualizerPreset.All[1]);
        equalizer.Enabled = true;
        Assert.Equal(EqualizerPreset.All[1], equalizer.Preset);
        equalizer.SetGain(30, 9);
        equalizer.SetGain(-3.3, 0);
        Assert.Equal((12, -3.5), (equalizer.Gains[9], equalizer.Gains[0]));
        Assert.Null(equalizer.Preset);
        Assert.True(equalizer.Live.Enabled);
        Assert.Equal(equalizer.Gains, equalizer.Live.Gains);
        settings.Flush();
        var again = new Equalizer(new Settings(() => In("s.json")));
        Assert.True(again.Enabled);
        Assert.Equal(equalizer.Gains, again.Gains);
    }
}
