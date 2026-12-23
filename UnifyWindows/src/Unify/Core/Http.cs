using System.Net;
using System.Net.Http.Headers;
using System.Text;

namespace Unify;

/// An error whose message is shown to the user.
public class Failure(string message) : Exception(message);

public class HttpFailure(string message, int? status = null) : Failure(message)
{
    public int? Status { get; } = status;
}

/// A request that can be sent more than once.
public sealed class HttpCall(string url, string method = "GET", IEnumerable<KeyValuePair<string, string>>? headers = null, byte[]? body = null)
{
    public string Url { get; set; } = url;
    public string Method { get; set; } = body is null ? method : method == "GET" ? "POST" : method;
    public Dictionary<string, string> Headers { get; } = new(headers ?? [], StringComparer.OrdinalIgnoreCase);
    public byte[]? Body { get; set; } = body;

    public HttpRequestMessage Message(string? url = null)
    {
        var message = new HttpRequestMessage(new HttpMethod(Method), url ?? Url)
        {
            Version = HttpVersion.Version20,
            VersionPolicy = HttpVersionPolicy.RequestVersionOrLower,
        };
        if (Body is not null) message.Content = new ByteArrayContent(Body);
        foreach (var (name, value) in Headers)
        {
            if (name.StartsWith("Content-", StringComparison.OrdinalIgnoreCase)) message.Content?.Headers.TryAddWithoutValidation(name, value);
            else message.Headers.TryAddWithoutValidation(name, value);
        }
        if (!Headers.ContainsKey("Accept")) message.Headers.TryAddWithoutValidation("Accept", "*/*");
        if (!Headers.ContainsKey("Accept-Language")) message.Headers.TryAddWithoutValidation("Accept-Language", "en-US,en;q=0.9");
        return message;
    }
}

public sealed record HttpAnswer(byte[] Data, int Status, HttpResponseHeaders Headers, HttpContentHeaders ContentHeaders)
{
    public string Text => Encoding.UTF8.GetString(Data);
    public string? Header(string name) =>
        Headers.TryGetValues(name, out var values) || ContentHeaders.TryGetValues(name, out values) ? string.Join(", ", values) : null;
}

/// Plain HTTP that keeps no cookies of its own: each service sends exactly the cookies and tokens it is
/// given, nothing a previous answer left behind.
public static class Http
{
    private static readonly HttpClient Client = Make(6);
    /// The same with more connections to one host, for many small reads that are all needed at once.
    private static readonly HttpClient Wide = Make(16);

    private static readonly TimeSpan Wait = TimeSpan.FromSeconds(20);
    private static readonly TimeSpan Whole = TimeSpan.FromSeconds(60);

    private static HttpClient Make(int connections) => new(new SocketsHttpHandler
    {
        UseCookies = false,
        AllowAutoRedirect = false,
        AutomaticDecompression = DecompressionMethods.All,
        MaxConnectionsPerServer = connections,
        ConnectTimeout = TimeSpan.FromSeconds(15),
        PooledConnectionIdleTimeout = TimeSpan.FromSeconds(60),
        PooledConnectionLifetime = TimeSpan.FromMinutes(10),
    }) { Timeout = Timeout.InfiniteTimeSpan };

    /// Sends [call] and gives any answer, whatever its status, before its body is read. Waits 20 seconds.
    public static async Task<HttpResponseMessage> Open(HttpCall call, CancellationToken cancel = default, bool wide = false)
    {
        using var timer = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        timer.CancelAfter(Wait);
        var url = call.Url;
        for (var hop = 0; ; hop++)
        {
            var response = await (wide ? Wide : Client).SendAsync(call.Message(url), HttpCompletionOption.ResponseHeadersRead, timer.Token)
                .ConfigureAwait(false);
            if ((int)response.StatusCode is not (301 or 302 or 303 or 307 or 308) || hop >= 10 || response.Headers.Location is not { } location) return response;
            var next = new Uri(new Uri(url), location);
            if (!Follows(new Uri(url), next)) return response;
            response.Dispose();
            url = next.AbsoluteUri;
        }
    }

    /// Credentials go where they were meant for: redirects are only followed to the same host, or from one of
    /// YouTube's media servers to another, which hand a stream on among themselves.
    public static bool Follows(Uri from, Uri to) =>
        from.Host == to.Host && (to.Scheme == from.Scheme || to.Scheme == "https") || IsMediaServer(from) && IsMediaServer(to);

    private static bool IsMediaServer(Uri url) => url.Scheme == "https" && url.Host.EndsWith(".googlevideo.com");

    /// Sends [call]; the answer with any status.
    public static async Task<HttpAnswer> Send(HttpCall call, string operation, CancellationToken cancel = default, bool wide = false)
    {
        using var timer = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        timer.CancelAfter(Whole);
        try
        {
            using var response = await Open(call, timer.Token, wide).ConfigureAwait(false);
            var data = await response.Content.ReadAsByteArrayAsync(timer.Token).ConfigureAwait(false);
            return new HttpAnswer(data, (int)response.StatusCode, response.Headers, response.Content.Headers);
        }
        catch (Exception) when (cancel.IsCancellationRequested) { throw new OperationCanceledException(cancel); }
        catch (Exception error) when (error is HttpRequestException or OperationCanceledException or IOException)
        {
            throw new HttpFailure($"{operation}: connection unavailable.");
        }
    }

    /// Sends [call]; any status outside 200–299 throws with the status attached.
    public static async Task<HttpAnswer> Data(HttpCall call, string operation, CancellationToken cancel = default, bool wide = false)
    {
        var answer = await Send(call, operation, cancel, wide).ConfigureAwait(false);
        if (answer.Status is < 200 or >= 300) throw new HttpFailure($"{operation}: HTTP response {answer.Status}.", answer.Status);
        return answer;
    }

    /// The bytes at [url], or null when they cannot be had.
    public static async Task<byte[]?> Bytes(string url)
    {
        try { return (await Data(new HttpCall(url), "Download").ConfigureAwait(false)).Data; } catch { return null; }
    }
}

public static class UrlParts
{
    public static List<(string Name, string Value)> Query(string url)
    {
        var start = url.IndexOf('?');
        if (start < 0) return [];
        var end = url.IndexOf('#', start);
        return Form(end < 0 ? url[(start + 1)..] : url[(start + 1)..end]);
    }

    /// Splits `a=b&c=d`. A plus stays a plus, as URLComponents reads it.
    public static List<(string Name, string Value)> Form(string text) =>
        text.Split('&', StringSplitOptions.RemoveEmptyEntries).Select(pair =>
        {
            var at = pair.IndexOf('=');
            return at < 0 ? (Uri.UnescapeDataString(pair), "") : (Uri.UnescapeDataString(pair[..at]), Uri.UnescapeDataString(pair[(at + 1)..]));
        }).ToList();

    public static string? QueryValue(string url, string name) => Query(url).Where(item => item.Name == name).Select(item => item.Value).FirstOrDefault();

    public static string AppendingQuery(string url, params (string Name, string Value)[] items)
    {
        var fragment = url.IndexOf('#');
        if (fragment >= 0) url = url[..fragment];
        var names = items.Select(item => item.Name).ToHashSet();
        var query = Query(url).Where(item => !names.Contains(item.Name)).Concat(items);
        return url.Split('?')[0] + "?" + Encode(query);
    }

    public static string Encode(IEnumerable<(string Name, string Value)> items) =>
        string.Join("&", items.Select(item => Uri.EscapeDataString(item.Name) + "=" + Uri.EscapeDataString(item.Value)));

    public static string Host(string? url) => Uri.TryCreate(url, UriKind.Absolute, out var parsed) ? parsed.Host : "";
}
