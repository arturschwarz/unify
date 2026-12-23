using System.Text.Json.Nodes;
using Avalonia;

namespace Unify.Tests;

/// The Home page parsers, the new music picks and the music video choices, checked with hand-built answers.
public class HomeAndVideoTests
{
    private static object Text(string text) => Make.Runs(text);
    private static object Carousel(string title, params object[] contents) => new
    {
        musicCarouselShelfRenderer = new { header = new { musicCarouselShelfBasicHeaderRenderer = new { title = Text(title) } }, contents },
    };
    private static JsonObject Page(params object[] sections) => Make.Json(new
    {
        contents = new { singleColumnBrowseResultsRenderer = new { tabs = new[] { new { tabRenderer = new { content = new { sectionListRenderer = new { contents = sections } } } } } } },
    });
    private static object Browse(string id, string type) => new
    {
        browseEndpoint = new { browseId = id, browseEndpointContextSupportedConfigs = new { browseEndpointContextMusicConfig = new { pageType = "MUSIC_PAGE_TYPE_" + type } } },
    };
    private static object Watch(string id) => new { watchEndpoint = new { videoId = id } };
    private static object Card(string title, string subtitle, object endpoint, string? play = null) => new
    {
        musicTwoRowItemRenderer = new
        {
            title = Text(title), subtitle = Text(subtitle), navigationEndpoint = endpoint,
            thumbnailOverlay = play is null ? null : new
            {
                musicItemThumbnailOverlayRenderer = new { content = new { musicPlayButtonRenderer = new { playNavigationEndpoint = new { watchPlaylistEndpoint = new { playlistId = play } } } } },
            },
        },
    };

    [Fact]
    public void ShelvesReadAlbumsPlaylistsArtistsAndSongs()
    {
        object Flex(object text) => new { musicResponsiveListItemFlexColumnRenderer = new { text } };
        var song = new
        {
            musicResponsiveListItemRenderer = new
            {
                flexColumns = new[] { Flex(new { runs = new[] { new { text = "Quick", navigationEndpoint = Watch("q1") } } }), Flex(Make.Runs("Singer", " • ", "2.5B plays")) },
            },
        };
        var shelves = YouTubeParsing.Shelves(Page(
            Carousel("Albums & singles",
                Card("Record", "Album • Band", Browse("MPREb_1", "ALBUM"), "OLAK5uy_a"), Card("No button", "Album", Browse("MPREb_2", "ALBUM")),
                Card("Chill", "Mix", Browse("VLRDCLAK5uy_b", "PLAYLIST")), Card("Band", "1M subscribers", Browse("UCabc", "ARTIST")),
                Card("Show", "Podcast", Browse("MPSPx", "PODCAST_SHOW_DETAIL_PAGE")), Card("Clip", "Someone • 4.1M views", Watch("v1"))),
            Carousel("Moods", new { musicNavigationButtonRenderer = new { } }), Carousel("Quick picks", song)));
        Assert.Equal(["Albums & singles", "Quick picks"], shelves.Select(shelf => shelf.Title));
        var items = shelves[0].Items;
        Assert.Equal(["ytm:playlist:OLAK5uy_a", "ytm:playlist:RDCLAK5uy_b", "ytm:artist:UCabc", "ytm:track:v1"], items.Ids());
        Assert.Equal([MusicKind.Album, MusicKind.Playlist, MusicKind.Artist, MusicKind.Track], items.Select(item => item.Kind));
        Assert.Equal(("Album • Band", "Someone", "Singer"), (items[0].Subtitle, items[^1].Subtitle, shelves[1].Items[0].Subtitle));
    }

    [Fact]
    public void ShelvesOfTheNextPageJoinTheirNamesakes()
    {
        object One(string id) => Card(id, "", Watch(id));
        var first = YouTubeParsing.Shelves(Page(Carousel("Winter", One("a")), Carousel("Hits", One("b"))));
        var next = YouTubeParsing.Shelves(Make.Json(new { continuationContents = new { sectionListContinuation = new { contents = new[] { Carousel("winter", One("a"), One("c")) } } } }));
        var merged = YouTubeParsing.Merged(first.Concat(next));
        Assert.Equal(["Winter", "Hits"], merged.Select(shelf => shelf.Title));
        Assert.Equal(["a", "c"], merged[0].Items.Titles());
        Assert.Equal("t", YouTubeParsing.SectionContinuation(Make.Json(new { x = new { nextContinuationData = new { continuation = "t" } } })));
    }

    [Fact]
    public void OnlyVideosWithAPictureOfTheirOwnShowIt()
    {
        object Row(string id, string type) => new
        {
            playlistPanelVideoRenderer = new
            {
                videoId = id, navigationEndpoint = new { watchEndpoint = new { watchEndpointMusicSupportedConfigs = new { watchEndpointMusicConfig = new { musicVideoType = type } } } },
            },
        };
        var queue = Make.Json(new { contents = new[] { Row("other", "MUSIC_VIDEO_TYPE_ATV"), Row("x", "MUSIC_VIDEO_TYPE_UGC") } });
        Assert.True(YouTubeParsing.HasMusicVideo(queue, "x"));
        Assert.False(YouTubeParsing.HasMusicVideo(queue, "other"));
        Assert.Null(YouTubeParsing.HasMusicVideo(Make.Json("""{"playabilityStatus":{"status":"LOGIN_REQUIRED"}}"""), "x"));
    }

    [Fact]
    public void VideoFormatsAreH264UpToTheScreenHeight()
    {
        var answer = Make.Json("""
            {"streamingData":{"adaptiveFormats":[
              {"itag":313,"mimeType":"video/webm; codecs=\"vp9\"","height":2160,"url":"https://a"},
              {"itag":399,"mimeType":"video/mp4; codecs=\"av01.0.08M.08\"","height":1080,"url":"https://b"},
              {"itag":137,"mimeType":"video/mp4; codecs=\"avc1.640028\"","height":1080,"bitrate":4000000,"url":"https://c"},
              {"itag":136,"mimeType":"video/mp4; codecs=\"avc1.4d401f\"","height":720,"bitrate":2000000,"url":"https://d"},
              {"itag":264,"mimeType":"video/mp4; codecs=\"avc1.640032\"","height":1440,"bitrate":8000000,"url":"https://e"},
              {"itag":140,"mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","url":"https://f"}]}}
            """);
        var formats = YouTubeParsing.VideoFormats(answer);
        Assert.Equal([136, 137, 264], formats.Select(format => format.Itag).Order());
        Assert.Equal([137, 136, 264], YouTubeParsing.PreferredVideo(formats, 1080).Select(format => format.Itag));
        Assert.Equal([136, 137, 264], YouTubeParsing.PreferredVideo(formats, 480).Select(format => format.Itag));
        Assert.Equal(136, YouTubeMedia.Video(720).Formats(answer)[0].Itag);
        Assert.Equal([140], YouTubeMedia.Audio.Formats(answer).Select(format => format.Itag));
    }

    [Fact]
    public void WhenTheVideoLoadsAndShows()
    {
        var on = new VideoPreference(true, MusicSource.YoutubeMusic, null);
        Assert.True(on.Shows && on.Loads(false));
        var off = new VideoPreference(false, MusicSource.YoutubeMusic, null);
        Assert.False(off.Shows || off.Loads(true));
        var other = new VideoPreference(true, MusicSource.Spotify, null);
        Assert.False(other.Shows || other.Loads(false));
        var asked = new VideoPreference(false, MusicSource.Spotify, true);
        Assert.True(asked.Loads(true));
        Assert.False(asked.Loads(false));
        var cover = new VideoPreference(true, MusicSource.YoutubeMusic, false);
        Assert.False(cover.Shows || cover.ShowsInTray);
        Assert.True(cover.Loads(true));
        var tray = new VideoPreference(false, MusicSource.Spotify, null);
        Assert.True(tray.ShowsInTray && tray.Loads(false, trayShown: true));
        Assert.False(tray.Loads(false, trayShown: false));
        Assert.False((off with { Choice = false }).Loads(false, trayShown: true));
    }

    // Black bars baked into a video

    private static byte[] Frame(int left, int right, int top, int bottom)
    {
        var luma = Enumerable.Repeat((byte)16, 200 * 100).ToArray();
        for (var y = top; y < bottom; y++) luma.AsSpan(y * 200 + left, right - left).Fill(180);
        return luma;
    }

    [Fact]
    public void BlackBarsAreFound()
    {
        var wide = VideoBars.Lit(Frame(0, 200, 13, 87), 200, 100, 200)!.Value;
        Assert.Equal((0, 0.13, 1, 0.87), (wide.X, Math.Round(wide.Y, 6), wide.Width, Math.Round(wide.Bottom, 6)));
        var luma = Frame(25, 175, 0, 100);
        luma[5 * 200 + 10] = 255;
        var pillars = VideoBars.Lit(luma, 200, 100, 200)!.Value;
        Assert.Equal((0.125, 0.875, 0), (pillars.X, pillars.Right, pillars.Y));
        Assert.Null(VideoBars.Lit(Frame(0, 0, 0, 0), 200, 100, 200));

        Assert.Equal(VideoBars.WholeFrame, VideoBars.Content(new(0.005, 0.004, 0.99, 0.99)));
        Assert.Equal(VideoBars.WholeFrame, VideoBars.Content(new(0.4, 0.4, 0.2, 0.2)));
        var dark = VideoBars.Content(new(0, 0.053, 0.73, 0.894));
        Assert.Equal((0, 1, 0.053, 0.947), (dark.X, dark.Width, Math.Round(dark.Y, 6), Math.Round(dark.Bottom, 6)));
    }

    [Fact]
    public void TheFrameIsLaidOutSoThePictureCoversTheView()
    {
        var view = new Size(300, 320);
        var content = new Rect(0, 0.13, 1, 0.74);
        var frame = VideoBars.Covering(view, 16.0 / 9, content);
        var picture = new Rect(frame.X + content.X * frame.Width, frame.Y + content.Y * frame.Height, content.Width * frame.Width, content.Height * frame.Height);
        Assert.True(picture.X <= 0 && picture.Y <= 0 && picture.Right >= view.Width && picture.Bottom >= view.Height);
        Assert.Equal(150, picture.Center.X, 3);
        Assert.Equal(160, picture.Center.Y, 3);
    }

    // New music

    private static Music Song(string id, string artist) => new("ytm:track:" + id, id, artist, MusicKind.Track);
    private static Music Release(string id, string line) => new("ytm:playlist:" + id, id, line, MusicKind.Album);

    [Fact]
    public void PlaysWeighMoreThanSongsKeptAndTheLeadArtistCounts()
    {
        var plays = Enumerable.Range(0, 3).Select(at => new Play(Song("p" + at, "Justice, Tame Impala"), DateTimeOffset.Now));
        var library = Enumerable.Range(0, 5).Select(at => Song("k" + at, "Altare feat. LIANN")).Append(Song("k0", "Altare feat. LIANN")).Append(Song("x", "Corbin"));
        Assert.Equal([new("Justice", 9), new("Altare", 5), new("Corbin", 1)], NewMusicPicks.Taste(plays, library));
        Assert.Equal(2026, YouTubeParsing.ReleaseYear("Altare • Single • 2026"));
        Assert.Null(YouTubeParsing.ReleaseYear("Single • Altare"));
        Assert.Equal(["justice", "tame impala", "sza"], NewMusicPicks.Credits("Single • Justice, Tame Impala & SZA • 2026"));
    }

    [Fact]
    public void RecentReleasesFillTheShelves()
    {
        ArtistReleases[] own = [
            new("Justice", 9, [Release("j-old", "Justice • Album • 2016"), Release("j-last", "Justice • Single • 2025"), Release("j-new", "Justice • Album • 2026")]),
            new("Altare", 5, Enumerable.Range(1, 5).Select(at => Release("a" + at, "Altare • Single • 2026")).ToList())];
        var picked = Assert.Single(NewMusicPicks.Shelves(own, [], [], 2026)).Items.Titles();
        Assert.Equal(("j-new", "j-last"), (picked[0], picked[^1]));
        Assert.DoesNotContain("j-old", picked);
        Assert.Equal(NewMusicPicks.PerArtist, picked.Count(title => title.StartsWith('a')));

        var shelves = NewMusicPicks.Shelves([new("Justice", 9, [Release("j", "Justice • Single • 2026")])], [new("Daft Punk", 3, [Release("d", "Daft Punk • Album • 2026")])],
            [Release("other", "Single • Someone Else"), Release("with-justice", "Single • Kavinsky & Justice"), Release("j", "Single • Justice"), new("ytm:artist:x", "Justice", "Artist", MusicKind.Artist)], 2026);
        Assert.Equal(["New from Your Artists", "New for Your Taste"], shelves.Select(shelf => shelf.Title));
        Assert.Equal(["d", "with-justice"], shelves[1].Items.Titles());
        Assert.Empty(NewMusicPicks.Shelves([new("Justice", 9, [Release("old", "Justice • Album • 2007")])], [], [Release("x", "Single • Someone")], 2026));
    }

    [Fact]
    public void ArtistLinksAndPagesAreRead()
    {
        var artist = new { text = "Justice", navigationEndpoint = Browse("UCjustice", "ARTIST") };
        var album = new { text = "Hyperdrama", navigationEndpoint = Browse("MPREb_x", "ALBUM") };
        Assert.Equal([new("Justice", "UCjustice")], YouTubeParsing.ArtistLinks(Make.Json(new { contents = new[] { new { runs = new[] { artist, album } }, new { runs = new[] { artist } } } })));
        var parsed = YouTubeParsing.ArtistPageOf(Make.Json(new { contents = new { sectionListRenderer = new { contents = new[] {
            Carousel("Albums", Card("Hyperdrama", "Album • 2024", Browse("MPREb_1", "ALBUM"), "OLAK1")), Carousel("Singles & EPs", Card("Generator", "2026", Browse("MPREb_2", "ALBUM"), "OLAK2")),
            Carousel("Featured on", Card("Other", "Album • 2026", Browse("MPREb_3", "ALBUM"), "OLAK3")), Carousel("Fans might also like", Card("Daft Punk", "1M subscribers", Browse("UCdaft", "ARTIST"))) } } } }), "Justice");
        Assert.Equal(["ytm:playlist:OLAK1", "ytm:playlist:OLAK2"], parsed.Releases.Ids());
        Assert.Equal(["Justice • Album • 2024", "Justice • 2026"], parsed.Releases.Select(release => release.Subtitle));
        Assert.Equal(["ytm:artist:UCdaft"], parsed.Related.Ids());
    }
}
