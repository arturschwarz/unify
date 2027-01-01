namespace Unify.Tests;

/// What plays in a Sonos room, against a made-up server; and one test on a real speaker.
public class SonosTests
{
    /// A server whose speaker does what it is told at once.
    private sealed class Host : ISonosHost
    {
        public SonosState Now = new(20);
        public List<SonosItem> Items = [];
        public readonly List<string> Told = [];
        public HttpFailure? Failure;
        public string? Stopped;

        public async Task<SonosState> State(string room)
        {
            await Task.Delay(1);
            return Failure is null ? Now : throw Failure;
        }

        public async Task<SonosState> Tell(string command, string room, SonosCommand body)
        {
            await Task.Delay(1);
            if (Failure is not null) throw Failure;
            Told.Add(command);
            switch (command)
            {
                case "play":
                    Items = [.. body.Items!];
                    Now = new(Now.Volume, body.Session, Items[0].Id, "playing", body.Position, 100);
                    break;
                case "upcoming": Items = [Items[0], .. body.Items!]; break;
                case "seek": Now = Now with { Position = body.Position }; break;
                case "pause": Now = Now with { State = "paused" }; break;
                case "resume": Now = Now with { State = "playing" }; break;
                case "volume": Now = Now with { Volume = body.Volume!.Value }; break;
            }
            return Now;
        }

        public void StopNow(string room, string session) => Stopped = session;
    }

    private static readonly SonosRoom Kitchen = new("RINCON_A", "Kitchen");
    private static Music Song(int number) => new($"youtube:track:{number}", $"Song {number}", "Artist", MusicKind.Track, DurationMs: 90_000);
    private static Music[] Songs(int count) => Enumerable.Range(1, count).Select(Song).ToArray();
    private static SonosPlayback On(Host host) => new(Kitchen, host, music => Task.FromResult(music.Title), 0.02);

    [Fact]
    public Task TheQueueIsPlayedAndFollowedInTheRoom() => Ui.Run(async () =>
    {
        var host = new Host();
        var player = new Player();
        player.Restore(new(Songs(6), 0, 30, null));
        player.MoveTo(On(host));
        Assert.Equal(Kitchen, player.SonosRoom);
        // Moved while paused, it stays so.
        await Sound.Until(() => player.Volume == 0.2, "the room's volume");
        Assert.Empty(host.Told);
        player.TogglePlayPause();
        await Sound.Until(() => player.IsPlaying && host.Items.Count == 4, "the songs in line");
        Assert.Equal(["Song 1", "Song 2", "Song 3", "Song 4"], host.Items.Select(item => item.Title));
        Assert.Equal(30, player.Position);
        Assert.Null(player.Voice);

        // The room goes on by itself, two songs at once.
        host.Now = host.Now with { Item = host.Items[2].Id, Position = 1 };
        await Sound.Until(() => player.Index == 2 && host.Items.Count == 4 && host.Items[1].Title == "Song 4", "the next songs in line");
        player.AddToQueue([Song(9)]);
        await Sound.Until(() => host.Items[1].Title == "Song 9", "the added song next");

        // Paused, played and moved from elsewhere.
        host.Now = host.Now with { State = "paused", Position = 50 };
        await Sound.Until(() => !player.IsPlaying && player.Position == 50, "the pause");
        player.Seek(70);
        player.Resume();
        await Sound.Until(() => player.IsPlaying && host.Now.State == "playing" && host.Now.Position == 70, "the seek");

        // Something else takes the room; Play takes it back at the same place.
        host.Now = host.Now with { Session = null, State = null, Item = null };
        await Sound.Until(() => !player.IsPlaying, "the room taken");
        Assert.Equal(70, player.Position);
        player.Resume();
        await Sound.Until(() => player.IsPlaying, "the room back");
        Assert.Equal((70, "Song 3"), (host.Now.Position, host.Items[0].Title));

        // The last song ends.
        player.Jump(player.Queue.Count - 1);
        await Sound.Until(() => player.IsPlaying && host.Items[0].Title == "Song 6", "the last song");
        host.Now = host.Now with { State = "ended" };
        await Sound.Until(() => !player.IsPlaying, "the end");

        player.Resume();
        await Sound.Until(() => player.IsPlaying, "the last song again");
        player.LeaveSonos();
        Assert.Equal(host.Now.Session, host.Stopped);
    });

    [Fact]
    public Task TheVolumeIsTheRoomsAndThisPCsComesBack() => Ui.Run(async () =>
    {
        var host = new Host();
        var player = new Player();
        var before = player.Volume;
        player.Restore(new(Songs(2), 0, 0, null));
        player.MoveTo(On(host));
        await Sound.Until(() => player.Volume == 0.2, "the room's volume");
        player.Volume = 0.5;
        player.Volume = 0.6;
        await Sound.Until(() => host.Now.Volume == 60, "the room's new volume");
        host.Now = host.Now with { Volume = 35 };
        await Sound.Until(() => player.Volume == 0.35, "the volume set elsewhere");
        player.MoveTo(null);
        Assert.Equal(before, player.Volume);
        Assert.Null(player.SonosRoom);
    });

    [Fact]
    public Task AServerThatIsGoneIsSaidAndSkipsNoSong() => Ui.Run(async () =>
    {
        var host = new Host();
        var player = new Player();
        player.Restore(new(Songs(3), 0, 0, null));
        player.MoveTo(On(host));
        player.Resume();
        await Sound.Until(() => player.IsPlaying, "the song");
        host.Failure = new("The Sonos server does not answer.");
        await Sound.Until(() => player.Message is not null && !player.IsPlaying, "the trouble");
        host.Failure = null;
        await Sound.Until(() => player.Message is null && player.IsPlaying, "the server back");
        host.Failure = new("The Sonos server does not answer.");
        player.Next();
        await Sound.Until(() => player.Message is not null && !player.IsLoading, "the trouble again");
        await Task.Delay(1800);
        Assert.Equal(1, player.Index);
    });

    [Fact]
    public Task ASongNoLongerWantedIsNotPutOn() => Ui.Run(async () =>
    {
        var host = new Host();
        var playback = new SonosPlayback(Kitchen, host, async music => { await Task.Delay(100); return music.Title; }, 0.02);
        var player = new Player();
        player.Restore(new(Songs(2), 0, 12, null));
        player.MoveTo(playback);
        player.Resume();
        Assert.True(player.IsLoading);
        player.TogglePlayPause();
        await Task.Delay(300);
        Assert.Empty(host.Told);
        Assert.False(player.IsLoading || player.IsPlaying);
        Assert.Equal(12, player.Position);
    });

    [Fact]
    public void AddressesAndNames()
    {
        Assert.Equal("http://192.168.1.20:8674/", SonosServer.Parse(" 192.168.1.20 ")?.Base.AbsoluteUri);
        Assert.Equal("http://pi.local:9000/", SonosServer.Parse("pi.local:9000/x?y")?.Base.AbsoluteUri);
        Assert.Equal("http://pi.local/", SonosServer.Parse("http://pi.local:80")?.Base.AbsoluteUri);
        Assert.Equal("https://music.example/", SonosServer.Parse("https://music.example")?.Base.AbsoluteUri);
        Assert.Equal("http://192.168.1.20:8674/", SonosServer.Announced("192.168.1.20:8674")?.Base.AbsoluteUri);
        foreach (var elsewhere in new[] { "8.8.8.8:80", "evil.example:80", "192.168.1.20", "192.168.1.20:80/x", "" }) Assert.Null(SonosServer.Announced(elsewhere));
        Assert.Null(SonosServer.Parse(""));
        Assert.Null(SonosServer.Parse("not an address"));
        Assert.Matches("^file-[0-9a-f]{32}$", SonosAudio.Name("file:Ä b.mp3", 5, 1));
        Assert.NotEqual(SonosAudio.Name("a", 5, 1), SonosAudio.Name("a", 6, 1));
    }

    [Fact]
    public void TheServersAnswerIsRead()
    {
        byte[] Labels(params string[] names) => [.. names.SelectMany(name => (byte[])[(byte)name.Length, .. System.Text.Encoding.UTF8.GetBytes(name)]), 0];
        byte[] Answer(string text) => [0, 1, 0x84, 0, 0, 1, 0, 2, 0, 0, 0, 0, .. SonosFinder.Question[12..],
            0xC0, 12, 0, 12, 0, 1, 0, 0, 0, 10, 0, 4, 1, (byte)'x', 0xC0, 12,
            .. Labels("x", "_unify-sonos", "_tcp", "local"), 0, 16, 0, 1, 0, 0, 0, 10, 0, (byte)(text.Length + 1), (byte)text.Length, .. System.Text.Encoding.UTF8.GetBytes(text)];
        var whole = Answer("address=192.168.1.20:8674");
        Assert.Equal("http://192.168.1.20:8674/", SonosFinder.Read(whole)?.Base.AbsoluteUri);
        Assert.Null(SonosFinder.Read(Answer("address=8.8.8.8:8674")));
        Assert.Null(SonosFinder.Read(SonosFinder.Question));
        for (var length = 0; length < whole.Length; length++) Assert.Null(SonosFinder.Read(whole[..length]));
    }

    /// The server at home answers, with no address given.
    [SpeakerFact]
    public async Task TheServerIsFound()
    {
        var found = await SonosFinder.Find();
        Assert.Contains(SpeakerFactAttribute.Room!, (await found!.Rooms()).Rooms.Select(room => room.Name));
    }

    /// The file read over several connections is the one read in order. Needs the network, no account.
    [LiveFact]
    public async Task AQuickDownloadIsTheSameFile()
    {
        var folder = Directory.CreateTempSubdirectory("unify-test-").FullName;
        try
        {
            var (quick, plain) = (Path.Combine(folder, "quick"), Path.Combine(folder, "plain"));
            var clock = System.Diagnostics.Stopwatch.StartNew();
            using (var source = await YouTubeSource.Open("fa5IWHDbftI")) await source.DownloadQuickly(quick, CancellationToken.None, 0);
            Console.WriteLine($"quick: {clock.Elapsed.TotalSeconds:0.0} s");
            clock.Restart();
            using (var source = await YouTubeSource.Open("fa5IWHDbftI")) await source.Download(plain, _ => { }, CancellationToken.None);
            Console.WriteLine($"plain: {clock.Elapsed.TotalSeconds:0.0} s");
            var bytes = File.ReadAllBytes(quick);
            Assert.True(bytes.Length > 1_000_000);
            Assert.True(bytes.AsSpan().SequenceEqual(File.ReadAllBytes(plain)));
        }
        finally { Directory.Delete(folder, true); }
    }

    /// Songs found and read from YouTube Music without an account, played by a real speaker: `UNIFY_SONOS` is the
    /// server's address, `UNIFY_SONOS_ROOM` the exact name of the only room this may play in.
    [SpeakerFact]
    public Task OnARealSpeaker() => Ui.Run(async () =>
    {
        var server = SonosServer.Parse(SpeakerFactAttribute.Server!)!;
        var name = SpeakerFactAttribute.Room;
        var room = (await server.Rooms()).Rooms.Single(room => room.Name == name);
        var tracks = (await YouTubeMusic.Shared.SearchSongs("Daft Punk Get Lucky")).Take(3).ToList();
        var player = new Player();
        try
        {
            player.MoveTo(new(room, server, music => SonosAudio.HandOver(music, server)));
            player.Play(tracks, 0);
            await Sound.Until(() => player.IsPlaying && player.Position > 2, "the first song", 60);
            await Task.Delay(10_000);
            player.Seek(player.Duration - 6);
            await Sound.Until(() => player.Index == 1 && player.IsPlaying && player.Position > 2, "the next song by itself", 40);
            player.Pause();
            await Task.Delay(2000);
            Assert.False(player.IsPlaying);
            var paused = player.Position;
            player.Resume();
            await Sound.Until(() => player.IsPlaying && player.Position > paused + 1, "going on");
            player.Next();
            await Sound.Until(() => player.Index == 2 && player.IsPlaying && player.Position > 2, "the third song", 60);
            Console.WriteLine("sonos: played in " + name);
        }
        finally { player.LeaveSonos(); }
        await Task.Delay(1500);
        Assert.NotEqual("playing", (await server.State(room.Id)).State);
    });
}

public sealed class SpeakerFactAttribute : FactAttribute
{
    public static string? Server => Environment.GetEnvironmentVariable("UNIFY_SONOS");
    public static string? Room => Environment.GetEnvironmentVariable("UNIFY_SONOS_ROOM");
    public SpeakerFactAttribute() { if (Server is null || Room is null) Skip = "Plays on a real speaker: set UNIFY_SONOS and UNIFY_SONOS_ROOM."; }
}
