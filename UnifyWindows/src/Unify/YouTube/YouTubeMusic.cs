// The catalogue requests, the anonymous visitor identity and the stream resolution follow Unify for Mac and Melo,
// which follow Resona (https://github.com/code-saksham-hash/Resona, MIT, Copyright (c) 2026 Code.Saksham).
using System.Collections.Concurrent;
using System.Globalization;
using System.Text.Json.Nodes;

namespace Unify;

public sealed class YouTubeFailure(string message, string? status = null) : Failure(message)
{
    public string? Status { get; } = status;

    /// YouTube asks this connection to prove it is no bot: it refuses anonymous playback, for any
    /// client and identity, and more requests only prolong that.
    public const string BotCheck = "BOT_CHECK";

    /// Why neither the anonymous clients nor the account could open a song. A proof-of-origin token that
    /// could not be made is said as such: it is why the account's address could not be used.
    public static YouTubeFailure Explained(YouTubeFailure failure, Exception accountFailure) => accountFailure is PoTokenFailure
        ? new("YouTube gives this song’s audio only with a proof-of-origin token, and Unify could not make one: " + accountFailure.Message, failure.Status)
        : new($"{failure.Message} Your YouTube account could not open it either: {accountFailure.Message}", failure.Status);

    public static bool IsBotCheck(string reason) => reason.Contains("not a bot", StringComparison.OrdinalIgnoreCase);

    public static YouTubeFailure Refused =>
        new("YouTube is refusing playback from this connection (“confirm you’re not a bot”). Try again later or on another network.", BotCheck);
}

/// The part of a YouTube video to stream: its sound, or its picture alone (for the large player), at most
/// [MaxHeight] tall.
public sealed record YouTubeMedia(int? MaxHeight)
{
    public static readonly YouTubeMedia Audio = new((int?)null);
    public static YouTubeMedia Video(int maxHeight) => new(maxHeight);

    public string Suffix => MaxHeight is null ? "" : "#video";

    /// The formats of a player answer that carry this part, best first.
    public List<YouTubeFormat> Formats(JsonObject response) => MaxHeight is { } height
        ? YouTubeParsing.PreferredVideo(YouTubeParsing.VideoFormats(response), height)
        : YouTubeParsing.PreferredOrder(YouTubeParsing.AudioFormats(response));
}

/// A resolved address: valid for a few hours, and only with the user agent of the client that obtained it.
/// The headers are what a web client's address is read with besides; for the account, its cookie.
public sealed record YouTubeStream(
    string VideoId, string Url, string UserAgent, string Client, long ContentLength, string MimeType, DateTime ExpiresAt,
    IReadOnlyDictionary<string, string> Headers);

/// YouTube Music's catalogue through the anonymous InnerTube endpoints of music.youtube.com,
/// and audio and video streams through the player endpoint. Safe from any thread; works off the UI thread.
public sealed class YouTubeMusic
{
    public static readonly YouTubeMusic Shared = new();

    public const string BrowserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36";
    public const string MusicClientVersion = "1.20250101.01.00";
    private const string MusicApiKey = "AIzaSyC9XL3ZjWddXya6X74dJoCTL-WEYFDNX30";
    private const string SongsFilter = "EgWKAQIIAWoKEAoQAxAEEAkQBQ%3D%3D";
    private const string VideosFilter = "EgWKAQIQAWoKEAoQAxAEEAkQBQ%3D%3D";
    private const string PlaylistsFilter = "EgWKAQIoAWoKEAoQAxAEEAkQBQ%3D%3D";
    private const string VisitorKey = "youtube.visitor", AccountTracksKey = "youtube.accountTracks";
    private const string TimestampPattern = @"(?:signatureTimestamp|sts)\s*[=:]\s*(\d{5,6})";

    private volatile string? visitor = Settings.Shared.Get<string>(VisitorKey);
    private readonly ConcurrentDictionary<string, YouTubeStream> streams = new();
    /// The latest player answers, one request each: the audio and the picture of a video share one.
    private readonly SharedTasks<(JsonObject Response, YouTubeClient Client)> answers = new(4);
    private readonly SharedTasks<bool> musicVideoChecks = new();
    /// Which videos have a music video, as far as asked.
    private readonly ConcurrentDictionary<string, bool> musicVideos = new();
    /// Audio addresses being resolved, so the player and the picture's loader share one resolution.
    private readonly SharedTasks<YouTubeStream> audioLoads = new();
    /// The account's player answers: the audio and the picture of a video come from one request.
    private readonly SharedTasks<AccountAnswer> accountAnswers = new(4);
    /// The token each attested answer's stream addresses carry, by video and client.
    private readonly ConcurrentDictionary<string, string> streamTokens = new();
    /// While YouTube refuses anonymous clients, the attested ones are asked first.
    private DateTime attestFirstUntil = DateTime.MinValue;
    /// The identity the loaded token page is bound to, kept so the page serves many videos.
    private string? attestedVisitor;
    /// Tracks that opened only with the account, asked that way first.
    private readonly List<string> accountTracks = Settings.Shared.Get<List<string>>(AccountTracksKey) ?? [];
    private readonly PlayerScripts playerScript = new(), solverScript = new();
    private DateTime blockedUntil = DateTime.MinValue;
    private double blockLength = 15;

    public static string Language => CultureInfo.CurrentUICulture.TwoLetterISOLanguageName is { Length: 2 } code && code != "iv" ? code : "en";
    public static string Region
    {
        get
        {
            try { return RegionInfo.CurrentRegion.TwoLetterISORegionName is { Length: 2 } code && code != "IV" && char.IsLetter(code[0]) ? code.ToUpperInvariant() : "US"; }
            catch { return "US"; }
        }
    }

    private void SetVisitor(string? value)
    {
        if (visitor == value) return;
        visitor = value;
        Settings.Shared.Set(VisitorKey, value);
    }

    private void LearnVisitor(JsonObject response)
    {
        if (response.Obj("responseContext").Str("visitorData") is { } token) SetVisitor(Uri.UnescapeDataString(token));
    }

    // Catalogue

    /// Songs first, then official uploads of artists the songs already show, as YouTube Music does.
    public Task<List<Music>> Search(string query) => Task.Run(async () =>
    {
        var songs = await MusicRequest("search", Searching(query, SongsFilter));
        JsonObject? videos = null;
        try { videos = await MusicRequest("search", Searching(query, VideosFilter)); } catch { }
        return YouTubeParsing.MergeVideoUploads(YouTubeParsing.TrackRows(songs).DistinctBy(song => song.Id).ToList(), YouTubeParsing.TrackRows(videos));
    });

    private static JsonObject Searching(string query, string filter) => new() { ["query"] = query, ["params"] = filter };

    /// The public playlists a search for [query] finds.
    public Task<List<Music>> SearchPlaylists(string query) =>
        Task.Run(async () => YouTubeParsing.PlaylistRows(await MusicRequest("search", Searching(query, PlaylistsFilter))));

    /// The artists credited by the songs a search for [query] finds, with their YouTube Music pages.
    public Task<List<ArtistLink>> SearchArtistLinks(string query) =>
        Task.Run(async () => YouTubeParsing.ArtistLinks(await MusicRequest("search", Searching(query, SongsFilter))));

    public Task<List<Music>> SearchSongs(string query) =>
        Task.Run(async () => YouTubeParsing.TrackRows(await MusicRequest("search", Searching(query, SongsFilter))));

    public Task<List<Music>> SearchVideos(string query) =>
        Task.Run(async () => YouTubeParsing.TrackRows(await MusicRequest("search", Searching(query, VideosFilter))));

    public Task<ArtistPage> ArtistPage(string browseId, string artist) =>
        Task.Run(async () => YouTubeParsing.ArtistPageOf(await MusicRequest("browse", new() { ["browseId"] = browseId }), artist));

    /// Every track of a public playlist, following its continuations.
    public Task<List<Music>> Playlist(string playlistId, int limit = 5000) => Task.Run(async () =>
    {
        var first = await MusicRequest("browse", new() { ["browseId"] = "VL" + YouTubeParsing.BarePlaylist(playlistId) });
        var tracks = YouTubeParsing.TrackRows(first);
        if (tracks.Count == 0) throw new YouTubeFailure("This playlist is empty, private or unavailable.");
        await FollowPages(first, tracks, limit, body => MusicRequest("browse", body));
        return tracks.Take(limit).ToList();
    });

    /// Adds the rows of a playlist's further pages to [tracks].
    internal static async Task FollowPages(JsonObject first, List<Music> tracks, int limit, Func<JsonObject, Task<JsonObject>> browse)
    {
        var seen = new HashSet<string>();
        var token = YouTubeParsing.Continuation(first, preferShelf: true);
        while (token is not null && seen.Add(token) && tracks.Count < limit)
        {
            var page = await browse(new() { ["continuation"] = token });
            var rows = YouTubeParsing.TrackRows(page);
            if (rows.Count == 0) break;
            tracks.AddRange(rows);
            token = YouTubeParsing.Continuation(page, preferShelf: false);
        }
    }

    /// YouTube Music's suggestions as it shows them to anyone.
    public Task<List<HomeShelf>> HomeShelves() => Task.Run(() => HomePages((body, query) => MusicRequest("browse", body, query)));

    /// New albums, singles and music videos.
    public Task<List<HomeShelf>> NewReleaseShelves() =>
        Task.Run(async () => YouTubeParsing.Shelves(await MusicRequest("browse", new() { ["browseId"] = "FEmusic_new_releases" })));

    /// The Home page and its next rows; [browse] sends a browse request with its body and query.
    internal static async Task<List<HomeShelf>> HomePages(Func<JsonObject, (string, string)[], Task<JsonObject>> browse)
    {
        var first = await browse(new() { ["browseId"] = "FEmusic_home" }, []);
        var shelves = YouTubeParsing.Shelves(first);
        if (YouTubeParsing.SectionContinuation(first) is { } token)
            try { shelves.AddRange(YouTubeParsing.Shelves(await browse([], [("ctoken", token), ("continuation", token), ("type", "next")]))); } catch { }
        return YouTubeParsing.Merged(shelves);
    }

    /// Whether [videoId] has a music video, when that has been asked already.
    public bool? KnownMusicVideo(string videoId) => musicVideos.TryGetValue(videoId, out var known) ? known : null;

    /// Whether [videoId] has a music video to show. Asked of `next` (the up-next list), which answers
    /// anonymously; the `player` endpoint puts YouTube's bot check on this question too. No answer
    /// is an error, not a "no", and is asked again next time.
    public async Task<bool> HasMusicVideo(string videoId)
    {
        if (musicVideos.TryGetValue(videoId, out var known)) return known;
        return musicVideos[videoId] = await musicVideoChecks.Run(videoId, async () =>
            YouTubeParsing.HasMusicVideo(await MusicRequest("next", new() { ["videoId"] = videoId }), videoId)
                ?? throw new YouTubeFailure("YouTube Music did not describe this video."), keep: false);
    }

    /// When YouTube Music refuses this connection (403 or 429), more requests only extend the block:
    /// a fresh anonymous identity is tried once, then requests wait.
    public async Task<JsonObject> MusicRequest(string endpoint, JsonObject body, params (string, string)[] query)
    {
        var wait = blockedUntil - DateTime.UtcNow;
        if (wait > TimeSpan.Zero) await Task.Delay(wait < TimeSpan.FromSeconds(5) ? wait : TimeSpan.FromSeconds(5));
        try
        {
            var answer = await MusicRequestOnce(endpoint, body, query);
            blockLength = 15;
            return answer;
        }
        catch (YouTubeFailure failure) when (failure.Status is "403" or "429")
        {
            SetVisitor(null);
            try { return await MusicRequestOnce(endpoint, body, query); }
            catch (YouTubeFailure again) when (again.Status is "403" or "429")
            {
                if (DateTime.UtcNow >= blockedUntil)
                {
                    blockedUntil = DateTime.UtcNow.AddSeconds(blockLength);
                    blockLength = Math.Min(blockLength * 2, 120);
                }
                throw;
            }
        }
    }

    private async Task<JsonObject> MusicRequestOnce(string endpoint, JsonObject body, (string, string)[] query)
    {
        var identity = visitor;
        var client = new JsonObject { ["clientName"] = "WEB_REMIX", ["clientVersion"] = MusicClientVersion, ["hl"] = Language, ["gl"] = Region };
        if (identity is not null) client["visitorData"] = identity;
        var payload = (JsonObject)body.DeepClone();
        payload["context"] = new JsonObject { ["client"] = client };
        var url = $"https://music.youtube.com/youtubei/v1/{endpoint}?prettyPrint=false&key={MusicApiKey}";
        var call = new HttpCall(query.Length == 0 ? url : UrlParts.AppendingQuery(url, query), "POST", new Dictionary<string, string>
        {
            ["Content-Type"] = "application/json", ["Origin"] = "https://music.youtube.com", ["Referer"] = "https://music.youtube.com/",
            ["User-Agent"] = BrowserAgent, ["X-Goog-Api-Format-Version"] = "1",
        }, payload.Bytes());
        if (identity is not null) call.Headers["X-Goog-Visitor-Id"] = identity;
        HttpAnswer answer;
        try { answer = await Http.Data(call, "YouTube Music").ConfigureAwait(false); }
        catch (HttpFailure failure)
        {
            throw new YouTubeFailure($"YouTube Music answered {failure.Status?.ToString() ?? "nothing"}.", failure.Status?.ToString());
        }
        var json = JsonReading.ParseObject(answer.Data);
        LearnVisitor(json);
        return json;
    }

    // Streams

    public void ForgetStream(string videoId, YouTubeMedia? media = null)
    {
        streams.TryRemove(videoId + (media ?? YouTubeMedia.Audio).Suffix, out _);
        answers.Forget(videoId);
        accountAnswers.Forget(videoId);
    }

    /// The best AAC audio format of a video (or, for its picture, H.264 format), trying each client
    /// until one hands back a usable address.
    public Task<YouTubeStream> Stream(string videoId, YouTubeMedia? wanted = null, IReadOnlySet<string>? excluding = null) => Task.Run(() =>
    {
        var media = wanted ?? YouTubeMedia.Audio;
        var excluded = excluding ?? new HashSet<string>();
        if (excluded.Count > 0) return Resolve(videoId, media, excluded);
        if (streams.TryGetValue(videoId + media.Suffix, out var known) && known.ExpiresAt > DateTime.UtcNow.AddMinutes(10)) return Task.FromResult(known);
        return media == YouTubeMedia.Audio ? audioLoads.Run(videoId, () => Resolve(videoId, media, excluded), keep: false) : Resolve(videoId, media, excluded);
    });

    private async Task<YouTubeStream> Resolve(string videoId, YouTubeMedia media, IReadOnlySet<string> excluded)
    {
        // Signed in, the audio is asked anonymously first, then with the account.
        Exception? accountFailure = null;
        if (media == YouTubeMedia.Audio && YouTubeAccount.Shared.CanPlay)
        {
            (var signedIn, accountFailure) = await SignedInStream(videoId, excluded);
            if (signedIn is not null) return streams[videoId + media.Suffix] = signedIn;
        }
        try { return await AnonymousStream(videoId, media, excluded); }
        // Both routes failed: the reason names the account's too, which is often the one to fix.
        catch (YouTubeFailure failure) when (accountFailure is not null && excluded.Count == 0 && failure.Status != YouTubeFailure.BotCheck)
        {
            throw YouTubeFailure.Explained(failure, accountFailure);
        }
    }

    private async Task<YouTubeStream> AnonymousStream(string videoId, YouTubeMedia media, IReadOnlySet<string> excluded)
    {
        var key = videoId + media.Suffix;
        // The picture takes the route the audio took.
        if (media != YouTubeMedia.Audio && YouTubeAccount.Shared.CanPlay)
        {
            try { await Stream(videoId); } catch { }
            if (IsAccountTrack(videoId)) return streams[key] = await AccountStream(videoId, media, excluded);
        }
        var clients = YouTubeClient.All.Where(client => !excluded.Contains(client.Name)).ToList();
        if (clients.Count == 0) throw new YouTubeFailure("No client could open this track.", "ALL_CLIENTS_EXCLUDED");
        var (response, client) = excluded.Count == 0
            ? await answers.Run(videoId, () => ResolveAnswer(videoId, YouTubeClient.All, YouTubeMedia.Audio)) : await ResolveAnswer(videoId, clients, media);
        // The shared answer was chosen for its audio: another client may be needed for the picture.
        if (media != YouTubeMedia.Audio && media.Formats(response).Count == 0) (response, client) = await ResolveAnswer(videoId, clients, media);
        if (await Open(response, client, videoId, media) is { } stream) return streams[key] = stream;
        // This client's formats could not be unlocked: the next client may hand back plain addresses.
        if (clients.Count > 1) return await Stream(videoId, media, new HashSet<string>(excluded) { client.Name });
        throw new YouTubeFailure("No format could be opened.", "NO_FORMAT");
    }

    private static DateTime Expiry(string url) => long.TryParse(UrlParts.QueryValue(url, "expire"), out var seconds)
        ? DateTimeOffset.FromUnixTimeSeconds(seconds).UtcDateTime : DateTime.UtcNow.AddHours(5);

    /// The address of the answer's best format that can be opened, or null when none can.
    private async Task<YouTubeStream?> Open(JsonObject response, YouTubeClient client, string videoId, YouTubeMedia media)
    {
        var formats = media.Formats(response);
        if (formats.Count == 0) throw new YouTubeFailure("No playable format is available.", "NO_FORMAT");
        string? script = null;
        if (client.Attested || formats.Any(format => format.Url is null))
            try { script = await LoadPlayerScript(videoId); } catch { }
        foreach (var format in formats)
        {
            try
            {
                var address = format.Url ?? YouTubeDecipher.Shared.PlayableUrl(format, script);
                if (client.Attested && streamTokens.TryGetValue(videoId + client.Name, out var token))
                {
                    // A web address given whole still has its throttling parameter to transform.
                    if (format.Url is not null) address = YouTubeDecipher.Shared.Unthrottled(address, script);
                    address = AddingStreamToken(token, address);
                }
                return new(videoId, address, client.UserAgent, client.Name, format.ContentLength, format.MimeType, Expiry(address), new Dictionary<string, string>());
            }
            catch (YouTubeFailure) { }
        }
        return null;
    }

    /// A player answer from the anonymous clients, or, when YouTube puts its bot check on them, from a
    /// web client vouched for by a proof-of-origin token.
    private async Task<(JsonObject, YouTubeClient)> ResolveAnswer(string videoId, IReadOnlyList<YouTubeClient> clients, YouTubeMedia media)
    {
        if (!Settings.Shared.Get<bool>(Preferences.PoTokens)) return await Anonymous(videoId, clients, media);
        var attesting = YouTubeClient.Attesting
            .Where(web => clients.Count == YouTubeClient.All.Count || clients.Any(client => client.Name == web.Name)).ToList();
        if (DateTime.UtcNow < attestFirstUntil)
            try { return await AttestedAnswer(videoId, attesting, media); } catch { }
        try { return await Anonymous(videoId, clients, media); }
        catch (YouTubeFailure failure) when (failure.Status == YouTubeFailure.BotCheck)
        {
            (JsonObject, YouTubeClient) answer;
            try { answer = await AttestedAnswer(videoId, attesting, media); } catch { throw failure; }
            attestFirstUntil = DateTime.UtcNow.AddMinutes(30);
            return answer;
        }
    }

    private static int? Timestamp(string script) => script.FirstMatch(TimestampPattern) is { } match && int.TryParse(match[1], out var value) ? value : null;

    private static bool Playable(YouTubeMedia media, JsonObject response) =>
        media.Formats(response).Any(format => format.Url is not null || format.SignatureCipher is not null);

    private async Task<(JsonObject, YouTubeClient)> AttestedAnswer(string videoId, IReadOnlyList<YouTubeClient> clients, YouTubeMedia media)
    {
        if (clients.Count == 0) throw YouTubeFailure.Refused;
        var timestamp = Timestamp(await LoadPlayerScript(videoId));
        var identity = attestedVisitor ?? visitor ?? await MintVisitor() ?? throw YouTubeFailure.Refused;
        attestedVisitor = identity;
        var tokens = await PoTokens.Shared.Pair(videoId, identity);
        var refusal = YouTubeFailure.Refused;
        foreach (var client in clients)
        {
            var response = await Player(videoId, client, timestamp, identity, tokens.Session);
            var playability = response.Obj("playabilityStatus");
            if (playability.Str("status") == "OK" && Playable(media, response))
            {
                streamTokens[videoId + client.Name] = tokens.Video;
                return (response, client);
            }
            var reason = playability.Str("reason") ?? $"No stream address for {client.Name}.";
            if (!YouTubeFailure.IsBotCheck(reason)) refusal = new(reason, playability.Str("status"));
        }
        // The identity may be what is refused: the next attempt starts with another.
        attestedVisitor = null;
        throw refusal;
    }

    public static string AddingStreamToken(string token, string address) =>
        address + (address.Contains('?') ? "&" : "?") + "pot=" + Uri.EscapeDataString(token);

    private async Task<(JsonObject, YouTubeClient)> Anonymous(string videoId, IReadOnlyList<YouTubeClient> clients, YouTubeMedia media)
    {
        var initial = visitor;
        try { return await PlayerWithFallback(videoId, clients, media); }
        catch (YouTubeFailure failure) when (failure.Status != YouTubeFailure.BotCheck)
        {
            // A gated first pass usually hands back a fresh identity: retry the chain once with it.
            var fresh = visitor != initial ? visitor : null;
            if (fresh is null && await MintVisitor() is { } minted && minted != initial) fresh = minted;
            if (fresh is null) throw;
            visitor = fresh;
            return await PlayerWithFallback(videoId, clients, media);
        }
    }

    // With the account

    private bool IsAccountTrack(string videoId) { lock (accountTracks) return accountTracks.Contains(videoId); }

    /// The CDN refused an anonymous address while signed in: this track is asked with the account.
    public void AskWithAccount(string videoId) { if (YouTubeAccount.Shared.CanPlay) RememberAccountTrack(videoId); }

    private void RememberAccountTrack(string videoId)
    {
        lock (accountTracks)
        {
            if (accountTracks.Contains(videoId)) return;
            if (accountTracks.Count >= 500) accountTracks.RemoveRange(0, accountTracks.Count - 499);
            accountTracks.Add(videoId);
            Settings.Shared.Set(AccountTracksKey, accountTracks);
        }
    }

    /// The headers a web client's stream is read with: the page it plays on, and the account's cookie.
    public static Dictionary<string, string> MediaHeaders(string client, string cookie)
    {
        var page = client switch
        {
            "WEB_REMIX" => "https://music.youtube.com",
            "MWEB" => "https://m.youtube.com",
            "WEB_CREATOR" => "https://studio.youtube.com",
            _ => "https://www.youtube.com",
        };
        return new()
        {
            ["Accept"] = "*/*", ["Accept-Language"] = $"{Language}-{Region},{Language};q=0.9", ["Origin"] = page, ["Referer"] = page + "/", ["Cookie"] = cookie,
        };
    }

    /// The first anonymous client's stream, or the account's. None when neither could, for the ordinary
    /// clients to try; a bot check refused by both ends here, since the others would be refused too.
    private async Task<(YouTubeStream?, Exception?)> SignedInStream(string videoId, IReadOnlySet<string> excluded)
    {
        YouTubeFailure? anonymousRefusal = null;
        var first = YouTubeClient.All[0];
        if (!excluded.Contains(first.Name) && !IsAccountTrack(videoId))
        {
            try
            {
                var (response, client) = await answers.Run(videoId, () => PlayerWithFallback(videoId, [first], YouTubeMedia.Audio), renew: true);
                if (await Open(response, client, videoId, YouTubeMedia.Audio) is { } stream) return (stream, null);
            }
            catch (Exception error)
            {
                answers.Forget(videoId);
                anonymousRefusal = error as YouTubeFailure;
            }
        }
        try
        {
            var stream = await AccountStream(videoId, YouTubeMedia.Audio, excluded);
            RememberAccountTrack(videoId);
            return (stream, null);
        }
        catch (Exception error)
        {
            Log.Note("account playback failed: " + error.Message);
            if (anonymousRefusal?.Status == YouTubeFailure.BotCheck)
                throw new YouTubeFailure($"{YouTubeFailure.Refused.Message} Your account did not help: {error.Message}", YouTubeFailure.BotCheck);
            return (null, error);
        }
    }

    /// A player answer for the signed-in listener, with what its addresses need to be used. The stream token
    /// is the video-bound one minted with the one the request carried.
    private sealed class AccountAnswer(JsonObject response, YouTubeClient client, string cookie, string script, string? identity, string? streamToken)
    {
        public JsonObject Response => response;
        public YouTubeClient Client => client;
        public string Cookie => cookie;
        public string Script => script;
        public string? Identity => identity;
        public string? StreamToken => streamToken;
    }

    private async Task<YouTubeStream> AccountStream(string videoId, YouTubeMedia media, IReadOnlySet<string> excluded)
    {
        var answer = await accountAnswers.Run(videoId, () => AskAccount(videoId, excluded), renew: excluded.Count > 0);
        var client = answer.Client;
        var (format, scrambled) = media.Formats(answer.Response).Select(format => (Format: format, Address: ScrambledAddress.Of(format)))
            .FirstOrDefault(entry => entry.Address is not null);
        if (scrambled is null) throw new YouTubeFailure($"{client.Name} gave no address for this track.", "NO_FORMAT");
        var solutions = await YouTubeSolver.Shared.Solve(answer.Script,
            scrambled.N is { } n ? [n] : [], scrambled.Signature is { } signature ? [signature] : []);
        var address = scrambled.Solved(solutions) ?? throw new YouTubeFailure("The address could not be unscrambled.");
        if (client.NeedsStreamToken)
        {
            var token = answer.StreamToken;
            if (token is null && answer.Identity is { } identity) token = (await PoTokens.Shared.Pair(videoId, identity, YouTubeAccount.Shared.PageCookie)).Video;
            if (token is not null) address = AddingStreamToken(token, address);
        }
        // The account's cookie goes to YouTube's media servers only.
        if (!Uri.TryCreate(address, UriKind.Absolute, out var url) || url.Scheme != "https" || !url.Host.EndsWith(".googlevideo.com"))
            throw new YouTubeFailure("The stream address is not one of YouTube's media servers.");
        Log.Note($"account {client.Name}: {(media == YouTubeMedia.Audio ? "audio" : "picture")} address with signature {scrambled.Signature is not null}, n {scrambled.N is not null}, token {client.NeedsStreamToken}");
        return new(videoId, address, client.UserAgent, client.Name, format.ContentLength, format.MimeType, Expiry(address), MediaHeaders(client.Name, answer.Cookie));
    }

    /// The first of the account's clients that opens the track.
    private async Task<AccountAnswer> AskAccount(string videoId, IReadOnlySet<string> excluded)
    {
        var script = await LoadSolverScript(videoId);
        var timestamp = Timestamp(script);
        var identity = YouTubeAccount.Shared.VisitorData ?? visitor ?? await MintVisitor();
        Exception last = new YouTubeFailure("No client could open this track with your account.");
        // The web clients' request carries the visitor-bound token, and the stream addresses the video-bound one
        // minted with it. Without the first, YouTube serves an address only for about the first minute of the media.
        PoTokens.TokenPair? tokens = null;
        var minted = false;
        foreach (var client in YouTubeClient.Account.Where(client => !excluded.Contains(client.Name)))
        {
            try
            {
                if (client.NeedsStreamToken && !minted && identity is not null)
                {
                    minted = true;
                    try { tokens = await PoTokens.Shared.Pair(videoId, identity, YouTubeAccount.Shared.PageCookie); }
                    catch (Exception error) { Log.Note("account: no proof-of-origin token: " + error.Message); }
                }
                var token = client.NeedsStreamToken ? tokens : null;
                var (response, cookie) = await YouTubeAccount.Shared.Player(videoId, client, timestamp, identity, token?.Session);
                var status = response.Obj("playabilityStatus");
                var formats = YouTubeMedia.Audio.Formats(response).Count(format => ScrambledAddress.Of(format) is not null);
                Log.Note($"account {client.Name}: {status.Str("status") ?? "?"} {status.Str("reason")}, {formats} audio formats, request token {token is not null}");
                if (status.Str("status") != "OK" || formats == 0)
                    throw new YouTubeFailure(status.Str("reason") ?? $"{client.Name} gave no audio address.", status.Str("status"));
                return new(response, client, cookie, script, identity, token?.Video);
            }
            catch (Exception error) { last = error; }
        }
        throw last;
    }

    /// After the CDN refused an address, the anonymous identity that obtained it is the likely cause.
    public async Task RenewIdentity()
    {
        SetVisitor(null);
        if (await MintVisitor().ConfigureAwait(false) is { } token) SetVisitor(token);
    }

    private async Task<(JsonObject, YouTubeClient)> PlayerWithFallback(string videoId, IReadOnlyList<YouTubeClient> clients, YouTubeMedia media)
    {
        var status = "UNKNOWN";
        var reason = "No client answered.";
        int? timestamp = null;
        var timestampLoaded = false;
        var botChecks = 0;
        foreach (var client in clients)
        {
            if (client.SendsSignatureTimestamp && !timestampLoaded)
            {
                timestampLoaded = true;
                try { timestamp = Timestamp(await LoadPlayerScript(videoId)); } catch { }
            }
            JsonObject response;
            try { response = await Player(videoId, client, timestamp); }
            catch (Exception error) { reason = error.Message; continue; }
            LearnVisitor(response);
            var playability = response.Obj("playabilityStatus");
            var current = playability.Str("status") ?? "";
            if (current == "OK" && Playable(media, response)) return (response, client);
            status = current.Length == 0 ? "UNKNOWN" : current;
            reason = current == "OK" ? "YouTube gave no audio address without a proof-of-origin token." : playability.Str("reason") ?? reason;
            // The other clients get the same answer: asking them all would only prolong it.
            if (YouTubeFailure.IsBotCheck(reason) && ++botChecks == 3) throw YouTubeFailure.Refused;
        }
        throw botChecks > 0 ? YouTubeFailure.Refused : new YouTubeFailure(reason, status);
    }

    private async Task<JsonObject> Player(string videoId, YouTubeClient client, int? timestamp, string? visitorData = null, string? poToken = null)
    {
        var identity = visitorData ?? visitor;
        var call = new HttpCall(client.PlayerUrl, "POST", new Dictionary<string, string>
        {
            ["Content-Type"] = "application/json", ["User-Agent"] = client.UserAgent,
            ["X-YouTube-Client-Name"] = client.Number, ["X-YouTube-Client-Version"] = client.Version,
            ["Origin"] = "https://www.youtube.com", ["Referer"] = "https://www.youtube.com/",
        }, client.PlayerBody(videoId, timestamp, identity, poToken));
        if (identity is not null) call.Headers["X-Goog-Visitor-Id"] = identity;
        return JsonReading.ParseObject((await Http.Data(call, "YouTube player").ConfigureAwait(false)).Data);
    }

    // Player scripts

    /// A player script, with the page naming it not read again for each track: it changes a few times a week.
    private sealed class PlayerScripts
    {
        private readonly SemaphoreSlim gate = new(1, 1);
        private (string Path, string Script, DateTime Read)? held;

        public async Task<string> Get(string videoId, Func<string, string?> pathIn, Action<string>? page = null)
        {
            await gate.WaitAsync().ConfigureAwait(false);
            try
            {
                if (held is { } known && DateTime.UtcNow - known.Read < TimeSpan.FromHours(1)) return known.Script;
                var html = (await Http.Data(Browser("https://www.youtube.com/watch?v=" + videoId), "YouTube page").ConfigureAwait(false)).Text;
                page?.Invoke(html);
                var path = pathIn(html) ?? throw new YouTubeFailure("The player script address was not found.");
                var script = held is { } same && same.Path == path ? same.Script
                    : (await Http.Data(Browser("https://www.youtube.com" + path), "YouTube player script").ConfigureAwait(false)).Text;
                held = (path, script, DateTime.UtcNow);
                return script;
            }
            finally { gate.Release(); }
        }

        private static HttpCall Browser(string url) => new(url, headers: new Dictionary<string, string> { ["User-Agent"] = BrowserAgent });
    }

    private Task<string> LoadPlayerScript(string videoId) => playerScript.Get(videoId,
        html => html.FirstMatch(@"""jsUrl""\s*:\s*""(/s/player/[a-f0-9]+/[^""]+base\.js)""")?[1]
            ?? html.FirstMatch(@"(/s/player/[a-f0-9]+/player_ias\.vflset/[^""]+base\.js)")?[1],
        html => { if (html.FirstMatch(@"""VISITOR_DATA"":""([^""]+)""")?[1] is { } token) SetVisitor(token); });

    /// The player script in the variant the solver was made for: the page names whichever variant it was
    /// served, and the solver finds nothing in some of them.
    public static string? SolverVariant(string path) =>
        path.FirstMatch("^/s/player/([a-zA-Z0-9_-]+)/") is { } match ? $"/s/player/{match[1]}/player_ias.vflset/en_GB/base.js" : null;

    private Task<string> LoadSolverScript(string videoId) => solverScript.Get(videoId,
        html => html.FirstMatch(@"""jsUrl""\s*:\s*""(/s/player/[^""]+base\.js)""") is { } match ? SolverVariant(match[1]) : null);

    private static async Task<string?> MintVisitor()
    {
        var body = new JsonObject
        {
            ["context"] = new JsonObject
            {
                ["client"] = new JsonObject { ["clientName"] = "WEB", ["clientVersion"] = YouTubeClient.Web.Version, ["hl"] = "en", ["gl"] = "US" },
            },
        };
        var call = new HttpCall("https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false", "POST",
            new Dictionary<string, string> { ["Content-Type"] = "application/json", ["User-Agent"] = YouTubeClient.Web.UserAgent }, body.Bytes());
        try
        {
            var json = JsonReading.ParseObject((await Http.Data(call, "YouTube identity").ConfigureAwait(false)).Data);
            return json.Obj("responseContext").Str("visitorData") is { } token ? Uri.UnescapeDataString(token) : null;
        }
        catch { return null; }
    }
}

/// Work asked for by several at the same time, done once.
public sealed class SharedTasks<T>(int limit = int.MaxValue)
{
    private readonly Dictionary<string, Task<T>> running = [];

    /// The task for [key], started with [start] when there is none. A result is kept for the next caller
    /// unless [keep] is false; a failure never is. [renew] starts anew whatever there is.
    public async Task<T> Run(string key, Func<Task<T>> start, bool keep = true, bool renew = false)
    {
        Task<T>? task;
        lock (running)
        {
            if (renew || !running.TryGetValue(key, out task))
            {
                if (running.Count >= limit) running.Clear();
                running[key] = task = Task.Run(start);
            }
        }
        try
        {
            var result = await task.ConfigureAwait(false);
            if (!keep) Remove(key, task);
            return result;
        }
        catch
        {
            Remove(key, task);
            throw;
        }
    }

    private void Remove(string key, Task<T> task) { lock (running) if (running.GetValueOrDefault(key) == task) running.Remove(key); }

    public void Forget(string key) { lock (running) running.Remove(key); }
}
