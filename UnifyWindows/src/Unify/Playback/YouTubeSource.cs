using System.Diagnostics;
namespace Unify;

/// A YouTube Music stream as a file to read. The address is resolved through the player endpoint, then read in
/// bounded ranges with the user agent of the client that obtained it, since the CDN throttles or refuses
/// open-ended requests. A refused address is resolved again through another client.
public sealed class YouTubeSource : RangedSource
{
    private static readonly HashSet<int> Refused = [401, 403, 404, 410];
    private const int Attempts = 3;

    private readonly string videoId;
    private readonly YouTubeMedia media;
    private readonly HashSet<string> excluded;
    private YouTubeStream stream;
    private int refusals;

    public override long Length { get; }
    /// The client whose address is read now.
    public string Client => stream.Client;

    private YouTubeSource(string videoId, YouTubeMedia media, YouTubeStream stream, long length, long ahead, IEnumerable<string> excluded) : base(ahead)
    {
        (this.videoId, this.media, this.stream, Length) = (videoId, media, stream, length);
        this.excluded = [.. excluded];
    }

    /// Resolves the address, so an unplayable video fails here with its reason. A song is read some minutes
    /// ahead, a picture about ten seconds, so that a skipped track costs little.
    public static async Task<YouTubeSource> Open(string videoId, YouTubeMedia? media = null, IReadOnlySet<string>? excluding = null)
    {
        media ??= YouTubeMedia.Audio;
        var stream = await YouTubeMusic.Shared.Stream(videoId, media, excluding).ConfigureAwait(false);
        var length = stream.ContentLength > 0 ? stream.ContentLength : await ReadLength(stream).ConfigureAwait(false);
        return new YouTubeSource(videoId, media, stream, length, media == YouTubeMedia.Audio ? 4_000_000 : 6_000_000, excluding ?? new HashSet<string>());
    }

    private static HttpCall Request(YouTubeStream stream, long start, long end)
    {
        var call = new HttpCall(stream.Url, headers: stream.Headers);
        call.Headers["User-Agent"] = stream.UserAgent;
        call.Headers["Range"] = $"bytes={start}-{end - 1}";
        // The bytes as they are: the CDN is not to compress them.
        call.Headers["Accept-Encoding"] = "identity";
        return call;
    }

    private static async Task<long> ReadLength(YouTubeStream stream)
    {
        var answer = await Http.Data(Request(stream, 0, 2), "YouTube audio").ConfigureAwait(false);
        return long.TryParse(answer.Header("Content-Range")?.Split('/')[^1], out var length) && length > 0 ? length
            : throw new YouTubeFailure("The audio length is unknown.");
    }

    protected override async Task Fetch(long start, long end, Action<ReadOnlyMemory<byte>> deliver, CancellationToken cancel)
    {
        while (true)
        {
            var current = stream;
            try
            {
                using var response = await Http.Open(Request(current, start, end), cancel).ConfigureAwait(false);
                var status = (int)response.StatusCode;
                // A whole file where a range was asked for is not what this part of the file holds.
                if (status is < 200 or >= 300 || status != 206 && start != 0) throw new HttpFailure($"YouTube audio: HTTP response {status}.", status);
                await using var body = await response.Content.ReadAsStreamAsync(cancel).ConfigureAwait(false);
                var piece = new byte[32_768];
                while (start < end)
                {
                    using var patience = CancellationTokenSource.CreateLinkedTokenSource(cancel);
                    patience.CancelAfter(TimeSpan.FromSeconds(20));
                    var count = await body.ReadAsync(piece.AsMemory(0, (int)Math.Min(piece.Length, end - start)), patience.Token).ConfigureAwait(false);
                    if (count == 0) break;
                    // Handed on as it arrives: a slow server does not hold back what came already.
                    deliver(piece.AsMemory(0, count));
                    start += count;
                }
                return;
            }
            catch (HttpFailure failure) when (failure.Status is { } status && Refused.Contains(status))
            {
                Log.Note($"media server answered {status} to {current.Client} at byte {start}");
                if (++refusals >= Attempts) throw;
                await Replace(current).ConfigureAwait(false);
            }
            catch (Exception error) when (!cancel.IsCancellationRequested && error is HttpRequestException or IOException or OperationCanceledException)
            {
                throw new HttpFailure("YouTube audio: connection unavailable.");
            }
        }
    }

    /// The CDN refused [refused]: another client's address for the same file, once per client.
    private async Task Replace(YouTubeStream refused)
    {
        excluded.Add(refused.Client);
        YouTubeMusic.Shared.ForgetStream(videoId, media);
        // An anonymous address refused while signed in: ask again with the account.
        if (!refused.Headers.ContainsKey("Cookie")) YouTubeMusic.Shared.AskWithAccount(videoId);
        await YouTubeMusic.Shared.RenewIdentity().ConfigureAwait(false);
        var next = await YouTubeMusic.Shared.Stream(videoId, media, excluded).ConfigureAwait(false);
        var length = next.ContentLength > 0 ? next.ContentLength : await ReadLength(next).ConfigureAwait(false);
        if (length != Length) throw new YouTubeFailure("The replacement stream is a different file.");
        stream = next;
    }

    private const int QuickRangeBytes = 300_000, QuickConnections = 6;

    /// The same file sooner, for when nothing plays before all of it is here: some of YouTube's servers send each
    /// connection little more than a song needs to play. When the first piece takes longer than [patience] seconds,
    /// several read side by side; otherwise one does, which is as fast and asks YouTube for less. What they are
    /// refused is left to `Download`.
    public async Task DownloadQuickly(string file, CancellationToken cancel, double patience = 1.5)
    {
        var current = stream;
        try
        {
            using var output = File.OpenHandle(file, FileMode.Create, FileAccess.Write);
            var ranges = Enumerable.Range(0, (int)((Length + QuickRangeBytes - 1) / QuickRangeBytes)).Select(at => (long)at * QuickRangeBytes);
            var clock = Stopwatch.StartNew();
            await Read(0, cancel).ConfigureAwait(false);
            var connections = clock.Elapsed.TotalSeconds > patience ? QuickConnections : 1;
            await Parallel.ForEachAsync(ranges.Skip(1), new ParallelOptions { MaxDegreeOfParallelism = connections, CancellationToken = cancel }, Read).ConfigureAwait(false);
            return;

            async ValueTask Read(long start, CancellationToken stop)
            {
                var end = Math.Min(start + QuickRangeBytes, Length);
                while (start < end)
                {
                    var data = (await Http.Data(Request(current, start, end), "YouTube audio", stop).ConfigureAwait(false)).Data;
                    if (data.Length == 0 || data.Length > end - start) throw new YouTubeFailure("The audio ended early.");
                    RandomAccess.Write(output, data, start);
                    start += data.Length;
                }
            }
        }
        catch (HttpFailure failure) when (failure.Status is { } status && Refused.Contains(status))
        {
            Log.Note($"media server answered {status} to ranges side by side");
        }
        await Download(file, _ => { }, cancel).ConfigureAwait(false);
    }

    /// Reads the whole file into [file], in the same bounded ranges and with the same fallback to another client
    /// as playback. [progress] gets the share done.
    public async Task Download(string file, Action<double> progress, CancellationToken cancel)
    {
        await using var output = File.Create(file);
        long offset = 0;
        while (offset < Length)
        {
            cancel.ThrowIfCancellationRequested();
            var before = offset;
            await Fetch(offset, Math.Min(offset + RangeBytes, Length), piece =>
            {
                output.Write(piece.Span);
                offset += piece.Length;
            }, cancel).ConfigureAwait(false);
            if (offset == before) throw new YouTubeFailure("The audio ended early.");
            progress((double)offset / Length);
        }
    }
}
