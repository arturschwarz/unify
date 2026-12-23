namespace Unify;

/// One song playing: it is decoded on a thread of its own, some seconds ahead, and mixed into the output on
/// the audio thread. Its events come on a thread of its own.
public sealed class AudioVoice : IDisposable
{
    private const int Capacity = AudioDecoder.Rate * AudioDecoder.Channels * 4;

    private readonly Func<CancellationToken, MediaInput> open;
    private readonly SignalMeter meter;
    private readonly IDisposable? source;
    private readonly EqualizerFilter filter = new(AudioDecoder.Rate, AudioDecoder.Channels);
    private readonly object gate = new();
    private readonly CancellationTokenSource disposed = new();
    private readonly float[] ring = new float[Capacity];
    private int start, count;
    /// The time of the first sample in the ring.
    private double time;
    private double? seekTo;
    private Action? seekDone;
    private bool playing, decodedAll, ended;
    private float gain;
    private volatile float volume = 1;

    /// Played to its end.
    public event Action? Ended;
    /// Cannot be played, or not any further, with why.
    public event Action<string>? Failed;

    /// [source] is what [open] reads from, if it has to be let go of with the voice.
    public AudioVoice(Func<CancellationToken, MediaInput> open, SignalMeter meter, IDisposable? source = null)
    {
        (this.open, this.meter, this.source) = (open, meter, source);
        AudioOut.Shared.Add(this);
        new Thread(Decode) { IsBackground = true, Name = "Unify decoder" }.Start();
    }

    /// The file's own length in seconds; 0 until it is known.
    public double Duration { get; private set; }
    /// Whether there is sound to play at once.
    public bool Ready { get; private set; }
    public float Volume { get => volume; set => volume = value; }
    /// Whether it plays, or will as soon as there is sound.
    public bool Playing { get { lock (gate) return playing; } }
    public double Position { get { lock (gate) return seekTo ?? time; } }

    public void Play()
    {
        lock (gate) playing = true;
        AudioOut.Shared.Wake();
    }

    public void Pause() { lock (gate) playing = false; }

    /// Moves to [seconds]; [done] is called once there is sound from there, unless another seek comes first.
    public void Seek(double seconds, Action? done = null)
    {
        lock (gate)
        {
            seekTo = Math.Max(0, seconds);
            seekDone = done;
            // The old place is not heard any longer.
            count = 0;
            (ended, decodedAll) = (false, false);
            Monitor.PulseAll(gate);
        }
    }

    // Decoding

    private void Decode()
    {
        try
        {
            using var input = open(disposed.Token);
            using var decoder = new AudioDecoder(input);
            Duration = input.Duration;
            var from = 0.0;
            var first = true;
            while (true)
            {
                double? target = null;
                lock (gate)
                {
                    while (!disposed.IsCancellationRequested && seekTo is null && (decodedAll || count > Capacity / 2)) Monitor.Wait(gate);
                    if (disposed.IsCancellationRequested) return;
                    if (seekTo is { } wanted) target = wanted;
                }
                if (target is { } place)
                {
                    decoder.SeekTo(place);
                    from = place;
                }
                var samples = decoder.Next(out var at);
                // Decoding starts at or before the place sought: what comes before it is left out.
                while (!samples.IsEmpty && at + samples.Length / (double)AudioDecoder.Channels / AudioDecoder.Rate <= from)
                {
                    if (disposed.IsCancellationRequested) return;
                    samples = decoder.Next(out at);
                }
                if (!samples.IsEmpty && at < from)
                {
                    samples = samples[Math.Min(samples.Length, (int)((from - at) * AudioDecoder.Rate) * AudioDecoder.Channels)..];
                    at = from;
                }
                Action? done = null;
                lock (gate)
                {
                    // Another seek came meanwhile: these samples are of the old place.
                    if (seekTo != target) continue;
                    if (target is not null || first)
                    {
                        (start, count, time) = (0, 0, samples.IsEmpty ? from : at);
                        seekTo = null;
                        (done, seekDone) = (seekDone, null);
                        first = false;
                    }
                    if (samples.IsEmpty) decodedAll = true;
                    else Write(samples);
                    Ready = true;
                }
                done?.Invoke();
                // From here on a gap in the times is not one in the samples.
                from = 0;
            }
        }
        catch (OperationCanceledException) when (disposed.IsCancellationRequested) { }
        catch (Exception error)
        {
            if (disposed.IsCancellationRequested) return;
            lock (gate) playing = false;
            Log.Note("playback failed: " + error.GetType().Name + ", " + error.Message);
            Failed?.Invoke(error is Failure ? error.Message : "The audio could not be read.");
        }
    }

    private void Write(ReadOnlySpan<float> samples)
    {
        // Half the ring is free whenever a frame is decoded, far more than one holds.
        var end = (start + count) % Capacity;
        var head = Math.Min(samples.Length, Capacity - end);
        samples[..head].CopyTo(ring.AsSpan(end));
        samples[head..].CopyTo(ring);
        count += samples.Length;
    }

    // Playing

    /// Whether the output has something to do for it.
    internal bool Sounding { get { lock (gate) return playing && !ended || gain > 0 && count > 0; } }

    /// Adds its next samples to [output], on the audio thread. [scratch] is as long as [output].
    internal void Mix(Span<float> output, Span<float> scratch)
    {
        var finished = false;
        int taken;
        float from, to;
        lock (gate)
        {
            to = playing ? volume : 0;
            from = gain;
            if (!playing && from == 0 || seekTo is not null) { gain = 0; return; }
            taken = Math.Min(output.Length, count);
            var head = Math.Min(taken, Capacity - start);
            ring.AsSpan(start, head).CopyTo(scratch);
            ring.AsSpan(0, taken - head).CopyTo(scratch[head..]);
            start = (start + taken) % Capacity;
            count -= taken;
            time += taken / (double)AudioDecoder.Channels / AudioDecoder.Rate;
            gain = taken == 0 ? 0 : to;
            if (count == 0 && decodedAll && !ended && playing) finished = ended = true;
            if (finished) playing = false;
            if (count < Capacity / 2) Monitor.PulseAll(gate);
        }
        if (taken > 0)
        {
            var samples = scratch[..taken];
            filter.Process(samples, Equalizer.Shared.Live);
            meter.Add(samples);
            // The volume moves evenly within the block, so a change of it is not heard as a click.
            var step = (to - from) / (taken / AudioDecoder.Channels);
            var level = from;
            for (var index = 0; index < taken; index += AudioDecoder.Channels)
            {
                level += step;
                output[index] += samples[index] * level;
                output[index + 1] += samples[index + 1] * level;
            }
        }
        if (finished) ThreadPool.QueueUserWorkItem(_ => Ended?.Invoke());
    }

    public void Dispose()
    {
        if (disposed.IsCancellationRequested) return;
        AudioOut.Shared.Remove(this);
        disposed.Cancel();
        lock (gate) { playing = false; Monitor.PulseAll(gate); }
        source?.Dispose();
    }
}
