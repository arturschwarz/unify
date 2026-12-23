// The client list follows Unify for Mac and Melo, which ported it from Resona (MIT, Copyright (c) 2026
// Code.Saksham), whose list comes from yt-dlp-android (MIT, Copyright (c) 2026 Hamzeh Lahwani).
using System.Text.Json.Nodes;

namespace Unify;

/// InnerTube identities tried in order to resolve a playable audio stream without a Google account.
/// Which ones work anonymously changes over time.
public sealed class YouTubeClient(string name, string number, string version, string userAgent)
{
    public string Name { get; } = name;
    public string Number { get; } = number;
    public string Version { get; } = version;
    public string UserAgent { get; } = userAgent;
    public int? AndroidSdkVersion { get; init; }
    public Dictionary<string, string> ExtraFields { get; init; } = [];
    public string? ApiKey { get; init; }
    public bool UsesPlaybackContext { get; init; }
    /// The signature timestamp comes from the web player script and only suits browser clients.
    public bool SendsSignatureTimestamp { get; init; }
    public bool Embedded { get; init; }
    /// A web client asked with a proof-of-origin token, when YouTube puts its bot check on the others.
    public bool Attested { get; init; }
    /// For the account's clients: whether the stream address needs a proof-of-origin token.
    public bool NeedsStreamToken { get; init; }
    public string Host { get; init; } = "www.youtube.com";

    private const string WebApiKey = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8";
    private const string MobileAgent = "Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1,gzip(gfe)";
    private const string AccountAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0";

    private static YouTubeClient MakeWeb(bool attested) => new("WEB", "1", "2.20260114.08.00",
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")
    {
        ExtraFields = new() { ["originalUrl"] = "https://www.youtube.com", ["platform"] = "DESKTOP" },
        ApiKey = WebApiKey, UsesPlaybackContext = true, SendsSignatureTimestamp = true, Attested = attested,
    };

    public static readonly YouTubeClient Web = MakeWeb(false);

    public static readonly IReadOnlyList<YouTubeClient> All =
    [
        new("VISIONOS", "101", "0.1",
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15")
        {
            ExtraFields = new() { ["osName"] = "visionOS", ["osVersion"] = "1.3.21O771", ["deviceMake"] = "Apple", ["deviceModel"] = "RealityDevice14,1" },
            UsesPlaybackContext = true,
        },
        new("ANDROID_VR", "28", "1.65.10",
            "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip")
        {
            AndroidSdkVersion = 32,
            ExtraFields = new() { ["osName"] = "Android", ["osVersion"] = "12L", ["deviceMake"] = "Oculus", ["deviceModel"] = "Quest 3" },
            UsesPlaybackContext = true,
        },
        new("ANDROID", "3", "21.02.35", "com.google.android.youtube/21.02.35 (Linux; U; Android 11) gzip")
        {
            AndroidSdkVersion = 30, ExtraFields = new() { ["osName"] = "Android", ["osVersion"] = "11" }, UsesPlaybackContext = true,
        },
        new("TVHTML5_SIMPLY_EMBEDDED_PLAYER", "85", "2.0",
            "Mozilla/5.0 (SMART-TV; LINUX; Tizen 6.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/6.0 TV Safari/538.1")
        {
            UsesPlaybackContext = true, Embedded = true,
        },
        new("IOS", "5", "21.02.3", "com.google.ios.youtube/21.02.3 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)")
        {
            ExtraFields = new() { ["osName"] = "iPhone", ["osVersion"] = "18.3.2.22D82", ["deviceMake"] = "Apple", ["deviceModel"] = "iPhone16,2" },
            UsesPlaybackContext = true,
        },
        new("MWEB", "2", "2.20260115.01.00", MobileAgent) { ApiKey = WebApiKey },
        Web,
    ];

    /// The web clients a BotGuard token vouches for, mobile web first.
    public static readonly IReadOnlyList<YouTubeClient> Attesting =
    [
        new("MWEB", "2", "2.20260115.01.00", MobileAgent)
        {
            ApiKey = WebApiKey, UsesPlaybackContext = true, SendsSignatureTimestamp = true, Attested = true,
        },
        MakeWeb(true),
    ];

    /// The web clients asked with the signed-in account, in order.
    public static readonly IReadOnlyList<YouTubeClient> Account =
    [
        new("WEB_REMIX", "67", "1.20260707.12.00", AccountAgent)
        {
            UsesPlaybackContext = true, SendsSignatureTimestamp = true, NeedsStreamToken = true, Host = "music.youtube.com",
        },
        new("WEB_EMBEDDED_PLAYER", "56", "2.20260708.00.00", AccountAgent)
        {
            UsesPlaybackContext = true, SendsSignatureTimestamp = true, Embedded = true,
        },
        new("WEB_CREATOR", "62", "1.20260708.06.00", AccountAgent)
        {
            UsesPlaybackContext = true, SendsSignatureTimestamp = true, NeedsStreamToken = true,
        },
    ];

    public string PlayerUrl => "https://www.youtube.com/youtubei/v1/player?prettyPrint=false" + (ApiKey is null ? "" : "&key=" + ApiKey);

    public byte[] PlayerBody(string videoId, int? signatureTimestamp, string? visitorData, string? poToken = null)
    {
        var client = new JsonObject { ["clientName"] = Name, ["clientVersion"] = Version, ["userAgent"] = UserAgent, ["hl"] = "en", ["gl"] = "US" };
        if (AndroidSdkVersion is { } sdk) client["androidSdkVersion"] = sdk;
        if (visitorData is not null) client["visitorData"] = visitorData;
        if (Name == "WEB") client["utcOffsetMinutes"] = 0;
        foreach (var (key, value) in ExtraFields) client[key] = value;
        var body = new JsonObject
        {
            ["context"] = new JsonObject { ["client"] = client }, ["videoId"] = videoId, ["racyCheckOk"] = true, ["contentCheckOk"] = true,
        };
        if (poToken is not null) body["serviceIntegrityDimensions"] = new JsonObject { ["poToken"] = poToken };
        if (Embedded) body["thirdParty"] = new JsonObject { ["embedUrl"] = "https://www.youtube.com/watch?v=" + videoId };
        if (UsesPlaybackContext)
        {
            var playback = new JsonObject { ["html5Preference"] = "HTML5_PREF_WANTS" };
            if (SendsSignatureTimestamp && signatureTimestamp is { } timestamp) playback["signatureTimestamp"] = timestamp;
            body["playbackContext"] = new JsonObject { ["contentPlaybackContext"] = playback };
        }
        return body.Bytes();
    }
}
