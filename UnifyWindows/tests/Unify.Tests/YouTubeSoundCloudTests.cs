using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace Unify.Tests;

/// Parsers and scoring checked with hand-built answers (doubles). Nothing here talks to the services.
public class YouTubeSoundCloudTests
{
    private static object Flex(object text) => new { musicResponsiveListItemFlexColumnRenderer = new { text } };
    private static JsonObject Row(string title, string video, string[][] columns, string? duration = null) => Make.Json(new
    {
        musicResponsiveListItemRenderer = new
        {
            flexColumns = columns.Select(column => Flex(Make.Runs(column)))
                .Prepend(Flex(new { runs = new[] { new { text = title, navigationEndpoint = new { watchEndpoint = new { videoId = video } } } } })).ToArray(),
            fixedColumns = duration is null ? [] : new object[] { new { musicResponsiveListItemFixedColumnRenderer = new { text = Make.Runs(duration) } } },
        },
    });

    [Fact]
    public void PlaylistsAreReadFromASearch()
    {
        static JsonObject Found(string browseId, string title) => Make.Json(new
        {
            musicResponsiveListItemRenderer = new
            {
                flexColumns = new[] { Flex(Make.Runs(title)), Flex(Make.Runs("Redlist", " • ", "354M views")) },
                thumbnail = new { musicThumbnailRenderer = new { thumbnail = new { thumbnails = new[] { new { url = "https://yt3.example/cover=s192" } } } } },
                navigationEndpoint = new { browseEndpoint = new { browseId } },
            },
        });
        var rows = YouTubeParsing.PlaylistRows(new JsonArray(Found("VLPL90s", "90's Hits"), Found("VLPL90s", "90's Hits"), Found("VLSE", "Episodes"), Found("UCartist", "An artist"), Row("A song", "abc", [["Someone"]])));
        var playlist = Assert.Single(rows);
        Assert.Equal((YouTubeIds.Playlist + "PL90s", "90's Hits", "Redlist • 354M views", MusicKind.Playlist), (playlist.Id, playlist.Title, playlist.Subtitle, playlist.Kind));
        Assert.NotNull(playlist.ImageUrl);
    }

    [Fact]
    public void FailuresSayWhy()
    {
        Assert.True(YouTubeFailure.IsBotCheck("Sign in to confirm you’re not a bot"));
        Assert.False(YouTubeFailure.IsBotCheck("Sign in to confirm your age"));
        Assert.Equal(YouTubeFailure.BotCheck, YouTubeFailure.Refused.Status);
        var anonymous = new YouTubeFailure("YouTube gave no audio address without a proof-of-origin token.", "OK");
        var token = YouTubeFailure.Explained(anonymous, new PoTokenFailure("The token page did not answer."));
        Assert.Equal("YouTube gives this song’s audio only with a proof-of-origin token, and Unify could not make one: The token page did not answer.", token.Message);
        Assert.Equal("OK", token.Status);
        Assert.Equal("YouTube gave no audio address without a proof-of-origin token. Your YouTube account could not open it either: Video unavailable.",
            YouTubeFailure.Explained(anonymous, new YouTubeFailure("Video unavailable.")).Message);
    }

    [Fact]
    public void TrackRowsReadArtistAndDuration()
    {
        var track = Assert.Single(YouTubeParsing.TrackRows(new JsonObject { ["contents"] = new JsonArray(Row("Get Lucky", "abc123", [["Song", " • ", "Daft Punk", " • ", "6:09"]])) }));
        Assert.Equal(("ytm:track:abc123", "Daft Punk", 369_000, "https://i.ytimg.com/vi/abc123/hqdefault.jpg"), (track.Id, track.Subtitle, track.DurationMs, track.ImageUrl));
        var counted = Assert.Single(YouTubeParsing.TrackRows(Row("Song", "v1", [["Singer"], ["233M plays"]], "3:20")));
        Assert.Equal(("Singer", 200_000), (counted.Subtitle, counted.DurationMs));
    }

    [Fact]
    public void AudioFormatsKeepAacOnlyAndPreferKnownLength()
    {
        var formats = YouTubeParsing.AudioFormats(Make.Json("""
            {"streamingData":{"adaptiveFormats":[
              {"itag":251,"mimeType":"audio/webm; codecs=\"opus\"","bitrate":160000,"url":"https://a"},
              {"itag":139,"mimeType":"audio/mp4; codecs=\"mp4a.40.5\"","bitrate":48000,"url":"https://b","contentLength":"1000"},
              {"itag":140,"mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","bitrate":130000,"url":"https://c"},
              {"itag":137,"mimeType":"video/mp4; codecs=\"avc1\"","bitrate":4000000,"url":"https://d"}]}}
            """));
        Assert.Equal([139, 140], formats.Select(format => format.Itag).Order());
        Assert.Equal([139, 140], YouTubeParsing.PreferredOrder(formats).Select(format => format.Itag));
    }

    [Fact]
    public void MatcherRefusesTheSameTitleByAnotherArtist()
    {
        var gravity = new MatchQuery("k", "Gravity", "Alexander, LAUTRE.", 192_111);
        Music Of(string id, string title, string artist, int ms) => new("ytm:track:" + id, title, artist, MusicKind.Track, DurationMs: ms);
        var other = Of("1", "Gravity", "Alex Alexander", 201_000);
        Assert.Null(TrackMatcher.BestMatch(gravity, [other], []));
        foreach (var (title, artist) in new[] { ("Gravity", "Alexander & LAUTRE."), ("Gravity", "Alexander und LAUTRE."),
                     ("Alexander & LAUTRE. - Gravity", "Tribal Trap"), ("Alexander | Gravity", "Uploads") })
        {
            var match = TrackMatcher.BestMatch(gravity, [other], [Of("2", title, artist, 193_000)]);
            Assert.Equal("ytm:track:2", match?.Music.Id);
            Assert.True(TrackMatcher.IsCertain(gravity, match), title);
        }
        Assert.Equal(["Gravity Alexander LAUTRE.", "Gravity Alexander"], TrackMatcher.SearchTexts(gravity));
        // The song's own title, repeated, is no proof of the artist.
        Assert.Null(TrackMatcher.BestMatch(gravity, [], [Of("3", "Gravity | Gravity", "Someone", 193_000)]));
    }

    [Fact]
    public void MatcherFindsTheRemixAskedFor()
    {
        var query = new MatchQuery("k", "Singularity - Altare Remix", "REMNANT.exe, Altare", 236_000);
        Music Of(string id, string title, int ms) => new("ytm:track:" + id, title, "REMNANT.exe", MusicKind.Track, DurationMs: ms);
        Assert.Equal("ytm:track:3", TrackMatcher.BestMatch(query, [Of("1", "Singularity", 236_000), Of("2", "Singularity (Someone Remix)", 236_000)],
            [Of("3", "REMNANT.exe - Singularity (Altare Remix)", 237_000)])?.Music.Id);
        Assert.Equal("Singularity - Altare Remix REMNANT.exe Altare", TrackMatcher.SearchTexts(query)[0]);
    }

    [Fact]
    public void MatcherPrefersTheStudioRecording()
    {
        var query = new MatchQuery("spotify:track:x", "Get Lucky (feat. Pharrell Williams)", "Daft Punk, Pharrell Williams", 369_000);
        Music Of(string id, string title, string artist, int ms) => new("ytm:track:" + id, title, artist, MusicKind.Track, DurationMs: ms);
        Assert.Equal("ytm:track:1", TrackMatcher.BestMatch(query, [Of("2", "Get Lucky (Live)", "Daft Punk", 369_000), Of("3", "Get Lucky", "Some Cover Band", 250_000), Of("1", "Get Lucky", "Daft Punk", 368_000)], [])?.Music.Id);
        Assert.Null(TrackMatcher.BestMatch(query, [Of("4", "Something Else", "Nobody", 0)], []));
        Assert.Equal("beyonce and jay z", TrackMatcher.Normalize("Beyoncé & Jay-Z"));
        Assert.Equal("Song", TrackMatcher.CoreTitle("Song - Remastered 2011"));
        Assert.Equal("Song", TrackMatcher.CoreTitle("Song (feat. X) [Live]"));
    }

    [Fact]
    public void MergeVideoUploadsKeepsOfficialArtists()
    {
        Music Of(string id, string title, string artist) => new("ytm:track:" + id, title, artist, MusicKind.Track);
        Assert.Equal(["ytm:track:1", "ytm:track:2"], YouTubeParsing.MergeVideoUploads([Of("1", "A", "Artist")], [Of("2", "B", "Artist"), Of("3", "A cover", "Stranger")]).Ids());
    }

    [Fact]
    public void LibraryPlaylistsLeaveOutNewPlaylistCard()
    {
        object Card(string title, string browse, params string[] subtitle) => new
        {
            musicTwoRowItemRenderer = new
            {
                title = new { runs = new[] { new { text = title, navigationEndpoint = new { browseEndpoint = new { browseId = browse } } } } }, subtitle = Make.Runs(subtitle),
            },
        };
        var playlists = YouTubeParsing.LibraryPlaylists(Make.Json(new
        {
            items = new[] { Card("Liked Music", "VLLM", "Auto playlist"), Card("Mine", "VLPL123", "Me", " • ", "12 songs"), Card("New playlist", "FEnew") },
        }));
        Assert.Equal(["ytm:playlist:LM", "ytm:playlist:PL123"], playlists.Ids().Order());
        Assert.Equal("Me", playlists.Single(playlist => playlist.Id == "ytm:playlist:PL123").Owner);
    }

    [Fact]
    public void SapisidHashAndCookies()
    {
        Assert.Equal("SAPISIDHASH 1700000000_" + Convert.ToHexStringLower(SHA1.HashData(Encoding.UTF8.GetBytes("1700000000 abc https://music.youtube.com"))),
            Cookies.SapisidHash("abc", "https://music.youtube.com", 1_700_000_000));
        var merged = Cookies.Merge("A=1; SAPISID=x; B=2", ["B=3; Path=/", "A=; Max-Age=0", "C=4"]);
        Assert.Equal("SAPISID=x; B=3; C=4", merged);
        Assert.Equal("x", Cookies.Value(merged, "SAPISID"));
        Assert.Equal("page", Cookies.DelegatedPageId("page||account"));
        Assert.Null(Cookies.DelegatedPageId("account||"));
        Assert.Equal("SAPISID=1; PREF=tz=Europe&hl=de&gl=DE", Cookies.ForPlayback("SAPISID=1; PREF=tz=Europe&hl=fr", "de", "DE"));
        Assert.Equal("SAPISID=1; PREF=hl=en&gl=US", Cookies.ForPlayback("SAPISID=1", "en", "US"));
    }

    [Fact]
    public void SoundCloudPrefersProgressiveAndSkipsPreviewsAndEncryption()
    {
        var transcodings = JsonNode.Parse("""
            [{"url":"https://hls-opus","format":{"protocol":"hls","mime_type":"audio/ogg; codecs=\"opus\""}},
             {"url":"https://hls-aac","format":{"protocol":"hls","mime_type":"audio/mp4; codecs=\"mp4a.40.2\""}},
             {"url":"https://preview","snipped":true,"format":{"protocol":"progressive","mime_type":"audio/mpeg"}},
             {"url":"https://encrypted","format":{"protocol":"ctr-encrypted-hls","mime_type":"audio/mp4"}},
             {"url":"https://mp3","format":{"protocol":"progressive","mime_type":"audio/mpeg"}}]
            """)!.AsArray().OfType<JsonObject>();
        Assert.Equal(["https://mp3", "https://hls-aac"], SoundCloudParsing.PreferredTranscodings(transcodings).Select(item => item.Str("url")));
    }

    [Fact]
    public void SoundCloudTokensLikesAndPlaylists()
    {
        static string Part(string json) => Convert.ToBase64String(Encoding.UTF8.GetBytes(json)).Replace('+', '-').Replace('/', '_').TrimEnd('=');
        var token = $"{Part("""{"alg":"none"}""")}.{Part("""{"exp":1900000000,"client_id":"web"}""")}.sig";
        Assert.Equal(Make.At(1_900_000_000), SoundCloudParsing.TokenExpiry(token));
        Assert.Equal("web", SoundCloudParsing.TokenClaims(token).Str("client_id"));
        Assert.Null(SoundCloudParsing.TokenClaims("opaque"));
        Assert.Equal("abcdefghijklmnopqrstuvwxyz012345", SoundCloudParsing.ClientId("a,client_id:\"abcdefghijklmnopqrstuvwxyz012345\",b"));
        var answer = SoundCloudParsing.TokenAnswer(Make.Json("""{"access_token":"new","expires_in":3600}"""), Make.At(0));
        Assert.Equal(Make.At(3600), answer.ExpiresAt);
        Assert.Null(answer.RefreshToken);
        Assert.True(new SoundCloudTokens("t", ExpiresAt: DateTimeOffset.UtcNow.AddSeconds(30)).ExpiresSoon());
        Assert.DoesNotContain("new", $"{answer}");

        Assert.Equal(Make.At(1_709_287_200), SoundCloudParsing.AddedDate(Make.Json("""{"created_at":"2024-03-01T10:00:00Z","track":{"id":1}}""")));
        Assert.Null(SoundCloudParsing.AddedDate(Make.Json("""{"created_at":"2024-03-01T10:00:00Z","kind":"track"}""")));
        var playlist = SoundCloudParsing.Playlist(Make.Json("""{"kind":"playlist","id":42,"title":"Mine","track_count":3,"user":{"id":7001,"username":"listener"}}"""))!;
        Assert.Equal(("sc:playlist:42", "7001"), (playlist.Id, playlist.Owner));
        Assert.Equal([3, 1, 2, 1], JsonReading.ParseObject(SoundCloudParsing.PlaylistUpdate([3, 1, 2, 1])).Obj("playlist").Arr("tracks")!.Select(id => id!.GetValue<int>()));
    }

    [Fact]
    public void AddingToAYouTubeMusicPlaylist()
    {
        static object Option(string id, object title, string holds) => new { playlistAddToOptionRenderer = new { playlistId = id, title, containsSelectedVideos = holds } };
        var road = Option("PLmine1", new { simpleText = "Road Trip" }, "NONE");
        var dialog = Make.Json(new
        {
            contents = new[] { new { addToPlaylistRenderer = new { playlists = new[] { road, Option("PLmine2", Make.Runs("Focus"), "ALL"), Option("WL", new { simpleText = "Watch later" }, "NONE"), road } } } },
        });
        Assert.Equal([new("PLmine1", "Road Trip", false), new("PLmine2", "Focus", true)], YouTubeParsing.AddToPlaylistOptions(dialog));
        foreach (var id in new[] { "ytm:playlist:PLmine1", "VLPLmine1", "PLmine1" })
        {
            var body = YouTubeParsing.AddToPlaylistBody(["a1", "b2"], id);
            Assert.Equal("PLmine1", body.Str("playlistId"));
            Assert.Equal("""[{"action":"ACTION_ADD_VIDEO","addedVideoId":"a1"},{"action":"ACTION_ADD_VIDEO","addedVideoId":"b2"}]""", body["actions"]!.ToJsonString());
        }
    }

    // Playback with the account

    private static YouTubeFormat Format(string? url = null, string? cipher = null) => new(140, url, cipher, "audio/mp4", 1, 1);
    private static YouTubeSolver.Solutions Solved(string? n = null, string? to = null, string? signature = null, string? solved = null) =>
        new(n is null ? new Dictionary<string, string>() : new() { [n] = to! }, signature is null ? new Dictionary<string, string>() : new() { [signature] = solved! });

    [Fact]
    public void ScrambledAddressesAreSolvedAndPutTogether()
    {
        var address = ScrambledAddress.Of(Format(cipher: "s=AB%3DCD&sp=sig&url=https%3A%2F%2Fr1.googlevideo.com%2Fvideoplayback%3Fexpire%3D1%26n%3Dxyz%26a%3Db"))!;
        Assert.Equal(("AB=CD", "xyz"), (address.Signature, address.N));
        Assert.Equal("https://r1.googlevideo.com/videoplayback?expire=1&n=NEW&a=b&sig=SI%3DG", address.Solved(Solved("xyz", "NEW", "AB=CD", "SI=G")));
        Assert.Null(address.Solved(Solved("xyz", "NEW")));
        var plain = ScrambledAddress.Of(Format("https://r1.googlevideo.com/v?n=abc"))!;
        Assert.Null(plain.Signature);
        Assert.Equal("https://r1.googlevideo.com/v?n=def", plain.Solved(Solved("abc", "def")));
        Assert.Equal("https://r1.googlevideo.com/v?a=1", ScrambledAddress.Of(Format("https://r1.googlevideo.com/v?a=1"))!.Solved(Solved()));
        Assert.Null(ScrambledAddress.Of(Format()));
        Assert.Null(ScrambledAddress.Of(Format(cipher: "sp=sig&url=https%3A%2F%2Fh")));
    }

    [Fact]
    public async Task TheSolverLoadsAndRefusesWhatIsNotAPlayer()
    {
        var error = await Assert.ThrowsAnyAsync<Exception>(() => new YouTubeSolver().Solve("var a = 1;", ["abc"], []));
        Assert.Contains("could not be", error.Message);
        Assert.DoesNotContain("did not load", error.Message);
        Assert.DoesNotContain("missing from the app", error.Message);
    }

    [Fact]
    public void AccountStreamsHeadersClientsAndTokens()
    {
        var remix = YouTubeMusic.MediaHeaders("WEB_REMIX", "A=1");
        Assert.Equal(("https://music.youtube.com", "https://music.youtube.com/", "A=1", "*/*"), (remix["Origin"], remix["Referer"], remix["Cookie"], remix["Accept"]));
        Assert.Equal("https://studio.youtube.com", YouTubeMusic.MediaHeaders("WEB_CREATOR", "")["Origin"]);
        Assert.Equal("https://www.youtube.com", YouTubeMusic.MediaHeaders("WEB_EMBEDDED_PLAYER", "")["Origin"]);
        Assert.Equal("/s/player/4478f82b/player_ias.vflset/en_GB/base.js", YouTubeMusic.SolverVariant("/s/player/4478f82b/player_es6_tcl.vflset/de_DE/base.js"));
        Assert.Null(YouTubeMusic.SolverVariant("https://elsewhere/base.js"));
        Assert.Equal("https://h/v?x=1%2C2&pot=ab-_%3D", YouTubeMusic.AddingStreamToken("ab-_=", "https://h/v?x=1%2C2"));
        Assert.Equal("https://h/v?pot=t", YouTubeMusic.AddingStreamToken("t", "https://h/v"));
        Assert.Equal(["WEB_REMIX", "WEB_EMBEDDED_PLAYER", "WEB_CREATOR"], YouTubeClient.Account.Select(client => client.Name));
        Assert.Equal([true, false, true], YouTubeClient.Account.Select(client => client.NeedsStreamToken));
        Assert.Equal("music.youtube.com", YouTubeClient.Account[0].Host);
    }

    // Proof-of-origin tokens

    [Theory, InlineData(false), InlineData(true)]
    public void ChallengesAreReadPlainOrScrambled(bool scrambled)
    {
        const string fields = """["id",[null,"var a = 1"],null,"hash","prog","VM",null,"state"]""";
        var hidden = Convert.ToBase64String(Encoding.UTF8.GetBytes(fields).Select(value => unchecked((byte)(value - 97))).ToArray());
        Assert.Equal(new("var a = 1", "prog", "VM"), PoTokenMessages.ChallengeOf(Encoding.UTF8.GetBytes(scrambled ? $"[null,\"{hidden}\"]" : $"[{fields}]")));
        Assert.ThrowsAny<Exception>(() => PoTokenMessages.ChallengeOf("{}"u8.ToArray()));
        Assert.ThrowsAny<Exception>(() => PoTokenMessages.ChallengeOf("[[1]]"u8.ToArray()));
    }

    [Fact]
    public void IntegrityTokensAndThePagesCookies()
    {
        Assert.Equal([0xfb, 0xff], PoTokenMessages.Bytes("-_8."));
        Assert.Equal("-_8=", PoTokenMessages.Token([0xfb, 0xff]));
        var (token, lifetime) = PoTokenMessages.Integrity("""["AQID",43200]"""u8.ToArray());
        Assert.Equal([1, 2, 3], token);
        Assert.Equal(43_200, lifetime);
        Assert.ThrowsAny<Exception>(() => PoTokenMessages.Integrity("""["AQID"]"""u8.ToArray()));
        var cookies = PoTokenPage.PageCookies("SAPISID=abc; __Secure-3PSID=x=y; PREF=hl=de");
        Assert.Equal(["SAPISID", "__Secure-3PSID", "PREF", "SOCS"], cookies.Select(cookie => cookie.Name));
        Assert.Equal("x=y", cookies[1].Value);
        Assert.All(cookies, cookie => Assert.True(cookie is { Domain: ".youtube.com", Secure: true, Path: "/" }));
        Assert.Equal(["SOCS", "SID"], PoTokenPage.PageCookies("SOCS=CAESEw; SID=1").Select(cookie => cookie.Name));
    }
}
