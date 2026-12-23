namespace Unify;

/// How each kind of track becomes audio. A downloaded song plays from its file. Otherwise Spotify
/// supplies metadata only: its tracks play through their YouTube Music match. SoundCloud streams are
/// plain MP3 or unencrypted HLS.
public static class PlaybackSource
{
    /// What a voice is made from, and the YouTube video that plays when the audio comes from YouTube Music.
    public sealed record Prepared(Func<CancellationToken, MediaInput> Open, YouTubeSource? Source = null, string? VideoId = null) : IDisposable
    {
        public AudioVoice Voice(SignalMeter meter) => new(Open, meter, Source);
        /// For one that never became a voice.
        public void Dispose() => Source?.Dispose();
    }

    public static async Task<Prepared> Prepare(Music music)
    {
        // An audio file on this PC plays from wherever it is now.
        if (music.IsLocalFile)
        {
            var path = LocalFiles.Shared.PathOf(music.Id) ?? throw new Failure($"The file of “{music.Title}” is no longer on this PC.");
            return new(cancel => new MediaInput(path, cancel));
        }
        // A downloaded song plays from its file, with or without the network.
        if (Downloads.Shared.Local(music.Id) is { } local) return new(cancel => new MediaInput(local.Path, cancel), VideoId: local.VideoId);
        if (music.Id.StartsWith(SoundCloudIds.Track) && long.TryParse(music.Id[SoundCloudIds.Track.Length..], out var id))
        {
            var stream = await SoundCloud.Shared.Stream(id);
            return new(cancel => new MediaInput(stream.Url, cancel));
        }
        var videoId = await VideoOf(music) ?? throw new YouTubeFailure($"No YouTube Music recording matches “{music.Title}”.");
        // Resolved here, so an unplayable video fails with its reason.
        var source = await YouTubeSource.Open(videoId);
        return new(cancel => new MediaInput(source, cancel), source, videoId);
    }

    /// The YouTube video a track plays from: its own, or a Spotify track's match (null when there is none).
    public static async Task<string?> VideoOf(Music music)
    {
        if (music.Id.StartsWith(YouTubeIds.Track)) return music.Id[YouTubeIds.Track.Length..];
        if (music.Id.StartsWith("spotify:track:")) return await TrackMatcher.Resolve(new(music.Id, music.Title, music.Subtitle, music.DurationMs, music.Album));
        throw new YouTubeFailure("This item cannot be played.");
    }
}

/// What was playing when the app last quit: the queue, the song in it and where it stopped. The
/// next launch shows that song paused there, and Play picks up from that point.
public sealed record PlaybackResume(IReadOnlyList<Music> Queue, int Index, double Position, Music? Context,
    /// With shuffle on, where each song of the queue stood before it was shuffled; null when it was not.
    IReadOnlyList<int>? ShuffleOrder = null,
    /// How many songs after the current one were added with Add to Queue; null for none.
    int? Queued = null)
{
    public Music? Current() => Queue is not null && Index >= 0 && Index < Queue.Count ? Queue[Index] : null;

    public static PlaybackResume? Read(string file) => AppFiles.Read<PlaybackResume>(file) is { } saved && saved.Current() is not null ? saved : null;
}

/// What happens at the end of a track, and of the queue: the queue plays once and stops after its last
/// track; it starts again from the first; or the current track plays again each time it ends.
public enum RepeatMode { Off, All, One }

public static class RepeatModes
{
    /// The mode the repeat button turns to next: off, the whole list, one song, off again.
    public static RepeatMode Cycled(this RepeatMode mode) => mode switch { RepeatMode.Off => RepeatMode.All, RepeatMode.All => RepeatMode.One, _ => RepeatMode.Off };

    /// The place in a queue of [count] tracks that follows [index]: when a track ends by itself
    /// ([automatic]), or when Next is chosen. Null when nothing follows. Repeat One holds a track only
    /// as it ends; Next still moves on.
    public static int? Following(this RepeatMode mode, int index, int count, bool automatic)
    {
        if (count <= 0) return null;
        if (automatic && mode == RepeatMode.One) return index;
        return index + 1 < count ? index + 1 : mode == RepeatMode.All ? 0 : null;
    }
}

/// A queue's shuffled order: places in the order it had, and the way back to that order.
public static class QueueShuffle
{
    /// The places 0..<count with [first] at the start, then those in [kept] as they are (the songs
    /// added with Add to Queue), and the others after them at random.
    public static List<int> Order(int count, int first, IReadOnlyList<int>? kept = null)
    {
        var leading = first >= 0 && first < count ? [first, .. (kept ?? []).Where(place => place != first && place >= 0 && place < count)] : new List<int>();
        var others = Enumerable.Range(0, count).Except(leading).ToArray();
        Random.Shared.Shuffle(others);
        return [.. leading, .. others];
    }

    /// The items in [order]: the shuffled queue.
    public static List<T>? Apply<T>(IReadOnlyList<int> order, IReadOnlyList<T> items) =>
        IsValid(order, items.Count) ? order.Select(place => items[place]).ToList() : null;

    /// The items of a queue shuffled in [order], put back in the order they had.
    public static List<T>? Unshuffle<T>(IReadOnlyList<T> items, IReadOnlyList<int> order)
    {
        if (items.Count == 0 || !IsValid(order, items.Count)) return null;
        var original = new T[items.Count];
        for (var place = 0; place < order.Count; place++) original[order[place]] = items[place];
        return [.. original];
    }

    /// The places of [songs] in the order [listed] has them: what a list's page shows. Songs it no
    /// longer has go last; a song listed twice keeps the order its places had.
    public static List<int> Arrangement(IReadOnlyList<Music> songs, IReadOnlyList<Music> listed)
    {
        var rank = new Dictionary<string, int>();
        for (var place = 0; place < listed.Count; place++) rank.TryAdd(listed[place].Id, place);
        return Enumerable.Range(0, songs.Count).OrderBy(place => rank.GetValueOrDefault(songs[place].Id, int.MaxValue)).ToList();
    }

    /// Whether [order] holds each place of a queue of [count] songs exactly once.
    public static bool IsValid(IReadOnlyList<int> order, int count) => order.Count == count && order.ToHashSet().SetEquals(Enumerable.Range(0, count));
}
