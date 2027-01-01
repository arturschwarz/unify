using System.Text.Json;
using System.Text.Json.Nodes;

namespace Unify;

/// The names of the app's settings.
public static class Preferences
{
    /// Whether YouTube Music tracks show their music video by default, loaded as they play.
    public const string VideoByDefault = "player.videoByDefault";
    public const string SortOrders = "library.sortOrders";
    /// The order of the sidebar's sections, as the names of `SidebarSection`.
    public const string SidebarSections = "sidebar.sections";
    /// The sidebar's width, as last left by the user.
    public const string SidebarWidth = "sidebar.width";
    /// Whether a refused stream is asked again with proof-of-origin tokens. Off: against a flagged
    /// connection it did not lift YouTube's bot check, and each try costs more requests.
    public const string PoTokens = "youtube.poTokens";
    public const string Appearance = "appearance";
    public const string EqualizerEnabled = "equalizer.enabled";
    public const string EqualizerGains = "equalizer.gains";
    /// Whether the song that was playing when Unify quit plays on by itself at the next launch.
    public const string ResumeAtLaunch = "player.resumeAtLaunch";
    /// How many seconds the end of a song and the start of the next overlap; 0 for none.
    public const string Crossfade = "player.crossfade";
    /// Whether Unify stays in the system tray and plays on when its window is closed. On unless turned off.
    public const string RunsInBackground = "app.runsInBackground";
    /// Whether a new version is downloaded by itself, ready for a restart. Off unless turned on.
    public const string DownloadsUpdates = "update.automatic";
    public const string OnboardingDone = "onboarding.done";
    /// The main window's place and size when it was last closed.
    public const string Window = "window";
}

/// The app's settings, in one JSON file (what UserDefaults is on the Mac). Safe from any thread; changes
/// are written a moment later, together.
public sealed class Settings
{
    public static readonly Settings Shared = new(() => AppFiles.PathOf("settings.json"));

    private readonly Func<string> file;
    private readonly Lock gate = new();
    private JsonObject? values;
    private Timer? saving;

    public Settings(Func<string> file) => this.file = file;

    private JsonObject Values => values ??= AppFiles.Read<JsonObject>(file()) ?? [];

    public T? Get<T>(string key, T? fallback = default)
    {
        lock (gate)
        {
            try { return Values[key] is { } node ? node.Deserialize<T>(AppFiles.Json) : fallback; }
            catch { return fallback; }
        }
    }

    public bool Has(string key) { lock (gate) return Values[key] is not null; }

    /// Keeps [value], or forgets the setting when it is null.
    public void Set<T>(string key, T? value)
    {
        lock (gate)
        {
            if (value is null) Values.Remove(key);
            else Values[key] = JsonSerializer.SerializeToNode(value, AppFiles.Json);
            saving ??= new Timer(_ => Flush());
            saving.Change(300, Timeout.Infinite);
        }
    }

    /// Writes what has changed now: also when the app quits.
    public void Flush()
    {
        lock (gate)
        {
            if (saving is null) return;
            saving.Dispose();
            saving = null;
            AppFiles.Write(file(), Values);
        }
    }
}

/// A setting the views follow.
public sealed class Setting<T>(string key, T fallback)
{
    private readonly State<T> state = new(Settings.Shared.Get(key, fallback)!);

    public T Value
    {
        get => state.Value;
        set
        {
            if (EqualityComparer<T>.Default.Equals(state.Peek, value)) return;
            Settings.Shared.Set(key, value);
            state.Value = value;
        }
    }
}

/// The settings shown on the Settings page.
public static class Prefs
{
    public static readonly Setting<bool> VideoByDefault = new(Preferences.VideoByDefault, false);
    public static readonly Setting<bool> ResumeAtLaunch = new(Preferences.ResumeAtLaunch, false);
    public static readonly Setting<bool> RunsInBackground = new(Preferences.RunsInBackground, true);
    public static readonly Setting<bool> DownloadsUpdates = new(Preferences.DownloadsUpdates, false);
    public static readonly Setting<double> Crossfade = new(Preferences.Crossfade, 0);
}
