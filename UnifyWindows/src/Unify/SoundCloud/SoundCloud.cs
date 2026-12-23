using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Unify;

public sealed class SoundCloudFailure(string message, int? status = null) : Failure(message)
{
    public int? Status { get; } = status;
}

/// The SoundCloud account signed in, as its profile shows it.
public sealed record SoundCloudAccountInfo(long Id, string Name, string Permalink = "", string? PhotoUrl = null);

/// A SoundCloud session: the short-lived access token and the long-lived refresh token that renews
/// it, as the website keeps them in its `oauth_token` and `oauth_refresh_token` cookies. It expires when the
/// access token stops being accepted; null when unknown.
public sealed record SoundCloudTokens(string Token, string? RefreshToken = null, DateTimeOffset? ExpiresAt = null)
{
    /// Renewed a minute early, so a request never leaves with a token about to run out.
    public bool ExpiresSoon(DateTimeOffset? now = null) => ExpiresAt is { } end && (now ?? DateTimeOffset.UtcNow) >= end.AddMinutes(-1);

    public override string ToString() => "SoundCloudTokens";
}

/// A playable address for a track: a plain file or an HLS playlist, valid for a few minutes.
public sealed record SoundCloudStream(string Url, bool Hls, string MimeType);

/// SoundCloud's catalogue through the API its website uses (`api-v2.soundcloud.com`), with the
/// public client id the website's scripts carry. Signed in, the account's token goes along; a token
/// that cannot be renewed signs the account out and requests go on anonymously.
public sealed class SoundCloud
{
    public static readonly SoundCloud Shared = new();

    private const string ApiHost = "api-v2.soundcloud.com", ClientIdKey = "soundcloud.clientID", VaultAccount = "soundcloud.account";
    private const string TokenUrl = "https://secure.soundcloud.com/oauth/token";

    private readonly SemaphoreSlim renewing = new(1, 1), readingClient = new(1, 1);
    private readonly ConcurrentDictionary<long, JsonObject> tracks = new();
    private string? clientId = Settings.Shared.Get<string>(ClientIdKey);
    private volatile SoundCloudTokens? session;
    public SoundCloudAccountInfo? Info { get; private set; }

    private SoundCloud()
    {
        if (Secrets.LoadJson(VaultAccount) is not { } saved || saved.Str("token") is not { } token) return;
        session = new(token, saved.Str("refresh"), saved.Long("expires") is > 0 and var expires ? DateTimeOffset.FromUnixTimeMilliseconds(expires) : null);
        if (saved.Long("id") is > 0 and var id) Info = new(id, saved.Str("name") ?? "SoundCloud", saved.Str("permalink") ?? "", saved.Str("photo"));
    }

    public bool SignedIn => session is not null;
    private SoundCloudAccountInfo Account => Info ?? throw new SoundCloudFailure("Sign in to SoundCloud first.");

    // Catalogue

    public Task<List<Music>> SearchTracks(string query, int limit = 30) => Task.Run(async () =>
        (await Page(Api("search/tracks", ("q", query), ("limit", $"{limit}")))).Items.Select(entry => entry.Music).ToList());

    /// A playlist or album with every track, in order. Only the first rows come in full; the rest are
    /// ids read in batches.
    public Task<List<Music>> Playlist(long id) => Task.Run(async () =>
    {
        var rows = (await Get(Api($"playlists/{id}", ("representation", "full")))).Objs("tracks");
        var ids = rows.Select(row => row.Long("id") ?? 0).Where(row => row > 0).ToList();
        var full = new Dictionary<long, JsonObject>();
        foreach (var row in rows) if (row["title"] is not null && row.Long("id") is { } rowId) full[rowId] = row;
        foreach (var batch in ids.Where(row => !full.ContainsKey(row)).Distinct().Chunk(50))
            foreach (var item in (JsonNode.Parse(await Fetch(Api("tracks", ("ids", string.Join(",", batch))))) as JsonArray)?.OfType<JsonObject>() ?? [])
                if (item.Long("id") is { } itemId) full[itemId] = item;
        foreach (var row in full.Values) Remember(row);
        return ids.Select(row => full.TryGetValue(row, out var json) ? SoundCloudParsing.Track(json) : null).OfType<Music>().ToList();
    });

    // Account

    /// Checks [token] with the account's profile, then keeps it with [refreshToken].
    public Task<SoundCloudAccountInfo> Connect(string token, string? refreshToken) => Task.Run(async () =>
    {
        if (!IsToken(token)) throw new SoundCloudFailure("SoundCloud did not open a session.");
        var json = JsonReading.ParseObject(await Fetch(Api("me"), explicitToken: token));
        if (json.Long("id") is not (> 0 and var id)) throw new SoundCloudFailure("SoundCloud did not open a session.");
        Info = new(id, json.Str("username") ?? json.Str("full_name") ?? "SoundCloud", json.Str("permalink") ?? "", SoundCloudParsing.LargestImage(json.Str("avatar_url")));
        Store(new(token, IsToken(refreshToken) ? refreshToken : null, SoundCloudParsing.TokenExpiry(token)));
        tracks.Clear();
        return Info;
    });

    public void SignOut()
    {
        session = null;
        Info = null;
        tracks.Clear();
        Secrets.Delete(VaultAccount);
    }

    private void Store(SoundCloudTokens value)
    {
        session = value;
        Secrets.SaveJson(new JsonObject
        {
            ["token"] = value.Token, ["refresh"] = value.RefreshToken ?? "", ["expires"] = value.ExpiresAt?.ToUnixTimeMilliseconds() ?? 0,
            ["id"] = Info?.Id ?? 0, ["name"] = Info?.Name ?? "", ["permalink"] = Info?.Permalink ?? "", ["photo"] = Info?.PhotoUrl ?? "",
        }, VaultAccount);
    }

    /// The signed-in account's liked tracks, newest first, with when each was liked.
    public Task<TrackList> Likes(int limit = 2000) => Task.Run(async () =>
    {
        var liked = (await AllPages(Api($"users/{Account.Id}/track_likes", ("limit", "200")), limit)).Where(entry => entry.Music.Kind == MusicKind.Track).ToList();
        return new TrackList(liked.Select(entry => entry.Music).ToList(), liked.Select(entry => entry.Added).ToList(), NewestFirst: true);
    });

    /// The ids of every liked track: which songs show a filled heart.
    public async Task<HashSet<long>> LikedTrackIds() => (await Likes(5000).ConfigureAwait(false)).Tracks
        .Select(track => long.TryParse(track.Id[SoundCloudIds.Track.Length..], out var id) ? id : 0).Where(id => id > 0).ToHashSet();

    /// Likes a track or takes the like back, as the website's heart does.
    public Task SetLiked(long trackId, bool liked) => Task.Run(() => Fetch(Api($"users/{Account.Id}/track_likes/{trackId}"), method: liked ? "PUT" : "DELETE"));

    /// Playlists and albums the account made or liked, as its library shows them.
    public Task<List<Music>> LibraryPlaylists() => Task.Run(async () =>
    {
        var id = Account.Id;
        List<Entry> library;
        try { library = await AllPages(Api("me/library/all", ("limit", "100")), 500); }
        catch { library = (await Page(Api($"users/{id}/playlists", ("limit", "100")))).Items; }
        return library.Select(entry => entry.Music).Where(item => item.Kind == MusicKind.Playlist).DistinctBy(item => item.Id).ToList();
    });

    /// Adds [trackIds] at the end of one of the account's own playlists. Like the website, it sends the
    /// playlist's whole list of tracks back with the new ones after them. Nothing is sent unless
    /// SoundCloud gave every track the playlist has, so none can be lost.
    public Task Add(IEnumerable<long> trackIds, long playlistId) => Task.Run(async () =>
    {
        var account = Account;
        var json = await Get(Api($"playlists/{playlistId}"));
        if (json.Obj("user").Long("id") != account.Id) throw new SoundCloudFailure("Songs can only be added to your own SoundCloud playlists.", 403);
        var current = json.Objs("tracks").Select(track => track.Long("id") ?? 0).Where(id => id > 0).ToList();
        if (current.Count != (json.Int("track_count") ?? current.Count))
            throw new SoundCloudFailure("SoundCloud did not give the whole playlist, so it was left as it is.");
        await Fetch(Api($"playlists/{playlistId}"), method: "PUT", body: SoundCloudParsing.PlaylistUpdate(current.Concat(trackIds)));
    });

    /// An item of a list, with when it was put there (likes and reposts say).
    private sealed record Entry(Music Music, DateTimeOffset? Added);

    private async Task<List<Entry>> AllPages(string first, int limit)
    {
        var items = new List<Entry>();
        var seen = new HashSet<string>();
        for (var next = first; next is not null && seen.Add(next) && UrlParts.Host(next) == ApiHost;)
        {
            var page = await Page(next);
            items.AddRange(page.Items);
            if (items.Count >= limit || page.Items.Count == 0) break;
            next = page.Next;
        }
        return items.Take(limit).ToList();
    }

    // Streams

    /// A plain MP3 first (it seeks and starts fastest), then unencrypted HLS. Encrypted copies need
    /// DRM and previews are not the track, so neither is used.
    public Task<SoundCloudStream> Stream(long trackId) => Task.Run(async () =>
    {
        var json = await TrackJson(trackId);
        if (json.Str("policy") == "BLOCK") throw new SoundCloudFailure("This SoundCloud track is not available in your country.");
        if (json.Bool("streamable") == false) throw new SoundCloudFailure("This SoundCloud track cannot be streamed.");
        var candidates = json.Obj("media").Objs("transcodings");
        var chosen = SoundCloudParsing.PreferredTranscodings(candidates);
        if (chosen.Count == 0)
            throw new SoundCloudFailure(json.Str("policy") == "SNIP" || candidates.Count > 0 && candidates.All(item => item.Bool("snipped") == true)
                ? "SoundCloud only offers a preview of this track." : "SoundCloud has no stream of this track that Unify can play.");
        Exception? last = null;
        foreach (var transcoding in chosen)
        {
            try
            {
                var address = transcoding.Str("url")!;
                if (json.Str("track_authorization") is { } authorization) address = UrlParts.AppendingQuery(address, ("track_authorization", authorization));
                if ((await Get(address)).Str("url") is not { } url) continue;
                var format = transcoding.Obj("format");
                return new SoundCloudStream(url, format.Str("protocol") == "hls", format.Str("mime_type") ?? "");
            }
            catch (Exception error) { last = error; }
        }
        throw last ?? new SoundCloudFailure("The audio of this SoundCloud track could not be opened.");
    });

    public void Forget(long trackId) => tracks.TryRemove(trackId, out _);

    private async Task<JsonObject> TrackJson(long id)
    {
        if (tracks.TryGetValue(id, out var known)) return known;
        var json = await Get(Api($"tracks/{id}"));
        Remember(json);
        return json;
    }

    private void Remember(JsonObject json) { if (json.Long("id") is > 0 and var id && json["media"] is not null) tracks[id] = json; }

    // Requests

    private static string Api(string path, params (string, string)[] query)
    {
        var url = $"https://{ApiHost}/{path}";
        return query.Length == 0 ? url : UrlParts.AppendingQuery(url, query);
    }

    private async Task<(List<Entry> Items, string? Next)> Page(string url)
    {
        var json = await Get(UrlParts.AppendingQuery(url, ("linked_partitioning", "1")));
        var items = new List<Entry>();
        foreach (var row in json.Objs("collection"))
        {
            // Profile and library lists wrap each entity with what kind of post it is.
            var entity = row.Obj("track") ?? row.Obj("playlist") ?? row.Obj("system_playlist") ?? row;
            if (entity.Str("kind") == "track") Remember(entity);
            if (SoundCloudParsing.Item(entity) is { } music) items.Add(new(music, SoundCloudParsing.AddedDate(row)));
        }
        return (items.DistinctBy(entry => entry.Music.Id).ToList(), json.Str("next_href") is { } next && next.StartsWith("https://") ? next : null);
    }

    private async Task<JsonObject> Get(string url) => JsonReading.ParseObject(await Fetch(url).ConfigureAwait(false));

    private static Dictionary<string, string> SiteHeaders() => new()
    {
        ["User-Agent"] = YouTubeMusic.BrowserAgent, ["Accept"] = "application/json", ["Origin"] = "https://soundcloud.com", ["Referer"] = "https://soundcloud.com/",
    };

    /// Sends the request with the current client id, and with a fresh one if SoundCloud refused it.
    /// A refused access token is renewed once with the refresh token; a session that cannot be renewed
    /// is over, and the request goes on anonymously. [explicitToken] is a token being checked: its
    /// refusal is the answer.
    private async Task<byte[]> Fetch(string url, string? explicitToken = null, string method = "GET", byte[]? body = null)
    {
        // The account's token goes to SoundCloud's own API only.
        if (!Uri.TryCreate(url, UriKind.Absolute, out var target) || target.Scheme != "https" || !target.Host.EndsWith(".soundcloud.com"))
            throw new SoundCloudFailure("The address is not one of SoundCloud's.");
        bool refreshed = false, renewed = false;
        var auth = explicitToken ?? await CurrentToken().ConfigureAwait(false);
        while (true)
        {
            var id = await ClientId(refreshed).ConfigureAwait(false);
            var call = new HttpCall(UrlParts.AppendingQuery(url, ("client_id", id)), method, SiteHeaders(), body);
            if (auth is not null) call.Headers["Authorization"] = "OAuth " + auth;
            if (body is not null) call.Headers["Content-Type"] = "application/json";
            var answer = await Http.Send(call, "SoundCloud").ConfigureAwait(false);
            var status = answer.Status;
            if (status is >= 200 and < 300) return answer.Data;
            if (status == 401 && auth is not null)
            {
                if (explicitToken is not null) throw new SoundCloudFailure("SoundCloud did not accept this sign-in.", 401);
                if (!renewed)
                {
                    renewed = true;
                    auth = await Renew(auth).ConfigureAwait(false);
                    continue;
                }
            }
            if (status is 401 or 403 && !refreshed) { refreshed = true; continue; }
            if (status == 401 && auth is not null) { auth = null; continue; }
            throw new SoundCloudFailure(status == 404 ? "SoundCloud does not have this anymore."
                : status == 429 ? "SoundCloud asks to try again later." : $"SoundCloud answered {status}.", status);
        }
    }

    /// The access token to send, renewed first when it has run out. A renewal that fails for want of
    /// a network sends the old one: SoundCloud's answer then decides.
    private async Task<string?> CurrentToken()
    {
        if (session is not { } current) return null;
        if (current.RefreshToken is null || !current.ExpiresSoon()) return current.Token;
        try { return await Renew(current.Token).ConfigureAwait(false) ?? current.Token; } catch { return current.Token; }
    }

    /// A new pair from the refresh token. The account is signed out only when the refresh token itself
    /// is refused (400/401), never on a network failure.
    private async Task<string?> Renew(string rejected)
    {
        await renewing.WaitAsync().ConfigureAwait(false);
        try
        {
            if (session is not { } current) return null;
            if (current.Token != rejected) return current.Token;
            if (current.RefreshToken is not { } refresh)
            {
                SignOut();
                return null;
            }
            var client = SoundCloudParsing.TokenClaims(current.Token).Str("client_id") ?? await ClientId(false).ConfigureAwait(false);
            var headers = SiteHeaders();
            headers["Content-Type"] = "application/x-www-form-urlencoded";
            var form = UrlParts.Encode([("client_id", client), ("grant_type", "refresh_token"), ("refresh_token", refresh)]);
            var answer = await Http.Send(new HttpCall(TokenUrl, "POST", headers, Encoding.UTF8.GetBytes(form)), "SoundCloud").ConfigureAwait(false);
            if (session != current) return session?.Token;
            if (answer.Status is 400 or 401)
            {
                SignOut();
                return null;
            }
            if (answer.Status is < 200 or >= 300) throw new SoundCloudFailure($"SoundCloud did not renew the session ({answer.Status}).", answer.Status);
            var renewed = SoundCloudParsing.TokenAnswer(JsonReading.ParseObject(answer.Data));
            Store(renewed with { RefreshToken = renewed.RefreshToken ?? refresh });
            return renewed.Token;
        }
        finally { renewing.Release(); }
    }

    /// The website's public client id, read from its scripts once and kept until SoundCloud refuses it.
    private async Task<string> ClientId(bool refresh)
    {
        var before = clientId;
        if (!refresh && before is not null) return before;
        await readingClient.WaitAsync().ConfigureAwait(false);
        try
        {
            if (clientId is { } other && other != before) return other;
            static HttpCall Page(string url) => new(url, headers: new Dictionary<string, string> { ["User-Agent"] = YouTubeMusic.BrowserAgent });
            var html = (await Http.Data(Page("https://soundcloud.com/"), "SoundCloud").ConfigureAwait(false)).Text;
            var scripts = Regex.Matches(html, "<script[^>]+src=\"(https://a-v2\\.sndcdn\\.com/assets/[^\"]+\\.js)\"").Select(match => match.Groups[1].Value);
            // The id is in one of the last bundles; reading from the end finds it in one or two requests.
            foreach (var script in scripts.Reverse())
            {
                string text;
                try { text = (await Http.Data(Page(script), "SoundCloud script").ConfigureAwait(false)).Text; } catch (HttpFailure) { continue; }
                if (SoundCloudParsing.ClientId(text) is not { } found) continue;
                Settings.Shared.Set(ClientIdKey, found);
                return clientId = found;
            }
            throw new SoundCloudFailure("SoundCloud could not be reached.");
        }
        finally { readingClient.Release(); }
    }

    private static bool IsToken(string? text) => !string.IsNullOrEmpty(text) && text.All(letter => letter is >= '\x21' and <= '\x7e');
}

public static class SoundCloudParsing
{
    public static string? ClientId(string script) => script.FirstMatch("client_id\\s*[:=]\\s*\"?([0-9A-Za-z]{32})\\b")?[1];

    /// Plain MP3 first, then HLS (AAC, then MP3); never an encrypted copy or a preview.
    public static List<JsonObject> PreferredTranscodings(IEnumerable<JsonObject> transcodings)
    {
        static string Protocol(JsonObject item) => item.Obj("format").Str("protocol") ?? "";
        static string Mime(JsonObject item) => item.Obj("format").Str("mime_type") ?? "";
        return transcodings
            .Where(item => item.Str("url")?.StartsWith("https://") == true && item.Bool("snipped") != true)
            .Where(item => Protocol(item) == "progressive" || Protocol(item) == "hls" && !Mime(item).Contains("opus"))
            .OrderBy(item => Protocol(item) == "progressive" ? 0 : Mime(item).StartsWith("audio/mp4") ? 1 : 2).ToList();
    }

    /// When a list row put its entity there. A row that is the entity itself carries the upload's
    /// date, which is not that.
    public static DateTimeOffset? AddedDate(JsonObject row) =>
        (row["track"] ?? row["playlist"]) is not null && DateTimeOffset.TryParse(row.Str("created_at"), CultureInfo.InvariantCulture,
            DateTimeStyles.AssumeUniversal, out var date) ? date : null;

    public static Music? Item(JsonObject json) => json.Str("kind") switch
    {
        "track" => Track(json),
        "playlist" or "system-playlist" => Playlist(json),
        _ => null,
    };

    public static Music? Track(JsonObject json)
    {
        if (json.Long("id") is not (> 0 and var id) || json.Str("title") is not { } title) return null;
        var (user, publisher) = (json.Obj("user"), json.Obj("publisher_metadata"));
        return new($"{SoundCloudIds.Track}{id}", title, publisher.Str("artist") ?? user.Str("username") ?? "", MusicKind.Track,
            LargestImage(json.Str("artwork_url") ?? user.Str("avatar_url")),
            json.Int("full_duration") is > 0 and var full ? full : json.Int("duration") ?? 0, publisher.Str("album_title") ?? "");
    }

    public static Music? Playlist(JsonObject json)
    {
        if (json.Long("id") is not (> 0 and var id)) return null;
        var user = json.Obj("user");
        return new($"{SoundCloudIds.Playlist}{id}", json.Str("title") ?? "Playlist", user.Str("username") ?? "", MusicKind.Playlist,
            LargestImage(json.Str("artwork_url")), Note: json.Int("track_count") is > 0 and var count ? Format.SongCount(count) : "", Owner: user.Long("id")?.ToString());
    }

    /// The body of `PUT playlists/{id}` that sets a playlist's tracks, in order.
    public static byte[] PlaylistUpdate(IEnumerable<long> tracks) =>
        new JsonObject { ["playlist"] = new JsonObject { ["tracks"] = new JsonArray([.. tracks.Select(id => JsonValue.Create(id))]) } }.Bytes();

    /// SoundCloud serves a 100 px picture by default; the same address with `t500x500` is the large one.
    public static string? LargestImage(string? url) => url?.StartsWith("https://") == true ? url.Replace("-large.", "-t500x500.") : null;

    /// The claims of a JWT access token, or null when the token is opaque.
    public static JsonObject? TokenClaims(string token)
    {
        if (token.Split('.') is not [_, var payload, _]) return null;
        payload = payload.Replace('-', '+').Replace('_', '/');
        try { return JsonReading.ParseObject(Convert.FromBase64String(payload.PadRight((payload.Length + 3) / 4 * 4, '='))); } catch { return null; }
    }

    public static DateTimeOffset? TokenExpiry(string token) => TokenClaims(token).Long("exp") is > 0 and var seconds ? DateTimeOffset.FromUnixTimeSeconds(seconds) : null;

    /// The answer of `secure.soundcloud.com/oauth/token`: a new access token, often a new refresh token.
    public static SoundCloudTokens TokenAnswer(JsonObject json, DateTimeOffset? now = null)
    {
        var token = json.Str("access_token") ?? throw new SoundCloudFailure("SoundCloud did not renew the session.");
        return new(token, json.Str("refresh_token"),
            json.Long("expires_in") is > 0 and var seconds ? (now ?? DateTimeOffset.UtcNow).AddSeconds(seconds) : TokenExpiry(token));
    }
}
