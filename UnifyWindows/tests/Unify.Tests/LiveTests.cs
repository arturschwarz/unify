using System.Diagnostics;

namespace Unify.Tests;

public sealed class LiveFactAttribute : FactAttribute
{
    public LiveFactAttribute() { if (Environment.GetEnvironmentVariable("UNIFY_LIVE") != "1") Skip = "Live tests are opt-in: set UNIFY_LIVE=1."; }
}

/// Runs against the real services, without any account. The playback tests measure the decoded signal: a
/// moving position is no proof of sound.
public class LiveTests : FolderTest
{
    private static void Say(string text) => Console.WriteLine("live: " + text);

    private static Task With(Func<Player, Task> body) => Ui.Run(async () =>
    {
        var player = Player.Shared;
        var mode = player.RepeatMode;
        player.Volume = 0;
        player.RepeatMode = RepeatMode.Off;
        try { await body(player); }
        finally { player.Pause(); player.RepeatMode = mode; Prefs.Crossfade.Value = 0; }
    });

    private static async Task<Music[]> Two()
    {
        var found = (await YouTubeMusic.Shared.Search("Daft Punk Get Lucky")).Where(track => track.DurationMs > 90_000).Take(2).ToArray();
        Assert.Equal(2, found.Length);
        return found;
    }

    private static void Near(double expected, double actual, double within) => Assert.InRange(actual, expected - within, expected + within);

    [LiveFact]
    public async Task SpotifyClientTokenWithoutAccount() => Say("client token domains " + string.Join(", ", (await SpotifySession.Shared.ClientTokenDomains()).Order()));

    [LiveFact]
    public async Task ASpotifyTrackFindsItsYouTubeMusicMatch()
    {
        var query = new MatchQuery("spotify:track:live-" + Guid.NewGuid(), "Get Lucky (feat. Pharrell Williams and Nile Rodgers)", "Daft Punk, Pharrell Williams, Nile Rodgers", 369_626, "Random Access Memories");
        var match = await TrackMatcher.Resolve(query);
        TrackMatcher.Forget(query.Key);
        Assert.NotNull(match);
        Say("match " + match);
    }

    [LiveFact]
    public Task YouTubeSignalAfterSeekAndAcrossTransition() => With(async player =>
    {
        var tracks = await Two();
        player.Play(tracks, 0);
        await Sound.Playing(player, tracks[0], 30);
        Near(tracks[0].DurationMs / 1000.0, player.Duration, 2);
        var far = Math.Round(player.Duration * 0.6);
        player.Seek(far);
        for (var at = 0; at < 40; at++) { Assert.True(player.Position >= far - 0.1); await Task.Delay(50); }
        await Sound.Heard(player, $"after a seek to {far} s", 0.01);
        player.Seek(player.Duration - 4);
        await Sound.Playing(player, tracks[1], 30);
        await Sound.Heard(player, "in the next song", 0.01);
        Near(tracks[1].DurationMs / 1000.0, player.Duration, 2);
    });

    [LiveFact]
    public Task ALongTrackStartsQuicklyWithSoundAfterASeek() => With(async player =>
    {
        var track = (await YouTubeMusic.Shared.Search("1 hour relaxing piano music")).First(found => found.Id.StartsWith(YouTubeIds.Track) && found.DurationMs >= 3_600_000);
        var clock = Stopwatch.StartNew();
        player.Play([track], 0);
        await Sound.Playing(player, track, 60);
        Say($"{track.Title}, {track.DurationMs / 60_000} min: playing after {clock.Elapsed.TotalSeconds:0.0} s");
        Assert.True(clock.Elapsed.TotalSeconds < 15);
        await Sound.Heard(player, "at the start of a long song", 0.001);
        var far = Math.Round(player.Duration * 0.8);
        player.Seek(far);
        clock.Restart();
        await Sound.Until(() => player.Position > far + 0.5, "the seek", 20);
        Say($"seek to {far} s after {clock.Elapsed.TotalSeconds:0.0} s");
        await Sound.Heard(player, "after a seek in a long song", 0.001);
    });

    [LiveFact]
    public Task CrossfadeAndRepeatOverTheNetwork() => With(async player =>
    {
        var tracks = await Two();
        Prefs.Crossfade.Value = 4;
        player.Play(tracks, 0);
        await Sound.Playing(player, tracks[0], 30);
        player.Seek(player.Duration - 26);
        await Sound.Until(() => player.Current == tracks[1], "the next song takes over", 35);
        Assert.True(player.Crossfading);
        await Sound.Heard(player, "while both songs play", 0.005);
        await Sound.Until(() => !player.Crossfading, "the fade ends");
        await Sound.Heard(player, "after the first faded out", 0.01);
        Prefs.Crossfade.Value = 0;
        player.RepeatMode = RepeatMode.All;
        player.Seek(player.Duration - 4);
        await Sound.Playing(player, tracks[0], 30);
        await Sound.Heard(player, "Repeat All, back at the first", 0.005);
    });

    private static async Task<(Music Track, SoundCloudStream Stream)> Cloud()
    {
        foreach (var candidate in (await SoundCloud.Shared.SearchTracks("lofi hip hop beat", 20)).Where(track => track.DurationMs > 60_000))
            try { return (candidate, await SoundCloud.Shared.Stream(long.Parse(candidate.Id[SoundCloudIds.Track.Length..]))); } catch (SoundCloudFailure) { }
        throw new Xunit.Sdk.XunitException("No SoundCloud track among the results could be opened.");
    }

    [LiveFact]
    public Task SoundCloudPlaysWithSoundAfterASeek() => With(async player =>
    {
        var (track, stream) = await Cloud();
        Say($"SoundCloud {(stream.Hls ? "HLS" : "file")} {stream.MimeType}: {track.Title}");
        player.Play([track], 0);
        await Sound.Playing(player, track, 30);
        Near(track.DurationMs / 1000.0, player.Duration, 2);
        await Sound.Heard(player, "SoundCloud from the start", 0.002);
        player.Seek(30);
        await Sound.Until(() => player.Position > 30.5, "the seek", 20);
        await Sound.Heard(player, "SoundCloud after a seek", 0.005);
    });

    [LiveFact]
    public Task DownloadedFilesPlayWithSound() => With(async player =>
    {
        var list = Playlist("local:playlist:live");
        try
        {
            foreach (var song in new[] { (await Two())[0], (await Cloud()).Track })
            {
                var clock = Stopwatch.StartNew();
                var last = 0.0;
                var made = await TrackDownloader.Download(song, Folder, share => last = share, CancellationToken.None);
                Say($"downloaded {song.Source.Label()} as {made.File}, {made.Bytes} bytes in {clock.Elapsed.TotalSeconds:0.0} s, progress {last:0.00}");
                Assert.True(made.Bytes > 500_000);
                Downloads.Shared.Adopt(In(made.File), song, list);
                player.Play([song], 0);
                await Sound.Playing(player, song);
                Near(song.DurationMs / 1000.0, player.Duration, 3);
                player.Seek(Math.Round(player.Duration * 0.6));
                await Sound.Heard(player, song.Source.Label() + " download after a seek", 0.005);
            }
        }
        finally { Downloads.Shared.Remove(list.Id); }
    });

    [LiveFact]
    public async Task HomeNewReleasesAndArtistPages()
    {
        var home = await YouTubeMusic.Shared.HomeShelves();
        Assert.NotEmpty(home);
        Say("home " + string.Join(", ", home.Select(shelf => $"{shelf.Title} ({shelf.Items.Count})")));
        var releases = await YouTubeMusic.Shared.NewReleaseShelves();
        var album = releases.SelectMany(shelf => shelf.Items).First(item => item.Kind == MusicKind.Album);
        var tracks = await YouTubeMusic.Shared.Playlist(album.Id[YouTubeIds.Playlist.Length..]);
        Assert.True(tracks.Count > 0 && tracks[0].DurationMs > 0);
        var (own, related) = await NewMusicFeed.Shared.Releases([new("Daft Punk", 10), new("Justice", 5)]);
        Assert.Equal(["Daft Punk", "Justice"], own.Select(page => page.Artist));
        var all = own.SelectMany(page => page.Releases).ToList();
        Assert.True(all.Count > 5 && all.Count(release => YouTubeParsing.ReleaseYear(release.Subtitle) is not null) > all.Count * 0.8);
        Assert.NotEmpty(related);
        Say("shelves " + string.Join(", ", NewMusicPicks.Shelves(own, related, [], DateTime.Now.Year).Select(shelf => $"{shelf.Title}: {shelf.Items.Count}")));
    }

    /// The picture beside the audio: decoded frames in step after the start, a seek, a pause and the next track.
    [LiveFact]
    public Task AMusicVideoFollowsTheAudio() => With(async player =>
    {
        Music first = new("ytm:track:dQw4w9WgXcQ", "Never Gonna Give You Up", "Rick Astley", MusicKind.Track), second = new("ytm:track:djV11Xbc914", "Take On Me", "a-ha", MusicKind.Track);
        var song = (await YouTubeMusic.Shared.SearchSongs("Rick Astley Never Gonna Give You Up"))[0];
        Assert.False(await YouTubeMusic.Shared.HasMusicVideo(song.Id[YouTubeIds.Track.Length..]));
        var video = new MusicVideo();
        double Clock() => player.Voice?.Position ?? 0;
        async Task Picture(string label)
        {
            var clock = Stopwatch.StartNew();
            await Sound.Until(() => { Assert.False(video.Failed, label); return video.Ready && player.Voice is { Playing: true } && video.Reader?.Current() is { } frame && Math.Abs(frame.Time - Clock()) < 0.1; }, label + ": in step", 25);
            var times = new HashSet<double>();
            var worst = 0.0;
            for (var at = 0; at < 100; at++)
            {
                var frame = video.Reader!.Current()!;
                times.Add(frame.Time);
                worst = Math.Max(worst, Math.Abs(frame.Time - Clock()));
                await Task.Delay(20);
            }
            Say($"video {label}: in step after {clock.Elapsed.TotalSeconds - 2:0.0} s, {times.Count} frames in 2 s, at most {worst:0.00} s off, bars {video.Content}, aspect {video.Aspect:0.00}");
            Assert.True(times.Count > 25 && worst < 0.3, label);
        }
        player.Play([first, second], 0);
        video.Follow(player.VideoId, Clock);
        await Sound.Playing(player, first, 30);
        await Picture("at the start");
        Assert.True(player.HasMusicVideo);
        player.Seek(Math.Round(player.Duration * 0.6));
        await Picture("after a seek");
        await Sound.Heard(player, "beside the video", 0.01);
        player.Pause();
        await Task.Delay(1000);
        player.Resume();
        await Picture("after a pause");
        player.Seek(player.Duration - 4);
        await Sound.Playing(player, second, 30);
        video.Follow(player.VideoId, Clock);
        await Picture("in the next track");
        video.Follow(null, Clock);
        Assert.Null(video.Reader);
        await Sound.Heard(player, "after the video closed", 0.01);
    });
}
