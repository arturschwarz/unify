using System.Collections.Concurrent;

namespace Unify;

/// An artist the listener likes, and how much: from the songs played and the songs kept.
public sealed record TasteArtist(string Name, double Weight);

/// The releases of one artist's page, as Home weighs them. For the listener's own artists the weight is
/// theirs; for related ones, how many of the listener's artists relate them.
public sealed record ArtistReleases(string Artist, double Weight, IReadOnlyList<Music> Releases);

/// How Home's new music is picked: new releases by the artists the listener plays and keeps, then by
/// the artists those relate (the nearest sign of genre YouTube Music gives), and the new releases
/// everyone sees only where they come from one of those artists. Only this year's and last year's.
public static class NewMusicPicks
{
    /// A play counts more than a song merely kept in a playlist or among likes.
    public const double PlayWeight = 3, KeptWeight = 1;
    /// No artist takes more than this many places on a shelf.
    public const int PerArtist = 3, ShelfLimit = 18;

    /// The listener's artists, most liked first. A song counts for the first artist it credits.
    public static List<TasteArtist> Taste(IEnumerable<Play> plays, IEnumerable<Music> library, int limit = 12)
    {
        var weights = new Dictionary<string, TasteArtist>();
        void Add(Music track, double weight)
        {
            if (track.Kind != MusicKind.Track || ListeningHistory.FirstCredit(track.Subtitle) is not { } name) return;
            var key = name.ToLowerInvariant();
            weights[key] = weights.TryGetValue(key, out var known) ? known with { Weight = known.Weight + weight } : new(name, weight);
        }
        foreach (var play in plays) Add(play.Track, PlayWeight);
        foreach (var track in library.DistinctBy(track => track.Id)) Add(track, KeptWeight);
        return weights.Values.OrderByDescending(artist => artist.Weight).ThenBy(artist => artist.Name, StringComparer.Ordinal).Take(limit).ToList();
    }

    /// Whether [release] came out in [year] or the year before.
    public static bool IsNew(Music release, int year) => YouTubeParsing.ReleaseYear(release.Subtitle) is { } released && (released == year || released == year - 1);

    /// Home's new music: "New from Your Artists", then "New for Your Taste". Empty when there is nothing
    /// new from anyone the listener likes; Home then shows the new releases everyone sees.
    public static List<HomeShelf> Shelves(IReadOnlyList<ArtistReleases> own, IReadOnlyList<ArtistReleases> related, IReadOnlyList<Music> everyone, int year)
    {
        var mine = Ranked(own, year, []);
        var near = Ranked(related, year, mine.Select(item => item.Id));
        var seen = mine.Concat(near).Select(item => item.Id).ToHashSet();
        // New releases everyone sees, kept when they credit an artist the listener likes or relates.
        var known = own.Concat(related).Select(page => page.Artist.ToLowerInvariant()).ToHashSet();
        var matching = everyone.Where(item => item.Kind != MusicKind.Artist && seen.Add(item.Id) && Credits(item.Subtitle).Any(known.Contains));
        return new HomeShelf[]
        {
            new("New from Your Artists", mine.Take(ShelfLimit).ToList()),
            new("New for Your Taste", Capped(near.Concat(matching)).Take(ShelfLimit).ToList()),
        }.Where(shelf => shelf.Items.Count > 0).ToList();
    }

    /// New releases newest first, then by the artist's weight, each at most once and no artist more
    /// than `PerArtist` times.
    private static List<Music> Ranked(IReadOnlyList<ArtistReleases> pages, int year, IEnumerable<string> excluded)
    {
        var seen = excluded.ToHashSet();
        return Capped(pages.SelectMany(page => page.Releases.Where(release => IsNew(release, year) && seen.Add(release.Id)).Select(release => (page, release))).ToList()
            .OrderByDescending(entry => YouTubeParsing.ReleaseYear(entry.release.Subtitle)).ThenByDescending(entry => entry.page.Weight).Select(entry => entry.release)).ToList();
    }

    private static IEnumerable<Music> Capped(IEnumerable<Music> items)
    {
        var counts = new Dictionary<string, int>();
        foreach (var item in items)
        {
            var artist = Credits(item.Subtitle).FirstOrDefault() ?? "";
            if ((counts[artist] = counts.GetValueOrDefault(artist) + 1) <= PerArtist) yield return item;
        }
    }

    /// The names a release line credits, lowercased: "Single • A, B &amp; C" gives a, b and c.
    public static List<string> Credits(string subtitle) => subtitle.Split(" • ")
        .Where(part => part.Trim().ToLowerInvariant() is not ("single" or "album" or "ep" or "song" or "video") && YouTubeParsing.ReleaseYear(part) is null)
        .SelectMany(part => part.Split([", ", " & "], StringSplitOptions.None)).Select(name => name.Trim().ToLowerInvariant()).Where(name => name.Length > 0).ToList();
}

/// Reads the artist pages Home's new music is picked from: the listener's artists first, then the
/// artists their pages relate most often. Pages are kept for an hour.
public sealed class NewMusicFeed
{
    public static readonly NewMusicFeed Shared = new();
    private const int OwnArtists = 8, RelatedArtists = 8;

    private readonly ConcurrentDictionary<string, string> ids = new();
    private readonly ConcurrentDictionary<string, (ArtistPage Page, DateTime At)> pages = new();

    /// The listener's artists' releases, and those of the artists they relate.
    public Task<(IReadOnlyList<ArtistReleases> Own, IReadOnlyList<ArtistReleases> Related)> Releases(IReadOnlyList<TasteArtist> taste) => Task.Run(async () =>
    {
        var artists = taste.Take(OwnArtists).ToList();
        var found = await Task.WhenAll(artists.Select(artist => Named(artist.Name)));
        var mine = artists.Select(artist => artist.Name.ToLowerInvariant()).ToHashSet();
        var own = artists.Zip(found).Where(pair => pair.Second is not null)
            .Select(pair => new ArtistReleases(pair.First.Name, pair.First.Weight, pair.Second!.Releases)).ToList();
        var nearest = found.OfType<ArtistPage>().SelectMany(page => page.Related).Where(artist => !mine.Contains(artist.Title.ToLowerInvariant()))
            .GroupBy(artist => artist.Id).Select(same => (Artist: same.Last(), Count: same.Count()))
            .OrderByDescending(entry => entry.Count).ThenBy(entry => entry.Artist.Title, StringComparer.Ordinal).Take(RelatedArtists);
        var related = await Task.WhenAll(nearest.Select(async entry =>
            await Page(entry.Artist.Id[YouTubeIds.Artist.Length..], entry.Artist.Title) is { } page ? new ArtistReleases(entry.Artist.Title, entry.Count, page.Releases) : null));
        return ((IReadOnlyList<ArtistReleases>)own, (IReadOnlyList<ArtistReleases>)related.OfType<ArtistReleases>().ToList());
    });

    /// The page of the artist named [name]: found through a search for their songs, which credits
    /// them with a link to it.
    private async Task<ArtistPage?> Named(string name)
    {
        var key = SpotifyDecoding.NameKey(name);
        if (!ids.TryGetValue(key, out var id))
        {
            try { id = (await YouTubeMusic.Shared.SearchArtistLinks(name)).FirstOrDefault(link => SpotifyDecoding.NameKey(link.Name) == key)?.BrowseId; } catch { }
            if (id is null) return null;
            ids[key] = id;
        }
        return await Page(id, name);
    }

    private async Task<ArtistPage?> Page(string id, string artist)
    {
        if (pages.TryGetValue(id, out var known) && DateTime.UtcNow - known.At < TimeSpan.FromHours(1)) return known.Page;
        try
        {
            var page = await YouTubeMusic.Shared.ArtistPage(id, artist);
            pages[id] = (page, DateTime.UtcNow);
            return page;
        }
        catch { return null; }
    }
}

/// What the Home page gets from YouTube Music: its suggestions (personal when signed in to Google)
/// and the new releases. Read once an hour at most, or when asked. On the UI thread.
public sealed class HomeFeed
{
    private readonly State<IReadOnlyList<HomeShelf>> suggestions = new([]), releases = new([]);
    private readonly State<bool> personal = new(false), loading = new(false);
    private readonly State<string?> error = new(null);
    private DateTime? loadedAt;
    private int generation;

    public IReadOnlyList<HomeShelf> Suggestions => suggestions.Value;
    public IReadOnlyList<HomeShelf> Releases => releases.Value;
    /// Whether the new music is picked for the listener, rather than what everyone sees.
    public bool ReleasesArePersonal => personal.Value;
    public bool Loading => loading.Value;
    public string? Error => error.Value;
    /// The listener's artists, asked for at each refresh.
    public Func<IReadOnlyList<TasteArtist>> Taste = () => [];

    public async Task Refresh(bool force = false)
    {
        if (!force && (loading.Peek || loadedAt is { } at && DateTime.UtcNow - at < TimeSpan.FromHours(1))) return;
        var attempt = ++generation;
        loading.Value = true;
        static async Task<(List<HomeShelf>? Shelves, Exception? Error)> Capture(Func<Task<List<HomeShelf>>> body)
        {
            try { return (await body(), null); } catch (Exception problem) { return (null, problem); }
        }
        var (suggested, released, picks) = (Capture(SuggestedShelves), Capture(YouTubeMusic.Shared.NewReleaseShelves), NewMusicFeed.Shared.Releases(Taste()));
        var (home, fresh, mine) = (await suggested, await released, await picks);
        // A later refresh (an account signed in or out meanwhile) has the say.
        if (attempt != generation) return;
        loading.Value = false;
        // A page that fails keeps what it showed before.
        if (home.Shelves is not null) suggestions.Value = home.Shelves;
        var picked = NewMusicPicks.Shelves(mine.Own, mine.Related, fresh.Shelves?.SelectMany(shelf => shelf.Items).ToList() ?? [], DateTime.Now.Year);
        // Without picks: nothing new from anyone the listener likes, or nothing known of them yet.
        if (picked.Count > 0 || fresh.Shelves is not null)
        {
            releases.Value = picked.Count > 0 ? picked : fresh.Shelves!;
            personal.Value = picked.Count > 0;
        }
        error.Value = (home.Error ?? fresh.Error)?.Message;
        loadedAt = error.Peek is null ? DateTime.UtcNow : null;
    }

    /// The signed-in listener's own Home; the anonymous one without an account, or when theirs fails.
    private static async Task<List<HomeShelf>> SuggestedShelves()
    {
        if (YouTubeAccount.Shared.SignedIn)
            try { if (await YouTubeAccount.Shared.HomeShelves() is { Count: > 0 } own) return own; } catch { }
        return await YouTubeMusic.Shared.HomeShelves();
    }
}
