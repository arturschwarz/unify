using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Unify;

/// One format of a video, as the player endpoint describes it. The height is 0 for audio.
public sealed record YouTubeFormat(
    int Itag, string? Url, string? SignatureCipher, string MimeType, int Bitrate, long ContentLength, int Height = 0);

/// A titled row of YouTube Music's Home or New releases page.
public sealed record HomeShelf(string Title, IReadOnlyList<Music> Items) { public string Id => Title.ToLowerInvariant(); }

/// An artist's page on YouTube Music: their albums, singles and EPs, and the artists it relates.
public sealed record ArtistPage(IReadOnlyList<Music> Releases, IReadOnlyList<Music> Related);

public sealed record ArtistLink(string Name, string BrowseId);

/// Parsers for InnerTube answers (music.youtube.com's WEB_REMIX client and the player endpoint).
public static class YouTubeParsing
{
    private const string DurationPattern = @"\d{1,2}(:\d{2}){1,2}";
    private static readonly HashSet<string> TypeLabels = ["Song", "Video", "Episode"];
    private const string AlbumPage = "MUSIC_PAGE_TYPE_ALBUM";
    /// "233M plays", "15M views": a row's audience, never its artist.
    private const string CountPattern = @"[\d.,]+[KMB]? (?:plays|views)";

    /// Every track row of a search, browse or continuation answer.
    public static List<Music> TrackRows(JsonNode? response) =>
        JsonReading.Walk(response).Select(node => node.Obj("musicResponsiveListItemRenderer")).OfType<JsonObject>()
            .Select(TrackRow).OfType<Music>().ToList();

    /// Every playlist among a search answer's rows.
    public static List<Music> PlaylistRows(JsonNode? response)
    {
        var rows = new List<Music>();
        foreach (var node in JsonReading.Walk(response))
        {
            if (node.Obj("musicResponsiveListItemRenderer") is not { } renderer) continue;
            var browseId = renderer.Obj("navigationEndpoint").Obj("browseEndpoint").Str("browseId") ?? "";
            if (!browseId.StartsWith("VL") || browseId.StartsWith("VLSE")) continue;
            var columns = renderer.Objs("flexColumns").Select(column => string.Concat(Runs(column).Select(run => JsonReading.Text(run["text"]))).Trim()).ToList();
            if (columns.FirstOrDefault() is not { Length: > 0 } title) continue;
            var image = renderer.Obj("thumbnail").Obj("musicThumbnailRenderer").Obj("thumbnail").Objs("thumbnails").LastOrDefault().Str("url");
            rows.Add(new Music(YouTubeIds.Playlist + browseId[2..], title, columns.ElementAtOrDefault(1) ?? "", MusicKind.Playlist, image is null ? null : LargestImage(image, "")));
        }
        return rows.DistinctBy(playlist => playlist.Id).ToList();
    }

    private static List<JsonObject> Runs(JsonObject? column) =>
        column.Obj("musicResponsiveListItemFlexColumnRenderer").Obj("text").Objs("runs");

    public static Music? TrackRow(JsonObject renderer)
    {
        var flex = renderer.Objs("flexColumns");
        var titleRun = Runs(flex.FirstOrDefault()).FirstOrDefault();
        if (titleRun.Str("text") is not { } title) return null;
        var videoId = titleRun.Obj("navigationEndpoint").Obj("watchEndpoint").Str("videoId") ?? renderer.Obj("playlistItemData").Str("videoId");
        if (videoId is null) return null;
        // Groups of runs separated by bullets: [type label], artists, album or views, duration.
        var groups = new List<List<JsonObject>>();
        foreach (var column in flex.Skip(1))
        {
            var current = new List<JsonObject>();
            foreach (var run in Runs(column))
            {
                if (JsonReading.Text(run["text"]) == " • ")
                {
                    if (current.Count > 0) groups.Add(current);
                    current = [];
                }
                else current.Add(run);
            }
            if (current.Count > 0) groups.Add(current);
        }
        var texts = groups.Select(group => string.Concat(group.Select(run => JsonReading.Text(run["text"]))).Trim()).ToList();
        var fixedText = renderer.Objs("fixedColumns").FirstOrDefault().Obj("musicResponsiveListItemFixedColumnRenderer")
            .Obj("text").Objs("runs").FirstOrDefault().Str("text");
        var duration = texts.LastOrDefault(text => text.Matches(DurationPattern)) ?? (fixedText?.Matches(DurationPattern) == true ? fixedText : null);
        var albumIndex = groups.FindIndex(group => group.Any(run => PageType(run) == AlbumPage));
        var artist = texts.Where((text, index) => text.Length > 0 && !text.Matches(DurationPattern) && index != albumIndex
            && !(index == 0 && TypeLabels.Contains(text)) && !text.Matches(CountPattern)).FirstOrDefault() ?? "";
        var thumbnails = renderer.Obj("thumbnail").Obj("musicThumbnailRenderer").Obj("thumbnail").Objs("thumbnails");
        return new Music(YouTubeIds.Track + videoId, title, artist, MusicKind.Track, LargestImage(thumbnails.LastOrDefault().Str("url"), videoId),
            duration is null ? 0 : DurationMs(duration), albumIndex >= 0 ? texts[albumIndex] : "");
    }

    private static string? PageType(JsonObject run) => run.Obj("navigationEndpoint").Obj("browseEndpoint")
        .Obj("browseEndpointContextSupportedConfigs").Obj("browseEndpointContextMusicConfig").Str("pageType");

    public static int DurationMs(string text) =>
        text.Split(':').Aggregate(0, (sum, part) => sum * 60 + (int.TryParse(part, out var number) ? number : 0)) * 1000;

    /// Album art is served at any size: ask for a large square. Video stills fall back to their HD frame.
    public static string? LargestImage(string? url, string videoId)
    {
        if (url is null) return videoId.Length == 0 ? null : $"https://i.ytimg.com/vi/{videoId}/hqdefault.jpg";
        return url.Contains("googleusercontent.com") || url.Contains("ggpht.com") ? Regex.Replace(url, @"=w\d+-h\d+.*$", "=w544-h544-l90-rj") : url;
    }

    /// The next page token; [preferShelf] reads it from the track shelf rather than from suggestions.
    public static string? Continuation(JsonObject response, bool preferShelf)
    {
        var root = preferShelf ? JsonReading.First(response, node => node.Obj("musicPlaylistShelfRenderer")) ?? response : response;
        return JsonReading.First(root, node => node.Obj("continuationCommand").Str("token"))
            ?? JsonReading.First(root, node => node.Obj("nextContinuationData").Str("continuation"));
    }

    public static string? PlaylistTitle(JsonObject response) => JsonReading.First(response, node =>
        (node.Obj("musicResponsiveHeaderRenderer") ?? node.Obj("musicDetailHeaderRenderer")
            ?? node.Obj("musicEditablePlaylistDetailHeaderRenderer").Obj("header").Obj("musicResponsiveHeaderRenderer"))
        .Obj("title").Objs("runs").FirstOrDefault().Str("text"));

    public static string? PlaylistImage(JsonObject response) =>
        JsonReading.First(response, node => node.Obj("musicResponsiveHeaderRenderer").Obj("thumbnail").Obj("musicThumbnailRenderer")
            .Obj("thumbnail").Objs("thumbnails").LastOrDefault().Str("url")) is { } url ? LargestImage(url, "") : null;

    private static YouTubeFormat Format(JsonObject format, string mime, int height = 0) => new(
        format.Int("itag") ?? 0, format.Str("url"), format.Str("signatureCipher") ?? format.Str("cipher"), mime,
        format.Int("bitrate") ?? 0, format.Long("contentLength") ?? -1, height);

    /// Audio-only formats: AAC in MP4. Opus in WebM is left out.
    public static List<YouTubeFormat> AudioFormats(JsonObject response)
    {
        var data = response.Obj("streamingData");
        return data.Objs("adaptiveFormats").Concat(data.Objs("formats"))
            .Where(format => format.Str("mimeType")?.StartsWith("audio/mp4") == true).Select(format => Format(format, format.Str("mimeType")!)).ToList();
    }

    /// Picture-only formats: H.264 in MP4. VP9 and AV1 copies are left out.
    public static List<YouTubeFormat> VideoFormats(JsonObject response) =>
        response.Obj("streamingData").Objs("adaptiveFormats")
            .Where(format => format.Str("mimeType") is { } mime && mime.StartsWith("video/mp4") && mime.Contains("avc1") && format.Int("height") > 0)
            .Select(format => Format(format, format.Str("mimeType")!, format.Int("height")!.Value)).ToList();

    /// The tallest picture at or under [maxHeight] first; past that, the smallest one over it.
    public static List<YouTubeFormat> PreferredVideo(List<YouTubeFormat> formats, int maxHeight) =>
    [
        .. formats.Where(format => format.Height <= maxHeight).OrderByDescending(format => format.Height).ThenByDescending(format => format.Bitrate),
        .. formats.Where(format => format.Height > maxHeight).OrderBy(format => format.Height).ThenByDescending(format => format.Bitrate),
    ];

    /// Highest bitrate first; formats with a known length first, since the player can then seek in them.
    public static List<YouTubeFormat> PreferredOrder(List<YouTubeFormat> formats) =>
        formats.OrderByDescending(format => format.ContentLength > 0).ThenByDescending(format => format.Bitrate).ToList();

    private static string MatchingKey(string text) =>
        Regex.Replace(Regex.Replace(text.ToLowerInvariant(), @"[(\[][^)\]]*[)\]]", " "), @"[^\p{L}\p{N}]+", " ").Trim();

    /// Official uploads that exist only as videos are kept when their channel is an artist the songs
    /// shelf already shows; covers and lyric videos come from channels it does not show.
    public static List<Music> MergeVideoUploads(List<Music> songs, List<Music> videos)
    {
        if (videos.Count == 0) return songs;
        string Key(Music music) => $"{MatchingKey(music.Title)}|{MatchingKey(music.Subtitle)}";
        var artists = songs.Select(song => MatchingKey(song.Subtitle)).ToHashSet();
        var ids = songs.Select(song => song.Id).ToHashSet();
        var keys = songs.Select(Key).ToHashSet();
        var kept = new Dictionary<int, Music>();
        for (var rank = 0; rank < videos.Count; rank++)
        {
            var known = songs.Count == 0 || artists.Contains(MatchingKey(videos[rank].Subtitle));
            if (known && !ids.Contains(videos[rank].Id) && keys.Add(Key(videos[rank]))) kept[rank] = videos[rank];
        }
        if (kept.Count == 0) return songs;
        var merged = new List<Music>();
        for (var rank = 0; rank < Math.Max(songs.Count, videos.Count); rank++)
        {
            if (rank < songs.Count) merged.Add(songs[rank]);
            if (kept.TryGetValue(rank, out var video)) merged.Add(video);
        }
        return merged;
    }

    // Signed-in pages

    public static YouTubeAccountInfo? AccountMenu(JsonObject response)
    {
        var header = JsonReading.First(response, node => node.Obj("activeAccountHeaderRenderer"));
        if (JsonReading.RunsText(header.Obj("accountName")) is not { } name) return null;
        var handle = JsonReading.RunsText(header.Obj("channelHandle")) ?? JsonReading.RunsText(header.Obj("email")) ?? "";
        return new(name, handle, header.Obj("accountPhoto").Objs("thumbnails").LastOrDefault().Str("url"));
    }

    /// The playlists of a "Save to playlist" answer (`playlistAddToOptionRenderer`). Liked Music and
    /// Watch Later are left out: songs go there by being liked or saved, not added.
    public static List<YouTubePlaylistOption> AddToPlaylistOptions(JsonObject response)
    {
        var options = new List<YouTubePlaylistOption>();
        var seen = new HashSet<string>();
        foreach (var node in JsonReading.Walk(response))
        {
            if (node.Obj("playlistAddToOptionRenderer") is not { } option || option.Str("playlistId") is not { } id) continue;
            if (id is "LM" or "WL" || !seen.Add(id)) continue;
            options.Add(new(id, JsonReading.RunsText(option.Obj("title")) ?? "Playlist", option.Str("containsSelectedVideos") == "ALL"));
        }
        return options;
    }

    /// What `browse/edit_playlist` takes to add [videoIds] to [playlistId] (with or without its `VL`
    /// or app prefix): one `ACTION_ADD_VIDEO` for each, in order.
    public static JsonObject AddToPlaylistBody(IEnumerable<string> videoIds, string playlistId)
    {
        var bare = BarePlaylist(playlistId);
        return new JsonObject
        {
            ["playlistId"] = bare,
            ["actions"] = new JsonArray([.. videoIds.Select(id => new JsonObject { ["action"] = "ACTION_ADD_VIDEO", ["addedVideoId"] = id })]),
        };
    }

    /// A playlist's own id, without the app's prefix or the `VL` of its page.
    public static string BarePlaylist(string id)
    {
        if (id.StartsWith(YouTubeIds.Playlist)) id = id[YouTubeIds.Playlist.Length..];
        return id.StartsWith("VL") ? id[2..] : id;
    }

    /// Playlist cards of the library grid. The "New playlist" card and podcast lists are left out.
    public static List<Music> LibraryPlaylists(JsonObject response)
    {
        var playlists = new List<Music>();
        foreach (var node in JsonReading.Walk(response))
        {
            if (node.Obj("musicTwoRowItemRenderer") is not { } card || card.Obj("title").Objs("runs").FirstOrDefault() is not { } titleRun) continue;
            var browseId = (titleRun.Obj("navigationEndpoint") ?? card.Obj("navigationEndpoint")).Obj("browseEndpoint").Str("browseId") ?? "";
            if (!browseId.StartsWith("VL") || browseId.StartsWith("VLSE") || titleRun.Str("text") is not { } title) continue;
            var subtitleRuns = card.Obj("subtitle").Objs("runs");
            var image = card.Obj("thumbnailRenderer").Obj("musicThumbnailRenderer").Obj("thumbnail").Objs("thumbnails").LastOrDefault().Str("url");
            playlists.Add(new Music(YouTubeIds.Playlist + browseId[2..], title, JsonReading.RunsText(card.Obj("subtitle")) ?? "", MusicKind.Playlist,
                image is null ? null : LargestImage(image, ""), Owner: subtitleRuns.Count >= 3 ? subtitleRuns[0].Str("text") : null));
        }
        return playlists;
    }

    // Home and New releases

    /// The page's rows of songs, albums, playlists and artists, in order. Podcasts are left out, as
    /// are rows with nothing to show (the moods and genres buttons).
    public static List<HomeShelf> Shelves(JsonObject response)
    {
        var sections = JsonReading.First(response, node => node.Obj("sectionListRenderer") ?? node.Obj("sectionListContinuation"));
        var shelves = new List<HomeShelf>();
        foreach (var section in sections.Objs("contents"))
        {
            var shelf = section.Obj("musicCarouselShelfRenderer") is { } carousel
                ? Shelf(JsonReading.RunsText(carousel.Obj("header").Obj("musicCarouselShelfBasicHeaderRenderer").Obj("title")), carousel.Objs("contents"))
                : section.Obj("musicShelfRenderer") is { } plain ? Shelf(JsonReading.RunsText(plain.Obj("title")), plain.Objs("contents")) : null;
            if (shelf is not null) shelves.Add(shelf);
        }
        return Merged(shelves);
    }

    /// Shelves of the same title (a later page repeats some) become one, in the first one's place.
    public static List<HomeShelf> Merged(IEnumerable<HomeShelf> shelves) =>
        shelves.GroupBy(shelf => shelf.Id)
            .Select(same => new HomeShelf(same.First().Title, same.SelectMany(shelf => shelf.Items).DistinctBy(item => item.Id).ToList())).ToList();

    /// The token of the Home page's next rows.
    public static string? SectionContinuation(JsonObject response) =>
        JsonReading.First(response, node => node.Obj("nextContinuationData").Str("continuation"));

    private static HomeShelf? Shelf(string? title, List<JsonObject> rows)
    {
        if (title is null) return null;
        var items = rows.Select(row => row.Obj("musicTwoRowItemRenderer") is { } card ? Card(card)
            : row.Obj("musicResponsiveListItemRenderer") is { } track && !IsPodcast(track) ? TrackRow(track) : null).OfType<Music>().ToList();
        return items.Count == 0 ? null : new HomeShelf(title, items);
    }

    /// A two-row card: a song or video (it carries a watch endpoint), or a page to open.
    private static Music? Card(JsonObject renderer)
    {
        var titleRun = renderer.Obj("title").Objs("runs").FirstOrDefault();
        if (IsPodcast(renderer) || titleRun.Str("text") is not { } title) return null;
        var endpoint = renderer.Obj("navigationEndpoint") ?? titleRun.Obj("navigationEndpoint");
        var subtitle = JsonReading.RunsText(renderer.Obj("subtitle")) ?? "";
        var thumbnail = renderer.Obj("thumbnailRenderer").Obj("musicThumbnailRenderer").Obj("thumbnail").Objs("thumbnails").LastOrDefault().Str("url");
        if (endpoint.Obj("watchEndpoint").Str("videoId") is { } videoId)
        {
            // "Artist • 4.1M views": only the artist names the song.
            var artist = subtitle.Split(" • ").FirstOrDefault(part => part is not ("Song" or "Video")) ?? "";
            return new Music(YouTubeIds.Track + videoId, title, artist, MusicKind.Track, LargestImage(thumbnail, videoId));
        }
        var browse = endpoint.Obj("browseEndpoint");
        if (browse.Str("browseId") is not { } browseId) return null;
        var page = browse.Obj("browseEndpointContextSupportedConfigs").Obj("browseEndpointContextMusicConfig").Str("pageType");
        var image = thumbnail is null ? null : LargestImage(thumbnail, "");
        if (page == AlbumPage)
        {
            // An album plays as the playlist its play button names.
            var playlist = JsonReading.First(renderer.Obj("thumbnailOverlay"),
                node => node.Obj("watchPlaylistEndpoint").Str("playlistId") ?? node.Obj("watchEndpoint").Str("playlistId"));
            return playlist is null ? null : new Music(YouTubeIds.Playlist + playlist, title, subtitle, MusicKind.Album, image);
        }
        if (page == "MUSIC_PAGE_TYPE_ARTIST") return new Music(YouTubeIds.Artist + browseId, title, "Artist", MusicKind.Artist, image);
        if (!browseId.StartsWith("VL") || browseId.StartsWith("VLSE")) return null;
        return new Music(YouTubeIds.Playlist + browseId[2..], title, subtitle, MusicKind.Playlist, image);
    }

    private static bool IsPodcast(JsonObject renderer) => JsonReading.Walk(renderer).Any(node =>
    {
        var kind = node.Obj("watchEndpointMusicConfig").Str("musicVideoType") ?? node.Obj("browseEndpointContextMusicConfig").Str("pageType") ?? "";
        return kind.Contains("PODCAST") || kind.Contains("EPISODE") || kind.Contains("NON_MUSIC");
    });

    /// Whether [videoId] has a picture of its own, from its row in a YouTube Music `next` answer; null
    /// when the answer has no such row. A "song" (`MUSIC_VIDEO_TYPE_ATV`) is an art track: its picture
    /// is only the cover, which Unify shows itself.
    public static bool? HasMusicVideo(JsonObject response, string videoId)
    {
        var row = JsonReading.First(response, node => node.Obj("playlistPanelVideoRenderer") is { } row && row.Str("videoId") == videoId ? row : null);
        if (row is null) return null;
        return JsonReading.First(row, node => node.Obj("watchEndpointMusicConfig").Str("musicVideoType")) != "MUSIC_VIDEO_TYPE_ATV";
    }

    // Artists

    /// Every artist a response credits with a link to their page, each once, in order.
    public static List<ArtistLink> ArtistLinks(JsonNode? response)
    {
        var links = new List<ArtistLink>();
        foreach (var node in JsonReading.Walk(response))
            if (node.Str("text") is { } name && PageType(node) == "MUSIC_PAGE_TYPE_ARTIST"
                && node.Obj("navigationEndpoint").Obj("browseEndpoint").Str("browseId") is { } id && links.All(link => link.BrowseId != id))
                links.Add(new(name, id));
        return links;
    }

    /// The releases and related artists of an artist's page. Releases name [artist], since the page
    /// leaves the artist out of their lines; what the artist only appears on is left out.
    public static ArtistPage ArtistPageOf(JsonObject response, string artist)
    {
        var releases = new List<Music>();
        var related = new List<Music>();
        var seen = new HashSet<string>();
        foreach (var shelf in Shelves(response))
        {
            if (shelf.Id.Contains("featured") || shelf.Id.Contains("appears")) continue;
            foreach (var item in shelf.Items.Where(item => seen.Add(item.Id)))
            {
                if (item.Kind == MusicKind.Album)
                    releases.Add(item with { Subtitle = string.Join(" • ", new[] { artist, item.Subtitle }.Where(part => part.Length > 0)) });
                else if (item.Kind == MusicKind.Artist) related.Add(item);
            }
        }
        return new(releases, related);
    }

    /// The year a release line names ("Single • 2025"), if any.
    public static int? ReleaseYear(string subtitle) =>
        subtitle.Split(" • ").Reverse().Select(part => part.Trim())
            .Where(part => part.Length == 4 && int.TryParse(part, out var year) && year is >= 1900 and <= 2100)
            .Select(part => (int?)int.Parse(part)).FirstOrDefault();
}
