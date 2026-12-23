namespace Unify;

/// One play: a track, when it was heard and the playlist it was played from.
public sealed record Play(Music Track, DateTimeOffset PlayedAt, Music? Context = null);

/// An artist as the listening history counts them, with the cover of their latest song heard that has one.
public sealed record ArtistTally(string Name, int Plays, string? ImageUrl)
{
    public string Id => Name.ToLowerInvariant();
}

/// What was played in Unify on this PC, newest first. The Home page is ranked from it; it is not sent
/// anywhere.
public sealed class ListeningHistory
{
    public const int Limit = 2000;

    private readonly State<IReadOnlyList<Play>> plays;
    private readonly string file;

    public ListeningHistory(string file)
    {
        this.file = file;
        plays = new(AppFiles.Read<List<Play>>(file) ?? []);
    }

    public IReadOnlyList<Play> Plays => plays.Value;

    public void Record(Music track, Music? context, DateTimeOffset? at = null)
    {
        var date = at ?? DateTimeOffset.Now;
        // The same listening seen again (the song restarted before it could have ended) is not a new play.
        if (plays.Peek.FirstOrDefault() is { } newest && newest.Track.Id == track.Id)
        {
            var length = newest.Track.DurationMs > 0 ? newest.Track.DurationMs / 1000.0 : 180;
            var since = (date - newest.PlayedAt).TotalSeconds;
            if (since >= 0 && since < Math.Max(length * 0.9, 30)) return;
        }
        plays.Value = plays.Peek.Prepend(new Play(track, date, context)).Take(Limit).ToList();
        AppFiles.Write(file, plays.Peek);
    }

    public void Clear()
    {
        plays.Value = [];
        AppFiles.TryDelete(file);
    }

    // Rankings

    /// The songs heard lately, each once, newest first.
    public IReadOnlyList<Music> RecentTracks(int limit) => Plays.Select(play => play.Track).DistinctBy(track => track.Id).Take(limit).ToList();

    /// The songs heard at least [atLeast] times since [since], most played first.
    public IReadOnlyList<Music> TopTracks(int limit, DateTimeOffset? since = null, int atLeast = 1) =>
        Ranked(Plays.Where(play => since is null || play.PlayedAt >= since), play => play.Track.Id)
            .Where(entry => entry.Count >= atLeast).Select(entry => entry.Latest.Track).Take(limit).ToList();

    /// The artists heard most. A song counts for the first artist it credits.
    public IReadOnlyList<ArtistTally> TopArtists(int limit)
    {
        var artist = LeadArtist();
        var covers = new Dictionary<string, string>();
        foreach (var play in Plays)
            if (play.Track.ImageUrl is { } url && artist(play)?.ToLowerInvariant() is { } key) covers.TryAdd(key, url);
        return Ranked(Plays, play => artist(play)?.ToLowerInvariant())
            .Select(entry => new ArtistTally(artist(entry.Latest)!, entry.Count, covers.GetValueOrDefault(artist(entry.Latest)!.ToLowerInvariant())))
            .Take(limit).ToList();
    }

    /// The songs heard by [name], most played first.
    public IReadOnlyList<Music> TracksBy(string name)
    {
        var artist = LeadArtist();
        var key = name.ToLowerInvariant();
        return Ranked(Plays.Where(play => artist(play)?.ToLowerInvariant() == key), play => play.Track.Id).Select(entry => entry.Latest.Track).ToList();
    }

    /// The playlists songs were most often played from.
    public IReadOnlyList<Music> TopPlaylists(int limit) =>
        Ranked(Plays, play => play.Context?.Id).Select(entry => entry.Latest.Context!).Take(limit).ToList();

    /// The playlists played from lately, newest first.
    public IReadOnlyList<Music> RecentPlaylists(int limit) =>
        Plays.Select(play => play.Context).OfType<Music>().DistinctBy(context => context.Id).Take(limit).ToList();

    /// Reads the first artist of a play's credit. "A & B" counts for A only when A is also credited alone
    /// somewhere, so that a band with an "&" in its name stays whole.
    private Func<Play, string?> LeadArtist()
    {
        var alone = Plays.Select(play => FirstCredit(play.Track.Subtitle)?.ToLowerInvariant()).OfType<string>().ToHashSet();
        return play =>
        {
            if (FirstCredit(play.Track.Subtitle) is not { } credit) return null;
            foreach (var joint in new[] { " & ", " x " })
            {
                var at = credit.IndexOf(joint, StringComparison.Ordinal);
                if (at >= 0 && alone.Contains(credit[..at].ToLowerInvariant())) return credit[..at];
            }
            return credit;
        };
    }

    /// The credit up to its first comma or featuring.
    public static string? FirstCredit(string credit)
    {
        var first = credit.Split(',')[0];
        foreach (var featuring in new[] { " feat. ", " ft. " })
        {
            var at = first.IndexOf(featuring, StringComparison.OrdinalIgnoreCase);
            if (at >= 0) first = first[..at];
        }
        first = first.Trim();
        return first.Length == 0 ? null : first;
    }

    /// Plays grouped by [key], the largest group first and, between equals, the one heard last.
    private static IEnumerable<(int Count, Play Latest)> Ranked(IEnumerable<Play> plays, Func<Play, string?> key) =>
        // Newest first, so a group's first member is its latest play; the sort keeps equals in that order.
        plays.Select(play => (Key: key(play), Play: play)).Where(entry => entry.Key is not null).GroupBy(entry => entry.Key)
            .Select(group => (group.Count(), group.First().Play)).OrderByDescending(entry => entry.Item1);
}
