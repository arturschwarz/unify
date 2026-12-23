namespace Unify;

/// A file the decoder reads from any place, wherever it is.
public abstract class ByteSource : IDisposable
{
    public abstract long Length { get; }

    /// Reads up to [buffer]'s length at [offset], waiting until there is something; 0 at the end.
    public abstract int Read(long offset, Span<byte> buffer, CancellationToken cancel);

    public virtual void Dispose() { }
}

/// A file read over the network in bounded ranges, ahead of the reader. What arrived stays in memory, near
/// the reader at least, so moving back and forth in a song asks for nothing twice.
public abstract class RangedSource : ByteSource
{
    private const int BlockBytes = 65_536;
    /// More than this in memory lets go of what is farthest from the reader.
    private const long KeptBytes = 96_000_000;

    private readonly long ahead;
    private readonly object gate = new();
    private readonly Dictionary<long, byte[]> blocks = [];
    private readonly CancellationTokenSource closed = new();
    /// Where the reader last read, and where the running fetch started and has got to.
    private long reader, fetching = -1, arrived;
    private CancellationTokenSource? fetch;
    private Exception? failure;

    /// [ahead] bytes are read past the reader before the source waits for it.
    protected RangedSource(long ahead) => this.ahead = ahead;

    /// The bytes read from the server so far.
    public long Traffic { get; protected set; }

    /// Reads from [start] at most up to [end] (not included), handing pieces on as they arrive. Returns once
    /// the range is through; the source asks for the next.
    protected abstract Task Fetch(long start, long end, Action<ReadOnlyMemory<byte>> deliver, CancellationToken cancel);

    /// The bytes asked for in one request.
    protected virtual long RangeBytes => 900_000;

    public override int Read(long offset, Span<byte> buffer, CancellationToken cancel)
    {
        if (offset >= Length || buffer.Length == 0) return 0;
        using var wake = cancel.Register(() => { lock (gate) Monitor.PulseAll(gate); });
        lock (gate)
        {
            reader = offset;
            Monitor.PulseAll(gate);
            while (true)
            {
                cancel.ThrowIfCancellationRequested();
                closed.Token.ThrowIfCancellationRequested();
                if (Copy(offset, buffer) is > 0 and var count)
                {
                    if (offset + count + ahead / 2 > EndOfRun(offset)) Start(EndOfRun(offset));
                    return count;
                }
                if (failure is { } problem)
                {
                    failure = null;
                    throw problem;
                }
                Start(offset);
                Monitor.Wait(gate, 1000);
            }
        }
    }

    private int Copy(long offset, Span<byte> buffer)
    {
        if (!blocks.TryGetValue(offset / BlockBytes, out var block)) return 0;
        var at = (int)(offset % BlockBytes);
        var count = (int)Math.Min(Math.Min(buffer.Length, block.Length - at), Length - offset);
        block.AsSpan(at, count).CopyTo(buffer);
        return count;
    }

    /// Where the bytes held from [offset] on end.
    private long EndOfRun(long offset)
    {
        var block = offset / BlockBytes;
        while (blocks.ContainsKey(block)) block++;
        return Math.Min(block * BlockBytes, Length);
    }

    /// Fetches from [offset] on, unless that is on its way.
    private void Start(long offset)
    {
        offset -= offset % BlockBytes;
        if (offset >= Length) return;
        if (fetch is not null && fetching <= offset && offset <= arrived + RangeBytes) return;
        fetch?.Cancel();
        fetch = CancellationTokenSource.CreateLinkedTokenSource(closed.Token);
        (fetching, arrived) = (offset, offset);
        failure = null;
        var token = fetch.Token;
        Task.Run(() => Run(offset, token));
    }

    private async Task Run(long offset, CancellationToken cancel)
    {
        var part = new byte[BlockBytes];
        var filled = 0;
        var position = offset;
        void Deliver(ReadOnlyMemory<byte> data)
        {
            lock (gate)
            {
                cancel.ThrowIfCancellationRequested();
                Traffic += data.Length;
                while (data.Length > 0)
                {
                    var count = Math.Min(data.Length, part.Length - filled);
                    data.Span[..count].CopyTo(part.AsSpan(filled));
                    filled += count;
                    position += count;
                    data = data[count..];
                    if (filled < BlockBytes && position < Length) continue;
                    blocks[(position - 1) / BlockBytes] = part;
                    (part, filled) = (new byte[BlockBytes], 0);
                    arrived = position;
                    Monitor.PulseAll(gate);
                }
                Trim();
            }
        }
        try
        {
            while (position < Length)
            {
                lock (gate)
                {
                    // Far enough ahead: wait for the reader. What is held already is not fetched again.
                    while (position > reader + ahead && !cancel.IsCancellationRequested) Monitor.Wait(gate, 1000);
                    cancel.ThrowIfCancellationRequested();
                    if (filled == 0 && blocks.ContainsKey(position / BlockBytes))
                    {
                        position = EndOfRun(position);
                        arrived = position;
                        continue;
                    }
                }
                var before = position;
                await Fetch(position, Math.Min(position + RangeBytes, Length), Deliver, cancel).ConfigureAwait(false);
                if (position == before) throw new Failure("The server sent nothing.");
            }
            Finish(null);
        }
        catch (Exception error) { Finish(error); }

        void Finish(Exception? error)
        {
            lock (gate)
            {
                if (cancel.IsCancellationRequested) return;
                fetch = null;
                failure = error;
                Monitor.PulseAll(gate);
            }
        }
    }

    private void Trim()
    {
        if (blocks.Count * (long)BlockBytes <= KeptBytes) return;
        foreach (var far in blocks.Keys.OrderByDescending(block => Math.Abs(block - reader / BlockBytes)).Take(32).ToList())
            if (far != 0) blocks.Remove(far);
    }

    public override void Dispose()
    {
        closed.Cancel();
        lock (gate) { blocks.Clear(); Monitor.PulseAll(gate); }
    }
}
