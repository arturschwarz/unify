using System.Collections.Concurrent;
using System.Security.Cryptography;
using System.Text;
using Avalonia;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using SkiaSharp;

namespace Unify;

/// Cover art, kept by its content rather than by the view that shows it. The bytes of each picture are
/// stored on disk under the hash of those bytes, so a picture reached through several addresses is kept
/// once, and survives restarts (and lets downloaded playlists show their covers offline). A small map leads
/// from an address to the content it last gave. Decoded pictures stay in memory, scaled down to at most
/// `MaxPixels`, under the same content hash. A playlist cover of four pictures is composed once and kept
/// under the content of its four parts.
public sealed class ArtworkStore
{
    public static readonly ArtworkStore Shared = new(AppFiles.CacheFolder("Artwork"));

    /// The largest side a picture is decoded at: the large player's cover on a high-density screen.
    public const int MaxPixels = 1024;
    /// When the stored pictures pass `DiskLimit` bytes, the least recently used go until `DiskTarget`.
    public const long DiskLimit = 400_000_000, DiskTarget = 300_000_000;

    private readonly string blobs, addresses;
    private readonly Func<string, Task<byte[]?>> fetch;
    private readonly ImageCache images = new(300_000_000);
    /// The content hash each address gave, as far as known in this run.
    private readonly ConcurrentDictionary<string, string> hashes = new();
    private readonly ConcurrentDictionary<string, Lazy<Task<Bitmap?>>> loading = new();

    public ArtworkStore(string folder, Func<string, Task<byte[]?>>? fetch = null)
    {
        blobs = Path.Combine(folder, "blobs");
        addresses = Path.Combine(folder, "addresses");
        this.fetch = fetch ?? Download;
        Directory.CreateDirectory(blobs);
        Directory.CreateDirectory(addresses);
        Task.Run(() => Prune(blobs, DiskLimit, DiskTarget));
    }

    /// A picture's bytes: from the network, or from disk for the cover of an audio file.
    private static async Task<byte[]?> Download(string url)
    {
        if (url.StartsWith("http", StringComparison.OrdinalIgnoreCase)) return await Http.Bytes(url).ConfigureAwait(false);
        try { return await File.ReadAllBytesAsync(url.StartsWith("file:") ? new Uri(url).LocalPath : url).ConfigureAwait(false); } catch { return null; }
    }

    // Single pictures

    /// The picture at [url] if it is decoded already: drawn in a view's first frame without waiting.
    public Bitmap? Cached(string? url) => url is not null && hashes.TryGetValue(url, out var hash) ? images.Get(hash) : null;

    /// The picture at [url]: from memory, else from disk, else downloaded and stored.
    public async Task<Bitmap?> Image(string url)
    {
        if (Cached(url) is { } known) return known;
        var task = loading.GetOrAdd(url, _ => new Lazy<Task<Bitmap?>>(() => Task.Run(() => Load(url))));
        try { return await task.Value.ConfigureAwait(false); }
        catch { return null; }
        finally { loading.TryRemove(url, out _); }
    }

    private async Task<Bitmap?> Load(string url)
    {
        // Known address: the stored content, unless it was cleared meanwhile.
        if (StoredHash(url) is { } stored)
        {
            if (images.Get(stored) is { } shared) { hashes[url] = stored; return shared; }
            if (Decode(ReadBlob(stored)) is { } image) return Remember(image, stored, url);
        }
        if (await fetch(url).ConfigureAwait(false) is not { } data) return null;
        var hash = Hash(data);
        Store(data, hash, url);
        // Another address may have brought the same picture already.
        if (images.Get(hash) is { } same) { hashes[url] = hash; return same; }
        return Decode(data) is { } decoded ? Remember(decoded, hash, url) : null;
    }

    private Bitmap Remember(Bitmap image, string hash, string url)
    {
        hashes[url] = hash;
        images.Set(hash, image);
        return image;
    }

    // Four-picture covers

    /// A four-picture cover composed already, when all its parts are known in this run.
    public Bitmap? CachedComposite(IReadOnlyList<string> urls) => CompositeKey(urls) is { } key ? images.Get(key) : null;

    private string? CompositeKey(IReadOnlyList<string> urls)
    {
        var parts = urls.Select(url => hashes.GetValueOrDefault(url)).ToList();
        return parts.Contains(null) ? null : "grid:" + string.Join("+", parts);
    }

    /// The four pictures in a two-by-two grid, each filling its quarter; null when one cannot be had.
    public async Task<Bitmap?> Composite(IReadOnlyList<string> urls)
    {
        if (CachedComposite(urls) is { } known) return known;
        var parts = await Task.WhenAll(urls.Select(Image)).ConfigureAwait(false);
        if (parts.Contains(null) || CompositeKey(urls) is not { } key) return null;
        if (images.Get(key) is { } made) return made;
        return await Task.Run(() =>
        {
            var pictures = urls.Select(url => DecodeSkia(ReadBlob(hashes[url]))).ToList();
            try
            {
                if (pictures.Count != 4 || pictures.Contains(null)) return null;
                using var grid = Grid(pictures!, MaxPixels);
                var image = ToAvalonia(grid);
                images.Set(key, image);
                return image;
            }
            finally { foreach (var picture in pictures) picture?.Dispose(); }
        }).ConfigureAwait(false);
    }

    // Disk

    public static string Hash(byte[] data) => Convert.ToHexStringLower(SHA256.HashData(data));

    private string AddressFile(string url) => Path.Combine(addresses, Hash(Encoding.UTF8.GetBytes(url)));

    private string? StoredHash(string url)
    {
        try { return File.ReadAllText(AddressFile(url)) is { Length: 64 } hash ? hash : null; } catch { return null; }
    }

    /// The stored bytes of [hash], marked as just used.
    private byte[]? ReadBlob(string hash)
    {
        try
        {
            var file = Path.Combine(blobs, hash);
            var data = File.ReadAllBytes(file);
            File.SetLastWriteTimeUtc(file, DateTime.UtcNow);
            return data;
        }
        catch { return null; }
    }

    private void Store(byte[] data, string hash, string url)
    {
        try
        {
            var file = Path.Combine(blobs, hash);
            if (!File.Exists(file)) AppFiles.WriteAtomically(file, data);
            AppFiles.WriteAtomically(AddressFile(url), Encoding.UTF8.GetBytes(hash));
        }
        catch { }
    }

    /// Removes the least recently used pictures while the folder holds more than [limit] bytes.
    public static void Prune(string folder, long limit, long target)
    {
        try
        {
            var files = new DirectoryInfo(folder).GetFiles();
            var total = files.Sum(file => file.Length);
            if (total <= limit) return;
            foreach (var file in files.OrderBy(file => file.LastWriteTimeUtc))
            {
                if (total <= target) return;
                total -= file.Length;
                AppFiles.TryDelete(file.FullName);
            }
        }
        catch { }
    }

    // Decoding

    /// [data] decoded at most `MaxPixels` on its longer side.
    public static Bitmap? Decode(byte[]? data)
    {
        using var image = DecodeSkia(data);
        return image is null ? null : ToAvalonia(image);
    }

    private static SKBitmap? DecodeSkia(byte[]? data)
    {
        if (data is null) return null;
        try
        {
            using var stream = new MemoryStream(data);
            using var codec = SKCodec.Create(stream);
            if (codec is null) return null;
            var full = SKBitmap.Decode(codec, new SKImageInfo(codec.Info.Width, codec.Info.Height, SKColorType.Bgra8888, SKAlphaType.Premul));
            if (full is null) return null;
            if (codec.EncodedOrigin != SKEncodedOrigin.TopLeft) full = Upright(full, codec.EncodedOrigin);
            var longest = Math.Max(full.Width, full.Height);
            if (longest <= MaxPixels) return full;
            using (full)
            {
                var scale = (double)MaxPixels / longest;
                var size = new SKImageInfo(Math.Max(1, (int)Math.Round(full.Width * scale)), Math.Max(1, (int)Math.Round(full.Height * scale)),
                    SKColorType.Bgra8888, SKAlphaType.Premul);
                return full.Resize(size, new SKSamplingOptions(SKFilterMode.Linear, SKMipmapMode.Linear));
            }
        }
        catch { return null; }
    }

    /// Turns a photo the way its camera noted it.
    private static SKBitmap Upright(SKBitmap source, SKEncodedOrigin origin)
    {
        var degrees = origin switch { SKEncodedOrigin.BottomRight => 180, SKEncodedOrigin.RightTop => 90, SKEncodedOrigin.LeftBottom => 270, _ => 0 };
        if (degrees == 0) return source;
        using (source)
        {
            var swapped = degrees != 180;
            var result = new SKBitmap(new SKImageInfo(swapped ? source.Height : source.Width, swapped ? source.Width : source.Height,
                SKColorType.Bgra8888, SKAlphaType.Premul));
            using var canvas = new SKCanvas(result);
            canvas.Translate(result.Width / 2f, result.Height / 2f);
            canvas.RotateDegrees(degrees);
            canvas.DrawBitmap(source, -source.Width / 2f, -source.Height / 2f);
            return result;
        }
    }

    private static SKBitmap Grid(IReadOnlyList<SKBitmap> parts, int side)
    {
        var result = new SKBitmap(new SKImageInfo(side, side, SKColorType.Bgra8888, SKAlphaType.Premul));
        using var canvas = new SKCanvas(result);
        var half = side / 2f;
        for (var index = 0; index < 4; index++)
        {
            var (part, place) = (parts[index], SKRect.Create(index % 2 * half, index / 2 * half, half, half));
            // Fills its quarter: what sticks out of the shorter side is cut off evenly.
            var square = Math.Min(part.Width, part.Height);
            var from = SKRect.Create((part.Width - square) / 2f, (part.Height - square) / 2f, square, square);
            using var image = SKImage.FromBitmap(part);
            canvas.DrawImage(image, from, place, new SKSamplingOptions(SKFilterMode.Linear, SKMipmapMode.Linear));
        }
        return result;
    }

    private static Bitmap ToAvalonia(SKBitmap image) => new(PixelFormat.Bgra8888, AlphaFormat.Premul, image.GetPixels(),
        new PixelSize(image.Width, image.Height), new Vector(96, 96), image.RowBytes);

    /// Decoded pictures up to a number of bytes; the ones longest unused go first.
    private sealed class ImageCache(long limit)
    {
        private readonly Lock gate = new();
        private readonly Dictionary<string, LinkedListNode<(string Key, Bitmap Image)>> entries = [];
        private readonly LinkedList<(string Key, Bitmap Image)> order = [];
        private long size;

        private static long Cost(Bitmap image) => (long)image.PixelSize.Width * image.PixelSize.Height * 4;

        public Bitmap? Get(string key)
        {
            lock (gate)
            {
                if (!entries.TryGetValue(key, out var node)) return null;
                order.Remove(node);
                order.AddFirst(node);
                return node.Value.Image;
            }
        }

        public void Set(string key, Bitmap image)
        {
            lock (gate)
            {
                if (entries.ContainsKey(key)) return;
                entries[key] = order.AddFirst((key, image));
                size += Cost(image);
                // Not disposed: a view may still draw it. The memory goes with the last use.
                while (size > limit && order.Last is { } last && last != order.First)
                {
                    size -= Cost(last.Value.Image);
                    entries.Remove(last.Value.Key);
                    order.RemoveLast();
                }
            }
        }
    }
}
