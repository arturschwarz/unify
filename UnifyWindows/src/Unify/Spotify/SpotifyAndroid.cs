using System.Runtime.InteropServices;

namespace Unify;

/// The client constants of the analysed Spotify Android package (9.2.0.26), as Melo uses them.
/// They identify that client in its own protocol; they are not a developer app registration.
public static class SpotifyAndroid
{
    public const string ClientId = "9a8d2f0ce77a4e248bb71fefcb557637";
    public const string Version = "9.2.0.26";
    public const int ApiLevel = 36;

    public static string UserAgent => $"Spotify/{Version} Android/{ApiLevel} ({Model})";

    /// The main screen, as the window found it: its size in pixels and its scale.
    public static (int Width, int Height, double Scale) Screen { get; set; } = (1920, 1080, 1);

    private static readonly (string Maker, string Model) Machine = ReadMachine();
    private static string Model => Machine.Model;

    /// The PC's maker and model, as its firmware names them.
    private static (string, string) ReadMachine()
    {
        var (maker, model) = ("PC", "PC");
        if (OperatingSystem.IsWindows())
            try
            {
                const string bios = @"HKEY_LOCAL_MACHINE\HARDWARE\DESCRIPTION\System\BIOS";
                maker = Plain(Microsoft.Win32.Registry.GetValue(bios, "SystemManufacturer", null) as string);
                model = Plain(Microsoft.Win32.Registry.GetValue(bios, "SystemProductName", null) as string);
            }
            catch { }
        return (maker, model);
    }

    /// The text as a header can carry it.
    private static string Plain(string? text)
    {
        var plain = string.Concat((text ?? "").Where(letter => char.IsAsciiLetterOrDigit(letter) || letter is ' ' or '-' or '_' or '.' or ',')).Trim();
        return plain.Length == 0 ? "PC" : plain;
    }

    /// `NativeAndroidData` of the ClientToken request, filled with what this PC can say about itself in
    /// those fields.
    public static byte[] DeviceData()
    {
        var (width, height, scale) = Screen;
        var density = (int)(160 * scale);
        var version = Environment.OSVersion.Version;
        return ProtoWriter.Build(data => data
            .Message(1, dimensions => dimensions.Int(1, width).Int(2, height).Int(3, (int)(Math.Min(width, height) / scale)).Int(4, density).Int(5, density))
            .String(2, $"{version.Major}.{version.Minor}").Int(3, ApiLevel).String(4, "pc").String(5, Model)
            .String(6, Machine.Maker).String(7, Machine.Maker).Int(8, RuntimeInformation.OSArchitecture == Architecture.Arm64 ? 16 : 32));
    }
}

public enum SpotifyFailureKind { General, AuthRequired, ProtocolRefused, RateLimited }

public sealed class SpotifyFailure(string message, int? status = null, SpotifyFailureKind kind = SpotifyFailureKind.General) : Failure(message)
{
    public int? Status { get; } = status;
    public SpotifyFailureKind Kind { get; } = kind;

    public static SpotifyFailure Auth(string message = "Sign in to your Spotify account again.") => new(message, 401, SpotifyFailureKind.AuthRequired);
}

/// Spotify's Google sign-in: Google's authorization page for Spotify's own Google client, and the
/// redirect it sends back.
public static class SpotifyGoogle
{
    public const string RedirectUri = "https://accounts.spotify.com/login/google/redirect";
    /// The client both `accounts.spotify.com/login/google` and the 9.2 app use.
    private const string Client = "1046568431490-ij1gi5shcp2gtorls09frkc56d4mjbe2.apps.googleusercontent.com";

    /// Google's authorization page, asking for a code and an ID token at once: Spotify signs in with either.
    public static string AuthorizationUrl(string state, string nonce) => UrlParts.AppendingQuery("https://accounts.google.com/o/oauth2/v2/auth",
        ("response_type", "code id_token"), ("client_id", Client), ("scope", "openid email profile"),
        ("redirect_uri", RedirectUri), ("state", state), ("nonce", nonce), ("prompt", "select_account"));

    public sealed record Answer(string? Code = null, string? IdToken = null, string? Error = null);

    /// The code and ID token Google returns to Spotify's page, or the error. Null for any other address.
    /// The hybrid response comes in the fragment, a code-only one in the query: both are read.
    public static Answer? Redirect(Uri url)
    {
        if (url.Scheme != "https" || url.Host != "accounts.spotify.com" || url.AbsolutePath.Trim('/') != "login/google/redirect") return null;
        var values = UrlParts.Form(url.Fragment.TrimStart('#')).Concat(UrlParts.Form(url.Query.TrimStart('?'))).ToList();
        string? Value(string name) => values.Where(item => item.Name == name && item.Value.Length > 0).Select(item => item.Value).FirstOrDefault();
        var (code, token) = (Value("code"), Value("id_token"));
        return code is not null || token is not null ? new(code, token) : new(Error: Value("error") ?? "no_code");
    }
}
