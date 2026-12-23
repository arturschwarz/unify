using System.Globalization;
using System.Text.Json.Nodes;

namespace Unify;

/// The Spotify account: a ClientToken for this installation, then Login5 for the user. Only the stored
/// credential is kept (among the secrets); access tokens are renewed from it when a request needs one.
public sealed class SpotifySession
{
    public static readonly SpotifySession Shared = new();

    public sealed record Tokens(string Client, string User) { public override string ToString() => "Tokens"; }

    private sealed class StoredCredential(string username, byte[] bytes)
    {
        public string Username => username;
        public byte[] Bytes => bytes;
    }

    private sealed class ClientGrant(string token, DateTime validUntil, HashSet<string> domains)
    {
        public DateTime ValidUntil => validUntil;
        public IReadOnlySet<string> Domains => domains;

        public string Token(string host) => domains.Count == 0 || domains.Any(domain => host == domain || host.EndsWith("." + domain))
            ? token : throw new SpotifyFailure($"The client token does not cover the {host} service.");
    }

    private sealed class UserGrant(string access, DateTime validUntil, StoredCredential? credential)
    {
        public string Access => access;
        public DateTime ValidUntil => validUntil;
        public StoredCredential? Credential => credential;
    }

    private const string VaultAccount = "spotify.login5", LoginHost = "login5.spotify.com";
    /// `LoginRequest` field of `GoogleSignInCredential` (accepted as a credential in v4).
    private const int GoogleSignIn = 108;

    /// A random UUID generated once per installation.
    private readonly string deviceId;
    private readonly SemaphoreSlim clientGate = new(1, 1), userGate = new(1, 1);
    private ClientGrant? clientGrant;
    private UserGrant? userGrant;
    private StoredCredential? stored;

    private SpotifySession()
    {
        if (Settings.Shared.Get<string>("spotify.deviceID") is { } known) deviceId = known;
        else Settings.Shared.Set("spotify.deviceID", deviceId = NewId());
        if (Secrets.LoadJson(VaultAccount) is { } saved && saved.Str("username") is { } username && saved.Str("credential") is { } encoded)
            try { stored = new(username, Convert.FromBase64String(encoded)); } catch (FormatException) { }
    }

    private static string NewId() => Guid.NewGuid().ToString();

    public string? Username => stored?.Username ?? userGrant?.Credential?.Username;
    public string RequireUsername() => Username ?? throw SpotifyFailure.Auth("Sign in to your Spotify account first.");

    // Sign-in

    /// Login5 v4 with an email address (field 111): Spotify mails a code, asked for through [code].
    public async Task SignIn(string email, Func<int, Task<string>> code)
    {
        var client = (await ClientToken().ConfigureAwait(false)).Token(LoginHost);
        Save(await Exchange(client, 111, ProtoWriter.Build(message => message.String(1, email)), 4, NewId(), code).ConfigureAwait(false), null);
    }

    /// Password sign-in: `NativePassword` as field 101 of a v4 request, v3 only if v4 is refused as a protocol.
    public async Task SignIn(string username, string password, Func<int, Task<string>> code)
    {
        var client = (await ClientToken().ConfigureAwait(false)).Token(LoginHost);
        var credential = ProtoWriter.Build(message => message.String(1, username).String(2, password));
        UserGrant grant;
        try { grant = await Exchange(client, 101, credential, 4, NewId(), code).ConfigureAwait(false); }
        catch (SpotifyFailure failure) when (failure.Kind == SpotifyFailureKind.ProtocolRefused)
        {
            grant = await Exchange(client, 101, credential, 3, null, code).ConfigureAwait(false);
        }
        Save(grant, null);
    }

    /// Sign-in with Google. The ID token is tried first (v4 field 3), then the auth code with its redirect
    /// (fields 1 and 2); v3 for the code if v4 is refused as a protocol. The account must be linked to a
    /// Spotify account.
    public async Task SignInGoogle(string? authCode, string? idToken, string redirectUri)
    {
        var client = (await ClientToken().ConfigureAwait(false)).Token(LoginHost);
        var attempts = new List<(byte[] Credential, int Version)>();
        if (!string.IsNullOrEmpty(idToken)) attempts.Add((ProtoWriter.Build(message => message.String(3, idToken)), 4));
        if (!string.IsNullOrEmpty(authCode))
        {
            var credential = ProtoWriter.Build(message => message.String(1, authCode).String(2, redirectUri));
            attempts.Add((credential, 4));
            attempts.Add((credential, 3));
        }
        if (attempts.Count == 0) throw new SpotifyFailure("Google did not return a sign-in.");
        Exception? refused = null;
        foreach (var (credential, version) in attempts)
        {
            if (version == 3 && refused is not SpotifyFailure { Kind: SpotifyFailureKind.ProtocolRefused }) continue;
            try
            {
                Save(await Exchange(client, GoogleSignIn, credential, version, version == 4 ? NewId() : null,
                    _ => throw new SpotifyFailure("Spotify asked for a check Unify cannot show for a Google sign-in.")).ConfigureAwait(false), null);
                return;
            }
            catch (Exception error) { refused = error; }
        }
        throw refused ?? new SpotifyFailure("Spotify did not accept this Google account. It must be linked to a Spotify account.");
    }

    public void SignOut()
    {
        stored = null;
        userGrant = null;
        Secrets.Delete(VaultAccount);
    }

    // Requests

    /// The two tokens a spclient request carries. A token the server just refused ([rejected]) is renewed.
    public async Task<Tokens> Headers(string host, Tokens? rejected = null)
    {
        await userGate.WaitAsync().ConfigureAwait(false);
        try
        {
            if (rejected is not null && userGrant?.Access == rejected.User) userGrant = null;
            var client = (await ClientToken().ConfigureAwait(false)).Token(host);
            if (userGrant is { } grant && grant.ValidUntil > DateTime.UtcNow) return new(client, grant.Access);
            var credential = stored ?? throw SpotifyFailure.Auth();
            var login = (await ClientToken().ConfigureAwait(false)).Token(LoginHost);
            var renewed = await Exchange(login, 100, ProtoWriter.Build(message => message.String(1, credential.Username).Bytes(2, credential.Bytes)), 3, null,
                _ => throw SpotifyFailure.Auth("Spotify requires signing in again.")).ConfigureAwait(false);
            // Signed out, or in as someone else, while it was asked.
            if (stored != credential) throw SpotifyFailure.Auth();
            Save(renewed, credential);
            return new(client, renewed.Access);
        }
        finally { userGate.Release(); }
    }

    private void Save(UserGrant grant, StoredCredential? previous)
    {
        if (grant.Credential is { } credential)
            Secrets.SaveJson(new JsonObject { ["username"] = credential.Username, ["credential"] = Convert.ToBase64String(credential.Bytes) }, VaultAccount);
        stored = grant.Credential ?? previous;
        userGrant = grant;
    }

    // ClientToken

    /// The domains the installation's client token covers; obtains one if needed. No account is involved.
    public async Task<IReadOnlySet<string>> ClientTokenDomains() => (await ClientToken().ConfigureAwait(false)).Domains;

    private async Task<ClientGrant> ClientToken()
    {
        await clientGate.WaitAsync().ConfigureAwait(false);
        try
        {
            if (clientGrant is { } grant && grant.ValidUntil > DateTime.UtcNow) return grant;
            return clientGrant = await AcquireClientToken().ConfigureAwait(false);
        }
        finally { clientGate.Release(); }
    }

    private async Task<ClientGrant> AcquireClientToken()
    {
        var request = ProtoWriter.Build(message => message.Int(1, 1).Message(2, data => data
            .String(1, SpotifyAndroid.Version).String(2, SpotifyAndroid.ClientId)
            .Message(3, sdk => sdk.Message(1, platform => platform.Bytes(1, SpotifyAndroid.DeviceData())).String(2, deviceId))));
        for (var round = 0; round < 3; round++)
        {
            var response = await Post("https://clienttoken.spotify.com/v1/clienttoken", request, "ClientToken").ConfigureAwait(false);
            if (response.Message(2) is { } granted)
            {
                if (granted.Text(1) is not { } token || !IsToken(token)) throw new SpotifyFailure("The server returned an invalid token.");
                var expires = granted.Number(2) ?? 0;
                var refresh = granted.Number(3) is > 0 and var seconds ? seconds : expires;
                var domains = granted.Messages(4).Select(domain => (domain.Text(1) ?? "").Trim('.').ToLowerInvariant()).Where(domain => domain.Length > 0).ToHashSet();
                return new(token, Deadline(Math.Min(expires, refresh)), domains);
            }
            var challenges = response.Message(3) ?? throw new SpotifyFailure("ClientToken: unknown response.");
            if (challenges.Text(1) is not { Length: > 0 } state) throw new SpotifyFailure("ClientToken: missing challenge state.");
            var answers = new List<byte[]>();
            foreach (var challenge in challenges.Messages(2))
            {
                if (challenge.Number(1) != 3 || challenge.Message(4) is not { } hashcash)
                    throw new SpotifyFailure($"ClientToken: unsupported challenge {challenge.Number(1) ?? -1}.");
                byte[] prefix;
                try { prefix = Convert.FromHexString(hashcash.Text(2) ?? "-"); } catch (FormatException) { throw new SpotifyFailure("Invalid Hashcash prefix."); }
                var suffix = await Hashcash.Solve([], prefix, (int)(hashcash.Number(1) ?? 0)).ConfigureAwait(false);
                answers.Add(ProtoWriter.Build(answer => answer.Int(1, 3).Message(4, cash => cash.String(1, Convert.ToHexString(suffix)))));
            }
            if (answers.Count == 0) throw new SpotifyFailure("ClientToken: empty challenge.");
            request = ProtoWriter.Build(message => message.Int(1, 2).Message(3, reply =>
            {
                reply.String(1, state);
                foreach (var answer in answers) reply.Bytes(2, answer);
            }));
        }
        throw new SpotifyFailure("ClientToken: the server keeps renewing the challenge.");
    }

    // Login5

    private async Task<UserGrant> Exchange(string clientToken, int method, byte[] credential, int version, string? flowId, Func<int, Task<string>> requestCode)
    {
        byte[]? context = null;
        var solutions = new List<byte[]>();
        var codeSubmitted = false;
        for (var round = 0; round < 4; round++)
        {
            var body = ProtoWriter.Build(message =>
            {
                message.Message(1, info => info.String(1, SpotifyAndroid.ClientId).String(2, deviceId));
                if (context is not null) message.Bytes(2, context);
                if (solutions.Count > 0) message.Message(3, list => { foreach (var solution in solutions) list.Bytes(1, solution); });
                if (version == 4 && flowId is not null) message.String(6, flowId);
                message.Bytes(method, credential);
            });
            Proto response;
            try { response = await Post($"https://{LoginHost}/v{version}/login", body, "Spotify sign-in", clientToken).ConfigureAwait(false); }
            catch (SpotifyFailure failure) when (failure.Status == 400)
            {
                throw new SpotifyFailure($"Spotify rejected login protocol v{version}.", 400, SpotifyFailureKind.ProtocolRefused);
            }
            if (response.Message(1) is { } ok) return ReadGrant(ok);
            if (response.Number(2) is { } error)
                throw error switch
                {
                    1 => new SpotifyFailure(method == 111 && codeSubmitted ? "Spotify rejected the login code. Start signing in again."
                        : method == 111 ? "Spotify rejected the email sign-in." : "Spotify rejected the credentials.", 401),
                    3 => new SpotifyFailure($"Spotify rejected login protocol v{version}.", null, SpotifyFailureKind.ProtocolRefused),
                    5 => new SpotifyFailure("Spotify does not know this account.", 401),
                    6 or 8 => new SpotifyFailure("Spotify asks to try again later.", 429, SpotifyFailureKind.RateLimited),
                    _ => new SpotifyFailure($"Spotify sign-in rejected (code {error})."),
                };
            var challengeContext = response.Bytes(5) ?? throw new SpotifyFailure("Missing Login5 context.");
            var challenges = response.Message(3)?.Messages(1) ?? [];
            if (challenges.Count is < 1 or > 4) throw new SpotifyFailure("Unexpected Login5 challenge.");
            context = challengeContext;
            var next = new List<byte[]>();
            foreach (var challenge in challenges)
            {
                if (challenge.Message(1) is { } hashcash)
                {
                    var prefix = hashcash.Bytes(1) ?? throw new SpotifyFailure("Invalid Hashcash challenge.");
                    var clock = System.Diagnostics.Stopwatch.StartNew();
                    var suffix = await Hashcash.Solve(challengeContext, prefix, (int)(hashcash.Number(2) ?? 0)).ConfigureAwait(false);
                    var elapsed = (long)clock.Elapsed.TotalNanoseconds;
                    next.Add(ProtoWriter.Build(solution => solution.Message(1, cash => cash.Bytes(1, suffix)
                        .Message(2, duration => duration.Int(1, elapsed / 1_000_000_000).Int(2, elapsed % 1_000_000_000)))));
                }
                else if (challenge.Message(2) is { } code)
                {
                    var value = await requestCode(code.Number(2) is >= 1 and <= 12 and var length ? (int)length : 6).ConfigureAwait(false);
                    codeSubmitted = true;
                    next.Add(ProtoWriter.Build(solution => solution.Message(2, answer => answer.String(1, value))));
                }
                else throw new SpotifyFailure(method == 101 ? "Spotify asks for a check Unify cannot show. Sign in with a code sent by email instead."
                    : "Spotify asks for a sign-in check that is not implemented.");
            }
            solutions = next;
        }
        throw new SpotifyFailure("Spotify keeps renewing the login challenge.");
    }

    private static UserGrant ReadGrant(Proto ok)
    {
        if (ok.Text(2) is not { } access || !IsToken(access)) throw new SpotifyFailure("Invalid Login5 token.");
        if (ok.Number(4) is not (> 0 and var expiry)) throw new SpotifyFailure("Invalid Login5 token lifetime.");
        var credential = ok.Text(1) is { Length: > 0 } name && ok.Bytes(3) is { Length: > 0 } bytes ? new StoredCredential(name, bytes) : null;
        return new(access, Deadline(expiry), credential);
    }

    // Helpers

    private static async Task<Proto> Post(string url, byte[] body, string operation, string? clientToken = null)
    {
        var call = new HttpCall(url, "POST", new Dictionary<string, string>
        {
            ["Accept"] = "application/x-protobuf", ["Content-Type"] = "application/x-protobuf",
        }, body);
        if (clientToken is not null) call.Headers["client-token"] = clientToken;
        var data = await SpotifyHttp.Send(call, operation).ConfigureAwait(false);
        try { return new Proto(data); } catch (ProtoException) { throw new SpotifyFailure(operation + ": unreadable answer."); }
    }

    /// Renewed a little early: 10 % of the lifetime, at most 30 s.
    private static DateTime Deadline(long seconds) => seconds > 0 ? DateTime.UtcNow.AddSeconds(seconds - Math.Min(30, seconds / 10.0))
        : throw new SpotifyFailure("Invalid token lifetime.");

    private static bool IsToken(string text) => text.Length > 0 && text.All(letter => letter is >= '\x21' and <= '\x7e');
}

/// Spotify's own transport rules: the Android user agent, `Retry-After` on 429 (once), statuses as [SpotifyFailure].
public static class SpotifyHttp
{
    public const string Service = "spclient.wg.spotify.com";

    public static async Task<byte[]> Send(HttpCall call, string operation)
    {
        call.Headers["User-Agent"] = SpotifyAndroid.UserAgent;
        for (var limited = false; ; limited = true)
        {
            HttpAnswer answer;
            try { answer = await Http.Send(call, operation).ConfigureAwait(false); }
            catch (HttpFailure failure) { throw new SpotifyFailure(failure.Message); }
            if (answer.Status == 429)
            {
                if (limited) throw new SpotifyFailure(operation + ": Spotify is limiting requests. Try again in a minute.", 429, SpotifyFailureKind.RateLimited);
                var wait = double.TryParse(answer.Header("Retry-After"), CultureInfo.InvariantCulture, out var seconds) ? seconds : 5;
                await Task.Delay(TimeSpan.FromSeconds(Math.Clamp(wait, 1, 15))).ConfigureAwait(false);
                continue;
            }
            if (answer.Status is < 200 or >= 300) throw new SpotifyFailure($"{operation}: HTTP response {answer.Status}.", answer.Status);
            return answer.Data;
        }
    }

    /// A spclient request with the bearer and client token; a 401 renews the access token and retries once.
    public static async Task<byte[]> Authenticated(string path, string operation, (string, string)[]? query = null, byte[]? body = null,
        string contentType = "application/x-protobuf")
    {
        var url = $"https://{Service}/{path}";
        if (query is not null) url = UrlParts.AppendingQuery(url, query);
        Task<byte[]> Attempt(SpotifySession.Tokens tokens)
        {
            var call = new HttpCall(url, body: body)
            {
                Headers = { ["Authorization"] = "Bearer " + tokens.User, ["client-token"] = tokens.Client, ["Accept"] = contentType },
            };
            if (body is not null) call.Headers["Content-Type"] = contentType;
            else call.Headers["x-accept-list-items"] = "audio-track";
            return Send(call, operation);
        }
        var tokens = await SpotifySession.Shared.Headers(Service).ConfigureAwait(false);
        try { return await Attempt(tokens).ConfigureAwait(false); }
        catch (SpotifyFailure failure) when (failure.Status == 401)
        {
            return await Attempt(await SpotifySession.Shared.Headers(Service, rejected: tokens).ConfigureAwait(false)).ConfigureAwait(false);
        }
    }
}
