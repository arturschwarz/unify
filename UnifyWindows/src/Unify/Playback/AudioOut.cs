using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using SDL;
using static SDL.SDL3;

namespace Unify;

/// The way out of the PC for everything Unify plays: one stream to the chosen device, or to Windows' own
/// choice, which it then follows. It rests while nothing plays, so the PC can sleep.
public sealed unsafe class AudioOut
{
    public static readonly AudioOut Shared = new();

    private readonly Lock gate = new();
    private AudioVoice[] voices = [];
    private SDL_AudioStream* stream;
    private string? device;
    private bool running;
    private int quiet;
    private float[] mix = [], scratch = [];
    private GCHandle self;

    private AudioOut()
    {
        // Named for the volume mixer. Playing goes on with the window in the background.
        SDL_SetHint(SDL_HINT_AUDIO_DEVICE_APP_ICON_NAME, "Unify"u8);
        SDL_SetAppMetadata("Unify"u8, null, "de.arturschwarz.unify"u8);
        SDL_Init(SDL_InitFlags.SDL_INIT_AUDIO);
        self = GCHandle.Alloc(this);
    }

    internal void Add(AudioVoice voice) { lock (gate) voices = [.. voices, voice]; }
    internal void Remove(AudioVoice voice) { lock (gate) voices = voices.Where(other => other != voice).ToArray(); }

    /// The device sound goes to, by name; null follows Windows.
    public string? Device
    {
        get => device;
        set
        {
            lock (gate)
            {
                if (device == value) return;
                device = value;
                Close();
            }
            if (voices.Any(voice => voice.Sounding)) Wake();
        }
    }

    /// Starts the output for a voice that begins to play.
    internal void Wake()
    {
        lock (gate)
        {
            quiet = 0;
            if (stream == null) Open();
            if (running || stream == null) return;
            running = SDL_ResumeAudioStreamDevice(stream);
        }
    }

    private void Open()
    {
        var spec = new SDL_AudioSpec { format = SDL_AudioFormat.SDL_AUDIO_F32LE, channels = AudioDecoder.Channels, freq = AudioDecoder.Rate };
        var chosen = Devices().Where(entry => entry.Name == device).Select(entry => (SDL_AudioDeviceID?)entry.Id).FirstOrDefault();
        stream = SDL_OpenAudioDeviceStream(chosen ?? SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, &Fill, GCHandle.ToIntPtr(self));
        if (stream == null && chosen is not null)
            stream = SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, &Fill, GCHandle.ToIntPtr(self));
        if (stream == null) Log.Note("no audio output: " + SDL_GetError());
        running = false;
    }

    private void Close()
    {
        if (stream != null) SDL_DestroyAudioStream(stream);
        stream = null;
        running = false;
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    private static void Fill(nint state, SDL_AudioStream* stream, int additional, int total)
    {
        try { ((AudioOut)GCHandle.FromIntPtr(state).Target!).Fill(stream, additional); } catch { }
    }

    private void Fill(SDL_AudioStream* target, int bytes)
    {
        var length = bytes / sizeof(float) / AudioDecoder.Channels * AudioDecoder.Channels;
        if (length <= 0) return;
        if (mix.Length < length) (mix, scratch) = (new float[length], new float[length]);
        var output = mix.AsSpan(0, length);
        output.Clear();
        var sounding = false;
        foreach (var voice in voices)
        {
            sounding |= voice.Sounding;
            voice.Mix(output, scratch);
        }
        // Two songs overlapping, or a full boost, stay within what the device can play.
        foreach (ref var value in output) value = Math.Clamp(value, -1, 1);
        fixed (float* data = output) SDL_PutAudioStreamData(target, (nint)data, length * sizeof(float));
        quiet = sounding ? 0 : quiet + length / AudioDecoder.Channels;
        if (quiet > AudioDecoder.Rate) ThreadPool.QueueUserWorkItem(_ => Rest());
    }

    /// Stops the device after a second without sound.
    private void Rest()
    {
        lock (gate)
        {
            if (!running || stream == null || voices.Any(voice => voice.Sounding)) return;
            SDL_PauseAudioStreamDevice(stream);
            running = false;
        }
    }

    /// The output devices there are now.
    public static List<(SDL_AudioDeviceID Id, string Name)> Devices()
    {
        _ = Shared;
        var result = new List<(SDL_AudioDeviceID, string)>();
        int count;
        var ids = SDL_GetAudioPlaybackDevices(&count);
        if (ids == null) return result;
        for (var index = 0; index < count; index++)
            if (SDL_GetAudioDeviceName(ids[index]) is { Length: > 0 } name) result.Add((ids[index], name));
        SDL_free(ids);
        return result;
    }

    /// The name of the device Windows' sound settings have chosen, as far as SDL tells.
    public static string? DefaultName()
    {
        _ = Shared;
        return SDL_GetAudioDeviceName(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK) is { Length: > 0 } name ? name : null;
    }

    public void Shutdown()
    {
        lock (gate) Close();
    }
}

/// A device the PC can play sound through. SDL numbers devices anew at each launch, so one is known by its
/// name, as Windows' sound settings show it.
public sealed record AudioOutput(string Name)
{
    /// An icon for the kind of device, as its name tells it.
    public string Symbol
    {
        get
        {
            bool Has(params string[] words) => words.Any(word => Name.Contains(word, StringComparison.OrdinalIgnoreCase));
            return Has("headphone", "headset", "airpods", "buds", "earphone", "kopfhörer") ? "headphones"
                : Has("hdmi", "displayport", "display audio", "high definition audio", " tv") && !Has("speaker", "lautsprecher", "realtek") ? "tv"
                : "hifispeaker";
        }
    }
}

/// The PC's output devices, kept up to date as devices come and go.
public sealed class AudioOutputs
{
    public static readonly AudioOutputs Shared = new();

    private readonly State<IReadOnlyList<AudioOutput>> devices = new([]);
    private readonly State<string?> systemDefault = new(null);

    private AudioOutputs() { }

    public IReadOnlyList<AudioOutput> Devices => devices.Value;
    /// The output the sound settings have chosen.
    public string? SystemDefault => systemDefault.Value;

    /// Looks for devices every other second from now on.
    public void Start()
    {
        Refresh();
        var timer = new Avalonia.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
        timer.Tick += (_, _) => Refresh();
        timer.Start();
    }

    public void Refresh()
    {
        var found = AudioOut.Devices().Select(entry => new AudioOutput(entry.Name)).Distinct().ToList();
        if (!found.SequenceEqual(devices.Peek)) devices.Value = found;
        systemDefault.Value = AudioOut.DefaultName();
        // A device chosen for Unify that is gone (headphones switched off): the PC's choice again.
        if (Player.Shared.OutputDevice is { } chosen && found.All(device => device.Name != chosen)) Player.Shared.OutputDevice = null;
    }
}
