using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;

namespace Unify;

/// The signed-in listener as Spotify shows them. Accounts made through Google, Facebook or Apple have
/// a generated username, so the display name is what the account page shows.
public sealed record SpotifyProfile(string Username, string? DisplayName = null, string? ImageUrl = null);

/// What an artist's page shows, from Spotify: the artist, their monthly listeners, their most played
/// songs and their releases.
public sealed record SpotifyArtistPage(Music Artist, int? MonthlyListeners, IReadOnlyList<Music> Popular, IReadOnlyList<Music> PopularReleases,
    IReadOnlyList<Music> Albums, IReadOnlyList<Music> Singles);

/// Spotify metadata over the Android client's spclient services: Extended Metadata, the Playlist4 rootlist
/// and playlists, Collection v2 and search. No Web API scopes are involved. Spotify supplies metadata only;
/// audio is the YouTube Music match. Safe from any thread; works off the UI thread.
public sealed class SpotifyCatalog
{
    public static readonly SpotifyCatalog Shared = new();

    private readonly ConcurrentDictionary<string, Music> cache = new();
    private const string CollectionType = "application/vnd.collection-v2.spotify.proto";
    private const string Decorations = "revision,attributes,length,owner,capabilities,status_code";

    private static string PlaylistId(string uri) => SpotifyIds.Canonical(uri) is { } canonical && canonical.StartsWith("spotify:playlist:")
        ? SpotifyIds.Id(canonical) : throw new SpotifyFailure("Invalid Spotify playlist.");

    // Library

    /// The account's playlists, in the rootlist's order. Folder markers and deleted lists are dropped.
    public Task<List<Music>> Playlists() => Task.Run(async () =>
    {
        var username = Uri.EscapeDataString(SpotifySession.Shared.RequireUsername());
        var items = new List<Music>();
        for (var from = 0; ;)
        {
            var page = SpotifyDecoding.RootlistPage(await SpotifyHttp.Authenticated($"playlist/v2/user/{username}/rootlist", "Saved playlists",
                [("decorate", Decorations), ("from", $"{from}"), ("length", "300")]));
            items.AddRange(page.Items);
            from += page.RawCount;
            if (!page.HasMore || page.RawCount == 0) break;
        }
        return items.DistinctBy(item => item.Id).ToList();
    });

    /// Saved tracks (Collection v2 set `collection`), newest first, hydrated up to [limit].
    public Task<TrackList> LikedSongs(int limit = 1000) => Task.Run(async () =>
        await ListOf((await SavedTracks()).Take(limit).ToList(), newestFirst: true));

    /// Every saved track, as URIs only: which songs show a filled heart.
    public Task<HashSet<string>> LikedTrackUris() => Task.Run(async () => (await SavedTracks()).Select(entry => entry.Uri).ToHashSet());

    /// Saves a track to Liked Songs, or takes it out: one Collection v2 `WriteRequest`.
    public Task SetLiked(string trackUri, bool liked) => Task.Run(async () =>
    {
        var username = SpotifySession.Shared.RequireUsername();
        if (SpotifyIds.Canonical(trackUri) is not { } uri || !uri.StartsWith("spotify:track:"))
            throw new SpotifyFailure("Only Spotify songs can be liked on Spotify.");
        await SpotifyHttp.Authenticated("collection/v2/write", liked ? "Like" : "Unlike",
            body: SpotifyWrites.Collection(username, uri, liked, DateTimeOffset.UtcNow), contentType: CollectionType);
    });

    private static async Task<List<(string Uri, DateTimeOffset? Added)>> SavedTracks()
    {
        var username = SpotifySession.Shared.RequireUsername();
        var found = new Dictionary<string, long>();
        var order = new List<string>();
        var token = "";
        var seen = new HashSet<string>();
        do
        {
            if (!seen.Add(token)) throw new SpotifyFailure("Spotify library pagination is stuck.");
            var body = ProtoWriter.Build(request => request.String(1, username).String(2, "collection").String(3, token).Int(4, 300));
            var page = new Proto(await SpotifyHttp.Authenticated("collection/v2/paging", "Saved items", body: body, contentType: CollectionType));
            foreach (var item in page.Messages(1))
            {
                if (SpotifyIds.Canonical(item.Text(1)) is not { } uri || !uri.StartsWith("spotify:track:")) continue;
                if (item.Number(3) == 1) found.Remove(uri);
                else
                {
                    if (!found.ContainsKey(uri)) order.Add(uri);
                    found[uri] = item.Number(2) ?? 0;
                }
            }
            token = page.Text(2) ?? "";
        } while (token.Length > 0);
        return order.Where(found.ContainsKey).Distinct().OrderByDescending(uri => found[uri])
            .Select(uri => (uri, found[uri] > 0 ? DateTimeOffset.FromUnixTimeSeconds(found[uri]) : (DateTimeOffset?)null)).ToList();
    }

    /// [entries] with their metadata, in order and with duplicates; unknown tracks are left out.
    private async Task<TrackList> ListOf(List<(string Uri, DateTimeOffset? Added)> entries, bool newestFirst = false)
    {
        await Hydrate(entries.Select(entry => entry.Uri));
        var known = entries.Where(entry => cache.ContainsKey(entry.Uri)).ToList();
        return new(known.Select(entry => cache[entry.Uri]).ToList(), known.Select(entry => entry.Added).ToList(), newestFirst);
    }

    /// Every track of a playlist, in order and with duplicates, 100 rows per page.
    public Task<TrackList> PlaylistTracks(string uri) => Task.Run(async () =>
    {
        var id = PlaylistId(uri);
        var entries = new List<(string, DateTimeOffset?)>();
        for (var from = 0; from < 10_000;)
        {
            var page = SpotifyDecoding.PlaylistPage(await SpotifyHttp.Authenticated("playlist/v2/playlist/" + id, "Spotify playlist",
                [("from", $"{from}"), ("length", "100"), ("decorate", Decorations)]));
            entries.AddRange(page.Entries);
            from += page.RawCount;
            if (!page.HasMore || page.RawCount == 0) break;
        }
        return await ListOf(entries);
    });

    /// The listener's display name and picture, from the profile service the Android client reads.
    public Task<SpotifyProfile> Profile() => Task.Run(async () =>
    {
        var username = SpotifySession.Shared.RequireUsername();
        var data = await SpotifyHttp.Authenticated("user-profile-view/v3/profile/" + Uri.EscapeDataString(username), "Spotify account profile",
            [("playlist_limit", "0"), ("artist_limit", "0")], contentType: "application/json");
        return SpotifyDecoding.Profile(JsonReading.ParseObject(data), username);
    });

    /// The first tracks of a playlist, enough to build a cover from their albums when it has no picture.
    public Task<List<Music>> PlaylistOpening(string uri, int count = 12) => Task.Run(async () =>
        await Hydrate(SpotifyDecoding.PlaylistPage(await SpotifyHttp.Authenticated("playlist/v2/playlist/" + PlaylistId(uri), "Spotify playlist",
            [("from", "0"), ("length", $"{count}"), ("decorate", "revision,length")])).Entries.Select(entry => entry.Uri)));

    // Playlist changes

    /// Adds [trackUris] at the end of one of the account's own playlists, in order and with duplicates,
    /// as Playlist4 `ListChanges` on the playlist's current revision. A change based on a revision another
    /// client has moved past (409) is read and sent again. Spotify takes the change at once, but may still
    /// answer with the old list for a moment.
    public Task AddTracks(IReadOnlyList<string> trackUris, string playlistUri) => Task.Run(async () =>
    {
        const string operation = "Add to playlist";
        var username = SpotifySession.Shared.RequireUsername();
        var id = PlaylistId(playlistUri);
        var uris = trackUris.Select(SpotifyIds.Canonical).OfType<string>().Where(uri => uri.StartsWith("spotify:track:")).ToList();
        if (uris.Count == 0 || uris.Count != trackUris.Count) throw new SpotifyFailure("A Spotify playlist only takes songs from Spotify.");
        async Task Send(string[] chunk)
        {
            var head = new Proto(await SpotifyHttp.Authenticated("playlist/v2/playlist/" + id, operation,
                [("from", "0"), ("length", "0"), ("decorate", "revision,length,owner")]));
            if (head.Text(16) is { } owner && owner != username) throw new SpotifyFailure("Songs can only be added to your own Spotify playlists.", 403);
            var now = DateTimeOffset.UtcNow;
            await SpotifyHttp.Authenticated($"playlist/v2/playlist/{id}/changes", operation,
                body: SpotifyWrites.ListChanges(head.Bytes(1), [SpotifyWrites.Add(chunk, now)], username, now));
        }
        foreach (var chunk in uris.Chunk(SpotifyWrites.AddLimit))
        {
            try { await Send(chunk); }
            catch (SpotifyFailure failure) when (failure.Status == 409) { await Send(chunk); }
        }
    });

    // Search

    public Task<List<Music>> Search(string query) => Task.Run(async () =>
    {
        var locale = CultureInfo.CurrentCulture.Name;
        return SpotifyDecoding.Search(await SpotifyHttp.Authenticated("searchview/v3/search", "Spotify search",
        [
            ("query", query), ("locale", locale.Length == 0 ? "en-US" : locale), ("entity_types", "album,artist,playlist,track"), ("limit", "20"),
            ("page_token", ""), ("album_states", "live,prerelease"), ("request_id", Guid.NewGuid().ToString()),
            ("timestamp", $"{DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()}"),
        ], contentType: "application/protobuf"));
    });

    // Artists and albums

    /// The Spotify artist [name] stands for: the one credited under that name on [track] (a Spotify
    /// track, whose credits link each artist), or else the artist Spotify's search finds by that name,
    /// or by the first name of a credit such as "A, B". Null when Spotify has no artist by the name.
    public Task<string?> ArtistUri(string name, string? track) => Task.Run(async () =>
    {
        var wanted = SpotifyDecoding.NameKey(name);
        if (SpotifyIds.Canonical(track) is { } uri && uri.StartsWith("spotify:track:") && Entity(await Extensions([(uri, 10)]), uri) is { } entity
            && SpotifyDecoding.TrackArtists(entity).FirstOrDefault(artist => SpotifyDecoding.NameKey(artist.Name) == wanted).Uri is { } credited)
            return credited;
        var names = new List<string> { name };
        if (ListeningHistory.FirstCredit(name) is { } first && SpotifyDecoding.NameKey(first) != wanted) names.Add(first);
        foreach (var candidate in names)
        {
            var key = SpotifyDecoding.NameKey(candidate);
            if ((await Search(candidate)).FirstOrDefault(item => item.Kind == MusicKind.Artist && SpotifyDecoding.NameKey(item.Title) == key) is { } hit) return hit.Id;
        }
        return null;
    });

    private static Proto? Entity(Dictionary<string, byte[]>? payloads, string uri)
    {
        try { return payloads?.GetValueOrDefault(uri) is { } payload ? new Proto(payload) : null; } catch (ProtoException) { return null; }
    }

    /// An artist's page: their name and picture, their most played songs and their releases. The popular
    /// songs, popular releases and monthly listeners are extras the official page reads too; without
    /// them the page still has the artist's own top tracks and albums.
    public Task<SpotifyArtistPage> ArtistPage(string uri) => Task.Run(async () =>
    {
        if (SpotifyIds.Canonical(uri) is not { } artistUri || !artistUri.StartsWith("spotify:artist:")) throw new SpotifyFailure("Invalid Spotify artist.");
        static async Task<T?> Optional<T>(Task<T> task) { try { return await task; } catch { return default; } }
        var metadata = Extensions([(artistUri, 8)]);
        var topPlayables = Optional(Extensions([(artistUri, 169)]));
        var releases = Optional(Extensions([(artistUri, 152)]));
        var listeners = Optional(MonthlyListeners(artistUri));
        if (Entity(await metadata, artistUri) is not { } entity || SpotifyDecoding.Artist(entity) is not { } artist)
            throw new SpotifyFailure("Spotify has no page for this artist.");
        var sections = SpotifyDecoding.ArtistSectionsOf(entity, YouTubeMusic.Region);
        var popular = Entity(await topPlayables, artistUri) is { } top ? SpotifyDecoding.TopPlayables(top) : [];
        if (popular.Count == 0) popular = sections.TopTracks;
        var popularReleases = Entity(await releases, artistUri) is { } released ? SpotifyDecoding.PopularReleases(released) : [];
        List<string> songs = popular.Take(10).ToList(), first = popularReleases.Take(12).ToList(),
            albums = sections.Albums.Take(50).ToList(), singles = sections.Singles.Take(50).ToList();
        await Hydrate([.. songs, .. first, .. albums, .. singles]);
        IEnumerable<Music> Pick(List<string> uris) => uris.Select(item => cache.GetValueOrDefault(item)).OfType<Music>();
        return new SpotifyArtistPage(artist, await listeners, Pick(songs).ToList(), Pick(first).Select(SpotifyDecoding.Release).ToList(),
            SpotifyDecoding.NewestFirst(Pick(albums)).Select(SpotifyDecoding.Release).ToList(),
            SpotifyDecoding.NewestFirst(Pick(singles)).Select(SpotifyDecoding.Release).ToList());
    });

    /// The songs of an album, disc by disc.
    public Task<TrackList> AlbumTracks(string uri) => Task.Run(async () =>
    {
        if (SpotifyIds.Canonical(uri) is not { } album || !album.StartsWith("spotify:album:")) throw new SpotifyFailure("Invalid Spotify album.");
        if (Entity(await Extensions([(album, 9)]), album) is not { } entity) throw new SpotifyFailure("Spotify has no songs for this album.");
        return new TrackList(await Hydrate(SpotifyDecoding.AlbumTrackUris(entity)));
    });

    /// The monthly listeners the artist's About shows (Extended Metadata's own count is not always the same).
    private static async Task<int?> MonthlyListeners(string uri) => SpotifyDecoding.MonthlyListeners(JsonReading.ParseObject(
        await SpotifyHttp.Authenticated($"creatorabout/v0/artist/{SpotifyIds.Id(uri)}/about", "Spotify artist",
            [("fields", "artist,listenerCount,monthlyListenerRank,isVerified")], contentType: "application/json")));

    // Extended Metadata

    /// Tracks, albums and artists for [uris], in their order (duplicates kept); unknown ones are left out.
    public async Task<List<Music>> Hydrate(IEnumerable<string> uris)
    {
        var valid = uris.Select(SpotifyIds.Canonical).OfType<string>().ToList();
        var missing = valid.Where(uri => !cache.ContainsKey(uri) && SpotifyIds.MetadataKind(uri) is not null).Distinct();
        // Four batches at a time.
        foreach (var group in missing.Chunk(40).Chunk(4))
            await Task.WhenAll(group.Select(FetchMetadata)).ConfigureAwait(false);
        return valid.Select(uri => cache.GetValueOrDefault(uri)).OfType<Music>().ToList();
    }

    private async Task FetchMetadata(string[] uris)
    {
        var payloads = await Extensions(uris.Select(uri => (uri, SpotifyIds.MetadataKind(uri)!.Value))).ConfigureAwait(false);
        foreach (var uri in payloads.Keys)
        {
            if (Entity(payloads, uri) is not { } entity) continue;
            var music = SpotifyIds.MetadataKind(uri) switch
            {
                8 => SpotifyDecoding.Artist(entity),
                9 => SpotifyDecoding.Album(entity),
                10 => SpotifyDecoding.Track(entity),
                _ => null,
            };
            if (music is not null) cache[uri] = music;
        }
    }

    /// The payload of each requested extension kind, by entity URI. One kind per URI in a request:
    /// the answer is keyed by URI alone.
    private static async Task<Dictionary<string, byte[]>> Extensions(IEnumerable<(string Uri, int Kind)> requests)
    {
        var body = ProtoWriter.Build(request =>
        {
            foreach (var (uri, kind) in requests) request.Message(2, entity => entity.String(1, uri).Message(2, query => query.Int(1, kind)));
        });
        return SpotifyDecoding.MetadataExtensions(await SpotifyHttp.Authenticated("extended-metadata/v0/extended-metadata", "Spotify metadata", body: body)
            .ConfigureAwait(false));
    }
}

/// The messages that change something on Spotify.
public static class SpotifyWrites
{
    /// Tracks sent in one change.
    public const int AddLimit = 100;

    /// Collection v2 `WriteRequest`: 1 username, 2 set, 3 items. `CollectionItem`: 1 uri, 2 added_at
    /// (seconds), 3 is_removed.
    public static byte[] Collection(string username, string uri, bool liked, DateTimeOffset now) =>
        ProtoWriter.Build(request => request.String(1, username).String(2, "collection").Message(3, item =>
        {
            item.String(1, uri).Int(2, now.ToUnixTimeSeconds());
            if (!liked) item.Bool(3, true);
        }));

    /// Playlist4 changes (`playlist4_external.proto`), as the Android client posts them to
    /// `playlist/v2/playlist/{id}/changes`. `ListChanges`: 1 base_revision, 2 deltas. `Delta`: 1 base_version,
    /// 2 ops, 4 info (`ChangeInfo`: 1 user, 2 timestamp).
    public static byte[] ListChanges(byte[]? revision, IEnumerable<byte[]> ops, string username, DateTimeOffset now) => ProtoWriter.Build(changes =>
    {
        if (revision is not null) changes.Bytes(1, revision);
        changes.Message(2, delta =>
        {
            if (revision is not null) delta.Bytes(1, revision);
            foreach (var op in ops) delta.Bytes(2, op);
            delta.Message(4, info => info.String(1, username).Int(2, now.ToUnixTimeMilliseconds()));
        });
    });

    /// Appends [uris] in their order, duplicates and all. `Op`: 1 kind (2 = add), 2 add. `Add`: 2 items,
    /// 4 add_last. `Item`: 1 uri, 2 attributes (`ItemAttributes`: 2 timestamp).
    public static byte[] Add(IEnumerable<string> uris, DateTimeOffset now) => ProtoWriter.Build(op => op.Int(1, 2).Message(2, add =>
    {
        foreach (var uri in uris) add.Message(2, item => item.String(1, uri).Message(2, attributes => attributes.Int(2, now.ToUnixTimeMilliseconds())));
        add.Bool(4, true);
    }));
}

/// Decoders for the spclient messages, kept free of I/O so tests can feed them built messages.
public static class SpotifyDecoding
{
    public sealed record ItemPage(List<Music> Items, int RawCount, bool HasMore);
    /// The tracks of a page, with when each was added (`ItemAttributes.timestamp`) where the answer says.
    public sealed record TrackPage(List<(string Uri, DateTimeOffset? Added)> Entries, int RawCount, bool HasMore);

    public static ItemPage RootlistPage(byte[] data)
    {
        var response = new Proto(data);
        var contents = response.Message(5);
        var items = contents?.Messages(3) ?? [];
        var metadata = contents?.Messages(4) ?? [];
        var music = new List<Music>();
        for (var index = 0; index < items.Count; index++)
        {
            if (SpotifyIds.Canonical(items[index].Text(1)) is not { } uri || !uri.StartsWith("spotify:playlist:")) continue;
            var info = metadata.ElementAtOrDefault(index);
            if (info?.Signed(9) is >= 400 and <= 599) continue;
            var attributes = info?.Message(2);
            music.Add(new Music(uri, attributes?.Text(1) is { Length: > 0 } title ? title : "Playlist",
                info?.Number(3) is { } count ? Format.SongCount((int)count) : "Playlist", MusicKind.Playlist,
                PlaylistImage(attributes), Note: attributes?.Text(2) ?? "", Owner: info?.Text(5)));
        }
        var from = contents?.Number(1) ?? 0;
        return new(music, items.Count, contents?.Number(2) == 1 || from + items.Count < (response.Number(2) ?? items.Count));
    }

    public static TrackPage PlaylistPage(byte[] data)
    {
        var list = new Proto(data);
        var contents = list.Message(5);
        var raw = contents?.Messages(3) ?? [];
        var entries = new List<(string, DateTimeOffset?)>();
        foreach (var item in raw)
        {
            if (SpotifyIds.Canonical(item.Text(1)) is not { } uri || !uri.StartsWith("spotify:track:")) continue;
            entries.Add((uri, item.Message(2)?.Number(2) is > 0 and < 100_000_000_000_000 and var added ? DateTimeOffset.FromUnixTimeMilliseconds(added) : null));
        }
        return new(entries, raw.Count, contents?.Number(2) == 1 || (contents?.Number(1) ?? 0) + raw.Count < (list.Number(2) ?? raw.Count));
    }

    /// The profile answer; field names differ between versions, so each known spelling is tried.
    public static SpotifyProfile Profile(JsonObject response, string username)
    {
        var json = response.Obj("profile") ?? response;
        var name = new[] { "display_name", "displayName", "name" }.Select(key => json.Str(key)?.Trim()).FirstOrDefault(text => !string.IsNullOrEmpty(text));
        static string? Image(JsonNode? value) => JsonReading.Text(value) is { } text ? SpotifyIds.Artwork(text)
            : value is JsonObject found ? new[] { "url", "uri", "image_url" }.Select(key => SpotifyIds.Artwork(found.Str(key))).FirstOrDefault(url => url is not null) : null;
        var picture = new[] { "image_url", "imageUrl", "avatar_url", "picture" }.Select(key => Image(json[key]))
            .Concat(json.Arr("images")?.Select(Image) ?? []).FirstOrDefault(url => url is not null);
        return new(username, name, picture);
    }

    public static string? PlaylistImage(Proto? attributes)
    {
        if (attributes is null) return null;
        if (attributes.Messages(13).Select(sized => SpotifyIds.Artwork(sized.Text(2))).FirstOrDefault(url => url is not null) is { } sized) return sized;
        return attributes.Bytes(3) is not { } picture ? null : picture.Length == 20 ? SpotifyIds.Image(picture) : SpotifyIds.Artwork(attributes.Text(3));
    }

    /// Payloads by entity URI, for entities answered with status 0 or 200.
    public static Dictionary<string, byte[]> MetadataExtensions(byte[] data)
    {
        static bool Fine(Proto? header) => header?.Number(1) is null or 0 or 200;
        var result = new Dictionary<string, byte[]>();
        foreach (var array in new Proto(data).Messages(2).Where(array => Fine(array.Message(1))))
            foreach (var entity in array.Messages(3).Where(entity => Fine(entity.Message(1))))
                if (SpotifyIds.Canonical(entity.Text(2)) is { } uri && entity.Message(3)?.Bytes(2) is { } payload) result[uri] = payload;
        return result;
    }

    public static Music? Track(Proto track)
    {
        if (SpotifyIds.Uri("track", track.Bytes(1)) is not { } uri || track.Text(2) is not { Length: > 0 } title) return null;
        var album = track.Message(3) is { } found ? Album(found) : null;
        var artists = track.Messages(4).Select(artist => artist.Text(2)).Where(name => !string.IsNullOrEmpty(name)).ToList();
        return new(uri, title, artists.Count == 0 ? album?.Subtitle ?? "" : string.Join(", ", artists), MusicKind.Track, album?.ImageUrl,
            (int)Math.Max(0, track.Signed(7) ?? 0), album?.Title ?? "");
    }

    public static Music? Album(Proto album)
    {
        if (SpotifyIds.Uri("album", album.Bytes(1)) is not { } uri || album.Text(2) is not { Length: > 0 } title) return null;
        var artists = string.Join(", ", album.Messages(3).Select(artist => artist.Text(2)).OfType<string>());
        var year = album.Message(6)?.Signed(1) ?? 0;
        return new(uri, title, artists, MusicKind.Album, LargestImage([.. album.Message(17)?.Messages(1) ?? [], .. album.Messages(9)]), Note: year > 0 ? $"{year}" : "");
    }

    public static Music? Artist(Proto artist) =>
        SpotifyIds.Uri("artist", artist.Bytes(1)) is not { } uri || artist.Text(2) is not { Length: > 0 } title ? null
        : new(uri, title, "Artist", MusicKind.Artist, LargestImage([.. artist.Messages(17).SelectMany(group => group.Messages(1)), .. artist.Messages(11)]));

    /// The artists a `metadata.Track` credits (4 `artist[]`: 1 gid, 2 name), with their URIs.
    public static List<(string Uri, string Name)> TrackArtists(Proto track) =>
        track.Messages(4).Select(artist => (Uri: SpotifyIds.Uri("artist", artist.Bytes(1)), Name: artist.Text(2)))
            .Where(artist => artist.Uri is not null && !string.IsNullOrEmpty(artist.Name)).Select(artist => (artist.Uri!, artist.Name!)).ToList();

    /// What `metadata.Artist` lists for the page: 4 `top_track[]` by country (1 country, 2 `track[]`),
    /// 5 albums and 6 singles (each group 1 = `album[]`). Tracks and albums carry only their gid here.
    public sealed record ArtistSections(List<string> TopTracks, List<string> Albums, List<string> Singles);

    /// [region]'s top tracks where Spotify lists them, otherwise the first list it gives.
    public static ArtistSections ArtistSectionsOf(Proto artist, string? region)
    {
        static List<string> Uris(IEnumerable<Proto> items, string kind) => items.Select(item => SpotifyIds.Uri(kind, item.Bytes(1))).OfType<string>().ToList();
        var countries = artist.Messages(4);
        var top = countries.FirstOrDefault(country => country.Text(1) is { } code && code.Equals(region, StringComparison.OrdinalIgnoreCase))
            ?? countries.FirstOrDefault(country => country.Messages(2).Count > 0);
        return new(Uris(top?.Messages(2) ?? [], "track"), Uris(artist.Messages(5).SelectMany(group => group.Messages(1)), "album"),
            Uris(artist.Messages(6).SelectMany(group => group.Messages(1)), "album"));
    }

    private static List<string> Canonical(IEnumerable<Proto> items, string prefix) =>
        items.Select(item => SpotifyIds.Canonical(item.Text(1))).OfType<string>().Where(uri => uri.StartsWith(prefix)).ToList();

    /// `TopPlayables` (extension 169): 1 → 1 `track[]`, each 1 = a track URI.
    public static List<string> TopPlayables(Proto payload) => Canonical(payload.Message(1)?.Messages(1) ?? [], "spotify:track:");

    /// `PopularReleases` (extension 152): 1 `release[]`, each 1 = an album URI.
    public static List<string> PopularReleases(Proto payload) => Canonical(payload.Messages(1), "spotify:album:");

    /// The tracks of a `metadata.Album`: 11 `disc[]`, each 3 `track[]` with 1 = gid.
    public static List<string> AlbumTrackUris(Proto album) =>
        album.Messages(11).SelectMany(disc => disc.Messages(3)).Select(track => SpotifyIds.Uri("track", track.Bytes(1))).OfType<string>().ToList();

    /// The `monthlyListeners` of `creatorabout`; null without one.
    public static int? MonthlyListeners(JsonObject about) => about.Int("monthlyListeners") is > 0 and var count ? count : null;

    /// Releases on an artist's page say when they came out rather than who made them.
    public static Music Release(Music album) => album.Note.Length == 0 ? album : album with { Subtitle = album.Note };

    /// Albums by year, newest first; those of one year, and those without one (last), keep their order.
    public static List<Music> NewestFirst(IEnumerable<Music> albums) =>
        albums.OrderByDescending(album => int.TryParse(album.Note, out var year) ? year : 0).ToList();

    /// Names as compared when looking for an artist: without case, accents or spaces around.
    public static string NameKey(string name) => string.Concat(name.Trim().ToLowerInvariant().Normalize(NormalizationForm.FormD)
        .Where(letter => CharUnicodeInfo.GetUnicodeCategory(letter) != UnicodeCategory.NonSpacingMark)).Normalize(NormalizationForm.FormC);

    private static string? LargestImage(IEnumerable<Proto> images) =>
        images.OrderByDescending(image => image.Signed(3) ?? 0).Select(image => SpotifyIds.Image(image.Bytes(1))).FirstOrDefault(url => url is not null);

    /// `MainViewResponse.hits`: tracks, albums, artists and playlists; video entries are left out.
    public static List<Music> Search(byte[] data)
    {
        var hits = new List<Music>();
        foreach (var entity in new Proto(data).Messages(1))
        {
            if (entity.Text(1) is not { } uri || entity.Text(2) is not { Length: > 0 } title || hits.Any(hit => hit.Id == uri)) continue;
            MusicKind? kind = uri.StartsWith("spotify:artist:") ? MusicKind.Artist : uri.StartsWith("spotify:track:") ? MusicKind.Track
                : uri.StartsWith("spotify:album:") ? MusicKind.Album : uri.StartsWith("spotify:playlist:") ? MusicKind.Playlist : null;
            if (kind is not { } known) continue;
            var track = known == MusicKind.Track ? entity.Message(5) : null;
            if (track?.Number(14) is 3 or 4) continue;
            var subtitle = known switch
            {
                MusicKind.Track => string.Join(", ", track?.Messages(4).Select(artist => artist.Text(2)).OfType<string>() ?? []),
                MusicKind.Album => string.Join(", ", entity.Message(6)?.Texts(1) ?? []),
                MusicKind.Playlist => entity.Message(7)?.Number(3) is { } count ? Format.SongCount((int)count) : "",
                _ => "Artist",
            };
            var seconds = Math.Clamp(track?.Message(18)?.Number(1) ?? 0, 0, 2_000_000);
            // The answer does not name a playlist's owner; its page counts the songs itself.
            hits.Add(new(uri, title, subtitle, known, SpotifyIds.Artwork(entity.Text(3)), (int)seconds * 1000, Owner: known == MusicKind.Playlist ? "" : null));
        }
        return hits;
    }
}
