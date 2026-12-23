namespace Unify.Tests;

/// What follows a track in the queue under each repeat mode, shuffle and Add to Queue. No playback.
public class QueueTests
{
    private static Music[] Songs(int count, string name) => Enumerable.Range(0, count).Select(at => new Music($"ytm:track:{name}-{at}", $"{name} {at}", "", MusicKind.Track, DurationMs: 1000)).ToArray();

    [Fact]
    public void RepeatModes()
    {
        Assert.Equal(1, RepeatMode.Off.Following(0, 3, true));
        Assert.Null(RepeatMode.Off.Following(2, 3, true));
        Assert.Null(RepeatMode.Off.Following(2, 3, false));
        Assert.Equal(0, RepeatMode.All.Following(2, 3, true));
        Assert.Equal(0, RepeatMode.All.Following(0, 1, true));
        Assert.Equal(1, RepeatMode.One.Following(1, 3, true));
        Assert.Equal(2, RepeatMode.One.Following(1, 3, false));
        Assert.Null(RepeatMode.One.Following(2, 3, false));
        Assert.Null(RepeatMode.Off.Following(0, 0, true));
        Assert.Equal([RepeatMode.All, RepeatMode.One, RepeatMode.Off], new[] { RepeatMode.Off, RepeatMode.All, RepeatMode.One }.Select(mode => mode.Cycled()));
    }

    [Fact]
    public void ShuffledOrders()
    {
        for (var first = 0; first < 5; first++)
        {
            var made = QueueShuffle.Order(5, first);
            Assert.Equal(first, made[0]);
            Assert.True(QueueShuffle.IsValid(made, 5));
        }
        Assert.Equal([3, 4, 5], QueueShuffle.Order(8, 3, [4, 5]).Take(3));
        string[] songs = ["a", "b", "c", "b", "d"];
        int[] order = [3, 0, 4, 1, 2];
        var shuffled = QueueShuffle.Apply(order, songs)!;
        Assert.Equal(["b", "a", "d", "b", "c"], shuffled);
        Assert.Equal(songs, QueueShuffle.Unshuffle(shuffled, order));
        Assert.Null(QueueShuffle.Unshuffle(songs, [0, 1, 2]));
        Assert.Null(QueueShuffle.Apply([0, 0, 1, 2, 3], songs));
        var s = Songs(4, "s");
        Assert.Equal([3, 1, 0, 2], QueueShuffle.Arrangement(s, [s[3], s[1], s[0], s[2]]));
        Assert.Equal([3, 1, 2, 0], QueueShuffle.Arrangement([Songs(1, "gone")[0], s[1], s[1], s[3]], [s[3], s[1], s[0], s[2]]));
    }

    [Fact]
    public Task ShuffleKeepsTheCurrentSongAndTurningItOffRestoresTheOrder() => Ui.Run(() =>
    {
        var songs = Songs(6, "shuffle");
        var player = new Player();
        player.Restore(new(songs, 2, 0, null));
        player.ToggleShuffle();
        Assert.True(player.IsShuffled);
        Assert.Equal((0, songs[2]), (player.Index, player.Current));
        Assert.Equal(songs.Ids().Order(), player.Queue.Ids().Order());
        Assert.Equal(player.ShuffleOrder, player.ResumeState()!.ShuffleOrder);
        Assert.Null(player.Voice);
        player.ToggleShuffle();
        Assert.Equal(songs, player.Queue);
        Assert.Equal(2, player.Index);
        player.Restore(new(songs[..1], 0, 0, null));
        player.ToggleShuffle();
        Assert.False(player.IsShuffled);

        player.Restore(new(songs[..3], 1, 0, null, [2, 0, 1]));
        Assert.True(player.IsShuffled);
        player.ToggleShuffle();
        Assert.Equal([songs[1], songs[2], songs[0]], player.Queue);
        Assert.Equal((0, songs[1]), (player.Index, player.Current));
        player.Restore(new(songs[..3], 0, 0, null, [0, 1]));
        Assert.False(player.IsShuffled);
    });

    [Fact]
    public Task TurningShuffleOffFollowsTheListsOrderNow() => Ui.Run(() =>
    {
        var list = new Music("local:playlist:shuffle", "List", "", MusicKind.Playlist);
        var songs = Songs(5, "order");
        var player = new Player();
        player.Restore(new(songs, 1, 0, list));
        player.ToggleShuffle();
        player.ListedOrder = context => context == list ? songs.Reverse().ToList() : null;
        player.ToggleShuffle();
        Assert.Equal(songs.Reverse(), player.Queue);
        Assert.Equal((3, songs[1]), (player.Index, player.Current));
        player.ListedOrder = _ => null;
        player.ToggleShuffle();
        player.ToggleShuffle();
        Assert.Equal(songs.Reverse(), player.Queue);
    });

    [Fact]
    public Task QueuedSongsPlayNextInTheOrderTheyWereAdded() => Ui.Run(() =>
    {
        Music[] list = Songs(4, "list"), first = Songs(2, "first"), second = Songs(1, "second");
        var player = new Player();
        player.Restore(new(list, 1, 0, null));
        player.AddToQueue(first);
        player.AddToQueue(second);
        Assert.Equal([.. list[..2], .. first, .. second, .. list[2..]], player.Queue);
        Assert.Equal((list[1], 3, 3), (player.Current, player.Queued, player.ResumeState()!.Queued));
        player.Restore(new(list, 3, 0, null));
        player.AddToQueue(first);
        Assert.Equal([.. list, .. first], player.Queue);
        Assert.True(player.HasNext);

        var fresh = new Player();
        fresh.AddToQueue([.. first, new("list", "List", "", MusicKind.Playlist)]);
        Assert.Equal(first, fresh.Queue);
        Assert.Equal(first[0], fresh.Current);
        Assert.Null(fresh.Voice);
        Assert.Equal([2, 0, 3, 0, 0], new[] { (3, 4, 5), (0, 4, 5), (3, 4, 4), (3, 4, 3), (3, 4, 7) }.Select(move => Player.QueuedAfter(move.Item1, move.Item2, move.Item3)));
    });

    [Fact]
    public Task QueuedSongsStayNextThroughShuffleOnAndOff() => Ui.Run(() =>
    {
        var page = new Music("local:playlist:queue", "Queue", "", MusicKind.Playlist);
        Music[] list = Songs(6, "page"), added = Songs(2, "added"), more = Songs(1, "more");
        var player = new Player { ListedOrder = context => context == page ? list : null };
        player.Restore(new(list, 2, 0, page));
        player.AddToQueue(added);
        player.ToggleShuffle();
        Assert.Equal([list[2], .. added], player.Queue.Take(3));
        player.AddToQueue(more);
        Assert.Equal([list[2], .. added, .. more], player.Queue.Take(4));
        player.ToggleShuffle();
        Assert.Equal([.. list[..3], .. added, .. more, .. list[3..]], player.Queue);
        Assert.Equal((list[2], 3), (player.Current, player.Queued));
    });
}
