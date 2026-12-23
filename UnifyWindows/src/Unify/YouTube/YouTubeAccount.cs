using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace Unify;

/// The Google account signed in to YouTube Music, as its account menu shows it.
public sealed record YouTubeAccountInfo(string Name, string Handle = "", string? PhotoUrl = null);

/// A playlist songs can be saved to, as YouTube Music's "Save to playlist" dialog lists it: its id without
/// the `VL` of its page, and whether it already holds every song asked about.
public sealed record YouTubePlaylistOption(string PlaylistId, string Title, bool ContainsAll);

/// What the web client sends for a signed-in user: its cookies and the identities read from the page.
public sealed record YouTubeCredential(string Cookie, string? VisitorData = null, string? DataSyncId = null)
{
    public string? Sapisid => Cookies.Value(Cookie, "SAPISID") ?? Cookies.Value(Cookie, "__Secure-3PAPISID");

    /// Never written out, by accident or for a log.
    public override string ToString() => "YouTubeCredential";
}

/// The Google account signed in to YouTube Music, for its library playlists and for the audio of tracks
/// YouTube refuses to play anonymously. The cookies come from Google's own sign-in page, opened in a web
/// view, and are kept among the secrets. Catalogue and video requests never use them.
public sealed class YouTubeAccount
{
    public static readonly YouTubeAccount Shared = new();
    private const string VaultAccount = "youtube.account";
    private const string Origin = "https://music.youtube.com";

    private readonly Lock gate = new();
    private YouTubeCredential? credential;
    public YouTubeAccountInfo? Info { get; private set; }

    private YouTubeAccount()
    {
        if (Secrets.LoadJson(VaultAccount) is not { } saved || saved.Str("cookie") is not { } cookie) return;
        credential = new(cookie, saved.Str("visitorData"), saved.Str("dataSyncId"));
        Info = new(saved.Str("name") ?? "YouTube Music", saved.Str("handle") ?? "", saved.Str("photo"));
    }

    public bool SignedIn => credential is not null;
    /// Whether the session can be sent with a player request.
    public bool CanPlay => credential?.Sapisid is not null;
    public string? VisitorData => credential?.VisitorData;
    /// The account's cookies, for the signed-in page that mints proof-of-origin tokens. Kept in memory only.
    public string? PageCookie => credential?.Cookie;

    /// A player answer for the signed-in listener, and the cookie the stream address must be read with.
    /// [poToken] is the visitor-bound proof of origin a web client's request carries.
    public async Task<(JsonObject Answer, string Cookie)> Player(string videoId, YouTubeClient client, int? signatureTimestamp, string? visitorData, string? poToken = null)
    {
        if (credential is not { } sent || sent.Sapisid is not { } sapisid) throw new YouTubeFailure("Connect a Google account first.", "401");
        var origin = "https://" + client.Host;
        var cookie = Cookies.ForPlayback(sent.Cookie, YouTubeMusic.Language, YouTubeMusic.Region);
        var call = new HttpCall(origin + "/youtubei/v1/player?prettyPrint=false", "POST", new Dictionary<string, string>
        {
            ["Content-Type"] = "application/json", ["User-Agent"] = client.UserAgent, ["Cookie"] = cookie,
            ["Authorization"] = Cookies.SapisidHash(sapisid, origin, DateTimeOffset.UtcNow.ToUnixTimeSeconds()),
            ["X-Goog-AuthUser"] = "0", ["Origin"] = origin, ["X-Origin"] = origin, ["Referer"] = origin + "/",
            ["X-Goog-Api-Format-Version"] = "1", ["X-YouTube-Client-Name"] = client.Number, ["X-YouTube-Client-Version"] = client.Version,
            ["Accept-Language"] = $"{YouTubeMusic.Language}-{YouTubeMusic.Region},{YouTubeMusic.Language};q=0.9",
        }, client.PlayerBody(videoId, signatureTimestamp, visitorData, poToken));
        if (visitorData is not null) call.Headers["X-Goog-Visitor-Id"] = visitorData;
        var answer = await Http.Send(call, "YouTube").ConfigureAwait(false);
        KeepRotatedCookies(answer, sent);
        if (answer.Status is < 200 or >= 300)
            throw new YouTubeFailure(answer.Status == 401 ? "Google closed the session. Connect the account again." : $"YouTube answered {answer.Status}.", $"{answer.Status}");
        return (JsonReading.ParseObject(answer.Data), cookie);
    }

    /// Google rotates some cookies on its answers: the stored ones follow.
    private void KeepRotatedCookies(HttpAnswer answer, YouTubeCredential sent)
    {
        if (!answer.Headers.TryGetValues("Set-Cookie", out var set)) return;
        lock (gate)
        {
            if (credential != sent) return;
            var merged = Cookies.Merge(sent.Cookie, set);
            if (merged != sent.Cookie) Save(sent with { Cookie = merged }, null);
        }
    }

    /// Checks the cookies with the account menu, then keeps them. The identities read from the page can
    /// be refused (403) while the cookies alone open the account: those are tried without them.
    public async Task<YouTubeAccountInfo> Connect(string cookie, string? visitorData, string? dataSyncId)
    {
        var full = new YouTubeCredential(cookie, visitorData is "" ? null : visitorData, dataSyncId is "" ? null : dataSyncId);
        YouTubeFailure? refused = null;
        foreach (var candidate in new[] { full, full with { DataSyncId = null }, new YouTubeCredential(cookie) }.Distinct())
            for (var round = 0; round < 2; round++)
                try
                {
                    var response = await Request("account/account_menu", [], explicitly: candidate).ConfigureAwait(false);
                    var account = YouTubeParsing.AccountMenu(response) ?? throw new YouTubeFailure("Google did not open a YouTube Music session.");
                    lock (gate) Save(candidate, account);
                    return account;
                }
                catch (YouTubeFailure failure) when (failure.Status == "403")
                {
                    refused = failure;
                    // A session Google has just opened can be refused for a few seconds.
                    if (round == 0) await Task.Delay(2500).ConfigureAwait(false);
                }
        throw refused ?? new YouTubeFailure("Google did not open a YouTube Music session.");
    }

    public void SignOut()
    {
        lock (gate)
        {
            credential = null;
            Info = null;
            Secrets.Delete(VaultAccount);
        }
    }

    private void Save(YouTubeCredential value, YouTubeAccountInfo? account)
    {
        credential = value;
        if (account is not null) Info = account;
        Secrets.SaveJson(new JsonObject
        {
            ["cookie"] = value.Cookie, ["visitorData"] = value.VisitorData ?? "", ["dataSyncId"] = value.DataSyncId ?? "",
            ["name"] = Info?.Name ?? "", ["handle"] = Info?.Handle ?? "", ["photo"] = Info?.PhotoUrl ?? "",
        }, VaultAccount);
    }

    // Library

    /// Playlists of the library: the account's own, the ones it saved, and Liked Music.
    public Task<List<Music>> LibraryPlaylists() => Task.Run(async () =>
    {
        var first = await Request("browse", new() { ["browseId"] = "FEmusic_liked_playlists" });
        var playlists = YouTubeParsing.LibraryPlaylists(first);
        var seen = new HashSet<string>();
        var token = YouTubeParsing.Continuation(first, preferShelf: false);
        for (var pages = 0; token is not null && seen.Add(token) && pages < 20; pages++)
        {
            var page = await Request("browse", new() { ["continuation"] = token });
            var rows = YouTubeParsing.LibraryPlaylists(page);
            if (rows.Count == 0) break;
            playlists.AddRange(rows);
            token = YouTubeParsing.Continuation(page, preferShelf: false);
        }
        return playlists.DistinctBy(playlist => playlist.Id).ToList();
    });

    /// A playlist as the account sees it, private ones included.
    public Task<List<Music>> Playlist(string playlistId, int limit = 5000) => Task.Run(async () =>
    {
        var first = await Request("browse", new() { ["browseId"] = "VL" + YouTubeParsing.BarePlaylist(playlistId) });
        // The page can also hold a shelf of suggestions: only the playlist's own shelf is read.
        var rows = YouTubeParsing.TrackRows(JsonReading.First(first, node => node.Obj("musicPlaylistShelfRenderer")) ?? first);
        await YouTubeMusic.FollowPages(first, rows, limit, body => Request("browse", body));
        return rows.Take(limit).ToList();
    });

    /// The suggestions YouTube Music makes for the signed-in listener.
    public Task<List<HomeShelf>> HomeShelves() => Task.Run(() => YouTubeMusic.HomePages((body, query) => Request("browse", body, query)));

    // Likes

    /// The videos of Liked Music: which songs show a filled heart.
    public async Task<HashSet<string>> LikedVideoIds() => (await Playlist("LM").ConfigureAwait(false))
        .Where(track => track.Id.StartsWith(YouTubeIds.Track)).Select(track => track.Id[YouTubeIds.Track.Length..]).ToHashSet();

    /// Likes a video, which puts it in Liked Music, or takes the like back, as the web client's heart does.
    public Task SetLiked(string videoId, bool liked) =>
        Request(liked ? "like/like" : "like/removelike", new() { ["target"] = new JsonObject { ["videoId"] = videoId } });

    // Adding to playlists

    /// The playlists [videoIds] can be saved to, as YouTube Music's "Save to playlist" dialog lists
    /// them: the account's own, with whether each already holds them all.
    public async Task<List<YouTubePlaylistOption>> AddOptions(IEnumerable<string> videoIds) =>
        YouTubeParsing.AddToPlaylistOptions(await Request("playlist/get_add_to_playlist",
            new() { ["videoIds"] = new JsonArray([.. videoIds.Select(id => JsonValue.Create(id))]) }).ConfigureAwait(false));

    /// Adds [videoIds] at the end of one of the account's playlists, in order.
    public async Task Add(IEnumerable<string> videoIds, string playlistId)
    {
        var answer = await Request("browse/edit_playlist", YouTubeParsing.AddToPlaylistBody(videoIds, playlistId)).ConfigureAwait(false);
        if (answer.Str("status") != "STATUS_SUCCEEDED")
            throw new YouTubeFailure("YouTube Music did not add the songs. They may be in the playlist already.");
    }

    // Requests

    private Task<JsonObject> Request(string endpoint, JsonObject body, params (string, string)[] query) => Request(endpoint, body, null, query);

    private async Task<JsonObject> Request(string endpoint, JsonObject body, YouTubeCredential? explicitly, params (string, string)[] query)
    {
        var sent = explicitly ?? credential ?? throw new YouTubeFailure("Connect a Google account first.", "401");
        var sapisid = sent.Sapisid ?? throw new YouTubeFailure("The Google session is incomplete. Connect the account again.", "401");
        var client = new JsonObject
        {
            ["clientName"] = "WEB_REMIX", ["clientVersion"] = YouTubeMusic.MusicClientVersion, ["hl"] = YouTubeMusic.Language, ["gl"] = YouTubeMusic.Region,
        };
        if (sent.VisitorData is { } visitor) client["visitorData"] = visitor;
        var context = new JsonObject { ["client"] = client };
        var page = Cookies.DelegatedPageId(sent.DataSyncId);
        if (page is not null) context["user"] = new JsonObject { ["onBehalfOfUser"] = page };
        var payload = (JsonObject)body.DeepClone();
        payload["context"] = context;
        var url = $"{Origin}/youtubei/v1/{endpoint}?prettyPrint=false";
        var call = new HttpCall(query.Length == 0 ? url : UrlParts.AppendingQuery(url, query), "POST", new Dictionary<string, string>
        {
            ["Content-Type"] = "application/json", ["Cookie"] = sent.Cookie,
            ["Authorization"] = Cookies.SapisidHash(sapisid, Origin, DateTimeOffset.UtcNow.ToUnixTimeSeconds()),
            ["X-Goog-AuthUser"] = "0", ["Origin"] = Origin, ["X-Origin"] = Origin, ["Referer"] = Origin + "/",
            ["User-Agent"] = YouTubeMusic.BrowserAgent, ["X-Goog-Api-Format-Version"] = "1",
            ["X-YouTube-Client-Name"] = "67", ["X-YouTube-Client-Version"] = YouTubeMusic.MusicClientVersion,
        }, payload.Bytes());
        if (sent.VisitorData is { } identity) call.Headers["X-Goog-Visitor-Id"] = identity;
        var answer = await Http.Send(call, "YouTube Music").ConfigureAwait(false);
        if (explicitly is null) KeepRotatedCookies(answer, sent);
        if (answer.Status == 401) throw new YouTubeFailure("Google closed the session. Connect the account again.", "401");
        if (answer.Status is >= 200 and < 300) return JsonReading.ParseObject(answer.Data);
        // A brand-account delegation that is refused: once more as the main account.
        if (answer.Status == 403 && page is not null && explicitly is null)
        {
            lock (gate) if (credential is { } held) Save(held with { DataSyncId = null }, null);
            return await Request(endpoint, body, query).ConfigureAwait(false);
        }
        throw new YouTubeFailure($"YouTube Music answered {answer.Status}.", $"{answer.Status}");
    }
}

/// The web client's cookies and what is made from them.
public static class Cookies
{
    /// The `Authorization` value of the web client: SHA-1 of "seconds SAPISID origin", in hexadecimal.
    public static string SapisidHash(string sapisid, string origin, long now) =>
        $"SAPISIDHASH {now}_{Convert.ToHexStringLower(SHA1.HashData(Encoding.UTF8.GetBytes($"{now} {sapisid} {origin}")))}";

    public static List<(string Name, string Value)> Pairs(string cookie) =>
        cookie.Split(';').Select(part => part.Trim()).Where(part => part.IndexOf('=') > 0)
            .Select(part => (part[..part.IndexOf('=')], part[(part.IndexOf('=') + 1)..])).ToList();

    public static string? Value(string cookie, string name) =>
        Pairs(cookie).Where(pair => pair.Name == name).Select(pair => pair.Value).FirstOrDefault() is { Length: > 0 } value ? value : null;

    private static string Joined(IEnumerable<(string Name, string Value)> pairs) => string.Join("; ", pairs.Select(pair => $"{pair.Name}={pair.Value}"));

    /// `Set-Cookie` values applied to a `Cookie` header: new values replace old ones, expired cookies are removed.
    public static string Merge(string cookie, IEnumerable<string> setCookies)
    {
        var pairs = new List<(string Name, string Value)>();
        void Set(string name, string value)
        {
            var at = pairs.FindIndex(pair => pair.Name == name);
            if (at < 0) pairs.Add((name, value)); else pairs[at] = (name, value);
        }
        foreach (var (name, value) in Pairs(cookie)) Set(name, value);
        foreach (var header in setCookies)
        {
            var parts = header.Split(';').Select(part => part.Trim()).ToList();
            var at = parts[0].IndexOf('=');
            if (at <= 0) continue;
            var (name, value) = (parts[0][..at], parts[0][(at + 1)..]);
            var expired = value.Length == 0 || parts.Skip(1).Any(part =>
            {
                var attribute = part.ToLowerInvariant();
                return attribute == "max-age=0" || attribute.StartsWith("max-age=-")
                    || attribute.StartsWith("expires=") && DateTimeOffset.TryParse(part[8..], System.Globalization.CultureInfo.InvariantCulture, out var date) && date < DateTimeOffset.UtcNow;
            });
            if (expired) pairs.RemoveAll(pair => pair.Name == name); else Set(name, value);
        }
        return Joined(pairs);
    }

    /// [cookie] with its `PREF` cookie asking for the app's language and region.
    public static string ForPlayback(string cookie, string language, string region)
    {
        var pairs = Pairs(cookie);
        var at = pairs.FindIndex(pair => pair.Name == "PREF");
        var preferences = (at < 0 ? "" : pairs[at].Value).Split('&', StringSplitOptions.RemoveEmptyEntries)
            .Where(item => !item.StartsWith("hl=") && !item.StartsWith("gl=")).Append("hl=" + language).Append("gl=" + region);
        var pref = ("PREF", string.Join("&", preferences));
        if (at < 0) pairs.Add(pref); else pairs[at] = pref;
        return Joined(pairs);
    }

    /// The page id of a brand account: `DATASYNC_ID` reads "pageId||accountId" for a brand account and
    /// "accountId||" for the main one, which needs no delegation.
    public static string? DelegatedPageId(string? dataSyncId) =>
        dataSyncId?.Split("||") is [{ Length: > 0 } page, { Length: > 0 }, ..] ? page : null;
}
