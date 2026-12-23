// Follows Melo's `potoken` package (GPL-3.0): BotGuard proof-of-origin tokens, minted in a web page.
using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Avalonia.Threading;

namespace Unify;

public sealed class PoTokenFailure(string message) : Failure(message);

/// The messages of YouTube's attestation service.
public static class PoTokenMessages
{
    public sealed record Challenge(string Interpreter, string Program, string GlobalName);

    /// The `Create` answer: the challenge, either plain or scrambled (base64 of bytes less 97).
    public static Challenge ChallengeOf(byte[] data)
    {
        var answer = List(data);
        var fields = JsonReading.Text(answer.ElementAtOrDefault(1)) is { } scrambled && Bytes(scrambled) is { } bytes
            ? List(bytes.Select(value => unchecked((byte)(value + 97))).ToArray()) : answer.FirstOrDefault() as JsonArray ?? [];
        if (fields.Count > 5 && JsonReading.Text(fields[4]) is { } program && JsonReading.Text(fields[5]) is { } name
            && (fields[1] as JsonArray)?.Select(JsonReading.Text).FirstOrDefault(text => text is not null) is { } interpreter)
            return new(interpreter, program, name);
        throw new PoTokenFailure("YouTube’s challenge could not be read.");
    }

    /// The `GenerateIT` answer: the integrity token and how many seconds it lasts.
    public static (byte[] Token, double Lifetime) Integrity(byte[] data)
    {
        var answer = List(data);
        return JsonReading.Text(answer.ElementAtOrDefault(0)) is { } text && Bytes(text) is { } token
            && answer.ElementAtOrDefault(1) is JsonValue value && value.TryGetValue<double>(out var lifetime)
            ? (token, lifetime) : throw new PoTokenFailure("YouTube gave no integrity token.");
    }

    /// YouTube's base64: the URL alphabet, with `.` for padding.
    public static byte[]? Bytes(string base64)
    {
        var standard = base64.Replace('-', '+').Replace('_', '/').Replace('.', '=');
        try { return Convert.FromBase64String(standard.PadRight((standard.Length + 3) / 4 * 4, '=')); } catch (FormatException) { return null; }
    }

    /// A minted token as requests carry it.
    public static string Token(byte[] bytes) => Convert.ToBase64String(bytes).Replace('+', '-').Replace('/', '_');

    private static JsonArray List(byte[] data)
    {
        try { if (JsonNode.Parse(data) is JsonArray list) return list; } catch (JsonException) { }
        throw new PoTokenFailure("YouTube’s attestation answer is not a list.");
    }
}

/// One loaded BotGuard: a hidden web page that has run YouTube's challenge, holds an integrity token
/// and mints tokens from it until that expires. Unify sends the two attestation requests itself.
///
/// Anonymously the page is a plain text file of www.youtube.com, for its address alone. For the signed-in
/// account it is the real music.youtube.com with the account's cookies: YouTube's media servers did not
/// accept tokens from an empty page for the account's web clients and cut each address off after about a
/// minute of media. YouTube's Trusted Types policy forbids the page to evaluate BotGuard's interpreter,
/// so the web view runs it as a script of its own.
public sealed class PoTokenPage : IDisposable
{
    private const string RequestKey = "O43z0dpjhgX20SCx4KAo";
    private const string AttestationKey = "AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw";

    private readonly HiddenWebPage page;
    private DateTime expires = DateTime.MinValue;

    private PoTokenPage(HiddenWebPage page) => this.page = page;

    public bool Expired => DateTime.UtcNow >= expires;

    /// Sends one attestation request (`Create` or `GenerateIT`) with its body, as the page's own [agent].
    private static async Task<byte[]> Service(string endpoint, string agent, params string[] body)
    {
        var call = new HttpCall("https://www.youtube.com/api/jnn/v1/" + endpoint, "POST", new Dictionary<string, string>
        {
            ["User-Agent"] = agent, ["Accept"] = "application/json", ["Content-Type"] = "application/json+protobuf",
            ["x-goog-api-key"] = AttestationKey, ["x-user-agent"] = "grpc-web-javascript/0.1",
        }, JsonSerializer.SerializeToUtf8Bytes(body));
        return (await Http.Data(call, "YouTube attestation")).Data;
    }

    /// A page for [cookie]'s account (the real music.youtube.com), or the plain anonymous page without one.
    /// On the UI thread.
    public static async Task<PoTokenPage> Load(string? cookie)
    {
        var hidden = await HiddenWebPage.Open();
        var page = new PoTokenPage(hidden);
        try
        {
            if (WebProfiles.Agent is { } agent) hidden.View.UserAgent = agent;
            if (cookie is null) await page.Go("https://www.youtube.com/robots.txt");
            else
            {
                // The cookies live in this page's memory only.
                var jar = hidden.View.TryGetCookieManager() ?? throw new PoTokenFailure("The web view takes no cookies.");
                foreach (var value in PageCookies(cookie)) jar.AddOrUpdateCookie(value);
                await page.Go("https://music.youtube.com/");
            }
            await page.Attest();
            Log.Note(cookie is null ? "token page: anonymous page ready" : "token page: signed-in YouTube Music ready");
            return page;
        }
        catch
        {
            page.Dispose();
            throw;
        }
    }

    /// The cookies of a `Cookie` header for youtube.com, with the EU consent answered if it is not:
    /// otherwise the page would be the consent form.
    public static List<Cookie> PageCookies(string header)
    {
        var pairs = Cookies.Pairs(header);
        if (!pairs.Any(pair => pair.Name is "SOCS" or "CONSENT")) pairs.Add(("SOCS", "CAI"));
        var result = new List<Cookie>();
        foreach (var (name, value) in pairs)
            try { result.Add(new Cookie(name, value, "/", ".youtube.com") { Secure = true }); } catch (CookieException) { }
        return result;
    }

    /// Opens [address] and waits for it itself to have loaded, not a consent or sign-in page.
    private async Task Go(string address)
    {
        var wanted = new Uri(address);
        page.View.Navigate(wanted);
        string? shown = null;
        for (var round = 0; round < 150; round++)
        {
            await Task.Delay(200);
            try { shown = (await page.View.Value("document.readyState + ' ' + location.host"))?.ToString(); } catch { }
            if (shown == "complete " + wanted.Host) return;
        }
        throw new PoTokenFailure($"YouTube did not load for the token page (it showed {shown?.Split(' ')[^1] ?? "nothing"}).");
    }

    /// Runs YouTube's challenge and keeps the integrity token, which tokens are minted from.
    private async Task Attest()
    {
        var view = page.View;
        var agent = (await view.Value("navigator.userAgent"))?.ToString() ?? YouTubeMusic.BrowserAgent;
        var challenge = PoTokenMessages.ChallengeOf(await Service("Create", agent, RequestKey));
        await view.InvokeScript(Assets.Text("potoken.js") + "\n0;");
        await view.InvokeScript(challenge.Interpreter + "\n;0;");
        var response = await view.Call($$"""
            const output = [];
            const botguard = await loadBotGuard({ program: {{JsonSerializer.Serialize(challenge.Program)}}, globalName: {{JsonSerializer.Serialize(challenge.GlobalName)}} });
            const response = await snapshot(botguard, { webPoSignalOutput: output });
            window.webPoSignalOutput = output;
            return response;
            """);
        var botguard = JsonReading.Text(response) ?? throw new PoTokenFailure("BotGuard gave no answer.");
        var (token, lifetime) = PoTokenMessages.Integrity(await Service("GenerateIT", agent, RequestKey, botguard));
        await view.Call($"await createPoTokenMinter(window.webPoSignalOutput, new Uint8Array([{string.Join(',', token)}])); return true;");
        // Ten minutes of margin.
        expires = DateTime.UtcNow.AddSeconds(lifetime - 600);
    }

    /// A token bound to [identifier]: a video id or a visitor identity.
    public async Task<string> Mint(string identifier)
    {
        var numbers = await page.View.Call($"return Array.from(await obtainPoToken(new Uint8Array([{string.Join(',', Encoding.UTF8.GetBytes(identifier))}])));") as JsonArray;
        return numbers is { Count: > 0 } ? PoTokenMessages.Token(numbers.Select(number => (byte)number!.GetValue<int>()).ToArray())
            : throw new PoTokenFailure("No token was minted.");
    }

    public void Dispose() => page.Dispose();
}

/// Keeps one loaded page per visitor identity: the identity's token is minted once, each video's from
/// the same page.
public sealed class PoTokens
{
    public static readonly PoTokens Shared = new();

    /// The video's token goes on the stream address; the session's, bound to the visitor identity, goes in the
    /// web client's player request.
    public sealed record TokenPair(string Video, string Session);

    private readonly SemaphoreSlim gate = new(1, 1);
    private (string Visitor, bool SignedIn, PoTokenPage Page, string Session)? current;

    /// Tokens for [videoId] and [visitor]; with the account's [cookie], minted on the signed-in page.
    /// Whatever stops them is a `PoTokenFailure`, so a reason can say that no token could be made.
    public async Task<TokenPair> Pair(string videoId, string visitor, string? cookie = null)
    {
        await gate.WaitAsync().ConfigureAwait(false);
        try { return await Dispatcher.UIThread.InvokeAsync(() => MintPair(videoId, visitor, cookie)).ConfigureAwait(false); }
        catch (Exception error) when (error is not (PoTokenFailure or OperationCanceledException)) { throw new PoTokenFailure(error.Message); }
        finally { gate.Release(); }
    }

    private async Task<TokenPair> MintPair(string videoId, string visitor, string? cookie)
    {
        var signedIn = cookie is not null;
        if (current is { } held && held.Visitor == visitor && held.SignedIn == signedIn && !held.Page.Expired)
            try { return new(await held.Page.Mint(videoId), held.Session); }
            // An old page may have died: one more try on a new one.
            catch (Exception error) { Log.Note("token page renewed: " + error.Message); }
        current?.Page.Dispose();
        current = null;
        var page = await PoTokenPage.Load(cookie);
        try
        {
            var session = await page.Mint(visitor);
            var video = await page.Mint(videoId);
            current = (visitor, signedIn, page, session);
            return new(video, session);
        }
        catch
        {
            page.Dispose();
            throw;
        }
    }
}
