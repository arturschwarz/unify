using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Input;
using Avalonia.Threading;
using SkiaSharp;
using Unify;

// Draws the app's windows with made-up data, without a screen, an account or the network: for
// comparing the design with the Mac app's. Usage: Screens <folder for the pictures> [only these…]

var folder = Path.GetFullPath(args.Length > 0 ? args[0] : "screens");
var only = args.Skip(1).ToHashSet();
var data = Path.Combine(Path.GetTempPath(), "unify-screens-" + Guid.NewGuid().ToString("N"));
Directory.CreateDirectory(folder);
Directory.CreateDirectory(data);
Environment.SetEnvironmentVariable("UNIFY_DATA", data);
// Nothing here may reach a service: every request goes to a port nobody listens on.
Environment.SetEnvironmentVariable("HTTPS_PROXY", "http://127.0.0.1:9");
Environment.SetEnvironmentVariable("HTTP_PROXY", "http://127.0.0.1:9");

AppBuilder.Configure<App>().UseSkia().UseHeadless(new AvaloniaHeadlessPlatformOptions { UseHeadlessDrawing = false }).WithInterFont().SetupWithoutStarting();
var frame = new DispatcherFrame();
Dispatcher.UIThread.Post(async () =>
{
    try { await new Demo(folder, data, only).Run(); }
    catch (Exception error) { Console.WriteLine(error); Environment.ExitCode = 1; }
    finally { frame.Continue = false; }
});
Dispatcher.UIThread.PushFrame(frame);
Directory.Delete(data, true);
Environment.Exit(Environment.ExitCode);

internal sealed class Demo(string folder, string data, IReadOnlySet<string> only)
{
    private MainWindow window = null!;

    private static async Task Settle(int milliseconds = 500)
    {
        var until = DateTime.Now.AddMilliseconds(milliseconds);
        while (DateTime.Now < until)
        {
            AvaloniaHeadlessPlatform.ForceRenderTimerTick();
            await Task.Delay(12);
        }
    }

    private async Task Take(string name, TopLevel? of = null)
    {
        if (only.Count > 0 && !only.Contains(name)) return;
        await Settle();
        (of ?? window).CaptureRenderedFrame()?.Save(Path.Combine(folder, name + ".png"), new Avalonia.Media.Imaging.PngBitmapEncoderOptions());
        Console.WriteLine(name);
    }

    private string Cover(int seed)
    {
        var file = Path.Combine(data, $"cover{seed}.png");
        if (File.Exists(file)) return file;
        var random = new Random(seed * 7919);
        using var surface = SKSurface.Create(new SKImageInfo(320, 320));
        SKColor Hue(double by) => SKColor.FromHsl((float)((seed * 47 + by) % 360), 65, 50);
        using var ground = new SKPaint { Shader = SKShader.CreateLinearGradient(new(0, 0), new(320, 320), [Hue(0), Hue(60)], SKShaderTileMode.Clamp) };
        surface.Canvas.DrawRect(0, 0, 320, 320, ground);
        for (var at = 0; at < 4; at++)
        {
            using var paint = new SKPaint { Color = Hue(120 + at * 40).WithAlpha(170), IsAntialias = true };
            if (seed % 2 == 0) surface.Canvas.DrawCircle(random.Next(320), random.Next(320), 30 + random.Next(90), paint);
            else surface.Canvas.DrawRect(random.Next(260), random.Next(260), 40 + random.Next(140), 20 + random.Next(120), paint);
        }
        using var image = surface.Snapshot();
        using var png = image.Encode();
        File.WriteAllBytes(file, png.ToArray());
        return file;
    }

    private static readonly string[] Titles = ["Glass Harbour", "Afterlight", "Paper Lanterns", "Northbound", "Slow Tide", "Violet Hours", "Echo Park Motel", "Static Bloom", "Midnight Orchard", "Low Orbit",
        "Copper Rain", "Satellites", "Winter Arcade", "Soft Machine", "Wildfire Season", "Open Water", "Neon Meadow", "Halcyon Days"];
    private static readonly string[] Artists = ["Mira Vale", "The Lanterns", "Oskar Lind", "Neon Fjord", "Hollow Coast", "June Archer"];

    private Music Song(int at, string prefix) => new(prefix + at, Titles[at % Titles.Length], Artists[at % Artists.Length] + (at % 5 == 2 && prefix.StartsWith("spotify") ? ", " + Artists[(at + 2) % Artists.Length] : ""),
        MusicKind.Track, Cover(at % 12), 150_000 + at * 7_919 % 140_000, Titles[(at * 3 + 1) % Titles.Length]);

    public async Task Run()
    {
        Settings.Shared.Set(Preferences.OnboardingDone, true);
        Look.Appearance.Value = "Dark";
        Look.Apply();
        var model = Shell.Model = new AppModel();
        List<Music> spotify = Enumerable.Range(0, 60).Select(at => Song(at, "spotify:track:")).ToList(), youTube = Enumerable.Range(3, 20).Select(at => Song(at, "ytm:track:")).ToList(),
            sound = Enumerable.Range(6, 20).Select(at => Song(at, "sc:track:")).ToList();
        Music List(string id, string title, string subtitle, int cover, string? owner = null) => new(id, title, subtitle, MusicKind.Playlist, Cover(cover), Owner: owner);
        model.SpotifyUser = "demo";
        model.SpotifyProfile = new("demo", "Demo Listener", Cover(21));
        model.SpotifyPlaylists = [List("spotify:playlist:1", "Late Night Drive", "42 songs", 1, "demo"), List("spotify:playlist:2", "Daily Mix 1", "50 songs", 2, "spotify"), List("spotify:playlist:3", "Sunday Coffee", "31 songs", 3, "demo"),
            List("spotify:playlist:4", "Focus", "87 songs", 4, "demo"), List("spotify:playlist:5", "Discover Weekly", "30 songs", 5, "spotify")];
        model.YouTubeAccountInfo = new("Demo Listener", "@demo");
        model.YouTubePlaylists = [List("ytm:playlist:LM", "Liked Music", "120 songs", 6), List("ytm:playlist:b", "Live Sessions", "18 songs", 7)];
        model.SoundCloudAccount = new(1, "demo", "demo");
        model.SoundCloudPlaylists = [List("sc:playlist:1", "Mixtapes", "12 songs", 8)];
        foreach (var source in new[] { MusicSource.Spotify, MusicSource.YoutubeMusic, MusicSource.SoundCloud })
            model.SetLikes(source, spotify.Concat(youTube).Concat(sound).Where((song, at) => song.Source == source && at % 3 == 0).Select(song => song.Id));
        for (var at = 0; at < 60; at++) model.History.Record(at % 4 == 0 ? youTube[at % 9] : spotify[at * at % 14], at % 3 == 0 ? model.SpotifyPlaylists[at % 3] : null);
        var road = model.CreateLocalPlaylist("Road Trip", [.. spotify.Take(6), .. youTube.Take(5), .. sound.Take(5)], opening: false);
        model.CreateLocalPlaylist("Kitchen Radio", youTube.Take(4).ToList(), opening: false);
        Player.Shared.Restore(new([.. spotify.Take(14)], 2, 74, model.SpotifyPlaylists[0]));

        window = new MainWindow { Width = 1280, Height = 800 };
        window.Show();
        await Settle(1200);
        await Take("home");
        model.Open(SidebarItem.Of(road.Music));
        await Take("playlist");
        model.Open(SidebarItem.Settings);
        await Take("settings");
        model.Open(SidebarItem.Accounts);
        await Take("accounts");
        model.Open(SidebarItem.Search);
        await Take("search");
        model.NowPlayingShown = true;
        await Settle(900);
        await Take("now-playing");
        model.NowPlayingShown = false;
        await Settle(600);
        model.Open(SidebarItem.Of(road.Music));
        model.AddingToPlaylist = new([spotify[1]]);
        await Take("add");
        model.AddingToPlaylist = null;
        model.CreatingPlaylist = true;
        await Take("new-playlist");
        model.CreatingPlaylist = false;
        model.PlaylistToRemove = road.Music;
        await Take("delete");
        model.PlaylistToRemove = null;
        var release = new UnifyRelease("9.0.0", "", "", "");
        Updater.Shared.State = new UpdateState.Available(release);
        await Take("update");
        Updater.Shared.State = new UpdateState.Downloading(release);
        Updater.Shared.Fraction = 0.6;
        await Take("update-downloading");
        Updater.Shared.State = new UpdateState.Ready(release, "");
        Updater.Shared.Changelog = ("9.0.0", "- **Follow your downloads.** Click a playlist's download icon while it downloads to see how far it has got and which songs are on their way.\n- **A second thing.** Shorter.");
        await Take("changelog");
        Updater.Shared.Changelog = null;
        await Take("update-ready");
        Updater.Shared.State = null;
        model.VideoFullScreen = true;
        await Settle(400);
        await Take("full-screen");
        model.VideoFullScreen = false;
        var tray = new TrayPlayer();
        tray.Show();
        await Take("tray", tray);
        tray.Hide();
        Look.Appearance.Value = "Light";
        Look.Apply();
        await Take("playlist-light");
        model.Open(SidebarItem.Home);
        await Take("home-light");
        window.Width = 900; window.Height = 560;
        await Take("smallest");
        window.Width = 1280; window.Height = 800;
        Look.Appearance.Value = "Dark";
        Look.Apply();
        model.ShowOnboarding();
        await Settle(900);
        for (var page = 1; page <= 4; page++)
        {
            await Take("introduction-" + page);
            window.KeyPressQwerty(PhysicalKey.Enter, RawInputModifiers.None);
            await Settle(600);
        }
    }
}
