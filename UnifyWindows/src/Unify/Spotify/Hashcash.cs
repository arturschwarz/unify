using System.Buffers.Binary;
using System.Numerics;
using System.Security.Cryptography;

namespace Unify;

/// The proof-of-work ClientToken and Login5 ask for.
///
/// The suffix is 16 bytes: `seed + counter` then `counter`, both big-endian, where the seed is the
/// last 8 bytes of SHA-1(context). A suffix is valid when SHA-1(prefix ‖ suffix) has at least
/// `bits` trailing zero bits in its last 8 bytes.
public static class Hashcash
{
    public static ulong Seed(byte[] context) => BinaryPrimitives.ReadUInt64BigEndian(SHA1.HashData(context).AsSpan(12));

    public static bool IsSolution(byte[] prefix, byte[] suffix, int bits) =>
        BitOperations.TrailingZeroCount(BinaryPrimitives.ReadUInt64BigEndian(SHA1.HashData([.. prefix, .. suffix]).AsSpan(12))) >= bits;

    /// Searches disjoint counter ranges on several cores; gives up after 30 s (a local bound only).
    public static async Task<byte[]> Solve(byte[] context, byte[] prefix, int bits)
    {
        if (bits is < 0 or > 64 || prefix.Length is < 1 or > 256) throw new HttpFailure("Invalid Hashcash challenge.");
        var seed = Seed(context);
        var workers = Math.Clamp(Environment.ProcessorCount, 1, 4);
        using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        var searches = Enumerable.Range(0, workers).Select(worker => Task.Run(() =>
        {
            var found = Search(seed, prefix, bits, (ulong)worker, (ulong)workers, stop.Token);
            if (found is not null) stop.Cancel();
            return found;
        }));
        return (await Task.WhenAll(searches).ConfigureAwait(false)).FirstOrDefault(found => found is not null)
            ?? throw new HttpFailure("Solving the Spotify challenge is taking too long. Try signing in again.");
    }

    private static byte[]? Search(ulong seed, byte[] prefix, int bits, ulong start, ulong step, CancellationToken stop)
    {
        byte[] input = [.. prefix, .. new byte[16]];
        Span<byte> digest = stackalloc byte[20];
        var iterations = 0;
        for (var counter = start; ; counter = unchecked(counter + step))
        {
            if ((iterations++ & 1023) == 0 && stop.IsCancellationRequested) return null;
            BinaryPrimitives.WriteUInt64BigEndian(input.AsSpan(prefix.Length), unchecked(seed + counter));
            BinaryPrimitives.WriteUInt64BigEndian(input.AsSpan(prefix.Length + 8), counter);
            SHA1.HashData(input, digest);
            if (BitOperations.TrailingZeroCount(BinaryPrimitives.ReadUInt64BigEndian(digest[12..])) >= bits) return input[prefix.Length..];
        }
    }
}
