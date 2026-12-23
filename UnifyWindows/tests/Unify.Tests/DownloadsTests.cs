using System.Collections.Concurrent;

namespace Unify.Tests;

/// Downloads, checked with a stand-in for the network.
public class DownloadsTests : FolderTest
{
    /// Writes a small file for each song asked for, and can be told to refuse some or hold all.
    private sealed class Stub
    {
        public readonly ConcurrentQueue<string> Asked = new();
        public readonly HashSet<string> Refused = [], Missing = [], Free = [];
        public volatile bool Open = true;
        public int Stopped;

        public async Task<DownloadedTrack> Fetch(Music music, string folder, Action<double> progress, CancellationToken cancel)
        {
            Asked.Enqueue(music.Id);
            await Task.Yield();
            try { while (!Open && !Free.Contains(music.Id)) await Task.Delay(5, cancel); }
            catch (OperationCanceledException) { Interlocked.Increment(ref Stopped); throw; }
            if (Missing.Contains(music.Id)) throw new NoRecording(music.Title);
            if (Refused.Contains(music.Id)) throw new YouTubeFailure("refused");
            var name = TrackDownloader.FileName(music.Id) + ".m4a";
            File.WriteAllBytes(Path.Combine(folder, name), new byte[100]);
            return new(name, 100);
        }
        public int Times(string id) => Asked.Count(asked => asked == id);
    }

    private Downloads Store(Stub stub) => new(In("d"), stub.Fetch);
    private static Task Settle(Downloads downloads) => Sound.Until(() => downloads.Active.Count == 0 && downloads.Manifest.Missing.All(track => downloads.Failures.ContainsKey(track.Id)), "downloads settle", 5);
    private string[] Files() => Directory.GetFiles(In("d")).Select(Path.GetFileName).Where(name => !name!.StartsWith("downloads.json")).Order().ToArray()!;
    private static Music[] Songs(params int[] numbers) => numbers.Select(number => Track("ytm:track:" + number)).ToArray();
    private static readonly Music A = Playlist("spotify:playlist:a"), B = Playlist("spotify:playlist:b");

    [Fact]
    public void HlsPlaylistsGiveTheirInitialisationAndSegmentsInOrder()
    {
        var playlist = HlsMediaPlaylist.Parse("""
            #EXTM3U
            #EXT-X-VERSION:7
            #EXT-X-MAP:URI="init.mp4",BYTERANGE="700@0"
            #EXTINF:10.0,
            #EXT-X-BYTERANGE:1000@700
            media.mp4
            #EXTINF:10.0,
            #EXT-X-BYTERANGE:900
            media.mp4
            #EXTINF:4.5,
            https://cdn.example/other/last.m4s?x=1
            #EXT-X-ENDLIST
            """, "https://cdn.example/a/playlist.m3u8");
        Assert.Equal(new("https://cdn.example/a/init.mp4", (0, 699)), playlist.Initialization);
        Assert.Equal([new("https://cdn.example/a/media.mp4", (700, 1699)), new("https://cdn.example/a/media.mp4", (1700, 2599)), new("https://cdn.example/other/last.m4s?x=1")], playlist.Segments);
        var plain = HlsMediaPlaylist.Parse("#EXTM3U\n#EXTINF:10,\nseg0.mp3\n#EXTINF:10,\nseg1.mp3\n", "https://x.example/p.m3u8");
        Assert.Null(plain.Initialization);
        Assert.Equal(["https://x.example/seg0.mp3", "https://x.example/seg1.mp3"], plain.Segments.Select(part => part.Url));
    }

    [Fact]
    public Task AKeptListFetchesItsSongsAndLetsGoOfWhatNoListHolds() => Ui.Run(async () =>
    {
        var stub = new Stub();
        var downloads = Store(stub);
        downloads.Keep(A, Songs(1, 2));
        downloads.Keep(B, Songs(2, 3));
        await Settle(downloads);
        Assert.Equal(["ytm_track_1.m4a", "ytm_track_2.m4a", "ytm_track_3.m4a"], Files());
        Assert.Equal(1, stub.Times("ytm:track:2"));
        Assert.True(downloads.IsComplete(A.Id) && downloads.IsDownloaded("ytm:track:2") && !downloads.IsDownloaded("ytm:track:9"));
        Assert.Null(downloads.Share("ytm:track:1"));
        downloads.Update(A, Songs(1, 4));
        await Settle(downloads);
        Assert.Equal(4, Files().Length);
        downloads.Remove(B.Id);
        Assert.Equal(["ytm_track_1.m4a", "ytm_track_4.m4a"], Files());
        Assert.Null(downloads.Local("ytm:track:3"));
        var again = Store(new());
        Assert.True(again.IsComplete(A.Id));
        Assert.NotNull(again.Local("ytm:track:4"));
        again.Update(B, Songs(1));
        Assert.False(again.IsKept(B.Id));
        again.RemoveAll();
        Assert.Empty(Files());
    });

    [Fact]
    public Task ProblemsAreToldAndTriedAgainOnlyWhenAsked() => Ui.Run(async () =>
    {
        var stub = new Stub { Refused = { "ytm:track:2" }, Missing = { "spotify:track:gone" } };
        var downloads = Store(stub);
        downloads.Keep(A, [.. Songs(1, 2), Track("spotify:track:gone")]);
        await Settle(downloads);
        Assert.True(downloads.IsFinished(A.Id) && !downloads.IsComplete(A.Id));
        Assert.Equal((1, 2), downloads.Progress(A.Id));
        Assert.Equal((1, 1), (downloads.Failed(A.Id), downloads.Skipped(A.Id)));
        Assert.Equal([("ytm:track:2", false, "refused"), ("spotify:track:gone", true, "YouTube Music has no recording of this song.")],
            downloads.Problems(A.Id).Select(problem => (problem.Music.Id, problem.Skipped, problem.Reason)));
        Assert.Equal(1, stub.Times("ytm:track:2"));

        // Remembered between launches: not searched for again by itself.
        var next = new Stub { Missing = { "spotify:track:gone" } };
        var again = Store(next);
        await Settle(again);
        Assert.Equal(0, next.Times("spotify:track:gone"));
        Assert.True(again.IsComplete(A.Id));
        again.Retry(A.Id);
        Assert.False(again.IsFinished(A.Id));
        await Settle(again);
        Assert.Equal(1, next.Times("spotify:track:gone"));
        again.Pause(A.Id);
        Assert.False(again.IsFinished(A.Id));
    });

    [Fact]
    public Task APausedListStopsItsSongsAndGoesOnWhenResumed() => Ui.Run(async () =>
    {
        var stub = new Stub { Open = false };
        var downloads = Store(stub);
        downloads.Keep(A, Songs(1, 2, 3));
        downloads.Keep(B, Songs(1));
        await Sound.Until(() => downloads.Reading(A.Id).Count == 2, "two songs at once");
        downloads.Pause(A.Id);
        Assert.Equal(["ytm:track:1"], downloads.Reading(A.Id).Select(entry => entry.Music.Id));
        await Sound.Until(() => stub.Stopped == 1, "the paused song stops");
        stub.Open = true;
        await Settle(downloads);
        Assert.Equal(1, downloads.Progress(A.Id)?.Done);
        Assert.Equal(0, downloads.Failed(A.Id));
        Assert.Equal(["ytm_track_1.m4a"], Files());
        var again = Store(new());
        Assert.True(again.IsPaused(A.Id));
        again.Resume(A.Id);
        await Settle(again);
        Assert.True(again.IsComplete(A.Id));
    });

    [Fact]
    public Task ACancelledDownloadStopsItsSongsAndDeletesWhatItFetched() => Ui.Run(async () =>
    {
        var stub = new Stub { Open = false, Free = { "ytm:track:1" } };
        var downloads = Store(stub);
        downloads.Keep(A, Songs(1, 2, 3));
        await Sound.Until(() => downloads.Progress(A.Id)?.Done == 1 && downloads.Reading(A.Id).Count == 2, "one done, two running");
        downloads.Remove(A.Id);
        Assert.False(downloads.IsKept(A.Id));
        Assert.Empty(downloads.Active);
        await Sound.Until(() => stub.Stopped == 2, "both stop");
        Assert.Empty(downloads.Failures);
        Assert.Empty(Files());
        stub.Open = true;
        downloads.Keep(A, Songs(2));
        await Settle(downloads);
        Assert.True(downloads.IsComplete(A.Id));
    });

    [Fact]
    public Task DownloadedLocalPlaylistsFollowTheirChanges() => Ui.Run(async () =>
    {
        var model = NewModel();
        Music x = Track("ytm:track:leave-x"), y = Track("ytm:track:leave-y");
        LocalPlaylist trip = model.CreateLocalPlaylist("Trip", [x, y], opening: false), other = model.CreateLocalPlaylist("Other", [y], opening: false);
        File.WriteAllText(In("song.m4a"), "audio");
        foreach (var (song, list) in new[] { (x, trip), (y, trip), (y, other) }) Downloads.Shared.Adopt(In("song.m4a"), song, list.Music);
        string xFile = Downloads.Shared.Local(x.Id)!.Value.Path, yFile = Downloads.Shared.Local(y.Id)!.Value.Path;
        model.RenameLocalPlaylist(trip.Id, "Road Trip");
        Assert.Equal("Road Trip", Downloads.Shared.Manifest.Collection(trip.Id)!.Item.Title);
        model.Local.Remove([x.Id], trip.Id);
        Assert.False(File.Exists(xFile) || Downloads.Shared.IsDownloaded(x.Id));
        model.RemoveRows([0], trip.Id);
        Assert.True(File.Exists(yFile));
        model.Local.Remove([y.Id], other.Id);
        Assert.False(File.Exists(yFile));
        model.RemoveLocalPlaylist(trip.Id);
        Assert.False(Downloads.Shared.IsKept(trip.Id));
        Downloads.Shared.Remove(other.Id);

        // Not signed in to Spotify: the list opens from its download, as it would without the network.
        var list2 = Playlist("spotify:playlist:offline");
        Downloads.Shared.Adopt(In("song.m4a"), Track("spotify:track:a"), list2);
        Assert.Equal(["spotify:track:a"], (await model.TrackListOf(SidebarItem.Of(list2))).Tracks.Ids());
        Downloads.Shared.Remove(list2.Id);
    });
}
