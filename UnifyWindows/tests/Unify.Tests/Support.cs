using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Headless;
using Avalonia.Threading;

// One UI thread, one player: nothing runs side by side.
[assembly: CollectionBehavior(DisableTestParallelization = true)]

namespace Unify.Tests;

/// The app's UI thread without a screen. Tests of anything that belongs to it run there.
public static class Ui
{
    [ModuleInitializer]
    internal static void KeepAwayFromTheAppsData() => AppFiles.Testing = true;

    private static readonly Lazy<Dispatcher> Dispatcher = new(() =>
    {
        var ready = new TaskCompletionSource<Dispatcher>();
        new Thread(() =>
        {
            AppBuilder.Configure<App>().UseSkia().UseHeadless(new AvaloniaHeadlessPlatformOptions { UseHeadlessDrawing = false }).WithInterFont().SetupWithoutStarting();
            ready.SetResult(Avalonia.Threading.Dispatcher.UIThread);
            Avalonia.Threading.Dispatcher.UIThread.MainLoop(CancellationToken.None);
        }) { IsBackground = true, Name = "UI" }.Start();
        return ready.Task.Result;
    });

    public static async Task Run(Func<Task> body) => await Dispatcher.Value.InvokeAsync(body);
    public static Task Run(Action body) => Run(() => { body(); return Task.CompletedTask; });
}

/// A folder of the test's own, deleted after it.
public abstract class FolderTest : IDisposable
{
    protected readonly string Folder = Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), "unify-test-" + Guid.NewGuid().ToString("N"))).FullName;
    protected string In(params string[] names) => Path.Combine([Folder, .. names]);
    public virtual void Dispose() { try { Directory.Delete(Folder, true); } catch { } }

    protected AppModel NewModel() => new(new ListeningHistory(In("history.json")), new LocalPlaylists(In("playlists.json")), In("library.json"));

    protected static Music Track(string id, string artist = "Artist", int seconds = 200) => new(id, id, artist, MusicKind.Track, DurationMs: seconds * 1000);
    protected static Music Playlist(string id, string? title = null) => new(id, title ?? id, "", MusicKind.Playlist);
}

public static class Make
{
    public static JsonObject Json(string text) => JsonNode.Parse(text)!.AsObject();
    /// The same from an anonymous object.
    public static JsonObject Json(object value) => System.Text.Json.JsonSerializer.SerializeToNode(value)!.AsObject();
    /// A `runs` text.
    public static object Runs(params string[] texts) => new { runs = texts.Select(text => new { text }).ToArray() };
    public static DateTimeOffset At(double seconds) => DateTimeOffset.UnixEpoch.AddMilliseconds(seconds * 1000);
    public static string[] Ids(this IEnumerable<Music> music) => music.Select(item => item.Id).ToArray();
    public static string[] Titles(this IEnumerable<Music> music) => music.Select(item => item.Title).ToArray();

    /// An AAC file of a sine at [hertz], as downloads are.
    public static string Tone(string file, double hertz, double seconds, params string[] more)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        FFmpeg(["-f", "lavfi", "-i", FormattableString.Invariant($"aevalsrc=0.4*sin(2*PI*{hertz}*t)|0.4*sin(2*PI*{hertz}*t):s=44100:d={seconds}"), .. more, "-c:a", "aac", "-b:a", "128k", file]);
        return file;
    }

    public static void FFmpeg(IEnumerable<string> arguments)
    {
        var tool = File.Exists("/opt/homebrew/bin/ffmpeg") ? "/opt/homebrew/bin/ffmpeg" : "ffmpeg";
        using var process = Process.Start(new ProcessStartInfo(tool, ["-v", "error", "-y", .. arguments]) { RedirectStandardError = true })!;
        var error = process.StandardError.ReadToEnd();
        process.WaitForExit();
        Assert.True(process.ExitCode == 0, error);
    }
}

/// Checks on what is heard: the decoded signal, not a moving position.
public static class Sound
{
    public static async Task Until(Func<bool> condition, string what, double seconds = 15)
    {
        var clock = Stopwatch.StartNew();
        while (!condition())
        {
            Assert.True(clock.Elapsed.TotalSeconds < seconds, $"{what}: not within {seconds} s");
            await Task.Delay(20);
        }
    }

    public static async Task Playing(Player player, Music track, double seconds = 15)
    {
        await Until(() =>
        {
            Assert.True(player.Message is null, $"{track.Title}: {player.Message}");
            return player.Current == track && player.IsPlaying && !player.IsLoading && player.Voice?.Position > 0.5;
        }, track.Title + " starts", seconds);
    }

    public static async Task Heard(Player player, string label, double least = 0.05)
    {
        await Task.Delay(500);
        player.Meter.Take();
        await Task.Delay(1500);
        var (rms, samples) = player.Meter.Take();
        Console.WriteLine($"sound: {label}: rms={rms:0.000} samples={samples} position={player.Position:0.0}");
        Assert.True(samples > 44_100, $"{label}: {samples} samples were played");
        Assert.True(rms > least, $"{label}: silence (rms {rms})");
    }
}
